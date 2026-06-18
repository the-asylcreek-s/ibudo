import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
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
}
