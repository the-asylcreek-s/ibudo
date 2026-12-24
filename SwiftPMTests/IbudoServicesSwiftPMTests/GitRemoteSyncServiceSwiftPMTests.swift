import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitRemoteSyncServiceSwiftPMTests")
struct GitRemoteSyncServiceSwiftPMTests {
  @Test
  func buildsExactFetchAndPullArgumentsWithClosedInput() async throws {
    let fixture = try RemoteSyncServiceFixture()
    let fetch = await fixture.service.execute(
      action: .fetch(fixture.remote), capturedAuthority: fixture.authority,
      operationID: GitOperationID("fetch"), requestID: GitRequestID("fetch"))
    let pull = await fixture.service.execute(
      action: .pull, capturedAuthority: fixture.authority,
      operationID: GitOperationID("pull"), requestID: GitRequestID("pull"))

    #expect(fetch.outcome == .succeeded)
    #expect(pull.outcome == .succeeded)
    let requests = await fixture.runner.requests
    #expect(
      requests.map(\.arguments) == [
        ["fetch", "--", "upstream"],
        ["pull", "--no-edit", "upstream", "refs/heads/review"],
      ])
    #expect(requests.allSatisfy { $0.standardInput == .closed })
    #expect(requests.allSatisfy { $0.timeout == 120 })
  }

  @Test
  func pushObservesThenUsesExactCustomMappingWithoutForce() async throws {
    let fixture = try RemoteSyncServiceFixture()
    await fixture.runner.setResults([
      .succeeded(
        stdout: Data("1111111111111111111111111111111111111111\trefs/heads/review\n".utf8),
        stderr: Data()),
      .succeeded(
        stdout: Data(" \trefs/heads/topic:refs/heads/review\t123..456\n".utf8), stderr: Data()),
      .succeeded(
        stdout: Data("2222222222222222222222222222222222222222\trefs/heads/review\n".utf8),
        stderr: Data()),
    ])

    let result = await fixture.service.execute(
      action: .push, capturedAuthority: fixture.authority,
      operationID: GitOperationID("push"), requestID: GitRequestID("push"))

    #expect(result.outcome == .succeeded)
    #expect(result.commandStartDisposition == .started)
    #expect(result.localRefreshEffect?.repositorySlices == [.branch])
    let requests = await fixture.runner.requests
    #expect(
      requests.map(\.arguments) == [
        ["ls-remote", "--", "upstream", "refs/heads/review"],
        ["push", "--porcelain", "--", "upstream", "refs/heads/topic:refs/heads/review"],
      ])
    #expect(requests.flatMap(\.arguments).contains(where: { $0.contains("force") }) == false)
  }

  @Test
  func publishUsesSameNameDestinationAndRequiresExactUpstream() async throws {
    let fixture = try RemoteSyncServiceFixture(hasUpstream: false)
    await fixture.runner.setResults([
      .succeeded(stdout: Data(), stderr: Data()),
      .succeeded(
        stdout: Data("*\trefs/heads/topic:refs/heads/topic\t[new branch]\n".utf8), stderr: Data()),
      .succeeded(
        stdout: Data("2222222222222222222222222222222222222222\trefs/heads/topic\n".utf8),
        stderr: Data()),
    ])
    await fixture.authorities.setPostPublishUpstream(
      GitRemoteSyncUpstream(
        remoteName: fixture.remote, remoteFullRef: try GitFullRef("refs/heads/topic"),
        remoteTrackingFullRef: try GitFullRef("refs/remotes/upstream/topic"),
        remoteTrackingObjectID: fixture.localOID))

    let result = await fixture.service.execute(
      action: .publish(fixture.remote), capturedAuthority: fixture.authority,
      operationID: GitOperationID("publish"), requestID: GitRequestID("publish"))

    #expect(result.outcome == .succeeded)
    let requests = await fixture.runner.requests
    #expect(
      requests.map(\.arguments) == [
        ["ls-remote", "--", "upstream", "refs/heads/topic"],
        [
          "push", "--porcelain", "--set-upstream", "--", "upstream",
          "refs/heads/topic:refs/heads/topic",
        ],
      ])
  }

  @Test
  func staleInitialContextGenerationStartsNoNetworkCommand() async throws {
    let fixture = try RemoteSyncServiceFixture()
    let service = GitRemoteSyncService(
      commandRunner: fixture.runner, operationQueue: GitOperationQueue(),
      authorityAcquirer: fixture.authorities,
      contextGeneration: { _ in 8 })

    let result = await service.execute(
      action: .fetch(fixture.remote), capturedAuthority: fixture.authority,
      operationID: GitOperationID("stale-generation"),
      requestID: GitRequestID("stale-generation"))

    #expect(result.outcome == .stale)
    #expect(result.commandStartDisposition == .notStarted)
    #expect(result.localRefreshEffect == nil)
    #expect(await fixture.runner.requests.isEmpty)
  }

  @Test
  func cancellationBeforeQueueStartRunsNoAuthorityOrNetworkCommand() async throws {
    let fixture = try RemoteSyncServiceFixture()
    let gate = RemoteSyncQueueStartGate()
    let queue = GitOperationQueue(beforeStartGateOpen: {
      await gate.enterAndWait()
    })
    let service = GitRemoteSyncService(
      commandRunner: fixture.runner, operationQueue: queue,
      authorityAcquirer: fixture.authorities,
      contextGeneration: { _ in 7 })
    let task = Task {
      await service.execute(
        action: .fetch(fixture.remote), capturedAuthority: fixture.authority,
        operationID: GitOperationID("cancelled-before-start"),
        requestID: GitRequestID("cancelled-before-start"))
    }
    await gate.waitUntilEntered()

    task.cancel()
    await gate.release()
    let result = await task.value

    #expect(result.outcome == .cancelled)
    #expect(result.commandStartDisposition == .notStarted)
    #expect(result.localRefreshEffect == nil)
    #expect(await fixture.runner.requests.isEmpty)
    #expect(await fixture.authorities.acquisitionCountValue == 0)
  }

  @Test(arguments: [GitRemoteSyncAction.pull, GitRemoteSyncAction.push])
  func missingExactTrackingAuthorityRefusesPullAndPushBeforeNetwork(
    _ action: GitRemoteSyncAction
  ) async throws {
    let fixture = try RemoteSyncServiceFixture()
    let missingTracking = GitRemoteSyncUpstream(
      remoteName: fixture.remote, remoteFullRef: try GitFullRef("refs/heads/review"),
      remoteTrackingFullRef: try GitFullRef("refs/remotes/upstream/review"),
      remoteTrackingObjectID: nil)
    let authority = GitRemoteSyncAuthority(
      repositoryID: fixture.authority.repositoryID,
      contextGeneration: fixture.authority.contextGeneration,
      localFullRef: fixture.authority.localFullRef,
      localObjectID: fixture.authority.localObjectID,
      configuredRemoteNames: fixture.authority.configuredRemoteNames,
      upstream: missingTracking, preCommandRemoteObservation: nil)
    let authorities = RemoteSyncAuthorityFixture(authority: authority)
    let service = GitRemoteSyncService(
      commandRunner: fixture.runner, operationQueue: GitOperationQueue(),
      authorityAcquirer: authorities, contextGeneration: { _ in 7 })

    let result = await service.execute(
      action: action, capturedAuthority: authority,
      operationID: GitOperationID("missing-tracking"),
      requestID: GitRequestID("missing-tracking"))

    #expect(result.commandStartDisposition == .notStarted)
    #expect(result.outcome == .notApplied(.rejected))
    #expect(result.localRefreshEffect == nil)
    #expect(await fixture.runner.requests.isEmpty)
  }

  @Test
  func cancellationDuringFinalAuthorityAcquisitionStartsNoNetworkCommand() async throws {
    let fixture = try RemoteSyncServiceFixture()
    let acquisitionGate = RemoteSyncQueueStartGate()
    await fixture.authorities.setAcquisitionGate(acquisitionGate)
    let task = Task {
      await fixture.service.execute(
        action: .fetch(fixture.remote), capturedAuthority: fixture.authority,
        operationID: GitOperationID("cancel-authority"),
        requestID: GitRequestID("cancel-authority"))
    }
    await acquisitionGate.waitUntilEntered()

    task.cancel()
    await acquisitionGate.release()
    let result = await task.value

    #expect(result.commandStartDisposition == .notStarted)
    #expect(result.outcome == .cancelled)
    #expect(result.localRefreshEffect == nil)
    #expect(await fixture.runner.requests.isEmpty)
  }

  @Test(arguments: [true, false])
  func pullContinuationObservationFailureFailsClosedAfterStartedCommand(
    apparentCommandSuccess: Bool
  ) async throws {
    let fixture = try RemoteSyncServiceFixture()
    await fixture.authorities.setContinuationError(RemoteSyncTestError.unreadable)
    await fixture.runner.setResults([
      apparentCommandSuccess
        ? .succeeded(stdout: Data(), stderr: Data())
        : .failed(exitCode: 1, stdout: Data(), stderr: Data("conflict".utf8))
    ])

    let result = await fixture.service.execute(
      action: .pull, capturedAuthority: fixture.authority,
      operationID: GitOperationID("pull-evidence"),
      requestID: GitRequestID("pull-evidence"))

    #expect(result.commandStartDisposition == .started)
    #expect(result.outcome == .unresolved)
    #expect(result.diagnosticCode == "git_remote_pull_evidence_unavailable")
    #expect(result.localRefreshEffect?.repositorySlices == [.branch, .workingTree, .history])
  }
}

