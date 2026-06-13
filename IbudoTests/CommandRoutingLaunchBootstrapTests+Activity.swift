import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import XCTest

@testable import Ibudo
@testable import IbudoAppShell

extension CommandRoutingLaunchBootstrapTests {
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
}
