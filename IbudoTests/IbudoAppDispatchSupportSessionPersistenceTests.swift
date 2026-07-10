import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@MainActor
final class IbudoAppDispatchSupportSessionPersistenceTests: XCTestCase {
  func testComposedDispatchObserverWritesThroughSessionPersistence() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      sessionPersistenceScheduler: TestSessionPersistenceScheduler(),
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    var projectionRefreshCount = 0
    let observer = composeActionPostDispatchObservers(
      makeWorkspaceTabDispatchObserver {
        projectionRefreshCount += 1
        return nil
      },
      makeSessionPersistenceDispatchObserver { runtime }
    )
    let request = ActionRequest(id: "workspace_tab.create")

    let result = runtime.commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(
      request
    ) {
      RuntimeLaunchBootstrap.dispatchWithTrace(
        request,
        context: runtime.currentActionContext(focusedWindowID: "window-1"),
        runtime: runtime.commandRoutingRuntime,
        source: "test"
      )
    }
    observer(request, result)

    XCTAssertEqual(projectionRefreshCount, 1)
    XCTAssertEqual(try SessionStore(database: database).currentSessionRows().workspaceTabs.count, 2)
  }

  func testRuntimePostDispatchObserverWritesThroughSessionPersistence() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      postDispatchObserver: { _, _ in },
      sessionPersistenceScheduler: TestSessionPersistenceScheduler(),
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let request = ActionRequest(id: "workspace_tab.create")
    let result = runtime.commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(
      request
    ) {
      RuntimeLaunchBootstrap.dispatchWithTrace(
        request,
        context: runtime.currentActionContext(focusedWindowID: "window-1"),
        runtime: runtime.commandRoutingRuntime,
        source: "test"
      )
    }

    observeRuntimePostDispatch(runtime: runtime, request: request, result: result)

    XCTAssertEqual(try SessionStore(database: database).currentSessionRows().workspaceTabs.count, 2)
  }

  func testComposedWorkspaceTabMutationObserverRefreshesProjectionAndPersists() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      sessionPersistenceScheduler: TestSessionPersistenceScheduler(),
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    var projectionRefreshCount = 0
    let observer = composeWorkspaceTabStoreMutationObservers(
      makeWorkspaceTabStoreMutationObserver {
        projectionRefreshCount += 1
        return nil
      },
      makeSessionPersistenceWorkspaceTabMutationObserver { runtime }
    )

    observer(
      WorkspaceTabStoreMutationNotification(
        workspaceTabAction: ActionRequest(id: "workspace_tab.close"),
        result: .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close"))
      )
    )

    XCTAssertEqual(projectionRefreshCount, 1)
    XCTAssertEqual(try SessionStore(database: database).currentSessionRows().workspaceTabs.count, 1)
  }

  func testCommandPaletteDurableDispatchWritesExactlyOnce() throws {
    let harness = try Self.runtimeHarness()

    harness.runtime.commandPaletteController.open(
      context: ActionContextSnapshot(focusedWindowID: "window-1"))
    harness.runtime.commandPaletteController.updateQuery("workspace_tab.create")
    let createIndex = try XCTUnwrap(
      harness.runtime.commandPaletteController.flatRows.firstIndex {
        $0.primaryAction.actionID == "workspace_tab.create"
      }
    )
    harness.runtime.commandPaletteController.moveSelection(createIndex)
    harness.runtime.commandPaletteController.runSelected()

    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write_skipped").count, 0)
    XCTAssertEqual(
      try SessionStore(database: harness.database).currentSessionRows().workspaceTabs.count, 2)
  }

  func testFilePreviewOpenDispatchWritesThroughSessionPersistence() throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appendingPathComponent("persisted.txt")
    try "Persisted".write(to: fileURL, atomically: true, encoding: .utf8)
    let harness = try Self.runtimeHarness()
    harness.traceLines.removeAll()

    let result = harness.dispatchWithSyntheticLayoutObservation(
      ActionRequest(id: "file_preview.open", payload: ["path": .string(fileURL.path)])
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "file_preview.open")))
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write_skipped").count, 1)
  }

  func testShortcutDispatchWritesOnceAndSkipsActionMediatedObservation() throws {
    let harness = try Self.commandRoutingHarness(actionID: "workspace_tab.create")
    let event = Self.keyEvent(characters: "t", modifierFlags: [.command], keyCode: 17)

    _ = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
      event: event,
      keyEvent: ShortcutKeyEvent(shortcut: Shortcut("cmd-t"), isTextInput: false),
      runtime: harness.commandRoutingRuntime,
      routeContext: ShortcutRouteContext(
        activeContexts: [.workspace],
        actionContext: ActionContextSnapshot(focusedWindowID: "window-1")
      ),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: harness.traceLines.enqueue),
      postDispatchObserver: harness.postDispatchObserver
    )

    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write_skipped").count, 1)
    XCTAssertTrue(harness.traceLines.contains("action_mediated_observation"))
  }

  func testConfirmedPaneCloseRetryWritesOnceAndSkipsActionMediatedObservation() throws {
    let harness = try Self.commandRoutingHarness(actionID: "pane.close", requiresConfirmation: true)

    let result = CommandRoutingLaunchBootstrap.dispatchUserActionWithConfirmation(
      ActionRequest(id: "pane.close"),
      context: ActionContextSnapshot(focusedWindowID: "window-1"),
      runtime: harness.commandRoutingRuntime,
      source: "test",
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: harness.traceLines.enqueue)
      ),
      confirmAction: { _, _, _ in true },
      postDispatchObserver: harness.postDispatchObserver
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write_skipped").count, 2)
    XCTAssertTrue(harness.traceLines.contains("action_mediated_observation"))
  }

  func testWorkspaceTabNavigationDispatchWritesOnceAndSkipsActionMediatedObservation() throws {
    let harness = try Self.runtimeHarness()
    _ = harness.runtime.workspaceTabStore.createTab()
    harness.traceLines.removeAll()

    let result = harness.dispatchWithSyntheticLayoutObservation(
      ActionRequest(id: "workspace_tab.next"))

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.next")))
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write_skipped").count, 1)
    XCTAssertTrue(harness.traceLines.contains("action_mediated_observation"))
  }

  func testSnippetsSidebarToggleDispatchMutatesSelectedWorkspaceAndWritesOnce() throws {
    let harness = try Self.runtimeHarness()
    let baseStore = harness.runtime.selectedWorkspaceTabStore
    _ = harness.runtime.workspaceStore.createWorkspace(name: "Feature")
    let featureStore = harness.runtime.selectedWorkspaceTabStore
    harness.traceLines.removeAll()

    let result = harness.dispatchWithSyntheticLayoutObservation(
      ActionRequest(id: "workspace_tab.toggle_snippets_sidebar"))

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_snippets_sidebar"))
    )
    XCTAssertEqual(baseStore.tabs.first?.sidebarState.activeMode, .files)
    XCTAssertEqual(baseStore.tabs.first?.sidebarState.isVisible, false)
    XCTAssertEqual(featureStore.selectedTab?.sidebarState.activeMode, .snippets)
    XCTAssertEqual(featureStore.selectedTab?.sidebarState.isVisible, true)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write_skipped").count, 1)
    XCTAssertTrue(harness.traceLines.contains("action_mediated_observation"))

    let rows = try SessionStore(database: harness.database).currentSessionRows()
    let persistedFeatureTab = try XCTUnwrap(rows.workspaceTabs.first { $0.workspaceID != "base" })
    let payload = try Self.decodeWorkspaceTabPayload(persistedFeatureTab.payload)

    XCTAssertEqual(payload.sidebarState.activeMode, PanelModeID.snippets.rawValue)
    XCTAssertEqual(payload.sidebarState.isVisible, true)
  }

  func testFilesSidebarDispatchMutatesSelectedWorkspaceAndWritesOnce() throws {
    let harness = try Self.runtimeHarness()
    let baseStore = harness.runtime.selectedWorkspaceTabStore
    _ = harness.runtime.workspaceStore.createWorkspace(name: "Feature")
    let featureStore = harness.runtime.selectedWorkspaceTabStore
    harness.traceLines.removeAll()

    let result = harness.dispatchWithSyntheticLayoutObservation(
      ActionRequest(id: "workspace_tab.toggle_files_sidebar"))

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_files_sidebar"))
    )
    XCTAssertEqual(baseStore.tabs.first?.sidebarState.activeMode, .files)
    XCTAssertEqual(baseStore.tabs.first?.sidebarState.isVisible, false)
    XCTAssertEqual(featureStore.selectedTab?.sidebarState.activeMode, .files)
    XCTAssertEqual(featureStore.selectedTab?.sidebarState.isVisible, true)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write_skipped").count, 1)
    XCTAssertTrue(harness.traceLines.contains("action_mediated_observation"))

    let rows = try SessionStore(database: harness.database).currentSessionRows()
    let persistedFeatureTab = try XCTUnwrap(rows.workspaceTabs.first { $0.workspaceID != "base" })
    let payload = try Self.decodeWorkspaceTabPayload(persistedFeatureTab.payload)

    XCTAssertEqual(payload.sidebarState.activeMode, PanelModeID.files.rawValue)
    XCTAssertEqual(payload.sidebarState.isVisible, true)
  }

  func testGitSidebarDispatchMutatesSelectedWorkspaceAndWritesOnce() throws {
    let harness = try Self.runtimeHarness()
    let baseStore = harness.runtime.selectedWorkspaceTabStore
    _ = harness.runtime.workspaceStore.createWorkspace(name: "Feature")
    let featureStore = harness.runtime.selectedWorkspaceTabStore
    harness.traceLines.removeAll()

    let result = harness.dispatchWithSyntheticLayoutObservation(
      ActionRequest(id: "workspace_tab.toggle_git_sidebar"))

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_git_sidebar"))
    )
    XCTAssertEqual(baseStore.tabs.first?.sidebarState.activeMode, .files)
    XCTAssertEqual(baseStore.tabs.first?.sidebarState.isVisible, false)
    XCTAssertEqual(featureStore.selectedTab?.sidebarState.activeMode, .git)
    XCTAssertEqual(featureStore.selectedTab?.sidebarState.isVisible, true)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write_skipped").count, 1)
    XCTAssertTrue(harness.traceLines.contains("action_mediated_observation"))

    let rows = try SessionStore(database: harness.database).currentSessionRows()
    let persistedFeatureTab = try XCTUnwrap(rows.workspaceTabs.first { $0.workspaceID != "base" })
    let payload = try Self.decodeWorkspaceTabPayload(persistedFeatureTab.payload)

    XCTAssertEqual(payload.sidebarState.activeMode, PanelModeID.git.rawValue)
    XCTAssertEqual(payload.sidebarState.isVisible, true)
  }

  func testFilesSidebarDispatchHidesVisibleFilesPanelAndPersistsState() throws {
    let harness = try Self.runtimeHarness()
    let featureStore = harness.runtime.selectedWorkspaceTabStore
    harness.traceLines.removeAll()

    _ = harness.dispatchWithSyntheticLayoutObservation(
      ActionRequest(id: "workspace_tab.toggle_files_sidebar"))
    harness.traceLines.removeAll()

    let result = harness.dispatchWithSyntheticLayoutObservation(
      ActionRequest(id: "workspace_tab.toggle_files_sidebar"))

    XCTAssertEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_files_sidebar"))
    )
    XCTAssertEqual(featureStore.selectedTab?.sidebarState.activeMode, .files)
    XCTAssertEqual(featureStore.selectedTab?.sidebarState.isVisible, false)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write_skipped").count, 1)
    XCTAssertTrue(harness.traceLines.contains("action_mediated_observation"))

    let rows = try SessionStore(database: harness.database).currentSessionRows()
    let persistedFeatureTab = try XCTUnwrap(rows.workspaceTabs.first)
    let payload = try Self.decodeWorkspaceTabPayload(persistedFeatureTab.payload)

    XCTAssertEqual(payload.sidebarState.activeMode, PanelModeID.files.rawValue)
    XCTAssertEqual(payload.sidebarState.isVisible, false)
  }

  func testRepresentativePaneMutationDispatchesWriteOnceAndSkipActionMediatedObservation() throws {
    try assertPaneMutationWritesOnce(
      ActionRequest(id: "pane.move_right"),
      prepare: { runtime in try Self.splitSelectedTab(runtime) }
    )
    try assertPaneMutationWritesOnce(
      ActionRequest(
        id: "pane.reorder_in_slot",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-2"),
          "target_index": .number(0),
        ]
      ),
      prepare: { runtime in try Self.splitSelectedTab(runtime) }
    )
    try assertPaneMutationWritesOnce(
      ActionRequest(
        id: "pane.move_to_slot",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
          "target_slot_id": .string("slot-2"),
        ]
      ),
      prepare: { runtime in try Self.splitSelectedTab(runtime) }
    )
    try assertPaneMutationWritesOnce(
      ActionRequest(
        id: "pane.split_with_pane",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-2"),
          "target_slot_id": .string("slot-1"),
          "edge": .string("right"),
        ]
      ),
      prepare: { runtime in try Self.splitSelectedTab(runtime) }
    )
    try assertPaneMutationWritesOnce(
      ActionRequest(
        id: "pane.focus_in_slot",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
          "index": .number(2),
        ]
      ),
      prepare: { runtime in try Self.stackSelectedTab(runtime) }
    )
  }

  func testInstalledNativeTabCreateDispatchWritesExactlyOnce() throws {
    let harness = try Self.runtimeHarness()
    let dispatcher = NativeWorkspaceTabCreateDispatcher()
    installNativeTabCreateDispatch(
      dispatcher: dispatcher,
      runtime: harness.runtime,
      lifecycleRecorder: RecordingLifecycleRecorder(),
      postDispatchObserver: { request, result in
        observeRuntimePostDispatch(runtime: harness.runtime, request: request, result: result)
      }
    )

    dispatcher.requestCreate()

    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write_skipped").count, 0)
    XCTAssertEqual(
      try SessionStore(database: harness.database).currentSessionRows().workspaceTabs.count, 2)
  }

  func testTerminalActionAvailabilityUsesSelectedWorkspaceContextOnly() throws {
    let harness = try Self.runtimeHarness()
    let hiddenStore = harness.runtime.selectedWorkspaceTabStore
    _ = harness.runtime.workspaceStore.createWorkspace(name: "Feature")
    let selectedStore = harness.runtime.selectedWorkspaceTabStore
    let selectedPane = try XCTUnwrap(selectedStore.selectedTab?.paneContents.first)
    let browserPane = PaneContentRecord(
      id: selectedPane.id,
      displayIndex: selectedPane.displayIndex,
      kind: .browser,
      fallbackTitle: "Browser"
    )
    XCTAssertEqual(
      selectedStore.replacePaneContent(selectedPane.id, with: browserPane, in: "tab-2"),
      .replaced(oldPaneContentID: selectedPane.id, newPaneContentID: browserPane.id)
    )

    let hiddenContext = hiddenStore.actionContext(tabID: "tab-1", focusedWindowID: "window-1")
    let selectedContext = harness.runtime.currentActionContext(focusedWindowID: "window-1")
    let request = ActionRequest(id: "terminal.clear")

    XCTAssertNil(hiddenContext.keyboardOwnerPane)
    XCTAssertNil(selectedContext.keyboardOwnerPane)
    XCTAssertEqual(hiddenContext.commandDeliveryTargetPane?.kind, .terminal)
    XCTAssertEqual(selectedContext.commandDeliveryTargetPane?.kind, .browser)
    XCTAssertEqual(
      harness.runtime.actionDispatcher.availability(request, context: selectedContext),
      .unavailable(
        ActionUnavailable(
          reason: "No focused terminal pane is available.",
          diagnosticCode: "missing_terminal_pane"
        ))
    )
  }

  func testWorkspaceActionsWriteDurableSessionRowsOnceAfterSuccess() throws {
    let harness = try Self.runtimeHarness()
    let observer = try XCTUnwrap(harness.runtime.postDispatchObserver)

    @discardableResult
    func dispatch(_ request: ActionRequest) -> ActionDispatchResult {
      let result = RuntimeLaunchBootstrap.dispatchWithTrace(
        request,
        context: harness.runtime.currentActionContext(focusedWindowID: "window-1"),
        runtime: harness.runtime.commandRoutingRuntime,
        source: "test"
      )
      XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: request.id)))
      observer(request, result)
      return result
    }

    dispatch(ActionRequest(id: "workspace.create", payload: ["name": .string("Feature")]))
    let createdWorkspaceID = try XCTUnwrap(
      harness.runtime.workspaceStore.workspaces.last?.id.rawValue
    )
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
    XCTAssertEqual(
      try SessionStore(database: harness.database).currentSessionRows().workspaces.map(\.id),
      ["base", createdWorkspaceID]
    )
    dispatch(ActionRequest(id: "workspace.select", payload: ["workspace_id": .string("base")]))
    dispatch(
      ActionRequest(
        id: "workspace.rename",
        payload: ["workspace_id": .string(createdWorkspaceID), "name": .string("Renamed")]
      )
    )
    dispatch(ActionRequest(id: "workspace.next"))
    dispatch(ActionRequest(id: "workspace.previous"))
    dispatch(
      ActionRequest(id: "workspace.delete", payload: ["workspace_id": .string(createdWorkspaceID)])
    )

    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 6)
    let rows = try SessionStore(database: harness.database).currentSessionRows()
    XCTAssertEqual(rows.windows.map(\.selectedWorkspaceID), ["base"])
    XCTAssertEqual(rows.workspaces.map(\.id), ["base"])
    XCTAssertEqual(rows.workspaceTabs.map(\.workspaceID), ["base"])
  }

  private func assertPaneMutationWritesOnce(
    _ request: ActionRequest,
    prepare: (IbudoRuntime) throws -> Void
  ) throws {
    let harness = try Self.runtimeHarness()
    try prepare(harness.runtime)
    harness.traceLines.removeAll()

    let result = harness.dispatchWithSyntheticLayoutObservation(request)

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: request.id)))
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write").count, 1)
    XCTAssertEqual(harness.traceLines.records(named: "storage.session.write_skipped").count, 1)
    XCTAssertTrue(harness.traceLines.contains("action_mediated_observation"))
  }

  private static func runtimeHarness() throws -> PersistenceRuntimeHarness {
    let database = try StorageTestFixture.migratedDatabase()
    let traceLines = TraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue),
      copyToPasteboard: { _ in },
      sessionPersistenceScheduler: TestSessionPersistenceScheduler(),
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    return PersistenceRuntimeHarness(database: database, runtime: runtime, traceLines: traceLines)
  }

  private static func commandRoutingHarness(
    actionID: ActionID,
    requiresConfirmation: Bool = false
  ) throws -> PersistenceCommandRoutingHarness {
    let database = try StorageTestFixture.migratedDatabase()
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let sessionStore = SessionStore(database: database)
    let traceLines = TraceLineSink()
    var coordinator: SessionPersistenceCoordinator!
    let registry = try ActionRegistry(
      descriptors: [
        ActionDescriptor(
          id: actionID,
          title: actionID.rawValue,
          category: actionID.rawValue.hasPrefix("workspace_tab.") ? .workspaceTab : .pane,
          context: .workspace,
          payloadSchema: .empty,
          sideEffects: [.mutatesSession],
          requiresConfirmation: requiresConfirmation,
          recordsActivity: false,
          availability: { _, _ in .available },
          handler: { request, _, _ in
            .succeeded(ActionDispatchReceipt(actionID: request.id))
          }
        )
      ]
    )
    coordinator = SessionPersistenceCoordinator(
      sessionStore: sessionStore,
      workspaceTabStore: store,
      actionRegistry: registry,
      scheduler: TestSessionPersistenceScheduler(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue)
    )
    let commandRoutingRuntime = CommandRoutingLaunchBootstrap.runtime(
      configuration: nil,
      registry: registry,
      actionObservationSuppressor: { request, perform in
        coordinator.withActionMediatedObservationSuppression(for: request) {
          coordinator.recordObservedLayoutMutation(reason: "synthetic_layout_callback")
          return perform()
        }
      }
    )
    return PersistenceCommandRoutingHarness(
      commandRoutingRuntime: commandRoutingRuntime,
      postDispatchObserver: { request, result in
        coordinator.recordDispatch(request: request, result: result)
      },
      traceLines: traceLines
    )
  }

  private static func splitSelectedTab(_ runtime: IbudoRuntime) throws {
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "pane.focus",
          payload: [
            "workspace_tab_id": .string("tab-1"),
            "pane_id": .string("pane-1"),
          ]
        ),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
    )
  }

  private static func stackSelectedTab(_ runtime: IbudoRuntime) throws {
    try splitSelectedTab(runtime)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertEqual(
      surface.performMoveToSlot(
        paneContentID: "pane-2",
        targetSlotID: "slot-1",
        targetIndex: nil
      ),
      .succeeded
    )
    XCTAssertEqual(surface.performFocus(paneContentID: "pane-1"), .succeeded)
  }

  private static func decodeWorkspaceTabPayload(_ payload: String) throws
    -> SessionWorkspaceTabPayloadV2
  {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(SessionWorkspaceTabPayloadV2.self, from: Data(payload.utf8))
  }

  private static func keyEvent(
    characters: String,
    modifierFlags: NSEvent.ModifierFlags,
    keyCode: UInt16
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: modifierFlags,
      timestamp: 0,
      windowNumber: 0,
      context: nil,
      characters: characters,
      charactersIgnoringModifiers: characters,
      isARepeat: false,
      keyCode: keyCode
    )!
  }

}

@MainActor
private struct PersistenceRuntimeHarness {
  let database: AppDatabase
  let runtime: IbudoRuntime
  let traceLines: TraceLineSink

  func dispatchWithSyntheticLayoutObservation(_ request: ActionRequest) -> ActionDispatchResult {
    let result = runtime.commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(
      request
    ) {
      runtime.sessionPersistenceCoordinator?.recordObservedLayoutMutation(
        reason: "synthetic_layout_callback"
      )
      return RuntimeLaunchBootstrap.dispatchWithTrace(
        request,
        context: runtime.currentActionContext(focusedWindowID: "window-1"),
        runtime: runtime.commandRoutingRuntime,
        source: "test"
      )
    }
    observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
    return result
  }
}

@MainActor
private struct PersistenceCommandRoutingHarness {
  let commandRoutingRuntime: CommandRoutingRuntime
  let postDispatchObserver: ActionPostDispatchObserver
  let traceLines: TraceLineSink
}

private final class RecordingLifecycleRecorder: AppLifecycleRecording {
  private(set) var events: [LifecycleEvent] = []

  func record(_ event: LifecycleEvent) {
    events.append(event)
  }
}

extension TraceLineSink {
  func removeAll() {
    clear()
  }
}