@Suite("GitRemoteSyncReconciliationSwiftPMTests")
struct GitRemoteSyncReconciliationSwiftPMTests {
  @Test
  func ordinaryPushAbsenceStopsWithoutConsequenceOrFallback() async throws {
    let fixture = try RemoteSyncServiceFixture()
    await fixture.runner.setResults([.succeeded(stdout: Data(), stderr: Data())])

    let result = await fixture.service.execute(
      action: .push, capturedAuthority: fixture.authority,
      operationID: GitOperationID("absent"), requestID: GitRequestID("absent"))

    #expect(result.outcome == .notApplied(.rejected))
    #expect(result.commandStartDisposition == .started)
    #expect(result.localRefreshEffect?.repositorySlices == [.branch])
    #expect(result.diagnosticCode == "git_remote_push_destination_absent")
    #expect(result.reconciliationEvidence == .none)
    #expect(
      await fixture.runner.requests.map(\.arguments) == [
        ["ls-remote", "--", "upstream", "refs/heads/review"]
      ])
  }

  @Test(arguments: ["--all", "-evil"])
  func optionLikePushRemoteIsPreservedAfterEndOfOptions(_ name: String) async throws {
    let fixture = try RemoteSyncServiceFixture(remoteName: name)
    await fixture.runner.setResults([
      remote("1111111111111111111111111111111111111111", ref: "refs/heads/review"),
      .succeeded(
        stdout: Data("=\trefs/heads/topic:refs/heads/review\t[up to date]\n".utf8), stderr: Data()),
      remote(fixture.localOID.rawValue, ref: "refs/heads/review"),
    ])

    let result = await fixture.service.execute(
      action: .push, capturedAuthority: fixture.authority,
      operationID: GitOperationID(name), requestID: GitRequestID(name))

    #expect(result.outcome == .succeeded)
    #expect(result.reconciliationEvidence == .none)
    #expect(
      await fixture.runner.requests.map(\.arguments) == [
        ["ls-remote", "--", name, "refs/heads/review"],
        ["push", "--porcelain", "--", name, "refs/heads/topic:refs/heads/review"],
      ])
  }

  @Test
  func lostResponseWithAppliedExactDestinationIsSucceeded() async throws {
    let fixture = try RemoteSyncServiceFixture()
    await fixture.runner.setResults([
      remote("1111111111111111111111111111111111111111", ref: "refs/heads/review"),
      .failed(exitCode: 128, stdout: Data(), stderr: Data("connection lost".utf8)),
      remote(fixture.localOID.rawValue, ref: "refs/heads/review"),
    ])

    let result = await fixture.service.execute(
      action: .push, capturedAuthority: fixture.authority,
      operationID: GitOperationID("lost"), requestID: GitRequestID("lost"))

    #expect(result.outcome == .succeeded)
  }

  @Test
  func unexpectedOrUnreadableDestinationIsUnresolved() async throws {
    let fixture = try RemoteSyncServiceFixture()
    await fixture.runner.setResults([
      remote("1111111111111111111111111111111111111111", ref: "refs/heads/review"),
      .failed(exitCode: 128, stdout: Data(), stderr: Data("connection lost".utf8)),
      remote("3333333333333333333333333333333333333333", ref: "refs/heads/review"),
    ])

    let result = await fixture.service.execute(
      action: .push, capturedAuthority: fixture.authority,
      operationID: GitOperationID("different"), requestID: GitRequestID("different"))

    #expect(result.outcome == .unresolved)
    #expect(result.diagnosticCode == "git_remote_push_unresolved")
  }

  @Test
  func unreadableInitialExactObservationIsNotAppliedWithoutPush() async throws {
    let fixture = try RemoteSyncServiceFixture()
    await fixture.runner.setResults([
      .failed(exitCode: 128, stdout: Data(), stderr: Data("connection lost".utf8))
    ])

    let result = await fixture.service.execute(
      action: .push, capturedAuthority: fixture.authority,
      operationID: GitOperationID("observe-failed"),
      requestID: GitRequestID("observe-failed"))

    #expect(result.outcome == .notApplied(.rejected))
    #expect(result.diagnosticCode == "git_remote_readback_unavailable")
    #expect(await fixture.runner.requests.count == 1)
  }

  @Test
  func publishExactRemoteSuccessWithUpstreamMismatchIsUnresolved() async throws {
    let fixture = try RemoteSyncServiceFixture(hasUpstream: false)
    await fixture.runner.setResults([
      .succeeded(stdout: Data(), stderr: Data()),
      .succeeded(
        stdout: Data("*\trefs/heads/topic:refs/heads/topic\t[new branch]\n".utf8), stderr: Data()),
      remote(fixture.localOID.rawValue, ref: "refs/heads/topic"),
    ])

    let result = await fixture.service.execute(
      action: .publish(fixture.remote), capturedAuthority: fixture.authority,
      operationID: GitOperationID("mismatch"), requestID: GitRequestID("mismatch"))

    #expect(result.outcome == .unresolved)
    #expect(result.diagnosticCode == "git_remote_publish_upstream_mismatch")
  }

  @Test
  func changedHeadAfterObservationStopsBeforePushAndRequiresRefresh() async throws {
    let fixture = try RemoteSyncServiceFixture()
    let changed = GitRemoteSyncAuthority(
      repositoryID: fixture.authority.repositoryID,
      contextGeneration: fixture.authority.contextGeneration,
      localFullRef: fixture.authority.localFullRef,
      localObjectID: try GitObjectID("4444444444444444444444444444444444444444"),
      configuredRemoteNames: fixture.authority.configuredRemoteNames,
      upstream: fixture.authority.upstream, preCommandRemoteObservation: nil)
    await fixture.authorities.setAuthority(changed, atAcquisition: 2)
    await fixture.runner.setResults([
      remote("1111111111111111111111111111111111111111", ref: "refs/heads/review")
    ])

    let result = await fixture.service.execute(
      action: .push, capturedAuthority: fixture.authority,
      operationID: GitOperationID("stale"), requestID: GitRequestID("stale"))

    #expect(result.outcome == .stale)
    #expect(result.commandStartDisposition == .started)
    #expect(result.localRefreshEffect?.repositorySlices == [.branch])
    #expect(await fixture.runner.requests.count == 1)
  }

  @Test
  func changedPublishRemoteAfterObservationStopsBeforePushAndRequiresRefresh() async throws {
    let fixture = try RemoteSyncServiceFixture(hasUpstream: false)
    let changed = GitRemoteSyncAuthority(
      repositoryID: fixture.authority.repositoryID,
      contextGeneration: fixture.authority.contextGeneration,
      localFullRef: fixture.authority.localFullRef,
      localObjectID: fixture.authority.localObjectID,
      configuredRemoteNames: [], upstream: nil, preCommandRemoteObservation: nil)
    await fixture.authorities.setAuthority(changed, atAcquisition: 2)
    await fixture.runner.setResults([.succeeded(stdout: Data(), stderr: Data())])

    let result = await fixture.service.execute(
      action: .publish(fixture.remote), capturedAuthority: fixture.authority,
      operationID: GitOperationID("publish-stale"),
      requestID: GitRequestID("publish-stale"))

    #expect(result.outcome == .stale)
    #expect(result.commandStartDisposition == .started)
    #expect(result.localRefreshEffect?.repositorySlices == [.branch])
    #expect(await fixture.runner.requests.count == 1)
  }

  @Test(arguments: [
    GitRemoteSyncAction.push, GitRemoteSyncAction.publish(try! GitRemoteName("upstream")),
  ])
  func authenticationFailureWithUnreadableReadbackIsUnresolved(
    _ action: GitRemoteSyncAction
  ) async throws {
    let fixture = try RemoteSyncServiceFixture(hasUpstream: action == .push)
    let destination = action == .push ? "refs/heads/review" : "refs/heads/topic"
    let before =
      action == .push
      ? remote("1111111111111111111111111111111111111111", ref: destination)
      : .succeeded(stdout: Data(), stderr: Data())
    let authentication = GitCommandResult.failed(
      exitCode: 128, stdout: Data(), stderr: Data("Authentication failed".utf8))
    await fixture.runner.setResults([before, authentication, authentication])

    let result = await fixture.service.execute(
      action: action, capturedAuthority: fixture.authority,
      operationID: GitOperationID("auth-readback"),
      requestID: GitRequestID("auth-readback"))

    #expect(result.commandStartDisposition == .started)
    #expect(result.outcome == .unresolved)
    #expect(result.diagnosticCode == "git_remote_push_unresolved")
  }

  @Test(arguments: [
    GitRemoteSyncAction.push, GitRemoteSyncAction.publish(try! GitRemoteName("upstream")),
  ])
  func exactDestinationMatchTakesPrecedenceOverAuthenticationLikeFailure(
    _ action: GitRemoteSyncAction
  ) async throws {
    let fixture = try RemoteSyncServiceFixture(hasUpstream: action == .push)
    let destination = action == .push ? "refs/heads/review" : "refs/heads/topic"
    let matching = remote(fixture.localOID.rawValue, ref: destination)
    let authentication = GitCommandResult.failed(
      exitCode: 128, stdout: Data(), stderr: Data("Authentication failed".utf8))
    await fixture.runner.setResults([matching, authentication, matching])
    if case .publish = action {
      await fixture.authorities.setPostPublishUpstream(
        GitRemoteSyncUpstream(
          remoteName: fixture.remote,
          remoteFullRef: try GitFullRef(destination),
          remoteTrackingFullRef: try GitFullRef("refs/remotes/upstream/topic"),
          remoteTrackingObjectID: fixture.localOID))
    }

    let result = await fixture.service.execute(
      action: action, capturedAuthority: fixture.authority,
      operationID: GitOperationID("auth-matching"),
      requestID: GitRequestID("auth-matching"))

    #expect(result.outcome == .succeeded)
    #expect(result.diagnosticCode == "git_remote_push_applied")
  }

  @Test
  func removedConfiguredPushRemoteAfterObservationStopsConsequenceAsStale() async throws {
    let fixture = try RemoteSyncServiceFixture()
    let removedRemote = GitRemoteSyncAuthority(
      repositoryID: fixture.authority.repositoryID,
      contextGeneration: fixture.authority.contextGeneration,
      localFullRef: fixture.authority.localFullRef,
      localObjectID: fixture.authority.localObjectID,
      configuredRemoteNames: [], upstream: fixture.authority.upstream,
      preCommandRemoteObservation: nil)
    await fixture.authorities.setAuthority(removedRemote, atAcquisition: 2)
    await fixture.runner.setResults([
      remote("1111111111111111111111111111111111111111", ref: "refs/heads/review")
    ])

    let result = await fixture.service.execute(
      action: .push, capturedAuthority: fixture.authority,
      operationID: GitOperationID("removed-remote"),
      requestID: GitRequestID("removed-remote"))

    #expect(result.outcome == .stale)
    #expect(result.commandStartDisposition == .started)
    #expect(result.localRefreshEffect?.repositorySlices == [.branch])
    #expect(await fixture.runner.requests.count == 1)
  }

  @Test
  func publishFinalVerificationRejectsDifferentCurrentLocalRef() async throws {
    let fixture = try RemoteSyncServiceFixture(hasUpstream: false)
    let destination = try GitFullRef("refs/heads/topic")
    let expectedUpstream = GitRemoteSyncUpstream(
      remoteName: fixture.remote, remoteFullRef: destination,
      remoteTrackingFullRef: try GitFullRef("refs/remotes/upstream/topic"),
      remoteTrackingObjectID: fixture.localOID)
    let switched = GitRemoteSyncAuthority(
      repositoryID: fixture.authority.repositoryID,
      contextGeneration: fixture.authority.contextGeneration,
      localFullRef: try GitFullRef("refs/heads/other"),
      localObjectID: fixture.authority.localObjectID,
      configuredRemoteNames: fixture.authority.configuredRemoteNames,
      upstream: expectedUpstream, preCommandRemoteObservation: nil)
    await fixture.authorities.setAuthority(switched, atAcquisition: 3)
    await fixture.runner.setResults([
      .succeeded(stdout: Data(), stderr: Data()),
      .succeeded(
        stdout: Data("*\trefs/heads/topic:refs/heads/topic\t[new branch]\n".utf8),
        stderr: Data()),
      remote(fixture.localOID.rawValue, ref: destination.rawValue),
    ])

    let result = await fixture.service.execute(
      action: .publish(fixture.remote), capturedAuthority: fixture.authority,
      operationID: GitOperationID("publish-ref-switch"),
      requestID: GitRequestID("publish-ref-switch"))

    #expect(result.outcome == .unresolved)
    #expect(result.diagnosticCode == "git_remote_publish_upstream_mismatch")
  }

  @Test(arguments: [
    GitRemoteSyncAction.push, GitRemoteSyncAction.publish(try! GitRemoteName("upstream")),
  ])
  func cancellationDuringPostObservationAuthorityStopsConsequenceWithRefresh(
    _ action: GitRemoteSyncAction
  ) async throws {
    let fixture = try RemoteSyncServiceFixture(hasUpstream: action == .push)
    let destination = action == .push ? "refs/heads/review" : "refs/heads/topic"
    let before =
      action == .push
      ? remote("1111111111111111111111111111111111111111", ref: destination)
      : .succeeded(stdout: Data(), stderr: Data())
    await fixture.runner.setResults([before])
    let acquisitionGate = RemoteSyncQueueStartGate()
    await fixture.authorities.setAcquisitionGate(acquisitionGate, atAcquisition: 2)
    let task = Task {
      await fixture.service.execute(
        action: action, capturedAuthority: fixture.authority,
        operationID: GitOperationID("cancel-post-observation"),
        requestID: GitRequestID("cancel-post-observation"))
    }
    await acquisitionGate.waitUntilEntered()

    task.cancel()
    await acquisitionGate.release()
    let result = await task.value

    #expect(result.commandStartDisposition == .started)
    #expect(result.outcome == .cancelled)
    #expect(result.localRefreshEffect?.repositorySlices == [.branch])
    #expect(
      await fixture.runner.requests.map(\.arguments) == [
        ["ls-remote", "--", "upstream", destination]
      ])
  }

  @Test(
    arguments: [
      GitRemoteSyncAction.push, GitRemoteSyncAction.publish(try! GitRemoteName("upstream")),
    ],
    [RemoteSyncCancellationReadback.matching, .unchanged, .unreadable]
  )
  func cancelledConsequenceRunsOneShieldedExactReadback(
    _ action: GitRemoteSyncAction,
    _ readback: RemoteSyncCancellationReadback
  ) async throws {
    let fixture = try RemoteSyncServiceFixture(hasUpstream: action == .push)
    let destination = action == .push ? "refs/heads/review" : "refs/heads/topic"
    let oldObject = "1111111111111111111111111111111111111111"
    let before =
      action == .push
      ? remote(oldObject, ref: destination)
      : .succeeded(stdout: Data(), stderr: Data())
    let after: GitCommandResult
    switch readback {
    case .matching:
      after = remote(fixture.localOID.rawValue, ref: destination)
    case .unchanged:
      after =
        action == .push
        ? remote(oldObject, ref: destination)
        : .succeeded(stdout: Data(), stderr: Data())
    case .unreadable:
      after = .failed(exitCode: 128, stdout: Data(), stderr: Data("lost".utf8))
    }
    await fixture.runner.setResults([before, after])
    await fixture.runner.rejectCancelledRequests()
    let consequenceGate = RemoteSyncQueueStartGate()
    await fixture.runner.setConsequenceCancellationGate(consequenceGate)
    if case .publish = action, readback == .matching {
      await fixture.authorities.setPostPublishUpstream(
        GitRemoteSyncUpstream(
          remoteName: fixture.remote, remoteFullRef: try GitFullRef(destination),
          remoteTrackingFullRef: try GitFullRef("refs/remotes/upstream/topic"),
          remoteTrackingObjectID: fixture.localOID))
    }
    let task = Task {
      await fixture.service.execute(
        action: action, capturedAuthority: fixture.authority,
        operationID: GitOperationID("cancel-consequence"),
        requestID: GitRequestID("cancel-consequence"))
    }
    await consequenceGate.waitUntilEntered()

    task.cancel()
    await consequenceGate.release()
    let result = await task.value

    let expected: GitRemoteSyncOutcome
    switch readback {
    case .matching: expected = .succeeded
    case .unchanged: expected = .cancelled
    case .unreadable: expected = .unresolved
    }
    #expect(result.outcome == expected)
    let networkRequests = await fixture.runner.requests.map(\.arguments)
    #expect(networkRequests.count == 3)
    #expect(networkRequests.first == ["ls-remote", "--", "upstream", destination])
    #expect(networkRequests.last == ["ls-remote", "--", "upstream", destination])
    #expect(await fixture.runner.requestCancellationStates.last == false)
  }

  private func remote(_ objectID: String, ref: String) -> GitCommandResult {
    .succeeded(stdout: Data("\(objectID)\t\(ref)\n".utf8), stderr: Data())
  }
}

