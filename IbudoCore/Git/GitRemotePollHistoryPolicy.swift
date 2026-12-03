/// Remote repositories have no file watcher; they are polled. `git log` on HEAD depends only on
/// HEAD's commit, so a poll re-reads history only until it has been read once, or when a branch
/// read has seen HEAD move since. Manual and context refreshes do not go through this policy.
public struct GitRemotePollHistoryPolicy: Sendable, Equatable {
  private var hasReadHistory = false
  private var historyHead: GitObjectID?
  private var polledHead: GitObjectID??

  public init() {}

  /// Records what a completed refresh read successfully.
  public mutating func record(successfulSlices: Set<GitRepositoryRefreshSlice>, snapshot: GitRepositorySnapshot) {
    if successfulSlices.contains(.branch) {
      polledHead = .some(snapshot.branch.latestCommit?.objectID)
    }
    if successfulSlices.contains(.history) {
      hasReadHistory = true
      historyHead = snapshot.recentHistory.first?.objectID
    }
  }

  public func pollSlices(presented: Set<GitRepositoryRefreshSlice>) -> Set<GitRepositoryRefreshSlice> {
    guard presented.contains(.history), hasReadHistory else { return presented }
    guard let polledHead, polledHead != historyHead else { return presented.subtracting([.history]) }
    return presented
  }
}
