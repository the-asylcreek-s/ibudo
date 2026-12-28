import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubCheckoutPullRequestSwiftPMTests additional evidence", .serialized)
struct GitHubCheckoutPullRequestSwiftPMTestsAdditional {
  @Test
  func dirtyConfirmationSucceedsOnceAndReplayRefusesBeforeQueue() async throws {
    let fixture = try GitHubMutationFixture()
    let context = try checkoutContext(fixture: fixture, root: "/repo", dirty: true)
    let gate = GitHubAsyncGate()
    let runner = RecordingNativeCheckoutRunner([.success()])
    let service = try await checkoutService(
      runner: runner, queue: GitOperationQueue(beforeStartGateOpen: { await gate.wait() }),
      context: context)
    let authorization = try await service.prepare(context)
    let first = Task { await service.checkout(authorization, operationID: "dirty-first") }
    await gate.waitUntilEntered()

    #expect(
      await service.checkout(authorization, operationID: "dirty-replay")
        == .confirmationInvalid(.replayed))
    #expect(await runner.requests.isEmpty)
    await gate.open()
    #expect(await first.value == .succeeded)
    #expect(await runner.requests.filter { $0.arguments.first == "checkout" }.count == 1)
  }

  @Test
  func compatibleDirtyDisposableRepositoryCheckoutSucceeds() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.branch("feature")
    try repo.write("untracked.txt", "kept\n")
    let fixture = try GitHubMutationFixture()
    let context = try checkoutContext(fixture: fixture, root: repo.repositoryID.root, dirty: true)
    let runner = LocalCheckoutGitHubRunner(repository: repo, branch: "feature")
    let service = try await checkoutService(runner: runner, context: context)
    let authorization = try await service.prepare(context)

    #expect(await service.checkout(authorization, operationID: "compatible-dirty") == .succeeded)
    #expect(try repo.currentBranch() == "feature")
    #expect(try repo.read("untracked.txt") == "kept\n")
  }

  @Test
  func conflictingDirtyDisposableRepositoryCheckoutPassesThroughFailure() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.branch("feature")
    try repo.switchTo("feature")
    try repo.write("tracked.txt", "feature\n")
    try repo.commitAll("feature change")
    try repo.switchTo("main")
    try repo.write("tracked.txt", "local conflict\n")
    let fixture = try GitHubMutationFixture()
    let context = try checkoutContext(fixture: fixture, root: repo.repositoryID.root, dirty: true)
    let runner = LocalCheckoutGitHubRunner(repository: repo, branch: "feature")
    let service = try await checkoutService(runner: runner, context: context)
    let authorization = try await service.prepare(context)

    let result = await service.checkout(authorization, operationID: "conflicting-dirty")
    guard case .commandFailed(let reason) = result else {
      Issue.record("Expected a failed command, got \(result)")
      return
    }
    #expect(reason.contains("tracked.txt"))
    #expect(try repo.currentBranch() == "main")
    #expect(try repo.read("tracked.txt") == "local conflict\n")
  }

  @Test(arguments: ["head", "context", "dirt"])
  func queueWaitRevalidatesLocalHeadContextAndDirt(_ drift: String) async throws {
    let fixture = try GitHubMutationFixture()
    let captured = try checkoutContext(fixture: fixture, root: "/repo", dirty: false)
    let box = GitHubCheckoutContextBox(captured)
    let gate = GitHubAsyncGate()
    let runner = RecordingNativeCheckoutRunner([])
    let service = try await checkoutService(
      runner: runner, queue: GitOperationQueue(beforeStartGateOpen: { await gate.wait() }),
      context: captured, observe: { await box.read() })
    let authorization = try await service.prepare(captured)
    let checkout = Task { await service.checkout(authorization, operationID: "drift-\(drift)") }
    await gate.waitUntilEntered()
    let changed: GitHubCheckoutLiveContext
    switch drift {
    case "head":
      changed = GitHubCheckoutLiveContext(
        presentation: captured.presentation, localRepositoryID: captured.localRepositoryID,
        localFullRef: captured.localFullRef,
        localHeadObjectID: try GitObjectID(String(repeating: "1", count: 40)),
        workingTreeDirty: captured.workingTreeDirty)
    case "context":
      changed = GitHubCheckoutLiveContext(
        presentation: try GitHubPullRequestPresentationIdentity(
          summary: fixture.summary(), acceptedTargetID: "accepted-7", contextGeneration: 5),
        localRepositoryID: captured.localRepositoryID, localFullRef: captured.localFullRef,
        localHeadObjectID: captured.localHeadObjectID,
        workingTreeDirty: captured.workingTreeDirty)
    default:
      changed = GitHubCheckoutLiveContext(
        presentation: captured.presentation, localRepositoryID: captured.localRepositoryID,
        localFullRef: captured.localFullRef,
        localHeadObjectID: captured.localHeadObjectID, workingTreeDirty: true)
    }
    await box.set(changed)
    await gate.open()

    #expect(await checkout.value == .stalePresentation)
    #expect(await runner.requests.isEmpty)
  }

  @Test
  func ownershipAcquiredDuringObservationPreventsCheckoutCommandStart() async throws {
    let fixture = try GitHubMutationFixture()
    let captured = try checkoutContext(fixture: fixture, root: "/repo", dirty: false)
    let gate = GitHubAsyncGate()
    let runner = RecordingNativeCheckoutRunner([])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let service = GitHubCheckoutPullRequestService(
      runner: runner, queue: GitOperationQueue(), coordinator: coordinator,
      observe: {
        await gate.wait()
        return captured
      }, refreshLocal: { _ in }, refreshCurrentPullRequest: {},
      environmentResolver: GitHubTestEnvironment())
    let authorization = try await service.prepare(captured)
    let checkout = Task {
      await service.checkout(authorization, operationID: "ownership-race")
    }
    await gate.waitUntilEntered()
    let owner = try GitHubDurableUnresolvedMutation(
      operationID: "concurrent-owner", kind: .close,
      target: .pullRequest(captured.presentation.pullRequestID),
      intendedConsequence: .close)
    #expect(await coordinator.begin(owner) == .admitted)
    #expect(
      await coordinator.ownership(for: captured.presentation.pullRequestID.repositoryID) != nil)
    await gate.open()

    let result = await checkout.value
    #expect(result == .operationExcluded)
    #expect(await runner.requests.isEmpty)
  }

  @Test
  func localCollisionIsPassedThroughAndEveryStartedFailureRefreshesLocalDomains() async throws {
    let fixture = try GitHubMutationFixture()
    let context = try checkoutContext(fixture: fixture, root: "/repo", dirty: false)
    let runner = RecordingNativeCheckoutRunner([
      .failure(exitCode: 1, stderr: "a branch named feature already exists")
    ])
    let refresh = CheckoutRefreshRecorder()
    let service = try await checkoutService(
      runner: runner, context: context,
      refresh: { await refresh.record($0) })
    let authorization = try await service.prepare(context)

    #expect(
      await service.checkout(authorization, operationID: "collision")
        == .commandFailed(reason: "a branch named feature already exists"))
    #expect(await refresh.domains == [[.branch, .status, .history]])
  }

  @Test
  func aLongListOfBlockedFilesKeepsGitsAdvice() async throws {
    let fixture = try GitHubMutationFixture()
    let context = try checkoutContext(fixture: fixture, root: "/repo", dirty: false)
    let files = (1...8).map { "\tIbudoServices/GitHub/GitHubCheckoutPullRequestService\($0).swift\n" }
    let reason =
      "error: Your local changes to the following files would be overwritten by checkout:\n"
      + files.joined() + "Please commit your changes or stash them before you switch branches."
    let runner = RecordingNativeCheckoutRunner([.failure(exitCode: 1, stderr: reason)])
    let service = try await checkoutService(runner: runner, context: context)
    let authorization = try await service.prepare(context)

    #expect(
      await service.checkout(authorization, operationID: "blocked")
        == .commandFailed(reason: reason))
  }

  @Test(arguments: ["fetched", "collision"])
  func mismatchedFetchedOrExistingHeadNeverChecksOut(_ mismatch: String) async throws {
    let fixture = try GitHubMutationFixture()
    let context = try checkoutContext(fixture: fixture, root: "/repo", dirty: false)
    let wrong = String(repeating: "f", count: 40)
    let runner = RecordingNativeCheckoutRunner(
      [.success()],
      fetchedOID: mismatch == "fetched" ? wrong : fixture.headOID.rawValue,
      existingOID: mismatch == "collision" ? wrong : nil)
    let service = try await checkoutService(runner: runner, context: context)
    let authorization = try await service.prepare(context)
    #expect(await service.checkout(authorization, operationID: mismatch) == .commandFailed(reason: ""))
    #expect(await runner.requests.contains { $0.arguments.first == "checkout" } == false)
    #expect(await runner.requests.allSatisfy { $0.environmentSnapshot?["HOME"] == "/test-home" })
  }

  @Test(arguments: [true, false])
  func aCheckoutGitRefusesForAnotherWorktreeNamesIt(localBranchIsStale: Bool) async throws {
    let fixture = try GitHubMutationFixture()
    let context = try checkoutContext(fixture: fixture, root: "/repo", dirty: false)
    let runner = RecordingNativeCheckoutRunner(
      [.failure(exitCode: 128, stderr: "fatal: 'x' is already used by worktree at '/trees/review'")],
      existingOID: localBranchIsStale
        ? String(repeating: "f", count: 40) : fixture.headOID.rawValue,
      worktree: " |/trees/review\n")
    let service = try await checkoutService(runner: runner, context: context)
    let authorization = try await service.prepare(context)

    #expect(
      await service.checkout(authorization, operationID: "other-worktree")
        == .otherWorktree(
          message:
            "\(context.presentation.headRefName) is checked out in another worktree: review."))
  }

  /// Git lists a bare repository as the worktree of its HEAD branch.
  @Test(arguments: [true, false])
  func aBareRepositoryIsNotTheReasonForARefusal(checkoutSucceeds: Bool) async throws {
    let fixture = try GitHubMutationFixture()
    let context = try checkoutContext(fixture: fixture, root: "/repo", dirty: false)
    let runner = RecordingNativeCheckoutRunner(
      [checkoutSucceeds ? .success() : .failure(exitCode: 1, stderr: "error: local changes")],
      existingOID: fixture.headOID.rawValue, worktree: " |/trees/repo.git\n")
    let service = try await checkoutService(runner: runner, context: context)
    let authorization = try await service.prepare(context)

    #expect(
      await service.checkout(authorization, operationID: "bare")
        == (checkoutSucceeds ? .succeeded : .commandFailed(reason: "error: local changes")))
  }

  private func checkoutContext(
    fixture: GitHubMutationFixture, root: String, dirty: Bool
  ) throws -> GitHubCheckoutLiveContext {
    GitHubCheckoutLiveContext(
      presentation: try fixture.presentation(), localRepositoryID: GitRepositoryID(root: root),
      localFullRef: "refs/heads/main", localHeadObjectID: fixture.localOID,
      workingTreeDirty: dirty)
  }

  private func checkoutService(
    runner: any GitCommandRunning, queue: GitOperationQueue = GitOperationQueue(),
    context: GitHubCheckoutLiveContext,
    observe: (@Sendable () async throws -> GitHubCheckoutLiveContext)? = nil,
    refresh: @escaping @Sendable (Set<GitOperationRefreshDomain>) async -> Void = { _ in }
  ) async throws -> GitHubCheckoutPullRequestService {
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    return GitHubCheckoutPullRequestService(
      runner: runner, queue: queue, coordinator: coordinator,
      observe: observe ?? { context }, refreshLocal: refresh,
      refreshCurrentPullRequest: {}, environmentResolver: GitHubTestEnvironment())
  }
}

private actor CheckoutRefreshRecorder {
  private(set) var domains: [Set<GitOperationRefreshDomain>] = []
  func record(_ value: Set<GitOperationRefreshDomain>) { domains.append(value) }
}
