import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

// The before read is taken at dispatch. An async creation action answers once its pane is in the
// store, so the after read sees it.
@MainActor
enum LocalControlCreationSnapshot {
  case tabs(Set<WorkspaceTabID>)
  case panes(Set<PaneContentID>)

  init?(action: LocalControlNormalizedAction) {
    let target = action.target
    switch action.request.id.rawValue {
    case "workspace_tab.create":
      self = .tabs(Set(target.tabStore.tabs.map(\.id)))
    case "pane.split_right", "pane.split_down":
      guard let tab = target.tabStore.tabs.first(where: { $0.id == target.workspaceTabID }) else {
        return nil
      }
      self = .panes(Set(tab.paneContents.map(\.id)))
    default:
      return nil
    }
  }

  func createdHandles(in target: LocalControlResolvedTarget) -> [String: String] {
    let tab: WorkspaceTabRecord
    let newPanes: [PaneContentRecord]
    switch self {
    case .tabs(let before):
      let added = target.tabStore.tabs.filter { !before.contains($0.id) }
      guard added.count == 1, let createdTab = added.first else { return [:] }
      tab = createdTab
      newPanes = tab.paneContents
    case .panes(let before):
      guard let existing = target.tabStore.tabs.first(where: { $0.id == target.workspaceTabID })
      else { return [:] }
      tab = existing
      newPanes = tab.paneContents.filter { !before.contains($0.id) }
      guard newPanes.count == 1 else { return [:] }
    }
    let paneID = newPanes.count == 1 ? newPanes.first?.id : nil
    var handles = LocalControlTargetResolver.canonicalHandles(
      workspaceID: target.workspaceID, tabID: tab.id, paneID: paneID
    )
    if let paneID,
      let slot = tab.layoutState.slotRecords.first(where: { $0.contentIDs.contains(paneID) })
    {
      handles["slot"] = LocalControlHandle.slot(slot.id.rawValue).rawValue
    }
    return handles
  }
}
