import IbudoCommands
import IbudoCore

extension GitHubWorkflowCoordinator {
  /// Why `validatedAuthority` refused. Only a target that no longer matches the live projection is
  /// stale; a pull request that is closed, merged or lost its head repository says so.
  func authorityRefusal(for actionID: ActionID, target: Target) -> ActionUnavailable {
    guard let captured = target.pullRequest,
      let repository = focusedRepoStore.model(for: target.workspaceTabID)?.gitHubProjection
        .repository,
      let live = Self.projectedPullRequest(target: target, repository: repository),
      live == captured
    else { return Self.staleAuthorityReason() }
    return Self.pullRequestRefusal(
      for: actionID, pullRequest: live,
      forwardedWithoutLocalHead: usesForwardedOwner(target.localRepositoryID)
        && target.localHeadObjectID == nil)
      ?? Self.staleAuthorityReason()
  }

  /// Mirrors the pull request checks in `validatedAuthority`, in the same order.
  static func pullRequestRefusal(
    for actionID: ActionID, pullRequest: GitHubPullRequestSummary,
    forwardedWithoutLocalHead: Bool
  ) -> ActionUnavailable? {
    if actionID == "github.open_pull_request" || actionID == "github.copy_pull_request_url" {
      return nil
    }
    switch pullRequest.state {
    case .closed: return refusal("Pull request is closed.", "github_pull_request_closed")
    case .merged: return refusal("Pull request is merged.", "github_pull_request_merged")
    case .open: break
    }
    if forwardedWithoutLocalHead, actionID == "github.checkout_pull_request" {
      return refusal("The remote repository has no commits yet.", "github_remote_unborn_head")
    }
    if pullRequest.headRepositoryID == nil,
      actionID == "github.checkout_pull_request"
        || actionID == "github.open_merge_pull_request_modal"
        || actionID == "github.merge_pull_request"
    {
      return refusal("The head repository was deleted.", "github_head_repository_deleted")
    }
    return nil
  }

  private static func refusal(_ reason: String, _ code: String) -> ActionUnavailable {
    ActionUnavailable(reason: reason, diagnosticCode: code)
  }
}
