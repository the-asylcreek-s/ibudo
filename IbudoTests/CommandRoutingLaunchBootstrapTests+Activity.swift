import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import XCTest

@testable import IbudoAppShell

extension CommandRoutingLaunchBootstrapTests {
  func testSSHSecretInsertionShortcutSuppressesGenericObservability() async throws {
    let counter = AsyncDispatchCounter()
    let announced = expectation(description: "bounded announcement")
    let activityDrafts = ActivityDraftCollector()
    let traceLines = InMemoryTraceLineSink()
    var appendCount = 0
    var postDispatchCount = 0
    let runtime = try secretInsertionRuntime(
      keymap: IbudoKeymap(bindings: [
        KeymapBinding(
          context: .sshPane,
          shortcut: Shortcut("cmd-shift-l"),
          value: .action(SSHSecretInsertionActionID.loginPassword, payload: [:]))
      ]),
      counter: counter,
      announce: { _ in announced.fulfill() })

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(
        characters: "l",
        modifierFlags: [.command, .shift],
        keyCode: 37,
        timestamp: 12),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-shift-l"), isTextInput: false),
      runtime: runtime,
      routeContext: ShortcutRouteContext(
        activeContexts: [.sshPane],
        paneKeyboardFocused: true,
        terminalFocused: true,
        actionContext: ActionContextSnapshot()),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue),
      recordActivity: activityDrafts.append,
      appendActivity: { _, _, _, _ in
        appendCount += 1
        return nil
      },
      postDispatchObserver: { _, _ in postDispatchCount += 1 })

    await fulfillment(of: [announced], timeout: 2)
    XCTAssertEqual(counter.asyncCount, 1)
    XCTAssertTrue(activityDrafts.values().isEmpty)
    XCTAssertEqual(appendCount, 0)
    XCTAssertEqual(postDispatchCount, 0)
    XCTAssertFalse(traceLines.lines.contains { $0.contains("\"name\":\"action.dispatch\"") })
  }

  func testDispatchFailureRecordsActivityEvent() async {
    let collector = ActivityDraftCollector()

    CommandRoutingLaunchBootstrap.recordDispatchResult(
      .failed(
        ActionDispatchFailure(
          message: "Unknown action",
          diagnostic: ActionDispatchDiagnostic(
            actionID: "missing.action",
            domain: .system,
            severity: .error,
            recovery: .needsUserAction,
            message: "Unknown action",
            diagnosticCode: "unknown_action"
          )
        )
      ),
      request: ActionRequest(id: "missing.action"),
      context: ActionContextSnapshot(),
      recorder: InMemoryLifecycleRecorder(),
      recordActivity: { draft in
        collector.append(draft)
      }
    )

    let recordedDrafts = collector.values()
    XCTAssertEqual(recordedDrafts.count, 1)
    XCTAssertEqual(recordedDrafts[0].eventType, "command.dispatch.failed")
    XCTAssertEqual(recordedDrafts[0].actionID, "missing.action")
    XCTAssertEqual(recordedDrafts[0].diagnosticCode, "unknown_action")
  }

  func testDispatchUnavailableRecordsActivityEvent() async {
    let collector = ActivityDraftCollector()

    CommandRoutingLaunchBootstrap.recordDispatchResult(
      .unavailable(
        ActionUnavailable(reason: "Feature unavailable", diagnosticCode: "feature_unavailable")
      ),
      request: ActionRequest(id: "settings.open"),
      context: ActionContextSnapshot(),
      recorder: InMemoryLifecycleRecorder(),
      recordActivity: { draft in
        collector.append(draft)
      }
    )

    let recordedDrafts = collector.values()
    XCTAssertEqual(recordedDrafts.count, 1)
    XCTAssertEqual(recordedDrafts[0].eventType, "command.dispatch.unavailable")
    XCTAssertEqual(recordedDrafts[0].actionID, "settings.open")
    XCTAssertEqual(recordedDrafts[0].diagnosticCode, "feature_unavailable")
  }

  func testDispatchRequiresConfirmationRecordsActivityEvent() async {
    let collector = ActivityDraftCollector()

    CommandRoutingLaunchBootstrap.recordDispatchResult(
      .requiresConfirmation(
        ActionConfirmationPrompt(title: "Discard changes?", message: "Continue?", destructive: true)
      ),
      request: ActionRequest(id: "git.discard_selected"),
      context: ActionContextSnapshot(),
      recorder: InMemoryLifecycleRecorder(),
      recordActivity: { draft in
        collector.append(draft)
      }
    )

    let recordedDrafts = collector.values()
    XCTAssertEqual(recordedDrafts.count, 1)
    XCTAssertEqual(recordedDrafts[0].eventType, "command.dispatch.requires_confirmation")
    XCTAssertEqual(recordedDrafts[0].actionID, "git.discard_selected")
    XCTAssertEqual(recordedDrafts[0].summary, "Discard changes?")
    XCTAssertEqual(recordedDrafts[0].message, "Continue?")
  }

  func testShortcutDispatchRecordsActionDispatchTrace() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let previousActionContext = AppShellRouteContextProvider.currentActionContext
    let previousWindowActionContext = AppShellRouteContextProvider.actionContextForWindow
    AppShellRouteContextProvider.currentActionContext = {
      self.defaultShellActionContext()
    }
    AppShellRouteContextProvider.actionContextForWindow = { _ in nil }

    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults),
      shellActions: ShellActionHandlers(
        openCommandPalette: { _ in
          .unavailable(
            ActionUnavailable(reason: "Missing UI", diagnosticCode: "missing_command_palette_ui")
          )
        },
        copyActionContext: { _ in
          .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
        }
      )
    )
    defer {
      AppShellRouteContextProvider.currentActionContext = previousActionContext
      AppShellRouteContextProvider.actionContextForWindow = previousWindowActionContext
    }
    let lines = InMemoryTraceLineSink()
    let store = CommandRoutingMonitorStore()
    let activityStore = ActivityEventStore(database: database)
    var createdMonitor: FakeCommandRoutingMonitor?

    CommandRoutingLaunchBootstrap.install(
      runtime: runtime,
      monitorStore: store,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      makeMonitor: { route, eventFilter in
        let monitor = FakeCommandRoutingMonitor(route: route, eventFilter: eventFilter)
        createdMonitor = monitor
        return monitor
      },
      recorder: InMemoryLifecycleRecorder(),
      recordActivity: { _ in },
      appendActivity: { result, request, context, traceContext in
        ActivityLaunchRecorder.record(
          result,
          request: request,
          context: context,
          store: activityStore,
          traceContext: traceContext
        )
      }
    )

    let decision = createdMonitor?.route(
      event: keyEvent(characters: "p", modifierFlags: [.command], keyCode: 35),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false)
    )

    XCTAssertEqual(
      decision,
      .dispatch(ActionRequest(id: "command_palette.open"), defaultShellActionContext())
    )

    let events = try activityStore.recent(limit: 10)
    let event = try XCTUnwrap(
      events.first(where: { $0.draft.eventType == "command.dispatch.unavailable" })
    )

    let dispatchRecord = try Self.parseTraceObject(from: lines.lines, named: "action.dispatch")
    let attributes = try XCTUnwrap(dispatchRecord["attributes"] as? [String: Any])

    XCTAssertEqual(attributes["action.source"] as? String, "shortcut")
    XCTAssertEqual(attributes["action.id"] as? String, "command_palette.open")
    XCTAssertEqual(attributes["action.result"] as? String, "unavailable")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "missing_command_palette_ui")
    XCTAssertEqual(event.draft.traceID, dispatchRecord["traceId"] as? String)
    XCTAssertEqual(event.draft.spanID, dispatchRecord["spanId"] as? String)
  }

  func testShortcutDispatchAppendFailureRecordsActivityEventAppendFailedEvent() throws {
    let runtime = try CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: .defaults),
      shellActions: ShellActionHandlers(
        openCommandPalette: { _ in
          .unavailable(
            ActionUnavailable(reason: "Missing UI", diagnosticCode: "missing_command_palette_ui")
          )
        },
        copyActionContext: { _ in
          .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
        }
      )
    )
    let lines = InMemoryTraceLineSink()
    let store = CommandRoutingMonitorStore()
    var createdMonitor: FakeCommandRoutingMonitor?
    let failure = StubFailure.generic

    CommandRoutingLaunchBootstrap.install(
      runtime: runtime,
      monitorStore: store,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      makeMonitor: { route, eventFilter in
        let monitor = FakeCommandRoutingMonitor(route: route, eventFilter: eventFilter)
        createdMonitor = monitor
        return monitor
      },
      recorder: InMemoryLifecycleRecorder(),
      recordActivity: { _ in },
      appendActivity: { _, _, _, _ in failure }
    )

    _ = createdMonitor?.route(
      event: keyEvent(characters: "p", modifierFlags: [.command], keyCode: 35),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-p"), isTextInput: false)
    )

    let dispatchRecord = try Self.parseTraceObject(from: lines.lines, named: "action.dispatch")
    let events = try XCTUnwrap(dispatchRecord["events"] as? [[String: Any]])
    XCTAssertTrue(events.contains { $0["name"] as? String == "activity_event.append.failed" })
  }

  func testLeaderTimeoutDispatchRecordsShortcutTraceAndActivityLinkage() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let scheduler = ManualLeaderTimeoutScheduler()
    let keymap = IbudoKeymap(
      bindingEntries: [
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["w"]),
            value: .action("command_palette.open", payload: [:])
          )),
        .leader(
          LeaderKeymapBinding(
            context: .workspace,
            sequence: LeaderSequence(keys: ["w", "c"]),
            value: .action("diagnostics.copy_action_context", payload: [:])
          )),
      ]
    )
    let registry = try ActionRegistry.builtIns(
      shellActions: ShellActionHandlers(
        openCommandPalette: { _ in
          .unavailable(
            ActionUnavailable(reason: "Missing UI", diagnosticCode: "missing_command_palette_ui")
          )
        },
        copyActionContext: { _ in
          .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
        }
      )
    )
    let runtime = CommandRoutingLaunchBootstrap.runtime(
      configuration: bootstrapResult(keymap: keymap),
      registry: registry,
      leaderTimeoutScheduler: scheduler
    )
    let lines = InMemoryTraceLineSink()
    let activityStore = ActivityEventStore(database: database)
    let context = ShortcutRouteContext(
      activeContexts: [.workspace],
      actionContext: defaultShellActionContext()
    )

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: ",", modifierFlags: [.control], keyCode: 43, timestamp: 100),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("ctrl-,"), isTextInput: false),
      runtime: runtime,
      routeContext: context,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      recorder: InMemoryLifecycleRecorder(),
      appendActivity: { result, request, context, traceContext in
        ActivityLaunchRecorder.record(
          result,
          request: request,
          context: context,
          store: activityStore,
          traceContext: traceContext
        )
      }
    )
    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: keyEvent(characters: "w", modifierFlags: [], keyCode: 13, timestamp: 101),
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("w"), isTextInput: true),
      runtime: runtime,
      routeContext: context,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      recorder: InMemoryLifecycleRecorder(),
      appendActivity: { result, request, context, traceContext in
        ActivityLaunchRecorder.record(
          result,
          request: request,
          context: context,
          store: activityStore,
          traceContext: traceContext
        )
      }
    )

    scheduler.fireTimeout(at: 1)

    let dispatchRecord = try Self.parseTraceObject(from: lines.lines, named: "action.dispatch")
    let attributes = try XCTUnwrap(dispatchRecord["attributes"] as? [String: Any])
    let event = try XCTUnwrap(
      try activityStore.recent(limit: 10)
        .first(where: { $0.draft.eventType == "command.dispatch.unavailable" })
    )

    XCTAssertEqual(attributes["action.source"] as? String, "shortcut")
    XCTAssertEqual(attributes["action.id"] as? String, "command_palette.open")
    XCTAssertEqual(event.draft.traceID, dispatchRecord["traceId"] as? String)
    XCTAssertEqual(event.draft.spanID, dispatchRecord["spanId"] as? String)
  }
}
