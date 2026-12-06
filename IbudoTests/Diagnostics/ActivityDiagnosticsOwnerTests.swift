import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@testable import IbudoStorage
import XCTest
@testable import IbudoAppShell

@MainActor
final class ActivityDiagnosticsOwnerTests: XCTestCase {
  private enum Failure: Error { case sentinel }

  func testPanelCompositionSharesOwnerAndRecordsUICallbacks() async throws {
    let runtime = try RuntimeLaunchBootstrapTests.runtime()
    var copies: [String] = []
    var drafts: [ActivityEventDraft] = []
    runtime.activityDiagnostics = ActivityDiagnosticsOwner(
      context: { ActionContextDiagnosticsReport(context: .init(), now: $0) },
      services: { ActivityDiagnosticsServices() }, history: { [] },
      readDatabase: { nil }, readFailures: { [] }, writer: { nil },
      trace: RuntimeTraceRecorder(lineSink: { _ in }), appendActivity: { drafts.append($0) })
    let first = runtime.makeActivityDiagnosticsPanelController(copy: { copies.append($0); return true })
    let second = runtime.makeActivityDiagnosticsPanelController(copy: { _ in false })
    await first.activate()
    await second.activate()
    XCTAssertEqual(first.snapshot?.services.workspaceCount, second.snapshot?.services.workspaceCount)
    first.deactivate()
    await second.refresh()
    XCTAssertNotNil(second.snapshot)
    XCTAssertTrue(drafts.isEmpty, "Opening and successful refreshes must not append activity rows")
    first.copyReport()
    second.copyReport()
    XCTAssertEqual(copies.count, 1)
    XCTAssertEqual(drafts.map(\.status), [.succeeded, .failed])
    XCTAssertTrue(drafts.allSatisfy { $0.traceID != nil && $0.spanID != nil })
    XCTAssertEqual(first.message, "Report copied.")
    XCTAssertEqual(second.message, "Could not copy report. Try again.")
  }

  func testHistoryRefreshesDoNotAppendAndReadFailuresAreDeduplicated() {
    var drafts: [ActivityEventDraft] = []
    let owner = ActivityDiagnosticsOwner(
      context: { ActionContextDiagnosticsReport(context: .init(), now: $0) },
      services: { ActivityDiagnosticsServices() }, history: { [] },
      readDatabase: { nil }, readFailures: { [] }, writer: { nil },
      trace: RuntimeTraceRecorder(lineSink: { _ in }), appendActivity: { drafts.append($0) })
    for _ in 0..<10 {
      owner.recordHistory(action: "update", succeeded: true, count: 100, durationMilliseconds: 0)
    }
    XCTAssertTrue(drafts.isEmpty)
    for _ in 0..<10 {
      owner.recordHistory(action: "read", succeeded: false, count: 100, durationMilliseconds: 5)
    }
    XCTAssertEqual(drafts.count, 1)
    XCTAssertEqual(drafts.first?.diagnosticCode, "activity_history_read_failed")
    XCTAssertEqual(drafts.first?.recovery, .retryable)
    XCTAssertNotNil(drafts.first?.traceID)
    XCTAssertNotNil(drafts.first?.spanID)
  }

  func testReadIsPassiveAndQueryFailuresAreIndependentAndBounded() async {
    var drafts: [ActivityEventDraft] = []
    let owner = ActivityDiagnosticsOwner(
      context: { ActionContextDiagnosticsReport(context: .init(), now: $0) },
      services: { ActivityDiagnosticsServices() }, history: { [] },
      readDatabase: { throw Failure.sentinel }, readFailures: { [] }, writer: { nil },
      trace: RuntimeTraceRecorder(lineSink: { _ in }), appendActivity: { drafts.append($0) })
    let snapshot = await owner.read()
    XCTAssertEqual(snapshot.database, .failed)
    XCTAssertEqual(snapshot.failures, .available([]))
    XCTAssertNil(snapshot.writer)
    XCTAssertNil(snapshot.restore)
    XCTAssertTrue(drafts.isEmpty)
    for _ in 0..<20 { owner.recordRefresh(snapshot: snapshot, durationMilliseconds: 1) }
    XCTAssertEqual(drafts.count, 1)
    XCTAssertEqual(drafts.first?.diagnosticCode, ActivityDiagnosticsFailure.databaseRead.rawValue)
    owner.recordCopy(succeeded: false)
    owner.recordCopy(succeeded: true)
    XCTAssertEqual(drafts.suffix(2).map(\.status), [.failed, .succeeded])
    XCTAssertTrue(drafts.allSatisfy { $0.traceID != nil && $0.spanID != nil })
    XCTAssertTrue(drafts.allSatisfy { $0.metadata.isEmpty && $0.context.paneID == nil })
  }

