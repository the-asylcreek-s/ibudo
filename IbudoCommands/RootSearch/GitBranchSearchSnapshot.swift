import Foundation
import IbudoCore

/// Query-independent branch metadata. Live action availability is evaluated only on materialization.
public struct GitBranchSearchSnapshot: Sendable {
  public let repositoryID: GitRepositoryID
  public let candidates: [RootSearchRow]
  private let branchesByRowID: [String: GitBranchEntry]
  private let index: GitBranchPolicyIndex
  private let status: GitBranchSnapshot

  public init(
    repositoryID: GitRepositoryID,
    branches: [GitBranchEntry],
    status: GitBranchSnapshot
  ) throws {
    try Task.checkCancellation()
    self.repositoryID = repositoryID
    self.status = status
    index = try GitBranchPolicyIndex(branches: branches)
    let source = GitBranchRootSearchSource(
      repositoryID: repositoryID, branches: nil, status: status)
    var candidates: [RootSearchRow] = []
    var branchesByRowID: [String: GitBranchEntry] = [:]
    candidates.reserveCapacity(branches.count)
    // The current branch leads an empty-query list, as in the Git sidebar picker.
    let currentRef = status.isDetached ? nil : status.currentName.map { "refs/heads/\($0)" }
    let ordered =
      branches.filter { $0.fullRefName == currentRef }
      + branches.filter { $0.fullRefName != currentRef }
    for branch in ordered {
      try Task.checkCancellation()
      let row = source.row(for: branch, resolved: nil, context: ActionContextSnapshot())
      candidates.append(row)
      if branchesByRowID[row.id] == nil { branchesByRowID[row.id] = branch }
    }
    try Task.checkCancellation()
    self.candidates = candidates
    self.branchesByRowID = branchesByRowID
  }

  /// Detachment keeps index and search-text construction off the calling actor.
  public static func prepare(
    repositoryID: GitRepositoryID,
    branches: [GitBranchEntry],
    status: GitBranchSnapshot
  ) async throws -> Self {
    try Task.checkCancellation()
    let worker = Task.detached(priority: Task.currentPriority) {
      try Self(repositoryID: repositoryID, branches: branches, status: status)
    }
    return try await withTaskCancellationHandler {
      let snapshot = try await worker.value
      try Task.checkCancellation()
      return snapshot
    } onCancel: {
      worker.cancel()
    }
  }

  /// Call on the actor owning `availability`; the closure is never used by preparation.
  public func materialize(
    _ candidate: RootSearchRow,
    context: ActionContextSnapshot,
    availability: @escaping @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability
  ) -> RootSearchRow? {
    guard let repo = context.repo, repo.contextGeneration != nil,
      repo.repositoryID == repositoryID,
      candidate.kind == .gitBranch,
      let branch = branchesByRowID[candidate.id]
    else { return nil }
    let source = GitBranchRootSearchSource(
      repositoryID: repositoryID, branches: nil, status: status, availability: availability)
    let policy = GitBranchRowPolicy.policy(
      for: branch, index: index, status: status, repositoryID: repositoryID)
    return source.row(for: branch, resolved: (policy, index), context: context)
      .scored(candidate.score, matchedRanges: candidate.matchedRanges)
      .keepingUsage(of: candidate)
  }
}
