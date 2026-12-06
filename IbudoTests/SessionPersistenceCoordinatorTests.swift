import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@MainActor
final class SessionPersistenceCoordinatorTests: XCTestCase {
  func testSuccessfulDurableActionWritesSnapshotRows() throws {
    let harness = try Self.harness()

    harness.coordinator.recordDispatch(
      request: ActionRequest(id: "workspace_tab.select"),
      result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select"))
    )

    let rows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(rows.windows.map(\.id), ["main-window"])
    XCTAssertEqual(rows.workspaceTabs.map(\.id), ["tab-1"])
    XCTAssertEqual(rows.paneTabs.map(\.id), ["pane-1"])
    XCTAssertEqual(rows.layoutSnapshots.map(\.workspaceTabID), ["tab-1"])
  }

  func testFailedUnavailableAndConfirmationResultsDoNotWrite() throws {
    let harness = try Self.harness()

    harness.coordinator.recordDispatch(
      request: ActionRequest(id: "workspace_tab.select"),
      result: .failed(
        ActionDispatchFailure(
          message: "failed",
          diagnostic: ActionDispatchDiagnostic(
            actionID: "workspace_tab.select",
            domain: .system,
            severity: .error,
            recovery: .needsUserAction,
            message: "failed",
            diagnosticCode: "failed"
          )
        )
      )
    )
    harness.coordinator.recordDispatch(
      request: ActionRequest(id: "workspace_tab.select"),
      result: .unavailable(ActionUnavailable(reason: "unavailable", diagnosticCode: "unavailable"))
    )
    harness.coordinator.recordDispatch(
      request: ActionRequest(id: "workspace_tab.select"),
      result: .requiresConfirmation(
        ActionConfirmationPrompt(title: "Confirm", message: "Confirm?", destructive: false)
      )
    )

    XCTAssertEqual(try harness.sessionStore.currentSessionRows().windows, [])
  }

