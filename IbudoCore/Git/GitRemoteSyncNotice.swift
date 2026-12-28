import Foundation

/// What the user is told when a Fetch, Pull, Push or Publish finishes.
public struct GitRemoteSyncNotice: Sendable, Equatable {
  public let title: String
  public let subtitle: String
  public let body: String
  public let isFailure: Bool

  /// Subtitle and body as one text, for a place that shows only one.
  public var detail: String {
    guard isFailure else { return body }
    // "Push failed" already says that it was rejected.
    let parts = subtitle == Self.rejected && !body.isEmpty ? [body] : [subtitle, body]
    return parts.filter { !$0.isEmpty }.joined(separator: " ")
  }

  public init(title: String, subtitle: String, body: String, isFailure: Bool) {
    self.title = title
    self.subtitle = subtitle
    self.body = body
    self.isFailure = isFailure
  }

  /// Returns nil when the operation was cancelled or superseded, so nothing is worth announcing.
  /// `commandSucceeded` keeps a landed push or pull from being titled "failed" when only the
  /// refresh afterwards needs attention.
  public static func make(
    action: GitRemoteSyncAction,
    outcome: GitRemoteSyncOutcome,
    commandSucceeded: Bool = false,
    diagnosticCode: String?,
    diagnosticMessage: String? = nil,
    snapshot: GitRepositorySnapshot?
  ) -> Self? {
    switch outcome {
    case .cancelled, .stale:
      return nil
    case .succeeded:
      var body = snapshot.flatMap(relation) ?? ""
      // The current branch's relation says nothing about a branch deleted elsewhere.
      if case .deleteRemoteBranch = action { body = "" }
      return Self(
        title: successTitle(action: action, snapshot: snapshot),
        subtitle: snapshot?.displayName ?? "",
        body: body,
        isFailure: false)
    case .notApplied, .authenticationRequired, .needsUserAction, .timedOut, .unresolved:
      let detail = outcomeDetail(
        outcome: outcome, diagnosticCode: diagnosticCode, diagnosticMessage: diagnosticMessage) ?? ""
      return Self(
        title: commandSucceeded
          ? successTitle(action: action, snapshot: snapshot)
          : "\(name(action)) \(outcome == .unresolved ? "not confirmed" : "failed")",
        subtitle: outcomeTitle(outcome, diagnosticCode: diagnosticCode) ?? "",
        body: detail.count > 512 ? "\(detail.prefix(512))… Open Activity for the rest." : detail,
        isFailure: true)
    }
  }

  /// What the bell says while the operation runs.
  public static func runningTitle(
    action: GitRemoteSyncAction, authority: GitRemoteSyncAuthority
  ) -> String {
    let branch = authority.localFullRef.map { shortName($0) }
    switch action {
    case .fetch(let remote), .fetchPrune(let remote):
      return "Fetching \(remote.rawValue)…"
    case .fetchAll:
      return "Fetching all remotes…"
    case .pull, .pullMerge, .pullRebase:
      return authority.upstream.map { "Pulling from \($0.remoteName.rawValue)…" } ?? "Pulling…"
    case .push:
      return branch.map { "Pushing \($0)…" } ?? "Pushing…"
    case .publish(let remote):
      return branch.map { "Publishing \($0) to \(remote.rawValue)…" }
        ?? "Publishing to \(remote.rawValue)…"
    case .deleteRemoteBranch(let remote, let ref, _):
      return "Deleting \(branchLabel(remote, ref))…"
    }
  }

  private static func successTitle(
    action: GitRemoteSyncAction, snapshot: GitRepositorySnapshot?
  ) -> String {
    let branch = snapshot?.branch
    switch action {
    case .fetch(let remote):
      return "Fetched \(remote.rawValue)"
    case .fetchPrune(let remote):
      return "Fetched \(remote.rawValue) (pruned)"
    case .fetchAll:
      return "Fetched all remotes"
    case .pull, .pullMerge, .pullRebase:
      return branch?.upstreamRemoteName.map { "Pulled from \($0.rawValue)" } ?? "Pulled"
    case .push:
      return branch?.currentName.map { "Pushed \($0)" } ?? "Pushed"
    case .publish(let remote):
      return branch?.currentName.map { "Published \($0) to \(remote.rawValue)" }
        ?? "Published to \(remote.rawValue)"
    case .deleteRemoteBranch(let remote, let ref, _):
      return "Deleted \(branchLabel(remote, ref))"
    }
  }

  /// The same for every variant of an action.
  public static func name(_ action: GitRemoteSyncAction) -> String {
    switch action {
    case .fetch, .fetchPrune, .fetchAll: "Fetch"
    case .pull, .pullMerge, .pullRebase: "Pull"
    case .push: "Push"
    case .publish: "Publish"
    case .deleteRemoteBranch(let remote, let ref, _): "Delete \(branchLabel(remote, ref))"
    }
  }

  private static func branchLabel(_ remote: GitRemoteName, _ ref: GitFullRef) -> String {
    "\(remote.rawValue)/\(shortName(ref))"
  }

  private static func shortName(_ ref: GitFullRef) -> String {
    let prefix = "refs/heads/"
    return ref.rawValue.hasPrefix(prefix)
      ? String(ref.rawValue.dropFirst(prefix.count)) : ref.rawValue
  }