@Suite("GitRemoteSyncLocalRepositorySwiftPMTests")
struct GitRemoteSyncLocalRepositorySwiftPMTests {
  @Test
  func exactPushDeletedDestinationRefusalAndSameNamePublish() async throws {
    let repository = try DisposableRemoteSyncRepository()
    defer { repository.remove() }
    let runner = GitProcessCommandRunner()
    let authorityService = GitRemoteSyncAuthorityService(commandRunner: runner)
    let service = GitRemoteSyncService(
      commandRunner: runner, operationQueue: GitOperationQueue(),
      authorityAcquirer: authorityService,
      contextGeneration: { _ in 1 })

    try repository.git(["commit", "--allow-empty", "-m", "push change"])
    let pushAuthority = try await authorityService.acquire(
      repoRoot: repository.local, contextGeneration: 1, requestID: GitRequestID("push-read"))
    let push = await service.execute(
      action: .push, capturedAuthority: pushAuthority,
      operationID: GitOperationID("push"), requestID: GitRequestID("push"))
    #expect(push.outcome == .succeeded)
    #expect(try repository.bareRef("refs/heads/review") == pushAuthority.localObjectID?.rawValue)

    try repository.bareGit(["update-ref", "-d", "refs/heads/review"])
    try repository.git(["fetch", "--", "upstream"])
    let staleTracking = try repository.gitOutput([
      "show-ref", "--verify", "--hash", "refs/remotes/upstream/review",
    ])
    #expect(staleTracking == pushAuthority.localObjectID?.rawValue)
    let deletedAuthority = try await authorityService.acquire(
      repoRoot: repository.local, contextGeneration: 1, requestID: GitRequestID("deleted-read"))
    let deleted = await service.execute(
      action: .push, capturedAuthority: deletedAuthority,
      operationID: GitOperationID("deleted"), requestID: GitRequestID("deleted"))
    #expect(deleted.outcome == .notApplied(.rejected))
    #expect(try repository.bareRefIfPresent("refs/heads/review") == nil)

    try repository.git(["checkout", "-b", "feature"])
    try repository.git(["commit", "--allow-empty", "-m", "publish change"])
    let publishAuthority = try await authorityService.acquire(
      repoRoot: repository.local, contextGeneration: 1,
      requestID: GitRequestID("publish-read"))
    let publish = await service.execute(
      action: .publish(try GitRemoteName("upstream")),
      capturedAuthority: publishAuthority,
      operationID: GitOperationID("publish"), requestID: GitRequestID("publish"))
    #expect(publish.outcome == .succeeded)
    #expect(try repository.gitOutput(["config", "branch.feature.remote"]) == "upstream")
    #expect(try repository.gitOutput(["config", "branch.feature.merge"]) == "refs/heads/feature")
    #expect(try repository.bareRef("refs/heads/feature") == publishAuthority.localObjectID?.rawValue)
  }
}

