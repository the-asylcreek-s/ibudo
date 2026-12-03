import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell
@testable import IbudoDebug

extension CommandRoutingLaunchBootstrapTests {
  func testPaletteNativeBridgeConsumesBackgroundActionAndDuplicateMenuDelivery() throws {
    let counter = DispatchCounter()
    let runtime = try runtimeWithCountingAction(
      actionID: "test.background", shortcut: Shortcut("cmd-t"), context: .workspace, counter: counter)
    let window = NSWindow()
    let host = CommandPaletteKeyboardHostView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
    var open = true
    host.isOpen = { open }
    window.contentView = host
    let field = CommandPaletteNSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
    host.addSubview(field)
    field.stringValue = "unchanged"
    defer { CommandRoutingLaunchBootstrap.resetForTesting() }
    let event = try paletteKey("t", code: 17, modifiers: .command, window: window)
    let bridge = NativeShortcutBridge { event in
      CommandRoutingLaunchBootstrap.dispatchNativeKeyEquivalent(
        event: event, runtime: runtime,
        routeContext: AppShellRouteContextProvider.routeContext(for: event))
    }
    let menu = NSMenu()
    menu.autoenablesItems = false
    let target = PaletteBackgroundMenuTarget()
    let item = NSMenuItem(title: "Background", action: #selector(PaletteBackgroundMenuTarget.invoke(_:)),
      keyEquivalent: "t")
    item.keyEquivalentModifierMask = .command
    item.target = target
    menu.addItem(item)
    var menuFallbacks = 0
    // Own the keyboard before the search field has acquired first responder.
    XCTAssertTrue(bridge.handleKeyEquivalent(event) { menuFallbacks += 1; return menu.performKeyEquivalent(with: event) })
    XCTAssertTrue(window.makeFirstResponder(field))
    XCTAssertTrue(bridge.handleKeyEquivalent(event) { menuFallbacks += 1; return menu.performKeyEquivalent(with: event) })
    XCTAssertTrue(CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(event))
    XCTAssertEqual(counter.count, 0)
    XCTAssertEqual(field.stringValue, "unchanged")
    XCTAssertEqual(menuFallbacks, 0)
    XCTAssertEqual(target.calls, 0)

    open = false
    let next = try paletteKey("t", code: 17, modifiers: .command, window: window)
    XCTAssertTrue(bridge.handleKeyEquivalent(next) { menuFallbacks += 1; return menu.performKeyEquivalent(with: event) })
    XCTAssertEqual(counter.count, 1)
  }

