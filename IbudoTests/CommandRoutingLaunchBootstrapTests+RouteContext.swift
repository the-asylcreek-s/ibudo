import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell

extension CommandRoutingLaunchBootstrapTests {
  func testDefaultPaneFocusBindingFiresFromFocusedDiffPaneButNotFromNativeTextInput() throws {
    let previousCoordinator = AppShellRouteContextProvider.focusTransitionCoordinator
    AppShellRouteContextProvider.focusTransitionCoordinator = nil
    AppShellRouteContextProvider.isCommandPaletteOpen = { false }
    AppShellRouteContextProvider.isComposerFocused = { false }
    defer { AppShellRouteContextProvider.focusTransitionCoordinator = previousCoordinator }

    let pane = PaneActionContext(id: "diff-1", index: 0, kind: .diff, title: "Diff")
    let actionContext = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Tab"),
      keyboardOwnerPane: pane, selectedPane: pane, deliveryTargetPane: pane)
    let router = ShortcutRouter(
      map: EffectiveShortcutMap.build(
        keymap: .defaults, registry: try ActionRegistry.builtIns()
      ).map)
    let event = keyEvent(
      characters: "\u{F703}", modifierFlags: [.command, .option], keyCode: 124)
    let keyEvent = ShortcutKeyEvent(shortcut: Shortcut("cmd-option-right"), isTextInput: false)

    func decision(firstResponder: NSResponder?) -> ShortcutRouteDecision {
      router.route(
        keyEvent,
        context: AppShellRouteContextProvider.routeContext(
          for: event, currentActionContext: { actionContext },
          firstResponder: firstResponder, focusedWindowID: nil))
    }