struct RemoteSyncServiceFixture {
  let localOID = try! GitObjectID("2222222222222222222222222222222222222222")
  let remote: GitRemoteName
  let authority: GitRemoteSyncAuthority
  let runner: RemoteSyncRecordingRunner
  let authorities: RemoteSyncAuthorityFixture
  let generations: RemoteSyncContextGenerationFixture
  let service: GitRemoteSyncService

  init(
    remoteName: String = "upstream",
    hasUpstream: Bool = true,
    contextGenerations: [Int?] = [7]
  ) throws {
    remote = try GitRemoteName(remoteName)
    let defaultUpstream = GitRemoteSyncUpstream(
      remoteName: remote, remoteFullRef: try GitFullRef("refs/heads/review"),
      remoteTrackingFullRef: try GitFullRef("refs/remotes/\(remoteName)/review"),
      remoteTrackingObjectID: try GitObjectID("1111111111111111111111111111111111111111"))
    authority = GitRemoteSyncAuthority(
      repositoryID: GitRepositoryID(root: "/repo"), contextGeneration: 7,
      localFullRef: try GitFullRef("refs/heads/topic"), localObjectID: localOID,
      configuredRemoteNames: [remote], upstream: hasUpstream ? defaultUpstream : nil,
      preCommandRemoteObservation: nil)
    runner = RemoteSyncRecordingRunner()
    authorities = RemoteSyncAuthorityFixture(authority: authority)
    let generationFixture = RemoteSyncContextGenerationFixture(values: contextGenerations)
    generations = generationFixture
    service = GitRemoteSyncService(
      commandRunner: runner, operationQueue: GitOperationQueue(),
      authorityAcquirer: authorities,
      contextGeneration: { _ in await generationFixture.next() })
  }
}

