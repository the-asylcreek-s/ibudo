import Bonsplit
import Foundation
import IbudoCore
import IbudoPaneRuntime

extension BonsplitWorkspaceTabSurface {
  public func reconcile() -> ApplyBonsplitLayoutSnapshotResult {
    reconcile(appendingPaneContent: nil)
  }

  func split(
    from paneID: PaneID,
    sourcePaneContentID: PaneContentID? = nil,
    edge: PaneSplitEdge
  ) -> PaneSurfaceOperationResult {
    let reservation = reservePane(sourcePaneContentID ?? selectedPaneContentID(for: paneID))
    let tab = Tab(
      title: Self.tabTitle(for: reservation.paneContent),
      hasCustomTitle: reservation.paneContent.titleOverride != nil,
      icon: Self.tabIconName(for: reservation.paneContent),
      leadingBadge: tabLeadingBadge(for: reservation.paneContent),
      tooltip: tabTooltip(for: reservation.paneContent),
      kind: Self.tabKindName(for: reservation.paneContent)
    )
    let orientation: SplitOrientation = edge == .right ? .horizontal : .vertical

    tabIDMap[tab.id] = reservation.paneContent.id
    contentByID[reservation.paneContent.id] = reservation.paneContent
    let sourceSlotID = paneIDMap[paneID]

    isApplyingProgrammaticSplit = true
    defer { isApplyingProgrammaticSplit = false }

    guard
      let newPaneID = controller.splitPane(
        paneID,
        orientation: orientation,
        withTab: tab
      )
    else {
      tabIDMap[tab.id] = nil
      contentByID[reservation.paneContent.id] = nil
      return .rejected("pane_operation_rejected")
    }

    suppressProgrammaticSplitGeometryUntil =
      programmaticSplitSuppressionNow().addingTimeInterval(0.25)
    paneIDMap[newPaneID] = reservation.slotID
    controller.focusPane(newPaneID)
    settleCreatedSplitDivider(sourceSlotID: sourceSlotID, createdSlotID: reservation.slotID)
    recordSplit(
      edge: edge,
      sourcePaneID: paneID,
      sourceSlotID: sourceSlotID,
      reservation: reservation
    )
    let result = reconcile(appendingPaneContent: reservation.paneContent)
    switch result {
    case .applied:
      focusPaneContent(for: newPaneID)
      return .succeeded
    case .rejected:
      rollbackRejectedSplit(
        newPaneID: newPaneID,
        createdTabID: tab.id,
        createdPaneContentID: reservation.paneContent.id,
        sourcePaneID: paneID
      )
      return .rejected("pane_operation_rejected")
    case .tabNotFound:
      rollbackRejectedSplit(
        newPaneID: newPaneID,
        createdTabID: tab.id,
        createdPaneContentID: reservation.paneContent.id,
        sourcePaneID: paneID
      )
      return .unavailable("workspace_tab_not_found")
    }
  }

  func reconcile(
    appendingPaneContent paneContent: PaneContentRecord?
  ) -> ApplyBonsplitLayoutSnapshotResult {
    guard !isRetiredFromLayout else { return .tabNotFound(workspaceTabID) }
    let snapshot = currentLayoutSnapshot()
    layoutLifecycleRecorder?.recordReconcile(
      tabID: workspaceTabID,
      selectedSlotID: snapshot.selectedSlotID,
      slotCount: snapshot.slotRecords.count
    )
    let result = applySnapshot(snapshot, paneContent)
    if case .rejected(let reason) = result {
      layoutLifecycleRecorder?.recordValidationFailed(
        tabID: workspaceTabID,
        selectedSlotID: snapshot.selectedSlotID,
        slotCount: snapshot.slotRecords.count,
        reason: reason
      )
    }
    if case .applied = result {
      knownSlotRecordsByID = Dictionary(
        uniqueKeysWithValues: snapshot.slotRecords.map { ($0.id, $0) })
      pruneClosedPaneMappings()
      repairVisibleTerminalHostsAfterLayout()
    }
    return result
  }

