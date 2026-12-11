import Bonsplit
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
    let request = actionRequest(action: "pane.close", paneContentID: paneContentID)
    let result = dispatchAction(request, .none)
    guard case .requiresConfirmation(let prompt) = result,
      confirmAction(prompt, request)
    else {
      return result
    }

    return dispatchAction(
      request,
      .confirmed(prompt.id)
    )
  }

  public func requestToggleMaximizeFromBonsplitChrome(paneContentID: PaneContentID)
    -> ActionDispatchResult
  {
    dispatch(action: "pane.toggle_maximize", paneContentID: paneContentID)
  }

  func installActionMediatedBonsplitRequests() {
    installSSHBadgePopover()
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
    controller.onLocalTabDrop = { [weak self] request in
      guard let self else {
        return true
      }
      return self.handleLocalTabDrop(request)
    }
    controller.onExternalTabDrop = { _ in
      false
    }
  }

  func dispatch(
    action: ActionID,
    paneContentID: PaneContentID,
    confirmation: ActionDispatchConfirmation = .none
  ) -> ActionDispatchResult {
    dispatchAction(actionRequest(action: action, paneContentID: paneContentID), confirmation)
  }

  private func actionRequest(action: ActionID, paneContentID: PaneContentID) -> ActionRequest {
    ActionRequest(
      id: action,
      payload: [
        "workspace_tab_id": .string(workspaceTabID.rawValue),
        "pane_id": .string(paneContentID.rawValue),
      ]
    )
  }

  private func actionRequest(for request: BonsplitController.LocalTabDropRequest) -> ActionRequest?
  {
    guard
      let paneContentID = tabIDMap[request.tabId],
      let sourcePaneID = paneID(for: request.tabId),
      sourcePaneID == request.sourcePaneId,
      let sourceSlotID = paneIDMap[request.sourcePaneId]
    else {
      return nil
    }

    switch request.destination {
    case .insert(let targetPaneID, let targetIndex):
      guard let targetSlotID = paneIDMap[targetPaneID] else {
        return nil
      }
      if sourceSlotID == targetSlotID {
        guard
          let targetIndex,
          let sourceIndex = sourceIndex(for: request.tabId, in: request.sourcePaneId),
          sourceIndex != targetIndex,
          sourceIndex + 1 != targetIndex
        else {
          return nil
        }
        return paneArrangementActionRequest(
          action: "pane.reorder_in_slot",
          paneContentID: paneContentID,
          targetIndex: targetIndex
        )
      }
      return paneArrangementActionRequest(
        action: "pane.move_to_slot",
        paneContentID: paneContentID,
        targetSlotID: targetSlotID,
        targetIndex: targetIndex
      )
    case .split(let targetPaneID, let edge):
      guard let targetSlotID = paneIDMap[targetPaneID] else {
        return nil
      }
      if targetPaneID == request.sourcePaneId,
        controller.tabs(inPane: request.sourcePaneId).count <= 1
      {
        return nil
      }
      return paneArrangementActionRequest(
        action: "pane.split_with_pane",
        paneContentID: paneContentID,
        targetSlotID: targetSlotID,
        edge: edge.rawValue
      )
    }
  }

  private func handleLocalTabDrop(
    _ request: BonsplitController.LocalTabDropRequest
  ) -> Bool {
    guard let actionRequest = actionRequest(for: request) else {
      return true
    }

    switch dispatchAction(actionRequest, .none) {
    case .succeeded:
      return true
    case .unavailable, .failed, .requiresConfirmation:
      return true
    }
  }

  private func paneArrangementActionRequest(
    action: ActionID,
    paneContentID: PaneContentID,
    targetSlotID: PaneSlotID? = nil,
    targetIndex: Int? = nil,
    edge: String? = nil
  ) -> ActionRequest {
    var payload: [String: ActionPayload] = [
      "workspace_tab_id": .string(workspaceTabID.rawValue),
      "pane_id": .string(paneContentID.rawValue),
    ]
    if let targetSlotID {
      payload["target_slot_id"] = .string(targetSlotID.rawValue)
    }
    if let targetIndex {
      payload["target_index"] = .number(Double(targetIndex))
    }
    if let edge {
      payload["edge"] = .string(edge)
    }
    return ActionRequest(id: action, payload: payload)
  }
}