actor RemoteSyncRecordingRunner: GitCommandRunning {
  private(set) var requests: [GitCommandRequest] = []
  private(set) var requestCancellationStates: [Bool] = []
  private var results: [GitCommandResult] = []
  private var consequenceCancellationGate: RemoteSyncQueueStartGate?
  private var pullCancellationGate: RemoteSyncQueueStartGate?
  private var rejectsCancelledRequests = false

  func setResults(_ results: [GitCommandResult]) { self.results = results }

  func setConsequenceCancellationGate(_ gate: RemoteSyncQueueStartGate) {
    consequenceCancellationGate = gate
  }

  func setPullCancellationGate(_ gate: RemoteSyncQueueStartGate) {
    pullCancellationGate = gate
  }

  func rejectCancelledRequests() {
    rejectsCancelledRequests = true
  }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    requests.append(request)
    requestCancellationStates.append(Task.isCancelled)
    if request.arguments.first == "push", let consequenceCancellationGate {
      self.consequenceCancellationGate = nil
      await consequenceCancellationGate.enterAndWait()
      return GitCommandResult(
        stdout: Data(), stderr: Data(), exitCode: -1, commandSummary: "git",
        cancelled: true)
    }
    if request.arguments.first == "pull", let pullCancellationGate {
      self.pullCancellationGate = nil
      await pullCancellationGate.enterAndWait()
      return GitCommandResult(
        stdout: Data(), stderr: Data(), exitCode: -1, commandSummary: "git",
        cancelled: true)
    }
    if rejectsCancelledRequests, Task.isCancelled {
      return GitCommandResult(
        stdout: Data(), stderr: Data(), exitCode: -1, commandSummary: "git",
        cancelled: true, didStart: false)
    }
    guard !results.isEmpty else {
      return .succeeded(stdout: Data(), stderr: Data())
    }
    return results.removeFirst()
  }
}