  func testNativePaletteEditingAndActionsAreDeliveredOnceWithoutMenuFallback() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(configuration: bootstrapResult(keymap: .defaults))
    let window = NSWindow()
    let host = CommandPaletteKeyboardHostView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
    host.isOpen = { true }
    window.contentView = host
    let field = CommandPaletteNSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
    host.addSubview(field)
    XCTAssertTrue(window.makeFirstResponder(field))
    var actions = 0
    field.onActions = { actions += 1 }
    defer { CommandRoutingLaunchBootstrap.resetForTesting() }
    for (characters, code, modifiers) in [("x", UInt16(7), NSEvent.ModifierFlags()),
      ("k", UInt16(40), NSEvent.ModifierFlags.command)] {
      let event = try paletteKey(characters, code: code, modifiers: modifiers, window: window)
      for _ in 0..<2 {
        XCTAssertTrue(CommandRoutingLaunchBootstrap.dispatchNativeKeyEquivalent(
          event: event, runtime: runtime, routeContext: AppShellRouteContextProvider.routeContext(for: event)))
      }
    }
    XCTAssertEqual((field.currentEditor() as? NSTextView)?.string, "x")
    XCTAssertEqual(actions, 1)
  }

  func testDiffCommentExemptionCannotOutrankPaletteOwnership() throws {
    let counter = DispatchCounter()
    let runtime = try runtimeWithCountingAction(actionID: "test.background",
      shortcut: Shortcut("cmd-return"), context: .workspace, counter: counter)
    runtime.diffCommentKeyboardOwnership.owns = { _ in true }
    let window = NSWindow()
    let host = CommandPaletteKeyboardHostView()
    host.isOpen = { true }
    window.contentView = host
    let event = try paletteKey("\r", code: 36, modifiers: .command, window: window)
    defer { CommandRoutingLaunchBootstrap.resetForTesting() }
    let decision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(event: event,
      keyEvent: try XCTUnwrap(ShortcutEventAdapter.keyEvent(from: event)), runtime: runtime,
      routeContext: AppShellRouteContextProvider.routeContext(for: event))
    XCTAssertEqual(decision, .handled(.commandPalette))
    XCTAssertEqual(counter.count, 0)
  }

  func testInstalledMonitorDeliversRootAndNestedControlsOnce() throws {
    for nested in [false, true] {
      let runtime = try CommandRoutingLaunchBootstrap.runtime(configuration: bootstrapResult(keymap: .defaults))
      let window = NSWindow()
      let host = CommandPaletteKeyboardHostView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
      host.isOpen = { true }
      window.contentView = host
      var navigation = 0
      var submits = 0
      var escapes = 0
      var tabs = 0
      let field: CommandPaletteFocusableNSTextField
      let coordinator: NSObject & NSTextFieldDelegate
      if nested {
        let child = CommandPaletteActionListNSTextField()
        child.onNavigation = { _ in navigation += 1 }
        field = child
        coordinator = CommandPaletteActionListSearchField(text: .constant(""), onTextChange: { _ in },
          onSubmit: { submits += 1 }, onEscape: { escapes += 1 },
          onNavigation: { _ in navigation += 1 }).makeCoordinator()
      } else {
        let root = CommandPaletteNSTextField()
        root.onNavigation = { _ in navigation += 1 }
        field = root
        coordinator = CommandPaletteSearchField(text: .constant(""), onTextChange: { _ in },
          onSubmit: { submits += 1 }, onEscape: { escapes += 1 }, onTab: { tabs += 1 },
          onNavigation: { _ in navigation += 1 }, onActions: {}).makeCoordinator()
      }
      field.delegate = coordinator
      field.frame = NSRect(x: 0, y: 0, width: 200, height: 24)
      host.addSubview(field)
      XCTAssertTrue(window.makeFirstResponder(field))
      let editor = try XCTUnwrap(field.currentEditor())
      let monitor = AppShortcutMonitor { event, keyEvent in
        CommandRoutingLaunchBootstrap.dispatchShortcutEvent(event: event, keyEvent: keyEvent,
          runtime: runtime, routeContext: AppShellRouteContextProvider.routeContext(for: event))
      }
      monitor.install()
      defer { monitor.uninstall(); CommandRoutingLaunchBootstrap.resetForTesting() }
      for modifiers: NSEvent.ModifierFlags in [[], .option, .command] {
        for (characters, code) in [("\u{F700}", UInt16(126)), ("\u{F701}", UInt16(125))] {
          let before = navigation
          NSApplication.shared.sendEvent(try paletteKey(characters, code: code,
            modifiers: modifiers, window: window))
          XCTAssertEqual(navigation, before + 1, "nested=\(nested) code=\(code) modifiers=\(modifiers.rawValue)")
        }
      }
      for modifiers: NSEvent.ModifierFlags in [[], .shift] {
        // AppKit sends shift-Tab as the back-tab character.
        let characters = modifiers.contains(.shift) ? "\u{19}" : "\t"
        NSApplication.shared.sendEvent(try paletteKey(characters, code: 48, modifiers: modifiers, window: window))
        XCTAssertIdentical(window.firstResponder, editor)
      }
      NSApplication.shared.sendEvent(try paletteKey("\r", code: 36, modifiers: [], window: window))
      NSApplication.shared.sendEvent(try paletteKey("\u{1b}", code: 53, modifiers: [], window: window))
      XCTAssertEqual(navigation, 6)
      // The root field's Tab enters a scope; shift-Tab and the action list's Tab are swallowed.
      XCTAssertEqual(tabs, nested ? 0 : 1, "nested=\(nested)")
      XCTAssertEqual(submits, 1)
      XCTAssertEqual(escapes, 1)
      withExtendedLifetime(coordinator) {}
    }
  }

  func testInstalledMonitorDeliversTabToTheRootFieldTabHandler() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(configuration: bootstrapResult(keymap: .defaults))
    let window = NSWindow()
    let host = CommandPaletteKeyboardHostView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
    host.isOpen = { true }
    window.contentView = host
    var tabs = 0
    let field = CommandPaletteNSTextField()
    let coordinator = CommandPaletteSearchField(text: .constant(""), onTextChange: { _ in },
      onSubmit: {}, onEscape: {}, onTab: { tabs += 1 }, onNavigation: { _ in }, onActions: {}).makeCoordinator()
    field.delegate = coordinator
    field.frame = NSRect(x: 0, y: 0, width: 200, height: 24)
    host.addSubview(field)
    XCTAssertTrue(window.makeFirstResponder(field))
    let monitor = AppShortcutMonitor { event, keyEvent in
      CommandRoutingLaunchBootstrap.dispatchShortcutEvent(event: event, keyEvent: keyEvent,
        runtime: runtime, routeContext: AppShellRouteContextProvider.routeContext(for: event))
    }
    monitor.install()
    defer { monitor.uninstall(); CommandRoutingLaunchBootstrap.resetForTesting() }
    NSApplication.shared.sendEvent(try paletteKey("\t", code: 48, modifiers: [], window: window))
    XCTAssertEqual(tabs, 1)
    withExtendedLifetime(coordinator) {}
  }

  func testInstalledPaletteEditorReceivesControlAndCompositionEvents() throws {
    let counter = DispatchCounter()
    let runtime = try runtimeWithCountingAction(actionID: "test.background",
      shortcut: Shortcut("ctrl-a"), context: .workspace, counter: counter)
    let window = PaletteSpecEditingWindow()
    let host = CommandPaletteKeyboardHostView()
    host.isOpen = { true }
    window.contentView = host
    let field = CommandPaletteNSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
    host.addSubview(field)
    XCTAssertTrue(window.makeFirstResponder(field))
    let store = CommandRoutingMonitorStore()
    CommandRoutingLaunchBootstrap.install(runtime: runtime, mainWindow: window, monitorStore: store,
      windowNumberProvider: { window.windowNumber })
    NativeShortcutBridge.install { event in
      CommandRoutingLaunchBootstrap.dispatchNativeKeyEquivalent(event: event, runtime: runtime,
        routeContext: AppShellRouteContextProvider.routeContext(for: event))
    }
    defer {
      (store.monitor as? AppShortcutMonitor)?.uninstall()
      NativeShortcutBridge.install { _ in false }
      CommandRoutingLaunchBootstrap.resetForTesting()
    }
    for marked in [false, true] {
      window.editor.marked = marked
      let inputs: [(String, UInt16, NSEvent.ModifierFlags)] = marked
        ? [("a", 0, .control), ("\t", 48, []), ("\r", 36, []), ("", 255, .control)]
        : [("a", 0, .control), ("e", 14, .control)]
      for (characters, code, modifiers) in inputs {
        let event = try paletteKey(characters, code: code, modifiers: modifiers, window: window)
        let before = window.editor.events.count
        NSApp.sendEvent(event)
        XCTAssertTrue(window.performKeyEquivalent(with: event))
        XCTAssertEqual(window.editor.events.count, before + 1, "marked=\(marked) code=\(code)")
        XCTAssertIdentical(window.firstResponder, window.editor)
      }
    }
    XCTAssertEqual(counter.count, 0)
  }

  func testInstalledNativeWindowBlocksMenuAndAllowsClosedFallback() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(configuration: bootstrapResult(keymap: .defaults))
    let window = NSWindow()
    let host = CommandPaletteKeyboardHostView()
    var open = true
    host.isOpen = { open }
    window.contentView = host
    let menu = NSMenu()
    menu.autoenablesItems = false
    let target = PaletteBackgroundMenuTarget()
    let item = NSMenuItem(title: "Background", action: #selector(PaletteBackgroundMenuTarget.invoke(_:)),
      keyEquivalent: "j")
    item.keyEquivalentModifierMask = [.command, .option, .control]
    item.target = target
    menu.addItem(item)
    NativeShortcutBridge.install { event in
      CommandRoutingLaunchBootstrap.dispatchNativeKeyEquivalent(event: event, runtime: runtime,
        routeContext: AppShellRouteContextProvider.routeContext(for: event))
    }
    defer {
      NativeShortcutBridge.install { _ in false }
      CommandRoutingLaunchBootstrap.resetForTesting()
    }
    func deliver(_ event: NSEvent) -> Bool {
      window.performKeyEquivalent(with: event) || menu.performKeyEquivalent(with: event)
    }
    let event = try paletteKey("j", code: 38, modifiers: [.command, .option, .control], window: window)
    XCTAssertTrue(deliver(event))
    XCTAssertEqual(target.calls, 0)
    open = false
    XCTAssertTrue(deliver(event))
    XCTAssertEqual(target.calls, 0)
    XCTAssertTrue(deliver(try paletteKey("j", code: 38,
      modifiers: [.command, .option, .control], window: window)))
    XCTAssertEqual(target.calls, 1)
  }

  func testInstalledMonitorPreservesModalDefaultAndCancelControls() throws {
    let counter = DispatchCounter()
    let runtime = try runtimeWithCountingAction(actionID: "test.background",
      shortcut: Shortcut("return"), context: .workspace, counter: counter)
    let window = NSWindow()
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
    window.contentView = view
    let target = PaletteBackgroundMenuTarget()
    for key in ["\r", "\u{1b}"] {
      let button = NSButton(title: "Modal", target: target, action: #selector(PaletteBackgroundMenuTarget.invoke(_:)))
      button.keyEquivalent = key
      button.keyEquivalentModifierMask = []
      view.addSubview(button)
    }
    let context = ShortcutRouteContext(activeContexts: [.workspace], modalState: .active,
      actionContext: ActionContextSnapshot())
    let monitor = AppShortcutMonitor { event, keyEvent in
      CommandRoutingLaunchBootstrap.dispatchShortcutEvent(event: event, keyEvent: keyEvent,
        runtime: runtime, routeContext: context)
    }
    NativeShortcutBridge.install { event in
      CommandRoutingLaunchBootstrap.dispatchNativeKeyEquivalent(event: event, runtime: runtime, routeContext: context)
    }
    // A downstream monitor exercises native window delivery only if the installed router passes it on.
    let delivery = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      _ = window.performKeyEquivalent(with: event)
      return nil
    }
    monitor.install()
    defer {
      monitor.uninstall()
      if let delivery { NSEvent.removeMonitor(delivery) }
      NativeShortcutBridge.install { _ in false }
      CommandRoutingLaunchBootstrap.resetForTesting()
    }
    for (characters, code) in [("\r", UInt16(36)), ("\u{1b}", UInt16(53))] {
      let before = target.calls
      NSApp.sendEvent(try paletteKey(characters, code: code, modifiers: [], window: window))
      XCTAssertEqual(target.calls, before + 1)
    }
    XCTAssertEqual(counter.count, 0)
  }

  func testRawPaletteEventCannotReplayAfterDismissalOrWindowChange() throws {
    for (characters, code) in [("", UInt16(255)), ("t", UInt16(17))] {
      let modifiers: NSEvent.ModifierFlags = characters.isEmpty ? .control : .command
      let runtime = try CommandRoutingLaunchBootstrap.runtime(configuration: bootstrapResult(keymap: .defaults))
      let window = NSWindow()
      let host = CommandPaletteKeyboardHostView()
      var open = true
      host.isOpen = { open }
      window.contentView = host
      var consumedEvents = 0
      var freshEvents = 0
      var freshTimestamp: TimeInterval?
      let downstream = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        if event.timestamp == freshTimestamp { freshEvents += 1 }
        return event
      }
      let store = CommandRoutingMonitorStore()
      CommandRoutingLaunchBootstrap.install(runtime: runtime, mainWindow: window, monitorStore: store,
        windowNumberProvider: { window.windowNumber },
        makeMonitor: { route, eventFilter in
          AppShortcutMonitor(route: { event, keyEvent in
            let decision = route(event, keyEvent)
            if case .handled = decision { consumedEvents += 1 }
            return decision
          }, eventFilter: eventFilter, handleUnadapted: { event in
            let consumed = CommandRoutingLaunchBootstrap.dispatchUnadaptedPaletteEvent(event)
            if consumed { consumedEvents += 1 }
            return consumed
          })
        })
      NativeShortcutBridge.install { event in
        CommandRoutingLaunchBootstrap.dispatchNativeKeyEquivalent(event: event, runtime: runtime,
          routeContext: AppShellRouteContextProvider.routeContext(for: event))
      }
      defer {
        (store.monitor as? AppShortcutMonitor)?.uninstall()
        if let downstream { NSEvent.removeMonitor(downstream) }
        NativeShortcutBridge.install { _ in false }
        CommandRoutingLaunchBootstrap.resetForTesting()
      }
      let event = try paletteKey(characters, code: code, modifiers: modifiers, window: window)
      XCTAssertEqual(ShortcutEventAdapter.keyEvent(from: event) == nil, characters.isEmpty)
      NSApp.sendEvent(event)
      XCTAssertEqual(consumedEvents, 1)
      open = false
      NSApp.sendEvent(event)
      XCTAssertEqual(consumedEvents, 2)
      XCTAssertTrue(window.performKeyEquivalent(with: event))
      let other = NSWindow()
      let replay = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
        modifierFlags: event.modifierFlags, timestamp: event.timestamp, windowNumber: other.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: code))
      NSApp.sendEvent(replay)
      XCTAssertEqual(consumedEvents, 3)
      XCTAssertTrue(other.performKeyEquivalent(with: replay))
      XCTAssertTrue(CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(replay))
      let beforeFreshEvents = consumedEvents
      let fresh = try paletteKey(characters, code: code, modifiers: modifiers, window: other)
      freshTimestamp = fresh.timestamp
      NSApp.sendEvent(fresh)
      XCTAssertEqual(consumedEvents, beforeFreshEvents)
      XCTAssertEqual(freshEvents, 1)
    }
  }

  private func paletteKey(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags,
    window: NSWindow) throws -> NSEvent {
    try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: characters, charactersIgnoringModifiers: characters,
      isARepeat: false, keyCode: code))
  }
}

@MainActor
private final class PaletteBackgroundMenuTarget: NSObject {
  var calls = 0
  @objc func invoke(_ sender: Any?) { calls += 1 }
}

@MainActor
private final class PaletteSpecEditingWindow: NSWindow {
  let editor = PaletteSpecEditor()
  override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
    editor.isFieldEditor = true
    return editor
  }
}

@MainActor
private final class PaletteSpecEditor: NSTextView {
  var marked = false
  var events: [NSEvent] = []
  override func hasMarkedText() -> Bool { marked }
  override func keyDown(with event: NSEvent) { events.append(event) }
}
