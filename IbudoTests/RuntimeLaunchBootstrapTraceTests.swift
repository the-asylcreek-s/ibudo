import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import XCTest

@testable import Ibudo
@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapTraceTests: XCTestCase {
  func testAppDispatchTraceContextRecordsLifecycleWarningAndActivityEvent() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let recorder = InMemoryLifecycleRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      shellActions: Self.unavailableCopyActionShellActions(),
      recorder: recorder
    )

    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(id: "diagnostics.copy_action_context"),
      context: ActionContextSnapshot(),
      runtime: runtime.commandRoutingRuntime,
      source: "menu",
      tracing: appActionTraceContext(runtime: runtime, recorder: recorder)
    )

    let events = try runtime.activityEventStore.recent(limit: 10)
    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Action context copying is not available yet.",
          diagnosticCode: "missing_action_context_copy"
        ))
    )
    XCTAssertEqual(
      recorder.events,
      [
        .warning(
          "command_routing.dispatch.unavailable "
            + "action_id=diagnostics.copy_action_context "
            + "diagnostic_code=missing_action_context_copy"
        )
      ]
    )
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].draft.eventType, "command.dispatch.unavailable")
    XCTAssertEqual(events[0].draft.actionID, "diagnostics.copy_action_context")
  }

  func testPaletteDispatchRecordsLifecycleWarningAndActivityEvent() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let recorder = InMemoryLifecycleRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      shellActions: Self.unavailableCopyActionShellActions(),
      recorder: recorder
    )

    runtime.commandPaletteController.open(context: ActionContextSnapshot())
    runtime.commandPaletteController.updateQuery("copy_action_context")
    runtime.commandPaletteController.runSelected()

    let events = try runtime.activityEventStore.recent(limit: 10)
    XCTAssertEqual(
      recorder.events,
      [
        .warning(
          "command_routing.dispatch.unavailable "
            + "action_id=diagnostics.copy_action_context "
            + "diagnostic_code=missing_action_context_copy"
        )
      ]
    )
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].draft.eventType, "command.dispatch.unavailable")
    XCTAssertEqual(events[0].draft.actionID, "diagnostics.copy_action_context")
  }

  func testDispatchWithTraceMenuSourceCapturesTraceContextOnFailure() throws {
    let commandRouting = try Self.commandRoutingWithUnavailableCopyAction()
    let database = try StorageTestFixture.migratedDatabase()
    let lines = TraceTestLineSink()
    let activityEventStore = ActivityEventStore(database: database)

    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(id: "diagnostics.copy_action_context"),
      context: ActionContextSnapshot(
        focusedWindowID: "menu-window",
        workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "")
      ),
      runtime: commandRouting,
      source: "menu",
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
        recorder: InMemoryLifecycleRecorder(),
        appendActivity: { result, request, context, traceContext in
          ActivityLaunchRecorder.record(
            result,
            request: request,
            context: context,
            store: activityEventStore,
            traceContext: traceContext
          )
        }
      )
    )

    let events = try activityEventStore.recent(limit: 10)
    guard
      let event = events.first(where: { $0.draft.eventType == "command.dispatch.unavailable" })?
        .draft
    else {
      return XCTFail("Expected unavailable command dispatch activity event to be recorded")
    }

    let dispatchRecord = try Self.parseTraceObject(from: lines.lines, named: "action.dispatch")
    let attributes = try XCTUnwrap(dispatchRecord["attributes"] as? [String: Any])
    guard case .unavailable(let unavailable) = result else {
      return XCTFail("Expected diagnostics.copy_action_context to be unavailable")
    }
    XCTAssertEqual(
      unavailable,
      ActionUnavailable(
        reason: "Action context copying is not available yet.",
        diagnosticCode: "missing_action_context_copy"
      )
    )
    XCTAssertEqual(attributes["action.id"] as? String, "diagnostics.copy_action_context")
    XCTAssertEqual(attributes["action.source"] as? String, "menu")
    XCTAssertEqual(attributes["action.result"] as? String, "unavailable")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "missing_action_context_copy")

    let traceID = try XCTUnwrap(dispatchRecord["traceId"] as? String)
    let spanID = try XCTUnwrap(dispatchRecord["spanId"] as? String)
    XCTAssertEqual(event.traceID, traceID)
    XCTAssertEqual(event.spanID, spanID)
  }

  func testDispatchWithTraceAppendFailureRecordsActivityEventAppendFailed() throws {
    let commandRouting = try Self.commandRoutingWithUnavailableCopyAction()
    let lines = TraceTestLineSink()

    _ = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(id: "diagnostics.copy_action_context"),
      context: ActionContextSnapshot(),
      runtime: commandRouting,
      source: "command_palette",
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
        recorder: InMemoryLifecycleRecorder(),
        appendActivity: { _, _, _, _ in TraceStubFailure.generic }
      )
    )

    let dispatchRecord = try Self.parseTraceObject(from: lines.lines, named: "action.dispatch")
    let events = try XCTUnwrap(dispatchRecord["events"] as? [[String: Any]])
    let appendFailedEvent = try XCTUnwrap(
      events.first { ($0["name"] as? String) == "activity_event.append.failed" }
    )
    XCTAssertEqual(appendFailedEvent["name"] as? String, "activity_event.append.failed")
  }

  func testPaletteProducerSpansAreRecorded() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    let lines = TraceTestLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in }
    )

    let openResult = runtime.commandRoutingRuntime.dispatcher.dispatch(
      ActionRequest(id: "command_palette.open"),
      context: ActionContextSnapshot(focusedWindowID: "window-1")
    )
    runtime.commandPaletteController.updateQuery("copy")
    runtime.commandPaletteController.runSelected()

    for _ in 0..<20
    where !lines.lines.contains(where: { $0.contains("storage.command_usage.record_use") }) {
      try await Task.sleep(nanoseconds: 20_000_000)
    }

    XCTAssertEqual(openResult, .succeeded(ActionDispatchReceipt(actionID: "command_palette.open")))
    _ = try Self.parseTraceObject(from: lines.lines, named: "palette.open")
    _ = try Self.parseTraceObject(from: lines.lines, named: "palette.search")
    _ = try Self.parseTraceObject(from: lines.lines, named: "palette.dispatch_selected")
    _ = try Self.parseTraceObject(from: lines.lines, named: "storage.command_usage.record_use")
  }

  func testActivityEventAppendRecordsStorageTraceSpan() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)
    let lines = TraceTestLineSink()
    let draft = ActivityLaunchRecorder.draft(
      forUnavailableActionID: "terminal.clear",
      reason: "No pane",
      diagnosticCode: "missing_pane",
      context: ActionContextSnapshot()
    )

    let appendError = ActivityLaunchRecorder.append(
      draft,
      store: store,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue)
    )

    XCTAssertNil(appendError)
    _ = try Self.parseTraceObject(from: lines.lines, named: "storage.activity_event.append")
  }

  private static func commandRoutingWithUnavailableCopyAction() throws -> CommandRoutingRuntime {
    try CommandRoutingLaunchBootstrap.runtime(
      configuration: nil,
      shellActions: unavailableCopyActionShellActions()
    )
  }

  private static func unavailableCopyActionShellActions() -> ShellActionHandlers {
    ShellActionHandlers(
      openCommandPalette: { _ in
        .succeeded(ActionDispatchReceipt(actionID: "command_palette.open"))
      },
      copyActionContext: { _ in
        .unavailable(
          ActionUnavailable(
            reason: "Action context copying is not available yet.",
            diagnosticCode: "missing_action_context_copy"
          ))
      }
    )
  }

  private static func parseTraceObject(
    from lines: [String],
    named name: String
  ) throws -> [String: Any] {
    guard let line = lines.first(where: { $0.contains("\"name\":\"\(name)\"") }) else {
      throw RuntimeLaunchTraceParseError.missingTraceLine(name: name)
    }
    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
  }
}

private enum RuntimeLaunchTraceParseError: Error {
  case missingTraceLine(name: String)
}

private enum TraceStubFailure: Error {
  case generic
}

private final class TraceTestLineSink: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []

  var lines: [String] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }

  func enqueue(_ line: String) {
    lock.lock()
    storage.append(line)
    lock.unlock()
  }
}
