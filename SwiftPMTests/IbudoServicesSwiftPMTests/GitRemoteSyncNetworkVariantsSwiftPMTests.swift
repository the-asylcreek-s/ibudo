import Foundation
import IbudoCore
@testable import IbudoServices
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
    #expect(result.diagnosticCode == "git_remote_fetch_all_partial")
    #expect(result.diagnosticMessage.hasPrefix("Failed: broken. "))
    #expect(result.localRefreshEffect != nil)
    #expect(try repository.gitOutput(["rev-parse", "refs/remotes/upstream/review"]) == remoteHead)
    #expect(await harness.runner.networkArguments() == [["fetch", "--all"]])
  }

  @Test
  func fetchAllWithAnAuthenticationFailureKeepsAuthenticationRequiredAndPartialCode() async throws {
    let repository = try DisposableRemoteSyncRepository()
    defer { repository.remove() }
    let harness = RemoteSyncLocalHarness(repository: repository)
    let authority = try await harness.authority("fetch-all-auth")
    let service = GitRemoteSyncService(
      commandRunner: AuthFailingFetchRunner(base: GitProcessCommandRunner()),
      operationQueue: GitOperationQueue(), authorityAcquirer: harness.authorityService,
      contextGeneration: { _ in 1 })

    let result = await service.execute(
      action: .fetchAll, capturedAuthority: authority,
      operationID: GitOperationID("fetch-all-auth"), requestID: GitRequestID("fetch-all-auth"))

    #expect(result.outcome == .authenticationRequired)
    #expect(result.diagnosticCode == "git_remote_fetch_all_partial")
  }

  @Test
  func detachedHeadRemoteSymrefLinesAreNotTheRemoteDefaultBranch() throws {
    func parse(_ output: String) -> GitRemoteHeadSymref {
      GitRemoteSyncParser.remoteHeadSymref(
        result: GitCommandResult(
          stdout: Data(output.utf8), stderr: Data(), exitCode: 0, commandSummary: "ls-remote"))
    }
    let oid = String(repeating: "a", count: 40)

    #expect(
      parse("ref: refs/heads/main\tHEAD\n\(oid)\tHEAD\n") == .branch(try GitFullRef("refs/heads/main")))
    #expect(
      parse("ref: refs/remotes/origin/main\trefs/remotes/origin/HEAD\n\(oid)\tHEAD\n") == .none)
    #expect(
      parse(
        "ref: refs/remotes/origin/main\trefs/remotes/origin/HEAD\nref: refs/heads/main\tHEAD\n")
        == .branch(try GitFullRef("refs/heads/main")))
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
        [
          "push", "--porcelain", "--delete",
          "--force-with-lease=refs/heads/feature:\(fixture.objectID.rawValue)",
          "--", "upstream", "refs/heads/feature",
        ],
        ["ls-remote", "--", "upstream", "refs/heads/feature"],
      ])
  }

  @Test
  func deleteRemoteBranchMovedBetweenPreflightAndPushIsRejectedAndKept() async throws {
    let fixture = try await DeleteFixture.make()
    defer { fixture.repository.remove() }
    // Only the runner's single hook touches it, while the service awaits that command.
    nonisolated(unsafe) let repository = fixture.repository
    let racing = BeforePushRunner(base: GitProcessCommandRunner()) {
      try? repository.git(["commit", "--allow-empty", "-m", "moved during delete"])
      try? repository.git(["push", "upstream", "topic:refs/heads/feature"])
    }
    let service = GitRemoteSyncService(
      commandRunner: racing, operationQueue: GitOperationQueue(),
      authorityAcquirer: fixture.harness.authorityService, contextGeneration: { _ in 1 })

    let result = await service.execute(
      action: fixture.action, capturedAuthority: fixture.authority,
      operationID: GitOperationID("delete-race"), requestID: GitRequestID("delete-race"))

    #expect(result.diagnosticCode == "git_remote_delete_oid_changed")
    #expect(try repository.bareRef("refs/heads/feature") != fixture.objectID.rawValue)
    #expect(try repository.bareRefIfPresent("refs/heads/feature") != nil)
  }

  @Test
  func anUnreachableRemoteIsNamedAndNothingIsLeftUnconfirmed() async throws {
    let repository = try DisposableRemoteSyncRepository()
    defer { repository.remove() }
    // Port 9 on this Mac: refused at once, without any network.
    try repository.git(["remote", "set-url", "upstream", "https://127.0.0.1:9/repo.git"])
    try repository.git(["config", "http.proxy", ""])
    let harness = RemoteSyncLocalHarness(repository: repository)
    let authority = try await harness.authority("offline")

    for action in [GitRemoteSyncAction.fetch(try GitRemoteName("upstream")), .pull, .push] {
      let result = await harness.service.execute(
        action: action, capturedAuthority: authority,
        operationID: GitOperationID("offline"), requestID: GitRequestID("offline"))

      #expect(result.outcome == .notApplied(.rejected))
      #expect(result.diagnosticCode == "git_remote_unreachable")
    }
  }

  @Test(arguments: [
    ("echo 'Lint found 3 problems' >&2", "Lint found 3 problems"),
    ("echo 'Lint found 3 problems'", "Lint found 3 problems"),
    ("echo 'lint.sh: Permission denied' >&2", "lint.sh: Permission denied"),
    ("echo 'ci.internal: Permission denied (publickey).' >&2", "ci.internal: Permission denied (publickey)."),
  ])
  func aLocalPrePushHooksOwnWordsAreTheReason(line: String, reason: String) async throws {
    let repository = try DisposableRemoteSyncRepository()
    defer { repository.remove() }
    let harness = RemoteSyncLocalHarness(repository: repository)
    try repository.git(["commit", "--allow-empty", "-m", "to push"])
    let authority = try await harness.authority("hook")
    let hooks = "\(repository.local)/.git/hooks"
    try FileManager.default.createDirectory(atPath: hooks, withIntermediateDirectories: true)
    let hook = "\(hooks)/pre-push"
    try Data("#!/bin/sh\n\(line)\nexit 1\n".utf8)
      .write(to: URL(fileURLWithPath: hook))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)

    let result = await harness.service.execute(
      action: .push, capturedAuthority: authority,
      operationID: GitOperationID("hook"), requestID: GitRequestID("hook"))

    #expect(result.outcome == .notApplied(.rejected))
    #expect(result.diagnosticMessage == reason)
  }

  @Test(arguments: [
    ("ERROR: Repository not found.", "Repository not found."),
    ("Host key verification failed.", "Host key verification failed."),
  ])
  func sshRemotesKeepTheReasonBeforeGitsGenericLine(printed: String, reason: String) {
    let stderr = """
      \(printed)
      fatal: Could not read from remote repository.

      Please make sure you have the correct access rights
      and the repository exists.
      """
    #expect(
      GitRemoteSyncParser.failureReason(
        .failed(exitCode: 128, stdout: Data(), stderr: Data(stderr.utf8))) == reason)
  }

  @Test
  func aBlockedPullKeepsTheFileNamesAndTheAdvice() {
    let stderr = """
      From github.com:owner/repo
         fc74b21..c098f7d  main       -> origin/main
      error: Your local changes to the following files would be overwritten by merge:
      \tone.txt
      \ttwo.txt
      Please commit your changes or stash them before you merge.
      error: The following untracked working tree files would be overwritten by merge:
      \tnew.txt
      Please move or remove them before you merge.
      Aborting
      """
    #expect(
      GitRemoteSyncParser.failureReason(
        .failed(exitCode: 1, stdout: Data(), stderr: Data(stderr.utf8)))
        == "Your local changes to the following files would be overwritten by merge: one.txt, two.txt. "
        + "Please commit your changes or stash them before you merge. "
        + "The following untracked working tree files would be overwritten by merge: new.txt. "
        + "Please move or remove them before you merge.")
  }

  @Test
  func aPullBlockedByStagedChangesKeepsTheFileNames() {
    let stderr = """
      error: Your local changes to the following files would be overwritten by merge:
        one.txt
      Merge with strategy ort failed.
      """
    #expect(
      GitRemoteSyncParser.failureReason(
        .failed(exitCode: 2, stdout: Data(), stderr: Data(stderr.utf8)))
        == "Your local changes to the following files would be overwritten by merge: one.txt.")
  }

  @Test
  func aHooksOwnErrorsAreKeptWhole() {
    let stderr = """
      error: lint problems:
        a.js: missing semicolon
      error: 1 test failed
      error: failed to push some refs to 'origin'
      """
    #expect(
      GitRemoteSyncParser.failureReason(
        .failed(exitCode: 1, stdout: Data(), stderr: Data(stderr.utf8)))
        == "lint problems: 1 test failed")
  }

  @Test
  func aParallelFetchNamesTheRemotesItMissed() {
    let stderr = """
      fatal: '/gone.git' does not appear to be a git repository
      could not fetch 'broken' (exit code: 128)
      error: could not fetch fork
      """
    #expect(
      GitRemoteSyncParser.unfetchedRemotes(
        .failed(exitCode: 1, stdout: Data(), stderr: Data(stderr.utf8))) == ["broken", "fork"])
  }

  @Test
  func aHooksNetworkErrorIsNotTakenForAnUnreachableRemote() async throws {
    let fixture = try await DeleteFixture.make()
    defer { fixture.repository.remove() }
    let hook = "\(fixture.repository.bare)/hooks/pre-receive"
    try Data("#!/bin/sh\necho 'curl: (6) Could not resolve host: ci.internal' >&2\nexit 1\n".utf8)
      .write(to: URL(fileURLWithPath: hook))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)

    let result = await fixture.run()

    #expect(result.diagnosticCode == "git_remote_delete_rejected")
  }

  @Test
  func deleteRemoteBranchRejectedByAHookKeepsTheBranch() async throws {
    let fixture = try await DeleteFixture.make()
    defer { fixture.repository.remove() }
    let hook = "\(fixture.repository.bare)/hooks/pre-receive"
    try Data("#!/bin/sh\necho 'error: Deletions are frozen.' >&2\nexit 1\n".utf8)
      .write(to: URL(fileURLWithPath: hook))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)

    let result = await fixture.run()

    #expect(result.outcome == .notApplied(.rejected))
    #expect(result.diagnosticCode == "git_remote_delete_rejected")
    #expect(result.diagnosticMessage == "Deletions are frozen.")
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

  var action: GitRemoteSyncAction {
    .deleteRemoteBranch(
      try! GitRemoteName("upstream"), try! GitFullRef("refs/heads/feature"), objectID)
  }

  func run() async -> GitRemoteSyncServiceResult {
    await harness.service.execute(
      action: action,
      capturedAuthority: authority,
      operationID: GitOperationID("delete"), requestID: GitRequestID("delete"))
  }
}

/// Runs `beforePush` once, just before the first `push` reaches git.
private actor BeforePushRunner: GitCommandRunning {
  private let base: GitCommandRunning
  private var beforePush: (@Sendable () -> Void)?

  init(base: GitCommandRunning, beforePush: @escaping @Sendable () -> Void) {
    self.base = base
    self.beforePush = beforePush
  }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    if request.arguments.first == "push", let hook = beforePush {
      beforePush = nil
      hook()
    }
    return await base.run(request)
  }
}

/// Fails every `fetch` with an authentication error; other commands run for real.
private struct AuthFailingFetchRunner: GitCommandRunning {
  let base: GitCommandRunning

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    guard request.arguments.first == "fetch" else { return await base.run(request) }
    return GitCommandResult(
      stdout: Data(), stderr: Data("fatal: Authentication failed for 'x'\n".utf8),
      exitCode: 128, commandSummary: "git fetch")
  }
}