  func testRuntimeSSHNewPaneDispatchWritesDurableSnapshot() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      sshCurrentProfileRead: SSHProfileActionFixture.read,
      sessionPersistenceScheduler: TestSessionPersistenceScheduler(),
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    XCTAssertNotNil(projection.selectedBonsplitSurface())
    let request = SSHProfileActionFixture.request(address: "prod")
    let result = try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
      request,
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      runtime: runtime.commandRoutingRuntime,
      source: "test"
    )
    runtime.postDispatchObserver?(request, result)

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "ssh.connect_profile")))
    let rows = try SessionStore(database: database).currentSessionRows()
    XCTAssertEqual(rows.paneTabs.count, 2)
    XCTAssertTrue(rows.paneTabs.map(\.kind).contains(PaneKind.sshTerminal.rawValue))
  }

  func testSkipWhileRestoreApplyingForAllWriteEntrypoints() throws {
    let harness = try Self.harness()
    harness.coordinator.beginApplyingRestore()

    harness.coordinator.scheduleWrite(reason: "schedule")
    harness.coordinator.scheduleDebouncedWrite(reason: "debounced")
    harness.scheduler.runScheduled()
    harness.coordinator.writeNow(reason: "write_now")
    harness.coordinator.flush(reason: "flush")

    XCTAssertEqual(try harness.sessionStore.currentSessionRows().windows, [])
    XCTAssertGreaterThanOrEqual(
      harness.traceLines.records(named: "storage.session.write_skipped").count,
      4
    )
    XCTAssertGreaterThanOrEqual(harness.traceLines.matching("restore_applying").count, 4)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 0)
  }

  func testQueuedDebouncedWriteDoesNotFlushWhileRestoreApplying() throws {
    let harness = try Self.harness()

    harness.coordinator.scheduleDebouncedWrite(reason: "before_restore")
    harness.coordinator.beginApplyingRestore()
    harness.scheduler.runScheduled()

    XCTAssertEqual(try harness.sessionStore.currentSessionRows().windows, [])
    XCTAssertTrue(harness.traceLines.contains("restore_applying"))
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write_skipped").count, 1)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 0)
  }

  func testScopedRestoreApplicationSuppressesWritesThenReopensDurableWrites() throws {
    let harness = try Self.harness()

    harness.coordinator.withApplyingRestore(when: true) {
      harness.coordinator.scheduleWrite(reason: "restore.metadata")
      harness.coordinator.writeNow(reason: "restore.write_now")
    }
    harness.coordinator.recordDispatch(
      request: ActionRequest(id: "workspace_tab.select"),
      result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select"))
    )

    let rows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(rows.workspaceTabs.map(\.id), ["tab-1"])
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write_skipped").count, 2)
    XCTAssertTrue(harness.traceLines.contains("restore_applying"))
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
  }

  func testScopedRestoreApplicationPreservesOuterApplyGuard() throws {
    let harness = try Self.harness()

    harness.coordinator.beginApplyingRestore()
    harness.coordinator.withApplyingRestore(when: true) {
      harness.coordinator.scheduleWrite(reason: "inner_restore")
    }
    harness.coordinator.writeNow(reason: "outer_restore")

    XCTAssertEqual(try harness.sessionStore.currentSessionRows().windows, [])
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write_skipped").count, 2)
    XCTAssertGreaterThanOrEqual(harness.traceLines.matching("restore_applying").count, 2)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 0)
  }

  func testDebouncedWritesCoalesceToLatestReasonAndTraceCounts() throws {
    let harness = try Self.harness()

    harness.coordinator.scheduleDebouncedWrite(reason: "first")
    harness.coordinator.scheduleDebouncedWrite(reason: "latest")
    harness.scheduler.runScheduled()

    XCTAssertEqual(try harness.sessionStore.currentSessionRows().workspaceTabs.count, 1)
    XCTAssertTrue(harness.traceLines.contains("superseded"))
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write_skipped").count, 1)
    let writeTrace = try XCTUnwrap(
      harness.traceLines.records(named: "storage.session.write").first
    )
    XCTAssertTrue(writeTrace.contains("latest"))
    XCTAssertTrue(writeTrace.contains("workspace_tab_count"))
    XCTAssertTrue(writeTrace.contains("pane_count"))
    XCTAssertTrue(writeTrace.contains("layout_count"))
  }

  func testWritePersistsFullSnapshotFromSelectedNonBaseWorkspace() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let traceLines = TraceLineSink()
    let workspaceStore = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = workspaceStore.createWorkspace(name: "Feature")
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: sessionStore,
      writeSnapshotProvider: {
        SessionPersistenceWriteSnapshot(workspaceStore: workspaceStore)
      },
      actionRegistry: try ActionRegistry.builtIns(),
      scheduler: TestSessionPersistenceScheduler(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue)
    )

    coordinator.writeNow(reason: "window.metadata")

    let rows = try sessionStore.currentSessionRows()
    XCTAssertEqual(rows.windows.map(\.selectedWorkspaceID), ["workspace-1"])
    XCTAssertEqual(rows.workspaces.map(\.id), ["base", "workspace-1"])
    XCTAssertEqual(rows.workspaceTabs.map(\.workspaceID), ["base", "workspace-1"])
    XCTAssertEqual(traceLines.records(named: "storage.session.write").count, 1)
    XCTAssertFalse(traceLines.contains("non_base_workspace_legacy_session_write"))
  }

  func testDebouncedBaseOriginWritePersistsCapturedBaseSnapshotAfterSelectionChanges() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let scheduler = TestSessionPersistenceScheduler()
    let workspaceStore = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab")
    )
    let baseTabID = workspaceStore.selectedTabStore.selectedTabID.rawValue
    _ = workspaceStore.createWorkspace(name: "Feature")
    let featureWorkspaceID = workspaceStore.selectedWorkspaceID
    _ = workspaceStore.selectWorkspace(WorkspaceStore.defaultWorkspaceID)
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: sessionStore,
      writeSnapshotProvider: {
        SessionPersistenceWriteSnapshot(workspaceStore: workspaceStore)
      },
      actionRegistry: try ActionRegistry.builtIns(),
      scheduler: scheduler,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in })
    )

    coordinator.scheduleDebouncedWrite(reason: "terminal.metadata")
    _ = workspaceStore.selectWorkspace(featureWorkspaceID)
    scheduler.runScheduled()

    let rows = try sessionStore.currentSessionRows()
    XCTAssertEqual(rows.windows.map(\.selectedWorkspaceID), ["base"])
    XCTAssertEqual(rows.workspaces.map(\.id), ["base", "workspace-1"])
    XCTAssertEqual(rows.workspaceTabs.map(\.id), [baseTabID, "tab-2"])
  }

  func testNonBaseDebouncedMetadataSupersedesWithCapturedFullSnapshot() throws {
    let harness = try Self.multiWorkspaceHarness()

    harness.coordinator.scheduleDebouncedWrite(reason: "base.terminal.metadata")
    _ = harness.workspaceStore.createWorkspace(name: "Feature")
    harness.coordinator.scheduleDebouncedWrite(reason: "feature.terminal.metadata")
    harness.scheduler.runScheduled()

    let rows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(rows.windows.map(\.selectedWorkspaceID), ["workspace-1"])
    XCTAssertEqual(rows.workspaces.map(\.id), ["base", "workspace-1"])
    XCTAssertEqual(
      try Self.decodedWorkspaceTabPayloads(from: rows).map(\.workspaceID),
      [
        "base", "workspace-1",
      ])
    XCTAssertFalse(harness.traceLines.contains("non_base_workspace_legacy_session_write"))
    XCTAssertTrue(harness.traceLines.contains("superseded"))
  }

  func testDebouncedNonBaseOriginWritePersistsCapturedSnapshotAfterSelectionReturnsToBase() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let scheduler = TestSessionPersistenceScheduler()
    let traceLines = TraceLineSink()
    let workspaceStore = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = workspaceStore.createWorkspace(name: "Feature")
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: sessionStore,
      writeSnapshotProvider: {
        SessionPersistenceWriteSnapshot(workspaceStore: workspaceStore)
      },
      actionRegistry: try ActionRegistry.builtIns(),
      scheduler: scheduler,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue)
    )

    coordinator.scheduleDebouncedWrite(reason: "terminal.metadata")
    _ = workspaceStore.selectWorkspace(WorkspaceStore.defaultWorkspaceID)
    scheduler.runScheduled()

    let rows = try sessionStore.currentSessionRows()
    XCTAssertEqual(rows.windows.map(\.selectedWorkspaceID), ["workspace-1"])
    XCTAssertEqual(rows.workspaces.map(\.id), ["base", "workspace-1"])
    XCTAssertFalse(traceLines.contains("non_base_workspace_legacy_session_write"))
  }

  func testTerminalMetadataDebouncedWriteWaitsForSchedulerBeforePersistingRows() throws {
    let harness = try Self.harness()

    harness.coordinator.scheduleDebouncedWrite(reason: "terminal.metadata.cwd_changed")

    XCTAssertEqual(try harness.sessionStore.currentSessionRows().windows, [])

    harness.scheduler.runScheduled()

    XCTAssertEqual(try harness.sessionStore.currentSessionRows().windows.map(\.id), ["main-window"])
  }

  func testFailedDebouncedProjectionClearsEarlierPendingSnapshot() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let savedRows = try SessionRestoreFixture.validTwoTabRows()
    try sessionStore.replaceCurrentSession(savedRows, updatedAt: savedRows.updatedAt)
    let scheduler = TestSessionPersistenceScheduler()
    let traceLines = TraceLineSink()
    let windowMetadataProvider = TestSessionWindowMetadataProvider()
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: sessionStore,
      workspaceTabStore: WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab")),
      actionRegistry: try ActionRegistry.builtIns(),
      windowMetadataProvider: windowMetadataProvider.snapshot,
      scheduler: scheduler,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue)
    )

    coordinator.scheduleDebouncedWrite(reason: "terminal.metadata.valid")
    windowMetadataProvider.metadata = SessionWindowMetadata(
      frame: SessionWindowFramePayloadV1(x: .infinity, y: 20, width: 900, height: 600),
      isMiniaturized: false,
      isFullscreen: false
    )
    coordinator.scheduleDebouncedWrite(reason: "terminal.metadata.invalid")
    scheduler.runScheduled()

    XCTAssertEqual(try sessionStore.currentSessionRows(), savedRows)
    XCTAssertEqual(traceLines.records(named: "storage.session.write").count, 0)
    XCTAssertEqual(traceLines.records(named: "storage.session.write_failed").count, 1)
  }

  func testObservedFocusMutationWritesImmediately() throws {
    let harness = try Self.harness()

    harness.coordinator.recordObservedFocusMutation(reason: "pane.focus")

    XCTAssertEqual(try harness.sessionStore.currentSessionRows().windows.map(\.id), ["main-window"])
  }

  func testBaseCompatibleWritePreservesDefaultWorkspacePayloadID() throws {
    let harness = try Self.harness()

    harness.coordinator.writeNow(reason: "window.metadata")

    let rows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(
      try Self.decodedWindowPayload(from: rows).selectedWorkspaceID,
      "base"
    )
    XCTAssertEqual(
      try Self.decodedWorkspaceTabPayloads(from: rows).map(\.workspaceID),
      ["base"]
    )
  }

  func testWindowMetadataProviderPersistsWindowPayload() throws {
    let harness = try Self.harness(
      windowMetadataProvider: {
        SessionPersistenceWindowSnapshotContext(
          windowID: "main-window",
          metadata: SessionWindowMetadata(
            frame: SessionWindowFramePayloadV1(x: 10, y: 20, width: 900, height: 600),
            isMiniaturized: true,
            isFullscreen: true
          )
        )
      }
    )

    harness.coordinator.writeNow(reason: "window.metadata")

    let payload = try Self.decodeWindowPayload(
      try XCTUnwrap(harness.sessionStore.currentSessionRows().windows.first?.payload)
    )
    XCTAssertEqual(
      payload.windowFrame, SessionWindowFramePayloadV1(x: 10, y: 20, width: 900, height: 600))
    XCTAssertTrue(payload.isMiniaturized)
    XCTAssertTrue(payload.isFullscreen)
  }

  func testWindowMetadataCacheReturnsObservedMetadataBeforeFallback() {
    let cache = SessionWindowMetadataCache()
    let fallback = SessionWindowMetadata(
      frame: SessionWindowFramePayloadV1(x: 1, y: 2, width: 300, height: 200),
      isMiniaturized: false,
      isFullscreen: false
    )
    let observed = SessionWindowMetadata(
      frame: SessionWindowFramePayloadV1(x: 10, y: 20, width: 900, height: 600),
      isMiniaturized: true,
      isFullscreen: true
    )

    XCTAssertEqual(cache.snapshot(fallback: { fallback }), fallback)

    cache.recordObservedMetadata(observed)

    XCTAssertEqual(cache.snapshot(fallback: { fallback }), observed)
  }

  func testTerminationFlushPersistsPendingDebouncedWrite() throws {
    let harness = try Self.harness()

    harness.coordinator.scheduleDebouncedWrite(reason: "terminal.metadata")
    harness.coordinator.flushForAppTermination()

    XCTAssertEqual(try harness.sessionStore.currentSessionRows().windows.map(\.id), ["main-window"])
  }

  func testNonBaseOriginWriteEntrypointsPersistFullSnapshotRows() throws {
    let harness = try Self.nonBaseWorkspaceHarness()

    harness.coordinator.scheduleWrite(reason: "pane.layout")
    harness.coordinator.writeNow(reason: "window.metadata")
    harness.coordinator.scheduleDebouncedWrite(reason: "terminal.metadata")
    harness.scheduler.runScheduled()
    harness.coordinator.flush(reason: "flush")
    harness.coordinator.flushForAppTermination()

    let rows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(rows.windows.map(\.selectedWorkspaceID), ["workspace-1"])
    XCTAssertEqual(rows.workspaces.map(\.id), ["base", "workspace-1"])
    XCTAssertEqual(rows.workspaceTabs.map(\.workspaceID), ["base", "workspace-1"])
    XCTAssertGreaterThanOrEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
    XCTAssertFalse(harness.traceLines.contains("non_base_workspace_legacy_session_write"))
  }

  func testBaseOriginPendingFlushPersistsCapturedBaseSnapshotAfterSelectionChanges() throws {
    let harness = try Self.multiWorkspaceHarness()
    let baseTabID = harness.workspaceStore.selectedTabStore.selectedTabID.rawValue

    harness.coordinator.scheduleDebouncedWrite(reason: "terminal.metadata")
    _ = harness.workspaceStore.createWorkspace(name: "Feature")
    harness.coordinator.flush(reason: "flush")

    let rows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(rows.windows.map(\.selectedWorkspaceID), ["base"])
    XCTAssertEqual(rows.workspaces.map(\.id), ["base"])
    XCTAssertEqual(rows.workspaceTabs.map(\.id), [baseTabID])
    XCTAssertEqual(
      try Self.decodedWorkspaceTabPayloads(from: rows).map(\.workspaceID),
      [
        "base"
      ])
  }

  func testNonBaseDurableMutationWritesFullSnapshotAndSupersedesPendingDebouncedWrite() throws {
    let harness = try Self.multiWorkspaceHarness()

    harness.coordinator.scheduleDebouncedWrite(reason: "terminal.metadata")
    _ = harness.workspaceStore.createWorkspace(name: "Feature")
    harness.coordinator.recordWorkspaceTabStoreMutation(
      WorkspaceTabStoreMutationNotification(
        workspaceTabAction: ActionRequest(id: "workspace_tab.select"),
        result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select"))
      )
    )
    harness.scheduler.runScheduled()

    let rows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(rows.windows.map(\.selectedWorkspaceID), ["workspace-1"])
    XCTAssertEqual(rows.workspaces.map(\.id), ["base", "workspace-1"])
    XCTAssertEqual(
      try Self.decodedWorkspaceTabPayloads(from: rows).map(\.workspaceID),
      [
        "base", "workspace-1",
      ])
    XCTAssertFalse(harness.traceLines.contains("non_base_workspace_legacy_session_write"))
  }

  static func harness(
    windowMetadataProvider: @escaping @MainActor () -> SessionPersistenceWindowSnapshotContext = {
      SessionPersistenceWindowSnapshotContext()
    }
  ) throws -> Harness {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let scheduler = TestSessionPersistenceScheduler()
    let traceLines = TraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue),
      copyToPasteboard: { _ in },
      windowMetadataProvider: windowMetadataProvider,
      sessionPersistenceScheduler: scheduler,
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let coordinator = try XCTUnwrap(runtime.sessionPersistenceCoordinator)
    return Harness(
      runtime: runtime,
      sessionStore: sessionStore,
      activityEventStore: ActivityEventStore(database: database),
      coordinator: coordinator,
      scheduler: scheduler,
      traceLines: traceLines
    )
  }

  static func multiWorkspaceHarness() throws -> WorkspaceHarness {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let scheduler = TestSessionPersistenceScheduler()
    let traceLines = TraceLineSink()
    let workspaceStore = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab")
    )
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: sessionStore,
      writeSnapshotProvider: {
        SessionPersistenceWriteSnapshot(workspaceStore: workspaceStore)
      },
      actionRegistry: try ActionRegistry.builtIns(),
      scheduler: scheduler,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue)
    )
    return WorkspaceHarness(
      workspaceStore: workspaceStore,
      sessionStore: sessionStore,
      coordinator: coordinator,
      scheduler: scheduler,
      traceLines: traceLines
    )
  }

  private static func nonBaseWorkspaceHarness() throws -> WorkspaceHarness {
    let harness = try multiWorkspaceHarness()
    _ = harness.workspaceStore.createWorkspace(name: "Feature")
    return harness
  }

  static func assertEmptySessionRows(
    _ rows: SessionRowSnapshot,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    XCTAssertEqual(rows.windows, [], file: file, line: line)
    XCTAssertEqual(rows.workspaces, [], file: file, line: line)
    XCTAssertEqual(rows.workspaceTabs, [], file: file, line: line)
    XCTAssertEqual(rows.paneTabs, [], file: file, line: line)
    XCTAssertEqual(rows.layoutSnapshots, [], file: file, line: line)
  }

  private static func decodeWindowPayload(_ payload: String) throws -> SessionWindowPayloadV2 {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(SessionWindowPayloadV2.self, from: Data(payload.utf8))
  }

  private static func decodedWindowPayload(from rows: SessionRowSnapshot) throws
    -> SessionWindowPayloadV2
  {
    try decodeWindowPayload(try XCTUnwrap(rows.windows.first?.payload))
  }

  static func decodedWorkspaceTabPayloads(from rows: SessionRowSnapshot) throws
    -> [SessionWorkspaceTabPayloadV1]
  {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try rows.workspaceTabs.map {
      try decoder.decode(SessionWorkspaceTabPayloadV1.self, from: Data($0.payload.utf8))
    }
  }
}

