import Bonsplit
import Foundation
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
}
