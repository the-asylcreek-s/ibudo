import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@MainActor
extension SessionPersistenceCoordinatorTests {
  func testWorkspaceTabReorderImmediatelyPersistsOrderAndSelection() throws {
    let harness = try Self.multiWorkspaceHarness()
    let store = harness.workspaceStore.selectedTabStore
    _ = store.createTab()
    _ = store.createTab()
    let originalIDs = store.tabs.map(\.id)
    _ = store.reorderTab(originalIDs[2], before: originalIDs[0])
    harness.coordinator.recordDispatch(
      request: ActionRequest(id: "workspace_tab.reorder"),
      result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.reorder")))
    let rows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(
      rows.workspaceTabs.sorted { $0.position < $1.position }.map(\.id),
      [originalIDs[2], originalIDs[0], originalIDs[1]].map(\.rawValue))
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let workspace = try decoder.decode(SessionWorkspacePayloadV1.self,
      from: Data(try XCTUnwrap(rows.workspaces.first?.payload).utf8))
    XCTAssertEqual(workspace.selectedWorkspaceTabID, originalIDs[2].rawValue)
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

  func testImmediateWritesSupersedeOlderCapturedSnapshot() throws {
    for useScheduledWrite in [false, true] {
      let harness = try Self.multiWorkspaceHarness()
      harness.coordinator.scheduleDebouncedWrite(reason: "terminal.metadata")
      _ = harness.workspaceStore.createWorkspace(name: "Feature")

      if useScheduledWrite {
        harness.coordinator.scheduleWrite(reason: "workspace.selection")
      } else {
        harness.coordinator.writeNow(reason: "workspace.selection")
      }
      harness.scheduler.runScheduled()
      harness.coordinator.flushForAppTermination()

      let rows = try harness.sessionStore.currentSessionRows()
      XCTAssertEqual(rows.windows.map(\.selectedWorkspaceID), ["workspace-1"])
      XCTAssertEqual(rows.workspaces.map(\.id), ["base", "workspace-1"])
      XCTAssertTrue(harness.traceLines.contains("superseded"))
    }
  }

  func testFailedNewerWritesPreservePendingCapturedSnapshot() throws {
    for entrypoint in ["writeNow", "scheduleWrite", "durableDispatch"] {
      let harness = try Self.multiWorkspaceHarness()
      let store = RecoverableSessionPersistenceStore(sessionStore: harness.sessionStore)
      let coordinator = SessionPersistenceCoordinator(
        sessionStore: store,
        writeSnapshotProvider: {
          SessionPersistenceWriteSnapshot(workspaceStore: harness.workspaceStore)
        },
        actionRegistry: try ActionRegistry.builtIns(),
        scheduler: harness.scheduler
      )
      coordinator.scheduleDebouncedWrite(reason: "terminal.metadata")
      _ = harness.workspaceStore.createWorkspace(name: "Feature")
      store.failWrites = true

      switch entrypoint {
      case "writeNow":
        coordinator.writeNow(reason: "workspace.selection")
      case "scheduleWrite":
        coordinator.scheduleWrite(reason: "workspace.selection")
      default:
        coordinator.recordDispatch(
          request: ActionRequest(id: "workspace.create"),
          result: .succeeded(ActionDispatchReceipt(actionID: "workspace.create"))
        )
      }
      try Self.assertEmptySessionRows(harness.sessionStore.currentSessionRows())
      store.failWrites = false
      harness.scheduler.runScheduled()

      let rows = try harness.sessionStore.currentSessionRows()
      XCTAssertEqual(rows.windows.map(\.selectedWorkspaceID), ["base"], entrypoint)
      XCTAssertEqual(rows.workspaces.map(\.id), ["base"], entrypoint)
    }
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

  func testDurablePolicySavesPaneTitles() throws {
    let harness = try Self.harness()
    let tabs = harness.runtime.workspaceTabStore
    let tabID = tabs.selectedTabID
    let paneID = try XCTUnwrap(tabs.selectedTab?.paneContents.first?.id)

    XCTAssertTrue(harness.coordinator.isDurableSessionAction("pane.rename"))
    XCTAssertTrue(harness.coordinator.isDurableSessionAction("pane.clear_title"))

    XCTAssertEqual(
      tabs.renamePaneContent(paneID, in: tabID, title: "User Title"), .renamed(paneID))
    harness.coordinator.recordDispatch(
      request: ActionRequest(id: "pane.rename"),
      result: .succeeded(ActionDispatchReceipt(actionID: "pane.rename"))
    )
    let namedRows = try harness.sessionStore.currentSessionRows()
    XCTAssertEqual(SessionViewStateRows.paneTitles(in: namedRows), [paneID: "User Title"])

    XCTAssertEqual(tabs.clearPaneContentTitle(paneID, in: tabID), .cleared(paneID))
    harness.coordinator.recordDispatch(
      request: ActionRequest(id: "pane.clear_title"),
      result: .succeeded(ActionDispatchReceipt(actionID: "pane.clear_title"))
    )
    let clearedRows = try harness.sessionStore.currentSessionRows()
    XCTAssertTrue(SessionViewStateRows.paneTitles(in: clearedRows).isEmpty)
  }

  func testDurablePolicySavesWorkspaceTabRenameAndClear() throws {
    let harness = try Self.harness()
    let tabID = harness.runtime.workspaceTabStore.selectedTabID
    let target: [String: ActionPayload] = ["workspace_tab_id": .string(tabID.rawValue)]
    var rename = target
    rename["title"] = .string("User Title")
    let requests = [
      ActionRequest(id: "workspace_tab.rename", payload: rename),
      ActionRequest(id: "workspace_tab.clear_title", payload: target),
    ]
    for (request, expectedTitle) in zip(requests, ["User Title", nil]) {
      XCTAssertTrue(harness.coordinator.isDurableSessionAction(request.id))
      let result = harness.runtime.actionDispatcher.dispatch(
        request, context: harness.runtime.currentActionContext())
      XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: request.id)))
      harness.coordinator.recordDispatch(request: request, result: result)
      let rows = try harness.sessionStore.currentSessionRows()
      XCTAssertEqual(rows.workspaceTabs.map(\.id), [tabID.rawValue])
      XCTAssertEqual(SessionViewStateRows.workspaceTabTitles(in: rows)[tabID], expectedTitle)
    }
  }

