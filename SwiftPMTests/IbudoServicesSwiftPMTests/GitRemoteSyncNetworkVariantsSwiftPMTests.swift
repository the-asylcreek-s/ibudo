import Foundation
import IbudoCore
import IbudoServices
import Testing

extension GitRemoteSyncLocalRepositorySwiftPMTests {
  @Test
  func fetchPruneRemovesAStaleRemoteTrackingRef() async throws {
    let repository = try DisposableRemoteSyncRepository()
    defer { repository.remove() }
    try repository.git(["push", "upstream", "topic:refs/heads/stale"])
    try repository.bareGit(["update-ref", "-d", "refs/heads/stale"])
    let harness = RemoteSyncLocalHarness(repository: repository)
    let authority = try await harness.authority("prune-authority")
    let upstream = try GitRemoteName("upstream")

    let plain = await harness.service.execute(
      action: .fetch(upstream), capturedAuthority: authority,
      operationID: GitOperationID("plain"), requestID: GitRequestID("plain"))
    #expect(plain.outcome == .succeeded)
    #expect((try? repository.gitOutput(["rev-parse", "--verify", "refs/remotes/upstream/stale"])) != nil)

    let pruned = await harness.service.execute(
      action: .fetchPrune(upstream), capturedAuthority: authority,
      operationID: GitOperationID("prune"), requestID: GitRequestID("prune"))
    #expect(pruned.outcome == .succeeded)
    #expect((try? repository.gitOutput(["rev-parse", "--verify", "refs/remotes/upstream/stale"])) == nil)
    #expect(
      await harness.runner.networkArguments() == [
        ["fetch", "--", "upstream"], ["fetch", "--prune", "--", "upstream"],
      ])
  }

  /// `fetch --all` exits non-zero when any remote fails, so a broken remote makes the whole
  /// operation `notApplied(.rejected)` even though the healthy remote was fetched and refreshed.
  @Test
  func fetchAllWithOneBrokenRemoteIsRejectedButStillRefreshes() async throws {
    let repository = try DisposableRemoteSyncRepository()
    defer { repository.remove() }
    try repository.git(["remote", "add", "broken", "\(repository.root)/missing.git"])
    let remoteHead = try repository.makeExternalCommit(contents: "remote\n")
    let harness = RemoteSyncLocalHarness(repository: repository)
    let authority = try await harness.authority("fetch-all-authority")

    let result = await harness.service.execute(
      action: .fetchAll, capturedAuthority: authority,
      operationID: GitOperationID("fetch-all"), requestID: GitRequestID("fetch-all"))

    #expect(result.outcome == .notApplied(.rejected))
    #expect(result.localRefreshEffect != nil)
    #expect(try repository.gitOutput(["rev-parse", "refs/remotes/upstream/review"]) == remoteHead)
    #expect(await harness.runner.networkArguments() == [["fetch", "--all"]])
  }

  @Test
  func fetchAllSucceedsWhenEveryRemoteIsHealthy() async throws {
    let repository = try DisposableRemoteSyncRepository()
    defer { repository.remove() }
    let other = "\(repository.root)/other.git"
    _ = try DisposableRemoteSyncRepository.run(["init", "--bare", other])
    try repository.git(["remote", "add", "other", other])
    let harness = RemoteSyncLocalHarness(repository: repository)
    let authority = try await harness.authority("fetch-all-ok")

    let result = await harness.service.execute(
      action: .fetchAll, capturedAuthority: authority,
      operationID: GitOperationID("fetch-all-ok"), requestID: GitRequestID("fetch-all-ok"))

    #expect(result.outcome == .succeeded)
  }

  @Test(arguments: [GitRemoteSyncAction.pullMerge, .pullRebase])
  func divergedPullIntegratesWithTheChosenStrategy(_ action: GitRemoteSyncAction) async throws {
    let repository = try DisposableRemoteSyncRepository()
    defer { repository.remove() }
    try repository.write("local change\n", to: "local.txt")
    try repository.git(["commit", "-am", "local change"])
    let remoteHead = try repository.makeExternalCommit(contents: "remote change\n")
    let harness = RemoteSyncLocalHarness(repository: repository)
    let authority = try await harness.authority("diverged")

    let result = await harness.service.execute(
      action: action, capturedAuthority: authority,
      operationID: GitOperationID("diverged"), requestID: GitRequestID("diverged"))

    #expect(result.outcome == .succeeded)
    let parents = try repository.gitOutput(["rev-list", "--parents", "-n", "1", "HEAD"])
      .split(separator: " ").count
    #expect(action == .pullMerge ? parents == 3 : parents == 2)
    #expect(try repository.gitOutput(["merge-base", "--is-ancestor", remoteHead, "HEAD"]).isEmpty)
    let expected =
      action == .pullMerge
      ? ["pull", "--no-edit", "--no-rebase", "upstream", "refs/heads/review"]
      : ["pull", "--rebase", "upstream", "refs/heads/review"]
    #expect(await harness.runner.networkArguments() == [expected])
  }

  @Test(arguments: [GitRemoteSyncAction.pullMerge, .pullRebase])
  func conflictedPullNeedsUserAction(_ action: GitRemoteSyncAction) async throws {
    let repository = try DisposableRemoteSyncRepository()
    defer { repository.remove() }
    try repository.write("local committed\n", to: "shared.txt")
    try repository.git(["commit", "-am", "local conflict"])
    _ = try repository.makeExternalCommit(contents: "remote committed\n")
    let harness = RemoteSyncLocalHarness(repository: repository)
    let authority = try await harness.authority("pull-conflict")

    let result = await harness.service.execute(
      action: action, capturedAuthority: authority,
      operationID: GitOperationID("pull-conflict"), requestID: GitRequestID("pull-conflict"))

    #expect(result.outcome == .needsUserAction)
    #expect(result.diagnosticCode == "git_remote_pull_needs_user_action")
    #expect(try repository.gitOutput(["status", "--porcelain"]).contains("shared.txt"))
  }

  @Test
  func deleteRemoteBranchRemovesTheConfirmedBranchWithoutForce() async throws {
    let fixture = try await DeleteFixture.make()
    defer { fixture.repository.remove() }

    let result = await fixture.run()

    #expect(result.outcome == .succeeded)
    #expect(result.diagnosticCode == "git_remote_delete_applied")
    #expect(try fixture.repository.bareRefIfPresent("refs/heads/feature") == nil)
    #expect(try fixture.repository.bareRefIfPresent("refs/heads/review") != nil)
    #expect(
      await fixture.harness.runner.networkArguments() == [
        ["ls-remote", "--symref", "--", "upstream", "HEAD"],
        ["ls-remote", "--", "upstream", "refs/heads/feature"],
        ["push", "--porcelain", "--delete", "--", "upstream", "refs/heads/feature"],
        ["ls-remote", "--", "upstream", "refs/heads/feature"],
      ])
  }

  @Test
  func deleteRemoteBranchRejectedByAHookKeepsTheBranch() async throws {
    let fixture = try await DeleteFixture.make()
    defer { fixture.repository.remove() }
    let hook = "\(fixture.repository.bare)/hooks/pre-receive"
    try Data("#!/bin/sh\nexit 1\n".utf8).write(to: URL(fileURLWithPath: hook))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)

    let result = await fixture.run()

    #expect(result.outcome == .notApplied(.rejected))
    #expect(result.diagnosticCode == "git_remote_delete_rejected")
    #expect(try fixture.repository.bareRef("refs/heads/feature") == fixture.objectID.rawValue)
  }

  @Test
  func deleteRemoteBranchRefusesAnOidThatChangedSinceConfirmation() async throws {
    let fixture = try await DeleteFixture.make()
    defer { fixture.repository.remove() }
    try fixture.repository.git(["commit", "--allow-empty", "-m", "moved"])
    try fixture.repository.git(["push", "upstream", "topic:refs/heads/feature"])

    let result = await fixture.run()

    #expect(result.outcome == .notApplied(.rejected))
    #expect(result.diagnosticCode == "git_remote_delete_oid_changed")
    #expect(try fixture.repository.bareRefIfPresent("refs/heads/feature") != nil)
    #expect(await fixture.harness.runner.networkArguments().allSatisfy { $0.first != "push" })
  }

  @Test
  func deleteRemoteBranchAlreadyGoneIsNotAppliedWithoutPushing() async throws {
    let fixture = try await DeleteFixture.make()
    defer { fixture.repository.remove() }
    try fixture.repository.bareGit(["update-ref", "-d", "refs/heads/feature"])

    let result = await fixture.run()

    #expect(result.outcome == .notApplied(.rejected))
    #expect(result.diagnosticCode == "git_remote_delete_absent")
    #expect(await fixture.harness.runner.networkArguments().allSatisfy { $0.first != "push" })
  }

  @Test
  func deleteRemoteBranchRefusesTheRemoteDefaultBranch() async throws {
    let fixture = try await DeleteFixture.make()
    defer { fixture.repository.remove() }
    try fixture.repository.bareGit(["symbolic-ref", "HEAD", "refs/heads/feature"])

    let result = await fixture.run()

    #expect(result.outcome == .notApplied(.rejected))
    #expect(result.diagnosticCode == "git_remote_delete_default_branch")
    #expect(try fixture.repository.bareRefIfPresent("refs/heads/feature") != nil)
    #expect(await fixture.harness.runner.networkArguments().allSatisfy { $0.first != "push" })
  }
}

/// A repository whose remote carries a second branch, `feature`, confirmed at its current object.
private struct DeleteFixture {
  let repository: DisposableRemoteSyncRepository
  let harness: RemoteSyncLocalHarness
  let authority: GitRemoteSyncAuthority
  let objectID: GitObjectID

  static func make() async throws -> DeleteFixture {
    let repository = try DisposableRemoteSyncRepository()
    try repository.git(["push", "upstream", "topic:refs/heads/feature"])
    let harness = RemoteSyncLocalHarness(repository: repository)
    return DeleteFixture(
      repository: repository, harness: harness,
      authority: try await harness.authority("delete-authority"),
      objectID: try GitObjectID(try repository.bareRef("refs/heads/feature")))
  }

  func run() async -> GitRemoteSyncServiceResult {
    await harness.service.execute(
      action: .deleteRemoteBranch(
        try! GitRemoteName("upstream"), try! GitFullRef("refs/heads/feature"), objectID),
      capturedAuthority: authority,
      operationID: GitOperationID("delete"), requestID: GitRequestID("delete"))
  }
}
