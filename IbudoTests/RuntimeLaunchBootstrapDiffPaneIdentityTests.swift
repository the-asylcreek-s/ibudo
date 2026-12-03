import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapDiffPaneIdentityTests: XCTestCase {
  func testBonsplitReusesDiffPaneAfterOnlyRestoreHintsChange() async throws {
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
        ActionRequest(id: "git.open_diff_pane"), context: actionContext),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_diff_pane"))
    )
    let pane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first {
        $0.kind == .diff
      })
    let context = try XCTUnwrap(pane.diffContext)
    var restoredPane = pane
    restoredPane.diffContext = contextWithRestoreHints(context)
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
        ActionRequest(id: "git.open_diff_pane"), context: actionContext),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_diff_pane"))
    )

    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .diff }.map(\.id),
      [pane.id]
    )
    let surfacePaneID = try XCTUnwrap(surface.paneID(for: pane.id))
    let surfaceTabID = try XCTUnwrap(surface.tabID(for: pane.id))
    XCTAssertEqual(surface.controller.selectedTab(inPane: surfacePaneID)?.id, surfaceTabID)
    XCTAssertNil(surface.controller.keyboardFocusedPaneId)
  }

  func testBonsplitReusesDiffPaneForFileTargetAndPreservesSelectionWithoutTarget() async throws {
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
        ActionRequest(id: "git.open_diff_pane"), context: actionContext),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_diff_pane"))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.open_diff_pane", payload: ["path": .string("README.md")]),
        context: actionContext
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_diff_pane"))
    )

    let diffPanes =
      runtime.workspaceTabStore.selectedTab?.paneContents.filter {
        $0.kind == .diff
      } ?? []
    XCTAssertEqual(diffPanes.count, 1)
    XCTAssertEqual(diffPanes.first?.diffContext?.selectedFile, "README.md")
    let pane = try XCTUnwrap(diffPanes.first)
    let surfacePaneID = try XCTUnwrap(surface.paneID(for: pane.id))
    let surfaceTabID = try XCTUnwrap(surface.tabID(for: pane.id))
    XCTAssertEqual(
      surface.renderRequest(for: surfaceTabID, in: surfacePaneID)?.paneContent.diffContext?
        .selectedFile,
      "README.md"
    )

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.open_diff_pane"), context: actionContext),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_diff_pane"))
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .diff }?
        .diffContext?.selectedFile,
      "README.md"
    )
  }

  func testBonsplitDuplicateDiffPanesPreferFocusedThenMostRecent() async throws {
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
        ActionRequest(id: "git.open_diff_pane"), context: actionContext),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_diff_pane"))
    )
    let first = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .diff })
    let duplicate = try XCTUnwrap(
      runtime.workspaceTabStore.reserveDiffPaneContent(
        context: try XCTUnwrap(first.diffContext)))
    XCTAssertEqual(surface.performAppendPaneContent(duplicate), .succeeded)

    XCTAssertEqual(surface.performFocus(paneContentID: first.id), .succeeded)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.open_diff_pane", payload: ["path": .string("Focused.swift")]),
        context: actionContext
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_diff_pane"))
    )
    XCTAssertEqual(diffSelectedFile(first.id, runtime: runtime), "Focused.swift")
    XCTAssertNil(diffSelectedFile(duplicate.id, runtime: runtime))

    XCTAssertEqual(surface.performFocus(paneContentID: duplicate.id), .succeeded)
    let terminalID = try XCTUnwrap(actionContext.lastTerminalLikePane?.id)
    XCTAssertEqual(surface.performFocus(paneContentID: terminalID), .succeeded)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "git.open_diff_pane", payload: ["path": .string("Recent.swift")]),
        context: actionContext
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_diff_pane"))
    )
    XCTAssertEqual(diffSelectedFile(first.id, runtime: runtime), "Focused.swift")
    XCTAssertEqual(diffSelectedFile(duplicate.id, runtime: runtime), "Recent.swift")

    let duplicatePaneID = try XCTUnwrap(surface.paneID(for: duplicate.id))
    let duplicateTabID = try XCTUnwrap(surface.tabID(for: duplicate.id))
    XCTAssertEqual(
      surface.renderRequest(for: duplicateTabID, in: duplicatePaneID)?.paneContent.diffContext?
        .selectedFile,
      "Recent.swift"
    )
  }

  private func diffSelectedFile(
    _ paneID: PaneContentID,
    runtime: IbudoRuntime
  ) -> String? {
    runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == paneID }?
      .diffContext?.selectedFile
  }

  private func contextWithRestoreHints(_ context: DiffPaneContext) -> DiffPaneContext {
    DiffPaneContext(
      repoRoot: context.repoRoot,
      repositoryID: context.repositoryID,
      sourceWorkspaceID: context.sourceWorkspaceID,
      sourceWorkspaceTabID: context.sourceWorkspaceTabID,
      sourcePaneContentID: context.sourcePaneContentID,
      openedFromPanelMode: context.openedFromPanelMode,
      selectedFile: context.selectedFile,
      displayMode: context.displayMode,
      rendererRestoreState: DiffPaneRendererRestoreState(values: ["focused_file": "file-1"])
    )
  }
}