  func currentLayoutSnapshot() -> WorkspaceTabLayoutState {
    BonsplitLayoutSnapshotConverter.snapshot(
      BonsplitLayoutSnapshotInput(
        tree: controller.treeSnapshot(),
        geometry: controller.layoutSnapshot(),
        controller: controller,
        paneIDMap: paneIDMap,
        tabIDMap: tabIDMap,
        existingSlotRecordsByID: knownSlotRecordsByID
      )
    )
  }

  func focusPaneContent(for bonsplitPaneID: PaneID) {
    guard let paneContentID = selectedPaneContentID(for: bonsplitPaneID) else {
      recordIgnoredFocusCallback(nil, paneIDMap[bonsplitPaneID])
      return
    }

    _ = focusPaneContent(paneContentID)
  }

  func closePaneContentThroughStore(_ paneContentID: PaneContentID) -> Bool {
    switch closePaneContent(paneContentID) {
    case .closed:
      contentByID[paneContentID] = nil
      tabIDMap = tabIDMap.filter { $0.value != paneContentID }
      recordDirectCloseMutation()
      return true
    case .lastPaneRejected, .paneNotFound, .tabNotFound:
      return false
    }
  }

  func selectedPaneContentID(for bonsplitPaneID: PaneID) -> PaneContentID? {
    if let selectedTabID = controller.selectedTab(inPane: bonsplitPaneID)?.id,
      let paneContentID = tabIDMap[selectedTabID]
    {
      return paneContentID
    }

    guard
      let slotID = paneIDMap[bonsplitPaneID],
      let slotRecord = knownSlotRecordsByID[slotID]
    else {
      return nil
    }

    return slotRecord.selectedContentID ?? slotRecord.contentIDs.first
  }

  public func preflightClose(paneContentID: PaneContentID) -> PaneSurfaceOperationResult {
    guard paneID(for: paneContentID) != nil else {
      return .unavailable("pane_not_found")
    }
    switch preflightClosePaneContent(paneContentID) {
    case .closed:
      return .succeeded
    case .lastPaneRejected:
      return .unavailable("last_pane_rejected")
    case .paneNotFound:
      return .unavailable("pane_not_found")
    case .tabNotFound:
      return .unavailable("workspace_tab_not_found")
    }
  }

  func tabID(for paneContentID: PaneContentID) -> TabID? {
    tabIDMap.first { _, value in value == paneContentID }?.key
  }

  func paneID(for paneContentID: PaneContentID) -> PaneID? {
    guard let tabID = tabID(for: paneContentID) else {
      return nil
    }

    return paneID(for: tabID)
  }

  func paneID(for tabID: TabID) -> PaneID? {
    controller.allPaneIds.first(where: { paneID in
      sourceIndex(for: tabID, in: paneID) != nil
    })
  }

  func sourceIndex(for tabID: TabID, in paneID: PaneID) -> Int? {
    controller.tabs(inPane: paneID).firstIndex { $0.id == tabID }
  }

  func sourcePaneID(for targetSlotID: PaneSlotID) -> PaneID? {
    paneIDMap.first(where: { $0.value == targetSlotID })?.key
  }

  func pruneClosedPaneMappings() {
    let livePaneIDs = Set(controller.allPaneIds)
    paneIDMap = paneIDMap.filter { livePaneIDs.contains($0.key) }
  }

  func rollbackRejectedSplit(
    newPaneID: PaneID,
    createdTabID: TabID,
    createdPaneContentID: PaneContentID,
    sourcePaneID: PaneID
  ) {
    _ = controller.closePane(newPaneID)
    paneIDMap[newPaneID] = nil
    tabIDMap[createdTabID] = nil
    contentByID[createdPaneContentID] = nil
    controller.focusPane(sourcePaneID)
    suppressProgrammaticSplitGeometryUntil =
      programmaticSplitSuppressionNow().addingTimeInterval(0.25)
  }
}