@MainActor
struct Harness {
  let runtime: IbudoRuntime
  let sessionStore: SessionStore
  let activityEventStore: ActivityEventStore
  let coordinator: SessionPersistenceCoordinator
  let scheduler: TestSessionPersistenceScheduler
  let traceLines: TraceLineSink
}

@MainActor
struct WorkspaceHarness {
  let workspaceStore: WorkspaceStore
  let sessionStore: SessionStore
  let coordinator: SessionPersistenceCoordinator
  let scheduler: TestSessionPersistenceScheduler
  let traceLines: TraceLineSink
}

@MainActor
private final class TestSessionWindowMetadataProvider {
  var metadata = SessionWindowMetadata(
    frame: SessionWindowFramePayloadV1(x: 10, y: 20, width: 900, height: 600),
    isMiniaturized: false,
    isFullscreen: false
  )

  func snapshot() -> SessionPersistenceWindowSnapshotContext {
    SessionPersistenceWindowSnapshotContext(windowID: "main-window", metadata: metadata)
  }
}

@MainActor
final class TestSessionPersistenceScheduler: SessionPersistenceScheduling {
  private var scheduled: [@MainActor () -> Void] = []
  private(set) var scheduleInvocationCount = 0

  func schedule(after delay: TimeInterval, _ operation: @escaping @MainActor () -> Void)
    -> SessionPersistenceScheduledWork
  {
    scheduleInvocationCount += 1
    let index = scheduled.count
    scheduled.append(operation)
    return TestSessionPersistenceScheduledWork { [weak self] in
      self?.scheduled[index] = {}
    }
  }

  func runScheduled() {
    let operations = scheduled
    scheduled.removeAll()
    operations.forEach { $0() }
  }
}

@MainActor
private final class TestSessionPersistenceScheduledWork: SessionPersistenceScheduledWork {
  private let cancelOperation: () -> Void

  init(cancel: @escaping () -> Void) {
    cancelOperation = cancel
  }

  func cancel() {
    cancelOperation()
  }
}

final class TraceLineSink: @unchecked Sendable {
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

  func clear() {
    lock.lock()
    storedLines.removeAll()
    lock.unlock()
  }

  func contains(_ pattern: String) -> Bool {
    lines.contains { $0.contains(pattern) }
  }

  func matching(_ pattern: String) -> [String] {
    lines.filter { $0.contains(pattern) }
  }

  func firstMatching(_ pattern: String) -> String? {
    lines.first { $0.contains(pattern) }
  }

  func records(named name: String) -> [String] {
    matching(#""name":"\#(name)""#)
  }
}
