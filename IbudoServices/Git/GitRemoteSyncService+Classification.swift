import Foundation
import IbudoCore

extension GitRemoteSyncService {
  static func operands(
    action: GitRemoteSyncAction, authority: GitRemoteSyncAuthority
  ) -> GitRemoteSyncOperands? {
    switch action {
    case .fetch(let remote), .fetchPrune(let remote):
      guard authority.configuredRemoteNames.contains(remote) else { return nil }
      return GitRemoteSyncOperands(remote: remote, source: nil, destination: nil)
    case .fetchAll:
      // Names no single remote; the service runs it without operands.
      return nil
    case .deleteRemoteBranch(let remote, let ref, _):
      guard authority.configuredRemoteNames.contains(remote),
        ref.rawValue.hasPrefix("refs/heads/"), ref.rawValue.count > "refs/heads/".count
      else { return nil }
      return GitRemoteSyncOperands(remote: remote, source: nil, destination: ref)
    case .pull, .pullMerge, .pullRebase:
      guard let source = authority.localFullRef, let upstream = authority.upstream,
        upstream.hasTrackingAuthority,
        authority.configuredRemoteNames.contains(upstream.remoteName)
      else { return nil }
      return GitRemoteSyncOperands(
        remote: upstream.remoteName, source: source, destination: upstream.remoteFullRef)
    case .push:
      guard authority.localObjectID != nil,
        let source = authority.localFullRef, let upstream = authority.upstream,
        upstream.hasTrackingAuthority,
        authority.configuredRemoteNames.contains(upstream.remoteName)
      else { return nil }
      return GitRemoteSyncOperands(
        remote: upstream.remoteName, source: source, destination: upstream.remoteFullRef)
    case .publish(let remote):
      guard authority.localObjectID != nil,
        let source = authority.localFullRef, authority.upstream == nil,
        authority.configuredRemoteNames.contains(remote),
        let destination = try? GitFullRef(source.rawValue)
      else { return nil }
      return GitRemoteSyncOperands(remote: remote, source: source, destination: destination)
    }
  }

  static func matchesInitialAuthority(
    captured: GitRemoteSyncAuthority,
    live: GitRemoteSyncAuthority,
    action: GitRemoteSyncAction
  ) -> Bool {
    guard captured.repositoryID == live.repositoryID,
      captured.contextGeneration == live.contextGeneration,
      captured.localFullRef == live.localFullRef
    else { return false }
    switch action {
    case .fetch(let remote), .fetchPrune(let remote), .deleteRemoteBranch(let remote, _, _):
      return captured.configuredRemoteNames.contains(remote)
        && live.configuredRemoteNames.contains(remote)
    case .fetchAll:
      return !live.configuredRemoteNames.isEmpty
    case .pull, .pullMerge, .pullRebase:
      return captured.upstream == live.upstream
    case .push:
      return captured.localObjectID == live.localObjectID
        && captured.upstream == live.upstream
    case .publish(let remote):
      return captured.localObjectID == live.localObjectID
        && captured.upstream == nil && live.upstream == nil
        && captured.configuredRemoteNames.contains(remote)
        && live.configuredRemoteNames.contains(remote)
    }
  }

  static func matchesPostObservationAuthority(
    captured: GitRemoteSyncAuthority,
    live: GitRemoteSyncAuthority,
    action: GitRemoteSyncAction,
    remote: GitRemoteName
  ) -> Bool {
    guard captured.repositoryID == live.repositoryID,
      captured.contextGeneration == live.contextGeneration,
      captured.localFullRef == live.localFullRef,
      captured.localObjectID == live.localObjectID
    else { return false }
    switch action {
    case .push:
      return captured.upstream == live.upstream
        && live.configuredRemoteNames.contains(remote)
    case .publish:
      return live.upstream == nil && live.configuredRemoteNames.contains(remote)
    case .deleteRemoteBranch:
      return live.configuredRemoteNames.contains(remote)
    case .fetch, .fetchPrune, .fetchAll, .pull, .pullMerge, .pullRebase:
      return false
    }
  }

  static func readbackArguments(
    remote: GitRemoteName, destination: GitFullRef
  ) -> [String] {
    ["ls-remote", "--", remote.rawValue, destination.rawValue]
  }

