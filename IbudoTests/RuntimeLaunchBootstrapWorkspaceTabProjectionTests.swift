import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapWorkspaceTabProjectionTests: XCTestCase {
  func testAppManagedWorkspaceTabCreateRefreshesProjectionModel() throws {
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

    let result = projection.dispatchWorkspaceTabAction(
      ActionRequest(id: "workspace_tab.create"),
      focusedWindowID: "main-window"
    ) { request, context in
      runtime.actionDispatcher.dispatch(request, context: context)
    }

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    XCTAssertEqual(projection.model.tabs.map(\.id), ["tab-1", "tab-2"])
    XCTAssertEqual(projection.model.selectedTabID, "tab-2")
  }

  func testCommandPaletteRootSearchCreateTabRefreshesProjectionModel() throws {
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

    projection = WorkspaceTabActionContextProjection(workspaceTabStore: runtime.workspaceTabStore)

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

  func testRuntimeRefreshesWorkspaceTabProjectionAfterTerminalTitleMetadata() throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let scheduler = TerminalMetadataTestScheduler()
    var projection: WorkspaceTabActionContextProjection?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: try StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      terminalMetadataScheduler: scheduler,
      terminalMetadataProjectionInvalidationObserver: {
        projection?.refresh()
      },
      terminalMetadataVisiblePaneSync: { workspaceTabID, paneContent in
        projection?.bonsplitSurface(for: workspaceTabID)?.updatePaneContent(paneContent)
      }
    )
    projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let surface = try XCTUnwrap(projection?.selectedBonsplitSurface())
    let tabID = try XCTUnwrap(surface.controller.allTabIds.first)

    adapter.emitMetadata("pane-1", .title("vim"))
    scheduler.run()

    XCTAssertEqual(projection?.model.tabs.first?.title, "Tab 1")
    XCTAssertEqual(surface.placeholderItem(for: tabID)?.title, "vim")
    XCTAssertEqual(surface.controller.tab(tabID)?.title, "vim")
  }

  func testProjectionReadsSelectedWorkspaceTabStore() throws {
    let workspaceStore = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )
    let baseStore = workspaceStore.selectedTabStore
    XCTAssertEqual(baseStore.renameTab(baseStore.selectedTabID, title: "Base"), .renamed("tab-1"))
    _ = workspaceStore.createWorkspace(name: "Feature")
    let featureStore = workspaceStore.selectedTabStore
    XCTAssertEqual(
      featureStore.renameTab(featureStore.selectedTabID, title: "Feature"),
      .renamed("tab-2")
    )
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { workspaceStore.selectedTabStore }
    )

    XCTAssertEqual(projection.model.selectedTabID, "tab-2")
    XCTAssertEqual(projection.model.tabs.map(\.title), ["Feature"])
    XCTAssertEqual(projection.actionContext().workspaceTab?.id, "tab-2")

    _ = workspaceStore.selectWorkspace(WorkspaceStore.defaultWorkspaceID)
    projection.refresh()

    XCTAssertEqual(projection.model.selectedTabID, "tab-1")
    XCTAssertEqual(projection.model.tabs.map(\.title), ["Base"])
    XCTAssertEqual(projection.actionContext().workspaceTab?.id, "tab-1")
  }

  func testProjectionRefreshPublishesSelectedComposerProjection() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )
    let projection = WorkspaceTabActionContextProjection(workspaceTabStore: store)

    XCTAssertEqual(projection.selectedComposerProjection?.presentation.isVisible, false)

    var presentation = try XCTUnwrap(store.selectedTabComposerProjection?.presentation)
    presentation.isVisible = true
    presentation.focusRequestNonce = 1

    XCTAssertEqual(
      store.updateComposerPresentation(presentation, for: store.selectedTabID),
      .updated("tab-1")
    )
    projection.refresh()

    XCTAssertEqual(projection.selectedComposerProjection?.workspaceTabID, "tab-1")
    XCTAssertEqual(projection.selectedComposerProjection?.presentation.isVisible, true)
    XCTAssertEqual(projection.selectedComposerProjection?.presentation.focusRequestNonce, 1)
  }

  func testSelectingWorkspaceTransitionsBonsplitSurfaceRegistry() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: try StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      tabStoreForTab: runtime.tabStore(containing:),
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let baseSurface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let basePaneID = try XCTUnwrap(baseSurface.controller.focusedPaneId)
    let baseTabID = try XCTUnwrap(baseSurface.controller.selectedTab(inPane: basePaneID)?.id)
    XCTAssertTrue(baseSurface.controller.isInteractive)
    XCTAssertEqual(
      baseSurface.renderRequest(for: baseTabID, in: basePaneID)?.isKeyboardFocused, true)

    XCTAssertEqual(runtime.createWorkspace(name: "Feature"), .created("workspace-1"))
    let featureSurface = try XCTUnwrap(projection.selectedBonsplitSurface())

    XCTAssertEqual(baseSurface.workspaceTabID, "tab-1")
    XCTAssertEqual(featureSurface.workspaceTabID, "tab-2")
    XCTAssertFalse(baseSurface === featureSurface)
    XCTAssertFalse(baseSurface.controller.isInteractive)
    XCTAssertTrue(featureSurface.controller.isInteractive)
    XCTAssertEqual(
      baseSurface.renderRequest(for: baseTabID, in: basePaneID)?.isKeyboardFocused, false)

    XCTAssertEqual(runtime.selectWorkspace(WorkspaceStore.defaultWorkspaceID), .selected("base"))
    let selectedBaseSurface = try XCTUnwrap(projection.selectedBonsplitSurface())

    XCTAssertEqual(selectedBaseSurface.workspaceTabID, "tab-1")
    XCTAssertTrue(selectedBaseSurface.controller.isInteractive)
    XCTAssertFalse(featureSurface.controller.isInteractive)
  }

  func testWorkspaceActionDispatchRefreshesSelectedWorkspaceProjectionAndContext() throws {
    var projection: WorkspaceTabActionContextProjection?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: try StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      postDispatchObserver: makeWorkspaceTabDispatchObserver { projection },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in WorkspaceProjectionTerminalAdapter() },
      workspaceProjectionInvalidationObserver: {
        projection?.refresh()
      },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      tabStoreForTab: runtime.tabStore(containing:),
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      selectedWorkspaceContext: {
        runtime.workspaceStore.selectedWorkspaceActionContext()
      }
    )

    func dispatch(_ request: ActionRequest) -> ActionDispatchResult {
      let result = runtime.actionDispatcher.dispatch(
        request,
        context: projection?.actionContext(focusedWindowID: "window-1")
          ?? runtime.currentActionContext(focusedWindowID: "window-1")
      )
      observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
      return result
    }

    XCTAssertEqual(
      dispatch(ActionRequest(id: "workspace.create", payload: ["name": .string("Feature")])),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.create"))
    )
    XCTAssertEqual(projection?.model.selectedTabID, "tab-2")
    XCTAssertEqual(projection?.actionContext().workspace?.id, "workspace-1")
    XCTAssertEqual(projection?.actionContext().workspace?.index, 2)
    XCTAssertEqual(projection?.actionContext().workspace?.name, "Feature")

    XCTAssertEqual(
      dispatch(
        ActionRequest(
          id: "workspace.rename",
          payload: ["workspace_id": .string("workspace-1"), "name": .string("Renamed")]
        )),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.rename"))
    )
    XCTAssertEqual(projection?.actionContext().workspace?.name, "Renamed")

    XCTAssertEqual(
      dispatch(ActionRequest(id: "workspace.select", payload: ["workspace_id": .string("base")])),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.select"))
    )
    XCTAssertEqual(projection?.model.selectedTabID, "tab-1")
    XCTAssertEqual(projection?.actionContext().workspace?.id, "base")

    XCTAssertEqual(
      dispatch(ActionRequest(id: "workspace.next")),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.next"))
    )
    XCTAssertEqual(projection?.model.selectedTabID, "tab-2")
    XCTAssertEqual(projection?.actionContext().workspace?.id, "workspace-1")

    XCTAssertEqual(
      dispatch(ActionRequest(id: "workspace.previous")),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.previous"))
    )
    XCTAssertEqual(projection?.model.selectedTabID, "tab-1")

    XCTAssertEqual(
      dispatch(
        ActionRequest(id: "workspace.delete", payload: ["workspace_id": .string("workspace-1")])),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.delete"))
    )
    XCTAssertEqual(projection?.model.selectedTabID, "tab-1")
    XCTAssertEqual(projection?.actionContext().workspace?.id, "base")
  }

  func testProjectionDispatchWorkspaceNavigationUsesSelectedWorkspaceContext() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: try StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "One")
    _ = runtime.createWorkspace(name: "Two")
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      selectedWorkspaceContext: {
        WorkspaceActionContext(id: "base", index: 1, name: "base")
      }
    )

    let result = projection.dispatchWorkspaceTabAction(
      ActionRequest(id: "workspace.next"),
      focusedWindowID: "window-1"
    ) { request, context in
      runtime.actionDispatcher.dispatch(request, context: context)
    }

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace.next")))
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "workspace-1")
  }

  func testProviderMutationRefreshesRuntimeAndProjectionActionContext() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: try StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      selectedWorkspaceContext: {
        runtime.workspaceStore.selectedWorkspaceActionContext()
      },
      terminalContextProviders: {
        runtime.terminalContextProviderSnapshot()
      }
    )

    XCTAssertNil(projection.actionContext().keyboardOwnerPane)
    XCTAssertEqual(
      projection.actionContext().selectedPane?.localCWD,
      runtime.workspaceTabStore
        .selectedTab?.paneContents.first?.terminalContext?.requestedCWD)

    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/nvim",
        instanceID: "nvim-1",
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(30).timeIntervalSince1970
      ),
      for: "pane-1"
    )

    XCTAssertNil(runtime.currentActionContext().keyboardOwnerPane)
    XCTAssertEqual(runtime.currentActionContext().selectedPane?.localCWD, "/nvim")
    XCTAssertEqual(projection.actionContext().selectedPane?.localCWD, "/nvim")
    XCTAssertEqual(
      projection.actionContext().selectedPane?.resolvedTerminalContext?.providerGeneration,
      runtime.terminalContextProviderSnapshot().generation
    )
  }

  func testPostDispatchObserverRefreshesProjectionAfterWorkspaceAction() throws {
    var projection: WorkspaceTabActionContextProjection?
    var titlebarRefreshCount = 0
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: try StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      selectedWorkspaceContext: {
        runtime.workspaceStore.selectedWorkspaceActionContext()
      }
    )
    let observer = makeWorkspaceTabDispatchObserver(
      projectionProvider: { projection },
      onProjectionRefresh: {
        titlebarRefreshCount += 1
      }
    )
    let request = ActionRequest(id: "workspace.create", payload: ["name": .string("Feature")])
    let result = runtime.actionDispatcher.dispatch(
      request,
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    observer(request, result)

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace.create")))
    XCTAssertEqual(projection?.model.selectedTabID, "tab-2")
    XCTAssertEqual(projection?.actionContext().workspace?.id, "workspace-1")
    XCTAssertEqual(titlebarRefreshCount, 1)
  }

  func testPostDispatchObserverRefreshesTitlebarAfterWorkspaceTabClose() throws {
    var titlebarRefreshCount = 0
    let observer = makeWorkspaceTabDispatchObserver(
      projectionProvider: { nil },
      onProjectionRefresh: {
        titlebarRefreshCount += 1
      }
    )

    observer(
      ActionRequest(id: "workspace_tab.close"),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close"))
    )
    observer(
      ActionRequest(id: "pane.close"),
      .succeeded(ActionDispatchReceipt(actionID: "pane.close"))
    )

    XCTAssertEqual(titlebarRefreshCount, 1)
  }

  func testBonsplitAppliedLayoutSnapshotInvokesSessionLayoutCallback() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    var layoutChangeCount = 0
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: store,
      onSessionLayoutChanged: { layoutChangeCount += 1 }
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    XCTAssertEqual(surface.reconcile(), .applied("tab-1"))

    XCTAssertEqual(layoutChangeCount, 1)
  }

  func testSurfaceDirectFocusInvokesSessionFocusCallback() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    var focusChangeCount = 0
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: store,
      onSessionFocusChanged: { focusChangeCount += 1 }
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    focusChangeCount = 0
    XCTAssertEqual(surface.performFocus(paneContentID: "pane-1"), .succeeded)

    XCTAssertEqual(focusChangeCount, 1)
  }

  func testSurfaceDirectFocusInvalidatesRuntimeProjection() throws {
    var projectionInvalidationCount = 0
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: try StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceProjectionInvalidationObserver: {
        projectionInvalidationCount += 1
      }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      onSessionFocusTransition: { previouslyFocusedPaneID in
        runtime.recordObservedSessionFocusMutation(
          reason: "pane.focus",
          previouslyFocusedPaneID: previouslyFocusedPaneID
        )
      }
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    projectionInvalidationCount = 0
    XCTAssertEqual(surface.performFocus(paneContentID: "pane-1"), .succeeded)

    XCTAssertEqual(projectionInvalidationCount, 1)
  }

  func testSurfaceDirectCloseInvokesSessionLayoutCallback() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    var layoutChangeCount = 0
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: store,
      onSessionLayoutChanged: { layoutChangeCount += 1 }
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    layoutChangeCount = 0
    let closingPaneID = try XCTUnwrap(surface.controller.allPaneIds.last)
    XCTAssertTrue(surface.splitTabBar(surface.controller, shouldClosePane: closingPaneID))

    XCTAssertEqual(layoutChangeCount, 1)
  }

  func testSurfaceDirectCloseInvalidatesRuntimeProjection() throws {
    var projectionInvalidationCount = 0
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: try StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceProjectionInvalidationObserver: {
        projectionInvalidationCount += 1
      }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      onSessionLayoutChanged: {
        runtime.recordObservedSessionLayoutMutation(reason: "pane.layout.geometry")
      },
      onPaneContentClosed: { paneID in
        runtime.removeTerminalContextProviders(for: paneID)
      }
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    projectionInvalidationCount = 0
    let closingPaneID = try XCTUnwrap(surface.controller.allPaneIds.last)
    XCTAssertTrue(surface.splitTabBar(surface.controller, shouldClosePane: closingPaneID))

    XCTAssertGreaterThanOrEqual(projectionInvalidationCount, 2)
  }

  func testBonsplitSurfaceCreationAppliesCurrentPaneKeyboardOwner() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      RuntimeLaunchBootstrapTests.twoPaneSnapshot(secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: store,
      paneKeyboardOwner: { tabID in tabID == "tab-1" ? "pane-2" : nil }
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let focusedPaneID = try XCTUnwrap(surface.paneID(for: "pane-2"))

    XCTAssertEqual(surface.controller.keyboardFocusedPaneId, focusedPaneID)
  }

  func testBonsplitSurfaceCreationDoesNotInferSelectedPaneAsKeyboardOwner() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let placeholder = store.reservePlaceholderPaneIdentity()
    _ = store.applyBonsplitLayoutSnapshot(
      RuntimeLaunchBootstrapTests.twoPaneSnapshot(secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: store,
      paneKeyboardOwner: { _ in nil }
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    XCTAssertNil(surface.controller.keyboardFocusedPaneId)
  }

  func testBonsplitSurfaceCreationScopesKeyboardOwnerToRequestedTab() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    XCTAssertEqual(store.createTab(), .created("tab-2"))
    XCTAssertEqual(store.selectTab("tab-1"), .selected("tab-1"))
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: store,
      paneKeyboardOwner: { tabID in tabID == "tab-2" ? "pane-2" : nil }
    )

    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    XCTAssertNil(surface.controller.keyboardFocusedPaneId)
  }
}

@MainActor
private final class WorkspaceProjectionTerminalAdapter: TerminalRuntimeAdapter {
  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .running(request.paneContentID)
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
    .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {}

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    TerminalRuntimeDebugSnapshot(paneContentID: paneContentID, state: .running)
  }
}
