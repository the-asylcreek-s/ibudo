import AppKit
import Bonsplit
import IbudoCommands
import IbudoCore

extension BonsplitWorkspaceTabSurface {
  public func splitTabBar(
    _ controller: BonsplitController,
    didChangeGeometry snapshot: LayoutSnapshot
  ) {
    guard !isApplyingProgrammaticSplit, !isApplyingProgrammaticClose else {
      return
    }
    if let suppressionDeadline = suppressProgrammaticSplitGeometryUntil {
      guard programmaticSplitSuppressionNow() >= suppressionDeadline else {
        return
      }
      suppressProgrammaticSplitGeometryUntil = nil
    }
    if let installedGeometryRoot {
      guard currentLayoutSnapshot().root != installedGeometryRoot else { return }
      self.installedGeometryRoot = nil
    }
    _ = reconcile()
  }

  public func splitTabBar(_ controller: BonsplitController, didFocusPane pane: PaneID) {
    guard !isApplyingProgrammaticSplit, !isApplyingProgrammaticClose, !isApplyingProgrammaticFocus
    else {
      return
    }
    guard let paneContentID = selectedPaneContentID(for: pane) else {
      recordIgnoredFocusCallback(nil, paneIDMap[pane])
      return
    }
    let result = dispatchAction(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string(workspaceTabID.rawValue),
          "pane_id": .string(paneContentID.rawValue),
        ]
      ),
      .none
    )
    if case .succeeded = result {
      _ = reconcile()
    }
  }

  public func splitTabBar(_ controller: BonsplitController, shouldClosePane pane: PaneID) -> Bool {
    guard !isApplyingProgrammaticSplit, !isApplyingProgrammaticClose else {
      return true
    }
    guard let paneContentID = selectedPaneContentID(for: pane) else {
      return false
    }

    guard managedSSHCloseState?.coveredPaneIDs.contains(paneContentID) != true else { return false }
    if requiresAcknowledgedClose(paneContentID) {
      _ = requestCloseFromBonsplitTabChrome(paneContentID: paneContentID)
      return false
    }
    return closePaneContentThroughStore(paneContentID)
  }

  public func splitTabBar(
    _ controller: BonsplitController,
    shouldCloseTab tab: Bonsplit.Tab,
    inPane pane: PaneID
  ) -> Bool {
    guard !isApplyingProgrammaticSplit else {
      return true
    }
    guard !isApplyingProgrammaticClose else {
      return true
    }
    guard let paneContentID = tabIDMap[tab.id] else {
      return false
    }

    guard managedSSHCloseState?.coveredPaneIDs.contains(paneContentID) != true else { return false }
    if requiresAcknowledgedClose(paneContentID) {
      _ = requestCloseFromBonsplitTabChrome(paneContentID: paneContentID)
      return false
    }
    return closePaneContentThroughStore(paneContentID)
  }

  private func requiresAcknowledgedClose(_ paneID: PaneContentID) -> Bool {
    guard let context = contentByID[paneID]?.sshTerminalContext else { return false }
    return context.serverResource != nil || context.pendingServerConnection != nil
  }

  public func splitTabBar(
    _ controller: BonsplitController, didCloseTab tabId: TabID, fromPane pane: PaneID
  ) {
    tabIDMap[tabId] = nil
    if controller.selectedTab(inPane: pane) == nil {
      paneIDMap[pane] = nil
    }
  }

  public func splitTabBar(_ controller: BonsplitController, didClosePane paneId: PaneID) {
    paneIDMap[paneId] = nil
  }

  public func splitTabBar(
    _ controller: BonsplitController,
    didRequestTabContextAction action: TabContextAction,
    for tab: Bonsplit.Tab,
    inPane pane: PaneID
  ) {
    guard let paneContentID = tabIDMap[tab.id] else { return }
    switch action {
    case .copyID:
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(paneReference(for: paneContentID), forType: .string)
    case .rename:
      guard
        let title = AppShellTitleRenamePrompt.title(
          for: "Pane", currentTitle: contentByID[paneContentID]?.effectiveTitle ?? "")
      else { return }
      _ = dispatchAction(
        ActionRequest(
          id: "pane.rename",
          payload: [
            "workspace_tab_id": .string(workspaceTabID.rawValue),
            "pane_id": .string(paneContentID.rawValue),
            "title": .string(title),
          ]),
        .none)
    case .clearName: _ = dispatch(action: "pane.clear_title", paneContentID: paneContentID)
    case .moveToLeftPane: _ = dispatch(action: "pane.move_left", paneContentID: paneContentID)
    case .moveToRightPane: _ = dispatch(action: "pane.move_right", paneContentID: paneContentID)
    case .toggleZoom:
      _ = requestToggleMaximizeFromBonsplitChrome(paneContentID: paneContentID)
    default: return
    }
  }

  /// `<installationID>/pane:<uuid>` names the owning server, so the ID still resolves
  /// when an agent on another Mac, or a viewer of a forwarded workspace, uses it.
  func paneReference(for paneContentID: PaneContentID) -> String {
    let handle = "pane:\(paneContentID.rawValue)"
    guard let serverID = paneOwnerServerID(), !serverID.isEmpty else { return handle }
    return "\(serverID)/\(handle)"
  }
}
