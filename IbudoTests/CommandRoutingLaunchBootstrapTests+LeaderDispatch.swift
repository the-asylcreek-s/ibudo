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

  func testLeaderKeepsWaitingInTheComposerAndInTextFieldsOnceItsHintsShow() throws {
    let counter = DispatchCounter()
    let scheduler = ManualLeaderTimeoutScheduler()
    let actionID = ActionID("pane.focus_right")
    let runtime = CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(bindingEntries: [
          .leader(
            LeaderKeymapBinding(
              context: .workspace,
              sequence: LeaderSequence(keys: ["x"]),
              value: .action(actionID, payload: [:])
            ))
        ])),
      registry: try ActionRegistry(descriptors: [
        actionDescriptor(id: actionID, counter: counter, context: .workspace)
      ]),
      leaderTimeoutScheduler: scheduler
    )

    for (index, composerFocused) in [true, false].enumerated() {
      let context = ShortcutRouteContext(
        activeContexts: [.workspace],
        composerFocused: composerFocused,
        nativeTextInputFocused: !composerFocused,
        actionContext: ActionContextSnapshot(focusedWindowID: "window-1")
      )
      let time = TimeInterval(72 + index * 2)
      _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
        event: keyEvent(characters: ",", modifierFlags: [.control], keyCode: 43, timestamp: time),
        keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
        runtime: runtime,
        routeContext: context
      )
      scheduler.fireTimeout(at: index)
      XCTAssertTrue(runtime.leaderRoutingState.hintsVisible)

      let decision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
        event: keyEvent(characters: "x", modifierFlags: [], keyCode: 7, timestamp: time + 1),
        keyEvent: ShortcutKeyEvent(shortcut: Shortcut("x"), isTextInput: true),
        runtime: runtime,
        routeContext: context
      )
      XCTAssertEqual(decision, .dispatch(ActionRequest(id: actionID), context.actionContext))
      XCTAssertEqual(counter.count, index + 1)
    }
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

  func testLeaderDoesNotStartInAPopoverOrAnAlert() throws {
    let runtime = CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(bindingEntries: [
          .leader(
            LeaderKeymapBinding(
              context: .workspace, sequence: LeaderSequence(keys: ["n"]),
              value: .action("workspace_tab.create", payload: [:])))
        ])),
      registry: try ActionRegistry(descriptors: [
        actionDescriptor(
          id: "workspace_tab.create", counter: DispatchCounter(), context: .workspace)
      ]))
    func startsLeader(in window: NSWindow) -> Bool {
      window.isReleasedWhenClosed = false
      defer { window.close() }
      return CommandRoutingLaunchBootstrap.dispatchNativeKeyEquivalent(
        event: keyEvent(
          characters: ",", modifierFlags: .control, keyCode: 43, windowNumber: window.windowNumber,
          timestamp: TimeInterval(window.windowNumber)),
        runtime: runtime,
        routeContext: ShortcutRouteContext(
          activeContexts: [.workspace], nativeTextInputFocused: true,
          actionContext: ActionContextSnapshot()))
    }
    let frame = NSRect(x: 0, y: 0, width: 200, height: 100)

    XCTAssertTrue(
      startsLeader(
        in: NSWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)))
    XCTAssertFalse(
      startsLeader(
        in: NSPanel(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)))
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

  func testKeymapReloadOnACopiedRuntimeCancelsPendingLeaderAndRoutesTheNewMap() throws {
    let counter = DispatchCounter()
    let actionID = ActionID("pane.focus_right")
    func keymap(leaderKey: String) -> IbudoKeymap {
      IbudoKeymap(bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace, sequence: LeaderSequence(keys: [leaderKey]),
            value: .action(actionID, payload: [:])))
      ])
    }
    let runtime = CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: keymap(leaderKey: "x")),
      registry: try ActionRegistry(descriptors: [
        actionDescriptor(id: actionID, counter: counter, context: .workspace)
      ]))
    let copy = runtime
    let context = ShortcutRouteContext(
      activeContexts: [.workspace], actionContext: ActionContextSnapshot())
    func press(_ shortcut: String, characters: String, code: UInt16, at time: TimeInterval)
      -> ShortcutRouteDecision
    {
      CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
        event: keyEvent(
          characters: characters, modifierFlags: shortcut.hasPrefix("ctrl") ? [.control] : [],
          keyCode: code, timestamp: time),
        keyEvent: ShortcutKeyEvent(shortcut: Shortcut(shortcut), isTextInput: !shortcut.hasPrefix("ctrl")),
        runtime: runtime, routeContext: context)
    }

    XCTAssertEqual(press("ctrl-,", characters: ",", code: 43, at: 100), .handled(.leader))
    CommandRoutingLaunchBootstrap.reloadKeymap(
      copy, configuration: bootstrapResult(keymap: keymap(leaderKey: "y")))

    // The pending sequence was dropped, so "x" no longer completes anything and the old binding is gone.
    XCTAssertNotEqual(
      press("x", characters: "x", code: 7, at: 101),
      .dispatch(ActionRequest(id: actionID), ActionContextSnapshot()))
    XCTAssertEqual(counter.count, 0)

    XCTAssertEqual(press("ctrl-,", characters: ",", code: 43, at: 102), .handled(.leader))
    XCTAssertEqual(
      press("y", characters: "y", code: 16, at: 103),
      .dispatch(ActionRequest(id: actionID), ActionContextSnapshot()))
    XCTAssertEqual(counter.count, 1)
  }

  func testASavedKeymapRoutesTheNewKeysAndUndoRoutesTheOldOnes() async throws {
    // The owner applies its fonts and appearance to shared state.
    let fonts = FontState.shared.fonts
    let opacity = AppAppearanceState.shared.opacity
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer {
      try? FileManager.default.removeItem(at: root)
      FontState.shared.apply(fonts)
      AppAppearanceState.shared.apply(opacity: opacity, glass: "regular")
    }
    let bootstrapper = ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))
    let owner = AppConfigurationOwner(configuration: try bootstrapper.bootstrap())
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let runtime = CommandRoutingLaunchBootstrap.runtime(
      configuration: owner.current,
      registry: try ActionRegistry.builtIns(workspaceTabActions: .storeBacked(store)))
    owner.didReload = { CommandRoutingLaunchBootstrap.reloadKeymap(runtime, configuration: $0) }
    let context = ShortcutRouteContext(
      activeContexts: [.workspace], actionContext: ActionContextSnapshot())
    var time: TimeInterval = 120
    let newTabRequest = ActionRequest(id: "workspace_tab.create")
    func creates(_ key: String, code: UInt16) -> Bool {
      time += 1
      return CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
        event: keyEvent(characters: key, modifierFlags: [.command], keyCode: code, timestamp: time),
        keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-\(key)"), isTextInput: false),
        runtime: runtime, routeContext: context)
        == .dispatch(newTabRequest, ActionContextSnapshot())
    }
    func newTab(on keys: String) -> KeymapBindingEntry {
      .regular(
        KeymapBinding(
          context: .workspace, shortcut: Shortcut(keys),
          value: .action("workspace_tab.create", payload: [:])))
    }

    let edit = KeymapEdit(removing: [newTab(on: "cmd-t")], adding: [newTab(on: "cmd-y")])
    let saved = await owner.saveKeymap(edit)
    let save = try XCTUnwrap(saved)
    XCTAssertTrue(creates("y", code: 16))
    XCTAssertFalse(creates("t", code: 17))

    let undone = await owner.undoKeymap(save)
    XCTAssertTrue(undone)
    XCTAssertTrue(creates("t", code: 17))
    XCTAssertFalse(creates("y", code: 16))
  }

  func testKeymapReloadWithUnchangedInputsKeepsAPendingLeader() throws {
    let actionID = ActionID("pane.focus_right")
    let keymap = IbudoKeymap(bindingEntries: [
      .leader(
        LeaderKeymapBinding(
          context: .workspace, sequence: LeaderSequence(keys: ["x"]),
          value: .action(actionID, payload: [:])))
    ])
    let configuration = bootstrapResult(keymap: keymap)
    let runtime = CommandRoutingLaunchBootstrap.runtime(
      configuration: configuration,
      registry: try ActionRegistry(descriptors: [
        actionDescriptor(id: actionID, counter: DispatchCounter(), context: .workspace)
      ]))
    let context = ShortcutRouteContext(
      activeContexts: [.workspace], actionContext: ActionContextSnapshot())
    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: ",", modifierFlags: [.control], keyCode: 43, timestamp: 110),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
      runtime: runtime, routeContext: context)

    CommandRoutingLaunchBootstrap.reloadKeymap(runtime, configuration: configuration)

    XCTAssertEqual(
      CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
        event: keyEvent(characters: "x", modifierFlags: [], keyCode: 7, timestamp: 111),
        keyEvent: ShortcutKeyEvent(shortcut: Shortcut("x"), isTextInput: true),
        runtime: runtime, routeContext: context),
      .dispatch(ActionRequest(id: actionID), ActionContextSnapshot()))
  }

}
