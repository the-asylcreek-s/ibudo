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
