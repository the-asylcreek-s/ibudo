import IbudoCore

struct GitSidebarRevertSelection {
  let context: GitFocusedRepoContext
  let files: [GitChangedFile]
  let isAll: Bool

  var title: String {
    isAll ? "Revert changes in \(files.count) files?" : "Revert changes in \(files.first?.path ?? "this file")?"
  }

  var message: String {
    "Discard unstaged changes in \(context.repoRoot)? Staged changes will be kept. Untracked files will be deleted. This cannot be undone."
  }
}
