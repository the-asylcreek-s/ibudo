import IbudoCommands
import IbudoCore

extension BonsplitWorkspaceTabSurface {
  public func requestSplitRightFromVisibleControl(paneContentID: PaneContentID)
    -> ActionDispatchResult
  {
    dispatch(action: "pane.split_right", paneContentID: paneContentID)
  }

  public func requestSplitDownFromVisibleControl(paneContentID: PaneContentID)
    -> ActionDispatchResult
  {
    dispatch(action: "pane.split_down", paneContentID: paneContentID)
  }

  public func requestFocusFromBonsplitTabClick(paneContentID: PaneContentID) -> ActionDispatchResult
  {
    dispatch(action: "pane.focus", paneContentID: paneContentID)
  }

  public func requestCloseFromBonsplitTabChrome(paneContentID: PaneContentID)
    -> ActionDispatchResult
  {
    dispatch(action: "pane.close", paneContentID: paneContentID)
  }

  public func requestToggleMaximizeFromBonsplitChrome(paneContentID: PaneContentID)
    -> ActionDispatchResult
  {
    dispatch(action: "pane.toggle_maximize", paneContentID: paneContentID)
  }

  func installActionMediatedBonsplitRequests() {
    controller.onTabSelectRequest = { [weak self] tabID, _ in
      guard let self, let paneContentID = self.tabIDMap[tabID] else {
        return false
      }
      _ = self.requestFocusFromBonsplitTabClick(paneContentID: paneContentID)
      return false
    }
    controller.onTabCloseRequest = { [weak self] tabID, _ in
      guard let self, let paneContentID = self.tabIDMap[tabID] else {
        return false
      }
      _ = self.requestCloseFromBonsplitTabChrome(paneContentID: paneContentID)
      return false
    }
    controller.onPaneFocusRequest = { [weak self] paneID in
      guard let self, let paneContentID = self.selectedPaneContentID(for: paneID) else {
        return false
      }
      _ = self.requestFocusFromBonsplitTabClick(paneContentID: paneContentID)
      return false
    }
    controller.onPaneZoomRequest = { [weak self] paneID in
      guard let self, let paneContentID = self.selectedPaneContentID(for: paneID) else {
        return false
      }
      _ = self.requestToggleMaximizeFromBonsplitChrome(paneContentID: paneContentID)
      return false
    }
  }

  func dispatch(action: ActionID, paneContentID: PaneContentID) -> ActionDispatchResult {
    dispatchAction(
      ActionRequest(
        id: action,
        payload: [
          "workspace_tab_id": .string(workspaceTabID.rawValue),
          "pane_id": .string(paneContentID.rawValue),
        ]
      )
    )
  }
}
