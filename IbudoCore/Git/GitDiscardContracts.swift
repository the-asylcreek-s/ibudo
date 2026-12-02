import Foundation

extension GitChangedFile {
  public var canDiscardChanges: Bool {
    status != .conflicted && stagedState != .conflicted && unstagedState != .conflicted
      && bucket != .conflicted && conflict == nil && status != .ignored && bucket != .ignored
      && RepositoryRelativePath(rawValue: path) != nil
      && (oldPath.map { RepositoryRelativePath(rawValue: $0) != nil } ?? true)
  }

  /// Ignored entries (`git status --ignored`) are listed but are never unstaged changes.
  public var hasUnstagedChanges: Bool {
    guard status != .ignored, bucket != .ignored, unstagedState != .ignored else { return false }
    return unstagedState != .none || status == .untracked || bucket == .untracked || partiallyStaged
  }
}
