import Foundation
import IbudoCore

/// The sidebar's diffs and Viewed marks for the repositories it showed last. They outlive the panel,
/// so closing it or showing something else loses nothing.
@MainActor
public final class GitSidebarDiffMemory {
  static let repositoryLimit = 8
  /// Most recently shown last.
  private var kept: [(identity: GitSidebarDiffPresentationIdentity, diffs: GitSidebarDiffs)] = []

  public init() {}

  func diffs(for context: GitFocusedRepoContext) -> GitSidebarDiffs {
    let identity = GitSidebarDiffPresentationIdentity(context)
    if let last = kept.last, last.identity == identity { return last.diffs }
    let index = kept.firstIndex { $0.identity == identity }
    let diffs = index.map { kept.remove(at: $0).diffs } ?? GitSidebarDiffs()
    kept.append((identity, diffs))
    if kept.count > Self.repositoryLimit { kept.removeFirst() }
    return diffs
  }

  public func forgetTabs(except liveTabIDs: Set<WorkspaceTabID>) {
    kept.removeAll { !liveTabIDs.contains($0.identity.workspaceTabID) }
  }
}

extension GitSidebarDiffState: Equatable {
  nonisolated static func == (lhs: GitSidebarDiffState, rhs: GitSidebarDiffState) -> Bool { lhs === rhs }
}

extension GitSidebarCapturedDiffState: Equatable {
  nonisolated static func == (lhs: GitSidebarCapturedDiffState, rhs: GitSidebarCapturedDiffState) -> Bool {
    lhs === rhs
  }
}

/// What the sidebar shows for one repository in one tab.
@MainActor
final class GitSidebarDiffs {
  let uncommitted = GitSidebarDiffState()
  let captured = GitSidebarCapturedDiffState()
}
