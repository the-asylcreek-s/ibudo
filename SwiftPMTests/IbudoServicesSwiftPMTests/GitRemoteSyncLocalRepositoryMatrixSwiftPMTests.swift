import Foundation
import IbudoCore
import IbudoServices
import Testing

extension GitRemoteSyncLocalRepositorySwiftPMTests {
  @Test
  func unbornAttachedRepositoryFetchesExactConfiguredRemote() async throws {
    let repository = try DisposableRemoteSyncRepository(createInitialCommit: false)
    defer { repository.remove() }
    let harness = RemoteSyncLocalHarness(repository: repository)
    let authority = try await harness.authority("unborn-fetch-authority")

    let result = await harness.service.execute(
      action: .fetch(try GitRemoteName("upstream")), capturedAuthority: authority,
      operationID: GitOperationID("unborn-fetch"),
      requestID: GitRequestID("unborn-fetch"))

    #expect(authority.localFullRef == (try GitFullRef("refs/heads/topic")))
    #expect(authority.localObjectID == nil)
    #expect(result.outcome == .succeeded)
    #expect(await harness.runner.networkArguments() == [["fetch", "--", "upstream"]])
  }

  @Test
  func selectedFetchUpdatesAheadBehindInputWithoutFetchingAnotherRemote() async throws {
    let repository = try DisposableRemoteSyncRepository()
    defer { repository.remove() }
    let otherBare = "\(repository.root)/other.git"
    _ = try DisposableRemoteSyncRepository.run(["init", "--bare", otherBare])
    try repository.git(["remote", "add", "other", otherBare])
    _ = try repository.makeExternalCommit(contents: "remote\n")
    let harness = RemoteSyncLocalHarness(repository: repository)
    let authority = try await harness.authority("fetch-authority")

    let result = await harness.service.execute(
      action: .fetch(try GitRemoteName("upstream")), capturedAuthority: authority,
      operationID: GitOperationID("fetch"), requestID: GitRequestID("fetch"))

    #expect(result.outcome == .succeeded)
    #expect(await harness.runner.networkArguments() == [["fetch", "--", "upstream"]])
    #expect(
      try repository.gitOutput([
        "rev-list", "--left-right", "--count", "HEAD...@{upstream}",
      ]) == "0\t1")
    #expect(try repository.bareRefIfPresent("refs/heads/review") != nil)
    let otherRemoteRef = try? DisposableRemoteSyncRepository.run([
      "--git-dir", otherBare, "rev-parse", "--verify", "refs/heads/review",
    ])
    #expect(otherRemoteRef == nil)
  }

  @Test(arguments: ["--all", "-evil"])
  func optionLikeRemoteIsExactForFetchPushPublishAndReadback(_ name: String) async throws {
    let repository = try DisposableRemoteSyncRepository(remoteName: name)
    defer { repository.remove() }
    let harness = RemoteSyncLocalHarness(repository: repository)
    var authority = try await harness.authority("fetch-option")
    _ = await harness.service.execute(
      action: .fetch(try GitRemoteName(name)), capturedAuthority: authority,
      operationID: GitOperationID("fetch-\(name)"), requestID: GitRequestID("fetch-\(name)"))
    try repository.git(["commit", "--allow-empty", "-m", "push option"])
    authority = try await harness.authority("push-option")
    let push = await harness.service.execute(
      action: .push, capturedAuthority: authority,
      operationID: GitOperationID("push-\(name)"), requestID: GitRequestID("push-\(name)"))
    try repository.git(["checkout", "-b", "published"])
    try repository.git(["commit", "--allow-empty", "-m", "publish option"])
    authority = try await harness.authority("publish-option")
    let publish = await harness.service.execute(
      action: .publish(try GitRemoteName(name)), capturedAuthority: authority,
      operationID: GitOperationID("publish-\(name)"),
      requestID: GitRequestID("publish-\(name)"))

    #expect(push.outcome == .succeeded)
    #expect(publish.outcome == .succeeded)
    #expect(
      await harness.runner.networkArguments() == [
        ["fetch", "--", name],
        ["ls-remote", "--", name, "refs/heads/review"],
        ["push", "--porcelain", "--", name, "refs/heads/topic:refs/heads/review"],
        ["ls-remote", "--", name, "refs/heads/published"],
        [
          "push", "--porcelain", "--set-upstream", "--", name,
          "refs/heads/published:refs/heads/published",
        ],
      ])
  }

  @Test
  func optionLikePullUpstreamStartsNoNetworkProcess() async throws {
    let repository = try DisposableRemoteSyncRepository(remoteName: "-evil")
    defer { repository.remove() }
    let harness = RemoteSyncLocalHarness(repository: repository)
    let authority = try await harness.authority("pull-option")
    let commandRunner = RecordingGitCommandRunner(base: GitProcessCommandRunner())
    let service = GitRemoteSyncService(
      commandRunner: commandRunner, operationQueue: GitOperationQueue(),
      authorityAcquirer: harness.authorityService,
      contextGeneration: { _ in 1 })

    let result = await service.execute(
      action: .pull, capturedAuthority: authority,
      operationID: GitOperationID("pull-option"), requestID: GitRequestID("pull-option"))

    #expect(result.outcome == .notApplied(.rejected))
    #expect(result.commandStartDisposition == .notStarted)
    #expect(result.diagnosticCode == "git_remote_pull_option_like_remote")
    #expect(await commandRunner.requests.isEmpty)
    #expect(await harness.runner.networkArguments().isEmpty)
  }

  @Test
  func ordinaryFastForwardPullUsesExactRemoteRefWithoutPolicyOverrides() async throws {
    let repository = try DisposableRemoteSyncRepository()
    defer { repository.remove() }
    let remoteHead = try repository.makeExternalCommit(contents: "fast-forward\n")
    let harness = RemoteSyncLocalHarness(repository: repository)
    let authority = try await harness.authority("pull-ff")

    let result = await harness.service.execute(
      action: .pull, capturedAuthority: authority,
      operationID: GitOperationID("pull-ff"), requestID: GitRequestID("pull-ff"))

    #expect(result.outcome == .succeeded)
    #expect(try repository.gitOutput(["rev-parse", "HEAD"]) == remoteHead)
    #expect(
      await harness.runner.networkArguments() == [
        ["pull", "--no-edit", "upstream", "refs/heads/review"]
      ])
  }

  @Test(arguments: ["merge", "rebase", "ff-only"])
  func pullConfigurationOwnsMergeRebaseAndFastForwardPolicy(_ policy: String) async throws {
    let repository = try DisposableRemoteSyncRepository()
    defer { repository.remove() }
    if policy == "rebase" {
      try repository.git(["config", "pull.rebase", "true"])
    } else {
      try repository.git(["config", "pull.rebase", "false"])
    }
    if policy == "merge" {
      try repository.git(["config", "pull.ff", "false"])
      try repository.write("local merge\n", to: "local.txt")
      try repository.git(["commit", "-am", "local merge"])
    } else if policy == "rebase" {
      try repository.write("local rebase\n", to: "local.txt")
      try repository.git(["commit", "-am", "local rebase"])
    } else {
      try repository.git(["config", "pull.ff", "only"])
    }
    let remoteHead = try repository.makeExternalCommit(contents: "remote \(policy)\n")
    let harness = RemoteSyncLocalHarness(repository: repository)
    let authority = try await harness.authority("policy-\(policy)")

    let result = await harness.service.execute(
      action: .pull, capturedAuthority: authority,
      operationID: GitOperationID("policy-\(policy)"),
      requestID: GitRequestID("policy-\(policy)"))

    #expect(result.outcome == .succeeded)
    let parents = try repository.gitOutput(["rev-list", "--parents", "-n", "1", "HEAD"])
      .split(separator: " ").count
    #expect(policy == "merge" ? parents == 3 : parents == 2)
    #expect(try repository.gitOutput(["merge-base", "--is-ancestor", remoteHead, "HEAD"]).isEmpty)
    let command = await harness.runner.networkArguments().first
    #expect(command == ["pull", "--no-edit", "upstream", "refs/heads/review"])
    #expect(
      command?.contains(where: {
        ["--rebase", "--no-rebase", "--ff", "--ff-only", "--no-ff"].contains($0)
      }) == false)
  }

  @Test
  func dirtyTreePullRefusalAndSuccessRemainGitOwnedWithoutStashOrReset() async throws {
    let refusing = try DisposableRemoteSyncRepository()
    defer { refusing.remove() }
    try refusing.write("local dirty\n", to: "shared.txt")
    _ = try refusing.makeExternalCommit(contents: "remote conflict\n")
    let refusingHarness = RemoteSyncLocalHarness(repository: refusing)
    let refusingAuthority = try await refusingHarness.authority("dirty-refuse")
    let originalHead = try #require(refusingAuthority.localObjectID).rawValue
    let refused = await refusingHarness.service.execute(
      action: .pull, capturedAuthority: refusingAuthority,
      operationID: GitOperationID("dirty-refuse"), requestID: GitRequestID("dirty-refuse"))
    #expect(refused.outcome == .notApplied(.rejected))
    #expect(try refusing.gitOutput(["rev-parse", "HEAD"]) == originalHead)
    #expect(try refusing.gitOutput(["status", "--porcelain"]).contains("shared.txt"))
    #expect(try refusing.gitOutput(["stash", "list"]).isEmpty)

    let succeeding = try DisposableRemoteSyncRepository()
    defer { succeeding.remove() }
    try succeeding.write("still dirty\n", to: "local.txt")
    let remoteHead = try succeeding.makeExternalCommit(contents: "remote safe\n")
    let succeedingHarness = RemoteSyncLocalHarness(repository: succeeding)
    let succeedingAuthority = try await succeedingHarness.authority("dirty-success")
    let succeeded = await succeedingHarness.service.execute(
      action: .pull, capturedAuthority: succeedingAuthority,
      operationID: GitOperationID("dirty-success"), requestID: GitRequestID("dirty-success"))
    #expect(succeeded.outcome == .succeeded)
    #expect(try succeeding.gitOutput(["rev-parse", "HEAD"]) == remoteHead)
    #expect(try succeeding.gitOutput(["status", "--porcelain"]).contains("local.txt"))
    #expect(try succeeding.gitOutput(["stash", "list"]).isEmpty)
  }

  @Test
  func conflictedPullPreservesContinuationForUserAction() async throws {
    let repository = try DisposableRemoteSyncRepository()
    defer { repository.remove() }
    try repository.git(["config", "pull.rebase", "false"])
    try repository.write("local committed\n", to: "shared.txt")
    try repository.git(["commit", "-am", "local conflict"])
    _ = try repository.makeExternalCommit(contents: "remote committed\n")
    let harness = RemoteSyncLocalHarness(repository: repository)
    let authority = try await harness.authority("conflict")

    let result = await harness.service.execute(
      action: .pull, capturedAuthority: authority,
      operationID: GitOperationID("conflict"), requestID: GitRequestID("conflict"))

    #expect(result.outcome == .needsUserAction)
    #expect(try repository.gitOutput(["status", "--porcelain"]).contains("UU shared.txt"))
    #expect(try repository.gitOutput(["rev-parse", "--verify", "MERGE_HEAD"]).isEmpty == false)
    #expect(try repository.gitOutput(["stash", "list"]).isEmpty)
  }

  @Test(arguments: [false, true])
  func nonFastForwardPushIsNotAppliedAndRemoteTruthIsPreserved(fetchFirst: Bool) async throws {
    let repository = try DisposableRemoteSyncRepository()
    defer { repository.remove() }
    try repository.git(["commit", "--allow-empty", "-m", "local push"])
    let remoteHead = try repository.makeExternalCommit(contents: "remote advance\n")
    let harness = RemoteSyncLocalHarness(repository: repository)
    if fetchFirst { try repository.git(["fetch", "upstream"]) }
    let authority = try await harness.authority("non-ff")

    let result = await harness.service.execute(
      action: .push, capturedAuthority: authority,
      operationID: GitOperationID("non-ff"), requestID: GitRequestID("non-ff"))

    #expect(result.outcome == .notApplied(.rejected))
    #expect(result.diagnosticCode == "git_remote_push_non_fast_forward")
    #expect(try repository.bareRef("refs/heads/review") == remoteHead)
    #expect(
      await harness.runner.networkArguments() == [
        ["ls-remote", "--", "upstream", "refs/heads/review"],
        ["push", "--porcelain", "--", "upstream", "refs/heads/topic:refs/heads/review"],
      ])
  }
}

