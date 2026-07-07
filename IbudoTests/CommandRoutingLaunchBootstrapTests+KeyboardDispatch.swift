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
  func testKeyboardInvokedMenuActionDoesNotDoubleDispatchAfterMonitorDispatch() throws {
    let counter = DispatchCounter()
    let runtime = try runtimeWithCountingAction(
      actionID: "command_palette.open",
      shortcut: Shortcut("cmd-p"),
      context: .workspace,
      counter: counter
    )
    let event = keyEvent(
      characters: "p",
      modifierFlags: [.command],
      keyCode: 35,
      timestamp: 10.0
    )
    let keyEvent = ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false)
    let store = CommandRoutingMonitorStore()
    var createdMonitor: FakeCommandRoutingMonitor?

    CommandRoutingLaunchBootstrap.install(
      runtime: runtime,
      monitorStore: store,
      makeMonitor: { route, eventFilter in
        let monitor = FakeCommandRoutingMonitor(route: route, eventFilter: eventFilter)
        createdMonitor = monitor
        return monitor
      },
      recordActivity: { _ in },
      appendActivity: { _, _, _, _ in nil }
    )

    let monitor = try XCTUnwrap(createdMonitor)
    _ = monitor.route(event: event, keyEvent: keyEvent)
    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: event,
      keyEvent: keyEvent,
      runtime: runtime,
      routeContext: AppShellRouteContextProvider.routeContext(for: event)
    )

    XCTAssertEqual(counter.count, 1)
  }

  func testKeyboardInvokedMenuActionRoutesOnceIfAppKitReceivesEventFirst() throws {
    let counter = DispatchCounter()
    let runtime = try runtimeWithCountingAction(
      actionID: "command_palette.open",
      shortcut: Shortcut("cmd-p"),
      context: .workspace,
      counter: counter
    )
    let event = keyEvent(
      characters: "p",
      modifierFlags: [.command],
      keyCode: 35,
      timestamp: 11.0
    )
    let keyEvent = ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false)
    let store = CommandRoutingMonitorStore()
    var createdMonitor: FakeCommandRoutingMonitor?

    CommandRoutingLaunchBootstrap.install(
      runtime: runtime,
      monitorStore: store,
      makeMonitor: { route, eventFilter in
        let monitor = FakeCommandRoutingMonitor(route: route, eventFilter: eventFilter)
        createdMonitor = monitor
        return monitor
      },
      recordActivity: { _ in },
      appendActivity: { _, _, _, _ in nil }
    )

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: event,
      keyEvent: keyEvent,
      runtime: runtime,
      routeContext: AppShellRouteContextProvider.routeContext(for: event)
    )
    let monitor = try XCTUnwrap(createdMonitor)
    _ = monitor.route(event: event, keyEvent: keyEvent)

    XCTAssertEqual(counter.count, 1)
  }

  func testShortcutDispatchInvokesPostDispatchObserver() throws {
    let counter = DispatchCounter()
    let runtime = try runtimeWithCountingAction(
      actionID: "pane.split_right",
      shortcut: Shortcut("cmd-d"),
      context: .workspace,
      counter: counter
    )
    let event = keyEvent(
      characters: "d",
      modifierFlags: [.command],
      keyCode: 2,
      timestamp: 30.0
    )
    let keyEvent = ShortcutKeyEvent(shortcut: Shortcut("cmd-d"), isTextInput: false)
    var observedRequest: ActionRequest?
    var observedResult: ActionDispatchResult?

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: event,
      keyEvent: keyEvent,
      runtime: runtime,
      routeContext: AppShellRouteContextProvider.routeContext(for: event),
      postDispatchObserver: { request, result in
        observedRequest = request
        observedResult = result
      }
    )

    XCTAssertEqual(counter.count, 1)
    XCTAssertEqual(observedRequest?.id, "pane.split_right")
    XCTAssertEqual(observedResult, .succeeded(ActionDispatchReceipt(actionID: "pane.split_right")))
  }

  func testShortcutDispatchConfirmsAndRetriesConfirmationPrompt() throws {
    let prompt = ActionConfirmationPrompt(
      id: "close-pane-1",
      title: "Close Terminal?",
      message: "This terminal is still running.",
      destructive: true
    )
    let confirmations = ConfirmationRecorder()
    let runtime = try confirmationRetryRuntime(
      actionID: "pane.close",
      shortcut: Shortcut("cmd-w"),
      context: .workspace,
      prompt: prompt,
      recorder: confirmations
    )
    let event = keyEvent(
      characters: "w",
      modifierFlags: [.command],
      keyCode: 13,
      timestamp: 32.0
    )
    var observedResults: [ActionDispatchResult] = []

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: event,
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-w"), isTextInput: false),
      runtime: runtime,
      routeContext: AppShellRouteContextProvider.routeContext(for: event),
      confirmAction: { receivedPrompt, request, _ in
        XCTAssertEqual(receivedPrompt, prompt)
        XCTAssertEqual(request.id, "pane.close")
        return true
      },
      postDispatchObserver: { _, result in observedResults.append(result) }
    )

    XCTAssertEqual(confirmations.values(), [.none, .confirmed("close-pane-1")])
    XCTAssertEqual(
      observedResults,
      [
        .requiresConfirmation(prompt),
        .succeeded(ActionDispatchReceipt(actionID: "pane.close")),
      ]
    )
  }

  func testDeduplicatedShortcutDoesNotInvokePostDispatchObserverAgain() throws {
    let counter = DispatchCounter()
    let runtime = try runtimeWithCountingAction(
      actionID: "pane.split_right",
      shortcut: Shortcut("cmd-d"),
      context: .workspace,
      counter: counter
    )
    let event = keyEvent(
      characters: "d",
      modifierFlags: [.command],
      keyCode: 2,
      timestamp: 31.0
    )
    let keyEvent = ShortcutKeyEvent(shortcut: Shortcut("cmd-d"), isTextInput: false)
    var observedCount = 0

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: event,
      keyEvent: keyEvent,
      runtime: runtime,
      routeContext: AppShellRouteContextProvider.routeContext(for: event),
      postDispatchObserver: { _, _ in observedCount += 1 }
    )
    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: event,
      keyEvent: keyEvent,
      runtime: runtime,
      routeContext: AppShellRouteContextProvider.routeContext(for: event),
      postDispatchObserver: { _, _ in observedCount += 1 }
    )

    XCTAssertEqual(counter.count, 1)
    XCTAssertEqual(observedCount, 1)
  }

  func testMenuKeyboardFallbackSuppressesAlreadyHandledShortcutAcrossWindowMismatch() throws {
    let openCount = DispatchCounter()
    let contextRecorder = SnapshotRecorder()
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(
          bindings: [
            KeymapBinding(
              context: .workspace,
              shortcut: Shortcut("cmd-k"),
              value: .action("command_palette.open", payload: [:])
            )
          ]
        )
      ),
      shellActions: ShellActionHandlers(
        openCommandPalette: { context in
          openCount.increment()
          contextRecorder.value = context
          return .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
        },
        copyActionContext: { _ in
          .succeeded(ActionDispatchReceipt(actionID: "debug.copy_action_context"))
        }
      )
    )
    CommandRoutingLaunchBootstrap.install(runtime: runtime)
    defer { CommandRoutingLaunchBootstrap.resetForTesting() }

    let shortcutEvent = keyEvent(
      characters: "k",
      modifierFlags: [.command],
      keyCode: 40,
      windowNumber: 4241,
      timestamp: 456
    )
    let fallbackEvent = keyEvent(
      characters: "k",
      modifierFlags: [.command],
      keyCode: 40,
      windowNumber: 4251,
      timestamp: 456
    )
    let shortcutContext = AppShellRouteContextProvider.routeContext(for: shortcutEvent)

    let decision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: shortcutEvent,
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false),
      runtime: runtime,
      routeContext: shortcutContext
    )

    var didDispatch = false
    if case .dispatch = decision {
      didDispatch = true
    }
    XCTAssertTrue(didDispatch)
    XCTAssertEqual(openCount.count, 1)
    XCTAssertTrue(
      CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(fallbackEvent)
    )
    XCTAssertEqual(openCount.count, 1)
  }

  func testMenuKeyboardFallbackDoesNotSuppressDifferentTimestamp() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(
          bindings: [
            KeymapBinding(
              context: .workspace, shortcut: Shortcut("cmd-k"),
              value: .action("command_palette.open", payload: [:]))
          ]
        )
      )
    )
    CommandRoutingLaunchBootstrap.install(runtime: runtime)
    defer { CommandRoutingLaunchBootstrap.resetForTesting() }

    let shortcutEvent = keyEvent(
      characters: "k",
      modifierFlags: [.command],
      keyCode: 40,
      windowNumber: 4241,
      timestamp: 456
    )
    let unrelatedEvent = keyEvent(
      characters: "k",
      modifierFlags: [.command],
      keyCode: 40,
      windowNumber: 4251,
      timestamp: 789
    )

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: shortcutEvent,
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false),
      runtime: runtime,
      routeContext: AppShellRouteContextProvider.routeContext(for: shortcutEvent)
    )

    XCTAssertFalse(
      CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(unrelatedEvent)
    )
  }

  func testDistinctKeyboardEventsStillDispatchSeparately() throws {
    let counter = DispatchCounter()
    let runtime = try runtimeWithCountingAction(
      actionID: "command_palette.open",
      shortcut: Shortcut("cmd-p"),
      context: .workspace,
      counter: counter
    )
    let firstEvent = keyEvent(
      characters: "p",
      modifierFlags: [.command],
      keyCode: 35,
      timestamp: 12.0
    )
    let secondEvent = keyEvent(
      characters: "p",
      modifierFlags: [.command],
      keyCode: 35,
      timestamp: 12.1
    )
    let firstContext = AppShellRouteContextProvider.routeContext(for: firstEvent)
    let secondContext = AppShellRouteContextProvider.routeContext(for: secondEvent)

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: firstEvent,
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false),
      runtime: runtime,
      routeContext: firstContext,
      runtimeTraceRecorder: nil,
      recorder: InMemoryLifecycleRecorder(),
      recordActivity: { _ in },
      appendActivity: { _, _, _, _ in nil }
    )
    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: secondEvent,
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false),
      runtime: runtime,
      routeContext: secondContext,
      runtimeTraceRecorder: nil,
      recorder: InMemoryLifecycleRecorder(),
      recordActivity: { _ in },
      appendActivity: { _, _, _, _ in nil }
    )

    XCTAssertEqual(counter.count, 2)
  }

  func testNativeKeyEquivalentUsesEventWindowContext() throws {
    let previousActionContext = AppShellRouteContextProvider.currentActionContext
    defer { AppShellRouteContextProvider.currentActionContext = previousActionContext }
    let contextRecorder = SnapshotRecorder()
    AppShellRouteContextProvider.currentActionContext = {
      return ActionContextSnapshot(focusedWindowID: "4241")
    }

    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(
          bindings: [
            KeymapBinding(
              context: .workspace, shortcut: Shortcut("cmd-k"),
              value: .action("command_palette.open", payload: [:]))
          ]
        )
      ),
      shellActions: ShellActionHandlers(
        openCommandPalette: { context in
          contextRecorder.value = context
          return .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
        },
        copyActionContext: { _ in
          .succeeded(ActionDispatchReceipt(actionID: "debug.copy_action_context"))
        }
      )
    )
    CommandRoutingLaunchBootstrap.install(runtime: runtime)
    defer { CommandRoutingLaunchBootstrap.resetForTesting() }

    let event = keyEvent(
      characters: "k",
      modifierFlags: [.command],
      keyCode: 40,
      windowNumber: 4241,
      timestamp: 456
    )
    let handled = CommandRoutingLaunchBootstrap.dispatchNativeKeyEquivalent(
      event: event,
      runtime: runtime,
      routeContext: AppShellRouteContextProvider.routeContext(for: event)
    )

    XCTAssertTrue(handled)
    XCTAssertEqual(contextRecorder.value?.focusedWindowID, "4241")
  }

  func testSuppressedKeyboardMenuFallbackRecordsNoSecondDispatch() throws {
    let dispatchCount = DispatchCounter()
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(
          bindings: [
            KeymapBinding(
              context: .workspace, shortcut: Shortcut("cmd-k"),
              value: .action("command_palette.open", payload: [:]))
          ]
        )
      ),
      shellActions: ShellActionHandlers(
        openCommandPalette: { _ in
          dispatchCount.increment()
          return .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
        },
        copyActionContext: { _ in
          .succeeded(ActionDispatchReceipt(actionID: "debug.copy_action_context"))
        }
      )
    )
    CommandRoutingLaunchBootstrap.install(runtime: runtime)
    defer { CommandRoutingLaunchBootstrap.resetForTesting() }

    let shortcutEvent = keyEvent(
      characters: "k",
      modifierFlags: [.command],
      keyCode: 40,
      windowNumber: 4241,
      timestamp: 456
    )
    let menuFallbackEvent = keyEvent(
      characters: "k",
      modifierFlags: [.command],
      keyCode: 40,
      windowNumber: 4251,
      timestamp: 456
    )

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: shortcutEvent,
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false),
      runtime: runtime,
      routeContext: AppShellRouteContextProvider.routeContext(for: shortcutEvent)
    )

    if !CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(menuFallbackEvent) {
      _ = RuntimeLaunchBootstrap.dispatchWithTrace(
        ActionRequest(id: "command_palette.open"),
        context: ActionContextSnapshot(),
        runtime: runtime,
        source: "menu"
      )
    }

    XCTAssertEqual(dispatchCount.count, 1)
  }

  func testKeyboardMenuFallbackSuppressorPrunesOldHandledShortcuts() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(
          bindings: [
            KeymapBinding(
              context: .workspace, shortcut: Shortcut("cmd-k"),
              value: .action("command_palette.open", payload: [:]))
          ]
        )
      )
    )
    CommandRoutingLaunchBootstrap.install(runtime: runtime)
    defer { CommandRoutingLaunchBootstrap.resetForTesting() }

    let suppressorLimit = 32
    let keyCode: UInt16 = 40
    for index in 0..<suppressorLimit + 1 {
      let event = keyEvent(
        characters: "k",
        modifierFlags: [.command],
        keyCode: keyCode,
        timestamp: TimeInterval(index)
      )
      _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
        event: event,
        keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-k"), isTextInput: false),
        runtime: runtime,
        routeContext: AppShellRouteContextProvider.routeContext(for: event)
      )
    }

    let oldestHandledEvent = keyEvent(
      characters: "k",
      modifierFlags: [.command],
      keyCode: keyCode,
      windowNumber: 4251,
      timestamp: 0
    )
    let newestHandledEvent = keyEvent(
      characters: "k",
      modifierFlags: [.command],
      keyCode: keyCode,
      windowNumber: 4251,
      timestamp: TimeInterval(suppressorLimit)
    )

    XCTAssertFalse(
      CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(oldestHandledEvent)
    )
    XCTAssertTrue(
      CommandRoutingLaunchBootstrap.consumeKeyboardMenuFallbackIfHandled(newestHandledEvent)
    )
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

  func testLeaderPendingAndPrefixAdvanceScheduleAndRefreshTimeout() throws {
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
      actionContext: ActionContextSnapshot()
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

    scheduler.fireTimeout(at: 1)
    XCTAssertEqual(previousCounter.count, 1)
    XCTAssertEqual(nextCounter.count, 0)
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

    XCTAssertEqual(takeoverDecision, .handled(.composer))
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

  func testRouteContextDiagnosticsRecordNativeInputOwnershipFacts() throws {
    var recordedAttributes: [String: RuntimeTraceAttributeValue]?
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

    AppShellRouteContextProvider.isCommandPaletteOpen = { true }
    AppShellRouteContextProvider.isComposerFocused = { false }
    let previousFocusTransitionCoordinator = AppShellRouteContextProvider.focusTransitionCoordinator
    AppShellRouteContextProvider.focusTransitionCoordinator = nil
    AppShellRouteContextProvider.recordRouteContextDiagnostics = { attributes in
      recordedAttributes = attributes
    }
    defer {
      AppShellRouteContextProvider.isCommandPaletteOpen = { false }
      AppShellRouteContextProvider.isComposerFocused = { false }
      AppShellRouteContextProvider.focusTransitionCoordinator = previousFocusTransitionCoordinator
      AppShellRouteContextProvider.recordRouteContextDiagnostics = { _ in }
    }

    let context = AppShellRouteContextProvider.routeContext(
      for: keyEvent(characters: "x", modifierFlags: [], keyCode: 7, timestamp: 88.5),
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

    let attributes = try XCTUnwrap(recordedAttributes)
    XCTAssertEqual(attributes["route.command_palette_open"], .bool(true))
    XCTAssertEqual(attributes["route.composer_focused"], .bool(false))
    XCTAssertEqual(attributes["route.native_text_input_focused"], .bool(false))
    XCTAssertEqual(attributes["route.pane_keyboard_focused"], .bool(false))
    XCTAssertEqual(attributes["route.terminal_focused"], .bool(false))
    XCTAssertEqual(attributes["route.modal_active"], .bool(true))
    XCTAssertEqual(attributes["appkit.first_responder.has_marked_text"], .bool(true))
    XCTAssertEqual(attributes["appkit.first_responder.is_text_input"], .bool(true))
    XCTAssertEqual(
      attributes["appkit.first_responder.class"], .string("MarkedNativeInputResponder"))
    XCTAssertEqual(attributes["pane.focused.id"], .null)
    XCTAssertEqual(attributes["pane.focused.kind"], .null)
    XCTAssertEqual(attributes["pane.selected.id"], .string("pane-1"))
    XCTAssertEqual(attributes["pane.selected.kind"], .string(PaneKind.filePreview.rawValue))
    XCTAssertEqual(attributes["pane.delivery_target.id"], .string("pane-1"))
    XCTAssertEqual(attributes["pane.delivery_target.kind"], .string(PaneKind.filePreview.rawValue))
    XCTAssertEqual(attributes["pane.last_terminal_like.id"], .string("pane-2"))
    XCTAssertEqual(attributes["window.id"], .string("window-1"))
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
    var recordedAttributes: [String: RuntimeTraceAttributeValue]?
    AppShellRouteContextProvider.recordRouteContextDiagnostics = { attributes in
      recordedAttributes = attributes
    }
    defer {
      AppShellRouteContextProvider.recordRouteContextDiagnostics = { _ in }
    }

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

    let attributes = try XCTUnwrap(recordedAttributes)
    XCTAssertEqual(attributes["appkit.first_responder.is_text_input"], .bool(true))
    XCTAssertEqual(attributes["appkit.first_responder.is_native_text_input"], .bool(true))
    XCTAssertEqual(attributes["route.terminal_focused"], .bool(false))
    XCTAssertEqual(attributes["route.pane_keyboard_focused"], .bool(false))
    XCTAssertEqual(attributes["route.native_text_input_focused"], .bool(true))
    XCTAssertEqual(attributes["pane.focused.id"], .null)
    XCTAssertEqual(attributes["pane.focused.kind"], .null)
    XCTAssertEqual(attributes["diagnostic.code"], .null)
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
