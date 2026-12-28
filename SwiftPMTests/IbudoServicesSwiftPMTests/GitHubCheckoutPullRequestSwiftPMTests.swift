import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubCheckoutPullRequestSwiftPMTests")
struct GitHubCheckoutPullRequestSwiftPMTests {
  @Test
  func cleanCheckoutNeedsNoConfirmationAndRefreshesAfterStartedSuccess() async throws {
    let fixture = try GitHubMutationFixture()
    let context = GitHubCheckoutLiveContext(
      presentation: try fixture.presentation(), localRepositoryID: GitRepositoryID(root: "/repo"),
      localFullRef: "refs/heads/main", localHeadObjectID: fixture.localOID,
      workingTreeDirty: false)
    let runner = RecordingNativeCheckoutRunner([.success()])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let localRefresh = GitHubTestCounter()
    let currentRefresh = GitHubTestCounter()
    let service = GitHubCheckoutPullRequestService(
      runner: runner, queue: GitOperationQueue(), coordinator: coordinator,
      observe: { context },
      refreshLocal: { _ in
        #expect(GitHubEnvironmentScope.current == nil)
        #expect(ServerGitOperationScope.current == nil)
        await localRefresh.increment()
      },
      refreshCurrentPullRequest: {
        #expect(GitHubEnvironmentScope.current == nil)
        await currentRefresh.increment()
      },
      environmentResolver: GitHubTestEnvironment())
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
    let runner = RecordingNativeCheckoutRunner([])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let service = GitHubCheckoutPullRequestService(
      runner: runner, queue: GitOperationQueue(), coordinator: coordinator,
      observe: { dirty }, refreshLocal: { _ in }, refreshCurrentPullRequest: {},
      environmentResolver: GitHubTestEnvironment())
    let cleanAuthorization = try await service.prepare(clean)
    #expect(
      await service.checkout(cleanAuthorization, operationID: "new-dirt") == .stalePresentation)
    #expect(await runner.requests.isEmpty)
    let dirtyAuthorization = try await service.prepare(dirty)
    #expect(dirtyAuthorization.confirmationID != nil)
  }

  @Test(arguments: [false, true])
  func interruptedCheckoutReportsCancellationOrUncertaintyWithoutReplay(uncertain: Bool)
    async throws
  {
    let fixture = try GitHubMutationFixture()
    let context = GitHubCheckoutLiveContext(
      presentation: try fixture.presentation(), localRepositoryID: GitRepositoryID(root: "/repo"),
      localFullRef: "refs/heads/main", localHeadObjectID: fixture.localOID, workingTreeDirty: false)
    let runner = RecordingNativeCheckoutRunner(
      [
        .init(
          stdout: .init(), stderr: .init(), exitCode: 126, commandSummary: "git checkout",
          cancelled: true, didStart: false, outcomeUncertain: uncertain)
      ], existingOID: "0123456789012345678901234567890123456789")
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let service = GitHubCheckoutPullRequestService(
      runner: runner, queue: GitOperationQueue(), coordinator: coordinator, observe: { context },
      refreshLocal: { _ in }, refreshCurrentPullRequest: {},
      environmentResolver: GitHubTestEnvironment())
    let authorization = try await service.prepare(context)
    #expect(
      await service.checkout(authorization, operationID: "interrupted")
        == (uncertain ? .outcomeUncertain : .cancelled))
    #expect(await runner.requests.filter { $0.arguments.first == "checkout" }.count == 1)
  }

  @Test
  func checkoutStillQueuedWhenTheConnectionDropsReportsThatItNeverStarted() async throws {
    let fixture = try GitHubMutationFixture()
    let context = GitHubCheckoutLiveContext(
      presentation: try fixture.presentation(), localRepositoryID: GitRepositoryID(root: "/repo"),
      localFullRef: "refs/heads/main", localHeadObjectID: fixture.localOID, workingTreeDirty: false)
    let runner = RecordingNativeCheckoutRunner([])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let queue = GitOperationQueue()
    let service = GitHubCheckoutPullRequestService(
      runner: runner, queue: queue, coordinator: coordinator, observe: { context },
      refreshLocal: { _ in }, refreshCurrentPullRequest: {},
      environmentResolver: GitHubTestEnvironment())
    let authorization = try await service.prepare(context)
    let (blocker, release) = AsyncStream<Void>.makeStream()
    let running = Task {
      try await queue.enqueue(
        GitOperationRequest(
          operationID: GitOperationID("running"), family: .stage, repoRoot: "/repo")
      ) { _ in
        for await _ in blocker {}
        return GitOperationCompletion()
      }
    }
    while await queue.pendingOperations().count < 1 { await Task.yield() }
    let checkout = Task { await service.checkout(authorization, operationID: "queued") }
    while await queue.pendingOperations().count < 2 { await Task.yield() }

    // Losing the server cancels the checkout as well as the queue.
    checkout.cancel()
    await queue.dropConnection()
    release.finish()

    #expect(await checkout.value == .commandNotStarted)
    #expect(await runner.requests.isEmpty)
    _ = try? await running.value
  }
}
