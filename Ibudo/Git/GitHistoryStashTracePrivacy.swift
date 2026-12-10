import IbudoCore

enum GitHistoryStashTracePrivacy {
  private static let privateActionIDs: Set<ActionID> = [
    "git.open_commit_diff",
    "git.open_stash_diff",
    "git.create_stash",
    "git.apply_stash",
    "git.pop_stash",
    "git.drop_stash",
    "git.create_branch",
    "git.open_rename_current_branch_modal",
    "git.rename_current_branch",
    "git.open_checkout_remote_branch_modal",
    "git.checkout_remote_branch",
    "git.switch_branch",
    "git.delete_branch",
    "git.fast_forward_branch",
    "git.set_upstream",
    "git.unset_upstream",
    "git.delete_remote_branch",
    "git.copy_remote_url",
    "git.fetch",
    "git.fetch_prune",
    "git.fetch_all",
    "git.pull",
    "git.pull_merge",
    "git.pull_rebase",
    "git.push",
    "git.publish",
    "github.refresh_pull_requests",
    "github.select_pull_request_list",
    "github.open_create_pull_request_modal",
    "github.create_pull_request",
    "github.open_pull_request",
    "github.checkout_pull_request",
    "github.close_pull_request",
    "github.open_merge_pull_request_modal",
    "github.merge_pull_request",
  ]

  static func includesRepositoryPath(for actionID: ActionID) -> Bool {
    !privateActionIDs.contains(actionID)
  }
}
