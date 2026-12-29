import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import Observation
import XCTest

@testable import IbudoAppShell

extension CommandRoutingLaunchBootstrapTests {
  func testLeaderPresentationObservesRealRoutingAndBelongsToItsWindow() throws {
    let runtime = try leaderPresentationRuntime()
    let state = runtime.leaderRoutingState
    let context = ShortcutRouteContext(
      activeContexts: [.workspace], actionContext: ActionContextSnapshot(focusedWindowID: "window-1"))
    let leader = ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false)
    let prefix = ShortcutKeyEvent(shortcut: Shortcut("g"), isTextInput: true)
    let changes = DispatchCounter()
    withObservationTracking {
      XCTAssertFalse(state.isPending(in: "window-1"))
    } onChange: {
      changes.increment()
    }
    _ = state.previewRoute(router: runtime.router, event: leader, context: context)
    XCTAssertEqual(changes.count, 0)
    XCTAssertFalse(state.isPending(in: "window-1"))
    _ = state.route(router: runtime.router, event: leader, context: context)
    XCTAssertEqual(changes.count, 1)
    XCTAssertTrue(state.isPending(in: "window-1"))
    XCTAssertFalse(state.isPending(in: "window-2"))
    XCTAssertFalse(state.isPending(in: nil))
    _ = state.route(router: runtime.router, event: prefix, context: context)
    XCTAssertTrue(state.isPending(in: "window-1"))
    withObservationTracking {
      XCTAssertTrue(state.isPending(in: "window-1"))
    } onChange: {
      changes.increment()
    }
    _ = state.previewRoute(router: runtime.router, event: prefix, context: context)
    XCTAssertEqual(changes.count, 1)
    XCTAssertTrue(state.isPending(in: "window-1"))
    let completed = state.route(router: runtime.router, event: prefix, context: context)
    XCTAssertEqual(completed.decision, .dispatch(ActionRequest(id: "pane.focus_right"), context.actionContext))
    XCTAssertFalse(state.isPending(in: "window-1"))
    XCTAssertEqual(changes.count, 2)
  }

  func testLeaderPresentationClearsForEscapeUnmatchedAndChangedContext() throws {
    let runtime = try leaderPresentationRuntime()
    let state = runtime.leaderRoutingState
    let context = ShortcutRouteContext(
      activeContexts: [.workspace], actionContext: ActionContextSnapshot(focusedWindowID: "window-1"))
    for ending in ["escape", "z", "context"] {
      _ = state.route(
        router: runtime.router,
        event: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false), context: context)
      XCTAssertTrue(state.isPending(in: "window-1"))
      switch ending {
      case "context":
        _ = state.cancelPendingIfContextChanged(
          router: runtime.router,
          context: ShortcutRouteContext(
            activeContexts: [.workspace],
            actionContext: ActionContextSnapshot(focusedWindowID: "window-2")))
      default:
        _ = state.route(
          router: runtime.router,
          event: ShortcutKeyEvent(shortcut: Shortcut(ending), isTextInput: ending != "escape"),
          context: context)
      }
      XCTAssertFalse(state.isPending(in: "window-1"), ending)
      XCTAssertFalse(state.isPending(in: "window-2"), ending)
      XCTAssertEqual(state.rejectedKeys(in: "window-1"), ending == "z" ? ["z"] : nil, ending)
    }
  }

  func testLeaderPresentationClearsOnApplicationAndKeyWindowCancellation() throws {
    let runtime = try leaderPresentationRuntime()
    let state = runtime.leaderRoutingState
    state.installLifecycleCancellation(router: runtime.router)
    let window = NSWindow(
      contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let context = ShortcutRouteContext(
      activeContexts: [.workspace], actionContext: ActionContextSnapshot(focusedWindowID: "window-1"))
    for notification in [NSApplication.didResignActiveNotification, NSWindow.didBecomeKeyNotification] {
      _ = state.route(
        router: runtime.router,
        event: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false), context: context)
      XCTAssertTrue(state.isPending(in: "window-1"))
      let sender: AnyObject = notification == NSWindow.didBecomeKeyNotification ? window : NSApp
      NotificationCenter.default.post(name: notification, object: sender)
      XCTAssertFalse(state.isPending(in: "window-1"))
    }
  }

  func testLeaderHintsNameTheProgramsUnderOnePrefix() throws {
    func open(_ key: String, _ program: String) -> KeymapBindingEntry {
      .leader(LeaderKeymapBinding(
        context: .workspace, sequence: LeaderSequence(keys: ["o", key]),
        value: .action("program.open", payload: ["program": .string(program)])))
    }
    let runtime = CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(bindingEntries: [open("c", "codex"), open("l", "lazygit")])),
      registry: try ActionRegistry.builtIns())
    let context = ShortcutRouteContext(
      activeContexts: [.workspaceTab, .workspace],
      actionContext: ActionContextSnapshot(focusedWindowID: "window-1"))
    for (keys, isTextInput) in [("ctrl-,", false), ("o", true)] {
      _ = runtime.leaderRoutingState.route(
        router: runtime.router,
        event: ShortcutKeyEvent(shortcut: Shortcut(keys), isTextInput: isTextInput),
        context: context)
    }
    runtime.leaderRoutingState.showHints()

    let presentation = runtime.leaderKeyPresentation(
      in: "window-1",
      programs: [
        TerminalProgram(id: "codex", name: "Codex", command: "codex"),
        TerminalProgram(id: "lazygit", name: "Lazygit", command: "lazygit"),
      ])

    XCTAssertEqual(presentation?.hints.map(\.title), ["Open Codex", "Open Lazygit"])
  }

  private func leaderPresentationRuntime() throws -> CommandRoutingRuntime {
    let actionID = ActionID("pane.focus_right")
    let keymap = IbudoKeymap(bindingEntries: [
      .leader(LeaderKeymapBinding(
        context: .workspace, sequence: LeaderSequence(keys: ["g", "g"]),
        value: .action(actionID, payload: [:])))
    ])
    return CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: keymap),
      registry: try ActionRegistry(descriptors: [
        actionDescriptor(id: actionID, counter: DispatchCounter(), context: .workspace)
      ]))
  }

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
