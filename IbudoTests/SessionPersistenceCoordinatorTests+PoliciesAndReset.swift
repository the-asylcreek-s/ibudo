import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@MainActor
extension SessionPersistenceCoordinatorTests {
  func testPreviewOpensAreForwardedAndNeitherLocalViewNorReconciledByTheAction() throws {
    let harness = try Self.harness()
    for actionID: ActionID in [
      "file_preview.open", "file_preview.open_remote_sibling", "file_tree.open_preview",
    ] {
      XCTAssertFalse(harness.coordinator.isLocalViewAction(actionID))
      XCTAssertFalse(RuntimePersistenceReconciliationPolicy.contains(actionID))
    }
    XCTAssertTrue(
      ForwardedFilesRuntime.previewActionIDs.contains("file_preview.open_remote_sibling"))
  }

  func testActivitySidebarActionsAreLocalViewAndReconciled() throws {
    let harness = try Self.harness()
    for actionID: ActionID in [
      "workspace_tab.toggle_activity_sidebar", "workspace_tab.show_activity_sidebar",
    ] {
      XCTAssertTrue(harness.coordinator.isLocalViewAction(actionID))
      XCTAssertTrue(RuntimePersistenceReconciliationPolicy.contains(actionID))
    }
  }

  func testPaneCreationIsForwardedAndNeitherLocalViewNorReconciledByTheAction() throws {
    let harness = try Self.harness()
    for actionID: ActionID in ["terminal.new_pane", "pane.split_right", "pane.split_down"] {
      XCTAssertFalse(harness.coordinator.isLocalViewAction(actionID))
      XCTAssertFalse(RuntimePersistenceReconciliationPolicy.contains(actionID))
    }
  }

  func testWrongResetConfirmationDoesNotResetServerOrRecordSuccessActivity() async throws {
    let transport = SessionPersistenceTransport(replies: [
      .read("initial", terminal: "pane-1"), .mutation("reset"),
    ])
    let harness = try Self.harness(transport: transport)

    let result = await SessionRestoreDiagnosticActionHandlers.resetServer(
      ActionRequest(id: "diagnostics.reset_session_restore"),
      confirmation: .confirmed("wrong-reset"),
      coordinator: harness.coordinator
    )

    guard case .failed(let failure) = result else {
      return XCTFail("Expected wrong confirmation to fail")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "wrong_confirmation")
    let submissions = await transport.submissions
    XCTAssertTrue(submissions.isEmpty)
    XCTAssertFalse(
      try harness.activityEventStore.recent(limit: 20)
        .map(\.draft)
        .contains { $0.eventType == "storage.session.reset" && $0.status == .succeeded }
    )
  }

  func testServerResetSuccessRecordsTraceAndActivityEvent() async throws {
    let transport = SessionPersistenceTransport(replies: [
      .read("initial", terminal: "pane-1"), .mutation("reset"),
    ])
    let harness = try Self.harness(transport: transport)

    try await harness.coordinator.resetServerSessionRestore()

    let event = try XCTUnwrap(
      try harness.activityEventStore.recent(limit: 20).map(\.draft).first {
        $0.eventType == "storage.session.reset"
      }
    )
    XCTAssertEqual(event.category, .storage)
    XCTAssertEqual(event.status, .succeeded)
    XCTAssertEqual(event.severity, .info)
    XCTAssertEqual(event.summary, "Session restore reset")
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.reset").count, 1)
    XCTAssertTrue(harness.traceLines.contains("session_restore_reset_succeeded"))
  }

  func testServerResetFailureRecordsTraceAndActivityEvent() async throws {
    let transport = SessionPersistenceTransport(replies: [.unavailable("unavailable")])
    let harness = try Self.harness(transport: transport)

    do {
      try await harness.coordinator.resetServerSessionRestore()
      XCTFail("Expected resetServerSessionRestore to throw")
    } catch {}

    let event = try XCTUnwrap(
      try harness.activityEventStore.recent(limit: 20).map(\.draft).first {
        $0.eventType == "storage.session.reset"
      }
    )
    XCTAssertEqual(event.category, .storage)
    XCTAssertEqual(event.status, .failed)
    XCTAssertEqual(event.severity, .error)
    XCTAssertEqual(event.summary, "Session restore reset failed")
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.reset").count, 1)
    XCTAssertTrue(harness.traceLines.contains("session_restore_reset_failed"))
  }

  func testThrowingServerResetActionHandlerReturnsFailedResultAndRecordsActivityEvent() async throws {
    let transport = SessionPersistenceTransport(replies: [.unavailable("unavailable")])
    let harness = try Self.harness(transport: transport)

    let result = await SessionRestoreDiagnosticActionHandlers.resetServer(
      ActionRequest(id: "diagnostics.reset_session_restore"),
      confirmation: .confirmed("reset-session-restore"),
      coordinator: harness.coordinator
    )

    guard case .failed(let failure) = result else {
      return XCTFail("Expected failed reset result")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "session_restore_reset_failed")
    let event = try XCTUnwrap(
      try harness.activityEventStore.recent(limit: 20).map(\.draft).first {
        $0.eventType == "storage.session.reset"
      }
    )
    XCTAssertEqual(event.status, .failed)
  }
}
