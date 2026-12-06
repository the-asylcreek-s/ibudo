import Bonsplit
import CoreGraphics
import Foundation
import IbudoCore
import IbudoPaneRuntime

extension BonsplitWorkspaceTabSurface {
  public func suppressUnchangedGeometryAfterInstall() {
    recordDividerBaseline()
  }

  /// `force` installs every divider from the tab, as after the server refused one.
  public func installRestoredTab(_ tab: WorkspaceTabRecord, force: Bool = false) {
    let layout = tab.layoutState
    let current = currentLayoutSnapshot()
    let oldKeyboardPane = controller.keyboardFocusedPaneId.flatMap(selectedPaneContentID(for:))
    let previousKeyboardKind = oldKeyboardPane.flatMap { contentByID[$0]?.kind }
    let plan = installPlan(current: current, incoming: layout)

    isApplyingProgrammaticSplit = true
    defer { isApplyingProgrammaticSplit = false }
    func rebuild() {
      cancelPendingInteractionFocus()
      contentByID = Dictionary(uniqueKeysWithValues: tab.paneContents.map { ($0.id, $0) })
      restoreController(to: layout)
    }
    switch plan {
    case .patch:
      if tab.paneContents.contains(where: { contentByID[$0.id]?.kind != $0.kind }) {
        cancelPendingInteractionFocus()
      }
      for content in tab.paneContents where contentByID[content.id] != content {
        updatePaneContent(content)
      }
      if current.selectedSlotID != layout.selectedSlotID
        || zip(current.slotRecords, layout.slotRecords).contains(where: { old, new in
          old.id != new.id || old.contentIDs != new.contentIDs
            || old.selectedContentID != new.selectedContentID
        })
      {
        cancelPendingInteractionFocus()
        restoreControllerOrderAndSelection(to: layout)
      }
    case .inPlace(let change):
      if applyInPlace(change, tab: tab) {
        finishInPlaceInstall(tab: tab)
      } else {
        rebuild()
      }
    case .rebuild:
      rebuild()
    }

    let currentRoot = plan == .patch ? current.root : currentLayoutSnapshot().root
    var movingDividers: [Set<PaneSlotID>: Double] = [:]
    installDividerPositions(
      from: currentRoot, to: layout.root, force: force, movingDividers: &movingDividers)
    let zoomedPane = tab.maximizedPaneContentID.flatMap(paneID(for:))
    if controller.zoomedPaneId != zoomedPane {
      _ = controller.clearPaneZoom()
      if let zoomedPane {
        _ = controller.togglePaneZoom(inPane: zoomedPane)
      }
    }
    if let oldKeyboardPane, contentByID[oldKeyboardPane]?.kind == previousKeyboardKind {
      setKeyboardFocusedPaneContentID(oldKeyboardPane)
    } else {
      setKeyboardFocusedPaneContentID(nil)
    }
    knownSlotRecordsByID = Dictionary(uniqueKeysWithValues: layout.slotRecords.map { ($0.id, $0) })
    // Rehosting or a window resize can report geometry after this call, even when no divider moved.
    recordDividerBaseline(keeping: movingDividers)
    if plan != .patch && controller.isInteractive {
      repairVisibleTerminalHostsAfterLayout()
    }
  }

  static func hasSameSplitTopology(
    _ old: SerializedSplitLayoutNode, _ new: SerializedSplitLayoutNode
  ) -> Bool {
    switch (old, new) {
    case (.leaf(let oldSlot), .leaf(let newSlot)):
      return oldSlot == newSlot
    case (.split(let oldBranch), .split(let newBranch)):
      return oldBranch.axis == newBranch.axis
        && hasSameSplitTopology(oldBranch.first, newBranch.first)
        && hasSameSplitTopology(oldBranch.second, newBranch.second)
    default:
      return false
    }
  }

  /// A divider the user is still dragging keeps its place: the baseline it is judged against stays.
  private func installDividerPositions(
    from old: SerializedSplitLayoutNode, to new: SerializedSplitLayoutNode, force: Bool,
    movingDividers: inout [Set<PaneSlotID>: Double]
  ) {
    guard case .split(let oldBranch) = old, case .split(let newBranch) = new else { return }
    let slots = Set(new.leafSlotIDs)
    if oldBranch.ratio != newBranch.ratio,
      let split = splitID(matchingLeafSlotIDs: new.leafSlotIDs)
    {
      if !force, let baseline = dividerBaseline?[slots], isDividerMoved(oldBranch.ratio, from: baseline) {
        movingDividers[slots] = baseline
      } else {
        controller.setDividerPosition(CGFloat(newBranch.ratio), forSplit: split, fromExternal: true)
      }
    }
    installDividerPositions(
      from: oldBranch.first, to: newBranch.first, force: force, movingDividers: &movingDividers)
    installDividerPositions(
      from: oldBranch.second, to: newBranch.second, force: force, movingDividers: &movingDividers)
  }

  func restoreControllerOrderAndSelection(to layout: WorkspaceTabLayoutState) {
    for slot in layout.slotRecords {
      guard let pane = sourcePaneID(for: slot.id) else { continue }
      for (index, id) in slot.contentIDs.enumerated() {
        if let tab = tabID(for: id), sourceIndex(for: tab, in: pane) != index {
          _ = controller.reorderTab(tab, toIndex: index)
        }
      }
    }
    restoreControllerSelection(to: layout)
  }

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
        hasCustomTitle: initialPaneContent.titleOverride != nil,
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
    for paneContentID in loadingPaneContentIDs {
      if let loadingTab = self.tabID(for: paneContentID) {
        controller.updateTab(loadingTab, isLoading: true)
      }
    }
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
        hasCustomTitle: secondPaneContent.titleOverride != nil,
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
        controller.setDividerPosition(CGFloat(branch.ratio), forSplit: splitID, fromExternal: true)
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
          hasCustomTitle: content.titleOverride != nil,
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
