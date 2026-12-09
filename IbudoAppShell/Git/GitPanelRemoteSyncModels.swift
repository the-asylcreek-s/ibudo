import Foundation
import IbudoCore

struct GitPanelRemoteSyncModel: Sendable, Equatable {
  let outcomeTitle: String?
  let outcomeDetail: String?

  init(context: GitFocusedRepoContext, projection: GitPanelRemoteSyncProjection?) {
    let acceptedProjection = projection.flatMap {
      $0.contextGeneration == context.contextGeneration
        && $0.projection.repositoryID == context.repositoryID ? $0.projection : nil
    }
    outcomeTitle = acceptedProjection?.lastInlineOutcome.flatMap(Self.outcomeTitle)
    outcomeDetail = acceptedProjection.flatMap(Self.outcomeDetail)
  }

  private static func outcomeTitle(_ outcome: GitRemoteSyncOutcome) -> String? {
    switch outcome {
    case .succeeded: nil
    case .notApplied: "Remote operation was rejected."
    case .authenticationRequired: "Authentication is required."
    case .needsUserAction: "The operation needs your attention."
    case .cancelled: "Remote operation cancelled."
    case .timedOut: "Remote operation timed out."
    case .stale: "Repository state changed before the operation could continue."
    case .unresolved: "The remote result could not be confirmed."
    }
  }

  private static func outcomeDetail(_ projection: GitRemoteSyncProjection) -> String? {
    switch (projection.lastInlineOutcome, projection.lastInlineDiagnosticCode) {
    case (.notApplied, "git_remote_push_non_fast_forward"):
      "Fetch the remote changes and integrate them into the local branch before pushing again."
    case (.notApplied, "git_remote_push_destination_absent"):
      "Inspect the intended remote branch and upstream, then restore them explicitly outside this action."
    case (.notApplied, "git_remote_push_not_applied"),
      (.notApplied, "git_remote_push_rejected"):
      "Inspect remote protection or hook output before taking another action."
    case (.notApplied, _):
      "Inspect the remote or hook output before taking another action."
    case (.authenticationRequired, _):
      "Check the configured Git credential helper or askpass integration."
    case (.needsUserAction, "git_remote_pull_needs_user_action"):
      "Complete or abort the current merge or rebase in Git."
    case (.needsUserAction, "git_remote_refresh_reconciliation_failed"):
      "The remote outcome was recorded, but refreshed local truth requires attention."
    case (.needsUserAction, _):
      "Inspect the Git operation state before taking another action."
    case (.unresolved, _):
      "Fetch the affected exact remote to establish remote truth."
    default:
      nil
    }
  }
}
