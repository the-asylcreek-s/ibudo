import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubMergeCleanupSwiftPMTests", .serialized)
struct GitHubMergeCleanupSwiftPMTests {
  @Test
  func remoteDeletionUsesForkHostAndLiteralEncodedEndpoint() throws {
    let fixture = try GitHubMutationFixture()
    let request = try GitHubService(commandRunner: RecordingGitHubRunner([]))
      .deleteRemoteHeadRequest(
        repository: fixture.headRepository, fullRef: "refs/heads/feature/a b",
        currentDirectory: "/repo")
    #expect(
      request.arguments.prefix(5) == [
        "api", "--hostname", "github.com", "--method", "DELETE",
      ])
    #expect(request.arguments.last == "repos/fork/widgets/git/refs/heads/feature%2Fa%20b")
    #expect(
      !request.arguments.contains(where: {
        $0.contains("{owner}") || $0.contains("{repo}") || $0.contains("GH_REPO")
      }))
  }

  @Test
  func cleanupDefaultsOff() throws {
    let progress = try GitHubMergeCleanupProgress(requested: [], completed: [])
    #expect(progress.remaining.isEmpty)
  }

  @Test
  func typedLocalAdapterUsesExactSwitchAndNonforceDeleteTargets() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.branch("feature")
    let featureOID = try GitObjectID(repo.objectID("refs/heads/feature"))
    let recorder = GitHubCleanupBindingRecorder()
    let adapter = GitHubMergeCleanupLocalAdapter(
      mutationService: repo.service, validate: { await recorder.validate($0) })

    let switchTarget = try GitHubLocalRefIdentity(
      fullRef: "refs/heads/feature", objectID: featureOID)
    #expect(
      await adapter.switchBranch(
        repositoryID: repo.repositoryID,
        target: switchTarget,
        operationID: "cleanup-switch"))
    try repo.switchTo("main")
    #expect(
      await adapter.deleteBranch(
        repositoryID: repo.repositoryID,
        target: switchTarget,
        operationID: "cleanup-delete"))
    #expect(await recorder.bindings.count >= 4)
    #expect(!(try repo.refExists("refs/heads/feature")))
  }

  @Test
  func cleanupStopsOnFirstFailureWithoutRemoteDeleteOrRollback() async throws {
    let fixture = try GitHubMutationFixture()
    let progress = try GitHubMergeCleanupProgress(
      requested: [.switchBranch, .deleteLocalHead, .deleteRemoteHead], completed: [])
    let localRepo = GitRepositoryID(root: "/repo")
    let bindings = try GitHubMergeCleanupBindings(
      progress: progress, localRepositoryID: localRepo,
      localHead: GitHubLocalRefIdentity(
        fullRef: "refs/heads/feature", objectID: fixture.localOID),
      switchTarget: GitHubLocalRefIdentity(
        fullRef: "refs/heads/main", objectID: fixture.headOID),
      remoteHead: GitHubHeadRefIdentity(
        repositoryID: fixture.headRepository, fullRef: "refs/heads/feature",
        objectID: fixture.headOID))
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "merge-cleanup", kind: .merge,
      target: .merge(
        GitHubPullRequestID(repositoryID: fixture.repository, number: 7),
        head: GitHubHeadRefIdentity(
          repositoryID: fixture.headRepository, fullRef: "refs/heads/feature",
          objectID: fixture.headOID)),
      intendedConsequence: .merge(.immediate), cleanup: progress,
      cleanupBindings: bindings)
    let local = RecordingCleanupLocalAdapter(results: [true, false])
    let runner = RecordingGitHubRunner([.success()])
    let service = GitHubMergeCleanupService(
      runner: runner, localAdapter: local, liveRemoteHead: { _ in nil })
    let result = await service.run(record)

    #expect(result.completed == [.switchBranch])
    #expect(await local.calls == [.switchBranch, .deleteLocalHead])
    #expect(await runner.requests.isEmpty)
  }

  @Test
  func successfulSideEffectReportsAdvancedProgressWhenPersistenceFails() async throws {
    let fixture = try GitHubMutationFixture()
    let progress = try GitHubMergeCleanupProgress(
      requested: [.switchBranch, .deleteLocalHead], completed: [])
    let bindings = try GitHubMergeCleanupBindings(
      progress: progress, localRepositoryID: GitRepositoryID(root: "/repo"),
      localHead: GitHubLocalRefIdentity(
        fullRef: "refs/heads/feature", objectID: fixture.localOID),
      switchTarget: GitHubLocalRefIdentity(
        fullRef: "refs/heads/main", objectID: fixture.headOID),
      remoteHead: nil)
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "persist-failure", kind: .merge,
      target: .merge(
        GitHubPullRequestID(repositoryID: fixture.repository, number: 7),
        head: GitHubHeadRefIdentity(
          repositoryID: fixture.headRepository, fullRef: "refs/heads/feature",
          objectID: fixture.headOID)),
      intendedConsequence: .merge(.immediate), cleanup: progress,
      cleanupBindings: bindings)
    let local = RecordingCleanupLocalAdapter(results: [true])
    let service = GitHubMergeCleanupService(
      runner: RecordingGitHubRunner([]), localAdapter: local,
      liveRemoteHead: { _ in nil }, persistProgress: { _, _ in false })

    let result = await service.run(record)

    #expect(result.completed == [.switchBranch])
    #expect(await local.calls == [.switchBranch])
  }
}