actor RemoteSyncAuthorityFixture: GitRemoteSyncAuthorityAcquiring,
  GitPullContinuationObserving
{
  private let authority: GitRemoteSyncAuthority
  private var postPublishUpstream: GitRemoteSyncUpstream?
  private var acquisitionCount = 0
  private var authoritiesByAcquisition: [Int: GitRemoteSyncAuthority] = [:]
  private var failingAcquisition: Int?
  private var acquisitionGate: (gate: RemoteSyncQueueStartGate, count: Int)?
  private var continuationError: (any Error)?
  private var continuationObservation = GitPullContinuationObservation(
    mergeInProgress: false, rebaseInProgress: false, hasConflicts: false)
  private(set) var continuationCancellationStates: [Bool] = []
  private var rejectsCancelledAcquisitions = false
  private var rejectsCancelledContinuationObservations = false

  var acquisitionCountValue: Int { acquisitionCount }

  init(authority: GitRemoteSyncAuthority) { self.authority = authority }

  func setPostPublishUpstream(_ upstream: GitRemoteSyncUpstream) {
    postPublishUpstream = upstream
  }

  func failAcquisition(_ count: Int) { failingAcquisition = count }

  func setAuthority(_ authority: GitRemoteSyncAuthority, atAcquisition count: Int) {
    authoritiesByAcquisition[count] = authority
  }

  func setAcquisitionGate(_ gate: RemoteSyncQueueStartGate, atAcquisition count: Int = 1) {
    acquisitionGate = (gate, count)
  }

  func setContinuationError(_ error: any Error) {
    continuationError = error
  }

  func setContinuationObservation(_ observation: GitPullContinuationObservation) {
    continuationObservation = observation
  }

  func rejectCancelledContinuationObservations() {
    rejectsCancelledContinuationObservations = true
  }

  func rejectCancelledAcquisitions() {
    rejectsCancelledAcquisitions = true
  }

  func acquire(
    repoRoot: String, contextGeneration: Int, requestID: GitRequestID
  ) async throws -> GitRemoteSyncAuthority {
    if rejectsCancelledAcquisitions, Task.isCancelled {
      throw RemoteSyncTestError.unreadable
    }
    let nextAcquisition = acquisitionCount + 1
    if let acquisitionGate, acquisitionGate.count == nextAcquisition {
      await acquisitionGate.gate.enterAndWait()
      self.acquisitionGate = nil
    }
    acquisitionCount += 1
    if acquisitionCount == failingAcquisition { throw RemoteSyncTestError.unreadable }
    if let authority = authoritiesByAcquisition[acquisitionCount] { return authority }
    guard acquisitionCount >= 3, let postPublishUpstream else { return authority }
    return GitRemoteSyncAuthority(
      repositoryID: authority.repositoryID, contextGeneration: contextGeneration,
      localFullRef: authority.localFullRef, localObjectID: authority.localObjectID,
      configuredRemoteNames: authority.configuredRemoteNames, upstream: postPublishUpstream,
      preCommandRemoteObservation: nil)
  }

  func observePullContinuation(
    repoRoot: String, requestID: GitRequestID
  ) async throws -> GitPullContinuationObservation {
    continuationCancellationStates.append(Task.isCancelled)
    if rejectsCancelledContinuationObservations, Task.isCancelled {
      throw RemoteSyncTestError.unreadable
    }
    if let continuationError { throw continuationError }
    return continuationObservation
  }
}

