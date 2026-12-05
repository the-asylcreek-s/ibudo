import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testFocusingADiffOfTheSameFolderKeepsTheGitTarget() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(
      workspaceTabIDGenerator: .deterministic(prefix: "tab"), defaultTerminalCWD: repo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let terminal = try resolvedContext(in: runtime)

    dispatch("git.open_diff_pane", in: runtime)
    let diffID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .diff }?.id)
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(runtime.currentActionContext().selectedPane?.id, diffID)

    let onDiff = try resolvedContext(in: runtime)
    XCTAssertEqual(onDiff.sourcePaneContentID, diffID)
    XCTAssertEqual(onDiff.requestID, terminal.requestID)
    XCTAssertEqual(onDiff.contextGeneration, terminal.contextGeneration)
    XCTAssertEqual(runtime.currentActionContext().repo?.sourcePaneContentID, diffID)

    try refocusLastTerminal(in: runtime)
    await runtime.reconcileGitFocusedRepoRuntime()
    let back = try resolvedContext(in: runtime)
    XCTAssertEqual(back.sourcePaneContentID, terminal.sourcePaneContentID)
    XCTAssertEqual(back.requestID, terminal.requestID)
    XCTAssertEqual(back.contextGeneration, terminal.contextGeneration)
    XCTAssertEqual(
      runtime.currentActionContext().repo?.sourcePaneContentID, terminal.sourcePaneContentID)
  }

  func testRefreshInFlightSurvivesFocusMovingToADiffOfTheSameFolder() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let harness = RuntimeGitRefreshHarness()
    let runtime = try makeCoordinatedRuntime(repositoryURL: repo, harness: harness)
    await runtime.reconcileGitFocusedRepoRuntime()
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    let ready = await harness.waitForAcquisitionCount(2)
    XCTAssertTrue(ready)
    let model = try focusedGitModel(in: runtime)
    let before = try resolvedContext(in: runtime)
    let branchBefore = before.snapshot?.branch.currentName
    let count = await harness.acquisitionCount()

    await harness.holdNextAcquisition()
    dispatch("git.refresh", in: runtime)
    let started = await harness.waitForAcquisitionCount(count + 1)
    XCTAssertTrue(started)
    XCTAssertFalse(model.activeRefreshSlices.isEmpty)

    dispatch("git.open_diff_pane", in: runtime)
    // Reconciling waits for the held refresh, so it runs beside the release below.
    let reconcile = Task { await runtime.reconcileGitFocusedRepoRuntime() }
    let diffID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .diff }?.id)
    let retargeted = await waitUntilGitContext {
      (try? resolvedContext(in: runtime).sourcePaneContentID) == diffID
    }
    XCTAssertTrue(retargeted)
    XCTAssertEqual(try resolvedContext(in: runtime).contextGeneration, before.contextGeneration)

    let held = GitRepositorySnapshot(
      repositoryID: before.repositoryID, displayName: "project",
      branch: GitBranchSnapshot(currentName: "held-result"),
      availability: GitRepositoryAvailability(state: .available))
    await harness.setSnapshot(held)
    await harness.releaseHeldAcquisition()
    await reconcile.value
    let settled = await waitUntilGitContext {
      model.activeRefreshSlices.isEmpty
        && (try? resolvedContext(in: runtime).snapshot?.branch.currentName) == "held-result"
    }
    XCTAssertTrue(settled, "The refresh started on the terminal must still publish and clear")
    XCTAssertNotEqual(branchBefore, "held-result")
    let total = await harness.acquisitionCount()
    XCTAssertEqual(total, count + 1, "The held result is published, not requested again")
  }

  func testFocusMovingBetweenPanesOfOneRepositoryKeepsTheGitTarget() async throws {
    let repo = try makeGitRepository()
    let other = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: repo)
      try? FileManager.default.removeItem(at: other)
    }
    let subfolder = repo.appendingPathComponent("src", isDirectory: true)
    try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
    let runtime = try makeRuntime(defaultTerminalCWD: subfolder.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    let model = try focusedGitModel(in: runtime)
    let terminal = try resolvedContext(in: runtime)
    XCTAssertEqual(terminal.repoRoot, canonicalPath(repo))
    let terminalID = terminal.sourcePaneContentID

    dispatch("git.open_diff_pane", in: runtime)
    let diffID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .diff }?.id)
    await runtime.reconcileGitFocusedRepoRuntime()
    // The diff shows the repository root, a different folder than the terminal's.
    XCTAssertNotEqual(model.target?.localCWD, subfolder.path)
    let onDiff = try resolvedContext(in: runtime)
    XCTAssertEqual(onDiff.sourcePaneContentID, diffID)
    XCTAssertEqual(onDiff.requestID, terminal.requestID)
    XCTAssertEqual(onDiff.contextGeneration, terminal.contextGeneration)
    XCTAssertEqual(
      GitSidebarDiffRevision(onDiff).presentation, GitSidebarDiffRevision(terminal).presentation)
    XCTAssertFalse(model.isRetargeting)
    // Actions on the diff pane still see the repository.
    XCTAssertEqual(runtime.currentActionContext().repo?.sourcePaneContentID, diffID)

    try refocusLastTerminal(in: runtime)
    await runtime.reconcileGitFocusedRepoRuntime()
    let back = try resolvedContext(in: runtime)
    XCTAssertEqual(back.sourcePaneContentID, terminalID)
    XCTAssertEqual(back.contextGeneration, terminal.contextGeneration)
    XCTAssertEqual(runtime.currentActionContext().repo?.sourcePaneContentID, terminalID)

    // Another repository is a real retarget.
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: other.path), for: terminalID)
    await runtime.reconcileGitFocusedRepoRuntime()
    let moved = try resolvedContext(in: runtime)
    XCTAssertEqual(moved.repoRoot, canonicalPath(other))
    XCTAssertGreaterThan(moved.contextGeneration, terminal.contextGeneration)
  }

  func testPaneWithoutAFolderEmptiesGitInsteadOfBorrowingTheLastTerminal() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let resolver = RecordingGitFocusedResolver()
    let runtime = try makeRuntime(
      workspaceTabIDGenerator: WorkspaceTabIDGenerator.deterministic(prefix: "tab"),
      defaultTerminalCWD: repo.path,
      gitFocusedRepoResolver: { path, requestID in
        await resolver.resolve(path: path, requestID: requestID)
      }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(try resolvedContext(in: runtime).repoRoot, canonicalPath(repo))

    func focus(_ paneID: PaneContentID) {
      dispatch(
        "pane.focus",
        payload: ["workspace_tab_id": .string("tab-1"), "pane_id": .string(paneID.rawValue)],
        in: runtime)
    }
    for kind in [PaneKind.browser, .capturedPanel] {
      focus(try appendNonTerminalPane(kind, to: surface, in: runtime))
      await runtime.reconcileGitFocusedRepoRuntime()
      let state = runtime.gitFocusedRepoRuntimeStore.model(for: "tab-1")?.state
      guard case .unavailable(let unavailable) = state else {
        return XCTFail("Expected \(kind) to empty the Git panel, got \(String(describing: state))")
      }
      XCTAssertEqual(unavailable.reason, .noFolder)
      XCTAssertNil(runtime.currentActionContext().repo)
    }
    // A pane without a folder empties the panel without asking anything about the last terminal.
    let emptiedPaths = await resolver.paths()
    XCTAssertEqual(emptiedPaths, [repo.path])

    focus("pane-1")
    _ = runtime.workspaceTabStore.showSidebarMode(PanelModeID.snippets, for: "tab-1")
    await runtime.reconcileGitFocusedRepoRuntime()

    XCTAssertEqual(try resolvedContext(in: runtime).repoRoot, canonicalPath(repo))
  }
}
