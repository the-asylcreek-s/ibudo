import IbudoAppShell
import IbudoCore
import Observation

/// What the Git panel remembers for each tab. Another Mac's workspace keeps one across the Git
/// runtimes it starts and ends, so models write here directly and never copy it.
@MainActor
final class GitPanelMemory {
  private(set) var tabs: [WorkspaceTabID: GitPanelTabMemory] = [:]
  let sidebarDiffs = GitSidebarDiffMemory()

  func tab(_ tabID: WorkspaceTabID) -> GitPanelTabMemory {
    if let memory = tabs[tabID] { return memory }
    let memory = GitPanelTabMemory()
    tabs[tabID] = memory
    return memory
  }

  func forgetTabs(except liveTabIDs: Set<WorkspaceTabID>) {
    tabs = tabs.filter { liveTabIDs.contains($0.key) }
    sidebarDiffs.forgetTabs(except: liveTabIDs)
  }
}

@MainActor
@Observable
final class GitPanelTabMemory {
  /// Observed: a commit can finish on a closed model while another one shows its message.
  var commitDrafts: [GitRepositoryID: String] = [:]
  @ObservationIgnored var selectedTabs: [GitRepositoryID: GitFocusedRepoPanelTab] = [:]
  @ObservationIgnored var selectedPaths: [GitRepositoryID: String] = [:]
  /// No entry until the user opens or closes a row.
  @ObservationIgnored var expandedNodeIDs: [GitRepositoryID: Set<String>] = [:]
  @ObservationIgnored var scrollAnchors: [GitRepositoryID: String] = [:]
  /// See `GitFocusedRepoRuntimeStore.sidebarDiffScope(for:)`.
  @ObservationIgnored var diffScope: (repositoryID: GitRepositoryID, source: CapturedDiffSource)?
}
