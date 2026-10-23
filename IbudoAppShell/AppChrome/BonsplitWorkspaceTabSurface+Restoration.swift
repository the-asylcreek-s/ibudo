import Bonsplit
import CoreGraphics
import Foundation
import IbudoCore
import IbudoPaneRuntime

extension BonsplitWorkspaceTabSurface {
  func restoreController(to layoutState: WorkspaceTabLayoutState) {
    let wasApplyingProgrammaticSplit = isApplyingProgrammaticSplit
    isApplyingProgrammaticSplit = true
    defer {
      isApplyingProgrammaticSplit = wasApplyingProgrammaticSplit
    }

    let slotRecordsByID = Dictionary(
      uniqueKeysWithValues: layoutState.slotRecords.map { ($0.id, $0) })
    let initialSlotID = layoutState.root.firstLeafSlotID
    guard
      let rootPaneID = controller.allPaneIds.first,
      let initialPaneContent = Self.selectedPaneContent(
        for: initialSlotID,
        slotRecordsByID: slotRecordsByID,
        paneContentsByID: contentByID
      )
    else {
      return
    }

    for paneID in controller.allPaneIds.dropFirst() {
      _ = controller.closePane(paneID)
    }
    for tabID in controller.allTabIds {
      _ = controller.closeTab(tabID)
    }

    paneIDMap.removeAll()
    tabIDMap.removeAll()

    guard
      let tabID = controller.createTab(
        title: Self.tabTitle(for: initialPaneContent),
        icon: Self.tabIconName(for: initialPaneContent),
        leadingBadge: tabLeadingBadge(for: initialPaneContent),
        tooltip: tabTooltip(for: initialPaneContent),
        kind: Self.tabKindName(for: initialPaneContent),
        inPane: rootPaneID
      )
    else {
      return
    }

    paneIDMap[rootPaneID] = initialSlotID
    tabIDMap[tabID] = initialPaneContent.id
    restore(
      node: layoutState.root,
      into: rootPaneID,
      slotRecordsByID: slotRecordsByID,
      paneContentsByID: contentByID
    )
    knownSlotRecordsByID = slotRecordsByID
    if let selectedSlotID = layoutState.selectedSlotID,
      let selectedPaneID = paneIDMap.first(where: { $0.value == selectedSlotID })?.key
    {
      controller.focusPane(selectedPaneID)
    }
    suppressProgrammaticSplitGeometryUntil =
      programmaticSplitSuppressionNow().addingTimeInterval(0.25)
  }

  func settleCreatedSplitDivider(sourceSlotID: PaneSlotID?, createdSlotID: PaneSlotID) {
    guard
      let sourceSlotID,
      let splitID = splitID(matchingLeafSlotIDs: [sourceSlotID, createdSlotID])
    else {
      return
    }

    _ = controller.setDividerPosition(0.5, forSplit: splitID)
  }

  func restore(
    node: SerializedSplitLayoutNode,
    into paneID: PaneID,
    slotRecordsByID: [PaneSlotID: PaneSlotRecord],
    paneContentsByID: [PaneContentID: PaneContentRecord]
  ) {
    switch node {
    case .leaf(let slotID):
      paneIDMap[paneID] = slotID
      restoreTabs(
        for: slotID,
        into: paneID,
        slotRecordsByID: slotRecordsByID,
        paneContentsByID: paneContentsByID
      )
    case .split(let branch):
      guard
        let secondPaneContent = Self.selectedPaneContent(
          for: branch.second.firstLeafSlotID,
          slotRecordsByID: slotRecordsByID,
          paneContentsByID: paneContentsByID
        )
      else {
        return
      }

      let tab = Tab(
        title: Self.tabTitle(for: secondPaneContent),
        icon: Self.tabIconName(for: secondPaneContent),
        leadingBadge: tabLeadingBadge(for: secondPaneContent),
        tooltip: tabTooltip(for: secondPaneContent),
        kind: Self.tabKindName(for: secondPaneContent)
      )
      tabIDMap[tab.id] = secondPaneContent.id
      contentByID[secondPaneContent.id] = secondPaneContent

      guard
        let secondPaneID = controller.splitPane(
          paneID,
          orientation: branch.axis == .horizontal ? .horizontal : .vertical,
          withTab: tab
        )
      else {
        tabIDMap[tab.id] = nil
        contentByID[secondPaneContent.id] = nil
        return
      }

      paneIDMap[secondPaneID] = branch.second.firstLeafSlotID
      restore(
        node: branch.first,
        into: paneID,
        slotRecordsByID: slotRecordsByID,
        paneContentsByID: paneContentsByID
      )
      restore(
        node: branch.second,
        into: secondPaneID,
        slotRecordsByID: slotRecordsByID,
        paneContentsByID: paneContentsByID
      )

      if let splitID = splitID(
        matchingLeafSlotIDs: branch.first.leafSlotIDs + branch.second.leafSlotIDs
      ) {
        controller.setDividerPosition(CGFloat(branch.ratio), forSplit: splitID)
      }
    }
  }

