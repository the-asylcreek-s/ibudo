import Foundation
import IbudoCore

extension GitRemoteSyncService {
  /// Deletes one remote branch without force: read the remote, push `--delete`, read it again.
  func executeDeleteRemoteBranch(
    action: GitRemoteSyncAction,
    captured: GitRemoteSyncAuthority,
    executionContext: GitRemoteSyncExecutionContext?,
    operands: GitRemoteSyncOperands,
    repoRoot: String,
    requestID: GitRequestID,
    lifecycle: GitRemoteSyncLifecycle
  ) async -> GitRemoteSyncServiceResult {
    guard case .deleteRemoteBranch(_, _, let confirmedObjectID) = action,
      let destination = operands.destination
    else {
      return Self.notStarted(
        outcome: .notApplied(.rejected), code: "git_remote_sync_authority_invalid",
        message: "The exact remote branch is unavailable.")
    }
    let headResult = await runNetwork(
      repoRoot: repoRoot, requestID: requestID,
      arguments: ["ls-remote", "--symref", "--", operands.remote.rawValue, "HEAD"],
      command: .observation, lifecycle: lifecycle)
    guard headResult.didStart || headResult.outcomeUncertain else {
      return Self.classifySimple(
        headResult, action: action, successCode: "git_remote_observation_succeeded")
    }
    switch GitRemoteSyncParser.remoteHeadSymref(result: headResult) {
    case .unreadable:
      return Self.classifyObservationFailure(headResult, action: action)
    case .branch(let defaultBranch) where defaultBranch == destination:
      return Self.started(
        action: action, outcome: .notApplied(.rejected),
        code: "git_remote_delete_default_branch",
        message: "The remote's default branch is never deleted by this action.")
    case .branch, .none:
      break
    }

    let beforeResult = await runNetwork(
      repoRoot: repoRoot, requestID: requestID,
      arguments: Self.readbackArguments(remote: operands.remote, destination: destination),
      command: .observation, lifecycle: lifecycle)
    guard beforeResult.didStart || beforeResult.outcomeUncertain else {
      return Self.classifySimple(
        beforeResult, action: action, successCode: "git_remote_observation_succeeded")
    }
    switch GitRemoteSyncParser.remoteRefObservation(
      result: beforeResult, action: action, expectedRef: destination)
    {
    case .unreadable:
      return Self.classifyObservationFailure(beforeResult, action: action)
    case .absent:
      return Self.started(
        action: action, outcome: .notApplied(.rejected), code: "git_remote_delete_absent",
        message: "The remote branch is already gone. Fetch to refresh remote branches.")
    case .present(_, let objectID) where objectID != confirmedObjectID:
      return Self.started(
        action: action, outcome: .notApplied(.rejected), code: "git_remote_delete_oid_changed",
        message: "The remote branch moved after it was confirmed. Fetch and review it first.")
    case .present:
      break
    }

    let observed = await liveAuthority(
      captured: captured, executionContext: executionContext,
      repoRoot: repoRoot, requestID: requestID)
    if case .unreadable = observed {
      return Self.notStarted(
        outcome: .notApplied(.rejected), code: Self.unreadableCode,
        message: Self.unreadableMessage)
    }
    guard case .read(let live) = observed,
      Self.matchesPostObservationAuthority(
        captured: captured, live: live, action: action, remote: operands.remote)
    else {
      return Self.started(
        action: action, outcome: .stale, code: "git_remote_sync_stale_after_observation",
        message: "Repository state changed after remote observation.")
    }
    guard !Task.isCancelled else {
      return Self.started(
        action: action, outcome: .cancelled, code: "git_remote_sync_cancelled",
        message: "The Git network operation was cancelled after remote observation.")
    }

    let pushResult = await runNetwork(
      repoRoot: repoRoot, requestID: requestID,
      arguments: [
        "push", "--porcelain", "--delete",
        "--force-with-lease=\(destination.rawValue):\(confirmedObjectID.rawValue)",
        "--", operands.remote.rawValue, destination.rawValue,
      ],
      command: .push, lifecycle: lifecycle)
    let reconciliationStartedAt = Date()
    lifecycle.emit(.reconciliationStarted, since: reconciliationStartedAt)
    let afterResult = await runCancellationShieldedReadback(
      repoRoot: repoRoot, requestID: requestID,
      arguments: Self.readbackArguments(remote: operands.remote, destination: destination),
      lifecycle: lifecycle)
    let classified = Self.classifyDelete(
      action: action, process: pushResult,
      after: GitRemoteSyncParser.remoteRefObservation(
        result: afterResult, action: action, expectedRef: destination))
    let reconciled = GitRemoteSyncServiceResult(
      commandStartDisposition: classified.commandStartDisposition,
      outcome: classified.outcome, diagnosticCode: classified.diagnosticCode,
      diagnosticMessage: classified.diagnosticMessage,
      localRefreshEffect: classified.localRefreshEffect,
      gitHubRefreshEffect: classified.gitHubRefreshEffect,
      reconciliationEvidence: .completed)
    lifecycle.emit(.reconciliationCompleted, since: reconciliationStartedAt, result: reconciled)
    return reconciled
  }

  static func classifyDelete(
    action: GitRemoteSyncAction,
    process: GitCommandResult,
    after: GitRemoteRefReadOutcome
  ) -> GitRemoteSyncServiceResult {
    switch after {
    case .absent:
      return started(
        action: action, outcome: .succeeded, code: "git_remote_delete_applied",
        message: "The remote branch is gone.",
        commandStartDisposition: process.outcomeUncertain && !process.didStart ? .possiblyDispatched : .started)
    case .present(.deleteRemoteBranch(_, _, let confirmedObjectID), let objectID)
      where objectID != confirmedObjectID && !process.outcomeUncertain:
      return started(
        action: action, outcome: .notApplied(.rejected), code: "git_remote_delete_oid_changed",
        message: "The remote branch moved after it was confirmed. Fetch and review it first.")
    case .present:
      return startedFromFailure(process, action: action, defaultCode: "git_remote_delete_rejected")
    case .unreadable where !process.outcomeUncertain && GitRemoteSyncParser.isUnreachable(process):
      return startedFromFailure(process, action: action, defaultCode: "git_remote_delete_unresolved")
    case .unreadable:
      return started(
        action: action, outcome: .unresolved, code: "git_remote_delete_unresolved",
        message: "The remote branch could not be read back. Fetch the remote to establish its state.")
    }
  }
}