actor RemoteSyncContextGenerationFixture {
  private var values: [Int?]
  private var readCount = 0

  init(values: [Int?]) {
    self.values = values
  }

  func next() -> Int? {
    defer { readCount += 1 }
    return values[min(readCount, values.count - 1)]
  }

  func set(_ value: Int?) {
    values = [value]
    readCount = 0
  }
}

enum RemoteSyncTestError: Error { case unreadable }

enum RemoteSyncCancellationReadback: Sendable, Equatable {
  case matching
  case unchanged
  case unreadable
}

actor RemoteSyncQueueStartGate {
  private var entered = false
  private var released = false
  private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
  private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

  func enterAndWait() async {
    entered = true
    enteredWaiters.forEach { $0.resume() }
    enteredWaiters.removeAll()
    guard !released else { return }
    await withCheckedContinuation { releaseWaiters.append($0) }
  }

  func waitUntilEntered() async {
    guard !entered else { return }
    await withCheckedContinuation { enteredWaiters.append($0) }
  }

  func release() {
    released = true
    releaseWaiters.forEach { $0.resume() }
    releaseWaiters.removeAll()
  }
}

final class DisposableRemoteSyncRepository {
  let root: String
  let local: String
  let bare: String
  let remoteName: String

  init(remoteName: String = "upstream", createInitialCommit: Bool = true) throws {
    root =
      FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-remote-sync-\(UUID().uuidString)").path
    local = "\(root)/local"
    bare = "\(root)/remote.git"
    self.remoteName = remoteName
    if remoteName == "upstream" && createInitialCommit {
      let template = try SwiftPMTestGitBinary.cachedTemplate(key: "remote-sync") { dir in
        let tBare = dir.appendingPathComponent("remote.git").path
        let tLocal = dir.appendingPathComponent("local").path
        _ = try Self.run(["init", "--bare", tBare])
        _ = try Self.run(["init", "-b", "topic", tLocal])
        _ = try Self.run(["-C", tLocal, "config", "user.name", "Ibudo Test"])
        _ = try Self.run(["-C", tLocal, "config", "user.email", "ibudo@example.invalid"])
        _ = try Self.run(["-C", tLocal, "remote", "add", "--", "upstream", tBare])
        // Tests install hooks here, whatever this Mac's own Git settings say.
        _ = try Self.run(["-C", tLocal, "config", "core.hooksPath", ".git/hooks"])
        _ = try Self.run(["-C", tBare, "config", "core.hooksPath", "hooks"])
        try Data("base\n".utf8).write(to: URL(fileURLWithPath: "\(tLocal)/shared.txt"))
        try Data("local\n".utf8).write(to: URL(fileURLWithPath: "\(tLocal)/local.txt"))
        _ = try Self.run(["-C", tLocal, "add", "shared.txt", "local.txt"])
        _ = try Self.run(["-C", tLocal, "commit", "-m", "initial"])
        _ = try Self.run(["-C", tLocal, "push", "-u", "--", "upstream", "refs/heads/topic:refs/heads/review"])
      }
      try FileManager.default.copyItem(at: template, to: URL(fileURLWithPath: root))
      try git(["remote", "set-url", "upstream", bare])
    } else {
      try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
      _ = try Self.run(["init", "--bare", bare])
      _ = try Self.run(["init", "-b", "topic", local])
      try git(["config", "user.name", "Ibudo Test"])
      try git(["config", "user.email", "ibudo@example.invalid"])
      try git(["remote", "add", "--", remoteName, bare])
      if createInitialCommit {
        try write("base\n", to: "shared.txt")
        try write("local\n", to: "local.txt")
        try git(["add", "shared.txt", "local.txt"])
        try git(["commit", "-m", "initial"])
        try git(["push", "-u", "--", remoteName, "refs/heads/topic:refs/heads/review"])
      }
    }
  }

