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
    case .closed(let closedPaneContentID, let selectedPaneContentID):
      contentByID[closedPaneContentID] = nil
      tabIDMap = tabIDMap.filter { $0.value != closedPaneContentID }
      if let selectedPaneContentID,
        let focusedPaneID = paneID(for: selectedPaneContentID),
        let focusedTabID = tabID(for: selectedPaneContentID)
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
    guard let sourceSlotID = paneIDMap[sourcePaneID] else {
      return .unavailable("pane_not_found")
    }

    if sourcePaneID == targetPaneID {
      return performReorderInSlot(paneContentID: paneContentID, targetIndex: targetIndex ?? 0)
    }

    guard let sourceIndex = sourceIndex(for: sourceTabID, in: sourcePaneID) else {
      return .unavailable("pane_not_found")
    }

    let acceptedLayoutState = currentLayoutSnapshot()
    guard
      let proposedLayoutState = acceptedLayoutState.movingPaneContent(
        paneContentID,
        from: sourceSlotID,
        to: targetSlotID,
        targetIndex: targetIndex
      )
    else {
      return .unavailable("pane_not_found")
    }

    switch applyProposedMoveLayout(proposedLayoutState) {
    case .rejected:
      return .rejected("pane_operation_rejected")
    case .applied:
      break
    case .tabNotFound:
      return .unavailable("workspace_tab_not_found")
    }

    if !controller.moveTab(sourceTabID, toPane: targetPaneID, atIndex: targetIndex) {
      restoreLayoutState(acceptedLayoutState)
      return .rejected("pane_operation_rejected")
    }

    switch reconcile() {
    case .rejected:
      restoreMoveToSlot(
        acceptedLayoutState,
        movedTabID: sourceTabID,
        sourcePaneID: sourcePaneID,
        sourceIndex: sourceIndex
      )
      return .rejected("pane_operation_rejected")
    case .applied:
      break
    case .tabNotFound:
      restoreMoveToSlot(
        acceptedLayoutState,
        movedTabID: sourceTabID,
        sourcePaneID: sourcePaneID,
        sourceIndex: sourceIndex
      )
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

  private func applyProposedMoveLayout(_ layoutState: WorkspaceTabLayoutState)
    -> ApplyBonsplitLayoutSnapshotResult
  {
    layoutLifecycleRecorder?.recordReconcile(
      tabID: workspaceTabID,
      selectedSlotID: layoutState.selectedSlotID,
      slotCount: layoutState.slotRecords.count
    )
    let result = applySnapshot(layoutState, nil)
    if case .rejected(let reason) = result {
      layoutLifecycleRecorder?.recordValidationFailed(
        tabID: workspaceTabID,
        selectedSlotID: layoutState.selectedSlotID,
        slotCount: layoutState.slotRecords.count,
        reason: reason
      )
    }
    if case .applied = result {
      knownSlotRecordsByID = Dictionary(
        uniqueKeysWithValues: layoutState.slotRecords.map { ($0.id, $0) })
    }
    return result
  }

  private func restoreMoveToSlot(
    _ layoutState: WorkspaceTabLayoutState,
    movedTabID: TabID,
    sourcePaneID: PaneID,
    sourceIndex: Int
  ) {
    let wasApplyingProgrammaticSplit = isApplyingProgrammaticSplit
    isApplyingProgrammaticSplit = true
    defer {
      isApplyingProgrammaticSplit = wasApplyingProgrammaticSplit
    }

    if controller.allPaneIds.contains(sourcePaneID),
      controller.moveTab(movedTabID, toPane: sourcePaneID, atIndex: sourceIndex)
    {
      restoreControllerSelection(to: layoutState)
    } else {
      restoreController(to: layoutState)
    }
    restoreLayoutState(layoutState)
  }

  private func restoreLayoutState(_ layoutState: WorkspaceTabLayoutState) {
    _ = applySnapshot(layoutState, nil)
    knownSlotRecordsByID = Dictionary(
      uniqueKeysWithValues: layoutState.slotRecords.map { ($0.id, $0) })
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

extension WorkspaceTabLayoutState {
  fileprivate func movingPaneContent(
    _ paneContentID: PaneContentID,
    from sourceSlotID: PaneSlotID,
    to targetSlotID: PaneSlotID,
    targetIndex: Int?
  ) -> WorkspaceTabLayoutState? {
    guard sourceSlotID != targetSlotID else {
      return nil
    }

    var state = self
    let now = Date()
    guard
      let sourceIndex = state.slotRecords.firstIndex(where: { $0.id == sourceSlotID }),
      let targetIndexInState = state.slotRecords.firstIndex(where: { $0.id == targetSlotID }),
      state.slotRecords[sourceIndex].contentIDs.contains(paneContentID)
    else {
      return nil
    }

    state.slotRecords[sourceIndex].contentIDs.removeAll { $0 == paneContentID }
    if state.slotRecords[sourceIndex].selectedContentID == paneContentID {
      state.slotRecords[sourceIndex].selectedContentID =
        state.slotRecords[sourceIndex].contentIDs.first
    }
    state.slotRecords[sourceIndex].updatedAt = now

    let insertionIndex =
      targetIndex.map { max(0, min($0, state.slotRecords[targetIndexInState].contentIDs.count)) }
      ?? state.slotRecords[targetIndexInState].contentIDs.count
    state.slotRecords[targetIndexInState].contentIDs.insert(paneContentID, at: insertionIndex)
    state.slotRecords[targetIndexInState].selectedContentID = paneContentID
    state.slotRecords[targetIndexInState].updatedAt = now

    let emptiedSlotIDs = Set(state.slotRecords.filter { $0.contentIDs.isEmpty }.map(\.id))
    if !emptiedSlotIDs.isEmpty {
      state.slotRecords.removeAll { emptiedSlotIDs.contains($0.id) }
      state.root = state.root.removingLeaves(emptiedSlotIDs) ?? state.root
      state.lastGeometrySnapshot?.frames.removeAll { emptiedSlotIDs.contains($0.slotID) }
    }
    state.selectedSlotID = targetSlotID
    return state
  }
}

extension SerializedSplitLayoutNode {
  fileprivate func removingLeaves(_ slotIDs: Set<PaneSlotID>) -> SerializedSplitLayoutNode? {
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
