import AppKit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

#if !IBUDO_COMPONENT_TESTS
  @testable import IbudoDebug
#endif

@MainActor
final class AppShellWorkspaceTabIntegrationTests: XCTestCase {
  func testWorkspaceSwitcherModelProjectionRendersWorkspaceOrderAndSelection() {
    let model = WorkspaceSwitcherModel(
      items: [
        WorkspaceSwitcherItem(
          id: "base",
          index: 1,
          name: "base",
          isSelected: false,
          isDefault: true
        ),
        WorkspaceSwitcherItem(
          id: "workspace-1",
          index: 2,
          name: "Feature",
          isSelected: true,
          isDefault: false
        ),
      ],
      selectedWorkspaceID: "workspace-1"
    )

    XCTAssertEqual(model.items.map(\.id), ["base", "workspace-1"])
    XCTAssertEqual(model.selectedItem?.name, "Feature")
    XCTAssertEqual(model.closedButtonTitle, "2 Feature")
  }

  func testWorkspaceSwitcherRowsExposeDefaultAndNonDefaultControls() {
    let model = WorkspaceSwitcherModel(
      items: [
        WorkspaceSwitcherItem(
          id: "base",
          index: 1,
          name: "base",
          isSelected: true,
          isDefault: true
        ),
        WorkspaceSwitcherItem(
          id: "workspace-1",
          index: 2,
          name: "Feature",
          isSelected: false,
          isDefault: false
        ),
      ],
      selectedWorkspaceID: "base"
    )

    XCTAssertEqual(model.items[0].availableControls, [.select])
    XCTAssertEqual(model.items[1].availableControls, [.select, .rename, .delete])
  }

  func testWorkspaceSwitcherCreateAppearsAfterWorkspaceRows() {
    let model = WorkspaceSwitcherModel(
      items: [
        WorkspaceSwitcherItem(
          id: "base",
          index: 1,
          name: "base",
          isSelected: true,
          isDefault: true
        )
      ],
      selectedWorkspaceID: "base"
    )

    XCTAssertEqual(model.menuEntries, [.workspace("base"), .createWorkspace])
  }

  func testWorkspaceSwitcherDispatchHelpersEmitExactActionRequests() {
    let model = WorkspaceSwitcherModel(
      items: [
        WorkspaceSwitcherItem(
          id: "base",
          index: 1,
          name: "base",
          isSelected: true,
          isDefault: true
        ),
        WorkspaceSwitcherItem(
          id: "workspace-1",
          index: 2,
          name: "Feature",
          isSelected: false,
          isDefault: false
        ),
      ],
      selectedWorkspaceID: "base"
    )
    let recorder = ActionRequestRecorder()

    _ = model.createWorkspace(dispatch: recorder.record)
    _ = model.selectWorkspace("workspace-1", dispatch: recorder.record)
    _ = model.renameWorkspace("workspace-1", name: " Renamed ", dispatch: recorder.record)
    _ = model.deleteWorkspace("workspace-1", dispatch: recorder.record)

    XCTAssertEqual(
      recorder.requests,
      [
        ActionRequest(id: "workspace.create"),
        ActionRequest(id: "workspace.select", payload: ["workspace_id": .string("workspace-1")]),
        ActionRequest(
          id: "workspace.rename",
          payload: ["workspace_id": .string("workspace-1"), "name": .string("Renamed")]
        ),
        ActionRequest(id: "workspace.delete", payload: ["workspace_id": .string("workspace-1")]),
      ]
    )
  }

  func testWorkspaceSwitcherRenameIgnoresEmptyTrimmedName() {
    let model = WorkspaceSwitcherModel(
      items: [
        WorkspaceSwitcherItem(
          id: "workspace-1",
          index: 2,
          name: "Feature",
          isSelected: true,
          isDefault: false
        )
      ],
      selectedWorkspaceID: "workspace-1"
    )
    let recorder = ActionRequestRecorder()

    let result = model.renameWorkspace("workspace-1", name: " \n ", dispatch: recorder.record)

    XCTAssertNil(result)
    XCTAssertTrue(recorder.requests.isEmpty)
  }

