import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@MainActor
final class RuntimeLaunchBootstrapSessionRestoreTests: XCTestCase {
  func testRestorePlanDoesNotSeedRuntimeOrOverwriteSavedRowsBeforeDurableAction() throws {
    let harness = try Self.harness(restoreOnStartup: .lastSession)

    XCTAssertEqual(harness.plan.mode, .restored)
    XCTAssertEqual(harness.plan.selectedWorkspaceID?.rawValue, "workspace-main")
    XCTAssertEqual(harness.plan.workspaces.map(\.id.rawValue), ["base", "workspace-main"])
    XCTAssertEqual(harness.plan.workspaces.flatMap(\.tabs).map(\.id.rawValue), ["tab-a", "tab-b"])
    XCTAssertEqual(harness.runtime.workspaceStore.selectedWorkspaceID.rawValue, "base")
    XCTAssertEqual(harness.runtime.workspaceStore.workspaces.map(\.id.rawValue), ["base"])
    XCTAssertEqual(harness.runtime.workspaceTabStore.tabs.map(\.id.rawValue), ["tab-1"])
    XCTAssertEqual(
      harness.runtime.workspaceTabStore.tabs.flatMap { $0.paneContents.map(\.id.rawValue) },
      ["pane-1"])
    XCTAssertNil(harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-a"))
    XCTAssertNil(harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-b"))
    XCTAssertNil(harness.runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-c"))
    XCTAssertFalse(harness.adapter.prepareRequests.map(\.paneContentID).contains("pane-a"))
    XCTAssertFalse(harness.adapter.prepareRequests.map(\.paneContentID).contains("pane-b"))
    XCTAssertFalse(harness.adapter.prepareRequests.map(\.paneContentID).contains("pane-c"))
    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), harness.savedRows)
  }

  func testStartupPreservationSkipsStartupCallbacksUntilFirstDurableActionReplacesRows() throws {
    let harness = try Self.harness(restoreOnStartup: .lastSession)

    harness.runtime.sessionPersistenceCoordinator?.scheduleWrite(reason: "window.metadata")
    harness.runtime.sessionPersistenceCoordinator?.recordObservedLayoutMutation(
      reason: "pane.layout.geometry")
    harness.runtime.sessionPersistenceCoordinator?.recordObservedFocusMutation(reason: "pane.focus")
    harness.scheduler.runScheduled()
    harness.runtime.sessionPersistenceCoordinator?.flush(reason: "startup.flush")

    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), harness.savedRows)
    XCTAssertTrue(harness.traceLines.contains("startup_preserving_saved_rows"))

    try harness.dispatchSuccessfulDurableAction()

    let rows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(rows.workspaceTabs.map(\.id), ["tab-1", "tab-2"])
    XCTAssertEqual(rows.paneTabs.map(\.id), ["pane-1", "pane-2"])
    XCTAssertNotEqual(rows, harness.savedRows)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
  }

  func testStartupPreservationAllowsSuccessfulWorkspaceTabStoreMutationToReplaceRows() throws {
    let harness = try Self.harness(restoreOnStartup: .lastSession)

    harness.runtime.sessionPersistenceCoordinator?.recordWorkspaceTabStoreMutation(
      WorkspaceTabStoreMutationNotification(
        workspaceTabAction: ActionRequest(id: "workspace_tab.close"),
        result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close"))
      )
    )

    let rows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(rows.workspaceTabs.map(\.id), ["tab-1"])
    XCTAssertEqual(rows.paneTabs.map(\.id), ["pane-1"])
    XCTAssertNotEqual(rows, harness.savedRows)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
  }

  func testAppTerminationFlushBeforeDurableActionPreservesSavedRows() throws {
    let harness = try Self.harness(restoreOnStartup: .lastSession)

    harness.runtime.sessionPersistenceCoordinator?.scheduleDebouncedWrite(
      reason: "terminal.metadata")
    harness.runtime.sessionPersistenceCoordinator?.flushForAppTermination()
    harness.scheduler.runScheduled()

    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), harness.savedRows)
    XCTAssertTrue(harness.traceLines.contains("startup_preserving_saved_rows"))
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 0)
  }

  func testEmptyRestoreModePreservesRowsUntilDurableAction() throws {
    let harness = try Self.harness(restoreOnStartup: .empty)

    XCTAssertEqual(harness.plan.mode, .disabled)

    harness.runtime.sessionPersistenceCoordinator?.writeNow(reason: "window.metadata")
    harness.runtime.sessionPersistenceCoordinator?.flushForAppTermination()

    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), harness.savedRows)

    try harness.dispatchSuccessfulDurableAction()

    let rows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(rows.workspaceTabs.map(\.id), ["tab-1", "tab-2"])
    XCTAssertNotEqual(rows, harness.savedRows)
  }

  private static func harness(
    restoreOnStartup: IbudoConfig.RestoreOnStartup
  ) throws -> SessionRestoreHarness {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let savedRows = try Self.multiWorkspaceRows()
    try sessionStore.replaceCurrentSession(savedRows, updatedAt: savedRows.updatedAt)

    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    let plan = try planner.plan(
      from: try sessionStore.currentSessionRows(),
      restoreOnStartup: restoreOnStartup
    )
    let adapter = RecordingSessionRestoreTerminalAdapter()
    let scheduler = TestSessionPersistenceScheduler()
    let traceLines = TraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: Self.configuration(restoreOnStartup: restoreOnStartup),
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue),
      copyToPasteboard: { _ in },
      restorePlan: plan,
      sessionPersistenceScheduler: scheduler,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    return SessionRestoreHarness(
      runtime: runtime,
      sessionStore: sessionStore,
      savedRows: savedRows,
      plan: plan,
      adapter: adapter,
      scheduler: scheduler,
      traceLines: traceLines
    )
  }

  private static func configuration(
    restoreOnStartup: IbudoConfig.RestoreOnStartup
  ) -> ConfigurationBootstrapResult {
    var config = IbudoConfig.defaults
    config.session.restoreOnStartup = restoreOnStartup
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
}

@MainActor
private struct SessionRestoreHarness {
  let runtime: IbudoRuntime
  let sessionStore: SessionStore
  let savedRows: SessionRowSnapshot
  let plan: SessionRestorePlan
  let adapter: RecordingSessionRestoreTerminalAdapter
  let scheduler: TestSessionPersistenceScheduler
  let traceLines: TraceLineSink

  func dispatchSuccessfulDurableAction() throws {
    let request = ActionRequest(id: "workspace_tab.create")
    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      request,
      context: runtime.currentActionContext(focusedWindowID: "main-window"),
      runtime: runtime.commandRoutingRuntime,
      source: "test"
    )
    runtime.postDispatchObserver?(request, result)
    guard case .succeeded = result else {
      XCTFail("Expected workspace_tab.create to succeed")
      return
    }
  }
}

@MainActor
private final class RecordingSessionRestoreTerminalAdapter: TerminalRuntimeAdapter {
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
