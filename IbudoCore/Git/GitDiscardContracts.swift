import Foundation

extension GitChangedFile {
  public var canDiscardChanges: Bool {
    status != .conflicted && stagedState != .conflicted && unstagedState != .conflicted
      && bucket != .conflicted && conflict == nil && status != .ignored && bucket != .ignored
      && RepositoryRelativePath(rawValue: path) != nil
      && (oldPath.map { RepositoryRelativePath(rawValue: $0) != nil } ?? true)
  }

  public var hasUnstagedChanges: Bool {
    unstagedState != .none || status == .untracked || bucket == .untracked || partiallyStaged
  }
}
