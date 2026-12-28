import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoServices

/// The diff scope menu's runtime state: the pane's Commits list and the sidebar's per-tab scope.
@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testDiffPaneScopeMenuReadsItsOwnRefreshesWithTheSidebarClosed() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeCoordinatedRuntime(repositoryURL: repo, harness: scopeHarness(repo))
    let paneID = try await openDiffPane(in: runtime, source: .uncommitted)

    let scope = try XCTUnwrap(runtime.diffRuntimeCoordinator.nativeDiffScope(paneID: paneID.rawValue))
    let loaded = await waitUntilGitContext { !scope.commits().commits.isEmpty }
    XCTAssertTrue(loaded)
    XCTAssertEqual(scope.commits().commits.map(\.subject), ["First"])
    XCTAssertEqual(scope.uncommittedCount(), 1)
  }

  func testRestoredCommitPaneListsCommitsWithTheSidebarClosed() async throws {
    let repo = try makeCommittedRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeCoordinatedRuntime(repositoryURL: repo, harness: RuntimeGitRefreshHarness())
    let paneID = try await openDiffPane(
      in: runtime, source: .commit(objectID: try GitObjectID(String(repeating: "a", count: 40))))

    let scope = try XCTUnwrap(runtime.diffRuntimeCoordinator.nativeDiffScope(paneID: paneID.rawValue))
    let loaded = await waitUntilGitContext { !scope.commits().commits.isEmpty }
    XCTAssertTrue(loaded)
    XCTAssertEqual(scope.commits().commits.map(\.subject), ["First"])
    XCTAssertNil(scope.uncommittedCount(), "A commit pane does not read the working tree for the count")
  }

  func testCommitPaneHistoryFailureShowsUnavailableUntilManualRefresh() async throws {
    let repo = try makeCommittedRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let head = repo.appendingPathComponent(".git/HEAD")
    let validHead = try String(contentsOf: head, encoding: .utf8)
    let runtime = try makeCoordinatedRuntime(repositoryURL: repo, harness: RuntimeGitRefreshHarness())
    let paneID = try await openDiffPane(
      in: runtime, source: .commit(objectID: try GitObjectID(String(repeating: "a", count: 40))),
      beforeRender: { try? "not a ref\n".write(to: head, atomically: true, encoding: .utf8) })

    let scope = try XCTUnwrap(runtime.diffRuntimeCoordinator.nativeDiffScope(paneID: paneID.rawValue))
    let failed = await waitUntilGitContext { scope.commits() == .unavailable }
    XCTAssertTrue(failed)
    XCTAssertEqual(scope.commits().statusTitle, "Commits unavailable")

    // Re-rendering does not retry; the history stays failed instead of going back to Loading.
    try validHead.write(to: head, atomically: true, encoding: .utf8)
    _ = try await renderVisibleDiffPane(in: runtime)
    XCTAssertEqual(scope.commits(), .unavailable)

    runtime.diffRuntimeCoordinator.refreshDiffPane(for: paneID)
    let recovered = await waitUntilGitContext { scope.commits().commits.map(\.subject) == ["First"] }
    XCTAssertTrue(recovered)
  }

  func testSidebarDiffScopeBelongsToTheTabsRepository() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeCoordinatedRuntime(repositoryURL: repo, harness: RuntimeGitRefreshHarness())
    await runtime.reconcileGitFocusedRepoRuntime()
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_git_sidebar"), context: runtime.currentActionContext())
    let tabID = runtime.workspaceTabStore.selectedTabID
    let store = runtime.gitFocusedRepoRuntimeStore
    let resolved = await waitUntilGitContext { store.model(for: tabID)?.state.resolvedContext != nil }
    XCTAssertTrue(resolved)
    let commit = CapturedDiffSource.commit(objectID: try GitObjectID(String(repeating: "b", count: 40)))

    store.selectSidebarDiffScope(commit, context: runtime.currentActionContext())
    XCTAssertEqual(store.sidebarDiffScope(for: tabID), commit)
    store.selectSidebarDiffScope(.stash(ref: "stash@{0}", objectID: try GitObjectID(String(repeating: "c", count: 40))),
      context: runtime.currentActionContext())
    XCTAssertEqual(store.sidebarDiffScope(for: tabID), commit, "Stashes are not a sidebar scope")
    store.selectSidebarDiffScope(.uncommitted, context: runtime.currentActionContext())
    XCTAssertEqual(store.sidebarDiffScope(for: tabID), .uncommitted)

    // Losing the repository for a moment keeps its scope.
    store.selectSidebarDiffScope(commit, context: runtime.currentActionContext())
    let model = try XCTUnwrap(store.model(for: tabID))
    let target = try XCTUnwrap(model.target)
    model.markUnavailable(.noTerminalContext, workspaceID: target.workspaceID, workspaceTabID: tabID)
    store.resetSidebarDiffScopeIfRetargeted(tabID)
    XCTAssertEqual(store.sidebarDiffScope(for: tabID), .uncommitted)
    _ = await model.retargetAndResolve(target)
    XCTAssertEqual(store.sidebarDiffScope(for: tabID), commit)

    // A scope chosen in another repository reads as Uncommitted and is dropped on retarget.
    store.panelMemory.tab(tabID).diffScope = (GitRepositoryID(root: "/elsewhere"), commit)
    XCTAssertEqual(store.sidebarDiffScope(for: tabID), .uncommitted)
    store.resetSidebarDiffScopeIfRetargeted(tabID)
    XCTAssertNil(store.panelMemory.tab(tabID).diffScope)

    store.selectSidebarDiffScope(commit, context: runtime.currentActionContext())
    guard case .created(let newTabID) = runtime.workspaceTabStore.createTab() else {
      return XCTFail("Expected a replacement tab")
    }
    XCTAssertEqual(runtime.workspaceTabStore.closeTab(tabID), .closed(selectedTabID: newTabID))
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertNil(store.panelMemory.tabs[tabID])
  }

  /// A restored Branch pane reads through its own execution with the sidebar closed; picking a ref
  /// replaces the pane's source in place and persists it.
  func testRestoredBranchPaneResolvesAndPersistsRefChanges() async throws {
    let repo = try makeCommittedRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let commit = ["-c", "user.name=A", "-c", "user.email=a@example.com", "commit", "-m"]
    try runGit(["branch", "-M", "main"], in: repo)
    try runGit(["checkout", "-b", "feature"], in: repo)
    try "feature\n".write(to: repo.appendingPathComponent("feature.txt"), atomically: true, encoding: .utf8)
    try runGit(["add", "feature.txt"], in: repo)
    try runGit(commit + ["Feature"], in: repo)
    let runtime = try makeCoordinatedRuntime(repositoryURL: repo, harness: RuntimeGitRefreshHarness())
    let paneID = try await openDiffPane(in: runtime, source: .branch(GitBranchScopeRefs()))
    let coordinator = runtime.diffRuntimeCoordinator
    func branch() -> GitBranchScopeControl? { coordinator.nativeDiffScope(paneID: paneID.rawValue)?.branch }

    let resolved = await waitUntilGitContext { branch()?.resolution != nil }
    XCTAssertTrue(resolved)
    XCTAssertEqual(branch()?.resolution, GitBranchDiffResolution(
      against: "main", outcome: .compared, includesWorkingTree: true, currentBranch: "refs/heads/feature"))
    let refs = await branch()?.refList()
    XCTAssertEqual(refs?.rows.map(\.name), ["feature", "main"])

    let commands = ServerSessionCommands()
    runtime.sessionCommandsForTesting = commands
    let channel = RecordingCommandChannel.attach(to: commands)
    let original = try XCTUnwrap(persistedDiffSource(in: runtime))
    let before = try StreamFixtures.rows(of: runtime.workspaceStore, now: Date())
    let peer = try StreamFixtures.peerStore(from: before)
    let tabID = peer.selectedTabStore.selectedTabID
    let applier = SessionBatchApplier(
      workspaceStore: runtime.workspaceStore, planner: SessionRestorePlanner(defaultTerminalCWD: repo.path))
    applier.mirror = SessionRowMirror(snapshot: before, sequence: 1, sessionRevision: "before")

    func installSource(_ source: CapturedDiffSource, sequence: UInt64, from rows: SessionRowSnapshot) throws -> SessionRowSnapshot {
      var pane = try XCTUnwrap(peer.selectedTabStore.selectedTab?.paneContents.first { $0.id == paneID })
      pane.diffContext = try XCTUnwrap(pane.diffContext).replacingCapturedSource(source)
      peer.selectedTabStore.replacePaneContent(paneID, with: pane, in: tabID)
      let next = try StreamFixtures.rows(of: peer, now: rows.updatedAt)
      let batch = StreamFixtures.batch(sequence, "scope-\(sequence)", from: rows, to: next)
      guard case .applied = applier.apply(SessionRowBatch(batch)) else {
        XCTFail("Scope batch did not apply")
        throw CancellationError()
      }
      coordinator.scheduleReconcile()
      return next
    }

    let picked = GitBranchScopeRefs(against: "refs/heads/feature")
    branch()?.select(picked)
    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(channel.sent.map(\.operation), ["diff.set_source"])
    XCTAssertEqual(persistedDiffSource(in: runtime), original)
    XCTAssertEqual(branch()?.refs, GitBranchScopeRefs())

    let pickedRows = try installSource(.branch(picked), sequence: 2, from: before)
    try await eventually { branch()?.resolution?.against == "feature" }
    XCTAssertEqual(persistedDiffSource(in: runtime), .branch(picked))
    XCTAssertEqual(channel.sent.count, 1)

    XCTAssertEqual(coordinator.dispatchDiffPaneAction(.showBranchChanges, for: paneID), .succeeded)
    XCTAssertEqual(channel.sent.count, 1, "The picked ref stays")

    XCTAssertTrue(coordinator.selectDiffScope(.uncommitted, for: paneID))
    try await eventually { channel.sent.count == 2 }
    XCTAssertEqual(persistedDiffSource(in: runtime), .branch(picked))
    _ = try installSource(.uncommitted, sequence: 3, from: pickedRows)
    try await eventually { branch() == nil }
    XCTAssertEqual(persistedDiffSource(in: runtime), .uncommitted)
    XCTAssertEqual(channel.sent.count, 2)

    XCTAssertEqual(coordinator.dispatchDiffPaneAction(.showBranchChanges, for: paneID), .succeeded)
    try await eventually { channel.sent.count == 3 }
    XCTAssertEqual(channel.sent.last?.operation, "diff.set_source")
    struct Arguments: Decodable { let source: CapturedDiffSource }
    let sent = try JSONDecoder().decode(Arguments.self, from: channel.sentArguments[2])
    XCTAssertEqual(sent.source, .branch(GitBranchScopeRefs()))
  }

  private func persistedDiffSource(in runtime: IbudoRuntime) -> CapturedDiffSource? {
    runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .diff }?.diffContext?.capturedSource
  }

  private func scopeHarness(_ repo: URL) -> RuntimeGitRefreshHarness {
    RuntimeGitRefreshHarness(snapshot: GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: canonicalPath(repo)), displayName: "project",
      workingTree: GitWorkingTreeSnapshot(statusBuckets: [.unstaged], changedFiles: [
        GitChangedFile(path: "App.swift", status: .modified, unstagedState: .modified, bucket: .unstaged),
      ]),
      recentHistory: [GitHistoryEntry(
        objectID: try! GitObjectID(String(repeating: "a", count: 40)), authorName: "A", subject: "First")],
      availability: GitRepositoryAvailability(state: .available)))
  }

  private func makeCommittedRepository() throws -> URL {
    let repo = try makeGitRepository()
    try runGit(["-c", "user.name=A", "-c", "user.email=a@example.com", "commit", "--allow-empty", "-m", "First"], in: repo)
    return repo
  }

  /// Opens a Changes pane with the Git sidebar closed. A non-Uncommitted `source` is written into
  /// the pane before it first renders, as a restored session would.
  private func openDiffPane(
    in runtime: IbudoRuntime, source: CapturedDiffSource, beforeRender: () async -> Void = {}
  ) async throws -> PaneContentID {
    await runtime.reconcileGitFocusedRepoRuntime()
    _ = try XCTUnwrap(WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer()
    ).selectedBonsplitSurface())
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(ActionRequest(id: "git.open_diff_pane"), context: runtime.currentActionContext()),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_diff_pane")))
    var pane = try await awaitDiffPane(in: runtime)
    if source != .uncommitted {
      let tabID = runtime.workspaceTabStore.selectedTabID
      pane.diffContext = try XCTUnwrap(pane.diffContext).replacingCapturedSource(source)
      guard case .replaced = runtime.workspaceTabStore.replacePaneContent(pane.id, with: pane, in: tabID) else {
        throw XCTSkip("Could not restore the pane's source")
      }
      runtime.bonsplitWorkspaceTabSurfaceRegistry.surface(for: tabID)?.updatePaneContent(pane)
    }
    await beforeRender()
    return try await renderVisibleDiffPane(in: runtime)
  }
}
