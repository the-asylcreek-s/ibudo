import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubMergeCleanupSwiftPMTests additional evidence", .serialized)
struct GitHubMergeCleanupSwiftPMTestsAdditional {
  @Test
  func completeCleanupRunsSwitchLocalDeleteThenExactRemoteDelete() async throws {
    let fixture = try GitHubMutationFixture()
    let record = try cleanupRecord(fixture: fixture)
    let local = RecordingCleanupLocalAdapter(results: [true, true])
    let runner = RecordingGitHubRunner([.success()])
    let remote = try #require(record.cleanupBindings?.remoteHead)
    let service = GitHubMergeCleanupService(
      executor: runner, localAdapter: local, liveRemoteHead: { _ in remote })

    let result = await service.run(record)

    #expect(result.progress.completed == [.switchBranch, .deleteLocalHead, .deleteRemoteHead])
    #expect(result.progress.remaining.isEmpty)
    #expect(await local.calls == [.switchBranch, .deleteLocalHead])
    #expect(await runner.requests.count == 1)
    #expect(
      await runner.requests.first?.path
        == "repos/fork/widgets/git/refs/heads/feature")
  }

  @Test
  func aRemoteBranchGitHubAlreadyDeletedCountsAsDone() async throws {
    let record = try cleanupRecord(fixture: try GitHubMutationFixture())
    let runner = RecordingGitHubRunner([GitHubHTTPResult(statusCode: 404)])
    let service = GitHubMergeCleanupService(
      executor: runner, localAdapter: RecordingCleanupLocalAdapter(results: [true, true]),
      liveRemoteHead: {
        try await GitHubService(executor: runner).liveHeadIfPresent(
          repository: $0.repositoryID, fullRef: $0.fullRef)
      })

    let result = await service.run(record)

    #expect(result.progress.remaining.isEmpty)
    #expect(await runner.requests.count == 1)
  }

  @Test
  func aFailedReadOfTheRemoteBranchIsNotCalledAChange() async throws {
    let record = try cleanupRecord(fixture: try GitHubMutationFixture())
    let service = GitHubMergeCleanupService(
      executor: RecordingGitHubRunner([]),
      localAdapter: RecordingCleanupLocalAdapter(results: [true, true]),
      liveRemoteHead: { _ in throw GitHubServiceError.unreachable })

    let result = await service.run(record)

    #expect(result.steps.last?.diagnosticCode == "github_cleanup_remote_head_unreadable")
  }

  @Test
  func concreteAdapterRefusesStaleSwitchTargetOIDInsideQueue() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.branch("feature")
    try repo.switchTo("feature")
    let capturedMain = try GitObjectID(repo.objectID("refs/heads/main"))
    let gate = GitHubAsyncGate()
    let queuedRepo = try BranchMutationRepositoryProxy(repo, gate: gate)
    let adapter = GitHubMergeCleanupLocalAdapter(
      mutationService: queuedRepo.service,
      validate: { binding in
        guard case .switchBranch(_, let target, _) = binding,
          let live = try? GitObjectID(repo.objectID(target.fullRef))
        else { return false }
        return live == target.objectID
      })
    let task = Task {
      await adapter.switchBranch(
        repositoryID: repo.repositoryID,
        target: try! GitHubLocalRefIdentity(
          fullRef: "refs/heads/main", objectID: capturedMain),
        operationID: "stale-switch")
    }
    await gate.waitUntilEntered()
    try repo.write("new.txt", "new\n")
    try repo.commitAll("move target")
    try repo.git(["branch", "-f", "main", "HEAD"])
    await gate.open()

    #expect(await task.value.status == .failed)
    #expect(try repo.currentBranch() == "feature")
  }

  @Test
  func concreteAdapterRefusesStaleLocalHeadOIDInsideQueue() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.branch("feature")
    let capturedFeature = try GitObjectID(repo.objectID("refs/heads/feature"))
    let gate = GitHubAsyncGate()
    let queuedRepo = try BranchMutationRepositoryProxy(repo, gate: gate)
    let adapter = GitHubMergeCleanupLocalAdapter(
      mutationService: queuedRepo.service, validate: { _ in true })
    let task = Task {
      await adapter.deleteBranch(
        repositoryID: repo.repositoryID,
        target: try! GitHubLocalRefIdentity(
          fullRef: "refs/heads/feature", objectID: capturedFeature),
        operationID: "stale-delete")
    }
    await gate.waitUntilEntered()
    try repo.git(["commit", "--allow-empty", "-m", "move branch"])
    try repo.git(["branch", "-f", "feature", "HEAD"])
    await gate.open()

    #expect(await task.value.status == .failed)
    #expect(try repo.refExists("refs/heads/feature"))
  }

  @Test
  func concreteAdapterRefusesDeletingCurrentHead() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.branch("feature")
    try repo.switchTo("feature")
    let head = try GitHubLocalRefIdentity(
      fullRef: "refs/heads/feature",
      objectID: GitObjectID(repo.objectID("refs/heads/feature")))
    let adapter = GitHubMergeCleanupLocalAdapter(
      mutationService: repo.service, validate: { _ in true })

    #expect(
      (await adapter.deleteBranch(
        repositoryID: repo.repositoryID, target: head,
        operationID: "delete-current")).status == .failed)
    #expect(try repo.refExists("refs/heads/feature"))
  }

  @Test
  func concreteAdapterRefusesBranchCheckedOutInOtherWorktree() async throws {
    let repo = try BranchMutationRepository()
    let worktree = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-cleanup-worktree-\(UUID().uuidString)")
    defer {
      _ = repo.gitResult(["worktree", "remove", "--force", worktree.path])
      try? FileManager.default.removeItem(at: worktree)
      repo.remove()
    }
    try repo.branch("feature")
    try repo.git(["worktree", "add", worktree.path, "feature"])
    let head = try GitHubLocalRefIdentity(
      fullRef: "refs/heads/feature",
      objectID: GitObjectID(repo.objectID("refs/heads/feature")))
    let adapter = GitHubMergeCleanupLocalAdapter(
      mutationService: repo.service, validate: { _ in true })

    #expect(
      (await adapter.deleteBranch(
        repositoryID: repo.repositoryID, target: head,
        operationID: "delete-other-worktree")).status == .failed)
    #expect(try repo.refExists("refs/heads/feature"))
  }

  private func cleanupRecord(fixture: GitHubMutationFixture) throws
    -> GitHubDurableUnresolvedMutation
  {
    let progress = try GitHubMergeCleanupProgress(
      requested: [.switchBranch, .deleteLocalHead, .deleteRemoteHead], completed: [])
    let bindings = try GitHubMergeCleanupBindings(
      progress: progress, localRepositoryID: GitRepositoryID(root: "/repo"),
      localHead: GitHubLocalRefIdentity(
        fullRef: "refs/heads/feature", objectID: fixture.localOID),
      switchTarget: GitHubLocalRefIdentity(
        fullRef: "refs/heads/main", objectID: fixture.headOID),
      remoteHead: GitHubHeadRefIdentity(
        repositoryID: fixture.headRepository, fullRef: "refs/heads/feature",
        objectID: fixture.headOID))
    return try GitHubDurableUnresolvedMutation(
      operationID: "complete-cleanup", kind: .merge,
      target: .merge(
        GitHubPullRequestID(repositoryID: fixture.repository, number: 7),
        head: GitHubHeadRefIdentity(
          repositoryID: fixture.headRepository, fullRef: "refs/heads/feature",
          objectID: fixture.headOID)),
      intendedConsequence: .merge(.immediate), cleanup: progress,
      cleanupBindings: bindings)
  }
}

private struct BranchMutationRepositoryProxy {
  let service: GitRepositoryMutationService

  init(_ repository: BranchMutationRepository, gate: GitHubAsyncGate) throws {
    service = GitRepositoryMutationService(
      commandRunner: GitProcessCommandRunner(),
      operationQueue: GitOperationQueue(beforeStartGateOpen: { await gate.wait() }))
  }
}
