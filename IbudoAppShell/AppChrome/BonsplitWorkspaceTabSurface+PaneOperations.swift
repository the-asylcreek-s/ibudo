import Bonsplit
import IbudoCore
import IbudoPaneRuntime

extension BonsplitWorkspaceTabSurface {
  public func splitRight(from paneID: PaneID) {
    _ = split(from: paneID, edge: .right)
  }

  public func splitDown(from paneID: PaneID) {
    _ = split(from: paneID, edge: .down)
  }

  public func performSplitRight(targetPaneContentID: PaneContentID) -> PaneSurfaceOperationResult {
    guard let paneID = paneID(for: targetPaneContentID) else {
      return .unavailable("pane_not_found")
    }
    return split(from: paneID, sourcePaneContentID: targetPaneContentID, edge: .right)
  }

  public func performSplitDown(targetPaneContentID: PaneContentID) -> PaneSurfaceOperationResult {
    guard let paneID = paneID(for: targetPaneContentID) else {
      return .unavailable("pane_not_found")
    }
    return split(from: paneID, sourcePaneContentID: targetPaneContentID, edge: .down)
  }

  public func performClose(paneContentID: PaneContentID) -> PaneSurfaceOperationResult {
    guard let closingTabID = tabID(for: paneContentID) else {
      return .unavailable("pane_not_found")
    }
    switch preflightClose(paneContentID: paneContentID) {
    case .succeeded:
      break
    case .unavailable(let code):
      return .unavailable(code)
    case .rejected(let code):
      return .rejected(code)
    }

    isApplyingProgrammaticClose = true
    defer {
      isApplyingProgrammaticClose = false
    }
    if !controller.closeTab(closingTabID) {
      return .rejected("pane_operation_rejected")
    }

    switch closePaneContent(paneContentID) {
    case .closed(let closedPaneContentID, let focusedPaneContentID):
      contentByID[closedPaneContentID] = nil
      tabIDMap = tabIDMap.filter { $0.value != closedPaneContentID }
      if let focusedPaneContentID,
        let focusedPaneID = paneID(for: focusedPaneContentID),
        let focusedTabID = tabID(for: focusedPaneContentID)
      {
        if controller.selectedTab(inPane: focusedPaneID)?.id != focusedTabID {
          controller.selectTab(focusedTabID)
        }
        controller.focusPane(focusedPaneID)
      }
      switch reconcile() {
      case .applied:
        return .succeeded
      case .rejected:
        return .rejected("pane_operation_rejected")
      case .tabNotFound:
        return .unavailable("workspace_tab_not_found")
      }
    case .lastPaneRejected:
      return .unavailable("last_pane_rejected")
    case .paneNotFound:
      return .unavailable("pane_not_found")
    case .tabNotFound:
      return .unavailable("workspace_tab_not_found")
    }
  }

  public func performFocus(paneContentID: PaneContentID) -> PaneSurfaceOperationResult {
    guard let tabID = tabID(for: paneContentID), let paneID = paneID(for: paneContentID) else {
      return .unavailable("pane_not_found")
    }

    let selectedTabID = controller.selectedTab(inPane: paneID)?.id
    if selectedTabID != tabID {
      controller.selectTab(tabID)
    }
    isApplyingProgrammaticFocus = true
    controller.focusPane(paneID)
    isApplyingProgrammaticFocus = false
    switch focusPaneContent(paneContentID) {
    case .focused, .unchanged:
      let reconcileResult = reconcile()
      switch reconcileResult {
      case .rejected:
        return .rejected("pane_operation_rejected")
      case .applied:
        return .succeeded
      case .tabNotFound:
        return .unavailable("workspace_tab_not_found")
      }
    case .notFound:
      return .unavailable("pane_not_found")
    case .tabNotFound:
      return .unavailable("workspace_tab_not_found")
    default:
      return .succeeded
    }
  }

