import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubCheckoutPullRequestSwiftPMTests")
struct GitHubCheckoutPullRequestSwiftPMTests {
  @Test
  func checkoutRequestIsExactAndHasNoForceDetachOrBranchNameFlags() throws {
    let fixture = try GitHubMutationFixture()
    let request = GitHubService(commandRunner: RecordingGitHubRunner([])).checkoutRequest(
      repository: fixture.repository, number: 7, currentDirectory: "/repo")
    #expect(request.arguments == ["pr", "checkout", "7", "--repo", "acme/widgets"])
    #expect(!request.arguments.contains(where: {
      ["--force", "--detach", "--recurse-submodules", "--branch"].contains($0)
    }))
  }

  @Test
  func checkoutBindingIncludesExactLocalAndPresentationFacts() throws {
    let fixture = try GitHubMutationFixture()
    let binding = try GitHubCheckoutConfirmationBinding(
      presentation: try fixture.presentation(), localRepositoryID: GitRepositoryID(root: "/repo"),
      localFullRef: "refs/heads/local", localHeadObjectID: fixture.localOID,
      workingTreeDirty: true)
    #expect(binding.workingTreeDirty)
    #expect(binding.presentation.title == "Exact title")
    #expect(binding.localFullRef == "refs/heads/local")
  }

  @Test
  func cleanCheckoutNeedsNoConfirmationAndRefreshesAfterStartedSuccess() async throws {
    let fixture = try GitHubMutationFixture()
    let context = GitHubCheckoutLiveContext(
      presentation: try fixture.presentation(), localRepositoryID: GitRepositoryID(root: "/repo"),
      localFullRef: "refs/heads/main", localHeadObjectID: fixture.localOID,
      workingTreeDirty: false)
    let runner = RecordingGitHubRunner([.success()])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let localRefresh = GitHubTestCounter()
    let currentRefresh = GitHubTestCounter()
    let service = GitHubCheckoutPullRequestService(
      runner: runner, queue: GitOperationQueue(), coordinator: coordinator,
      observe: { context }, refreshLocal: { _ in await localRefresh.increment() },
      refreshCurrentPullRequest: { await currentRefresh.increment() })
    let authorization = try await service.prepare(context)
    #expect(authorization.confirmationID == nil)
    #expect(await service.checkout(authorization, operationID: "checkout-7") == .succeeded)
    #expect(await localRefresh.value == 1)
    #expect(await currentRefresh.value == 1)
  }

  @Test
  func dirtyCheckoutIssuesOneUseConfirmationAndNewDirtRefusesBeforeCommand() async throws {
    let fixture = try GitHubMutationFixture()
    let clean = GitHubCheckoutLiveContext(
      presentation: try fixture.presentation(), localRepositoryID: GitRepositoryID(root: "/repo"),
      localFullRef: "refs/heads/main", localHeadObjectID: fixture.localOID,
      workingTreeDirty: false)
    let dirty = GitHubCheckoutLiveContext(
      presentation: try fixture.presentation(), localRepositoryID: GitRepositoryID(root: "/repo"),
      localFullRef: "refs/heads/main", localHeadObjectID: fixture.localOID,
      workingTreeDirty: true)
    let runner = RecordingGitHubRunner([])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let service = GitHubCheckoutPullRequestService(
      runner: runner, queue: GitOperationQueue(), coordinator: coordinator,
      observe: { dirty }, refreshLocal: { _ in }, refreshCurrentPullRequest: {})
    let cleanAuthorization = try await service.prepare(clean)
    #expect(await service.checkout(cleanAuthorization, operationID: "new-dirt") == .stalePresentation)
    #expect(await runner.requests.isEmpty)
    let dirtyAuthorization = try await service.prepare(dirty)
    #expect(dirtyAuthorization.confirmationID != nil)
  }
}
