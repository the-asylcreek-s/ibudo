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
  func testUnavailableBrowserShortcutPassesThroughToAppKit() throws {
    _ = NSApplication.shared
    let actionID = ActionID("browser.back")
    let dispatchCount = DispatchCounter()
    let descriptor = ActionDescriptor(
      id: actionID,
      title: "Back",
      category: .browser,
      context: .browserPane,
      payloadSchema: .empty,
      sideEffects: [],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: { _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "Browser action is unavailable.",
            diagnosticCode: "browser_action_unavailable"))
      },
      handler: { request, _, _ in
        dispatchCount.increment()
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      })
    let runtime = CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(bindings: [
          KeymapBinding(
            context: .browserPane,
            shortcut: Shortcut("cmd-["),
            value: .action(actionID, payload: [:]))
        ])),
      registry: try ActionRegistry(descriptors: [descriptor]))
    let pane = PaneActionContext(id: "browser-pane", index: 0, kind: .browser, title: "Browser")

    let decision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: "[", modifierFlags: [.command], keyCode: 33),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-["), isTextInput: false),
      runtime: runtime,
      routeContext: ShortcutRouteContext(
        activeContexts: [.browserPane],
        paneKeyboardFocused: true,
        actionContext: ActionContextSnapshot(
          keyboardOwnerPane: pane,
          selectedPane: pane,
          deliveryTargetPane: pane)))

    XCTAssertEqual(decision, .appKitPassthrough)
    XCTAssertEqual(dispatchCount.count, 0)
  }

  func testRegularShortcutDispatchesNonSSHAsyncDescriptorOnce() async throws {
    let counter = AsyncDispatchCounter()
    let observed = expectation(description: "final async result")
    let actionID = ActionID("test.async_action")
    let descriptor = ActionDescriptor(
      id: actionID,
      title: "Async Action",
      category: .system,
      context: .workspace,
      payloadSchema: .empty,
      sideEffects: [],
      requiresConfirmation: false,
      recordsActivity: false,
      availability: { _, _ in .available },
      asyncHandler: { request, _, _, _ in
        counter.incrementAsync()
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      handler: { request, _, _ in
        counter.incrementSync()
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      })
    let registry = try ActionRegistry(descriptors: [descriptor])
    let runtime = CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(
        keymap: IbudoKeymap(bindings: [
          KeymapBinding(
            context: .workspace,
            shortcut: Shortcut("cmd-shift-a"),
            value: .action(actionID, payload: [:]))
        ])),
      registry: registry)
    var observedResults: [ActionDispatchResult] = []

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(
        characters: "a",
        modifierFlags: [.command, .shift],
        keyCode: 0,
        timestamp: 8),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-shift-a"), isTextInput: false),
      runtime: runtime,
      routeContext: ShortcutRouteContext(
        activeContexts: [.workspace],
        actionContext: ActionContextSnapshot()),
      postDispatchObserver: { _, result in
        observedResults.append(result)
        observed.fulfill()
      })

    await fulfillment(of: [observed], timeout: 2)
    XCTAssertEqual(counter.asyncCount, 1)
    XCTAssertEqual(counter.syncCount, 0)
    XCTAssertEqual(
      observedResults,
      [.succeeded(ActionDispatchReceipt(actionID: actionID))])
  }

  func testSSHSecretInsertionRegularShortcutDispatchesAsyncOnceAndAnnounces() async throws {
    let counter = AsyncDispatchCounter()
    let announced = expectation(description: "bounded announcement")
    var messages: [String] = []
    let runtime = try secretInsertionRuntime(
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .sshPane,
          shortcut: Shortcut("cmd-shift-l"),
          value: .action(SSHSecretInsertionActionID.loginPassword, payload: [:]))
      ]),
      counter: counter,
      announce: {
        messages.append($0)
        announced.fulfill()
      })
    let event = keyEvent(
      characters: "l",
      modifierFlags: [.command, .shift],
      keyCode: 37,
      timestamp: 9)
    let decision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: event,
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-shift-l"), isTextInput: false),
      runtime: runtime,
      routeContext: ShortcutRouteContext(
        activeContexts: [.sshPane],
        paneKeyboardFocused: true,
        terminalFocused: true,
        actionContext: ActionContextSnapshot()))

    XCTAssertEqual(
      decision,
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

}