private struct RemoteSyncLocalHarness {
  let repository: DisposableRemoteSyncRepository
  let runner: RecordingGitCommandRunner
  let authorityService: GitRemoteSyncAuthorityService
  let service: GitRemoteSyncService

  init(repository: DisposableRemoteSyncRepository) {
    self.repository = repository
    let runner = RecordingGitCommandRunner(base: GitProcessCommandRunner())
    self.runner = runner
    authorityService = GitRemoteSyncAuthorityService(commandRunner: runner)
    service = GitRemoteSyncService(
      commandRunner: runner, operationQueue: GitOperationQueue(),
      authorityAcquirer: authorityService,
      contextGeneration: { _ in 1 })
  }

  func authority(_ id: String) async throws -> GitRemoteSyncAuthority {
    try await authorityService.acquire(
      repoRoot: repository.local, contextGeneration: 1, requestID: GitRequestID(id))
  }
}

private actor RecordingGitCommandRunner: GitCommandRunning {
  private let base: GitCommandRunning
  private(set) var requests: [GitCommandRequest] = []

  init(base: GitCommandRunning) { self.base = base }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    requests.append(request)
    return await base.run(request)
  }

  func networkArguments() -> [[String]] {
    requests.map(\.arguments).filter {
      guard let command = $0.first else { return false }
      return ["fetch", "pull", "push", "ls-remote"].contains(command)
    }
  }
}