  public func performFocusAdjacent(
    direction: NavigationDirection,
    from paneContentID: PaneContentID
  ) -> PaneSurfaceOperationResult {
    guard let sourcePaneID = paneID(for: paneContentID) else {
      return .unavailable("pane_not_found")
    }
    guard let targetPaneID = controller.adjacentPane(to: sourcePaneID, direction: direction) else {
      return .unavailable("pane_adjacent_target_missing")
    }

    let focusedPaneContentID = selectedPaneContentID(for: targetPaneID)
    guard let targetContentID = focusedPaneContentID else {
      return .unavailable("pane_not_found")
    }
    isApplyingProgrammaticFocus = true
    controller.focusPane(targetPaneID)
    isApplyingProgrammaticFocus = false
    switch focusPaneContent(targetContentID) {
    case .focused, .unchanged:
      switch reconcile() {
      case .rejected:
        return .rejected("pane_operation_rejected")
      case .applied:
        return .succeeded
      case .tabNotFound:
        return .unavailable("workspace_tab_not_found")
      }
    default:
      return .unavailable("pane_not_found")
    }
  }

  public func hasAdjacentPane(direction: NavigationDirection, from paneContentID: PaneContentID)
    -> Bool
  {
    guard let sourcePaneID = paneID(for: paneContentID) else {
      return false
    }
    return controller.adjacentPane(to: sourcePaneID, direction: direction) != nil
  }

  public func performMove(direction: NavigationDirection, paneContentID: PaneContentID)
    -> PaneSurfaceOperationResult
  {
    guard let sourcePaneID = paneID(for: paneContentID),
      let sourceTabID = tabID(for: paneContentID)
    else {
      return .unavailable("pane_not_found")
    }
    guard let targetPaneID = controller.adjacentPane(to: sourcePaneID, direction: direction) else {
      return .unavailable("pane_adjacent_target_missing")
    }

    let movedFromIndex = sourceIndex(for: sourceTabID, in: sourcePaneID)
    guard movedFromIndex != nil else {
      return .unavailable("pane_not_found")
    }

    if !controller.moveTab(sourceTabID, toPane: targetPaneID) {
      return .rejected("pane_operation_rejected")
    }

    switch reconcile() {
    case .rejected:
      _ = controller.moveTab(sourceTabID, toPane: sourcePaneID, atIndex: movedFromIndex)
      return .rejected("pane_operation_rejected")
    case .applied:
      break
    case .tabNotFound:
      _ = controller.moveTab(sourceTabID, toPane: sourcePaneID, atIndex: movedFromIndex)
      return .unavailable("workspace_tab_not_found")
    }

    isApplyingProgrammaticFocus = true
    controller.focusPane(targetPaneID)
    isApplyingProgrammaticFocus = false
    let targetPaneContentID = selectedPaneContentID(for: targetPaneID)
    if let targetPaneContentID {
      _ = focusPaneContent(targetPaneContentID)
    }
    return .succeeded
  }

  public func performMoveToSlot(
    paneContentID: PaneContentID,
    targetSlotID: PaneSlotID,
    targetIndex: Int?
  ) -> PaneSurfaceOperationResult {
    guard let sourceTabID = tabID(for: paneContentID), let sourcePaneID = paneID(for: paneContentID)
    else {
      return .unavailable("pane_not_found")
    }
    guard let targetPaneID = paneIDMap.first(where: { $0.value == targetSlotID })?.key else {
      return .unavailable("pane_not_found")
    }

    if sourcePaneID == targetPaneID {
      return performReorderInSlot(paneContentID: paneContentID, targetIndex: targetIndex ?? 0)
    }

    let sourceIndex = sourceIndex(for: sourceTabID, in: sourcePaneID)
    guard let sourceIndex else {
      return .unavailable("pane_not_found")
    }

    if !controller.moveTab(sourceTabID, toPane: targetPaneID, atIndex: targetIndex) {
      return .rejected("pane_operation_rejected")
    }

    switch reconcile() {
    case .rejected:
      _ = controller.moveTab(sourceTabID, toPane: sourcePaneID, atIndex: sourceIndex)
      return .rejected("pane_operation_rejected")
    case .applied:
      break
    case .tabNotFound:
      _ = controller.moveTab(sourceTabID, toPane: sourcePaneID, atIndex: sourceIndex)
      return .unavailable("workspace_tab_not_found")
    }

    let targetContentID = selectedPaneContentID(for: targetPaneID)
    if let targetContentID {
      _ = focusPaneContent(targetContentID)
      isApplyingProgrammaticFocus = true
      controller.focusPane(targetPaneID)
      isApplyingProgrammaticFocus = false
    }
    return .succeeded
  }