  func testWorkspaceSwitcherLocalStateKeepsPopoverOpenWhenCreateFailsOrIsUnavailable() {
    let model = workspaceSwitcherModel()
    let failure = workspaceSwitcherFailure(actionID: "workspace.create")
    let unavailable = ActionUnavailable(
      reason: "Workspace runtime unavailable",
      diagnosticCode: "missing_workspace_runtime"
    )

    var failedState = WorkspaceSwitcherViewState(isPopoverPresented: true)
    failedState.finishCreate(.failed(failure))
    var unavailableState = WorkspaceSwitcherViewState(isPopoverPresented: true)
    unavailableState.finishCreate(.unavailable(unavailable))

    XCTAssertTrue(failedState.isPopoverPresented)
    XCTAssertTrue(unavailableState.isPopoverPresented)
    XCTAssertEqual(model, workspaceSwitcherModel())
  }

  func testWorkspaceSwitcherLocalStateKeepsPopoverOpenWhenSelectFailsOrIsUnavailable() {
    let model = workspaceSwitcherModel()
    let failure = workspaceSwitcherFailure(actionID: "workspace.select")
    let unavailable = ActionUnavailable(
      reason: "Workspace not found",
      diagnosticCode: "workspace_not_found"
    )

    var failedState = WorkspaceSwitcherViewState(isPopoverPresented: true)
    failedState.finishSelect(.failed(failure))
    var unavailableState = WorkspaceSwitcherViewState(isPopoverPresented: true)
    unavailableState.finishSelect(.unavailable(unavailable))

    XCTAssertTrue(failedState.isPopoverPresented)
    XCTAssertTrue(unavailableState.isPopoverPresented)
    XCTAssertEqual(model, workspaceSwitcherModel())
  }

  func testWorkspaceSwitcherLocalStateKeepsRenameSheetOpenWhenRenameFailsOrIsUnavailable() {
    let model = workspaceSwitcherModel()
    let failure = workspaceSwitcherFailure(actionID: "workspace.rename")
    let unavailable = ActionUnavailable(
      reason: "Workspace runtime unavailable",
      diagnosticCode: "missing_workspace_runtime"
    )

    var failedState = WorkspaceSwitcherViewState(
      isPopoverPresented: true,
      renamingWorkspaceID: "workspace-1"
    )
    failedState.finishRename(.failed(failure))
    var unavailableState = WorkspaceSwitcherViewState(
      isPopoverPresented: true,
      renamingWorkspaceID: "workspace-1"
    )
    unavailableState.finishRename(.unavailable(unavailable))

    XCTAssertTrue(failedState.isPopoverPresented)
    XCTAssertEqual(failedState.renamingWorkspaceID, "workspace-1")
    XCTAssertTrue(unavailableState.isPopoverPresented)
    XCTAssertEqual(unavailableState.renamingWorkspaceID, "workspace-1")
    XCTAssertEqual(model, workspaceSwitcherModel())
  }

  func testWorkspaceSwitcherFailedCreateSelectRenameDispatchesLeaveProjectionModelsUnchanged()
    throws
  {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    _ = runtime.selectWorkspace("base")
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      workspaceSwitcherModelProvider: { runtime.workspaceStore.workspaceSwitcherModel() }
    )
    let tabStripBefore = projection.model
    let switcherBefore = projection.workspaceSwitcherModel
    let workspaceIDsBefore = runtime.workspaceStore.workspaces.map(\.id)
    let selectedWorkspaceBefore = runtime.workspaceStore.selectedWorkspaceID

