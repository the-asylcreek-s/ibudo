import Foundation
import IbudoCore

public struct GitSidebarRevertSelection {
  public let context: GitFocusedRepoContext
  public let files: [GitChangedFile]
  public let isAll: Bool

  public static let refusal =
    "Resolve conflicts before reverting. Folders and nested repositories cannot be reverted here."

  /// The unstaged changes of `path`, or of every file when nil; nil when nothing can be reverted.
  public static func make(context: GitFocusedRepoContext, path: String? = nil)
    -> GitSidebarRevertSelection?
  {
    let files =
      context.snapshot?.workingTree.changedFiles.filter {
        $0.status != .ignored && $0.bucket != .ignored && $0.hasUnstagedChanges
          && (path == nil || $0.path == path)
      } ?? []
    guard !files.isEmpty, files.allSatisfy(\.canDiscardChanges) else { return nil }
    return GitSidebarRevertSelection(context: context, files: files, isAll: path == nil)
  }

  public var prompt: ActionConfirmationPrompt {
    ActionConfirmationPrompt(
      id: UUID().uuidString, title: title, message: message, destructive: true)
  }

  public var title: String {
    isAll ? "Revert changes in \(files.count) files?" : "Revert changes in \(files.first?.path ?? "this file")?"
  }

  public var message: String {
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
