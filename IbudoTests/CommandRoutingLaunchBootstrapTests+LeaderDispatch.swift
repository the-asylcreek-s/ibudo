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
  func testSSHSecretInsertionLeaderShortcutDispatchesAsyncOnceAndAnnounces() async throws {
    let counter = AsyncDispatchCounter()
    let announced = expectation(description: "bounded announcement")
    var messages: [String] = []
    let keymap = IbudoKeymap(bindingEntries: [
      .leader(
        LeaderKeymapBinding(
          context: .sshPane,
          sequence: LeaderSequence(keys: ["p"]),
          value: .action(SSHSecretInsertionActionID.loginPassword, payload: [:])))
    ])
    let runtime = try secretInsertionRuntime(
      keymap: keymap,
      counter: counter,
      announce: {
        messages.append($0)
        announced.fulfill()
      })
    let context = ShortcutRouteContext(
      activeContexts: [.sshPane],
      paneKeyboardFocused: true,
      terminalFocused: true,
      actionContext: ActionContextSnapshot())

    let leaderDecision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: ",", modifierFlags: [.control], keyCode: 43, timestamp: 10),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
      runtime: runtime,
      routeContext: context)
    let followUpDecision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: "p", modifierFlags: [], keyCode: 35, timestamp: 11),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("p"), isTextInput: true),
      runtime: runtime,
      routeContext: context)

    XCTAssertEqual(leaderDecision, .handled(.leader))
    XCTAssertEqual(
      followUpDecision,
      .dispatch(
        ActionRequest(id: SSHSecretInsertionActionID.loginPassword),
        ActionContextSnapshot()))
    await fulfillment(of: [announced], timeout: 2)
    XCTAssertEqual(counter.asyncCount, 1)
    XCTAssertEqual(counter.syncCount, 0)
    XCTAssertEqual(
      messages,
      ["SSH secret inserted without submitting it. Press Enter when ready."])
  }

  func testCmdTRoutesWorkspaceTabCreateThroughShortcutDispatch() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let registry = try ActionRegistry.builtIns(workspaceTabActions: .storeBacked(store))
    let runtime = CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults),
      registry: registry
    )
    let event = keyEvent(
      characters: "t",
      modifierFlags: [.command],
      keyCode: 17,
      timestamp: 90.0
    )

    let decision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: event,
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-t"), isTextInput: false),
      runtime: runtime,
      routeContext: ShortcutRouteContext(
        activeContexts: [.workspace],
        actionContext: ActionContextSnapshot()
      )
    )

    XCTAssertEqual(
      decision,
      .dispatch(ActionRequest(id: "workspace_tab.create"), ActionContextSnapshot())
    )
    XCTAssertEqual(store.tabs.map(\.id), ["tab-1", "tab-2"])
    XCTAssertEqual(store.selectedTabID, "tab-2")
  }

  func testAppDispatchAdvancesPendingLeaderAndDispatchesMatchingSequence() throws {
    let counter = DispatchCounter()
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
      registry: registry
    )
    let context = ShortcutRouteContext(
      activeContexts: [.workspace],
      actionContext: ActionContextSnapshot()
    )

    let leaderDecision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: ",", modifierFlags: [.control], keyCode: 43, timestamp: 70),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
      runtime: runtime,
      routeContext: context
    )
    let followUpDecision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: "x", modifierFlags: [], keyCode: 7, timestamp: 71),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("x"), isTextInput: true),
      runtime: runtime,
      routeContext: context
    )

    XCTAssertEqual(leaderDecision, .handled(.leader))
    XCTAssertEqual(
      followUpDecision,
      .dispatch(ActionRequest(id: actionID), ActionContextSnapshot())
    )
    XCTAssertEqual(counter.count, 1)
  }

  func testNativeKeyEquivalentDoesNotCancelLeaderEventAlreadyHandledByMonitor() throws {
    let counter = DispatchCounter()
    let actionID = ActionID("workspace_tab.create")
    let keymap = IbudoKeymap(
      bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["n"]),
            value: .action(actionID, payload: [:])
          ))
      ]
    )
    let registry = try ActionRegistry(descriptors: [
      actionDescriptor(id: actionID, counter: counter, context: .workspace)
    ])
    let runtime = CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: keymap),
      registry: registry
    )
    let context = ShortcutRouteContext(
      activeContexts: [.terminalPane, .workspaceTab, .workspace],
      terminalFocused: true,
      actionContext: ActionContextSnapshot()
    )
    let leaderEvent = keyEvent(
      characters: ",",
      modifierFlags: [.control],
      keyCode: 43,
      timestamp: 70
    )

    XCTAssertEqual(
      CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
        event: leaderEvent,
        keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
        runtime: runtime,
        routeContext: context
      ),
      .handled(.leader)
    )

    XCTAssertTrue(
      CommandRoutingLaunchBootstrap.dispatchNativeKeyEquivalent(
        event: leaderEvent,
        keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
        runtime: runtime,
        routeContext: context
      )
    )

    XCTAssertEqual(
      CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
        event: keyEvent(characters: "n", modifierFlags: [], keyCode: 45, timestamp: 71),
        keyEvent: ShortcutKeyEvent(shortcut: Shortcut("n"), isTextInput: true),
        runtime: runtime,
        routeContext: context
      ),
      .dispatch(ActionRequest(id: actionID), ActionContextSnapshot())
    )
    XCTAssertEqual(counter.count, 1)
  }

  func testTerminalKeyDownDefersEventAlreadyHandledByMonitor() throws {
    let actionID = ActionID("workspace_tab.create")
    let keymap = IbudoKeymap(
      bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["n"]),
            value: .action(actionID, payload: [:])
          ))
      ]
    )
    let registry = try ActionRegistry(descriptors: [
      actionDescriptor(id: actionID, counter: DispatchCounter(), context: .workspace)
    ])
    let runtime = CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: keymap),
      registry: registry
    )
    let context = ShortcutRouteContext(
      activeContexts: [.terminalPane, .workspaceTab, .workspace],
      terminalFocused: true,
      actionContext: ActionContextSnapshot()
    )
    let leaderEvent = keyEvent(
      characters: ",",
      modifierFlags: [.control],
      keyCode: 43,
      timestamp: 70
    )

    XCTAssertEqual(
      CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
        event: leaderEvent,
        keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
        runtime: runtime,
        routeContext: context
      ),
      .handled(.leader)
    )
    XCTAssertTrue(
      CommandRoutingLaunchBootstrap.shouldDeferTerminalKeyEquivalentToHost(
        event: leaderEvent,
        runtime: runtime,
        routeContext: context
      )
    )
  }

  func testLeaderPauseShowsHintsAndReturnDispatchesPrefixBinding() throws {
    let previousCounter = DispatchCounter()
    let nextCounter = DispatchCounter()
    let scheduler = ManualLeaderTimeoutScheduler()
    let previousActionID = ActionID("pane.focus_left")
    let nextActionID = ActionID("pane.focus_right")
    let keymap = IbudoKeymap(
      bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["w"]),
            value: .action(previousActionID, payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["w", "c"]),
            value: .action(nextActionID, payload: [:])
          )),
      ]
    )
    let registry = try ActionRegistry(descriptors: [
      actionDescriptor(id: previousActionID, counter: previousCounter, context: .workspace),
      actionDescriptor(id: nextActionID, counter: nextCounter, context: .workspace),
    ])
    var config = IbudoConfig.defaults
    config.keymap.leaderTimeoutMilliseconds = 123
    let runtime = CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(config: config, keymap: keymap),
      registry: registry,
      leaderTimeoutScheduler: scheduler
    )
    let context = ShortcutRouteContext(
      activeContexts: [.workspace],
      actionContext: ActionContextSnapshot(focusedWindowID: "window-1")
    )

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: ",", modifierFlags: [.control], keyCode: 43, timestamp: 80),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
      runtime: runtime,
      routeContext: context
    )
    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: "w", modifierFlags: [], keyCode: 13, timestamp: 81),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("w"), isTextInput: true),
      runtime: runtime,
      routeContext: context
    )

    XCTAssertEqual(scheduler.scheduledTimeouts.map(\.milliseconds), [123, 123])
    XCTAssertTrue(scheduler.scheduledTimeouts[0].handle.isCancelled)

    scheduler.fireTimeout(at: 0)
    XCTAssertEqual(previousCounter.count, 0)
    XCTAssertEqual(nextCounter.count, 0)

    // Pausing reveals hints but keeps the sequence open; Return picks the prefix binding.
    scheduler.fireTimeout(at: 1)
    XCTAssertEqual(previousCounter.count, 0)
    XCTAssertTrue(runtime.leaderRoutingState.hintsVisible)
    XCTAssertTrue(runtime.leaderRoutingState.isPending(in: "window-1"))

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: "\r", modifierFlags: [], keyCode: 36, timestamp: 82),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("return"), isTextInput: false),
      runtime: runtime,
      routeContext: context
    )
    XCTAssertEqual(previousCounter.count, 1)
    XCTAssertEqual(nextCounter.count, 0)
    XCTAssertFalse(runtime.leaderRoutingState.hintsVisible)
    XCTAssertFalse(runtime.leaderRoutingState.isPending(in: "window-1"))
  }

  func testLeaderCancellationInvalidatesStaleTimeoutCallback() throws {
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
    let changedFocusContext = ShortcutRouteContext(
      activeContexts: [.workspace],
      actionContext: ActionContextSnapshot(focusedWindowID: "window-2")
    )

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: ",", modifierFlags: [.control], keyCode: 43, timestamp: 82),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
      runtime: runtime,
      routeContext: workspaceContext
    )
    let cancellationDecision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: "x", modifierFlags: [], keyCode: 7, timestamp: 83),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("x"), isTextInput: true),
      runtime: runtime,
      routeContext: changedFocusContext
    )

    XCTAssertEqual(cancellationDecision, .appKitPassthrough)
    XCTAssertTrue(scheduler.scheduledTimeouts[0].handle.isCancelled)

    scheduler.fireTimeout(at: 0)
    XCTAssertEqual(counter.count, 0)
  }

}
