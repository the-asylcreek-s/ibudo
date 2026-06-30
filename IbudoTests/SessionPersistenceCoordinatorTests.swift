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
      request: ActionRequest(id: "workspace_tab.create"),
      result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create"))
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
      request: ActionRequest(id: "workspace_tab.create"),
      result: .failed(
        ActionDispatchFailure(
          message: "failed",
          diagnostic: ActionDispatchDiagnostic(
            actionID: "workspace_tab.create",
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
      request: ActionRequest(id: "workspace_tab.create"),
      result: .unavailable(ActionUnavailable(reason: "unavailable", diagnosticCode: "unavailable"))
    )
    harness.coordinator.recordDispatch(
      request: ActionRequest(id: "workspace_tab.create"),
      result: .requiresConfirmation(
        ActionConfirmationPrompt(title: "Confirm", message: "Confirm?", destructive: false)
      )
    )

    XCTAssertEqual(try harness.sessionStore.currentSessionRows().windows, [])
  }

  func testRuntimeDispatchWritesSnapshotThroughComposedObserver() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      sessionPersistenceScheduler: TestSessionPersistenceScheduler(),
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let observer = makeSessionPersistenceDispatchObserver { runtime }

    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      runtime: runtime.commandRoutingRuntime,
      source: "test"
    )
    observer(ActionRequest(id: "workspace_tab.create"), result)

    let rows = try SessionStore(database: database).currentSessionRows()
    XCTAssertEqual(rows.workspaceTabs.map(\.id), ["tab-1", "tab-2"])
  }

  func testRuntimeSSHNewPaneDispatchWritesDurableSnapshot() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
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
    let request = ActionRequest(id: "ssh.new_pane", payload: ["host": .string("prod")])
    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      request,
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      runtime: runtime.commandRoutingRuntime,
      source: "test"
    )
    runtime.postDispatchObserver?(request, result)

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "ssh.new_pane")))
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
      request: ActionRequest(id: "workspace_tab.create"),
      result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create"))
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
        workspaceTabAction: ActionRequest(id: "workspace_tab.create"),
        result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create"))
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

  func testDurableDispatchSupersedesPendingDebouncedWrite() throws {
    let harness = try Self.multiWorkspaceHarness()

    harness.coordinator.scheduleDebouncedWrite(reason: "terminal.metadata")
    _ = harness.workspaceStore.createWorkspace(name: "Feature")
    harness.coordinator.recordDispatch(
      request: ActionRequest(id: "workspace.create"),
      result: .succeeded(ActionDispatchReceipt(actionID: "workspace.create"))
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
    XCTAssertTrue(harness.traceLines.contains("superseded"))
  }

  func testNonBaseDebouncedWriteFlushPersistsCapturedSnapshotAfterSelectionReturnsToBase()
    throws
  {
    let harness = try Self.multiWorkspaceHarness()
    _ = harness.workspaceStore.createWorkspace(name: "Feature")

    harness.coordinator.scheduleDebouncedWrite(reason: "terminal.metadata")

    try Self.assertEmptySessionRows(harness.sessionStore.currentSessionRows())
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write_skipped").count, 0)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 0)

    _ = harness.workspaceStore.selectWorkspace(WorkspaceStore.defaultWorkspaceID)
    harness.coordinator.flushForAppTermination()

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

  func testWriteFailureUsesFailureTraceName() throws {
    let databaseURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    let traceLines = TraceLineSink()
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: SessionStore(database: database),
      workspaceTabStore: WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab")),
      actionRegistry: try ActionRegistry(descriptors: []),
      scheduler: TestSessionPersistenceScheduler(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue)
    )

    coordinator.writeNow(reason: "unmigrated_database")

    XCTAssertEqual(traceLines.records(named: "storage.session.write_failed").count, 1)
    XCTAssertEqual(traceLines.records(named: "storage.session.write").count, 0)
    XCTAssertTrue(traceLines.contains("session_write_failed"))
  }

  func testFailedStartupReplacementWriteKeepsStartupRowsPreserved() throws {
    let traceLines = TraceLineSink()
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: ThrowingReplaceSessionPersistenceStore(),
      workspaceTabStore: WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab")),
      actionRegistry: try ActionRegistry.builtIns(),
      scheduler: TestSessionPersistenceScheduler(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue)
    )
    coordinator.beginStartupPreservingSavedSessionRows()

    coordinator.recordDispatch(
      request: ActionRequest(id: "workspace_tab.create"),
      result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create"))
    )
    coordinator.writeNow(reason: "window.metadata")

    XCTAssertEqual(traceLines.records(named: "storage.session.write_failed").count, 1)
    XCTAssertEqual(traceLines.records(named: "storage.session.write_skipped").count, 1)
    XCTAssertTrue(traceLines.contains("startup_preserving_saved_rows"))
  }

  func testDurablePolicyExcludesToggleMaximizeWhileSideEffectRemains() throws {
    let harness = try Self.harness()
    let descriptor = try XCTUnwrap(
      harness.runtime.commandRoutingRuntime.descriptor(for: "pane.toggle_maximize"))

    XCTAssertTrue(descriptor.sideEffects.contains(.mutatesSession))
    XCTAssertFalse(harness.coordinator.isDurableSessionAction("pane.toggle_maximize"))

    harness.coordinator.recordDispatch(
      request: ActionRequest(id: "pane.toggle_maximize"),
      result: .succeeded(ActionDispatchReceipt(actionID: "pane.toggle_maximize"))
    )

    XCTAssertEqual(try harness.sessionStore.currentSessionRows().windows, [])
  }

  func testActionMediatedToggleMaximizeDoesNotPersistObservedSurfaceReconcile() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let scheduler = TestSessionPersistenceScheduler()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      sessionPersistenceScheduler: scheduler,
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap,
      onSessionLayoutChanged: {
        runtime.sessionPersistenceCoordinator?.recordObservedLayoutMutation(
          reason: "pane.layout.geometry")
      },
      onSessionFocusChanged: {
        runtime.sessionPersistenceCoordinator?.recordObservedFocusMutation(reason: "pane.focus")
      },
      dispatchAction: { request, confirmation in
        runtime.actionDispatcher.dispatch(
          request,
          context: runtime.currentActionContext(focusedWindowID: "window-1"),
          confirmation: confirmation
        )
      }
    )
    XCTAssertNotNil(projection.selectedBonsplitSurface())
    let observer = try XCTUnwrap(runtime.postDispatchObserver)
    let split = ActionRequest(id: "pane.split_right")
    let splitResult = RuntimeLaunchBootstrap.dispatchWithTrace(
      split,
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      runtime: runtime.commandRoutingRuntime,
      source: "test"
    )
    observer(split, splitResult)
    try XCTUnwrap(runtime.sessionPersistenceCoordinator).resetSessionRestore()

    let maximize = ActionRequest(
      id: "pane.toggle_maximize",
      payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string("pane-1")]
    )
    let maximizeResult = runtime.commandRoutingRuntime
      .dispatchSuppressingActionMediatedObservations(
        maximize
      ) {
        RuntimeLaunchBootstrap.dispatchWithTrace(
          maximize,
          context: runtime.currentActionContext(focusedWindowID: "window-1"),
          runtime: runtime.commandRoutingRuntime,
          source: "test"
        )
      }
    observer(maximize, maximizeResult)
    scheduler.runScheduled()

    XCTAssertEqual(
      maximizeResult,
      .succeeded(ActionDispatchReceipt(actionID: "pane.toggle_maximize"))
    )
    try Self.assertEmptySessionRows(sessionStore.currentSessionRows())
  }

  func testDurablePolicyExcludesPaneTitleOverridesFromSessionPersistence() throws {
    let harness = try Self.harness()

    XCTAssertFalse(harness.coordinator.isDurableSessionAction("pane.rename"))
    XCTAssertFalse(harness.coordinator.isDurableSessionAction("pane.clear_title"))
    XCTAssertFalse(harness.coordinator.isDurableSessionAction("workspace_tab.rename"))

    harness.coordinator.recordDispatch(
      request: ActionRequest(
        id: "pane.rename",
        payload: [
          "workspace_tab_id": .string("tab-1"), "pane_id": .string("pane-1"),
          "title": .string("User Title"),
        ]
      ),
      result: .succeeded(ActionDispatchReceipt(actionID: "pane.rename"))
    )
    harness.coordinator.recordDispatch(
      request: ActionRequest(
        id: "pane.clear_title",
        payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string("pane-1")]
      ),
      result: .succeeded(ActionDispatchReceipt(actionID: "pane.clear_title"))
    )
    harness.coordinator.recordDispatch(
      request: ActionRequest(
        id: "workspace_tab.rename",
        payload: ["workspace_tab_id": .string("tab-1"), "title": .string("Workspace")]
      ),
      result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.rename"))
    )

    XCTAssertEqual(try harness.sessionStore.currentSessionRows().windows, [])
  }

  func testDirectWorkspaceTabStoreMutationNotificationWritesOnlyForSuccessfulStructuralMutation()
    throws
  {
    let harness = try Self.harness()

    harness.coordinator.recordWorkspaceTabStoreMutation(
      WorkspaceTabStoreMutationNotification(
        workspaceTabAction: ActionRequest(id: "workspace_tab.close"),
        result: .unavailable(ActionUnavailable(reason: "blocked", diagnosticCode: "blocked"))
      )
    )
    XCTAssertEqual(try harness.sessionStore.currentSessionRows().windows, [])

    harness.coordinator.recordWorkspaceTabStoreMutation(
      WorkspaceTabStoreMutationNotification(
        workspaceTabAction: ActionRequest(id: "workspace_tab.close"),
        result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close"))
      )
    )

    XCTAssertEqual(try harness.sessionStore.currentSessionRows().windows.map(\.id), ["main-window"])
  }

  func testUserTriggeredResetClearsOnlySessionRowsThroughCoordinator() throws {
    let harness = try Self.harness()

    harness.coordinator.writeNow(reason: "seed")
    XCTAssertFalse(try harness.sessionStore.currentSessionRows().windows.isEmpty)

    try harness.coordinator.resetSessionRestore()

    try Self.assertEmptySessionRows(harness.sessionStore.currentSessionRows())
  }

  func testResetSessionRestoreSuppressesLaterGenericAutosaveUntilDurableMutation() throws {
    let harness = try Self.harness()

    harness.coordinator.writeNow(reason: "seed")
    try harness.coordinator.resetSessionRestore()
    harness.coordinator.writeNow(reason: "window.metadata")
    harness.coordinator.scheduleDebouncedWrite(reason: "terminal.metadata")
    harness.coordinator.flushForAppTermination()
    harness.scheduler.runScheduled()

    try Self.assertEmptySessionRows(harness.sessionStore.currentSessionRows())
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
    XCTAssertGreaterThanOrEqual(
      harness.traceLines.records(named: "storage.session.write_skipped").count,
      2
    )
    XCTAssertTrue(harness.traceLines.contains("session_restore_reset"))
  }

  func testResetActionDispatchDoesNotRepopulateSessionRows() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let traceLines = TraceLineSink()
    let sessionStore = SessionStore(database: database)
    let savedRows = try SessionRestoreFixture.validTwoTabRows()
    try sessionStore.replaceCurrentSession(savedRows, updatedAt: savedRows.updatedAt)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue),
      copyToPasteboard: { _ in },
      sessionPersistenceScheduler: TestSessionPersistenceScheduler(),
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let request = ActionRequest(id: "diagnostics.reset_session_restore")
    let prompt = RuntimeLaunchBootstrap.dispatchWithTrace(
      request,
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      runtime: runtime.commandRoutingRuntime,
      source: "test"
    )

    XCTAssertEqual(
      prompt,
      .requiresConfirmation(
        ActionConfirmationPrompt(
          id: "reset-session-restore",
          title: "Reset Session Restore",
          message: "Clear saved session restore state?",
          destructive: true
        ))
    )

    let confirmed = RuntimeLaunchBootstrap.dispatchWithTrace(
      request,
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      runtime: runtime.commandRoutingRuntime,
      source: "test",
      confirmation: .confirmed("reset-session-restore")
    )
    runtime.postDispatchObserver?(request, confirmed)

    XCTAssertEqual(
      confirmed, .succeeded(ActionDispatchReceipt(actionID: "diagnostics.reset_session_restore")))
    try Self.assertEmptySessionRows(sessionStore.currentSessionRows())
    XCTAssertTrue(traceLines.contains("action_suppressed_session_write"))
  }

  func testWrongResetConfirmationDoesNotClearRowsOrRecordSuccessActivity() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let savedRows = try SessionRestoreFixture.validTwoTabRows()
    try sessionStore.replaceCurrentSession(savedRows, updatedAt: savedRows.updatedAt)
    let activityEventStore = ActivityEventStore(database: database)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      activityEventStore: activityEventStore,
      copyToPasteboard: { _ in },
      sessionPersistenceScheduler: TestSessionPersistenceScheduler(),
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(id: "diagnostics.reset_session_restore"),
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      runtime: runtime.commandRoutingRuntime,
      source: "test",
      confirmation: .confirmed("wrong-reset")
    )

    XCTAssertNotEqual(
      result, .succeeded(ActionDispatchReceipt(actionID: "diagnostics.reset_session_restore")))
    XCTAssertEqual(try sessionStore.currentSessionRows(), savedRows)
    XCTAssertFalse(
      try activityEventStore.recent(limit: 20)
        .map(\.draft)
        .contains { $0.eventType == "storage.session.reset" && $0.status == .succeeded }
    )
  }

  func testUserTriggeredResetSuccessRecordsActivityEvent() throws {
    let harness = try Self.harness()

    try harness.coordinator.resetSessionRestore()

    let event = try XCTUnwrap(
      try harness.activityEventStore.recent(limit: 20).map(\.draft).first {
        $0.eventType == "storage.session.reset"
      }
    )
    XCTAssertEqual(event.category, .storage)
    XCTAssertEqual(event.status, .succeeded)
    XCTAssertEqual(event.severity, .info)
    XCTAssertEqual(event.summary, "Session restore reset")
  }

  func testUserTriggeredResetFailureRecordsActivityEvent() throws {
    let activityEventStore = ActivityEventStore(database: try StorageTestFixture.migratedDatabase())
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: ThrowingSessionPersistenceStore(),
      workspaceTabStore: WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab")),
      actionRegistry: try ActionRegistry.builtIns(),
      scheduler: TestSessionPersistenceScheduler(),
      activityEventStore: activityEventStore,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in })
    )

    XCTAssertThrowsError(try coordinator.resetSessionRestore())

    let event = try XCTUnwrap(
      try activityEventStore.recent(limit: 20).map(\.draft).first {
        $0.eventType == "storage.session.reset"
      }
    )
    XCTAssertEqual(event.category, .storage)
    XCTAssertEqual(event.status, .failed)
    XCTAssertEqual(event.severity, .error)
    XCTAssertEqual(event.summary, "Session restore reset failed")
  }

  func testThrowingResetActionHandlerReturnsFailedResultAndRecordsActivityEvent() throws {
    let activityEventStore = ActivityEventStore(database: try StorageTestFixture.migratedDatabase())
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: ThrowingSessionPersistenceStore(),
      workspaceTabStore: WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab")),
      actionRegistry: try ActionRegistry.builtIns(),
      scheduler: TestSessionPersistenceScheduler(),
      activityEventStore: activityEventStore,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in })
    )
    let registry = try ActionRegistry.builtIns(
      sessionRestoreDiagnosticActions: .coordinatorBacked(coordinator)
    )
    let dispatcher = ActionDispatcher(registry: registry)

    let result = dispatcher.dispatch(
      ActionRequest(id: "diagnostics.reset_session_restore"),
      context: ActionContextSnapshot(),
      confirmation: .confirmed("reset-session-restore")
    )

    guard case .failed(let failure) = result else {
      return XCTFail("Expected failed reset result")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "session_restore_reset_failed")
    let event = try XCTUnwrap(
      try activityEventStore.recent(limit: 20).map(\.draft).first {
        $0.eventType == "storage.session.reset"
      }
    )
    XCTAssertEqual(event.status, .failed)
  }

  func testResetBoundaryDoesNotReferenceUnrelatedDurableStores() throws {
    let harness = try Self.harness()
    harness.coordinator.writeNow(reason: "before_reset")
    let registry = try ActionRegistry.builtIns(
      sessionRestoreDiagnosticActions: .coordinatorBacked(harness.coordinator)
    )
    let descriptor = try XCTUnwrap(registry.descriptor(for: "diagnostics.reset_session_restore"))

    XCTAssertTrue(descriptor.sideEffects.contains(.mutatesSession))
    XCTAssertFalse(descriptor.sideEffects.contains(.mutatesConfig))
    XCTAssertFalse(descriptor.sideEffects.contains(.mutatesExternalState))

    let result = ActionDispatcher(registry: registry).dispatch(
      ActionRequest(id: "diagnostics.reset_session_restore"),
      context: ActionContextSnapshot(),
      confirmation: .confirmed("reset-session-restore")
    )

    XCTAssertEqual(
      result, .succeeded(ActionDispatchReceipt(actionID: "diagnostics.reset_session_restore")))
    try Self.assertEmptySessionRows(harness.sessionStore.currentSessionRows())
  }

  func testSQLiteInspectionHarnessPersistsProductionDispatchSnapshot() throws {
    let databaseURL = try Self.sqliteInspectionDatabaseURL()
    try? FileManager.default.removeItem(at: databaseURL)
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      sessionPersistenceScheduler: TestSessionPersistenceScheduler(),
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
    observer(
      create,
      createResult
    )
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
    let workspaceTableName = ["session", "workspaces"].joined(separator: "_")
    XCTAssertTrue(try database.tableExists(workspaceTableName))

    let rows = try SessionStore(database: database).currentSessionRows()
    XCTAssertEqual(
      rows.windows.map(\.selectedWorkspaceID),
      [WorkspaceStore.defaultWorkspaceID.rawValue]
    )
    XCTAssertEqual(
      rows.workspaces.map(\.id),
      [WorkspaceStore.defaultWorkspaceID.rawValue]
    )
    XCTAssertEqual(
      rows.workspaceTabs.map(\.workspaceID),
      [
        WorkspaceStore.defaultWorkspaceID.rawValue, WorkspaceStore.defaultWorkspaceID.rawValue,
      ])
    XCTAssertEqual(rows.paneTabs.count, 3)
    XCTAssertEqual(rows.layoutSnapshots.count, 2)
  }

  private static func harness(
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

  private static func multiWorkspaceHarness() throws -> WorkspaceHarness {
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

  private static func assertEmptySessionRows(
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

  private static func sqliteInspectionDatabaseURL() throws -> URL {
    let environmentKey = "IBUDO_SESSION_RESTORE_SQLITE_INSPECTION_DATABASE_URL"
    if let path = ProcessInfo.processInfo.environment[environmentKey], !path.isEmpty {
      return URL(fileURLWithPath: path)
    }

    let markerURL = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Caches/ibudo-session-restore-inspection-db-path.txt")
    guard
      let markerPath = try? String(contentsOf: markerURL, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines),
      !markerPath.isEmpty
    else {
      throw XCTSkip("\(environmentKey) is not set")
    }
    return URL(fileURLWithPath: markerPath)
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

  private static func decodedWorkspaceTabPayloads(from rows: SessionRowSnapshot) throws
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
private struct Harness {
  let runtime: IbudoRuntime
  let sessionStore: SessionStore
  let activityEventStore: ActivityEventStore
  let coordinator: SessionPersistenceCoordinator
  let scheduler: TestSessionPersistenceScheduler
  let traceLines: TraceLineSink
}

@MainActor
private struct WorkspaceHarness {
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
private final class ThrowingSessionPersistenceStore: SessionPersistenceStore {
  enum ResetFailure: Error {
    case failed
  }

  func replaceCurrentSession(_ snapshot: SessionRowSnapshot, updatedAt: Date) throws {}

  func resetSessionRestore() throws {
    throw ResetFailure.failed
  }
}

@MainActor
private final class ThrowingReplaceSessionPersistenceStore: SessionPersistenceStore {
  enum WriteFailure: Error {
    case failed
  }

  func replaceCurrentSession(_ snapshot: SessionRowSnapshot, updatedAt: Date) throws {
    throw WriteFailure.failed
  }

  func resetSessionRestore() throws {}
}

@MainActor
final class TestSessionPersistenceScheduler: SessionPersistenceScheduling {
  private var scheduled: [@MainActor () -> Void] = []

  func schedule(after delay: TimeInterval, _ operation: @escaping @MainActor () -> Void)
    -> SessionPersistenceScheduledWork
  {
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
