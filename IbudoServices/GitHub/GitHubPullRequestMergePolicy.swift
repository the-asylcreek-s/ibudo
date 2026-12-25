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
      // GitHub calls only a mergeable pull request clean, so an unknown read earlier does not count.
      guard consequence == .immediate, summary.mergeability != .conflicting,
        detail.checks.mergeState == .clean,
        [.passing, .skipping, .noChecks].contains(detail.checks.overallStatus)
      else { return nil }
    case .queueRequired:
      guard consequence == .deferred else { return nil }
    }
    return try? GitHubMergeAuthorizationBinding(
      authority: authority, selectedMethod: selectedMethod)
  }

  /// Why an ordinary merge would be refused. Empty exactly when `authorize` would pass on
  /// these facts; without checks, or their merge state, mergeability is still being checked.
  public static func blockers(
    summary: GitHubPullRequestSummary, checks: GitHubCheckSummary?
  ) -> [GitHubMergeBlocker] {
    let mergeState = checks?.mergeState ?? .unknown
    var blockers: [GitHubMergeBlocker] = []
    if summary.isDraft || mergeState == .draft { blockers.append(.draft) }
    if summary.mergeability == .conflicting || mergeState == .dirty {
      blockers.append(.conflicts)
    } else if mergeState == .unknown {
      blockers.append(.checkingMergeability)
    }
    // A review decision blocks only when GitHub's merge state says something does.
    switch mergeState == .clean ? nil : summary.reviewDecision {
    case .reviewRequired: blockers.append(.reviewRequired)
    case .changesRequested: blockers.append(.changesRequested)
    case .approved, nil: break
    }
    if let checks {
      let counts = checks.counts
      let total =
        counts.pass + counts.fail + counts.pending + counts.skipping + counts.cancelled
        + counts.unknown
      switch checks.overallStatus {
      case .passing, .skipping, .noChecks: break
      case .pending, .unknown:
        blockers.append(.checksRunning(done: total - counts.pending - counts.unknown, total: total))
      case .failing, .cancelled:
        blockers.append(.checksFailing(failed: counts.fail + counts.cancelled, total: total))
      }
    }
    if mergeState == .behind { blockers.append(.behind) }
    if blockers.isEmpty, summary.state != .open || mergeState != .clean {
      blockers.append(.blockedByRules)
    }
    return blockers
  }
}
