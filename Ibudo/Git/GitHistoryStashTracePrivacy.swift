import IbudoCore

enum GitHistoryStashTracePrivacy {
  private static let privateActionIDs: Set<ActionID> = [
    "git.open_commit_diff",
    "git.open_stash_diff",
    "git.create_stash",
    "git.apply_stash",
    "git.pop_stash",
    "git.drop_stash",
  ]

  static func includesRepositoryPath(for actionID: ActionID) -> Bool {
    !privateActionIDs.contains(actionID)
  }
}
