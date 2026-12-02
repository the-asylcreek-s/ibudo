import Foundation
import IbudoCore

/// The diff scope menu shared by the git sidebar and the changes pane header:
/// Uncommitted and Branch radio items and a Commits submenu. Each scope is one top-level item.
@MainActor
public struct GitDiffScopeMenu {
  public var selection: CapturedDiffSource
  /// Nil when the count is unknown (a commit pane with no working-tree refresh to read).
  public var uncommittedCount: @MainActor () -> Int?
  /// Read when the menu opens, so the list follows history refreshes without re-rendering the toolbar.
  public var commits: @MainActor () -> GitDiffScopeCommits
  /// Files in the selected commit's diff for the button label; nil until its diff has loaded.
  public var capturedFileCount: @MainActor () -> Int? = { nil }
  /// The Branch scope's ref row; set by the surface while Branch is selected.
  public var branch: GitBranchScopeControl?
  public var canSelect: Bool
  public var select: @MainActor (CapturedDiffSource) -> Void

  public init(
    selection: CapturedDiffSource, uncommittedCount: @escaping @MainActor () -> Int?,
    commits: @escaping @MainActor () -> GitDiffScopeCommits,
    canSelect: Bool = true, select: @escaping @MainActor (CapturedDiffSource) -> Void
  ) {
    self.selection = selection
    self.uncommittedCount = uncommittedCount
    self.commits = commits
    self.canSelect = canSelect
    self.select = select
  }

  var title: String {
    GitDiffScope.buttonTitle(for: selection, uncommittedCount: uncommittedCount(), capturedFileCount: capturedFileCount())
  }

  private var uncommittedTitle: String { uncommittedCount().map { "Uncommitted (\($0))" } ?? "Uncommitted" }

  /// Which toolbar actions this scope can ever perform; the rest are hidden.
  var capabilities: GitDiffScopeCapabilities { selection.scopeCapabilities }

  var items: [IbudoMenuItem] {
    let select = select
    return [
      .action(title: uncommittedTitle, isSelected: selection == .uncommitted) {
        select(.uncommitted)
      },
      .action(title: "Branch", isSelected: isBranch) {
        // Re-choosing Branch keeps the refs already picked.
        if case .branch = selection { return }
        select(.branch(GitBranchScopeRefs()))
      },
      .submenu(title: "Commits", items: commitItems),
    ]
  }

  private var isBranch: Bool {
    if case .branch = selection { return true }
    return false
  }

  private var commitItems: [IbudoMenuItem] {
    let select = select
    let commits = commits()
    var items: [IbudoMenuItem] = commits.commits.map { commit in
      .action(
        title: commit.subject, isSelected: selection == .commit(objectID: commit.objectID),
        trailingDetail: commit.relativeTime
      ) { select(.commit(objectID: commit.objectID)) }
    }
    if let status = commits.statusTitle {
      if !items.isEmpty { items.append(.separator) }
      items.append(.label(status))
    }
    return items
  }
}
