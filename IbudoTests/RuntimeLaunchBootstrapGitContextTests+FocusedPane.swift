import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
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

  func testSupersededSameRepositoryAdoptionDoesNotOverwriteTheFocusThatReturned() async throws {
    let (runtime, repo, other, resolver) = try await makeGatedRepositoryRuntime()
    defer { cleanUp(repo, other) }
    let model = try focusedGitModel(in: runtime)
    let terminalID = try resolvedContext(in: runtime).sourcePaneContentID

    // The diff of the repository root is still being resolved when focus goes back to the terminal.
    await resolver.holdNext()
    dispatch("git.open_diff_pane", in: runtime)
    let adoption = Task { await runtime.reconcileGitFocusedRepoRuntime() }
    try await resolver.waitUntilHeld()
    try refocusLastTerminal(in: runtime)
    let back = Task { await runtime.reconcileGitFocusedRepoRuntime() }
    await back.value
    await resolver.release()
    await adoption.value

    XCTAssertEqual(try resolvedContext(in: runtime).sourcePaneContentID, terminalID)
    XCTAssertEqual(model.target?.sourcePaneContentID, terminalID)
    XCTAssertEqual(runtime.currentActionContext().repo?.sourcePaneContentID, terminalID)
  }

  func testSupersededSameRepositoryAdoptionDoesNotOverwriteAnotherRepository() async throws {
    let (runtime, repo, other, resolver) = try await makeGatedRepositoryRuntime()
    defer { cleanUp(repo, other) }
    let model = try focusedGitModel(in: runtime)
    let terminalID = try resolvedContext(in: runtime).sourcePaneContentID

    await resolver.holdNext()
    dispatch("git.open_diff_pane", in: runtime)
    let adoption = Task { await runtime.reconcileGitFocusedRepoRuntime() }
    try await resolver.waitUntilHeld()
    // The terminal moves to another repository while the diff is still being resolved.
    runtime.recordNvimTerminalContextProvider(
      localProvider(workingDirectory: other.path), for: terminalID)
    try refocusLastTerminal(in: runtime)
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(try resolvedContext(in: runtime).repoRoot, canonicalPath(other))
    await resolver.release()
    await adoption.value

    XCTAssertEqual(try resolvedContext(in: runtime).repoRoot, canonicalPath(other))
    XCTAssertEqual(model.target?.sourcePaneContentID, terminalID)
    XCTAssertEqual(runtime.currentActionContext().repo?.sourcePaneContentID, terminalID)
  }

  func testSameRepositoryAdoptionIsDroppedWhenThePanelWasEmptiedUnderneathIt() async throws {
    let (runtime, repo, other, resolver) = try await makeGatedRepositoryRuntime()
    defer { cleanUp(repo, other) }
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap)
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    func focus(_ paneID: PaneContentID) {
      dispatch(
        "pane.focus",
        payload: [
          "workspace_tab_id": .string(runtime.workspaceTabStore.selectedTabID.rawValue),
          "pane_id": .string(paneID.rawValue),
        ], in: runtime)
    }

    await resolver.holdNext()
    dispatch("git.open_diff_pane", in: runtime)
    let diffID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .diff }?.id)
    let adoption = Task { await runtime.reconcileGitFocusedRepoRuntime() }
    try await resolver.waitUntilHeld()
    // A pane without a folder empties the panel while the diff's folder is still being resolved.
    focus(try appendNonTerminalPane(.browser, to: surface, in: runtime))
    await runtime.reconcileGitFocusedRepoRuntime()
    guard case .unavailable = try focusedGitModel(in: runtime).state else {
      return XCTFail("Expected the pane without a folder to empty the panel")
    }
    await resolver.release()
    await adoption.value

    focus(diffID)
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertEqual(try resolvedContext(in: runtime).sourcePaneContentID, diffID)
  }

  func testGitDiffCommentFromADiffSourcePaneStillReopens() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    await runtime.reconcileGitFocusedRepoRuntime()
    dispatch("git.open_diff_pane", in: runtime)
    await runtime.reconcileGitFocusedRepoRuntime()
    let diffID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .diff }?.id)
    let context = try resolvedContext(in: runtime)
    XCTAssertEqual(context.sourcePaneContentID, diffID)

    let comment = try gitDiffComment(context: context)
    XCTAssertEqual(comment.diffProvenance?.diffContext?.sourcePaneContentID, diffID)
    XCTAssertTrue(
      runtime.composerCommentSourceIsAvailable(comment, tabID: runtime.workspaceTabStore.selectedTabID))
  }

  func makeGatedRepositoryRuntime() async throws
    -> (IbudoRuntime, URL, URL, GatedGitFocusedResolver)
  {
    let repo = try makeGitRepository()
    let other = try makeGitRepository()
    let subfolder = repo.appendingPathComponent("src", isDirectory: true)
    try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
    let resolver = GatedGitFocusedResolver(roots: [
      repo.path: canonicalPath(repo), other.path: canonicalPath(other),
    ])
    let runtime = try makeRuntime(
      defaultTerminalCWD: subfolder.path,
      gitFocusedRepoResolver: { path, requestID in
        await resolver.resolve(path: path, requestID: requestID)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    return (runtime, repo, other, resolver)
  }

  func cleanUp(_ urls: URL...) {
    for url in urls { try? FileManager.default.removeItem(at: url) }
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

/// Resolves any folder of the given repositories; the next call can be held until released.
actor GatedGitFocusedResolver {
  private let roots: [String: String]
  private var holdsNext = false
  private var held: CheckedContinuation<Void, Never>?

  init(roots: [String: String]) { self.roots = roots }

  func resolve(path: String, requestID: GitRequestID) async -> GitRepositoryResolution {
    if holdsNext {
      holdsNext = false
      await withCheckedContinuation { held = $0 }
    }
    let root = roots.first { path == $0.key || path.hasPrefix($0.key + "/") }?.value ?? path
    return .resolved(root: root, originalPath: path, pathKind: .directory)
  }

  func holdNext() { holdsNext = true }

  func waitUntilHeld(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("resolver to be held", file: file, line: line) { held != nil }
  }

  func release() {
    held?.resume()
    held = nil
  }
}

func gitDiffComment(context: GitFocusedRepoContext) throws -> ComposerSourceComment {
  let anchor = DiffSelectionAnchor(
    start: .init(fileID: "a.txt", lineID: "l1", side: .new, offset: 0),
    end: .init(fileID: "a.txt", lineID: "l1", side: .new, offset: 4))
  let diffContext = DiffPaneContext(
    repoRoot: context.repoRoot, repositoryID: context.repositoryID,
    sourceWorkspaceID: context.workspaceID, sourceWorkspaceTabID: context.workspaceTabID,
    sourcePaneContentID: context.sourcePaneContentID, selectedFile: "a.txt",
    capturedSource: .uncommitted)
  return try ComposerSourceComment(
    id: ComposerSourceCommentID(UUID().uuidString),
    location: .ownerFile(
      LocalFileLocation(path: context.repoRoot + "/a.txt", rootPath: context.repoRoot)),
    lineRange: .init(startLine: 1, endLine: 1), selectedText: "line", commentText: "Review",
    diffSide: .new,
    diffProvenance: ComposerDiffProvenance(
      sourceKey: "git-sidebar", anchor: anchor, selectedTextDigest: "digest",
      diffContext: diffContext))
}
