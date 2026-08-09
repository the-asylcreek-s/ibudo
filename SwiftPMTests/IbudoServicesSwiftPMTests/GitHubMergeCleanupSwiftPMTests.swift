import Foundation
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
  func typedLocalAdapterDeletesAnUnchangedDivergentHead() async throws {
    let repo = try BranchMutationRepository()
    defer { repo.remove() }
    try repo.branch("feature")
    try repo.switchTo("feature")
    try repo.write("feature.txt", "feature\n")
    try repo.commitAll("feature")
    try repo.switchTo("main")
    let featureOID = try GitObjectID(repo.objectID("refs/heads/feature"))
    let recorder = GitHubCleanupBindingRecorder()
    let adapter = GitHubMergeCleanupLocalAdapter(
      mutationService: repo.service, validate: { await recorder.validate($0) })

    let switchTarget = try GitHubLocalRefIdentity(
      fullRef: "refs/heads/feature", objectID: featureOID)
    #expect(
      (await adapter.deleteBranch(
        repositoryID: repo.repositoryID,
        target: switchTarget,
        operationID: "cleanup-delete")).status == .completed)
    #expect(await recorder.bindings.count >= 2)
    #expect(!(try repo.refExists("refs/heads/feature")))
  }

  @Test
  func typedLocalAdapterSwitchesAndFastForwardsFromCapturedRemote() async throws {
    let repo = try BranchMutationRepository()
    let remote = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-cleanup-remote-\(UUID().uuidString)")
    defer {
      repo.remove()
      try? FileManager.default.removeItem(at: remote)
    }
    try repo.git(["init", "--bare", remote.path])
    try repo.git(["remote", "add", "origin", remote.path])
    try repo.git(["push", "--set-upstream", "origin", "main"])
    try repo.git(["branch", "--unset-upstream", "main"])
    let capturedMain = try GitObjectID(repo.objectID("refs/heads/main"))
    try repo.branch("feature")
    try repo.switchTo("feature")
    try repo.git(["switch", "-c", "remote-main", "main"])
    try repo.write("remote.txt", "remote\n")
    try repo.commitAll("advance remote main")
    let remoteMain = try repo.objectID("HEAD")
    try repo.git(["push", "origin", "remote-main:main"])
    try repo.switchTo("feature")
    try repo.git(["branch", "-D", "remote-main"])
    let adapter = GitHubMergeCleanupLocalAdapter(
      mutationService: repo.service, validate: { _ in true })

    let result = await adapter.switchBranch(
      repositoryID: repo.repositoryID,
      target: try GitHubLocalRefIdentity(
        fullRef: "refs/heads/main", objectID: capturedMain),
      remote: try GitHubMergeSwitchRemote(
        remoteName: "origin", fullRef: "refs/heads/main"),
      operationID: "switch-and-fast-forward")

    #expect(result.status == .completed)
    #expect(try repo.currentBranch() == "main")
    #expect(try repo.objectID("refs/heads/main") == remoteMain)
  }

  @Test
  func typedLocalAdapterRefusesNonFastForwardUpdate() async throws {
    let repo = try BranchMutationRepository()
    let remote = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-cleanup-diverged-remote-\(UUID().uuidString)")
    defer {
      repo.remove()
      try? FileManager.default.removeItem(at: remote)
    }
    try repo.git(["init", "--bare", remote.path])
    try repo.git(["remote", "add", "origin", remote.path])
    try repo.git(["push", "origin", "main"])
    try repo.git(["switch", "-c", "remote-main", "main"])
    try repo.write("remote.txt", "remote\n")
    try repo.commitAll("advance remote main")
    try repo.git(["push", "origin", "remote-main:main"])
    try repo.switchTo("main")
    try repo.write("local.txt", "local\n")
    try repo.commitAll("advance local main")
    let capturedMain = try GitObjectID(repo.objectID("refs/heads/main"))
    try repo.branch("feature")
    try repo.switchTo("feature")
    let adapter = GitHubMergeCleanupLocalAdapter(
      mutationService: repo.service, validate: { _ in true })

    let result = await adapter.switchBranch(
      repositoryID: repo.repositoryID,
      target: try GitHubLocalRefIdentity(
        fullRef: "refs/heads/main", objectID: capturedMain),
      remote: try GitHubMergeSwitchRemote(
        remoteName: "origin", fullRef: "refs/heads/main"),
      operationID: "refuse-non-fast-forward")

    #expect(result.status == .failed)
    #expect(result.diagnosticCode == "git_branch_fast_forward_failed")
    #expect(try repo.currentBranch() == "main")
    #expect(try repo.objectID("refs/heads/main") == capturedMain.rawValue)
  }

  @Test
  func cleanupContinuesRemoteDeleteAfterLocalDeleteFailure() async throws {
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
      runner: runner, localAdapter: local,
      liveRemoteHead: { _ in bindings.remoteHead })
    let result = await service.run(record)

    #expect(result.progress.completed == [.switchBranch, .deleteRemoteHead])
    #expect(result.steps.map(\.status) == [.completed, .failed, .completed])
    #expect(await local.calls == [.switchBranch, .deleteLocalHead])
    #expect(await runner.requests.count == 1)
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

    #expect(result.progress.completed == [.switchBranch])
    #expect(await local.calls == [.switchBranch])
  }
}
