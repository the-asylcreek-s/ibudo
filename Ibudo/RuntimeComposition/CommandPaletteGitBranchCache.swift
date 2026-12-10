import Foundation
import IbudoCommands
import IbudoCore

/// Accepted branch data only. Working-tree refreshes and mutation availability do not rebuild it.
struct CommandPaletteGitBranchInput: Equatable, Sendable {
  let repositoryID: GitRepositoryID
  let branches: [GitBranchEntry]
  let status: GitBranchSnapshot
  let acceptedAt: Date?

  func hasSameCandidates(as other: Self) -> Bool {
    repositoryID == other.repositoryID && branches == other.branches && status == other.status
  }

  /// Whether a search built from `searched` still matches `current`. A refresh that re-accepts the
  /// same branches only moves `acceptedAt`, which no search reads.
  static func searchIsCurrent(_ searched: Self?, _ current: Self?) -> Bool {
    switch (searched, current) {
    case (nil, nil): true
    case (let searched?, let current?): searched.hasSameCandidates(as: current)
    default: false
    }
  }

  @MainActor
  static func capture(runtime: IbudoRuntime?, context: ActionContextSnapshot) -> Self? {
    capture(store: runtime?.gitFocusedRepoRuntimeStore, context: context)
  }

  @MainActor
  static func capture(
    store: GitFocusedRepoRuntimeStore?, context: ActionContextSnapshot
  ) -> Self? {
    guard let model = store?.currentActionModel(context: context),
      let resolved = model.state.resolvedContext,
      let repository = model.repositoryModel,
      repository.repoRoot == resolved.repoRoot,
      repository.branchRefresh.hasSuccessfulValue
    else { return nil }
    return Self(
      repositoryID: resolved.repositoryID,
      branches: repository.currentSnapshot.branches,
      status: repository.currentSnapshot.branch,
      acceptedAt: repository.branchRefresh.freshness.lastKnownGoodUpdatedAt
    )
  }
}

@MainActor
final class CommandPaletteGitBranchCache {
  private var input: CommandPaletteGitBranchInput?
  private var preparation: Task<GitBranchSearchSnapshot, Error>?
  private(set) var preparationCount = 0

  deinit { preparation?.cancel() }

  func snapshot(for input: CommandPaletteGitBranchInput?) async throws -> GitBranchSearchSnapshot? {
    try Task.checkCancellation()
    guard let input else {
      self.input = nil
      preparation?.cancel()
      preparation = nil
      return nil
    }
    if self.input?.hasSameCandidates(as: input) != true || preparation == nil {
      preparation?.cancel()
      self.input = input
      preparationCount += 1
      preparation = Task.detached(priority: Task.currentPriority) {
        try GitBranchSearchSnapshot(
          repositoryID: input.repositoryID, branches: input.branches, status: input.status)
      }
    }
    // A cancelled query must not cancel preparation shared by the next keystroke.
    let snapshot = try await preparation!.value
    try Task.checkCancellation()
    return snapshot
  }

  static func materialize(
    _ sections: [RootSearchSection], snapshot: GitBranchSearchSnapshot?,
    context: ActionContextSnapshot,
    availability: @escaping @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability
  ) -> [RootSearchSection] {
    sections.compactMap { section in
      let rows = section.rows.compactMap { row in
        row.kind == .gitBranch
          ? snapshot?.materialize(row, context: context, availability: availability) : row
      }
      return rows.isEmpty ? nil : RootSearchSection(title: section.title, rows: rows)
    }
  }
}