  func testPreviewOpensAreForwardedAndNeitherDurableNorReconciledByTheAction() {
    for actionID: ActionID in ["file_preview.open", "file_preview.open_remote_sibling", "file_tree.open_preview"] {
      XCTAssertFalse(DurableSessionActionPolicy().contains(actionID))
      XCTAssertFalse(RuntimePersistenceReconciliationPolicy.contains(actionID))
    }
    XCTAssertTrue(ForwardedFilesRuntime.previewActionIDs.contains("file_preview.open_remote_sibling"))
  }

  func testActivitySidebarActionsAreDurableAndReconciled() {
    for actionID: ActionID in [
      "workspace_tab.toggle_activity_sidebar", "workspace_tab.show_activity_sidebar",
    ] {
      XCTAssertTrue(DurableSessionActionPolicy().contains(actionID))
      XCTAssertTrue(RuntimePersistenceReconciliationPolicy.contains(actionID))
    }
  }

  func testNewTerminalPaneIsDurableAndReconciled() {
    XCTAssertTrue(DurableSessionActionPolicy().contains("terminal.new_pane"))
    XCTAssertTrue(RuntimePersistenceReconciliationPolicy.contains("terminal.new_pane"))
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
          message: "Clear saved session restore state? Open terminals keep running. Local sessions not saved again will close on the next launch.",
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
private final class RecoverableSessionPersistenceStore: SessionPersistenceStore {
  enum WriteFailure: Error {
    case failed
  }

  let sessionStore: SessionStore
  var failWrites = false

  init(sessionStore: SessionStore) {
    self.sessionStore = sessionStore
  }

  func replaceCurrentSession(_ snapshot: SessionRowSnapshot, updatedAt: Date) throws {
    if failWrites {
      throw WriteFailure.failed
    }
    try sessionStore.replaceCurrentSession(snapshot, updatedAt: updatedAt)
  }

  func resetSessionRestore() throws {
    try sessionStore.resetSessionRestore()
  }
}
