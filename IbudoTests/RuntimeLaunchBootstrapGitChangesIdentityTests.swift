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
    let surfaceTabID = try XCTUnwrap(surface.tabID(for: pane.id))
    XCTAssertEqual(surface.controller.selectedTab(inPane: surfacePaneID)?.id, surfaceTabID)
    XCTAssertNil(surface.controller.keyboardFocusedPaneId)
  }

  func testBonsplitReusesChangesPaneForFileTargetAndPreservesSelectionWithoutTarget() async throws {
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
    XCTAssertEqual(changesPanes.count, 1)
    XCTAssertEqual(changesPanes.first?.changesContext?.selectedFile, "README.md")
    let pane = try XCTUnwrap(changesPanes.first)
    let surfacePaneID = try XCTUnwrap(surface.paneID(for: pane.id))
    let surfaceTabID = try XCTUnwrap(surface.tabID(for: pane.id))
    XCTAssertEqual(
      surface.renderRequest(for: surfaceTabID, in: surfacePaneID)?.paneContent.changesContext?
        .selectedFile,
      "README.md"
    )

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.open_changes"), context: actionContext),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_changes"))
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .changes }?
        .changesContext?.selectedFile,
      "README.md"
    )
  }

  func testBonsplitDuplicateChangesPanesPreferFocusedThenMostRecent() async throws {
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
    let first = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .changes })
    let duplicate = try XCTUnwrap(
      runtime.workspaceTabStore.reserveChangesPaneContent(
        context: try XCTUnwrap(first.changesContext)))
    XCTAssertEqual(surface.performAppendPaneContent(duplicate), .succeeded)

    XCTAssertEqual(surface.performFocus(paneContentID: first.id), .succeeded)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.open_changes", payload: ["path": .string("Focused.swift")]),
        context: actionContext
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_changes"))
    )
    XCTAssertEqual(changesSelectedFile(first.id, runtime: runtime), "Focused.swift")
    XCTAssertNil(changesSelectedFile(duplicate.id, runtime: runtime))

    XCTAssertEqual(surface.performFocus(paneContentID: duplicate.id), .succeeded)
    let terminalID = try XCTUnwrap(actionContext.lastTerminalLikePane?.id)
    XCTAssertEqual(surface.performFocus(paneContentID: terminalID), .succeeded)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.open_changes", payload: ["path": .string("Recent.swift")]),
        context: actionContext
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_changes"))
    )
    XCTAssertEqual(changesSelectedFile(first.id, runtime: runtime), "Focused.swift")
    XCTAssertEqual(changesSelectedFile(duplicate.id, runtime: runtime), "Recent.swift")

    let duplicatePaneID = try XCTUnwrap(surface.paneID(for: duplicate.id))
    let duplicateTabID = try XCTUnwrap(surface.tabID(for: duplicate.id))
    XCTAssertEqual(
      surface.renderRequest(for: duplicateTabID, in: duplicatePaneID)?.paneContent.changesContext?
        .selectedFile,
      "Recent.swift"
    )
  }

  private func changesSelectedFile(
    _ paneID: PaneContentID,
    runtime: IbudoRuntime
  ) -> String? {
    runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == paneID }?
      .changesContext?.selectedFile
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