    let failedCreate = projection.dispatchWorkspaceAction(
      ActionRequest(id: "workspace.create")
    ) { request, _, _ in
      .failed(workspaceSwitcherFailure(actionID: request.id))
    }
    let unavailableSelect = projection.dispatchWorkspaceAction(
      ActionRequest(id: "workspace.select", payload: ["workspace_id": .string("workspace-1")])
    ) { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Workspace unavailable",
          diagnosticCode: "workspace_unavailable"
        )
      )
    }
    let failedRename = projection.dispatchWorkspaceAction(
      ActionRequest(
        id: "workspace.rename",
        payload: ["workspace_id": .string("workspace-1"), "name": .string("Renamed")]
      )
    ) { request, _, _ in
      .failed(workspaceSwitcherFailure(actionID: request.id))
    }

    XCTAssertEqual(failedCreate, .failed(workspaceSwitcherFailure(actionID: "workspace.create")))
    XCTAssertEqual(
      unavailableSelect,
      .unavailable(
        ActionUnavailable(
          reason: "Workspace unavailable",
          diagnosticCode: "workspace_unavailable"
        )
      )
    )
    XCTAssertEqual(failedRename, .failed(workspaceSwitcherFailure(actionID: "workspace.rename")))
    XCTAssertEqual(projection.model, tabStripBefore)
    XCTAssertEqual(projection.workspaceSwitcherModel, switcherBefore)
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), workspaceIDsBefore)
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, selectedWorkspaceBefore)
  }

  func testWorkspaceSwitcherDeleteConfirmationCancelLeavesProjectionStateUnchanged() throws {
    let prompt = ActionConfirmationPrompt(
      id: "close-pane-1",
      title: "Close terminal?",
      message: "A terminal is still running.",
      destructive: true
    )
    let model = WorkspaceSwitcherModel(
      items: [
        WorkspaceSwitcherItem(
          id: "base",
          index: 1,
          name: "base",
          isSelected: false,
          isDefault: true
        ),
        WorkspaceSwitcherItem(
          id: "workspace-1",
          index: 2,
          name: "Feature",
          isSelected: true,
          isDefault: false
        ),
      ],
      selectedWorkspaceID: "workspace-1"
    )
    let before = model
    var confirmations: [ActionDispatchConfirmation] = []

    let result = model.deleteWorkspace(
      "workspace-1",
      confirmation: .none,
      dispatch: { _, confirmation in
        confirmations.append(confirmation)
        return .requiresConfirmation(prompt)
      }
    )

    XCTAssertEqual(result, .requiresConfirmation(prompt))
    XCTAssertEqual(model, before)
    XCTAssertEqual(confirmations, [.none])
  }

  func testWorkspaceSwitcherDeleteConfirmationConfirmRedispatchesSameRequest() {
    let prompt = ActionConfirmationPrompt(
      id: "close-pane-1",
      title: "Close terminal?",
      message: "A terminal is still running.",
      destructive: true
    )
    let model = WorkspaceSwitcherModel(
      items: [
        WorkspaceSwitcherItem(
          id: "workspace-1",
          index: 2,
          name: "Feature",
          isSelected: true,
          isDefault: false
        )
      ],
      selectedWorkspaceID: "workspace-1"
    )
    var calls: [(ActionRequest, ActionDispatchConfirmation)] = []

    _ = model.deleteWorkspace(
      "workspace-1",
      confirmation: .none,
      dispatch: { request, confirmation in
        calls.append((request, confirmation))
        return .requiresConfirmation(prompt)
      }
    )
    _ = model.deleteWorkspace(
      "workspace-1",
      confirmation: .confirmed(prompt.id),
      dispatch: { request, confirmation in
        calls.append((request, confirmation))
        return .succeeded(ActionDispatchReceipt(actionID: "workspace.delete"))
      }
    )

    XCTAssertEqual(
      calls.map(\.0), Array(repeating: model.deleteWorkspaceRequest("workspace-1"), count: 2))
    XCTAssertEqual(calls.map(\.1), [.none, .confirmed(prompt.id)])
  }

  func testWorkspaceSwitcherProjectionProvidesDisplayOrderedWorkspaceModel() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    _ = runtime.createWorkspace(name: "Docs")
    _ = runtime.selectWorkspace("workspace-1")
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      workspaceSwitcherModelProvider: { runtime.workspaceStore.workspaceSwitcherModel() }
    )

    XCTAssertEqual(
      projection.workspaceSwitcherModel?.items.map(\.name), ["base", "Feature", "Docs"])
    XCTAssertEqual(projection.workspaceSwitcherModel?.selectedWorkspaceID, "workspace-1")
    XCTAssertEqual(projection.workspaceSwitcherModel?.selectedItem?.name, "Feature")
  }

  func testWorkspaceSwitcherDeletePromptCancelLeavesRuntimeProjectionStateUnchanged() throws {
    let adapter = AppShellWorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    let paneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    let prompt = appShellWorkspaceDeletionClosePrompt(id: "workspace-delete-\(paneID.rawValue)")
    adapter.closeResults[paneID] = .requiresConfirmation(prompt)
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      tabStoreForTab: { runtime.tabStore(containing: $0) },
      workspaceSwitcherModelProvider: { runtime.workspaceStore.workspaceSwitcherModel() }
    )
    let model = try XCTUnwrap(projection.workspaceSwitcherModel)
    let workspaceIDsBefore = runtime.workspaceStore.workspaces.map(\.id)
    let selectedWorkspaceBefore = runtime.workspaceStore.selectedWorkspaceID
    let tabStripBefore = projection.model
    let switcherBefore = projection.workspaceSwitcherModel
    let surfaceBefore = try XCTUnwrap(projection.selectedBonsplitSurface())

    let result = model.deleteWorkspace("workspace-1", confirmation: .none) {
      request, confirmation in
      projection.dispatchWorkspaceAction(request, confirmation: confirmation) {
        runtime.actionDispatcher.dispatch($0, context: $1, confirmation: $2)
      }
    }

    XCTAssertEqual(result, .requiresConfirmation(prompt))
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), workspaceIDsBefore)
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, selectedWorkspaceBefore)
    XCTAssertEqual(projection.model, tabStripBefore)
    XCTAssertEqual(projection.workspaceSwitcherModel, switcherBefore)
    XCTAssertTrue(projection.selectedBonsplitSurface() === surfaceBefore)
    XCTAssertTrue(adapter.destroyedPaneContentIDs.isEmpty)
    XCTAssertEqual(adapter.closeRequests.map(\.reason), [.userRequested])
  }

  func testWorkspaceSwitcherConfirmedDeleteUsesRuntimeTerminalCloseLifecycle() throws {
    let adapter = AppShellWorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    let paneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    let prompt = appShellWorkspaceDeletionClosePrompt(id: "workspace-delete-\(paneID.rawValue)")
    adapter.closeResults[paneID] = .requiresConfirmation(prompt)
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      tabStoreForTab: { runtime.tabStore(containing: $0) },
      workspaceSwitcherModelProvider: { runtime.workspaceStore.workspaceSwitcherModel() }
    )
    let model = try XCTUnwrap(projection.workspaceSwitcherModel)

    let firstResult = model.deleteWorkspace("workspace-1", confirmation: .none) {
      request, confirmation in
      projection.dispatchWorkspaceAction(request, confirmation: confirmation) {
        runtime.actionDispatcher.dispatch($0, context: $1, confirmation: $2)
      }
    }
    adapter.closeResults[paneID] = .closed(paneID)
    let confirmedResult = model.deleteWorkspace(
      "workspace-1",
      confirmation: .confirmed(prompt.id)
    ) { request, confirmation in
      projection.dispatchWorkspaceAction(request, confirmation: confirmation) {
        runtime.actionDispatcher.dispatch($0, context: $1, confirmation: $2)
      }
    }

    XCTAssertEqual(firstResult, .requiresConfirmation(prompt))
    XCTAssertEqual(confirmedResult, .succeeded(ActionDispatchReceipt(actionID: "workspace.delete")))
    XCTAssertEqual(
      adapter.closeRequests.map(\.reason), [.userRequested, .userConfirmed(prompt.id)])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [paneID])
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), ["base"])
    XCTAssertEqual(projection.workspaceSwitcherModel?.items.map(\.id), ["base"])
  }

  func testWorkspaceTabStripModelProjectionRendersTabTitlesAndSelection() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    _ = store.createTab()
    XCTAssertEqual(store.renameTab("tab-2", title: "API"), .renamed("tab-2"))

    let model = store.workspaceTabStripModel()

    XCTAssertEqual(model.tabs.map(\.title), ["Tab 1", "API"])
    XCTAssertEqual(model.selectedTabID, "tab-2")
  }

  func testCreateDispatchEmitsWorkspaceTabCreateAction() {
    let model = WorkspaceTabStripModel.placeholder
    var requests: [ActionRequest] = []

    _ = model.createTab {
      requests.append($0)
      return .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create"))
    }

    XCTAssertEqual(
      requests,
      [ActionRequest(id: "workspace_tab.create")]
    )
  }

  func testWorkspaceTabStripUsesInjectedModelAndDispatchesCreate() {
    let model = WorkspaceTabStripModel(
      tabs: [
        WorkspaceTabStripItem(id: "tab-1", index: 1, title: "Tab 1", isSelected: true)
      ],
      selectedTabID: "tab-1"
    )
    var requests: [ActionRequest] = []

    _ = model.createTab {
      requests.append($0)
      return .succeeded(ActionDispatchReceipt(actionID: $0.id))
    }

    XCTAssertEqual(requests.map(\.id), ["workspace_tab.create"])
  }

  func testWorkspaceTabLeadingInsetFallsBackToReservedWindowControlsWidth() {
    XCTAssertGreaterThanOrEqual(
      AppChromeStyle.workspaceTabLeadingInset(for: nil),
      AppChromeStyle.windowControlsReservedWidth
    )
  }

  func testSelectDispatchEmitsWorkspaceTabSelectActionWithID() {
    let model = WorkspaceTabStripModel(
      tabs: [
        WorkspaceTabStripItem(id: "tab-1", index: 1, title: "Tab 1", isSelected: true),
        WorkspaceTabStripItem(id: "tab-2", index: 2, title: "API", isSelected: false),
      ],
      selectedTabID: "tab-1"
    )
    var request: ActionRequest?

    _ = model.selectTab(
      "tab-1",
      dispatch: {
        request = $0
        return .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select"))
      })

    XCTAssertEqual(request?.id, "workspace_tab.select")
    XCTAssertEqual(request?.payload["workspace_tab_id"], .string("tab-1"))
  }

  func testWorkspaceTabProjectionRefreshesAfterStoreBackedTabMutations() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore
    )

    _ = projection.dispatchWorkspaceTabAction(
      ActionRequest(id: "workspace_tab.create"),
      focusedWindowID: "window-1"
    ) { request, context in
      runtime.actionDispatcher.dispatch(request, context: context)
    }
    XCTAssertEqual(projection.model.selectedTabID, "tab-2")
    XCTAssertEqual(projection.model.tabs.count, 2)

    _ = projection.dispatchWorkspaceTabAction(
      ActionRequest(
        id: "workspace_tab.rename",
        payload: ["workspace_tab_id": .string("tab-2"), "title": .string("API")]
      ),
      focusedWindowID: "window-1"
    ) { request, context in
      runtime.actionDispatcher.dispatch(request, context: context)
    }
    XCTAssertEqual(projection.model.tabs.last?.title, "API")

    _ = projection.dispatchWorkspaceTabAction(
      ActionRequest(id: "workspace_tab.select", payload: ["workspace_tab_id": .string("tab-1")]),
      focusedWindowID: "window-1"
    ) { request, context in
      runtime.actionDispatcher.dispatch(request, context: context)
    }
    XCTAssertEqual(projection.model.selectedTabID, "tab-1")

    _ = projection.dispatchWorkspaceTabAction(
      ActionRequest(id: "workspace_tab.close", payload: ["workspace_tab_id": .string("tab-2")]),
      focusedWindowID: "window-1"
    ) { request, context in
      runtime.actionDispatcher.dispatch(request, context: context)
    }
    XCTAssertEqual(projection.model.tabs.map(\.id), ["tab-1"])
  }

  func testWorkspaceTabProjectionDispatchUsesSelectedWorkspaceActionContext() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let baseStore = runtime.selectedWorkspaceTabStore
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let featureStore = runtime.selectedWorkspaceTabStore
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore }
    )
    var dispatchedContext: ActionContextSnapshot?

    _ = projection.dispatchWorkspaceTabAction(
      ActionRequest(id: "workspace_tab.create"),
      focusedWindowID: "window-1"
    ) { _, context in
      dispatchedContext = context
      return ActionDispatchResult.succeeded(
        ActionDispatchReceipt(actionID: "workspace_tab.create")
      )
    }

    XCTAssertEqual(dispatchedContext?.workspaceTab?.id, featureStore.selectedTabID)
    XCTAssertNotEqual(dispatchedContext?.workspaceTab?.id, baseStore.selectedTabID)
  }

  func testRuntimeSelectedBonsplitSurfaceFollowsWorkspaceSelection() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let baseSurface = try XCTUnwrap(projection.selectedBonsplitSurface())

    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    projection.refresh()
    let selectedSurface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let runtimeSurface = try XCTUnwrap(runtime.selectedBonsplitSurface())

    XCTAssertEqual(baseSurface.workspaceTabID, "tab-1")
    XCTAssertEqual(selectedSurface.workspaceTabID, "tab-2")
    XCTAssertTrue(runtimeSurface === selectedSurface)
  }

  func testWorkspaceTabProjectionRefreshesViewMenuAvailabilityAfterWorkspaceTabDispatch() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore
    )
    let initialRevision = projection.viewMenuAvailabilityRevision

    _ = projection.dispatchWorkspaceTabAction(
      ActionRequest(id: "workspace_tab.create"),
      focusedWindowID: "window-1"
    ) { request, context in
      runtime.actionDispatcher.dispatch(request, context: context)
    }

    XCTAssertEqual(projection.model.selectedTabID, "tab-2")
    XCTAssertGreaterThan(projection.viewMenuAvailabilityRevision, initialRevision)
  }

  func testWorkspaceTabProjectionRefreshesViewMenuAvailabilityAfterPaneLayoutMutation() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)

    guard
      let surface = projection.selectedBonsplitSurface(),
      let paneID = surface.controller.focusedPaneId
    else {
      return XCTFail("Expected selected workspace tab Bonsplit surface")
    }

    let initialRevision = projection.viewMenuAvailabilityRevision

    surface.splitRight(from: paneID)

    XCTAssertEqual(store.selectedTab?.layoutState.slotRecords.count, 2)
    XCTAssertGreaterThan(projection.viewMenuAvailabilityRevision, initialRevision)
  }

  func testRecreatedProjectionRefreshesViewMenuAvailabilityFromCachedSurface() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let registry = BonsplitWorkspaceTabSurfaceRegistry()
    var firstProjection: WorkspaceTabActionContextProjection? = WorkspaceTabActionContextProjection(
      workspaceTabStore: store,
      bonsplitSurfaceRegistry: registry
    )

    guard
      let surface = firstProjection?.selectedBonsplitSurface(),
      let paneID = surface.controller.focusedPaneId
    else {
      return XCTFail("Expected selected workspace tab Bonsplit surface")
    }

    let secondProjection = WorkspaceTabActionContextProjection(
      workspaceTabStore: store,
      bonsplitSurfaceRegistry: registry
    )
    XCTAssertTrue(secondProjection.selectedBonsplitSurface() === surface)
    firstProjection = nil
    let initialRevision = secondProjection.viewMenuAvailabilityRevision

    surface.splitRight(from: paneID)

    XCTAssertEqual(store.selectedTab?.layoutState.slotRecords.count, 2)
    XCTAssertGreaterThan(secondProjection.viewMenuAvailabilityRevision, initialRevision)
  }

  func testRecreatedProjectionDispatchesCachedSurfaceActionsThroughCurrentProjection() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let registry = BonsplitWorkspaceTabSurfaceRegistry()
    var firstRequests: [ActionRequest] = []
    var secondRequests: [ActionRequest] = []
    var firstProjection: WorkspaceTabActionContextProjection? = WorkspaceTabActionContextProjection(
      workspaceTabStore: store,
      bonsplitSurfaceRegistry: registry,
      dispatchAction: { request, _ in
        firstRequests.append(request)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )

    guard let surface = firstProjection?.selectedBonsplitSurface() else {
      return XCTFail("Expected selected workspace tab Bonsplit surface")
    }

    let secondProjection = WorkspaceTabActionContextProjection(
      workspaceTabStore: store,
      bonsplitSurfaceRegistry: registry,
      dispatchAction: { request, _ in
        secondRequests.append(request)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )
    XCTAssertTrue(secondProjection.selectedBonsplitSurface() === surface)
    firstProjection = nil

    let result = surface.requestSplitRightFromVisibleControl(paneContentID: "pane-1")

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.split_right")))
    XCTAssertTrue(firstRequests.isEmpty)
    XCTAssertEqual(secondRequests.map(\.id), ["pane.split_right"])
    XCTAssertEqual(secondRequests.first?.payload["workspace_tab_id"], .string("tab-1"))
    XCTAssertEqual(secondRequests.first?.payload["pane_id"], .string("pane-1"))
  }

  func testWorkspaceTabProjectionCreatesBonsplitSurfaceBackedBySelectedTabLayout() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)

    guard let surface = projection.selectedBonsplitSurface() else {
      return XCTFail("Expected selected workspace tab Bonsplit surface")
    }
    guard let paneID = surface.controller.focusedPaneId else {
      return XCTFail("Expected focused Bonsplit pane")
    }

    surface.splitRight(from: paneID)

    XCTAssertEqual(surface.ibudoPaneCount, 2)
    XCTAssertEqual(store.selectedTab?.layoutState.slotRecords.count, 2)
    XCTAssertEqual(store.selectedTab?.paneContents.count, 2)
  }

  func testSplitFocusUpdatesStoreFocusStateAndActionContext() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)

    guard
      let surface = projection.selectedBonsplitSurface(),
      let paneID = surface.controller.focusedPaneId
    else {
      return XCTFail("Expected selected workspace tab Bonsplit surface")
    }

    surface.splitRight(from: paneID)
    projection.refresh()

    XCTAssertEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-2")
    let context = projection.actionContext()
    XCTAssertNil(context.keyboardOwnerPane)
    XCTAssertEqual(context.selectedPane?.id, "pane-2")
    XCTAssertEqual(context.commandDeliveryTargetPane?.id, "pane-2")
    XCTAssertEqual(context.lastTerminalLikePane?.id, "pane-2")
  }

  func testSplitFocusDoesNotRecordMissingPaneFailure() {
    let recorder = RecordingPaneContentLifecycleRecorder()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneLifecycleRecorder: recorder
    )
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)

    guard
      let surface = projection.selectedBonsplitSurface(),
      let paneID = surface.controller.focusedPaneId
    else {
      return XCTFail("Expected selected workspace tab Bonsplit surface")
    }

    surface.splitRight(from: paneID)

    XCTAssertEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-2")
    XCTAssertEqual(recorder.focusedPaneIDs.last, "pane-2")
    XCTAssertTrue(recorder.failureReasons.isEmpty)
  }

  func testCreatingBonsplitSurfaceDoesNotMutateStoredWorkspaceTab() {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      now: Date(timeIntervalSince1970: 10)
    )
    let originalTab = store.selectedTab
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)

    _ = projection.selectedBonsplitSurface()

    XCTAssertEqual(store.selectedTab, originalTab)
  }

  func testCachedBonsplitSurfaceReservesPaneIndexesForOwningWorkspaceTab() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)

    guard let firstTabSurface = projection.bonsplitSurface(for: "tab-1") else {
      return XCTFail("Expected first workspace tab Bonsplit surface")
    }
    guard let firstTabPaneID = firstTabSurface.controller.focusedPaneId else {
      return XCTFail("Expected first workspace tab focused Bonsplit pane")
    }

    _ = store.createTab()
    firstTabSurface.splitRight(from: firstTabPaneID)

    XCTAssertEqual(store.selectedTabID, "tab-2")
    XCTAssertEqual(store.tabs[0].paneContents.map(\.id), ["pane-1", "pane-3"])
    XCTAssertEqual(store.tabs[0].paneContents.map(\.displayIndex), [1, 2])
    XCTAssertEqual(store.tabs[0].paneContents.map(\.effectiveTitle), ["Terminal 1", "Terminal 2"])
    XCTAssertEqual(store.tabs[0].layoutState.slotRecords.map(\.id), ["slot-1", "slot-3"])
    XCTAssertEqual(store.tabs[1].paneContents.map(\.id), ["pane-2"])
    XCTAssertEqual(store.tabs[1].paneContents.map(\.displayIndex), [1])
    XCTAssertEqual(store.tabs[1].paneContents.map(\.effectiveTitle), ["Terminal 1"])
  }

  func testRecreatedBonsplitSurfacePreservesStoredSplitLayout() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let firstProjection = WorkspaceTabActionContextProjection(workspaceTabStore: store)

    guard let firstSurface = firstProjection.selectedBonsplitSurface() else {
      return XCTFail("Expected initial Bonsplit surface")
    }
    guard let paneID = firstSurface.controller.focusedPaneId else {
      return XCTFail("Expected focused Bonsplit pane")
    }

    firstSurface.splitRight(from: paneID)

    XCTAssertEqual(store.selectedTab?.layoutState.slotRecords.count, 2)

    let recreatedProjection = WorkspaceTabActionContextProjection(workspaceTabStore: store)
    guard let recreatedSurface = recreatedProjection.selectedBonsplitSurface() else {
      return XCTFail("Expected recreated Bonsplit surface")
    }

    XCTAssertEqual(recreatedSurface.ibudoPaneCount, 2)
    XCTAssertEqual(store.selectedTab?.layoutState.slotRecords.count, 2)
    guard case .split = store.selectedTab?.layoutState.root else {
      return XCTFail("Expected stored layout to remain split")
    }
  }

  func testCommandPaletteWorkspaceTabCreateRefreshesProjectionModel() throws {
    let database = try StorageTestFixture.migratedDatabase()
    var projection: WorkspaceTabActionContextProjection?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      copyToPasteboard: { _ in },
      postDispatchObserver: { request, _ in
        if request.id.rawValue.hasPrefix("workspace_tab.") {
          projection?.refresh()
        }
      },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore
    )

    runtime.commandPaletteController.open(
      context: ActionContextSnapshot(focusedWindowID: "window-1"))
    runtime.commandPaletteController.updateQuery("workspace_tab.create")

    guard
      let createIndex = runtime.commandPaletteController.flatRows.firstIndex(
        where: { $0.primaryAction.actionID == "workspace_tab.create" }
      )
    else {
      return XCTFail("Expected workspace_tab.create in command palette results")
    }
    runtime.commandPaletteController.moveSelection(createIndex)
    runtime.commandPaletteController.runSelected()

    XCTAssertEqual(projection?.model.selectedTabID, "tab-2")
    XCTAssertEqual(projection?.model.tabs.count, 2)
  }
}

