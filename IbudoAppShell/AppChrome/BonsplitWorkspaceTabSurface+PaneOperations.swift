import Bonsplit
import Foundation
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

  public func performFocusInSlot(
    index: Int,
    from paneContentID: PaneContentID
  ) -> PaneSurfaceOperationResult {
    switch focusInSlotTarget(index: index, from: paneContentID) {
    case .succeeded(let targetPaneContentID):
      return performFocus(paneContentID: targetPaneContentID)
    case .rejected(let code):
      return .rejected(code)
    case .unavailable(let code):
      return .unavailable(code)
    }
  }

  public func focusInSlotTarget(
    index: Int,
    from paneContentID: PaneContentID
  ) -> PaneSurfaceTargetResult {
    guard let sourcePaneID = paneID(for: paneContentID) else {
      return .unavailable("pane_not_found")
    }

    let visibleTabs = controller.tabs(inPane: sourcePaneID)
    let targetIndex = index - 1
    guard visibleTabs.indices.contains(targetIndex) else {
      return .unavailable("pane_slot_index_not_found")
    }

    guard let targetPaneContentID = tabIDMap[visibleTabs[targetIndex].id] else {
      return .unavailable("pane_tab_not_found")
    }

    return .succeeded(targetPaneContentID)
  }

  public func performFocusAdjacent(
    direction: NavigationDirection,
    from paneContentID: PaneContentID
  ) -> PaneSurfaceOperationResult {
    switch focusAdjacentTarget(direction: direction, from: paneContentID) {
    case .succeeded(let targetContentID):
      return performFocus(paneContentID: targetContentID)
    case .rejected(let code):
      return .rejected(code)
    case .unavailable(let code):
      return .unavailable(code)
    }
  }

  public func focusAdjacentTarget(
    direction: NavigationDirection,
    from paneContentID: PaneContentID
  ) -> PaneSurfaceTargetResult {
    guard let sourcePaneID = paneID(for: paneContentID) else {
      return .unavailable("pane_not_found")
    }
    if let neighbour = neighbourPaneContentIDInSlot(direction: direction, from: paneContentID) {
      return .succeeded(neighbour)
    }
    guard let targetPaneID = controller.adjacentPane(to: sourcePaneID, direction: direction) else {
      return .unavailable("pane_adjacent_target_missing")
    }

    let selectedPaneContentID = selectedPaneContentID(for: targetPaneID)
    guard let targetContentID = selectedPaneContentID else {
      return .unavailable("pane_not_found")
    }
    return .succeeded(targetContentID)
  }

  /// Left and right step through the slot's tab order before crossing into a neighbouring slot.
  private func neighbourPaneContentIDInSlot(
    direction: NavigationDirection,
    from paneContentID: PaneContentID
  ) -> PaneContentID? {
    guard direction == .left || direction == .right,
      let slotPaneID = paneID(for: paneContentID),
      let sourceTabID = tabID(for: paneContentID)
    else {
      return nil
    }
    let tabs = controller.tabs(inPane: slotPaneID)
    guard let sourceIndex = tabs.firstIndex(where: { $0.id == sourceTabID }) else {
      return nil
    }
    let neighbourIndex = direction == .left ? sourceIndex - 1 : sourceIndex + 1
    guard tabs.indices.contains(neighbourIndex) else {
      return nil
    }
    return tabIDMap[tabs[neighbourIndex].id]
  }

  public func performAppendPaneContent(
    _ paneContent: PaneContentRecord, inSplitContaining sourcePaneID: PaneContentID? = nil
  ) -> PaneSurfaceOperationResult {
    let target = sourcePaneID.flatMap { paneID(for: $0) } ?? controller.focusedPaneId
    guard let targetPaneID = target else {
      return .unavailable("pane_not_found")
    }
    guard
      let tabID = controller.createTab(
        title: Self.tabTitle(for: paneContent),
        hasCustomTitle: paneContent.titleOverride != nil,
        icon: Self.tabIconName(for: paneContent),
        leadingBadge: tabLeadingBadge(for: paneContent),
        tooltip: tabTooltip(for: paneContent),
        kind: Self.tabKindName(for: paneContent),
        inPane: targetPaneID
      )
    else {
      return .rejected("pane_operation_rejected")
    }

    tabIDMap[tabID] = paneContent.id
    contentByID[paneContent.id] = paneContent
    isApplyingProgrammaticFocus = true
    controller.selectTab(tabID)
    isApplyingProgrammaticFocus = false

    switch reconcile(appendingPaneContent: paneContent) {
    case .applied:
      _ = focusPaneContent(paneContent.id)
      return .succeeded
    case .rejected:
      rollbackRejectedAppend(tabID: tabID, paneContentID: paneContent.id)
      return .rejected("pane_operation_rejected")
    case .tabNotFound:
      rollbackRejectedAppend(tabID: tabID, paneContentID: paneContent.id)
      return .unavailable("workspace_tab_not_found")
    }
  }

  public func hasAdjacentPane(direction: NavigationDirection, from paneContentID: PaneContentID)
    -> Bool
  {
    if case .succeeded = focusAdjacentTarget(direction: direction, from: paneContentID) {
      return true
    }
    return false
  }

  /// The slot next to this pane's slot in the direction, as this Mac's geometry shows it.
  public func adjacentSlotID(direction: NavigationDirection, from paneContentID: PaneContentID)
    -> PaneSlotID?
  {
    guard let sourcePaneID = paneID(for: paneContentID),
      let targetPaneID = controller.adjacentPane(to: sourcePaneID, direction: direction)
    else {
      return nil
    }
    return paneIDMap[targetPaneID]
  }

  func restoreControllerSelection(to layoutState: WorkspaceTabLayoutState) {
    for slotRecord in layoutState.slotRecords {
      guard
        let selectedContentID = slotRecord.selectedContentID,
        let selectedTabID = tabID(for: selectedContentID),
        let paneID = paneIDMap.first(where: { $0.value == slotRecord.id })?.key,
        sourceIndex(for: selectedTabID, in: paneID) != nil
      else {
        continue
      }
      controller.selectTab(selectedTabID)
    }

    if let selectedSlotID = layoutState.selectedSlotID,
      let selectedPaneID = paneIDMap.first(where: { $0.value == selectedSlotID })?.key
    {
      controller.focusPane(selectedPaneID)
    }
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

  private func rollbackRejectedAppend(tabID: TabID, paneContentID: PaneContentID) {
    let wasApplyingProgrammaticClose = isApplyingProgrammaticClose
    isApplyingProgrammaticClose = true
    defer {
      isApplyingProgrammaticClose = wasApplyingProgrammaticClose
    }

    _ = controller.closeTab(tabID)
    tabIDMap[tabID] = nil
    contentByID[paneContentID] = nil
  }
}

extension SerializedSplitLayoutNode {
  func removingLeaves(_ slotIDs: Set<PaneSlotID>) -> SerializedSplitLayoutNode? {
    switch self {
    case .leaf(let slotID):
      return slotIDs.contains(slotID) ? nil : self
    case .split(let branch):
      let first = branch.first.removingLeaves(slotIDs)
      let second = branch.second.removingLeaves(slotIDs)
      switch (first, second) {
      case (let first?, let second?):
        return .split(
          SerializedSplitLayoutBranch(
            id: branch.id,
            axis: branch.axis,
            ratio: branch.ratio,
            first: first,
            second: second
          ))
      case (let first?, nil):
        return first
      case (nil, let second?):
        return second
      case (nil, nil):
        return nil
      }
    }
  }
}