  func testUnknownDatabaseIsNotFailureAndFailedHistoryRemainsDistinct() async {
    var drafts: [ActivityEventDraft] = []
    let owner = ActivityDiagnosticsOwner(
      context: { ActionContextDiagnosticsReport(context: .init(), now: $0) },
      services: { ActivityDiagnosticsServices() }, history: { [] },
      readDatabase: { nil }, readFailures: { throw Failure.sentinel }, writer: { nil },
      trace: RuntimeTraceRecorder(lineSink: { _ in }), appendActivity: { drafts.append($0) })
    let snapshot = await owner.read()
    XCTAssertEqual(snapshot.database, .unknown)
    XCTAssertEqual(snapshot.failures, .failed)
    owner.recordRefresh(snapshot: snapshot, durationMilliseconds: 1)
    XCTAssertEqual(drafts.map(\.diagnosticCode), [ActivityDiagnosticsFailure.failureRead.rawValue])
  }

  func testRuntimeReadsAllWorkspacesWithoutStartingPorts() async throws {
    let runtime = try RuntimeLaunchBootstrapTests.runtime()
    _ = runtime.workspaceStore.createWorkspace(name: "PRIVATE_SENTINEL")
    let before = await runtime.localPortDiscoveryStore.snapshot()
    let snapshot = await runtime.activityDiagnostics.read()
    XCTAssertEqual(snapshot.services.workspaceCount, runtime.workspaceStore.workspaces.count)
    XCTAssertEqual(snapshot.services.tabCount, runtime.workspaceStore.workspaces.flatMap { $0.tabStore.tabs }.count)
    XCTAssertGreaterThan(snapshot.services.workspaceCount, 1)
    XCTAssertNil(before)
    let after = await runtime.localPortDiscoveryStore.snapshot()
    XCTAssertNil(after)
    XCTAssertEqual(snapshot.services.portsState, .idle)
    XCTAssertEqual(snapshot.database, .unknown)
    XCTAssertFalse(String(describing: snapshot).contains("PRIVATE_SENTINEL"))
  }

  func testBootstrapRetainsSanitizedRestoreEvidenceAndMigrationMetadata() async throws {
    let runtime = try RuntimeLaunchBootstrapTests.runtime()
    let rows = try SessionRestoreFixture.rows(
      selectedTabID: "tab-a",
      tabs: [SessionRestoreFixture.tabPayload(id: "tab-a", focusedPaneID: "ssh-pane")],
      panes: [SessionRestoreFixture.panePayload(id: "ssh-pane", tabID: "tab-a", kind: .sshTerminal,
        terminalContext: nil, sshTerminalContext: SessionRestoreFixture.sshTerminalContext(
          rawHost: "PRIVATE_HOST", remoteCapabilitySessionID: "PRIVATE_SESSION", remoteCapabilityState: .ready))],
      layouts: [SessionRestoreFixture.layoutPayload(tabID: "tab-a", paneIDs: ["ssh-pane"], slotIDs: ["slot"])])
    var plan = try SessionRestorePlanner(defaultTerminalCWD: "/PRIVATE_PATH").plan(
      from: rows, restoreOnStartup: .lastSession)
    plan.warnings.append(.init(code: "missing_ssh_terminal_context", message: "PRIVATE_MESSAGE", recordID: "PRIVATE_ID"))
    plan.warnings.append(.init(code: "missing_layout", message: "PRIVATE_MESSAGE", recordID: "PRIVATE_ID"))
    plan.warnings.append(.init(code: "PRIVATE_CODE", message: "PRIVATE_MESSAGE", recordID: "PRIVATE_ID"))
    let storage = DatabaseBootstrapResult(database: runtime.database,
      databaseURL: URL(fileURLWithPath: "/PRIVATE_DATABASE"), schemaVersion: 0,
      appliedMigrations: [], pendingMigrations: [], recoveryState: .opened)
    runtime.installActivityDiagnostics(storage: storage, writer: nil, restorePlan: plan)
    let snapshot = await runtime.activityDiagnostics.read()
    let restore = try XCTUnwrap(snapshot.restore)
    XCTAssertEqual(restore.mode, .restored)
    XCTAssertEqual(restore.sshTerminalCount, 1)
    XCTAssertEqual(restore.sshPanesWithLiveIdentity, 0)
    XCTAssertEqual(restore.sshPanesWithRegistrations, 0)
    XCTAssertEqual(Array(restore.warnings.suffix(3)), [.missingSSHTerminalContext, .missingLayout, .unknown])
    guard case .available(let database) = snapshot.database else { return XCTFail("Expected database report") }
    XCTAssertEqual(database.pendingMigrationVersions, [])
    XCTAssertEqual(database.recoveryState, .opened)
    XCTAssertFalse(String(describing: snapshot).contains("PRIVATE"))
  }

}
