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
  func testRuntimeRefreshesWorkspaceTabProjectionAfterTerminalTitleMetadata() throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    var projection: WorkspaceTabActionContextProjection?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: try StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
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

    runtime.terminalMetadataCoordinator.applyServerMetadata(.init(terminal: ["pane-1": .init(title: "vim")]))

    XCTAssertEqual(projection?.model.tabs.first?.title, "vim", "The window follows its focused pane")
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

  func testControlSocketSidebarTogglesReachTheObservableProjection() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: try StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore })
    let observe = makeWorkspaceTabDispatchObserver(projectionProvider: { projection })
    func toggle(_ id: ActionID) {
      let request = ActionRequest(id: id)
      let result = RuntimeLaunchBootstrap.dispatchWithTrace(
        request, context: runtime.currentActionContext(focusedWindowID: "window-1"),
        runtime: runtime.commandRoutingRuntime, source: "test")
      observe(request, result)
    }
    XCTAssertEqual(projection.selectedSidebarPresentation?.isVisible, false)

    toggle("workspace_tab.toggle_git_sidebar")
    XCTAssertEqual(
      projection.selectedSidebarPresentation, .init(activeMode: .git, isVisible: true))

    toggle("workspace_tab.toggle_files_sidebar")
    XCTAssertEqual(
      projection.selectedSidebarPresentation, .init(activeMode: .files, isVisible: true))
    toggle("workspace_tab.toggle_files_sidebar")
    XCTAssertEqual(
      projection.selectedSidebarPresentation, .init(activeMode: .files, isVisible: false))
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

    // The server's batch adds the workspace; selecting it goes through the runtime.
    XCTAssertEqual(runtime.workspaceStore.createWorkspace(name: "Feature"), .created("workspace-1"))
    runtime.workspaceStore.selectWorkspace(WorkspaceStore.defaultWorkspaceID)
    XCTAssertEqual(runtime.selectWorkspace("workspace-1"), .selected("workspace-1"))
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

  func testWorkspaceActionDispatchRefreshesSelectedWorkspaceProjectionAndContext() async throws {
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

    func dispatch(_ request: ActionRequest) async throws -> ActionDispatchResult {
      let result = try await runtime.dispatchThroughServer(
        request,
        context: projection?.actionContext(focusedWindowID: "window-1")
          ?? runtime.currentActionContext(focusedWindowID: "window-1")
      )
      observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
      return result
    }

    assertSucceeded(
      try await dispatch(ActionRequest(id: "workspace.create", payload: ["name": .string("Feature")])))
    XCTAssertEqual(projection?.model.selectedTabID, "tab-2")
    XCTAssertEqual(projection?.actionContext().workspace?.id, "workspace-1")
    XCTAssertEqual(projection?.actionContext().workspace?.index, 2)
    XCTAssertEqual(projection?.actionContext().workspace?.name, "Feature")

    let selected = try await dispatch(
      ActionRequest(id: "workspace.select", payload: ["workspace_id": .string("base")]))
    XCTAssertEqual(selected, .succeeded(ActionDispatchReceipt(actionID: "workspace.select")))
    XCTAssertEqual(projection?.model.selectedTabID, "tab-1")
    XCTAssertEqual(projection?.actionContext().workspace?.id, "base")

    let next = try await dispatch(ActionRequest(id: "workspace.next"))
    XCTAssertEqual(next, .succeeded(ActionDispatchReceipt(actionID: "workspace.next")))
    XCTAssertEqual(projection?.model.selectedTabID, "tab-2")
    XCTAssertEqual(projection?.actionContext().workspace?.id, "workspace-1")

    let previous = try await dispatch(ActionRequest(id: "workspace.previous"))
    XCTAssertEqual(previous, .succeeded(ActionDispatchReceipt(actionID: "workspace.previous")))
    XCTAssertEqual(projection?.model.selectedTabID, "tab-1")

    assertSucceeded(
      try await dispatch(
        ActionRequest(id: "workspace.delete", payload: ["workspace_id": .string("workspace-1")])))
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
    _ = runtime.workspaceStore.createWorkspace(name: "One")
    _ = runtime.workspaceStore.createWorkspace(name: "Two")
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

    XCTAssertNotNil(store.splitTestPane(from: "pane-1", surface: surface))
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
          previouslyFocusedPaneID: previouslyFocusedPaneID)
      }
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    XCTAssertNotNil(runtime.workspaceTabStore.splitTestPane(from: "pane-1", surface: surface))
    projectionInvalidationCount = 0
    XCTAssertEqual(surface.performFocus(paneContentID: "pane-1"), .succeeded)

    XCTAssertEqual(projectionInvalidationCount, 1)
  }

  func testBonsplitSurfaceCreationAppliesCurrentPaneKeyboardOwner() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    guard case .created(let secondPaneID) = store.createLocalTerminalPane() else {
      return XCTFail("Expected second pane")
    }
    _ = store.applyBonsplitLayoutSnapshot(
      RuntimeLaunchBootstrapTests.twoPaneSnapshot(secondPaneID: secondPaneID)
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
    guard case .created(let secondPaneID) = store.createLocalTerminalPane() else {
      return XCTFail("Expected second pane")
    }
    _ = store.applyBonsplitLayoutSnapshot(
      RuntimeLaunchBootstrapTests.twoPaneSnapshot(secondPaneID: secondPaneID)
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
private final class WorkspaceProjectionTerminalAdapter: TerminalRuntimeAdapter,
  TerminalClosePreflightingAdapter
{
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

  func preflightClose(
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