  /// The current branch against its upstream, as it is after the operation.
  private static func relation(_ snapshot: GitRepositorySnapshot) -> String? {
    let branch = snapshot.branch
    guard !branch.isDetached, let name = branch.currentName else { return nil }
    let current = snapshot.branches.first { $0.kind == .local && $0.isCurrent }
    guard let upstreamRef = current?.upstreamFullRefName else { return "\(name) has no upstream" }
    let upstream = branch.upstreamName ?? current?.upstreamDisplayName ?? upstreamRef
    // Without a tracking ref name the upstream is not a remote branch (e.g. a local branch).
    guard branch.upstreamTrackingFullRef != nil else { return nil }
    guard branch.upstreamTrackingObjectID != nil else {
      return "\(name)'s upstream \(upstream) no longer exists"
    }
    switch (branch.aheadCount, branch.behindCount) {
    case (0, 0): return "\(name) is up to date with \(upstream)"
    case (let ahead, 0): return "\(name) is \(ahead) ahead of \(upstream)"
    case (0, let behind): return "\(name) is \(behind) behind \(upstream)"
    case (let ahead, let behind): return "\(name) is \(ahead) ahead, \(behind) behind \(upstream)"
    }
  }

  private static let unreadableCode = "git_remote_sync_repository_unreadable"
  private static let unreachableCode = "git_remote_unreachable"
  private static let connectionDroppedCode = "git_connection_dropped"
  private static let rejected = "Remote operation was rejected."

  public static func outcomeTitle(_ outcome: GitRemoteSyncOutcome, diagnosticCode: String?) -> String? {
    switch diagnosticCode {
    case unreadableCode: return "The repository could not be read."
    case unreachableCode: return "Could not reach the remote."
    case connectionDroppedCode: return "The connection dropped before this could start."
    case "git_remote_readback_unavailable" where outcome == .notApplied(.rejected):
      return "The remote could not be read."
    case "git_remote_sync_failed": return "Git reported an error."
    case "git_remote_fetch_all_partial" where outcome == .notApplied(.rejected):
      return "Not every remote could be fetched."
    default: break
    }
    return switch outcome {
    case .succeeded: nil
    case .notApplied: rejected
    case .authenticationRequired: "Authentication is required."
    case .needsUserAction: "The operation needs your attention."
    case .cancelled: "Remote operation cancelled."
    case .timedOut: "Remote operation timed out."
    case .stale: "Repository state changed before the operation could continue."
    case .unresolved: "The remote result could not be confirmed."
    }
  }

  /// `diagnosticMessage` is shown only for the codes that carry Git's own reason.
  public static func outcomeDetail(
    outcome: GitRemoteSyncOutcome, diagnosticCode: String?, diagnosticMessage: String? = nil
  ) -> String? {
    switch (outcome, diagnosticCode) {
    case (.notApplied, "git_remote_push_non_fast_forward"):
      "Fetch the remote changes and integrate them into the local branch before pushing again."
    case (.notApplied, "git_remote_push_destination_absent"):
      "The upstream branch no longer exists on the remote. Nothing was pushed."
    case (.notApplied, connectionDroppedCode):
      "Nothing was sent."
    case (.notApplied, unreachableCode):
      "Nothing was sent. Check your connection and the remote's address."
    case (.notApplied, "git_remote_readback_unavailable"):
      ["Nothing was sent.", diagnosticMessage].compactMap(\.self).joined(separator: " ")
    case (.notApplied, "git_remote_push_not_applied"),
      (.notApplied, "git_remote_push_rejected"),
      (.notApplied, "git_remote_publish_not_applied"),
      (.notApplied, "git_remote_delete_rejected"),
      (.notApplied, "git_remote_sync_failed"),
      (.notApplied, "git_remote_fetch_all_partial"):
      diagnosticMessage
    case (.notApplied, "git_remote_delete_default_branch"):
      "The remote's default branch cannot be deleted from here."
    case (.notApplied, "git_remote_delete_absent"):
      "The branch is already gone from the remote. Fetch to refresh remote branches."
    case (.notApplied, "git_remote_delete_oid_changed"):
      "The remote branch moved after you confirmed. Fetch and review it before deleting."
    case (.notApplied, unreadableCode):
      "It may have changed while Git was reading it. Nothing was sent."
    case (.notApplied, _):
      "Inspect the remote or hook output before taking another action."
    case (.authenticationRequired, "git_remote_fetch_all_partial"):
      [
        "Some remotes could not be fetched.",
        diagnosticMessage.map { ".!?".contains($0.suffix(1)) ? $0 : "\($0)." },
        "Check the configured Git credential helper or askpass integration.",
      ].compactMap(\.self).joined(separator: " ")
    case (.authenticationRequired, _):
      "Check the configured Git credential helper or askpass integration."
    case (.needsUserAction, "git_remote_pull_needs_user_action"):
      "Complete or abort the current merge or rebase in Git."
    case (.needsUserAction, "git_remote_refresh_reconciliation_failed"):
      "The remote operation finished, but ibùdó could not refresh the repository afterwards."
    case (.needsUserAction, _):
      "Inspect the Git operation state before taking another action."
    case (.unresolved, _):
      "Fetch from the remote to see whether it went through."
    default:
      nil
    }
  }
}

/// Tells the user how a remote operation is going and how it ended.
@MainActor
public protocol GitRemoteSyncNotifying {
  func began(
    _ title: String, action: GitRemoteSyncAction, repositoryID: GitRepositoryID,
    operationID: GitOperationID, paneID: PaneContentID)
  /// The operation ended with nothing worth announcing.
  func dropped(operationID: GitOperationID)
  func notify(
    _ notice: GitRemoteSyncNotice, action: GitRemoteSyncAction, repositoryID: GitRepositoryID,
    operationID: GitOperationID
  ) async
}
