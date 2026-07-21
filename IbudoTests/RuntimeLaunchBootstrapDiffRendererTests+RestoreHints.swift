import IbudoCore
import IbudoDiffRuntime
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapDiffRendererTests {
  func testCoordinatorCommitsValidatedLiveHintsWithoutRequestingAnotherDocument() async throws {
    let document = Self.documentWithAnchors()
    let provider = DiffRendererFixtureProvider(document: document)
    let sessionFactory = DiffRendererFixtureSessionFactory()
    let workspaceStore = WorkspaceStore()
    let tab = try XCTUnwrap(workspaceStore.selectedTabStore.selectedTab)
    let originalPane = try XCTUnwrap(tab.paneContents.first)
    let retainedRail = try ChangesPaneFileRailState(
      isVisible: false, filterText: "retained filter")
    let request = Self.renderRequest(
      paneID: originalPane.id,
      context: ChangesPaneContext(
        repoRoot: "/workspace/repo",
        sourceWorkspaceID: "workspace-1",
        sourceWorkspaceTabID: "tab-1",
        sourcePaneContentID: "terminal-1",
        fileRailState: retainedRail))
    XCTAssertEqual(
      workspaceStore.selectedTabStore.replacePaneContent(
        originalPane.id, with: request.paneContent, in: tab.id),
      .replaced(oldPaneContentID: originalPane.id, newPaneContentID: originalPane.id)
    )
    let currentTab = try XCTUnwrap(workspaceStore.selectedTabStore.selectedTab)
    let surface = BonsplitWorkspaceTabSurface(
      workspaceTabID: currentTab.id,
      layoutState: currentTab.layoutState,
      paneContents: currentTab.paneContents,
      reservePane: { _ in fatalError("Unexpected pane reservation") },
      applySnapshot: { _, _ in .applied(currentTab.id) })
    let registry = BonsplitWorkspaceTabSurfaceRegistry()
    registry.register(surface, for: currentTab.id)
    let runtimeStore = DiffRendererRuntimeStore { paneID in
      DiffRendererRuntimeHandle(
        paneID: paneID, sessionFactory: sessionFactory, documentProvider: provider)
    }
    let coordinator = DiffRuntimeCoordinator(
      workspaceStore: workspaceStore,
      runtimeStore: runtimeStore,
      documentProviderFactory: { _ in provider },
      bonsplitWorkspaceTabSurfaceRegistry: registry)
    let render = coordinator.paneContentRenderer(claimPaneFocus: { _ in true })
    _ = render(request)
    while coordinator.state(for: originalPane.id) != .ready { await Task.yield() }
    sessionFactory.session.latestRestoreHints = DiffRestoreHints(
      focusedTarget: DiffFocusedTargetAnchor(
        fileID: "file-1", hunkID: "hunk-1", lineID: "line-1"),
      selection: DiffSelectionAnchor(
        start: DiffLineAnchor(fileID: "file-1", lineID: "line-1", side: .old, offset: 1),
        end: DiffLineAnchor(fileID: "file-1", lineID: "line-2", side: .new, offset: 2)))

    await coordinator.commitRestoreHints()

    let persistedPane = try XCTUnwrap(
      workspaceStore.selectedTabStore.selectedTab?.paneContents.first)
    XCTAssertEqual(
      persistedPane.changesContext?.rendererRestoreState.values["focused_file"], "file-1")
    XCTAssertEqual(
      persistedPane.changesContext?.rendererRestoreState.values["selection_end_offset"], "2")
    XCTAssertEqual(persistedPane.changesContext?.fileRailState, retainedRail)
    let paneID = try XCTUnwrap(surface.paneID(for: originalPane.id))
    let tabID = try XCTUnwrap(surface.tabID(for: originalPane.id))
    XCTAssertEqual(
      surface.renderRequest(for: tabID, in: paneID)?.paneContent.changesContext?
        .rendererRestoreState.values["focused_file"],
      "file-1")
    let requestCount = await provider.requestCount
    XCTAssertEqual(requestCount, 1)
  }
}
