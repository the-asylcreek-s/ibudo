import IbudoCore

public enum GitHubPullRequestMergePolicy {
  public static func authorize(
    detail: GitHubPullRequestDetail, authority: GitHubPullRequestMergeAuthority,
    selectedMethod: GitHubMergeMethod?, consequence: GitHubMergeConsequence
  ) -> GitHubMergeAuthorizationBinding? {
    let summary = detail.summary
    guard summary.id.repositoryID == authority.repositoryID,
      summary.id.number == authority.pullRequestNumber,
      summary.baseRefName == authority.baseRefName,
      summary.state == .open, !summary.isDraft
    else { return nil }

    switch authority.mode {
    case .ordinary:
      guard consequence == .immediate, summary.mergeability == .mergeable,
        summary.mergeState == .clean,
        detail.checks.overallStatus == .passing || detail.checks.overallStatus == .noChecks
      else { return nil }
    case .queueRequired:
      guard consequence == .deferred else { return nil }
    }
    return try? GitHubMergeAuthorizationBinding(
      authority: authority, selectedMethod: selectedMethod)
  }
}