    guard case .dispatch(let request, _) = decision(firstResponder: nil) else {
      return XCTFail("Cmd-Option-Right must dispatch from a focused Diff pane")
    }
    XCTAssertEqual(request.id, "pane.focus_right")
    XCTAssertEqual(decision(firstResponder: NSTextView()), .appKitPassthrough)
  }

  func testAKeyInThePopupDoesNotRunItsBindingOnTheMainWindow() throws {
    let counter = DispatchCounter()
    let runtime = try runtimeWithCountingAction(
      actionID: "test.background", shortcut: Shortcut("cmd-t"), context: .workspace,
      counter: counter)
    defer { CommandRoutingLaunchBootstrap.resetForTesting() }
    let popup = PanePopupPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100))
    let event = keyEvent(
      characters: "t", modifierFlags: .command, keyCode: 17, windowNumber: popup.windowNumber)

    let consumed = CommandRoutingLaunchBootstrap.dispatchNativeKeyEquivalent(
      event: event, keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-t"), isTextInput: false),
      runtime: runtime,
      routeContext: AppShellRouteContextProvider.freshRouteContext(for: event))

    XCTAssertTrue(consumed)
    XCTAssertEqual(counter.count, 0)
  }

  /// The route used while another Mac's workspace is shown.
  func testTerminalShortcutsStayOffWhileAPanelHasTheKeyboard() {
    let previousCoordinator = AppShellRouteContextProvider.focusTransitionCoordinator
    AppShellRouteContextProvider.focusTransitionCoordinator = nil
    AppShellRouteContextProvider.isCommandPaletteOpen = { false }
    AppShellRouteContextProvider.isComposerFocused = { false }
    defer { AppShellRouteContextProvider.focusTransitionCoordinator = previousCoordinator }
    let pane = PaneActionContext(id: "term-1", index: 0, kind: .terminal, title: "Terminal")
    let actionContext = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Tab"),
      keyboardOwnerPane: pane, selectedPane: pane, deliveryTargetPane: pane)
    final class PanelView: NSView, PanelKeyboardHost {}

    func route(from responder: NSResponder) -> ShortcutRouteContext {
      AppShellRouteContextProvider.routeContext(
        for: keyEvent(characters: "\r", modifierFlags: [.command], keyCode: 36),
        currentActionContext: { actionContext }, firstResponder: responder, focusedWindowID: nil)
    }

    XCTAssertTrue(route(from: NSView()).terminalFocused)
    XCTAssertFalse(route(from: PanelView()).terminalFocused)
    XCTAssertFalse(route(from: PanelView()).paneKeyboardFocused)
  }

  func testRouteContextDiagnosticsRecordNativeInputOwnershipFacts() throws {
    let firstResponder = MarkedNativeInputResponder()
    firstResponder.setMarkedText(
      "",
      selectedRange: NSRange(location: 0, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0)
    )
    let pane = PaneActionContext(
      id: "pane-1",
      index: 0,
      kind: .filePreview,
      title: "Preview"
    )
    let actionContext = ActionContextSnapshot(
      focusedWindowID: "window-1",
      modalState: "test.modal",
      keyboardOwnerPane: pane,
      selectedPane: pane,
      deliveryTargetPane: pane,
      lastTerminalLikePane: TerminalLikeActionContext(id: "pane-2")
    )

    let window = NSWindow()
    let host = CommandPaletteKeyboardHostView()
    host.isOpen = { true }
    window.contentView = host
    AppShellRouteContextProvider.isCommandPaletteOpen = { true }
    AppShellRouteContextProvider.isComposerFocused = { false }
    let previousFocusTransitionCoordinator = AppShellRouteContextProvider.focusTransitionCoordinator
    AppShellRouteContextProvider.focusTransitionCoordinator = nil
    defer {
      AppShellRouteContextProvider.isCommandPaletteOpen = { false }
      AppShellRouteContextProvider.isComposerFocused = { false }
      AppShellRouteContextProvider.focusTransitionCoordinator = previousFocusTransitionCoordinator
    }

    let context = AppShellRouteContextProvider.routeContext(
      for: keyEvent(characters: "x", modifierFlags: [], keyCode: 7, windowNumber: window.windowNumber, timestamp: 88.5),
      currentActionContext: { actionContext },
      firstResponder: firstResponder,
      focusedWindowID: "window-1",
      windowHasModalSurface: false
    )

    XCTAssertTrue(context.commandPaletteOpen)
    XCTAssertFalse(context.paneKeyboardFocused)
    XCTAssertFalse(context.terminalFocused)
    XCTAssertFalse(context.nativeTextInputFocused)
    XCTAssertTrue(context.firstResponderHasMarkedText)
  }

  func testRouteContextDiagnosticsFollowChangesAndShortcutsNotEveryPlainKey() throws {
    let previousCoordinator = AppShellRouteContextProvider.focusTransitionCoordinator
    let previousRecorder = AppShellRouteContextProvider.recordRouteContextDiagnostics
    AppShellRouteContextProvider.focusTransitionCoordinator = nil
    AppShellRouteContextProvider.isCommandPaletteOpen = { false }
    AppShellRouteContextProvider.isComposerFocused = { false }
    AppShellRouteContextProvider.resetRouteContextMemoForTesting()
    var recorded = 0
    AppShellRouteContextProvider.recordRouteContextDiagnostics = { _ in recorded += 1 }
    defer {
      AppShellRouteContextProvider.focusTransitionCoordinator = previousCoordinator
      AppShellRouteContextProvider.recordRouteContextDiagnostics = previousRecorder
      AppShellRouteContextProvider.resetRouteContextMemoForTesting()
    }
    let pane = PaneActionContext(id: "term-1", index: 0, kind: .terminal, title: "Terminal")
    let actionContext = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Tab"),
      keyboardOwnerPane: pane, selectedPane: pane, deliveryTargetPane: pane)
    func route(_ event: NSEvent, responder: NSResponder? = nil) {
      _ = AppShellRouteContextProvider.routeContext(
        for: event, currentActionContext: { actionContext }, firstResponder: responder,
        focusedWindowID: nil)
    }

    route(keyEvent(characters: "a", modifierFlags: [], keyCode: 0))
    XCTAssertEqual(recorded, 1, "the first key records the state")
    route(keyEvent(characters: "b", modifierFlags: [.shift], keyCode: 11))
    route(keyEvent(characters: "c", modifierFlags: [], keyCode: 8))
    XCTAssertEqual(recorded, 1, "plain keys that change nothing add no span")
    route(keyEvent(characters: "c", modifierFlags: [.command], keyCode: 8))
    XCTAssertEqual(recorded, 2, "a chord can be a shortcut")
    route(keyEvent(characters: "d", modifierFlags: [], keyCode: 2), responder: NSTextView())
    XCTAssertEqual(recorded, 3, "moving the first responder changes the state")
  }

  func testRouteContextOfOneKeystrokeIsSharedUntilAskedFresh() throws {
    let previousCoordinator = AppShellRouteContextProvider.focusTransitionCoordinator
    let previousContext = AppShellRouteContextProvider.currentActionContext
    let previousRecorder = AppShellRouteContextProvider.recordRouteContextDiagnostics
    AppShellRouteContextProvider.focusTransitionCoordinator = nil
    AppShellRouteContextProvider.isCommandPaletteOpen = { false }
    AppShellRouteContextProvider.isComposerFocused = { false }
    AppShellRouteContextProvider.recordRouteContextDiagnostics = { _ in }
    AppShellRouteContextProvider.resetRouteContextMemoForTesting()
    var reads = 0
    AppShellRouteContextProvider.currentActionContext = {
      reads += 1
      return ActionContextSnapshot()
    }
    defer {
      AppShellRouteContextProvider.focusTransitionCoordinator = previousCoordinator
      AppShellRouteContextProvider.currentActionContext = previousContext
      AppShellRouteContextProvider.recordRouteContextDiagnostics = previousRecorder
      AppShellRouteContextProvider.resetRouteContextMemoForTesting()
    }
    let event = keyEvent(characters: "k", modifierFlags: [.command], keyCode: 40, timestamp: 501.25)

    _ = AppShellRouteContextProvider.routeContext(for: event)
    _ = AppShellRouteContextProvider.routeContext(for: event)
    XCTAssertEqual(reads, 1, "the terminal host, the monitor and the menu share one answer")
    _ = AppShellRouteContextProvider.freshRouteContext(for: event)
    XCTAssertEqual(reads, 2, "asking after a dispatch reads focus again")
    _ = AppShellRouteContextProvider.routeContext(
      for: keyEvent(characters: "k", modifierFlags: [.command], keyCode: 40, timestamp: 502))
    XCTAssertEqual(reads, 3, "the next keystroke is a new question")
    let untimed = keyEvent(characters: "k", modifierFlags: [.command], keyCode: 40)
    _ = AppShellRouteContextProvider.routeContext(for: untimed)
    _ = AppShellRouteContextProvider.routeContext(for: untimed)
    XCTAssertEqual(reads, 5, "an event without a timestamp is never shared")
  }

  func testRouteContextUsesNativeInputOwnerWhilePreservingSelectedTerminalContext() throws {
    let firstResponder = MarkedNativeInputResponder()
    let pane = PaneActionContext(
      id: "pane-1",
      index: 0,
      kind: .terminal,
      title: "Terminal"
    )
    let actionContext = ActionContextSnapshot(
      focusedWindowID: "window-1",
      keyboardOwnerPane: pane,
      selectedPane: pane,
      deliveryTargetPane: pane,
      lastTerminalLikePane: TerminalLikeActionContext(id: "pane-1")
    )

    let context = AppShellRouteContextProvider.routeContext(
      for: keyEvent(characters: "x", modifierFlags: [], keyCode: 7, timestamp: 89.5),
      currentActionContext: { actionContext },
      firstResponder: firstResponder,
      focusedWindowID: "window-1",
      windowHasModalSurface: false
    )

    XCTAssertFalse(context.terminalFocused)
    XCTAssertFalse(context.paneKeyboardFocused)
    XCTAssertTrue(context.nativeTextInputFocused)
    XCTAssertNil(context.actionContext.keyboardOwnerPane)
    XCTAssertEqual(context.actionContext.selectedPane?.id, "pane-1")
    XCTAssertEqual(context.actionContext.deliveryTargetPane?.id, "pane-1")
    XCTAssertEqual(context.actionContext.lastTerminalLikePane?.id, "pane-1")
  }

  func testLifecycleCancellationInvalidatesStaleTimeoutCallbackSynchronously() throws {
    let counter = DispatchCounter()
    let scheduler = ManualLeaderTimeoutScheduler()
    let actionID = ActionID("pane.focus_right")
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
    let registry = try ActionRegistry(descriptors: [
      actionDescriptor(id: actionID, counter: counter, context: .workspace)
    ])
    let runtime = CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: keymap),
      registry: registry,
      leaderTimeoutScheduler: scheduler
    )
    runtime.leaderRoutingState.installLifecycleCancellation(router: runtime.router)

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: ",", modifierFlags: [.control], keyCode: 43, timestamp: 84),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
      runtime: runtime,
      routeContext: ShortcutRouteContext(
        activeContexts: [.workspace],
        actionContext: ActionContextSnapshot()
      )
    )

    NotificationCenter.default.post(
      name: NSApplication.didResignActiveNotification,
      object: NSApp
    )
    XCTAssertTrue(scheduler.scheduledTimeouts[0].handle.isCancelled)

    scheduler.fireTimeout(at: 0)
    XCTAssertEqual(counter.count, 0)
  }
}

private final class MarkedNativeInputResponder: NSResponder, @preconcurrency NSTextInputClient {
  private var currentMarkedRange = NSRange(location: NSNotFound, length: 0)
  private var currentSelectedRange = NSRange(location: 0, length: 0)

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
