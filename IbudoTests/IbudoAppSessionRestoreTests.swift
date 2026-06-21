import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@MainActor
final class IbudoAppSessionRestoreTests: XCTestCase {
  func testStartupPlanReadsRowsRecordsDiagnosticsAndPreservesRowsWhenRestoreIsEmpty() throws {
    let harness = try Self.harness(restoreOnStartup: .empty)
    let activityStore = ActivityEventStore(database: harness.database)

    let plan = try AppSessionRestoreBootstrap.plan(
      sessionStore: harness.sessionStore,
      configuration: Self.configuration(restoreOnStartup: .empty),
      defaultTerminalCWD: "/Users/example",
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: harness.traceLines.enqueue),
      activityEventStore: activityStore
    )

    XCTAssertEqual(plan.mode, .disabled)
    XCTAssertTrue(plan.preservesExistingRowsOnFreshStartup)
    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), harness.savedRows)

    let planRecord = try XCTUnwrap(
      harness.traceLines.attributes(named: "storage.session.restore_plan"))
    XCTAssertEqual(planRecord["session.row_count"] as? Double, 8)
    XCTAssertEqual(planRecord["session.tab_count"] as? Double, 0)
    XCTAssertEqual(planRecord["session.pane_count"] as? Double, 0)
    XCTAssertEqual(planRecord["session.layout_count"] as? Double, 0)
    XCTAssertEqual(planRecord["session.restore_mode"] as? String, "disabled")
    XCTAssertEqual(planRecord["session.warning_count"] as? Double, 0)
    XCTAssertTrue(try activityStore.recent(limit: 10).isEmpty)
  }

  func testStartupPlanCompactsRowsAndRecordsPrunedWarnings() throws {
    let harness = try Self.harness(restoreOnStartup: .lastSession)
    var rows = harness.savedRows
    rows.paneTabs[1] = SessionPaneTabRow(
      id: "pane-b",
      workspaceTabID: "tab-a",
      position: 2,
      kind: PaneKind.terminal.rawValue,
      payload: "{",
      updatedAt: SessionRestoreFixture.now
    )
    try harness.sessionStore.replaceCurrentSession(rows, updatedAt: rows.updatedAt)
    let activityStore = ActivityEventStore(database: harness.database)

    let plan = try AppSessionRestoreBootstrap.plan(
      sessionStore: harness.sessionStore,
      configuration: Self.configuration(restoreOnStartup: .lastSession),
      defaultTerminalCWD: "/Users/example",
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: harness.traceLines.enqueue),
      activityEventStore: activityStore
    )

    XCTAssertEqual(plan.mode, .restored)
    XCTAssertEqual(plan.tabs.map(\.id.rawValue), ["tab-a", "tab-b"])
    XCTAssertEqual(plan.tabs[0].paneContents.map(\.id.rawValue), ["pane-a"])
    XCTAssertTrue(plan.warnings.contains { $0.code == "invalid_json" && $0.recordID == "pane-b" })

    let planRecord = try XCTUnwrap(
      harness.traceLines.attributes(named: "storage.session.restore_plan"))
    XCTAssertEqual(planRecord["session.row_count"] as? Double, 8)
    XCTAssertEqual(planRecord["session.tab_count"] as? Double, 2)
    XCTAssertEqual(planRecord["session.pane_count"] as? Double, 2)
    XCTAssertEqual(planRecord["session.layout_count"] as? Double, 2)
    XCTAssertEqual(planRecord["session.restore_mode"] as? String, "restored")
    XCTAssertEqual(planRecord["session.warning_count"] as? Double, 2)
    XCTAssertNotNil(harness.traceLines.record(named: "storage.session.restore_pruned"))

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

  func testStartupPlanRecordsRecoveredDefaultWhenSavedStructureCannotBeRestored() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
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
    try sessionStore.replaceCurrentSession(rows, updatedAt: rows.updatedAt)
    let traceLines = AppSessionRestoreTraceLineSink()
    let activityStore = ActivityEventStore(database: database)

    let plan = try AppSessionRestoreBootstrap.plan(
      sessionStore: sessionStore,
      configuration: Self.configuration(restoreOnStartup: .lastSession),
      defaultTerminalCWD: "/Users/example",
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue),
      activityEventStore: activityStore
    )

    XCTAssertEqual(plan.mode, .recoveredDefault)
    XCTAssertTrue(plan.preservesExistingRowsOnFreshStartup)
    XCTAssertNotNil(traceLines.record(named: "storage.session.restore_recovered_default"))
    let diagnosticCodes = try activityStore.recent(limit: 10).compactMap(\.draft.diagnosticCode)
    XCTAssertTrue(diagnosticCodes.contains("invalid_json"))
    XCTAssertTrue(diagnosticCodes.contains("session_restore_recovered_default"))
  }

  func testStartupPlanTracesRecoveredDefaultWhenRestoredTabUsesDefaultLayout() throws {
    let harness = try Self.harness(restoreOnStartup: .lastSession)
    var rows = harness.savedRows
    rows.layoutSnapshots.removeAll { $0.workspaceTabID == "tab-a" }
    try harness.sessionStore.replaceCurrentSession(rows, updatedAt: rows.updatedAt)
    let activityStore = ActivityEventStore(database: harness.database)

    let plan = try AppSessionRestoreBootstrap.plan(
      sessionStore: harness.sessionStore,
      configuration: Self.configuration(restoreOnStartup: .lastSession),
      defaultTerminalCWD: "/Users/example",
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: harness.traceLines.enqueue),
      activityEventStore: activityStore
    )

    XCTAssertEqual(plan.mode, .restored)
    XCTAssertEqual(plan.tabs.map(\.id.rawValue), ["tab-a", "tab-b"])
    XCTAssertTrue(plan.warnings.contains { $0.code == "missing_layout" && $0.recordID == "tab-a" })
    XCTAssertNotNil(harness.traceLines.record(named: "storage.session.restore_recovered_default"))
    XCTAssertTrue(
      try activityStore.recent(limit: 10).contains { event in
        event.draft.eventType == "storage.session.restore.warning"
          && event.draft.diagnosticCode == "missing_layout"
      })
  }

  func testStartupPlanRecordsPanePruningWarningAsStorageActivityEvent() throws {
    let harness = try Self.harness(restoreOnStartup: .lastSession)
    var rows = harness.savedRows
    rows.paneTabs[0] = try Self.paneRowWithPayloadIDMismatch(rows.paneTabs[0])
    try harness.sessionStore.replaceCurrentSession(rows, updatedAt: rows.updatedAt)
    let activityStore = ActivityEventStore(database: harness.database)

    let plan = try AppSessionRestoreBootstrap.plan(
      sessionStore: harness.sessionStore,
      configuration: Self.configuration(restoreOnStartup: .lastSession),
      defaultTerminalCWD: "/Users/example",
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: harness.traceLines.enqueue),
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

  func testStartupPlanPassedToRuntimeKeepsFreshDefaultStoreAndPreservesSavedRows() throws {
    let harness = try Self.harness(restoreOnStartup: .lastSession)
    let adapter = RecordingAppSessionRestoreTerminalAdapter()
    let scheduler = TestSessionPersistenceScheduler()
    let runtimeTraceRecorder = RuntimeTraceRecorder(lineSink: harness.traceLines.enqueue)
    let activityStore = ActivityEventStore(database: harness.database)
    let plan = try AppSessionRestoreBootstrap.plan(
      sessionStore: harness.sessionStore,
      configuration: Self.configuration(restoreOnStartup: .lastSession),
      defaultTerminalCWD: "/Users/example",
      runtimeTraceRecorder: runtimeTraceRecorder,
      activityEventStore: activityStore
    )

    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: Self.configuration(restoreOnStartup: .lastSession),
      database: harness.database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      activityEventStore: activityStore,
      copyToPasteboard: { _ in },
      restorePlan: plan,
      sessionPersistenceScheduler: scheduler,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )

    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id.rawValue), ["tab-1"])
    XCTAssertEqual(
      runtime.workspaceTabStore.tabs.flatMap { $0.paneContents.map(\.id.rawValue) }, ["pane-1"])
    XCTAssertNil(runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-a"))
    XCTAssertNil(runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-b"))
    XCTAssertNil(runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-c"))
    XCTAssertFalse(adapter.prepareRequests.map(\.paneContentID.rawValue).contains("pane-a"))

    runtime.sessionPersistenceCoordinator?.writeNow(reason: "window.metadata")
    XCTAssertEqual(try harness.sessionStore.currentSessionRows(), harness.savedRows)
    XCTAssertTrue(harness.traceLines.contains("startup_preserving_saved_rows"))
  }

  private static func harness(restoreOnStartup: IbudoConfig.RestoreOnStartup) throws
    -> AppSessionRestoreHarness
  {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let savedRows = try SessionRestoreFixture.validTwoTabRows()
    try sessionStore.replaceCurrentSession(savedRows, updatedAt: savedRows.updatedAt)
    return AppSessionRestoreHarness(
      database: database,
      sessionStore: sessionStore,
      savedRows: savedRows,
      traceLines: AppSessionRestoreTraceLineSink()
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

@MainActor
private struct AppSessionRestoreHarness {
  let database: AppDatabase
  let sessionStore: SessionStore
  let savedRows: SessionRowSnapshot
  let traceLines: AppSessionRestoreTraceLineSink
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

private final class AppSessionRestoreTraceLineSink: @unchecked Sendable {
  private let lock = NSLock()
  private var storedLines: [String] = []

  var lines: [String] {
    lock.lock()
    defer { lock.unlock() }
    return storedLines
  }

  func enqueue(_ line: String) {
    lock.lock()
    storedLines.append(line)
    lock.unlock()
  }

  func contains(_ pattern: String) -> Bool {
    lines.contains { $0.contains(pattern) }
  }

  func record(named name: String) -> [String: Any]? {
    records(named: name).first
  }

  func attributes(named name: String) -> [String: Any]? {
    record(named: name)?["attributes"] as? [String: Any]
  }

  func records(named name: String) -> [[String: Any]] {
    lines.compactMap { line in
      guard line.contains(#""name":"\#(name)""#),
        let data = line.data(using: .utf8)
      else {
        return nil
      }
      return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
  }
}
