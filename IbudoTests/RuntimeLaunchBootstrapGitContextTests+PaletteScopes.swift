import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testPaletteScopePresentsStashTargetsWithoutTheHistoryTabAndReportsChanges() async throws {
    let setup = try await makeCapturedStashRuntime()
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    let context = setup.runtime.currentActionContext()
    XCTAssertEqual(
      setup.runtime.gitFocusedRepoRuntimeStore.selectPanelTab(.history, context: context),
      .succeeded)
    let model = try focusedGitModel(in: setup.runtime)
    let target = try XCTUnwrap(model.nativeStashTargets.first)
    XCTAssertEqual(
      setup.runtime.gitFocusedRepoRuntimeStore.selectPanelTab(.diff, context: context), .succeeded)
    XCTAssertNil(model.nativeStashTarget(id: target.id))

    model.setHistoryPresentedByPalette(true)
    XCTAssertEqual(model.nativeStashTarget(id: target.id), target)
    model.setHistoryPresentedByPalette(false)
    XCTAssertNil(model.nativeStashTarget(id: target.id))

    let revision = model.scopeData.revision
    model.resetNativePresentation()
    XCTAssertGreaterThan(model.scopeData.revision, revision)
  }

  // The scope opens before the GitHub target resolves; resolving it runs the load again, and a
  // load that fails with nothing cached says why instead of reading "Loading…" forever.
  func testPullRequestScopeLoadsAgainWhenTheTargetResolvesAndShowsWhyItFailed() async throws {
    let (runtime, model) = try await makeResolvedGitRuntime()
    // The runtime projects its own target on its own schedule; start after it has.
    let projected = await waitUntilGitContext { model.gitHubProjection.repositoryTargetID != nil }
    XCTAssertTrue(projected)
    model.projectGitHub(
      repository: nil, repositoryTargetID: nil, currentPullRequestTargetID: nil,
      pullRequestTargetIDs: [:], operationOwnership: nil)
    let palette = runtime.commandPaletteController
    palette.open(
      context: runtime.currentActionContext(),
      scope: try XCTUnwrap(PaletteScopes.scope(id: "pull_requests")))
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.renderModel.emptyResultsMessage, "Not in a GitHub repository")

    model.projectGitHub(
      repository: nil, repositoryTargetID: "unregistered-target", currentPullRequestTargetID: nil,
      pullRequestTargetIDs: [:], operationOwnership: nil)

    let reason = RuntimeLaunchBootstrapGitHubTests.staleTarget().reason
    let explained = await waitUntilGitContext {
      palette.renderModel.emptyResultsMessage == reason
    }
    XCTAssertTrue(explained, "stuck on \(palette.renderModel.emptyResultsMessage ?? "nil")")
  }

  // The scope opens before the tab's repository resolves; the history loads once it does, and
  // stops there.
  func testHistoryScopeLoadsWhenTheRepositoryResolvesAfterItOpened() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let commit = GitHistoryEntry(
      objectID: try GitObjectID(String(repeating: "7", count: 40)), authorName: "Author",
      subject: "Late repository")
    let probe = CapturedRepositoryRefreshProbe(
      repoRoot: canonicalPath(directory),
      snapshot: GitRepositorySnapshot(
        repositoryID: GitRepositoryID(root: canonicalPath(directory)), displayName: "late",
        branch: GitBranchSnapshot(latestCommit: commit), recentHistory: [commit],
        availability: GitRepositoryAvailability(state: .available)))
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitRepositoryRefresh: { await probe.refresh($0) },
      gitCoordinatedRepositoryRefresh: { request, store in
        await probe.coordinatedRefresh(request, repositoryStore: store)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    XCTAssertNil(runtime.currentActionContext().repo)
    let palette = runtime.commandPaletteController
    palette.open(
      context: runtime.currentActionContext(),
      scope: try XCTUnwrap(PaletteScopes.scope(id: "history")))
    await palette.waitForPendingSearchForTesting()
    XCTAssertTrue(palette.flatRows.isEmpty)

    try runGit(["init"], in: directory)
    XCTAssertTrue(try focusedGitModel(in: runtime).requestRepositoryRecheck())
    await runtime.reconcileGitFocusedRepoRuntime()

    let shown = await waitUntilGitContext {
      palette.flatRows.contains { $0.kind == .gitCommit }
    }
    XCTAssertTrue(shown, "rows: \(palette.flatRows.map(\.title))")
    // A load that retried on its own result would keep refreshing; this one stops.
    var previous = -1
    var quietSamples = 0
    for _ in 0..<400 where quietSamples < 20 {
      try await Task.sleep(nanoseconds: 5_000_000)
      let current = await probe.count + probe.coordinatedCount
      quietSamples = current == previous ? quietSamples + 1 : 0
      previous = current
    }
    XCTAssertEqual(quietSamples, 20, "refreshes kept coming: \(previous)")
  }

  private func makeResolvedGitRuntime() async throws -> (IbudoRuntime, GitFocusedRepoRuntimeModel) {
    let repo = try makeGitRepository()
    addTeardownBlock { try? FileManager.default.removeItem(at: repo) }
    let runtime = try makeRuntime(defaultTerminalCWD: repo.path)
    let resolved = await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: runtime.workspaceTabStore.selectedTabID)?
        .state.resolvedContext?.repoRoot == canonicalPath(repo)
    }
    XCTAssertTrue(resolved)
    return (runtime, try focusedGitModel(in: runtime))
  }
}
