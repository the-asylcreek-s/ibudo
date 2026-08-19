import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitRemoteSyncServicePass4SwiftPMTests")
struct GitRemoteSyncServicePass4SwiftPMTests {
  @Test
  func equalGenerationFromAnotherExecutionContextCannotAuthorizeQueuedWork() async throws {
    let fixture = try RemoteSyncServiceFixture()
    let originating = GitRemoteSyncExecutionContext(
      workspaceID: "workspace", workspaceTabID: "tab-a", sourcePaneContentID: "pane-a",
      contextGeneration: fixture.authority.contextGeneration)
    let other = GitRemoteSyncExecutionContext(
      workspaceID: "workspace", workspaceTabID: "tab-b", sourcePaneContentID: "pane-b",
      contextGeneration: fixture.authority.contextGeneration)
    let wrongContextService = GitRemoteSyncService(
      commandRunner: fixture.runner, operationQueue: GitOperationQueue(),
      authorityAcquirer: fixture.authorities, contextGeneration: { _ in 7 },
      executionContextMatches: { executionContext, _ in executionContext == other })
    let result = await wrongContextService.execute(
      action: .fetch(fixture.remote), capturedAuthority: fixture.authority,
      operationID: GitOperationID("wrong-equal-generation-context"),
      requestID: GitRequestID("wrong-equal-generation-context"),
      executionContext: originating)

    #expect(result.commandStartDisposition == .notStarted)
    #expect(result.outcome == .stale)
    #expect(await fixture.runner.requests.isEmpty)

    let exactContextService = GitRemoteSyncService(
      commandRunner: fixture.runner, operationQueue: GitOperationQueue(),
      authorityAcquirer: fixture.authorities, contextGeneration: { _ in 7 },
      executionContextMatches: { executionContext, _ in executionContext == originating })
    let exact = await exactContextService.execute(
      action: .fetch(fixture.remote), capturedAuthority: fixture.authority,
      operationID: GitOperationID("exact-equal-generation-context"),
      requestID: GitRequestID("exact-equal-generation-context"),
      executionContext: originating)

    #expect(exact.outcome == .succeeded)
    #expect(await fixture.runner.requests.map(\.arguments) == [["fetch", "--", "upstream"]])
  }

  @Test(arguments: [GitRemoteSyncAction.fetch(try! GitRemoteName("upstream")), .pull])
  func contextGenerationChangedDuringFinalAuthorityAcquisitionStartsNoNetworkCommand(
    _ action: GitRemoteSyncAction
  ) async throws {
    let fixture = try RemoteSyncServiceFixture()
    let acquisitionGate = RemoteSyncQueueStartGate()
    await fixture.authorities.setAcquisitionGate(acquisitionGate)
    let task = Task {
      await fixture.service.execute(
        action: action, capturedAuthority: fixture.authority,
        operationID: GitOperationID("changed-generation"),
        requestID: GitRequestID("changed-generation"))
    }
    await acquisitionGate.waitUntilEntered()

    await fixture.generations.set(8)
    await acquisitionGate.release()
    let result = await task.value

    #expect(result.commandStartDisposition == .notStarted)
    #expect(result.outcome == .stale)
    #expect(result.localRefreshEffect == nil)
    #expect(await fixture.runner.requests.isEmpty)
  }

  @Test(arguments: [
    RemoteSyncPullCancellationEvidence.needsUserAction,
    .none,
    .unreadable,
  ])
  func cancelledPullInspectsContinuationWithoutCancellation(
    _ evidence: RemoteSyncPullCancellationEvidence
  ) async throws {
    let fixture = try RemoteSyncServiceFixture()
    await fixture.authorities.rejectCancelledContinuationObservations()
    switch evidence {
    case .needsUserAction:
      await fixture.authorities.setContinuationObservation(
        GitPullContinuationObservation(
          mergeInProgress: true, rebaseInProgress: false, hasConflicts: false))
    case .none:
      break
    case .unreadable:
      await fixture.authorities.setContinuationError(RemoteSyncTestError.unreadable)
    }
    let pullGate = RemoteSyncQueueStartGate()
    await fixture.runner.setPullCancellationGate(pullGate)
    let task = Task {
      await fixture.service.execute(
        action: .pull, capturedAuthority: fixture.authority,
        operationID: GitOperationID("cancelled-pull"),
        requestID: GitRequestID("cancelled-pull"))
    }
    await pullGate.waitUntilEntered()

    task.cancel()
    await pullGate.release()
    let result = await task.value

    let expected: GitRemoteSyncOutcome =
      evidence == .needsUserAction
      ? .needsUserAction
      : evidence == .none ? .cancelled : .unresolved
    #expect(result.outcome == expected)
    #expect(result.commandStartDisposition == .started)
    #expect(result.localRefreshEffect?.repositorySlices == [.branch, .workingTree, .history])
    #expect(await fixture.authorities.continuationCancellationStates == [false])
  }

