import Foundation
import IbudoCore

struct GitSidebarRevertSelection {
  let context: GitFocusedRepoContext
  let files: [GitChangedFile]
  let isAll: Bool

  var title: String {
    isAll ? "Revert changes in \(files.count) files?" : "Revert changes in \(files.first?.path ?? "this file")?"
  }

  var message: String {
    let untracked = files.filter { $0.status == .untracked }
    var sentences: [String] = []
    if isAll {
      let repoName = URL(fileURLWithPath: context.repoRoot).lastPathComponent
      sentences.append("Discard all unstaged changes in \(repoName)?")
      sentences.append("Staged changes will be kept.")
      if !untracked.isEmpty { sentences.append("All untracked files in the list will be deleted.") }
    } else {
      let target = files.count == 1 ? files[0].path : "\(files.count) files"
      sentences.append("Discard unstaged changes to \(target)?")
      if untracked.count < files.count { sentences.append("Staged changes will be kept.") }
      switch untracked.count {
      case 0: break
      case 1: sentences.append("Untracked file \(untracked[0].path) will be deleted.")
      default: sentences.append("\(untracked.count) untracked files will be deleted.")
      }
    }
    sentences.append("This cannot be undone.")
    return sentences.joined(separator: " ")
  }
}
