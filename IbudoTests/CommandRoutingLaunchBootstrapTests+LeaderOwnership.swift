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
  func testLeaderStaleFocusCancellationRoutesCurrentTerminalKey() throws {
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
    let workspaceContext = ShortcutRouteContext(
      activeContexts: [.workspace],
      actionContext: ActionContextSnapshot(focusedWindowID: "window-1")
    )
    let terminalContext = ShortcutRouteContext(
      activeContexts: [.terminalPane, .workspaceTab, .workspace],
      terminalFocused: true,
      actionContext: ActionContextSnapshot(focusedWindowID: "window-2")
    )
    let terminalEvent = keyEvent(characters: "x", modifierFlags: [], keyCode: 7, timestamp: 83.5)

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: ",", modifierFlags: [.control], keyCode: 43, timestamp: 82.5),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
      runtime: runtime,
      routeContext: workspaceContext
    )
    let decision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: terminalEvent,
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("x"), isTextInput: true),
      runtime: runtime,
      routeContext: terminalContext
    )

    XCTAssertEqual(decision, .terminalPassthrough)
    XCTAssertTrue(scheduler.scheduledTimeouts[0].handle.isCancelled)
    XCTAssertFalse(
      CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(terminalEvent))

    scheduler.fireTimeout(at: 0)
    XCTAssertEqual(counter.count, 0)
  }

  func testLeaderFollowUpAfterNativeInputTakeoverPassesToNativeInput() throws {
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
    let workspaceContext = ShortcutRouteContext(
      activeContexts: [.workspace],
      actionContext: ActionContextSnapshot(focusedWindowID: "window-1")
    )
    let nativeInputContext = ShortcutRouteContext(
      activeContexts: [.workspace],
      nativeTextInputFocused: true,
      actionContext: ActionContextSnapshot(focusedWindowID: "window-1")
    )

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: ",", modifierFlags: [.control], keyCode: 43, timestamp: 85),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
      runtime: runtime,
      routeContext: workspaceContext
    )
    let takeoverDecision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: "x", modifierFlags: [], keyCode: 7, timestamp: 86),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("x"), isTextInput: true),
      runtime: runtime,
      routeContext: nativeInputContext
    )

    XCTAssertEqual(takeoverDecision, .nativeInputPassthrough)
    XCTAssertTrue(scheduler.scheduledTimeouts[0].handle.isCancelled)
    XCTAssertEqual(counter.count, 0)
  }

  func testLeaderFollowUpAfterCommandPaletteTakeoverStaysWithCommandPalette() throws {
    let counter = DispatchCounter()
    let scheduler = ManualLeaderTimeoutScheduler()
    let actionID = ActionID("pane.focus_right")
    let keymap = IbudoKeymap(
      bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["escape"]),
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
    let workspaceContext = ShortcutRouteContext(
      activeContexts: [.workspace],
      actionContext: ActionContextSnapshot(focusedWindowID: "window-1")
    )
    let commandPaletteContext = ShortcutRouteContext(
      activeContexts: [.workspace, .commandPalette],
      commandPaletteOpen: true,
      actionContext: ActionContextSnapshot(focusedWindowID: "window-1")
    )

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: ",", modifierFlags: [.control], keyCode: 43, timestamp: 86.1),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
      runtime: runtime,
      routeContext: workspaceContext
    )
    let takeoverDecision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: "\u{1b}", modifierFlags: [], keyCode: 53, timestamp: 86.2),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut(ShortcutKeyName.escape), isTextInput: false),
      runtime: runtime,
      routeContext: commandPaletteContext
    )

    XCTAssertEqual(takeoverDecision, .handled(.commandPalette))
    XCTAssertTrue(scheduler.scheduledTimeouts[0].handle.isCancelled)
    XCTAssertEqual(counter.count, 0)
  }

  func testLeaderFollowUpAfterComposerTakeoverStaysWithComposer() throws {
    let counter = DispatchCounter()
    let scheduler = ManualLeaderTimeoutScheduler()
    let actionID = ActionID("pane.focus_right")
    let keymap = IbudoKeymap(
      bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["escape"]),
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
    let workspaceContext = ShortcutRouteContext(
      activeContexts: [.workspace],
      actionContext: ActionContextSnapshot(focusedWindowID: "window-1")
    )
    let composerContext = ShortcutRouteContext(
      activeContexts: [.workspace, .composer],
      composerFocused: true,
      actionContext: ActionContextSnapshot(focusedWindowID: "window-1")
    )

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: ",", modifierFlags: [.control], keyCode: 43, timestamp: 86.3),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
      runtime: runtime,
      routeContext: workspaceContext
    )
    let takeoverDecision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: "\u{1b}", modifierFlags: [], keyCode: 53, timestamp: 86.4),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut(ShortcutKeyName.escape), isTextInput: false),
      runtime: runtime,
      routeContext: composerContext
    )

    XCTAssertEqual(takeoverDecision, .nativeInputPassthrough)
    XCTAssertTrue(scheduler.scheduledTimeouts[0].handle.isCancelled)
    XCTAssertEqual(counter.count, 0)
  }

  func testLeaderTimeoutCancelsWhenCurrentContextIsTakenOver() throws {
    let immediateCounter = DispatchCounter()
    let longerCounter = DispatchCounter()
    let scheduler = ManualLeaderTimeoutScheduler()
    let immediateActionID = ActionID("pane.focus_left")
    let longerActionID = ActionID("pane.focus_right")
    let keymap = IbudoKeymap(
      bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["x"]),
            value: .action(immediateActionID, payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["x", "c"]),
            value: .action(longerActionID, payload: [:])
          )),
      ]
    )
    let registry = try ActionRegistry(descriptors: [
      actionDescriptor(id: immediateActionID, counter: immediateCounter, context: .workspace),
      actionDescriptor(id: longerActionID, counter: longerCounter, context: .workspace),
    ])
    let runtime = CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: keymap),
      registry: registry,
      leaderTimeoutScheduler: scheduler
    )
    let workspaceContext = ShortcutRouteContext(
      activeContexts: [.workspace],
      actionContext: ActionContextSnapshot(focusedWindowID: "window-1")
    )
    var currentContext = workspaceContext

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: ",", modifierFlags: [.control], keyCode: 43, timestamp: 87),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
      runtime: runtime,
      routeContext: workspaceContext,
      pendingCancellationContext: { currentContext }
    )
    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: "x", modifierFlags: [], keyCode: 7, timestamp: 88),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("x"), isTextInput: true),
      runtime: runtime,
      routeContext: workspaceContext,
      pendingCancellationContext: { currentContext }
    )

    currentContext = ShortcutRouteContext(
      activeContexts: [.workspace],
      commandPaletteOpen: true,
      actionContext: ActionContextSnapshot(focusedWindowID: "window-1")
    )
    scheduler.fireTimeout(at: 1)

    XCTAssertEqual(immediateCounter.count, 0)
    XCTAssertEqual(longerCounter.count, 0)
  }

  func testNativeLeaderTimeoutCancelsWhenCurrentContextIsTakenOver() throws {
    let immediateCounter = DispatchCounter()
    let longerCounter = DispatchCounter()
    let scheduler = ManualLeaderTimeoutScheduler()
    let immediateActionID = ActionID("pane.focus_left")
    let longerActionID = ActionID("pane.focus_right")
    let keymap = IbudoKeymap(
      bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["x"]),
            value: .action(immediateActionID, payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["x", "c"]),
            value: .action(longerActionID, payload: [:])
          )),
      ]
    )
    let registry = try ActionRegistry(descriptors: [
      actionDescriptor(id: immediateActionID, counter: immediateCounter, context: .workspace),
      actionDescriptor(id: longerActionID, counter: longerCounter, context: .workspace),
    ])
    let runtime = CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: keymap),
      registry: registry,
      leaderTimeoutScheduler: scheduler
    )
    let workspaceContext = ShortcutRouteContext(
      activeContexts: [.workspace],
      actionContext: ActionContextSnapshot(focusedWindowID: "window-1")
    )
    var currentContext = workspaceContext

    _ = CommandRoutingLaunchBootstrap.dispatchNativeKeyEquivalent(
      event: keyEvent(characters: ",", modifierFlags: [.control], keyCode: 43, timestamp: 87.1),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
      runtime: runtime,
      routeContext: workspaceContext,
      pendingCancellationContext: { currentContext }
    )
    _ = CommandRoutingLaunchBootstrap.dispatchNativeKeyEquivalent(
      event: keyEvent(characters: "x", modifierFlags: [], keyCode: 7, timestamp: 87.2),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("x"), isTextInput: true),
      runtime: runtime,
      routeContext: workspaceContext,
      pendingCancellationContext: { currentContext }
    )

    currentContext = ShortcutRouteContext(
      activeContexts: [.workspace],
      commandPaletteOpen: true,
      actionContext: ActionContextSnapshot(focusedWindowID: "window-1")
    )
    scheduler.fireTimeout(at: 1)

    XCTAssertEqual(immediateCounter.count, 0)
    XCTAssertEqual(longerCounter.count, 0)
  }

  func testLeaderTimeoutCancelsWhenShortcutRecorderTakesOver() throws {
    let immediateCounter = DispatchCounter()
    let longerCounter = DispatchCounter()
    let scheduler = ManualLeaderTimeoutScheduler()
    let immediateActionID = ActionID("pane.focus_left")
    let longerActionID = ActionID("pane.focus_right")
    let keymap = IbudoKeymap(
      bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["x"]),
            value: .action(immediateActionID, payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["x", "c"]),
            value: .action(longerActionID, payload: [:])
          )),
      ]
    )
    let registry = try ActionRegistry(descriptors: [
      actionDescriptor(id: immediateActionID, counter: immediateCounter, context: .workspace),
      actionDescriptor(id: longerActionID, counter: longerCounter, context: .workspace),
    ])
    let runtime = CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: keymap),
      registry: registry,
      leaderTimeoutScheduler: scheduler
    )
    let workspaceContext = ShortcutRouteContext(
      activeContexts: [.workspace],
      actionContext: ActionContextSnapshot(focusedWindowID: "window-1")
    )
    var currentContext = workspaceContext

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: ",", modifierFlags: [.control], keyCode: 43, timestamp: 88.1),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
      runtime: runtime,
      routeContext: workspaceContext,
      pendingCancellationContext: { currentContext }
    )
    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: "x", modifierFlags: [], keyCode: 7, timestamp: 88.2),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("x"), isTextInput: true),
      runtime: runtime,
      routeContext: workspaceContext,
      pendingCancellationContext: { currentContext }
    )

    currentContext = ShortcutRouteContext(
      activeContexts: [.workspace],
      shortcutRecorderActive: true,
      actionContext: ActionContextSnapshot(focusedWindowID: "window-1")
    )
    scheduler.fireTimeout(at: 1)

    XCTAssertEqual(immediateCounter.count, 0)
    XCTAssertEqual(longerCounter.count, 0)
  }

  func testInstalledLeaderTimeoutCancellationObservesProviderTakeoverState() throws {
    let immediateCounter = DispatchCounter()
    let longerCounter = DispatchCounter()
    let scheduler = ManualLeaderTimeoutScheduler()
    let immediateActionID = ActionID("pane.focus_left")
    let longerActionID = ActionID("pane.focus_right")
    let keymap = IbudoKeymap(
      bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["x"]),
            value: .action(immediateActionID, payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["x", "c"]),
            value: .action(longerActionID, payload: [:])
          )),
      ]
    )
    let registry = try ActionRegistry(descriptors: [
      actionDescriptor(id: immediateActionID, counter: immediateCounter, context: .workspace),
      actionDescriptor(id: longerActionID, counter: longerCounter, context: .workspace),
    ])
    let runtime = CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: keymap),
      registry: registry,
      leaderTimeoutScheduler: scheduler
    )
    let store = CommandRoutingMonitorStore()
    var createdMonitor: FakeCommandRoutingMonitor?
    var modalActive = false
    var composerFocused = false
    AppShellRouteContextProvider.currentActionContext = {
      ActionContextSnapshot(
        focusedWindowID: "window-1",
        modalState: modalActive ? "test.modal" : nil
      )
    }
    AppShellRouteContextProvider.isComposerFocused = { composerFocused }
    defer {
      AppShellRouteContextProvider.currentActionContext = { ActionContextSnapshot() }
      AppShellRouteContextProvider.isComposerFocused = { false }
    }

    CommandRoutingLaunchBootstrap.install(
      runtime: runtime,
      monitorStore: store,
      makeMonitor: { route, eventFilter in
        let monitor = FakeCommandRoutingMonitor(route: route, eventFilter: eventFilter)
        createdMonitor = monitor
        return monitor
      }
    )
    let monitor = try XCTUnwrap(createdMonitor)

    _ = monitor.route(
      event: keyEvent(characters: ",", modifierFlags: [.control], keyCode: 43, timestamp: 88.3),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false)
    )
    _ = monitor.route(
      event: keyEvent(characters: "x", modifierFlags: [], keyCode: 7, timestamp: 88.4),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("x"), isTextInput: true)
    )

    modalActive = true
    composerFocused = true
    scheduler.fireTimeout(at: 1)

    XCTAssertEqual(immediateCounter.count, 0)
    XCTAssertEqual(longerCounter.count, 0)
  }

}
