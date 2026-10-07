import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import XCTest

@testable import IbudoAppShell

@MainActor
final class AppShortcutMonitorTests: XCTestCase {
  func testInstalledMonitorConsumesEventBeforeWindowDelivery() throws {
    let application = NSApplication.shared
    let window = MonitorDeliveryWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let event = try XCTUnwrap(NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 123,
      windowNumber: window.windowNumber, context: nil, characters: "x",
      charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7))
    var routed = 0
    var leaked = 0
    let observe: (NSEvent) -> NSEvent? = { event in
      if routed > 0 { leaked += 1 }
      return event
    }
    let firstObserver = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: observe)
    defer { if let firstObserver { NSEvent.removeMonitor(firstObserver) } }
    let monitor = AppShortcutMonitor { _, _ in
      routed += 1
      return .handled(.commandPalette)
    }
    monitor.install()
    defer { monitor.uninstall() }

    let lastObserver = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: observe)
    defer { if let lastObserver { NSEvent.removeMonitor(lastObserver) } }
    application.sendEvent(event)

    XCTAssertEqual(routed, 1)
    XCTAssertEqual(leaked, 0)
    XCTAssertEqual(window.deliveries, 0)
  }

  func testDispatchDecisionConsumesEvent() throws {
    let event = try keyDown(characters: "p", keyCode: 35, modifiers: .command)
    let monitor = AppShortcutMonitor { _, _ in
      .dispatch(ActionRequest(id: "command_palette.open"), ActionContextSnapshot())
    }

    XCTAssertNil(monitor.handle(event))
  }

  func testPassthroughDecisionKeepsEvent() throws {
    let event = try keyDown(characters: "p", keyCode: 35, modifiers: .command)
    let monitor = AppShortcutMonitor { _, _ in
      .appKitPassthrough
    }

    XCTAssertIdentical(monitor.handle(event), event)
  }

  func testPaletteNavigationPassthroughKeepsEventForFocusedSearchField() throws {
    let event = try keyDown(characters: "\u{F701}", keyCode: 125)
    let monitor = AppShortcutMonitor { _, _ in
      .nativeInputPassthrough
    }

    XCTAssertIdentical(monitor.handle(event), event)
  }

  func testPaletteOwnedShortcutIsConsumedBeforeFocusReachesSearchField() throws {
    let event = try keyDown(characters: "\u{1b}", keyCode: 53)
    let router = ShortcutRouter(map: EffectiveShortcutMap())
    let monitor = AppShortcutMonitor { _, keyEvent in
      router.route(
        keyEvent,
        context: ShortcutRouteContext(
          activeContexts: [.commandPalette, .workspace],
          commandPaletteOpen: true,
          actionContext: ActionContextSnapshot()
        )
      )
    }

    XCTAssertNil(monitor.handle(event))
  }

  func testPaletteFocusedTextInputPassthroughIsPreserved() throws {
    let event = try keyDown(characters: "a", keyCode: 0)
    let router = ShortcutRouter(map: EffectiveShortcutMap())
    let monitor = AppShortcutMonitor { _, keyEvent in
      router.route(
        keyEvent,
        context: ShortcutRouteContext(
          activeContexts: [.commandPalette, .workspace],
          commandPaletteOpen: true,
          nativeTextInputFocused: true,
          actionContext: ActionContextSnapshot()
        )
      )
    }

    XCTAssertIdentical(monitor.handle(event), event)
  }

  func testRouteContextIncludesInjectedShellActionContext() throws {
    let event = try keyDown(characters: "p", keyCode: 35, modifiers: .command)

    let context = AppShellRouteContextProvider.routeContext(
      for: event,
      currentActionContext: {
        let pane = PaneActionContext(
          id: "pane-1",
          index: 0,
          kind: .terminal,
          title: "Terminal"
        )
        return ActionContextSnapshot(
          keyboardOwnerPane: pane,
          selectedPane: pane,
          activePanelMode: .git,
          selectedPanelItemID: "file-1"
        )
      })

    XCTAssertEqual(context.actionContext.keyboardOwnerPane?.id, "pane-1")
    XCTAssertEqual(context.actionContext.activePanelMode, .git)
    XCTAssertEqual(context.actionContext.selectedPanelItemID, "file-1")
    XCTAssertEqual(context.activeContexts, [.terminalPane, .gitPanel, .workspaceTab, .workspace])
    XCTAssertTrue(context.paneKeyboardFocused)
    XCTAssertTrue(context.terminalFocused)
  }

  func testRouteContextReportsFocusedNonTerminalPaneOwner() throws {
    let event = try keyDown(characters: "p", keyCode: 35, modifiers: .command)

    let context = AppShellRouteContextProvider.routeContext(
      for: event,
      currentActionContext: {
        let pane = PaneActionContext(
          id: "pane-1",
          index: 0,
          kind: .filePreview,
          title: "Preview"
        )
        return ActionContextSnapshot(
          keyboardOwnerPane: pane,
          selectedPane: pane
        )
      })

    XCTAssertEqual(context.activeContexts, [.filePreviewPane, .workspaceTab, .workspace])
    XCTAssertTrue(context.paneKeyboardFocused)
    XCTAssertFalse(context.terminalFocused)
  }

  func testRouteContextReportsModalFromActionContext() throws {
    let event = try keyDown(characters: "p", keyCode: 35, modifiers: .command)

    let context = AppShellRouteContextProvider.routeContext(
      for: event,
      currentActionContext: {
        ActionContextSnapshot(modalState: "confirmation")
      })

    XCTAssertEqual(context.modalState, .active)
  }

  func testRouteContextReportsWindowModalSurfaceState() throws {
    let event = try keyDown(characters: "p", keyCode: 35, modifiers: .command)

    let context = AppShellRouteContextProvider.routeContext(
      for: event,
      currentActionContext: {
        ActionContextSnapshot()
      },
      firstResponder: nil,
      focusedWindowID: nil,
      windowHasModalSurface: true
    )

    XCTAssertEqual(context.modalState, .active)
  }

  func testRouteContextReportsInjectedComposerFocus() throws {
    let event = try keyDown(characters: "p", keyCode: 35, modifiers: .command)
    AppShellRouteContextProvider.isComposerFocused = { true }
    defer {
      AppShellRouteContextProvider.isComposerFocused = { false }
    }

    let context = AppShellRouteContextProvider.routeContext(
      for: event,
      currentActionContext: {
        ActionContextSnapshot()
      })

    XCTAssertTrue(context.composerFocused)
    XCTAssertTrue(context.actionContext.composerFocused)
  }

  func testNativeTextInputFirstResponderSuppressesTerminalFocus() throws {
    let firstResponder = TerminalTextInputResponder()
    let event = try keyDown(characters: ",", keyCode: 43, modifiers: .control)

    let context = AppShellRouteContextProvider.routeContext(
      for: event,
      currentActionContext: {
        ActionContextSnapshot(
          keyboardOwnerPane: PaneActionContext(
            id: "pane-1", index: 0, kind: .terminal, title: "Terminal")
        )
      },
      firstResponder: firstResponder,
      focusedWindowID: nil
    )

    XCTAssertFalse(context.terminalFocused)
    XCTAssertTrue(context.nativeTextInputFocused)
  }

  func testPaneOwnedFieldEditorKeepsPaneKeyboardFocus() throws {
    let window = NSWindow()
    let contentView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 80))
    let textField = PaneOwnedRouteTextField(frame: NSRect(x: 20, y: 24, width: 240, height: 24))
    textField.stringValue = "https://example.com"
    contentView.addSubview(textField)
    window.contentView = contentView
    XCTAssertTrue(window.makeFirstResponder(textField))
    let firstResponder = try XCTUnwrap(window.firstResponder)
    let event = try keyDown(characters: "x", keyCode: 7)
    let pane = PaneActionContext(
      id: "pane-1",
      index: 0,
      kind: .browser,
      title: "Browser"
    )
    let actionContext = ActionContextSnapshot(
      keyboardOwnerPane: pane,
      selectedPane: pane,
      deliveryTargetPane: pane
    )
    var recordedAttributes: [String: RuntimeTraceAttributeValue]?
    AppShellRouteContextProvider.recordRouteContextDiagnostics = { attributes in
      recordedAttributes = attributes
    }
    defer {
      AppShellRouteContextProvider.recordRouteContextDiagnostics = { _ in }
    }

    let context = AppShellRouteContextProvider.routeContext(
      for: event,
      currentActionContext: { actionContext },
      firstResponder: firstResponder,
      focusedWindowID: "window-1"
    )

    XCTAssertTrue(context.paneKeyboardFocused)
    XCTAssertFalse(context.nativeTextInputFocused)
    XCTAssertEqual(context.actionContext.keyboardOwnerPane?.kind, .browser)

    let attributes = try XCTUnwrap(recordedAttributes)
    XCTAssertEqual(attributes["route.pane_keyboard_focused"], .bool(true))
    XCTAssertEqual(attributes["route.native_text_input_focused"], .bool(false))
    XCTAssertEqual(attributes["appkit.first_responder.is_text_input"], .bool(true))
    XCTAssertEqual(attributes["appkit.first_responder.is_native_text_input"], .bool(false))
    XCTAssertEqual(attributes["pane.focused.id"], .string("pane-1"))
    XCTAssertEqual(attributes["pane.focused.kind"], .string(PaneKind.browser.rawValue))
  }

  func testBrowserOwnedFieldEditorKeepsPaneKeyboardFocus() throws {
    let window = NSWindow()
    let contentView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 80))
    let textField = BrowserOwnedRouteTextField(frame: NSRect(x: 20, y: 24, width: 240, height: 24))
    textField.stringValue = "https://example.com"
    contentView.addSubview(textField)
    window.contentView = contentView
    XCTAssertTrue(window.makeFirstResponder(textField))
    let firstResponder = try XCTUnwrap(window.firstResponder)
    let event = try keyDown(characters: "x", keyCode: 7)
    let pane = PaneActionContext(
      id: "pane-1",
      index: 0,
      kind: .browser,
      title: "Browser"
    )
    let actionContext = ActionContextSnapshot(
      keyboardOwnerPane: pane,
      selectedPane: pane,
      deliveryTargetPane: pane
    )
    var recordedAttributes: [String: RuntimeTraceAttributeValue]?
    AppShellRouteContextProvider.recordRouteContextDiagnostics = { attributes in
      recordedAttributes = attributes
    }
    defer {
      AppShellRouteContextProvider.recordRouteContextDiagnostics = { _ in }
    }

    let context = AppShellRouteContextProvider.routeContext(
      for: event,
      currentActionContext: { actionContext },
      firstResponder: firstResponder,
      focusedWindowID: "window-1"
    )

    XCTAssertTrue(context.paneKeyboardFocused)
    XCTAssertFalse(context.nativeTextInputFocused)
    XCTAssertEqual(context.actionContext.keyboardOwnerPane?.kind, .browser)

    let attributes = try XCTUnwrap(recordedAttributes)
    XCTAssertEqual(attributes["route.pane_keyboard_focused"], .bool(true))
    XCTAssertEqual(attributes["route.native_text_input_focused"], .bool(false))
    XCTAssertEqual(attributes["appkit.first_responder.is_text_input"], .bool(true))
    XCTAssertEqual(attributes["appkit.first_responder.is_native_text_input"], .bool(false))
    XCTAssertEqual(attributes["pane.focused.id"], .string("pane-1"))
    XCTAssertEqual(attributes["pane.focused.kind"], .string(PaneKind.browser.rawValue))
  }

  func testPaneOwnedDescendantTextInputKeepsPaneKeyboardFocus() throws {
    let window = NSWindow()
    let hostView = PaneOwnedRouteTextInputHost(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
    let textInput = PaneOwnedRouteTextInputView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
    hostView.addSubview(textInput)
    window.contentView = hostView
    XCTAssertTrue(window.makeFirstResponder(textInput))
    let firstResponder = try XCTUnwrap(window.firstResponder)
    let event = try keyDown(characters: "x", keyCode: 7)
    let pane = PaneActionContext(
      id: "pane-1",
      index: 0,
      kind: .browser,
      title: "Browser"
    )
    let actionContext = ActionContextSnapshot(
      keyboardOwnerPane: pane,
      selectedPane: pane,
      deliveryTargetPane: pane
    )
    var recordedAttributes: [String: RuntimeTraceAttributeValue]?
    AppShellRouteContextProvider.recordRouteContextDiagnostics = { attributes in
      recordedAttributes = attributes
    }
    defer {
      AppShellRouteContextProvider.recordRouteContextDiagnostics = { _ in }
    }

    let context = AppShellRouteContextProvider.routeContext(
      for: event,
      currentActionContext: { actionContext },
      firstResponder: firstResponder,
      focusedWindowID: "window-1"
    )

    XCTAssertTrue(context.paneKeyboardFocused)
    XCTAssertFalse(context.nativeTextInputFocused)
    XCTAssertEqual(context.actionContext.keyboardOwnerPane?.kind, .browser)

    let attributes = try XCTUnwrap(recordedAttributes)
    XCTAssertEqual(attributes["route.pane_keyboard_focused"], .bool(true))
    XCTAssertEqual(attributes["route.native_text_input_focused"], .bool(false))
    XCTAssertEqual(attributes["appkit.first_responder.is_text_input"], .bool(true))
    XCTAssertEqual(attributes["appkit.first_responder.is_native_text_input"], .bool(false))
    XCTAssertEqual(attributes["pane.focused.id"], .string("pane-1"))
    XCTAssertEqual(attributes["pane.focused.kind"], .string(PaneKind.browser.rawValue))
  }

  func testRouteContextDiagnosticsDoNotReportPaneFocusWhilePaletteOwnsFocus() throws {
    let firstResponder = TerminalTextInputResponder()
    let window = NSWindow()
    let host = CommandPaletteKeyboardHostView()
    host.isOpen = { true }
    window.contentView = host
    let event = try keyDown(characters: "x", keyCode: 7, windowNumber: window.windowNumber)
    let actionContext = ActionContextSnapshot(
      focusedWindowID: "window-1",
      keyboardOwnerPane: PaneActionContext(
        id: "pane-1",
        index: 0,
        kind: .terminal,
        title: "Terminal"
      ),
      lastTerminalLikePane: TerminalLikeActionContext(id: "pane-1")
    )
    var recordedAttributes: [String: RuntimeTraceAttributeValue]?
    AppShellRouteContextProvider.isCommandPaletteOpen = { true }
    AppShellRouteContextProvider.recordRouteContextDiagnostics = { attributes in
      recordedAttributes = attributes
    }
    defer {
      AppShellRouteContextProvider.isCommandPaletteOpen = { false }
      AppShellRouteContextProvider.recordRouteContextDiagnostics = { _ in }
    }

    let context = AppShellRouteContextProvider.routeContext(
      for: event,
      currentActionContext: { actionContext },
      firstResponder: firstResponder,
      focusedWindowID: "window-1"
    )

    XCTAssertTrue(context.commandPaletteOpen)
    XCTAssertFalse(context.paneKeyboardFocused)
    XCTAssertFalse(context.terminalFocused)
    XCTAssertFalse(context.nativeTextInputFocused)

    let attributes = try XCTUnwrap(recordedAttributes)
    XCTAssertEqual(attributes["focus.owner.current"], .string("command_palette"))
    XCTAssertEqual(attributes["route.command_palette_open"], .bool(true))
    XCTAssertEqual(attributes["route.pane_keyboard_focused"], .bool(false))
    XCTAssertEqual(attributes["route.terminal_focused"], .bool(false))
    XCTAssertEqual(attributes["appkit.first_responder.is_native_text_input"], .bool(true))
    XCTAssertEqual(attributes["pane.focused.id"], .null)
    XCTAssertEqual(attributes["diagnostic.code"], .null)
  }

  func testRouteContextDiagnosticsTreatNativeTextInputAsFocusOwnerOutsidePalette() throws {
    let firstResponder = TerminalTextInputResponder()
    let event = try keyDown(characters: "x", keyCode: 7)
    let actionContext = ActionContextSnapshot(
      keyboardOwnerPane: PaneActionContext(
        id: "pane-1",
        index: 0,
        kind: .terminal,
        title: "Terminal"
      )
    )
    var recordedAttributes: [String: RuntimeTraceAttributeValue]?
    AppShellRouteContextProvider.recordRouteContextDiagnostics = { attributes in
      recordedAttributes = attributes
    }
    defer {
      AppShellRouteContextProvider.recordRouteContextDiagnostics = { _ in }
    }

    let context = AppShellRouteContextProvider.routeContext(
      for: event,
      currentActionContext: { actionContext },
      firstResponder: firstResponder,
      focusedWindowID: "window-1"
    )

    XCTAssertFalse(context.commandPaletteOpen)
    XCTAssertFalse(context.paneKeyboardFocused)
    XCTAssertFalse(context.terminalFocused)
    XCTAssertTrue(context.nativeTextInputFocused)
    XCTAssertNil(context.actionContext.keyboardOwnerPane)

    let attributes = try XCTUnwrap(recordedAttributes)
    XCTAssertEqual(attributes["route.command_palette_open"], .bool(false))
    XCTAssertEqual(attributes["route.pane_keyboard_focused"], .bool(false))
    XCTAssertEqual(attributes["route.terminal_focused"], .bool(false))
    XCTAssertEqual(attributes["route.native_text_input_focused"], .bool(true))
    XCTAssertEqual(attributes["appkit.first_responder.is_native_text_input"], .bool(true))
    XCTAssertEqual(attributes["pane.focused.id"], .null)
    XCTAssertEqual(attributes["diagnostic.code"], .null)
  }

  func testNativeTextInputFirstResponderBlocksTerminalLeaderRouting() throws {
    let firstResponder = TerminalTextInputResponder()
    let actionID = ActionID("pane.focus_right")
    let registry = try ActionRegistry(descriptors: [
      actionDescriptor(id: actionID, context: .workspace)
    ])
    let keymap = IbudoKeymap(
      bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["x"]),
            value: .action(actionID, payload: [:])
          ))
      ]
    )
    let map = EffectiveShortcutMap.build(
      keymap: keymap,
      configuredLeader: ConfiguredLeaderShortcut(shortcut: Shortcut("ctrl-,")),
      registry: registry
    ).map
    let router = ShortcutRouter(map: map)
    var session = LeaderRoutingSession()
    let leaderEvent = try keyDown(characters: ",", keyCode: 43, modifiers: .control)
    let followUpEvent = try keyDown(characters: "x", keyCode: 7)

    let leaderContext = AppShellRouteContextProvider.routeContext(
      for: leaderEvent,
      currentActionContext: { terminalActionContext() },
      firstResponder: firstResponder,
      focusedWindowID: nil
    )
    let leaderResult = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
      context: leaderContext,
      session: &session
    )
    let followUpResult = router.route(
      ShortcutKeyEvent(shortcut: Shortcut("x"), isTextInput: true),
      context: AppShellRouteContextProvider.routeContext(
        for: followUpEvent,
        currentActionContext: { terminalActionContext() },
        firstResponder: firstResponder,
        focusedWindowID: nil
      ),
      session: &session
    )

    XCTAssertEqual(leaderResult.decision, .nativeInputPassthrough)
    XCTAssertEqual(followUpResult.decision, .nativeInputPassthrough)
  }

  private func keyDown(
    characters: String,
    keyCode: UInt16,
    modifiers: NSEvent.ModifierFlags = [],
    windowNumber: Int = 0
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: modifiers,
        timestamp: 0,
        windowNumber: windowNumber,
        context: nil,
        characters: characters,
        charactersIgnoringModifiers: characters,
        isARepeat: false,
        keyCode: keyCode
      ))
  }

  private func terminalActionContext() -> ActionContextSnapshot {
    ActionContextSnapshot(
      keyboardOwnerPane: PaneActionContext(
        id: "pane-1", index: 0, kind: .terminal, title: "Terminal")
    )
  }

  private func actionDescriptor(id: ActionID, context: ActionContext) -> ActionDescriptor {
    ActionDescriptor(
      id: id,
      title: id.rawValue,
      category: .system,
      context: context,
      payloadSchema: .empty,
      sideEffects: [],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: { _, _ in .available },
      handler: { request, _, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) }
    )
  }
}

