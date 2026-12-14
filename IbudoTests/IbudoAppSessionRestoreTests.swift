import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoTerminalRuntime
import XCTest

@testable import IbudoStorage

@MainActor
final class IbudoAppSessionRestoreTests: XCTestCase {
  func testStartupPlanCompactsRowsAndRecordsPrunedWarnings() throws {
    var rows = try SessionRestoreFixture.validTwoTabRows()
    rows.paneTabs[1] = SessionPaneTabRow(
      id: "pane-b",
      workspaceTabID: "tab-a",
      position: 2,
      kind: PaneKind.terminal.rawValue,
      payload: "{",
      updatedAt: SessionRestoreFixture.now
    )
    let activityStore = InMemoryActivityEventSink()

    let plan = try AppSessionRestoreBootstrap.plan(
      rows: rows,
      defaultTerminalCWD: "/Users/example",
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      activityEventStore: activityStore
    )

    XCTAssertEqual(plan.mode, .restored)
    let workspace = try restoredWorkspace(plan)
    XCTAssertEqual(plan.selectedWorkspaceID, WorkspaceStore.defaultWorkspaceID)
    XCTAssertEqual(workspace.tabs.map(\.id.rawValue), ["tab-a", "tab-b"])
    XCTAssertEqual(workspace.tabs[0].paneContents.map(\.id.rawValue), ["pane-a"])
    XCTAssertTrue(plan.warnings.contains { $0.code == "invalid_json" && $0.recordID == "pane-b" })

    let events = try activityStore.recent(limit: 10)
    XCTAssertEqual(
      events.map(\.draft.eventType),
      [
        "storage.session.restore.warning",
        "storage.session.restore.warning",
      ])
    XCTAssertEqual(
      Set(events.compactMap(\.draft.diagnosticCode)), ["invalid_json", "invalid_layout"])
  }

  func testStartupPlanTraceCountsAllRestoredWorkspaceTabs() throws {
    var savedRows = try Self.multiWorkspaceRows()
    savedRows.layoutSnapshots.removeAll { $0.workspaceTabID == "tab-a" }
    let activityStore = InMemoryActivityEventSink()

    let plan = try AppSessionRestoreBootstrap.plan(
      rows: savedRows,
      defaultTerminalCWD: "/Users/example",
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      activityEventStore: activityStore
    )

    XCTAssertEqual(plan.mode, .restored)
    XCTAssertEqual(plan.selectedWorkspaceID?.rawValue, "workspace-main")
    XCTAssertEqual(plan.workspaces.map(\.id.rawValue), ["base", "workspace-main"])
    XCTAssertEqual(plan.tabs.map(\.id.rawValue), ["tab-b"])
    XCTAssertTrue(plan.warnings.contains { $0.code == "missing_layout" && $0.recordID == "tab-a" })
    XCTAssertTrue(
      try activityStore.recent(limit: 10).contains { event in
        event.draft.eventType == "storage.session.restore.warning"
          && event.draft.diagnosticCode == "missing_layout"
      })
  }

  func testStartupPlanExposesWorkspaceSpecificPruneWarningDiagnostics() throws {
    var savedRows = try SessionRestoreFixture.validTwoTabRows()
    savedRows.workspaces[0] = try SessionRestoreFixture.workspaceRow(
      id: WorkspaceID("workspace-mismatch"),
      position: 0,
      selectedTabID: WorkspaceTabID("tab-a"),
      payloadID: WorkspaceStore.defaultWorkspaceID
    )
    let activityStore = InMemoryActivityEventSink()

    let plan = try AppSessionRestoreBootstrap.plan(
      rows: savedRows,
      defaultTerminalCWD: "/Users/example",
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      activityEventStore: activityStore
    )

    XCTAssertTrue(
      plan.warnings.contains {
        $0.code == "workspace_id_mismatch" && $0.recordID == "workspace-mismatch"
      })
    let eventLimit = max(10, plan.warnings.count + 1)
    XCTAssertTrue(
      try activityStore.recent(limit: eventLimit).contains { event in
        event.draft.eventType == "storage.session.restore.warning"
          && event.draft.diagnosticCode == "workspace_id_mismatch"
      })
  }

  func testStartupPlanRecordsRecoveredDefaultWhenSavedStructureCannotBeRestored() throws {
    let rows = SessionRowSnapshot(
      windows: [],
      workspaceTabs: [
        SessionWorkspaceTabRow(
          id: "tab-a",
          windowID: SessionRestoreFixture.windowID,
          position: 1,
          payload: "{",
          updatedAt: SessionRestoreFixture.now
        )
      ],
      paneTabs: [],
      layoutSnapshots: [],
      updatedAt: SessionRestoreFixture.now
    )
    let activityStore = InMemoryActivityEventSink()

    let plan = try AppSessionRestoreBootstrap.plan(
      rows: rows,
      defaultTerminalCWD: "/Users/example",
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      activityEventStore: activityStore
    )

    XCTAssertEqual(plan.mode, .recoveredDefault)
    let diagnosticCodes = try activityStore.recent(limit: 10).compactMap(\.draft.diagnosticCode)
    XCTAssertTrue(diagnosticCodes.contains("invalid_json"))
    XCTAssertTrue(diagnosticCodes.contains("session_restore_recovered_default"))
  }

