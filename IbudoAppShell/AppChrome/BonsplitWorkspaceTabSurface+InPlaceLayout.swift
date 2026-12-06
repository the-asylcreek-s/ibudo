import Bonsplit
import Foundation
import IbudoCore
import IbudoPaneRuntime

enum LayoutInstallPlan: Equatable {
  case patch
  case inPlace(InPlaceChange)
  case rebuild
}

/// One structural change that Bonsplit can apply without recreating the other panes and tabs.
enum InPlaceChange: Equatable {
  case addContent(PaneContentID, slot: PaneSlotID)
  case removeContent(PaneContentID)
  case move(PaneContentID, to: PaneSlotID)
  /// A move that leaves its source slot empty; Bonsplit closes that pane with it.
  case moveClosingSlot(PaneContentID, to: PaneSlotID)
  case splitMoving(
    content: PaneContentID, existing: PaneSlotID, new: PaneSlotID,
    axis: SerializedSplitAxis, newFirst: Bool)
  case splitBeside(
    content: PaneContentID, existing: PaneSlotID, new: PaneSlotID,
    axis: SerializedSplitAxis, newFirst: Bool)
  case closeSlot(PaneSlotID)
}

extension BonsplitWorkspaceTabSurface {
  func installPlan(
    current: WorkspaceTabLayoutState, incoming: WorkspaceTabLayoutState
  ) -> LayoutInstallPlan {
    let delta = ContentDelta(current: current, incoming: incoming)
    let sameTopology = Self.hasSameSplitTopology(current.root, incoming.root)
    if sameTopology && delta.isEmpty && delta.sameMembership { return .patch }
    guard delta.incomingSlotsAreNonEmpty else { return .rebuild }
    let change =
      sameTopology
      ? delta.sameShapeChange()
      : delta.splitBesideChange() ?? delta.closeSlotChange()
    return change.map(LayoutInstallPlan.inPlace) ?? .rebuild
  }

  /// Returns false when Bonsplit refused part of the change; the caller then rebuilds.
  func applyInPlace(_ change: InPlaceChange, tab: WorkspaceTabRecord) -> Bool {
    switch change {
    case .addContent(let contentID, let slot):
      return addContentInPlace(contentID, slot: slot, tab: tab)
    case .removeContent(let contentID):
      guard let tabID = tabID(for: contentID) else { return false }
      return controller.closeTab(tabID)
    case .move(let contentID, let slot):
      guard let tabID = tabID(for: contentID), let pane = sourcePaneID(for: slot) else {
        return false
      }
      return controller.moveTab(tabID, toPane: pane, atIndex: nil)
    case .moveClosingSlot(let contentID, let slot):
      guard let tabID = tabID(for: contentID), let pane = sourcePaneID(for: slot),
        controller.moveTab(tabID, toPane: pane, atIndex: nil)
      else { return false }
      pruneClosedPaneMappings()
      suppressGeometryAfterProgrammaticChange()
      return true
    case .splitMoving(let contentID, let existing, let new, let axis, let newFirst):
      guard let tabID = tabID(for: contentID), let existingPane = sourcePaneID(for: existing),
        let newPane = controller.splitPane(
          existingPane, orientation: axis == .horizontal ? .horizontal : .vertical,
          movingTab: tabID, insertFirst: newFirst)
      else { return false }
      paneIDMap[newPane] = new
      pruneClosedPaneMappings()
      suppressGeometryAfterProgrammaticChange()
      return true
    case .splitBeside(let contentID, let existing, let new, let axis, let newFirst):
      return splitBesideInPlace(
        tab.paneContents.first { $0.id == contentID }, existing: existing, new: new,
        axis: axis, newFirst: newFirst)
    case .closeSlot(let slot):
      return closeSlotInPlace(slot)
    }
  }

  /// Runs after every in-place change, once Bonsplit has finished moving focus around.
  func finishInPlaceInstall(tab: WorkspaceTabRecord) {
    cancelPendingInteractionFocus()
    let incomingIDs = Set(tab.paneContents.map(\.id))
    contentByID = contentByID.filter { incomingIDs.contains($0.key) }
    for content in tab.paneContents where contentByID[content.id] != content {
      updatePaneContent(content)
    }
    restoreControllerOrderAndSelection(to: tab.layoutState)
  }