  static func classifySimple(
    _ result: GitCommandResult,
    action: GitRemoteSyncAction,
    successCode: String
  ) -> GitRemoteSyncServiceResult {
    guard result.didStart || result.outcomeUncertain else {
      return notStarted(
        outcome: result.cancelled ? .cancelled : .notApplied(.rejected),
        code: result.cancelled ? "git_remote_sync_cancelled" : "git_remote_sync_not_started",
        message: "The Git network command did not start.")
    }
    if result.succeeded {
      return started(
        action: action, outcome: .succeeded, code: successCode,
        message: "The Git network operation completed.")
    }
    return startedFromFailure(result, action: action, defaultCode: "git_remote_sync_failed")
  }

  static func startedFromFailure(
    _ result: GitCommandResult,
    action: GitRemoteSyncAction,
    defaultCode: String
  ) -> GitRemoteSyncServiceResult {
    if result.outcomeUncertain {
      return started(
        action: action, outcome: .unresolved, code: "git_remote_outcome_uncertain",
        message: "Git completion was lost. Refresh repository state before another operation.",
        commandStartDisposition: result.didStart ? .started : .possiblyDispatched)
    }
    if result.cancelled {
      return started(
        action: action, outcome: .cancelled, code: "git_remote_sync_cancelled",
        message: "The Git network operation was cancelled after it started.")
    }
    if result.timedOut {
      return started(
        action: action, outcome: .timedOut, code: "git_remote_sync_timed_out",
        message: "The Git network operation timed out.")
    }
    if GitRemoteSyncParser.isAuthenticationFailure(result) {
      return started(
        action: action, outcome: .authenticationRequired,
        code: "git_remote_authentication_required",
        message:
          "Git authentication is required. Check the configured credential helper or askpass integration."
      )
    }
    if GitRemoteSyncParser.isUnreachable(result) {
      return started(
        action: action, outcome: .notApplied(.rejected), code: "git_remote_unreachable",
        message: "The remote could not be reached, so nothing was sent.")
    }
    return started(
      action: action, outcome: .notApplied(.rejected), code: defaultCode,
      message: GitRemoteSyncParser.failureReason(result) ?? "Git gave no reason.")
  }

  static func classifyObservationFailure(
    _ result: GitCommandResult,
    action: GitRemoteSyncAction
  ) -> GitRemoteSyncServiceResult {
    // This read comes before the push, so whatever went wrong, nothing was sent.
    if result.outcomeUncertain || result.succeeded {
      return started(
        action: action, outcome: .notApplied(.rejected), code: "git_remote_readback_unavailable",
        message: "Git gave no usable answer.")
    }
    return startedFromFailure(result, action: action, defaultCode: "git_remote_readback_unavailable")
  }

  static func reconcilePushLike(
    action: GitRemoteSyncAction,
    localObjectID: GitObjectID,
    before: GitRemoteRefReadOutcome,
    after: GitRemoteRefReadOutcome,
    process: GitCommandResult,
    porcelain _: GitPushPorcelainOutcome
  ) -> GitRemoteSyncServiceResult {
    if case .present(_, let objectID) = after, objectID == localObjectID {
      return started(
        action: action, outcome: .succeeded, code: "git_remote_push_applied",
        message: "The exact remote branch now matches the captured local object.",
        commandStartDisposition: process.outcomeUncertain && !process.didStart ? .possiblyDispatched : .started)
    }
    if process.outcomeUncertain || GitRemoteSyncParser.isUnreachable(process) {
      return startedFromFailure(process, action: action, defaultCode: "git_remote_push_unresolved")
    }
    if unchanged(before: before, after: after),
      process.cancelled || process.timedOut
        || GitRemoteSyncParser.isAuthenticationFailure(process)
          && !GitRemoteSyncParser.gaveUpAfterSigningIn(process)
    {
      return startedFromFailure(process, action: action, defaultCode: "git_remote_push_not_applied")
    }
    if action.isPublish, case .absent = before, case .absent = after {
      return started(
        action: action, outcome: .notApplied(.rejected),
        code: "git_remote_publish_not_applied",
        message: GitRemoteSyncParser.failureReason(process) ?? "Git gave no reason.")
    }
    if unchanged(before: before, after: after) {
      return started(
        action: action, outcome: .notApplied(.rejected), code: "git_remote_push_not_applied",
        message: GitRemoteSyncParser.failureReason(process) ?? "Git gave no reason.")
    }
    return started(
      action: action, outcome: .unresolved, code: "git_remote_push_unresolved",
      message:
        "The exact remote branch outcome is unresolved. Fetch accepted remote truth before another push or publish."
    )
  }