  func testStartupPlanTracesRecoveredDefaultWhenRestoredTabUsesDefaultLayout() throws {
    var rows = try SessionRestoreFixture.validTwoTabRows()
    rows.layoutSnapshots.removeAll { $0.workspaceTabID == "tab-a" }
    let activityStore = InMemoryActivityEventSink()

    let plan = try AppSessionRestoreBootstrap.plan(
      rows: rows,
      defaultTerminalCWD: "/Users/example",
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      activityEventStore: activityStore
    )

    XCTAssertEqual(plan.mode, .restored)
    XCTAssertEqual(try restoredWorkspace(plan).tabs.map(\.id.rawValue), ["tab-a", "tab-b"])
    XCTAssertTrue(plan.warnings.contains { $0.code == "missing_layout" && $0.recordID == "tab-a" })
    XCTAssertTrue(
      try activityStore.recent(limit: 10).contains { event in
        event.draft.eventType == "storage.session.restore.warning"
          && event.draft.diagnosticCode == "missing_layout"
      })
  }

  func testStartupPlanRecordsPanePruningWarningAsStorageActivityEvent() throws {
    var rows = try SessionRestoreFixture.validTwoTabRows()
    rows.paneTabs[0] = try Self.paneRowWithPayloadIDMismatch(rows.paneTabs[0])
    let activityStore = InMemoryActivityEventSink()

    let plan = try AppSessionRestoreBootstrap.plan(
      rows: rows,
      defaultTerminalCWD: "/Users/example",
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      activityEventStore: activityStore
    )

    XCTAssertEqual(plan.mode, .restored)
    XCTAssertTrue(
      plan.warnings.contains { $0.code == "pane_id_mismatch" && $0.recordID == "pane-a" })
    let events = try activityStore.recent(limit: 10)
    XCTAssertTrue(
      events.contains { event in
        event.draft.category == .storage
          && event.draft.eventType == "storage.session.restore.warning"
          && event.draft.diagnosticCode == "pane_id_mismatch"
      })
  }

  func testStartupPlanPassedToRuntimeAppliesRestoredStoreAndPreservesSavedRows() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let adapter = RecordingAppSessionRestoreTerminalAdapter()
    let scheduler = TestSessionPersistenceScheduler()
    let runtimeTraceRecorder = RuntimeTraceRecorder(lineSink: { _ in })
    let activityStore = InMemoryActivityEventSink()
    let plan = try AppSessionRestoreBootstrap.plan(
      rows: try Self.multiWorkspaceRows(),
      defaultTerminalCWD: "/Users/example",
      runtimeTraceRecorder: runtimeTraceRecorder,
      activityEventStore: activityStore
    )

    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: RuntimeLaunchBootstrapSessionRestoreTests.configuration(
        restoreOnStartup: .lastSession),
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      activityEventStore: activityStore,
      copyToPasteboard: { _ in },
      restorePlan: plan,
      sessionPersistenceScheduler: scheduler,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )

    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID.rawValue, "workspace-main")
    XCTAssertEqual(
      runtime.workspaceStore.workspaces.map(\.id.rawValue), ["base", "workspace-main"])
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.displayIndex), [1, 2])
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.name), ["base", "Feature"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID.rawValue, "tab-b")
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id.rawValue), ["tab-b"])
    XCTAssertEqual(
      runtime.workspaceTabStore.tabs.flatMap { $0.paneContents.map(\.id.rawValue) }, ["pane-c"])
    XCTAssertEqual(
      adapter.prepareRequests.map(\.paneContentID.rawValue), ["pane-a", "pane-b", "pane-c"])
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-a")?.state, .running)
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-b")?.state, .running)
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-c")?.state, .running)
  }

  private static func multiWorkspaceRows() throws -> SessionRowSnapshot {
    let baseWorkspaceID = WorkspaceStore.defaultWorkspaceID
    let restoredWorkspaceID = SessionRestoreFixture.workspaceID
    let tabA = WorkspaceTabID("tab-a")
    let tabB = WorkspaceTabID("tab-b")
    let paneA = PaneContentID("pane-a")
    let paneB = PaneContentID("pane-b")
    let paneC = PaneContentID("pane-c")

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
      panes: [
        SessionRestoreFixture.panePayload(id: paneA, tabID: tabA),
        SessionRestoreFixture.panePayload(id: paneB, tabID: tabA),
        SessionRestoreFixture.panePayload(id: paneC, tabID: tabB),
      ],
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

  private static func paneRowWithPayloadIDMismatch(_ row: SessionPaneTabRow) throws
    -> SessionPaneTabRow
  {
    SessionPaneTabRow(
      id: row.id,
      workspaceTabID: row.workspaceTabID,
      position: row.position,
      kind: row.kind,
      payload: try SessionRestoreFixture.json(
        SessionRestoreFixture.panePayload(
          id: PaneContentID("pane-mismatch"),
          tabID: WorkspaceTabID(row.workspaceTabID)
        )
      ),
      updatedAt: row.updatedAt
    )
  }
}

private func restoredWorkspace(_ plan: SessionRestorePlan) throws -> RestoredSessionWorkspace {
  try XCTUnwrap(plan.workspaces.first)
}

@MainActor
private final class RecordingAppSessionRestoreTerminalAdapter: TerminalRuntimeAdapter {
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