  private func addContentInPlace(
    _ contentID: PaneContentID, slot: PaneSlotID, tab: WorkspaceTabRecord
  ) -> Bool {
    guard let pane = sourcePaneID(for: slot) else { return false }
    restoreTabs(
      for: slot,
      into: pane,
      slotRecordsByID: Dictionary(uniqueKeysWithValues: tab.layoutState.slotRecords.map { ($0.id, $0) }),
      paneContentsByID: Dictionary(uniqueKeysWithValues: tab.paneContents.map { ($0.id, $0) })
    )
    guard let tabID = tabID(for: contentID) else { return false }
    if loadingPaneContentIDs.contains(contentID) {
      controller.updateTab(tabID, isLoading: true)
    }
    return true
  }

  private func splitBesideInPlace(
    _ content: PaneContentRecord?, existing: PaneSlotID, new: PaneSlotID,
    axis: SerializedSplitAxis, newFirst: Bool
  ) -> Bool {
    guard let content, let existingPane = sourcePaneID(for: existing) else { return false }
    let tab = Tab(
      title: Self.tabTitle(for: content),
      hasCustomTitle: content.titleOverride != nil,
      icon: Self.tabIconName(for: content),
      leadingBadge: tabLeadingBadge(for: content),
      tooltip: tabTooltip(for: content),
      kind: Self.tabKindName(for: content),
      isLoading: loadingPaneContentIDs.contains(content.id)
    )
    tabIDMap[tab.id] = content.id
    contentByID[content.id] = content
    guard
      let newPane = controller.splitPane(
        existingPane,
        orientation: axis == .horizontal ? .horizontal : .vertical,
        withTab: tab,
        insertFirst: newFirst
      )
    else {
      tabIDMap[tab.id] = nil
      contentByID[content.id] = nil
      return false
    }
    paneIDMap[newPane] = new
    suppressGeometryAfterProgrammaticChange()
    return true
  }

  private func closeSlotInPlace(_ slot: PaneSlotID) -> Bool {
    guard let pane = sourcePaneID(for: slot) else { return false }
    let closedTabIDs = controller.tabs(inPane: pane).map(\.id)
    guard controller.closePane(pane) else { return false }
    // Bonsplit reports no didCloseTab for tabs that leave with their pane.
    for tabID in closedTabIDs { tabIDMap[tabID] = nil }
    paneIDMap[pane] = nil
    suppressGeometryAfterProgrammaticChange()
    return true
  }

  private func suppressGeometryAfterProgrammaticChange() {
    suppressProgrammaticSplitGeometryUntil =
      programmaticSplitSuppressionNow().addingTimeInterval(0.25)
  }
}

extension SerializedSplitLayoutNode {
  /// The leaf that shares a two-leaf branch with `slotID`, and how the branch lays them out.
  fileprivate func siblingLeaf(of slotID: PaneSlotID)
    -> (slotID: PaneSlotID, axis: SerializedSplitAxis, newFirst: Bool)?
  {
    guard case .split(let branch) = self else { return nil }
    switch (branch.first, branch.second) {
    case (.leaf(let first), .leaf(let second)) where first == slotID:
      return (second, branch.axis, true)
    case (.leaf(let first), .leaf(let second)) where second == slotID:
      return (first, branch.axis, false)
    default:
      return branch.first.siblingLeaf(of: slotID) ?? branch.second.siblingLeaf(of: slotID)
    }
  }
}

/// What changed between two layouts, as content moving between slots and slots coming or going.
@MainActor
private struct ContentDelta {
  let current: WorkspaceTabLayoutState
  let incoming: WorkspaceTabLayoutState
  let currentSlots: [PaneSlotID: PaneSlotRecord]
  let incomingSlots: [PaneSlotID: PaneSlotRecord]
  let incomingSlotByContent: [PaneContentID: PaneSlotID]
  let added: Set<PaneContentID>
  let removed: Set<PaneContentID>
  let moved: Set<PaneContentID>

