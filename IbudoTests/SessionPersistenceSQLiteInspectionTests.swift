import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@MainActor
final class SessionPersistenceSQLiteInspectionTests: XCTestCase {
  func testPersistsProductionDispatchSnapshot() throws {
    let databaseURL = try sqliteInspectionDatabaseURL()
    try? FileManager.default.removeItem(at: databaseURL)
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      sessionPersistenceScheduler: EnvironmentSessionPersistenceScheduler(),
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let observer = try XCTUnwrap(runtime.postDispatchObserver)

    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    XCTAssertNotNil(projection.selectedBonsplitSurface())

    let split = ActionRequest(id: "pane.split_right")
    let splitResult = RuntimeLaunchBootstrap.dispatchWithTrace(
      split,
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      runtime: runtime.commandRoutingRuntime,
      source: "test"
    )
    XCTAssertEqual(splitResult, .succeeded(ActionDispatchReceipt(actionID: "pane.split_right")))
    observer(split, splitResult)

    let create = ActionRequest(id: "workspace_tab.create")
    let createResult = RuntimeLaunchBootstrap.dispatchWithTrace(
      create,
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      runtime: runtime.commandRoutingRuntime,
      source: "test"
    )
    XCTAssertEqual(
      createResult, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    observer(create, createResult)
    runtime.sessionPersistenceCoordinator?.flush(reason: "inspection")

    let summary = try DatabaseSummaryStore(database: database).summary(
      databaseURL: databaseURL,
      recoveryState: .opened
    )
    XCTAssertEqual(summary.rowCounts["session_windows"], 1)
    XCTAssertEqual(summary.rowCounts["session_workspaces"], 1)
    XCTAssertEqual(summary.rowCounts["session_workspace_tabs"], 2)
    XCTAssertEqual(summary.rowCounts["session_pane_tabs"], 3)
    XCTAssertEqual(summary.rowCounts["session_layout_snapshots"], 2)
    XCTAssertTrue(try database.tableExists(["session", "workspaces"].joined(separator: "_")))

    let rows = try SessionStore(database: database).currentSessionRows()
    XCTAssertEqual(
      rows.windows.map(\.selectedWorkspaceID),
      [WorkspaceStore.defaultWorkspaceID.rawValue]
    )
    XCTAssertEqual(rows.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID.rawValue])
    XCTAssertEqual(
      rows.workspaceTabs.map(\.workspaceID),
      [WorkspaceStore.defaultWorkspaceID.rawValue, WorkspaceStore.defaultWorkspaceID.rawValue]
    )
    XCTAssertEqual(rows.paneTabs.count, 3)
    XCTAssertEqual(rows.layoutSnapshots.count, 2)
  }
}

private func sqliteInspectionDatabaseURL() throws -> URL {
  let environmentKey = "IBUDO_SESSION_RESTORE_SQLITE_INSPECTION_DATABASE_URL"
  guard let path = ProcessInfo.processInfo.environment[environmentKey], !path.isEmpty else {
    throw XCTSkip("\(environmentKey) is not set")
  }
  return URL(fileURLWithPath: path)
}
