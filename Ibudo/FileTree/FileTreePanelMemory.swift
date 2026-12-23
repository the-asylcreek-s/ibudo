import IbudoCore

/// What the Files panel remembers for each tab. It outlives the tab's model, and another Mac's
/// workspace keeps it across reconnects, so models write here directly and never copy it.
@MainActor
final class FileTreePanelMemory {
  private(set) var tabs: [WorkspaceTabID: FileTreePresentationRetention] = [:]

  func tab(_ tabID: WorkspaceTabID) -> FileTreePresentationRetention {
    if let memory = tabs[tabID] { return memory }
    let memory = FileTreePresentationRetention()
    tabs[tabID] = memory
    return memory
  }

  func forgetTabs(except liveTabIDs: Set<WorkspaceTabID>) {
    tabs = tabs.filter { liveTabIDs.contains($0.key) }
  }
}