private final class RecordingPaneContentLifecycleRecorder: PaneContentLifecycleRecording {
  private(set) var focusedPaneIDs: [PaneContentID] = []
  private(set) var failureReasons: [String] = []

  func recordMount(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date) {}

  func recordFocus(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date) {
    focusedPaneIDs.append(paneID)
  }

  func recordClose(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date) {}

  func recordFailure(paneID: PaneContentID?, context: PaneContentLifecycleContext, at date: Date) {
    failureReasons.append(context.diagnosticCode ?? "")
  }
}

private final class ActionRequestRecorder {
  private(set) var requests: [ActionRequest] = []

  func record(_ request: ActionRequest) -> ActionDispatchResult {
    requests.append(request)
    return .succeeded(ActionDispatchReceipt(actionID: request.id))
  }
}

private func workspaceSwitcherModel() -> WorkspaceSwitcherModel {
  WorkspaceSwitcherModel(
    items: [
      WorkspaceSwitcherItem(
        id: "base",
        index: 1,
        name: "base",
        isSelected: true,
        isDefault: true
      ),
      WorkspaceSwitcherItem(
        id: "workspace-1",
        index: 2,
        name: "Feature",
        isSelected: false,
        isDefault: false
      ),
    ],
    selectedWorkspaceID: "base"
  )
}

