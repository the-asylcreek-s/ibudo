import Bonsplit
import Foundation

extension BonsplitWorkspaceTabSurface {
  public func splitTabBar(
    _ controller: BonsplitController,
    didChangeGeometry snapshot: LayoutSnapshot
  ) {
    guard !isApplyingProgrammaticSplit, !isApplyingProgrammaticClose else {
      return
    }
    if let suppressionDeadline = suppressProgrammaticSplitGeometryUntil {
      guard Date() >= suppressionDeadline else {
        return
      }
      suppressProgrammaticSplitGeometryUntil = nil
    }
    _ = reconcile()
  }

  public func splitTabBar(_ controller: BonsplitController, didFocusPane pane: PaneID) {
    guard !isApplyingProgrammaticSplit, !isApplyingProgrammaticClose, !isApplyingProgrammaticFocus
    else {
      return
    }
    focusPaneContent(for: pane)
    _ = reconcile()
  }

  public func splitTabBar(_ controller: BonsplitController, shouldClosePane pane: PaneID) -> Bool {
    guard !isApplyingProgrammaticSplit else {
      return true
    }
    guard let paneContentID = selectedPaneContentID(for: pane) else {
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

    return closePaneContentThroughStore(paneContentID)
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
