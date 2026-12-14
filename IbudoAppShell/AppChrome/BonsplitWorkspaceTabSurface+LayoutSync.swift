import Bonsplit
import Foundation
import IbudoCore
import IbudoPaneRuntime

extension BonsplitWorkspaceTabSurface {
  public func reconcile() -> ApplyBonsplitLayoutSnapshotResult {
    guard !isRetiredFromLayout else { return .tabNotFound(workspaceTabID) }
    let snapshot = currentLayoutSnapshotKeepingBranchIDsAndRatios()
    layoutLifecycleRecorder?.recordReconcile(
      tabID: workspaceTabID,
      selectedSlotID: snapshot.selectedSlotID,
      slotCount: snapshot.slotRecords.count
    )
    let result = applySnapshot(snapshot)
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

  func tabID(for paneContentID: PaneContentID) -> TabID? {
    if let cache = tabIDsByContentIDCache { return cache[paneContentID] }
    let cache = Dictionary(tabIDMap.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
    tabIDsByContentIDCache = cache
    return cache[paneContentID]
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
    if let cache = paneIDsBySlotIDCache { return cache[targetSlotID] }
    let cache = Dictionary(paneIDMap.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
    paneIDsBySlotIDCache = cache
    return cache[targetSlotID]
  }

  func pruneClosedPaneMappings() {
    let livePaneIDs = Set(controller.allPaneIds)
    paneIDMap = paneIDMap.filter { livePaneIDs.contains($0.key) }
  }
}