  @Test(arguments: [
    GitRemoteSyncAction.push, GitRemoteSyncAction.publish(try! GitRemoteName("upstream")),
  ])
  func contextGenerationChangedDuringPostObservationAuthorityStopsConsequence(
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
        operationID: GitOperationID("changed-generation-after-observation"),
        requestID: GitRequestID("changed-generation-after-observation"))
    }
    await acquisitionGate.waitUntilEntered()

    await fixture.generations.set(8)
    await acquisitionGate.release()
    let result = await task.value

    #expect(result.commandStartDisposition == .started)
    #expect(result.outcome == .stale)
    #expect(result.localRefreshEffect?.repositorySlices == [.branch])
    #expect(
      await fixture.runner.requests.map(\.arguments) == [
        ["ls-remote", "--", "upstream", destination]
      ])
  }

  @Test(arguments: [
    GitRemoteSyncAction.push, GitRemoteSyncAction.publish(try! GitRemoteName("upstream")),
  ])
  func incompleteProcessFlagsForceAuthoritativeReadback(
    _ action: GitRemoteSyncAction
  ) async throws {
    for evidence in RemoteSyncIncompleteProcessEvidence.allCases {
      let fixture = try RemoteSyncServiceFixture(hasUpstream: action == .push)
      let destination = action == .push ? "refs/heads/review" : "refs/heads/topic"
      let before =
        action == .push
        ? remote("1111111111111111111111111111111111111111", ref: destination)
        : .succeeded(stdout: Data(), stderr: Data())
      await fixture.runner.setResults([
        before,
        evidence.processResult(source: "refs/heads/topic", destination: destination),
        evidence.readbackResult(localObjectID: fixture.localOID, destination: destination),
      ])
      if case .publish = action, evidence == .appliedAfterCancelledPorcelain {
        await fixture.authorities.setPostPublishUpstream(
          GitRemoteSyncUpstream(
            remoteName: fixture.remote, remoteFullRef: try GitFullRef(destination),
            remoteTrackingFullRef: try GitFullRef("refs/remotes/upstream/topic"),
            remoteTrackingObjectID: fixture.localOID))
      }

      let result = await fixture.service.execute(
        action: action, capturedAuthority: fixture.authority,
        operationID: GitOperationID("incomplete-\(evidence)"),
        requestID: GitRequestID("incomplete-\(evidence)"))

      #expect(result.outcome == evidence.expectedOutcome)
      #expect(result.reconciliationEvidence == .completed)
      #expect(
        await fixture.runner.requests.map(\.arguments).filter { $0.first == "ls-remote" }.count
          == 2)
    }
  }

  private func remote(_ objectID: String, ref: String) -> GitCommandResult {
    .succeeded(stdout: Data("\(objectID)\t\(ref)\n".utf8), stderr: Data())
  }
}

enum RemoteSyncIncompleteProcessEvidence: String, CaseIterable, Sendable {
  case appliedAfterCancelledPorcelain
  case notAppliedAfterTimedOutPorcelain
  case unresolvedAfterTruncatedPorcelain

  var expectedOutcome: GitRemoteSyncOutcome {
    switch self {
    case .appliedAfterCancelledPorcelain: .succeeded
    case .notAppliedAfterTimedOutPorcelain: .notApplied(.rejected)
    case .unresolvedAfterTruncatedPorcelain: .unresolved
    }
  }

  func processResult(source: String, destination: String) -> GitCommandResult {
    let marker: String
    switch self {
    case .appliedAfterCancelledPorcelain: marker = " "
    case .notAppliedAfterTimedOutPorcelain: marker = "="
    case .unresolvedAfterTruncatedPorcelain: marker = "!"
    }
    return GitCommandResult(
      stdout: Data("\(marker)\t\(source):\(destination)\t[result]\n".utf8),
      stderr: Data(), exitCode: self == .unresolvedAfterTruncatedPorcelain ? 1 : 0,
      commandSummary: "git",
      stdoutTruncated: self == .unresolvedAfterTruncatedPorcelain,
      timedOut: self == .notAppliedAfterTimedOutPorcelain,
      cancelled: self == .appliedAfterCancelledPorcelain)
  }

  func readbackResult(localObjectID: GitObjectID, destination: String) -> GitCommandResult {
    switch self {
    case .appliedAfterCancelledPorcelain:
      return remote(localObjectID.rawValue, ref: destination)
    case .notAppliedAfterTimedOutPorcelain:
      return destination == "refs/heads/topic"
        ? .succeeded(stdout: Data(), stderr: Data())
        : remote("1111111111111111111111111111111111111111", ref: destination)
    case .unresolvedAfterTruncatedPorcelain:
      return remote("3333333333333333333333333333333333333333", ref: destination)
    }
  }

  private func remote(_ objectID: String, ref: String) -> GitCommandResult {
    .succeeded(stdout: Data("\(objectID)\t\(ref)\n".utf8), stderr: Data())
  }
}

enum RemoteSyncPullCancellationEvidence: Sendable, Equatable {
  case needsUserAction
  case none
  case unreadable
}
