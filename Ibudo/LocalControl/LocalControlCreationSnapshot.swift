import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

// Creation actions answer after their rows reach the store. The receipt names the created pane
// and, for a new tab, its tab, even when other callers add rows during dispatch.
@MainActor
enum LocalControlCreationSnapshot {
  case tab
  case pane

  init?(action: LocalControlNormalizedAction) {
    switch action.request.id.rawValue {
    case "workspace_tab.create":
      self = .tab
    case "pane.split_right", "pane.split_down", "terminal.new_pane":
      self = .pane
    default:
      return nil
    }
  }

  func createdHandles(
    in target: LocalControlResolvedTarget, result: ActionDispatchResult
  ) -> [String: String] {
    guard case .succeeded(let receipt) = result,
      case .string(let createdPane)? = receipt.details["pane_id"]
    else { return [:] }
    let tabID: WorkspaceTabID
    switch self {
    case .tab:
      guard case .string(let createdTab)? = receipt.details["workspace_tab_id"] else { return [:] }
      tabID = WorkspaceTabID(createdTab)
    case .pane:
      tabID = target.workspaceTabID
    }
    let paneID = PaneContentID(createdPane)
    guard let tab = target.tabStore.tabs.first(where: { $0.id == tabID }),
      tab.paneContents.contains(where: { $0.id == paneID })
    else { return [:] }
    var handles = LocalControlTargetResolver.canonicalHandles(
      workspaceID: target.workspaceID, tabID: tabID, paneID: paneID
    )
    if let slot = tab.layoutState.slotRecords.first(where: { $0.contentIDs.contains(paneID) }) {
      handles["slot"] = LocalControlHandle.slot(slot.id.rawValue).rawValue
    }
    return handles
  }
}