private final class TerminalTextInputResponder: NSResponder, @preconcurrency NSTextInputClient {
  var currentMarkedRange = NSRange(location: NSNotFound, length: 0)
  var currentSelectedRange = NSRange(location: 0, length: 0)

  func insertText(_: Any, replacementRange _: NSRange) {}

  override func doCommand(by _: Selector) {}

  func setMarkedText(_: Any, selectedRange: NSRange, replacementRange _: NSRange) {
    currentSelectedRange = selectedRange
    currentMarkedRange = NSRange(location: 0, length: 1)
  }

  func unmarkText() {
    currentMarkedRange = NSRange(location: NSNotFound, length: 0)
  }

  func selectedRange() -> NSRange {
    currentSelectedRange
  }

  func markedRange() -> NSRange {
    currentMarkedRange
  }

  func hasMarkedText() -> Bool {
    currentMarkedRange.location != NSNotFound
  }

  func attributedSubstring(forProposedRange _: NSRange, actualRange: NSRangePointer?)
    -> NSAttributedString?
  {
    actualRange?.pointee = NSRange(location: NSNotFound, length: 0)
    return nil
  }

  func validAttributesForMarkedText() -> [NSAttributedString.Key] {
    []
  }

  func firstRect(forCharacterRange _: NSRange, actualRange: NSRangePointer?) -> NSRect {
    actualRange?.pointee = NSRange(location: NSNotFound, length: 0)
    return .zero
  }

