import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapGitChangesIdentityTests: XCTestCase {
  func testBonsplitReusesChangesPaneAfterOnlyRestoreHintsChange() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: repo.path
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    await runtime.reconcileGitFocusedRepoRuntime()
    let actionContext = runtime.currentActionContext()

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.open_changes"), context: actionContext),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_changes"))
    )
    let pane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first {
        $0.kind == .changes
      })
    let context = try XCTUnwrap(pane.changesContext)
    var restoredPane = pane
    restoredPane.changesContext = contextWithRestoreHints(context)
    XCTAssertEqual(
      runtime.workspaceTabStore.replacePaneContent(
        pane.id,
        with: restoredPane,
        in: runtime.workspaceTabStore.selectedTabID
      ),
      .replaced(oldPaneContentID: pane.id, newPaneContentID: pane.id)
    )

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.open_changes"), context: actionContext),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_changes"))
    )

    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .changes }.map(\.id),
      [pane.id]
    )
    let surfacePaneID = try XCTUnwrap(surface.paneID(for: pane.id))
    XCTAssertEqual(surface.controller.keyboardFocusedPaneId, surfacePaneID)
  }

  func testBonsplitCreatesDistinctPaneForDifferentStableCapturedContext() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: repo.path
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())
    await runtime.reconcileGitFocusedRepoRuntime()
    let actionContext = runtime.currentActionContext()

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.open_changes"), context: actionContext),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_changes"))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.open_changes", payload: ["path": .string("README.md")]),
        context: actionContext
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_changes"))
    )

    let changesPanes =
      runtime.workspaceTabStore.selectedTab?.paneContents.filter {
        $0.kind == .changes
      } ?? []
    XCTAssertEqual(changesPanes.count, 2)
    XCTAssertEqual(Set(changesPanes.compactMap { $0.changesContext?.selectedFile }), ["README.md"])
    XCTAssertEqual(changesPanes.filter { $0.changesContext?.selectedFile == nil }.count, 1)
  }

  private func contextWithRestoreHints(_ context: ChangesPaneContext) -> ChangesPaneContext {
    ChangesPaneContext(
      repoRoot: context.repoRoot,
      repositoryID: context.repositoryID,
      sourceWorkspaceID: context.sourceWorkspaceID,
      sourceWorkspaceTabID: context.sourceWorkspaceTabID,
      sourcePaneContentID: context.sourcePaneContentID,
      openedFromPanelMode: context.openedFromPanelMode,
      selectedFile: context.selectedFile,
      diffMode: context.diffMode,
      displayMode: context.displayMode,
      rendererRestoreState: ChangesPaneRendererRestoreState(values: ["focused_file": "file-1"])
    )
  }
}