  static func classifyDefinitivePushPorcelain(
    action: GitRemoteSyncAction,
    porcelain: GitPushPorcelainOutcome,
    process: GitCommandResult
  ) -> GitRemoteSyncServiceResult? {
    switch porcelain {
    case .updated, .upToDate:
      return started(
        action: action, outcome: .succeeded, code: "git_remote_push_applied",
        message: "Git reported the exact requested remote branch as applied.")
    case .nonFastForward:
      return started(
        action: action, outcome: .notApplied(.rejected),
        code: "git_remote_push_non_fast_forward",
        message:
          "Fetch the remote changes and integrate them into the local branch before pushing again."
      )
    case .rejected:
      return started(
        action: action, outcome: .notApplied(.rejected), code: "git_remote_push_rejected",
        message: GitRemoteSyncParser.failureReason(process) ?? "Git gave no reason.")
    case .malformed:
      return nil
    }
  }

  static func unchanged(
    before: GitRemoteRefReadOutcome, after: GitRemoteRefReadOutcome
  ) -> Bool {
    switch (before, after) {
    case (.present(_, let lhs), .present(_, let rhs)):
      return lhs == rhs
    case (.absent, .absent):
      return true
    default:
      return false
    }
  }

  static func started(
    action: GitRemoteSyncAction,
    outcome: GitRemoteSyncOutcome,
    code: String,
    message: String,
    reconciliationEvidence: GitRemoteSyncReconciliationEvidence = .none,
    commandStartDisposition: GitRemoteSyncCommandStartDisposition = .started
  ) -> GitRemoteSyncServiceResult {
    GitRemoteSyncServiceResult(
      commandStartDisposition: commandStartDisposition, outcome: outcome,
      diagnosticCode: code, diagnosticMessage: String(message.prefix(GitRemoteSyncParser.maximumReasonLength)),
      localRefreshEffect: GitRemoteSyncPolicy.localRefreshEffect(afterStarting: action),
      gitHubRefreshEffect: GitRemoteSyncPolicy.gitHubRefreshEffect(for: action, outcome: outcome),
      reconciliationEvidence: reconciliationEvidence)
  }

  static func notStarted(
    outcome: GitRemoteSyncOutcome,
    code: String,
    message: String
  ) -> GitRemoteSyncServiceResult {
    GitRemoteSyncServiceResult(
      commandStartDisposition: .notStarted, outcome: outcome,
      diagnosticCode: code, diagnosticMessage: String(message.prefix(GitRemoteSyncParser.maximumReasonLength)),
      localRefreshEffect: nil)
  }

  static func refreshDomains(
    _ effect: GitRemoteSyncLocalRefreshEffect?
  ) -> Set<GitOperationRefreshDomain> {
    guard let effect else { return [] }
    var domains: Set<GitOperationRefreshDomain> = []
    if effect.repositorySlices.contains(.branch) { domains.insert(.branch) }
    if effect.repositorySlices.contains(.workingTree) { domains.insert(.status) }
    if effect.repositorySlices.contains(.history) { domains.insert(.history) }
    if effect.repositorySlices.contains(.stash) { domains.insert(.stash) }
    return domains
  }

  static func queueDisposition(
    _ result: GitRemoteSyncServiceResult
  ) -> GitCommandStartedDisposition? {
    guard result.commandStartDisposition != .notStarted else { return nil }
    if result.outcome == .succeeded { return .succeeded }
    return .failed(
      GitContractError(
        code: .commandFailed, repoRoot: nil, operationFamily: .remote,
        diagnosticCode: result.diagnosticCode, retrySuitability: .notRetryable,
        message: result.diagnosticMessage))
  }
}
