import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class SessionRestoreSQLiteInspectionTests: XCTestCase {
  func testPreservesWorkspaceRowsAfterRuntimeRestore() throws {
    let databaseURL = try sqliteInspectionDatabaseURL()
    try? FileManager.default.removeItem(at: databaseURL)
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let sessionStore = SessionStore(database: database)
    let savedRows = try Self.inspectionRows()
    try sessionStore.replaceCurrentSession(savedRows, updatedAt: savedRows.updatedAt)

    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let plan = try planner.plan(from: savedRows, restoreOnStartup: .lastSession)
    let adapter = InspectionTerminalAdapter()
    _ = try RuntimeLaunchBootstrap.runtime(
      configuration: Self.configuration(),
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      restorePlan: plan,
      sessionPersistenceScheduler: EnvironmentSessionPersistenceScheduler(),
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )

    let restoredRows = try sessionStore.currentSessionRows()
    XCTAssertEqual(plan.mode, .restored)
    XCTAssertEqual(restoredRows, savedRows)
    XCTAssertEqual(restoredRows.workspaces.map(\.id), ["base", "workspace-main"])
    XCTAssertEqual(restoredRows.windows.map(\.selectedWorkspaceID), ["workspace-main"])
    XCTAssertEqual(restoredRows.workspaceTabs.map(\.workspaceID), ["base", "workspace-main"])
    XCTAssertEqual(restoredRows.workspaceTabs.map(\.id), ["tab-a", "tab-b"])
    XCTAssertEqual(restoredRows.paneTabs.map(\.id), ["pane-a", "pane-b", "pane-c"])
    XCTAssertEqual(restoredRows.layoutSnapshots.map(\.workspaceTabID), ["tab-a", "tab-b"])
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-a", "pane-b", "pane-c"])
    XCTAssertEqual(Set(adapter.prepareRequests.map(\.requestedCWD)).count, 2)

    let summary = try DatabaseSummaryStore(database: database).summary(
      databaseURL: databaseURL,
      recoveryState: .opened
    )
    XCTAssertEqual(summary.rowCounts["session_windows"], 1)
    XCTAssertEqual(summary.rowCounts["session_workspaces"], 2)
    XCTAssertEqual(summary.rowCounts["session_workspace_tabs"], 2)
    XCTAssertEqual(summary.rowCounts["session_pane_tabs"], 3)
    XCTAssertEqual(summary.rowCounts["session_layout_snapshots"], 2)
  }

  private static func configuration() -> ConfigurationBootstrapResult {
    var config = IbudoConfig.defaults
    config.session.restoreOnStartup = .lastSession
    return ConfigurationBootstrapResult(
      config: config,
      keymap: IbudoKeymap(bindings: []),
      paths: ConfigurationPaths(
        configURL: URL(fileURLWithPath: "/tmp/ibudo-config.toml"),
        keymapURL: URL(fileURLWithPath: "/tmp/ibudo-keymap.jsonc")
      ),
      createdFiles: [],
      configState: .loaded,
      keymapState: .loaded,
      diagnostics: []
    )
  }

  private static func inspectionRows() throws -> SessionRowSnapshot {
    let baseWorkspaceID = WorkspaceStore.defaultWorkspaceID
    let restoredWorkspaceID = SessionRestoreFixture.workspaceID
    let tabA = WorkspaceTabID("tab-a")
    let tabB = WorkspaceTabID("tab-b")
    let paneA = PaneContentID("pane-a")
    let paneB = PaneContentID("pane-b")
    let paneC = PaneContentID("pane-c")
    let homeCWD = FileManager.default.homeDirectoryForCurrentUser.path

    return try SessionRestoreFixture.rows(
      selectedTabID: tabB,
      selectedWorkspaceID: restoredWorkspaceID,
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(
          id: baseWorkspaceID,
          position: 0,
          name: "base",
          isDefault: true,
          selectedTabID: tabA
        ),
        SessionRestoreFixture.workspaceRow(
          id: restoredWorkspaceID,
          position: 1,
          name: "Feature",
          selectedTabID: tabB
        ),
      ],
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabA,
          generatedTitle: "Base",
          focusedPaneID: paneA,
          lastFocusedTerminalLikePaneID: paneB,
          focusHistory: [paneA, paneB]
        ),
        SessionRestoreFixture.tabPayload(
          id: tabB,
          generatedTitle: "Feature",
          focusedPaneID: paneC
        ),
      ],
      tabWorkspaceIDs: [baseWorkspaceID, restoredWorkspaceID],
      tabPositions: [1, 1],
      panes: [
        SessionRestoreFixture.panePayload(
          id: paneA,
          tabID: tabA,
          terminalContext: SessionRestoreFixture.terminalContext(
            requestedCWD: "/stale",
            reportedCWD: homeCWD
          )
        ),
        SessionRestoreFixture.panePayload(
          id: paneB,
          tabID: tabA,
          terminalContext: SessionRestoreFixture.terminalContext(requestedCWD: "/private/tmp")
        ),
        SessionRestoreFixture.panePayload(
          id: paneC,
          tabID: tabB,
          terminalContext: SessionRestoreFixture.terminalContext(requestedCWD: homeCWD)
        ),
      ],
      panePositions: [paneA.rawValue: 1, paneB.rawValue: 2, paneC.rawValue: 1],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabA,
          paneIDs: [paneA, paneB],
          slotIDs: ["stable-slot-a", "stable-slot-b"]
        ),
        SessionRestoreFixture.layoutPayload(
          tabID: tabB,
          paneIDs: [paneC],
          slotIDs: ["stable-slot-c"]
        ),
      ]
    )
  }
}

private func sqliteInspectionDatabaseURL() throws -> URL {
  let environmentKey = "IBUDO_SESSION_RESTORE_SQLITE_INSPECTION_DATABASE_URL"
  guard let path = ProcessInfo.processInfo.environment[environmentKey], !path.isEmpty else {
    throw XCTSkip("\(environmentKey) is not set")
  }
  return URL(fileURLWithPath: path)
}

@MainActor
private final class InspectionTerminalAdapter: TerminalRuntimeAdapter {
  private(set) var prepareRequests: [LocalTerminalLaunchRequest] = []
  private var handles: Set<PaneContentID> = []

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareRequests.append(request)
    handles.insert(request.paneContentID)
    return .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    NSView()
  }

  func focus(_ paneContentID: PaneContentID) {}

  func blur(_ paneContentID: PaneContentID) {}

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    handles.remove(paneContentID)
    return .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {
    handles.remove(paneContentID)
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard handles.contains(paneContentID) else {
      return nil
    }
    return TerminalRuntimeDebugSnapshot(paneContentID: paneContentID, state: .running)
  }
}