  func characterIndex(for _: NSPoint) -> Int {
    0
  }
}

private final class PaneOwnedRouteTextField: NSTextField, PaneOwnedTextInputResponder {}

private final class BrowserOwnedRouteTextField: NSTextField, BrowserOwnedTextInputResponder {}

private final class PaneOwnedRouteTextInputHost: NSView, PaneOwnedTextInputResponder {}

private final class PaneOwnedRouteTextInputView: NSView, @preconcurrency NSTextInputClient {
  var currentMarkedRange = NSRange(location: NSNotFound, length: 0)
  var currentSelectedRange = NSRange(location: 0, length: 0)

  func insertText(_: Any, replacementRange _: NSRange) {}

  override func doCommand(by _: Selector) {}

  func setMarkedText(_: Any, selectedRange: NSRange, replacementRange _: NSRange) {
    currentSelectedRange = selectedRange
    currentMarkedRange = NSRange(location: 0, length: 1)
  }

  func unmarkText() {
    currentMarkedRange = NSRange(location: NSNotFound, length: 0)
  }

  func selectedRange() -> NSRange {
    currentSelectedRange
  }

  func markedRange() -> NSRange {
    currentMarkedRange
  }

  func hasMarkedText() -> Bool {
    currentMarkedRange.location != NSNotFound
  }

  func attributedSubstring(forProposedRange _: NSRange, actualRange: NSRangePointer?)
    -> NSAttributedString?
  {
    actualRange?.pointee = NSRange(location: NSNotFound, length: 0)
    return nil
  }

  func validAttributesForMarkedText() -> [NSAttributedString.Key] {
    []
  }

  func firstRect(forCharacterRange _: NSRange, actualRange: NSRangePointer?) -> NSRect {
    actualRange?.pointee = NSRange(location: NSNotFound, length: 0)
    return .zero
  }

  func characterIndex(for _: NSPoint) -> Int {
    0
  }
}

@MainActor
private final class MonitorDeliveryWindow: NSWindow {
  var deliveries = 0
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown { deliveries += 1 }
  }
}
