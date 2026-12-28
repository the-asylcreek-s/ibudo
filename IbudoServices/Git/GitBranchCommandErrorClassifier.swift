import IbudoCore

enum GitBranchCommandErrorClassifier {
  static func error(
    _ result: GitCommandResult,
    intent: GitBranchMutationIntent,
    arguments: [String],
    repoRoot: String
  ) -> GitContractError {
    if result.outcomeUncertain {
      return GitErrorClassifier.uncertainOutcome(repoRoot: repoRoot, family: .branch)
    }
    let stderr = result.stderrPreview.lowercased()
    let reason = result.stderrPreview.trimmingCharacters(in: .whitespacesAndNewlines)
    func gitReason(or fallback: String) -> String {
      reason.isEmpty ? fallback : GitDiagnosticText.domainMessage(reason)
    }
    let classification: (GitErrorCode, String, String)
    if result.cancelled {
      classification = (.cancelled, "git_branch_cancelled", "Branch mutation was cancelled.")
    } else if result.timedOut {
      classification = (.timeout, "git_branch_timeout", "Branch mutation timed out.")
    } else if result.exitCode == 127 {
      classification = (.gitUnavailable, "git_unavailable", "Local Git is unavailable.")
    } else if stderr.contains("would be overwritten by checkout")
      || stderr.contains("would be overwritten by switch")
    {
      classification = (
        .commandFailed,
        "git_branch_switch_dirty",
        "Local changes prevent switching to the selected branch."
      )
    } else if case .fastForward = intent, stderr.contains("would be overwritten by merge") {
      classification = (
        .commandFailed,
        "git_branch_fast_forward_dirty",
        "Local changes prevent fast-forwarding the selected branch."
      )
    } else if case .fastForward = intent,
      stderr.contains("non-fast-forward") || stderr.contains("not possible to fast-forward")
    {
      classification = (
        .commandFailed,
        "git_branch_fast_forward_diverged",
        "The selected branch has diverged from its upstream and cannot be fast-forwarded."
      )
    } else if stderr.contains("not fully merged") {
      classification = (
        .commandFailed,
        "git_branch_delete_unmerged",
        "The selected branch is not fully merged."
      )
    } else if stderr.contains("already exists") {
      classification = (
        .commandFailed,
        "git_branch_name_collision",
        "A local branch with the submitted name already exists."
      )
    } else if stderr.contains("cannot lock ref") || stderr.contains("index.lock")
      || stderr.contains("another git process")
    {
      classification = (
        .commandFailed,
        "git_branch_lock",
        "Git could not acquire the repository lock."
      )
    } else if stderr.contains("not a git repository") || stderr.contains("cannot change to") {
      classification = (
        .repoUnavailable,
        "git_branch_repository_unavailable",
        "The selected repository is no longer available."
      )
    } else if case .fastForward = intent {
      classification = (
        .commandFailed,
        "git_branch_fast_forward_failed",
        gitReason(or: "The selected branch could not be fast-forwarded to its upstream.")
      )
    } else if arguments.first == "fetch" {
      classification = (
        .commandFailed,
        "git_branch_upstream_fetch_failed",
        gitReason(or: "Git could not fetch the selected branch's upstream.")
      )
    } else if arguments.first == "merge" {
      classification = (
        .commandFailed,
        "git_branch_fast_forward_failed",
        gitReason(or: "The selected branch could not be fast-forwarded to its upstream.")
      )
    } else {
      classification = (
        .commandFailed,
        "git_branch_\(intent.actionCode)_failed",
        gitReason(or: "Git could not complete the branch mutation.")
      )
    }
    return GitContractError(
      code: classification.0,
      repoRoot: repoRoot,
      operationFamily: .branch,
      diagnosticCode: classification.1,
      retrySuitability: .notRetryable,
      message: classification.2,
      redactedCommandSummary: result.commandSummary
    )
  }
}