  func remove() { try? FileManager.default.removeItem(atPath: root) }

  func git(_ arguments: [String]) throws {
    _ = try Self.run(["-C", local] + arguments)
  }

  func gitOutput(_ arguments: [String]) throws -> String {
    try Self.run(["-C", local] + arguments)
  }

  func bareGit(_ arguments: [String]) throws {
    _ = try Self.run(["--git-dir", bare] + arguments)
  }

  func bareRef(_ ref: String) throws -> String {
    try Self.run(["--git-dir", bare, "rev-parse", "--verify", ref])
  }

  func bareRefIfPresent(_ ref: String) throws -> String? {
    try? bareRef(ref)
  }

  func write(_ contents: String, to relativePath: String) throws {
    try Data(contents.utf8).write(to: URL(fileURLWithPath: "\(local)/\(relativePath)"))
  }

  func makeExternalCommit(
    contents: String, file: String = "shared.txt", message: String = "external"
  ) throws -> String {
    let checkout = "\(root)/external-\(UUID().uuidString)"
    _ = try Self.run(["clone", bare, checkout])
    _ = try Self.run(["-C", checkout, "checkout", "review"])
    _ = try Self.run(["-C", checkout, "config", "user.name", "External Test"])
    _ = try Self.run(["-C", checkout, "config", "user.email", "external@example.invalid"])
    try Data(contents.utf8).write(to: URL(fileURLWithPath: "\(checkout)/\(file)"))
    _ = try Self.run(["-C", checkout, "add", file])
    _ = try Self.run(["-C", checkout, "commit", "-m", message])
    _ = try Self.run(["-C", checkout, "push", "origin", "HEAD:refs/heads/review"])
    return try Self.run(["-C", checkout, "rev-parse", "HEAD"])
  }

  static func run(_ arguments: [String]) throws -> String {
    let process = Process()
    let stdout = Pipe()
    let stderr = Pipe()
    process.executableURL = SwiftPMTestGitBinary.url
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = stdout
    process.standardError = stderr
    try process.run()
    process.waitUntilExit()
    let output = stdout.fileHandleForReading.readDataToEndOfFile()
    let error = stderr.fileHandleForReading.readDataToEndOfFile()
    guard process.terminationStatus == 0 else {
      throw NSError(
        domain: "DisposableRemoteSyncRepository", code: Int(process.terminationStatus),
        userInfo: [NSLocalizedDescriptionKey: String(data: error, encoding: .utf8) ?? "git failed"])
    }
    return (String(data: output, encoding: .utf8) ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
