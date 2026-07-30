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
  ]

  static func includesRepositoryPath(for actionID: ActionID) -> Bool {
    !privateActionIDs.contains(actionID)
  }
}