  init(current: WorkspaceTabLayoutState, incoming: WorkspaceTabLayoutState) {
    self.current = current
    self.incoming = incoming
    currentSlots = Dictionary(uniqueKeysWithValues: current.slotRecords.map { ($0.id, $0) })
    incomingSlots = Dictionary(uniqueKeysWithValues: incoming.slotRecords.map { ($0.id, $0) })
    let currentSlotByContent = Self.slotByContent(current)
    let incomingSlotByContent = Self.slotByContent(incoming)
    self.incomingSlotByContent = incomingSlotByContent
    let currentIDs = Set(currentSlotByContent.keys)
    let incomingIDs = Set(incomingSlotByContent.keys)
    added = incomingIDs.subtracting(currentIDs)
    removed = currentIDs.subtracting(incomingIDs)
    moved = incomingIDs.intersection(currentIDs)
      .filter { currentSlotByContent[$0] != incomingSlotByContent[$0] }
  }

  var isEmpty: Bool { added.isEmpty && removed.isEmpty && moved.isEmpty }

  var sameMembership: Bool {
    currentSlots.mapValues { Set($0.contentIDs) } == incomingSlots.mapValues { Set($0.contentIDs) }
  }

  var incomingSlotsAreNonEmpty: Bool {
    incoming.root.leafSlotIDs.allSatisfy { !(incomingSlots[$0]?.contentIDs.isEmpty ?? true) }
  }

  func sameShapeChange() -> InPlaceChange? {
    switch (added.count, removed.count, moved.count) {
    case (1, 0, 0):
      let content = added.first!
      return incomingSlotByContent[content].map { .addContent(content, slot: $0) }
    case (0, 1, 0):
      return .removeContent(removed.first!)
    case (0, 0, 1):
      let content = moved.first!
      return incomingSlotByContent[content].map { .move(content, to: $0) }
    default:
      return nil
    }
  }

  /// One slot appears beside an existing one, holding a new pane or one that was in another slot.
  /// A pane that was alone in its slot leaves that slot gone.
  func splitBesideChange() -> InPlaceChange? {
    let newSlots = Set(incoming.root.leafSlotIDs).subtracting(current.root.leafSlotIDs)
    let goneSlots = Set(current.root.leafSlotIDs).subtracting(incoming.root.leafSlotIDs)
    guard newSlots.count == 1, let slot = newSlots.first, goneSlots.count <= 1,
      added.count + moved.count == 1, removed.isEmpty,
      let content = added.first ?? moved.first, incomingSlots[slot]?.contentIDs == [content],
      goneSlots.isEmpty || (added.isEmpty && goneSlots.first.flatMap { currentSlots[$0]?.contentIDs } == [content]),
      let sibling = incoming.root.siblingLeaf(of: slot),
      let rest = incoming.root.removingLeaves([slot]),
      let before = current.root.removingLeaves(goneSlots),
      BonsplitWorkspaceTabSurface.hasSameSplitTopology(before, rest)
    else { return nil }
    return added.isEmpty
      ? .splitMoving(
        content: content, existing: sibling.slotID, new: slot,
        axis: sibling.axis, newFirst: sibling.newFirst)
      : .splitBeside(
        content: content, existing: sibling.slotID, new: slot,
        axis: sibling.axis, newFirst: sibling.newFirst)
  }

  /// One slot goes away, either with its content or because its only content moved elsewhere.
  func closeSlotChange() -> InPlaceChange? {
    let goneSlots = Set(current.root.leafSlotIDs).subtracting(incoming.root.leafSlotIDs)
    guard goneSlots.count == 1, let slot = goneSlots.first,
      Set(incoming.root.leafSlotIDs).isSubset(of: current.root.leafSlotIDs),
      added.isEmpty, moved.count <= 1, moved.isEmpty || removed.isEmpty,
      removed.union(moved) == Set(currentSlots[slot]?.contentIDs ?? []),
      let rest = current.root.removingLeaves([slot]),
      BonsplitWorkspaceTabSurface.hasSameSplitTopology(rest, incoming.root)
    else { return nil }
    guard let content = moved.first else { return .closeSlot(slot) }
    return incomingSlotByContent[content].map { .moveClosingSlot(content, to: $0) }
  }

  private static func slotByContent(_ layout: WorkspaceTabLayoutState) -> [PaneContentID: PaneSlotID] {
    Dictionary(
      layout.slotRecords.flatMap { slot in slot.contentIDs.map { ($0, slot.id) } },
      uniquingKeysWith: { first, _ in first })
  }
}
