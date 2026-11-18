import AppKit
import IbudoCore
import IbudoDiagnostics
@testable import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
final class ApplicationQuitConfirmationTests: XCTestCase {
  private let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()

  func testCancelledQuitLeavesRuntimeAndLayoutIntactAndCanBeRetried() async throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    adapter.requiresCloseConfirmation = true
    let runtime = try makeRuntime(adapter: adapter)
    let paneID = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first?.id)
    let originalTab = runtime.workspaceTabStore.selectedTab
    var promptCount = 0
    let cancelled = await runtime.applicationWillTerminate(confirmQuit: {
      promptCount += 1
      XCTAssertFalse(runtime.gitHubWorkflowCoordinator.isTerminating)
      return false
    }).value

    XCTAssertFalse(cancelled)
    XCTAssertEqual(promptCount, 1)
    XCTAssertFalse(runtime.gitHubWorkflowCoordinator.isTerminating)
    XCTAssertNil(runtime.gitHubWorkflowCoordinator.terminationTask)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab, originalTab)
    XCTAssertTrue(runtime.terminalRuntimeRegistry.isLive(paneID))
    XCTAssertNil(runtime.terminalRuntimeRegistry.pendingUserCloseConfirmationID(for: paneID))
    let cancelledTrace = try XCTUnwrap(quitTraces().first)
    XCTAssertEqual(cancelledTrace["status"] as? String, "cancelled")
    XCTAssertEqual(attributes(cancelledTrace)["confirmation_required"] as? Bool, true)
    XCTAssertEqual(attributes(cancelledTrace)["outcome"] as? String, "cancelled")
    XCTAssertEqual(eventNames(cancelledTrace), ["confirmation.shown", "confirmation.cancelled"])
    let cancelledActivity = try XCTUnwrap(quitActivities(runtime).first)
    XCTAssertEqual(cancelledActivity.eventType, "app.quit.cancelled")
    XCTAssertEqual(cancelledActivity.traceID, cancelledTrace["traceId"] as? String)
    XCTAssertEqual(cancelledActivity.spanID, cancelledTrace["spanId"] as? String)

    let accepted = await runtime.applicationWillTerminate(confirmQuit: {
      promptCount += 1
      return true
    }).value
    XCTAssertTrue(accepted)
    XCTAssertEqual(promptCount, 2)
    XCTAssertTrue(runtime.gitHubWorkflowCoordinator.isTerminating)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab, originalTab)
    let traces = try quitTraces()
    XCTAssertEqual(traces.count, 2)
    let confirmedTrace = try XCTUnwrap(traces.last)
    XCTAssertEqual(confirmedTrace["status"] as? String, "succeeded")
    XCTAssertEqual(attributes(confirmedTrace)["outcome"] as? String, "ready_to_terminate")
    XCTAssertEqual(eventNames(confirmedTrace), ["confirmation.shown", "confirmation.accepted", "shutdown.started"])
    let activities = try quitActivities(runtime)
    XCTAssertEqual(activities.count, 2)
    let confirmedActivity = try XCTUnwrap(activities.first { $0.eventType == "app.quit.confirmed" })
    XCTAssertEqual(confirmedActivity.traceID, confirmedTrace["traceId"] as? String)
    XCTAssertEqual(confirmedActivity.context.scopeType, .app)
  }

  func testIdleTerminalsQuitWithoutPrompt() async throws {
    let runtime = try makeRuntime(adapter: RecordingRuntimeMetadataTerminalAdapter())
    let accepted = await runtime.applicationWillTerminate(confirmQuit: {
      XCTFail("Idle terminals should not prompt")
      return false
    }).value
    XCTAssertTrue(accepted)
    XCTAssertTrue(runtime.gitHubWorkflowCoordinator.isTerminating)
    XCTAssertTrue(try quitActivities(runtime).isEmpty)
    let trace = try XCTUnwrap(quitTraces().first)
    XCTAssertEqual(attributes(trace)["confirmation_required"] as? Bool, false)
    XCTAssertEqual(attributes(trace)["outcome"] as? String, "ready_to_terminate")
    XCTAssertEqual(eventNames(trace), ["shutdown.started"])
  }

  func testDelegateCoalescesQuitRequestsAndResetsAfterCancel() async throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    adapter.requiresCloseConfirmation = true
    let runtime = try makeRuntime(adapter: adapter)
    var accepted = false
    var promptCount = 0
    var replies: [Bool] = []
    let delegate = AppDelegate(
      recorder: QuitLifecycleRecorder(), shouldActivateApplication: { false },
      activateApplication: {}, configureMainMenu: {},
      replyToApplicationShouldTerminate: { replies.append($0) })
    delegate.onApplicationShouldTerminate = {
      runtime.applicationWillTerminate(confirmQuit: {
        promptCount += 1
        return accepted
      })
    }

    XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateLater)
    XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateLater)
    for _ in 0..<100 where replies.isEmpty { await Task.yield() }
    XCTAssertEqual(replies, [false])
    XCTAssertEqual(promptCount, 1)

    accepted = true
    XCTAssertEqual(delegate.applicationShouldTerminate(.shared), .terminateLater)
    for _ in 0..<1000 where replies.count < 2 { await Task.yield() }
    XCTAssertEqual(replies, [false, true])
    XCTAssertEqual(promptCount, 2)
    XCTAssertEqual(try quitTraces().count, 2)
    XCTAssertEqual(try quitActivities(runtime).count, 2)
  }

  func testBlockedShutdownRecordsWarningAndFailedTrace() async throws {
    let runtime = try makeRuntime(adapter: RecordingRuntimeMetadataTerminalAdapter())
    runtime.gitHubWorkflowCoordinator.terminationTask = Task { false }

    let accepted = await runtime.applicationWillTerminate(confirmQuit: {
      XCTFail("Idle terminals should not prompt")
      return true
    }).value

    XCTAssertFalse(accepted)
    let trace = try XCTUnwrap(quitTraces().first)
    XCTAssertEqual(trace["status"] as? String, "failed")
    XCTAssertEqual(attributes(trace)["outcome"] as? String, "blocked")
    XCTAssertEqual(attributes(trace)["shutdown_stage"] as? String, "github")
    let activity = try XCTUnwrap(quitActivities(runtime).first)
    XCTAssertEqual(activity.eventType, "app.quit.blocked")
    XCTAssertEqual(activity.status, .blocked)
    XCTAssertEqual(activity.severity, .warning)
    XCTAssertEqual(activity.diagnosticCode, "app_quit_shutdown_blocked")
    XCTAssertEqual(activity.traceID, trace["traceId"] as? String)
  }

  func testActivityWriteFailureDoesNotChangeQuitDecision() async throws {
    let database = try RuntimeLaunchBootstrapTests.migratedDatabase()
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    adapter.requiresCloseConfirmation = true
    let runtime = try makeRuntime(adapter: adapter, database: database)
    try await database.queue.write { db in
      try db.execute(sql: """
        CREATE TRIGGER fail_quit_activity BEFORE INSERT ON activity_events
        WHEN NEW.event_type LIKE 'app.quit.%'
        BEGIN SELECT RAISE(FAIL, 'test activity write failure'); END
        """)
    }

    let cancelled = await runtime.applicationWillTerminate(confirmQuit: { false }).value
    XCTAssertFalse(cancelled)
    XCTAssertFalse(runtime.gitHubWorkflowCoordinator.isTerminating)
    let accepted = await runtime.applicationWillTerminate(confirmQuit: { true }).value
    XCTAssertTrue(accepted)
    XCTAssertTrue(try quitActivities(runtime).isEmpty)
    XCTAssertEqual(try quitTraces().map { $0["status"] as? String }, ["cancelled", "succeeded"])
    XCTAssertTrue(lines.lines.contains { $0.contains("storage.activity_event.append") && $0.contains("test activity write failure") })
  }

  private func makeRuntime(
    adapter: RecordingRuntimeMetadataTerminalAdapter, database: AppDatabase? = nil
  ) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database ?? RuntimeLaunchBootstrapTests.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter })
  }

  private func quitActivities(_ runtime: IbudoRuntime) throws -> [ActivityEventDraft] {
    try runtime.activityEventStore.recent(limit: 100).map(\.draft)
      .filter { $0.eventType.hasPrefix("app.quit.") }
  }

  private func quitTraces() throws -> [[String: Any]] {
    try lines.lines.compactMap { line in
      let value = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
      return value?["name"] as? String == "app.quit" ? value : nil
    }
  }

  private func attributes(_ trace: [String: Any]) -> [String: Any] {
    trace["attributes"] as? [String: Any] ?? [:]
  }

  private func eventNames(_ trace: [String: Any]) -> [String] {
    (trace["events"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
  }
}

private final class QuitLifecycleRecorder: AppLifecycleRecording {
  func record(_ event: LifecycleEvent) {}
}