  func restoreTabs(
    for slotID: PaneSlotID,
    into paneID: PaneID,
    slotRecordsByID: [PaneSlotID: PaneSlotRecord],
    paneContentsByID: [PaneContentID: PaneContentRecord]
  ) {
    guard let slotRecord = slotRecordsByID[slotID] else {
      return
    }

    for contentID in slotRecord.contentIDs {
      guard tabID(for: contentID) == nil, let content = paneContentsByID[contentID] else {
        continue
      }
      guard
        let tabID = controller.createTab(
          title: Self.tabTitle(for: content),
          icon: Self.tabIconName(for: content),
          leadingBadge: tabLeadingBadge(for: content),
          tooltip: tabTooltip(for: content),
          kind: Self.tabKindName(for: content),
          inPane: paneID
        )
      else {
        continue
      }
      tabIDMap[tabID] = content.id
      contentByID[content.id] = content
    }

    for (index, contentID) in slotRecord.contentIDs.enumerated() {
      guard let tabID = tabID(for: contentID) else {
        continue
      }
      _ = controller.reorderTab(tabID, toIndex: index)
    }

    if let selectedContentID = slotRecord.selectedContentID ?? slotRecord.contentIDs.first,
      let selectedTabID = tabID(for: selectedContentID)
    {
      controller.selectTab(selectedTabID)
    }
  }

  static func selectedPaneContent(
    for slotID: PaneSlotID,
    slotRecordsByID: [PaneSlotID: PaneSlotRecord],
    paneContentsByID: [PaneContentID: PaneContentRecord]
  ) -> PaneContentRecord? {
    guard let slotRecord = slotRecordsByID[slotID] else {
      return nil
    }
    let contentID = slotRecord.selectedContentID ?? slotRecord.contentIDs.first
    return contentID.flatMap { paneContentsByID[$0] }
  }

  func recordSplit(
    edge: PaneSplitEdge,
    sourcePaneID: PaneID,
    sourceSlotID: PaneSlotID?,
    reservation: ReservedPanePlaceholder
  ) {
    let splitID: String?
    if let sourceSlotID {
      splitID = self.splitID(matchingLeafSlotIDs: [sourceSlotID, reservation.slotID])?.uuidString
    } else {
      splitID = nil
    }

    switch edge {
    case .right:
      layoutLifecycleRecorder?.recordSplitRight(
        tabID: workspaceTabID,
        sourceSlotID: sourceSlotID,
        createdSlotID: reservation.slotID,
        createdPaneContentID: reservation.paneContent.id,
        splitID: splitID
      )
    case .down:
      layoutLifecycleRecorder?.recordSplitDown(
        tabID: workspaceTabID,
        sourceSlotID: sourceSlotID,
        createdSlotID: reservation.slotID,
        createdPaneContentID: reservation.paneContent.id,
        splitID: splitID
      )
    }
  }

  func splitID(matchingLeafSlotIDs expectedSlotIDs: [PaneSlotID]) -> UUID? {
    let expectedSlotIDSet = Set(expectedSlotIDs)
    guard !expectedSlotIDSet.isEmpty else {
      return nil
    }
    return Self.splitID(
      in: controller.treeSnapshot(),
      matchingLeafSlotIDs: expectedSlotIDSet,
      paneIDsBySnapshotID: BonsplitIdentifierBridge.paneIDIndex(controller: controller),
      paneIDMap: paneIDMap
    )
  }

  static func splitID(
    in tree: ExternalTreeNode,
    matchingLeafSlotIDs expectedSlotIDs: Set<PaneSlotID>,
    paneIDsBySnapshotID: [String: PaneID],
    paneIDMap: [PaneID: PaneSlotID]
  ) -> UUID? {
    switch tree {
    case .pane:
      return nil
    case .split(let split):
      if Set(leafSlotIDs(in: tree, paneIDsBySnapshotID: paneIDsBySnapshotID, paneIDMap: paneIDMap))
        == expectedSlotIDs
      {
        return UUID(uuidString: split.id)
      }
      return splitID(
        in: split.first,
        matchingLeafSlotIDs: expectedSlotIDs,
        paneIDsBySnapshotID: paneIDsBySnapshotID,
        paneIDMap: paneIDMap
      )
        ?? splitID(
          in: split.second,
          matchingLeafSlotIDs: expectedSlotIDs,
          paneIDsBySnapshotID: paneIDsBySnapshotID,
          paneIDMap: paneIDMap
        )
    }
  }

  static func leafSlotIDs(
    in tree: ExternalTreeNode,
    paneIDsBySnapshotID: [String: PaneID],
    paneIDMap: [PaneID: PaneSlotID]
  ) -> [PaneSlotID] {
    switch tree {
    case .pane(let pane):
      paneIDsBySnapshotID[pane.id].flatMap { paneIDMap[$0] }.map { [$0] } ?? []
    case .split(let split):
      leafSlotIDs(
        in: split.first,
        paneIDsBySnapshotID: paneIDsBySnapshotID,
        paneIDMap: paneIDMap
      )
        + leafSlotIDs(
          in: split.second,
          paneIDsBySnapshotID: paneIDsBySnapshotID,
          paneIDMap: paneIDMap
        )
    }
  }
}