  public func performReorderInSlot(
    paneContentID: PaneContentID,
    targetIndex: Int
  ) -> PaneSurfaceOperationResult {
    guard let tabID = tabID(for: paneContentID), let paneID = paneID(for: paneContentID) else {
      return .unavailable("pane_not_found")
    }

    guard let sourceIndex = sourceIndex(for: tabID, in: paneID) else {
      return .unavailable("pane_not_found")
    }
    let destinationIndex = max(0, min(targetIndex, controller.tabs(inPane: paneID).count))
    if sourceIndex == destinationIndex || sourceIndex + 1 == destinationIndex {
      return .succeeded
    }

    if !controller.reorderTab(tabID, toIndex: destinationIndex) {
      return .rejected("pane_operation_rejected")
    }

    switch reconcile() {
    case .rejected:
      _ = controller.reorderTab(tabID, toIndex: sourceIndex)
      return .rejected("pane_operation_rejected")
    case .applied:
      break
    case .tabNotFound:
      _ = controller.reorderTab(tabID, toIndex: sourceIndex)
      return .unavailable("workspace_tab_not_found")
    }

    return .succeeded
  }

  public func performSplitWithPane(
    paneContentID: PaneContentID,
    targetSlotID: PaneSlotID,
    edge: PaneSplitDropEdge
  ) -> PaneSurfaceOperationResult {
    guard let sourceTabID = tabID(for: paneContentID), paneID(for: paneContentID) != nil else {
      return .unavailable("pane_not_found")
    }
    guard let targetPaneID = paneIDMap.first(where: { $0.value == targetSlotID })?.key else {
      return .unavailable("pane_not_found")
    }

    let acceptedLayoutState = currentLayoutSnapshot()
    let reservation = reservePane(nil)
    let newSlotID = reservation.slotID
    let targetOrientation: SplitOrientation = edge.splitEdge == .right ? .horizontal : .vertical
    isApplyingProgrammaticSplit = true
    defer { isApplyingProgrammaticSplit = false }

    guard
      let createdPaneID = controller.splitPane(
        targetPaneID,
        orientation: targetOrientation,
        movingTab: sourceTabID,
        insertFirst: edge.insertsFirst
      )
    else {
      return .rejected("pane_operation_rejected")
    }

    paneIDMap[createdPaneID] = newSlotID

    switch reconcile() {
    case .rejected:
      restoreController(to: acceptedLayoutState)
      return .rejected("pane_operation_rejected")
    case .applied:
      break
    case .tabNotFound:
      restoreController(to: acceptedLayoutState)
      return .unavailable("workspace_tab_not_found")
    }

    return .succeeded
  }

  public func performToggleMaximize(paneContentID: PaneContentID) -> PaneSurfaceOperationResult {
    if controller.allPaneIds.count <= 1 {
      return .unavailable("single_pane_zoom_unavailable")
    }
    guard let paneID = paneID(for: paneContentID) else {
      return .unavailable("pane_not_found")
    }

    if !controller.togglePaneZoom(inPane: paneID) {
      return .rejected("pane_operation_rejected")
    }
    switch reconcile() {
    case .rejected:
      _ = controller.clearPaneZoom()
      return .rejected("pane_operation_rejected")
    case .applied:
      break
    case .tabNotFound:
      _ = controller.clearPaneZoom()
      return .unavailable("workspace_tab_not_found")
    }
    return .succeeded
  }
}
