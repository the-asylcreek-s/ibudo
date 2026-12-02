import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

/// The diff scope menu's runtime state: the pane's Commits list and the sidebar's per-tab scope.
@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testChangesPaneScopeMenuReadsItsOwnRefreshesWithTheSidebarClosed() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeCoordinatedRuntime(repositoryURL: repo, harness: scopeHarness(repo))
    let paneID = try await openChangesPane(in: runtime, source: .uncommitted)

    let scope = try XCTUnwrap(runtime.diffRuntimeCoordinator.nativeChangesScope(paneID: paneID.rawValue))
    let loaded = await waitUntilGitContext { !scope.commits().commits.isEmpty }
    XCTAssertTrue(loaded)
    XCTAssertEqual(scope.commits().commits.map(\.subject), ["First"])
    XCTAssertEqual(scope.uncommittedCount(), 1)
  }

  func testRestoredCommitPaneListsCommitsWithTheSidebarClosed() async throws {
    let repo = try makeCommittedRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeCoordinatedRuntime(repositoryURL: repo, harness: RuntimeGitRefreshHarness())
    let paneID = try await openChangesPane(
      in: runtime, source: .commit(objectID: try GitObjectID(String(repeating: "a", count: 40))))

    let scope = try XCTUnwrap(runtime.diffRuntimeCoordinator.nativeChangesScope(paneID: paneID.rawValue))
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
    let paneID = try await openChangesPane(
      in: runtime, source: .commit(objectID: try GitObjectID(String(repeating: "a", count: 40))),
      beforeRender: { try? "not a ref\n".write(to: head, atomically: true, encoding: .utf8) })

    let scope = try XCTUnwrap(runtime.diffRuntimeCoordinator.nativeChangesScope(paneID: paneID.rawValue))
    let failed = await waitUntilGitContext { scope.commits() == .unavailable }
    XCTAssertTrue(failed)
    XCTAssertEqual(scope.commits().statusTitle, "Commits unavailable")

    // Re-rendering does not retry; the history stays failed instead of going back to Loading.
    try validHead.write(to: head, atomically: true, encoding: .utf8)
    _ = try renderVisibleChangesPane(in: runtime)
    XCTAssertEqual(scope.commits(), .unavailable)

    runtime.diffRuntimeCoordinator.refreshChangesPane(for: paneID)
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

    // A scope chosen in another repository reads as Uncommitted and is dropped on retarget.
    store.sidebarDiffScopes[tabID] = (GitRepositoryID(root: "/elsewhere"), commit)
    XCTAssertEqual(store.sidebarDiffScope(for: tabID), .uncommitted)
    store.resetSidebarDiffScopeIfRetargeted(tabID)
    XCTAssertNil(store.sidebarDiffScopes[tabID])

    store.selectSidebarDiffScope(commit, context: runtime.currentActionContext())
    guard case .created(let newTabID) = runtime.workspaceTabStore.createTab() else {
      return XCTFail("Expected a replacement tab")
    }
    XCTAssertEqual(runtime.workspaceTabStore.closeTab(tabID), .closed(selectedTabID: newTabID))
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertNil(store.sidebarDiffScopes[tabID])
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
    let paneID = try await openChangesPane(in: runtime, source: .branch(GitBranchScopeRefs()))
    let coordinator = runtime.diffRuntimeCoordinator
    func branch() -> GitBranchScopeControl? { coordinator.nativeChangesScope(paneID: paneID.rawValue)?.branch }

    let resolved = await waitUntilGitContext { branch()?.resolution != nil }
    XCTAssertTrue(resolved)
    XCTAssertEqual(branch()?.resolution, GitBranchDiffResolution(
      against: "main", outcome: .compared, includesWorkingTree: true, currentBranch: "refs/heads/feature"))
    let refs = await branch()?.refList()
    XCTAssertEqual(refs?.rows.map(\.name), ["feature", "main"])

    let picked = GitBranchScopeRefs(against: "refs/heads/feature")
    branch()?.select(picked)
    XCTAssertEqual(persistedChangesSource(in: runtime), .branch(picked))
    let repicked = await waitUntilGitContext { branch()?.resolution?.against == "feature" }
    XCTAssertTrue(repicked)

    XCTAssertTrue(coordinator.selectChangesScope(.uncommitted, for: paneID))
    XCTAssertEqual(persistedChangesSource(in: runtime), .uncommitted)
    XCTAssertNil(branch())
  }

  private func persistedChangesSource(in runtime: IbudoRuntime) -> CapturedDiffSource? {
    runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .changes }?.changesContext?.capturedSource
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
  private func openChangesPane(
    in runtime: IbudoRuntime, source: CapturedDiffSource, beforeRender: () async -> Void = {}
  ) async throws -> PaneContentID {
    await runtime.reconcileGitFocusedRepoRuntime()
    _ = try XCTUnwrap(WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    ).selectedBonsplitSurface())
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(ActionRequest(id: "git.open_changes"), context: runtime.currentActionContext()),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_changes")))
    if source != .uncommitted {
      let tabID = runtime.workspaceTabStore.selectedTabID
      var pane = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .changes })
      pane.changesContext = try XCTUnwrap(pane.changesContext).replacingCapturedSource(source)
      guard case .replaced = runtime.workspaceTabStore.replacePaneContent(pane.id, with: pane, in: tabID) else {
        throw XCTSkip("Could not restore the pane's source")
      }
      runtime.bonsplitWorkspaceTabSurfaceRegistry.surface(for: tabID)?.updatePaneContent(pane)
    }
    await beforeRender()
    return try renderVisibleChangesPane(in: runtime)
  }
}