private func workspaceSwitcherFailure(actionID: ActionID) -> ActionDispatchFailure {
  ActionDispatchFailure(
    message: "Dispatch failed",
    diagnostic: ActionDispatchDiagnostic(
      actionID: actionID,
      domain: .system,
      severity: .error,
      recovery: .retryable,
      message: "Dispatch failed",
      diagnosticCode: "dispatch_failed"
    )
  )
}

@MainActor
private func prepareSelectedWorkspaceTerminal(in runtime: IbudoRuntime) throws -> PaneContentID {
  let tab = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab)
  let pane = try XCTUnwrap(tab.paneContents.first)
  runtime.terminalRuntimeBootstrap.prepare(pane, in: tab.id)
  return pane.id
}

private func appShellWorkspaceDeletionClosePrompt(
  id: ActionConfirmationID
) -> ActionConfirmationPrompt {
  ActionConfirmationPrompt(
    id: id,
    title: "Close terminal?",
    message: "A terminal is still running.",
    destructive: true
  )
}

@MainActor
private final class AppShellWorkspaceDeletionTerminalAdapter: TerminalRuntimeAdapter {
  var closeResults: [PaneContentID: TerminalClosePolicyResult] = [:]
  private(set) var closeRequests: [(paneContentID: PaneContentID, reason: TerminalCloseReason)] =
    []
  private(set) var destroyedPaneContentIDs: [PaneContentID] = []
  private var hostViews: [PaneContentID: NSView] = [:]
  private var handles: Set<PaneContentID> = []

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    handles.insert(request.paneContentID)
    return .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let hostView = hostViews[paneContentID] {
      return hostView
    }
    let hostView = NSView()
    hostViews[paneContentID] = hostView
    return hostView
  }

  func focus(_ paneContentID: PaneContentID) {}

  func blur(_ paneContentID: PaneContentID) {}

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    closeRequests.append((paneContentID, reason))
    return closeResults[paneContentID] ?? .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {
    destroyedPaneContentIDs.append(paneContentID)
    handles.remove(paneContentID)
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard handles.contains(paneContentID) else {
      return nil
    }
    return TerminalRuntimeDebugSnapshot(paneContentID: paneContentID, state: .running)
  }
}
