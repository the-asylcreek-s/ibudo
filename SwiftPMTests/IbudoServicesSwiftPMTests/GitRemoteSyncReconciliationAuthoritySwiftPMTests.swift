import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitRemoteSyncReconciliationAuthoritySwiftPMTests")
struct GitRemoteSyncReconciliationAuthoritySwiftPMTests {
  /// Reported, unlike a repository that merely changed: nothing else would tell the user.
  @Test(arguments: [1, 2])
  func unreadableRepositoryFailsThePushWithoutSendingIt(acquisition: Int) async throws {
    let fixture = try RemoteSyncServiceFixture()
    await fixture.authorities.failAcquisition(acquisition)
    await fixture.runner.setResults([remote("1111111111111111111111111111111111111111")])

    let result = await fixture.service.execute(
      action: .push, capturedAuthority: fixture.authority,
      operationID: GitOperationID("unreadable"), requestID: GitRequestID("unreadable"))

    #expect(result.outcome == .notApplied(.rejected))
    #expect(result.diagnosticCode == "git_remote_sync_repository_unreadable")
    // A refresh that fails for the same reason would replace the message.
    #expect(result.localRefreshEffect == nil)
    #expect(await !fixture.runner.requests.contains { $0.arguments.contains("push") })
  }

  @Test(arguments: ["protected branch", "pre-receive hook declined"])
  func exactRejectionIsNotAppliedWithoutReadback(_ stderr: String) async throws {
    let fixture = try RemoteSyncServiceFixture()
    let old = remote("1111111111111111111111111111111111111111")
    let rejection = GitCommandResult.failed(
      exitCode: 1,
      stdout: Data("!\trefs/heads/topic:refs/heads/review\t[remote rejected]\n".utf8),
      stderr: Data(stderr.utf8))
    await fixture.runner.setResults([old, rejection])

    let result = await fixture.service.execute(
      action: .push, capturedAuthority: fixture.authority,
      operationID: GitOperationID("ambiguous-rejection"),
      requestID: GitRequestID("ambiguous-rejection"))

    #expect(result.outcome == .notApplied(.rejected))
    #expect(result.diagnosticCode == "git_remote_push_rejected")
    #expect(await fixture.runner.requests.count == 2)
  }

  @Test(arguments: ["non-fast-forward", "fetch first"], [false, true])
  func localRejectionHasIntegrationGuidance(reason: String, publish: Bool) async throws {
    let fixture = try RemoteSyncServiceFixture(hasUpstream: !publish)
    let action: GitRemoteSyncAction = publish ? .publish(try GitRemoteName("upstream")) : .push
    let destination = publish ? "refs/heads/topic" : "refs/heads/review"
    let before = GitCommandResult.succeeded(
      stdout: Data("1111111111111111111111111111111111111111\t\(destination)\n".utf8),
      stderr: Data())
    let rejection = GitCommandResult.failed(
      exitCode: 1,
      stdout: Data("!\trefs/heads/topic:\(destination)\t[rejected] (\(reason))\n".utf8),
      stderr: Data("https://user:secret@example.invalid/private protected branch".utf8))
    await fixture.runner.setResults([before, rejection])

    let result = await fixture.service.execute(
      action: action, capturedAuthority: fixture.authority,
      operationID: GitOperationID("non-ff"), requestID: GitRequestID("non-ff"))

    #expect(result.outcome == .notApplied(.rejected))
    #expect(result.diagnosticCode == "git_remote_push_non_fast_forward")
    #expect(result.diagnosticMessage ==
      "Fetch the remote changes and integrate them into the local branch before pushing again.")
    #expect(result.localRefreshEffect?.repositorySlices == [.branch])
    #expect(await fixture.runner.requests.count == 2)
  }

  @Test(arguments: [" ", "="])
  func exactSuccessIsSucceededWithoutReadback(_ flag: String) async throws {
    let fixture = try RemoteSyncServiceFixture()
    let old = remote("1111111111111111111111111111111111111111")
    let success = GitCommandResult.failed(
      exitCode: 1,
      stdout: Data("\(flag)\trefs/heads/topic:refs/heads/review\t[updated]\n".utf8),
      stderr: Data("Authentication failed".utf8))
    await fixture.runner.setResults([old, success])

    let result = await fixture.service.execute(
      action: .push, capturedAuthority: fixture.authority,
      operationID: GitOperationID("definitive-success-\(flag)"),
      requestID: GitRequestID("definitive-success-\(flag)"))

    #expect(result.outcome == .succeeded)
    #expect(result.diagnosticCode == "git_remote_push_applied")
    #expect(await fixture.runner.requests.count == 2)
  }

  @Test
  func authenticationLikeFailureWithUnchangedTruthIsNotApplied() async throws {
    let fixture = try RemoteSyncServiceFixture()
    let unchanged = remote("1111111111111111111111111111111111111111")
    let authentication = GitCommandResult.failed(
      exitCode: 128, stdout: Data(), stderr: Data("Authentication failed".utf8))
    await fixture.runner.setResults([unchanged, authentication, unchanged])

    let result = await fixture.service.execute(
      action: .push, capturedAuthority: fixture.authority,
      operationID: GitOperationID("auth-unchanged"),
      requestID: GitRequestID("auth-unchanged"))

    #expect(result.outcome == .notApplied(.rejected))
    #expect(result.diagnosticCode == "git_remote_push_not_applied")
    #expect(await fixture.runner.requests.count == 3)
  }

  private func remote(_ objectID: String) -> GitCommandResult {
    .succeeded(
      stdout: Data("\(objectID)\trefs/heads/review\n".utf8),
      stderr: Data())
  }
}
