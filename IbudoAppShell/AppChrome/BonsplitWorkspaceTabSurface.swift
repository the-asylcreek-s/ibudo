import AppKit
import Bonsplit
import Foundation
import IbudoCore
import IbudoPaneRuntime
import Observation
import SwiftUI

public struct PanePlaceholderItem: Equatable, Sendable {
  public let id: PaneContentID
  public let displayIndex: Int
  public let title: String
  public let kind: PaneKind
}

@MainActor
@Observable
public final class BonsplitWorkspaceTabSurface: NSObject, @MainActor BonsplitDelegate {
  public let workspaceTabID: WorkspaceTabID
  public let controller: BonsplitController

  private let reservePane: () -> ReservedPanePlaceholder
  private let applySnapshot:
    (WorkspaceTabLayoutState, PaneContentRecord?) -> ApplyBonsplitLayoutSnapshotResult
  private let focusPaneContent: (PaneContentID) -> PaneFocusResult
  private let closePaneContent: (PaneContentID) -> PaneContentCloseResult
  private let recordIgnoredFocusCallback: (PaneContentID?, PaneSlotID?) -> Void
  private weak var layoutLifecycleRecorder: PaneLayoutLifecycleRecording?

  private var paneIDMap: [PaneID: PaneSlotID] = [:]
  private var tabIDMap: [TabID: PaneContentID] = [:]
  private var contentByID: [PaneContentID: PaneContentRecord] = [:]
  private var knownSlotRecordsByID: [PaneSlotID: PaneSlotRecord] = [:]
  private var isApplyingProgrammaticSplit = false
  private var suppressProgrammaticSplitGeometryUntil: Date?

  public var ibudoPaneCount: Int {
    Set(paneIDMap.values).count
  }

  public var mappedTabCount: Int {
    tabIDMap.count
  }

  public init(
    workspaceTabID: WorkspaceTabID,
    layoutState: WorkspaceTabLayoutState,
    paneContents: [PaneContentRecord],
    reservePane: @escaping () -> ReservedPanePlaceholder,
    applySnapshot:
      @escaping (
        WorkspaceTabLayoutState,
        PaneContentRecord?
      ) -> ApplyBonsplitLayoutSnapshotResult,
    focusPaneContent: @escaping (PaneContentID) -> PaneFocusResult = { .notFound($0) },
    closePaneContent: @escaping (PaneContentID) -> PaneContentCloseResult = { .paneNotFound($0) },
    recordIgnoredFocusCallback: @escaping (PaneContentID?, PaneSlotID?) -> Void = { _, _ in },
    layoutLifecycleRecorder: PaneLayoutLifecycleRecording? = nil
  ) {
    self.workspaceTabID = workspaceTabID
    self.reservePane = reservePane
    self.applySnapshot = applySnapshot
    self.focusPaneContent = focusPaneContent
    self.closePaneContent = closePaneContent
    self.recordIgnoredFocusCallback = recordIgnoredFocusCallback
    self.layoutLifecycleRecorder = layoutLifecycleRecorder
    self.controller = BonsplitController(configuration: Self.configuration)
    super.init()

    let contentIDs = paneContents.map(\.id)
    guard layoutState.validationResult(contentIDs: contentIDs) == .valid else {
      return
    }

    let slotRecordsByID = Dictionary(
      uniqueKeysWithValues: layoutState.slotRecords.map { ($0.id, $0) })
    knownSlotRecordsByID = slotRecordsByID
    let paneContentsByID = Dictionary(uniqueKeysWithValues: paneContents.map { ($0.id, $0) })
    let initialSlotID = layoutState.root.firstLeafSlotID
    guard
      let initialPaneContent = Self.selectedPaneContent(
        for: initialSlotID,
        slotRecordsByID: slotRecordsByID,
        paneContentsByID: paneContentsByID
      )
    else {
      return
    }

    let defaultTabIDs = controller.allTabIds
    let tabID = controller.createTab(
      title: initialPaneContent.effectiveTitle,
      icon: "terminal",
      inPane: controller.focusedPaneId
    )
    defaultTabIDs.forEach { _ = controller.closeTab($0) }

    guard let focusedPaneID = controller.focusedPaneId, let tabID else {
      return
    }

    paneIDMap[focusedPaneID] = initialSlotID
    tabIDMap[tabID] = initialPaneContent.id
    contentByID[initialPaneContent.id] = initialPaneContent
    restore(
      node: layoutState.root,
      into: focusedPaneID,
      slotRecordsByID: slotRecordsByID,
      paneContentsByID: paneContentsByID
    )
    if let selectedSlotID = layoutState.selectedSlotID,
      let selectedPaneID = paneIDMap.first(where: { $0.value == selectedSlotID })?.key
    {
      controller.focusPane(selectedPaneID)
    }
    controller.delegate = self
  }

  public func placeholderItem(for tabID: TabID) -> PanePlaceholderItem? {
    guard
      let contentID = tabIDMap[tabID],
      let content = contentByID[contentID]
    else {
      return nil
    }

    return PanePlaceholderItem(
      id: content.id,
      displayIndex: content.displayIndex,
      title: content.effectiveTitle,
      kind: content.kind
    )
  }

  public func splitRight(from paneID: PaneID) {
    split(from: paneID, edge: .right)
  }

  public func splitDown(from paneID: PaneID) {
    split(from: paneID, edge: .down)
  }

  public func reconcile() {
    _ = reconcile(appendingPaneContent: nil)
  }

  public func splitTabBar(
    _ controller: BonsplitController,
    didChangeGeometry snapshot: LayoutSnapshot
  ) {
    guard !isApplyingProgrammaticSplit else {
      return
    }
    if let suppressionDeadline = suppressProgrammaticSplitGeometryUntil {
      guard Date() >= suppressionDeadline else {
        return
      }
      suppressProgrammaticSplitGeometryUntil = nil
    }
    reconcile()
  }

  public func splitTabBar(_ controller: BonsplitController, didFocusPane pane: PaneID) {
    guard !isApplyingProgrammaticSplit else {
      return
    }
    focusPaneContent(for: pane)
    reconcile()
  }

  public func splitTabBar(_ controller: BonsplitController, shouldClosePane pane: PaneID) -> Bool {
    guard !isApplyingProgrammaticSplit else {
      return true
    }
    guard let paneContentID = selectedPaneContentID(for: pane) else {
      return false
    }

    return closePaneContentThroughStore(paneContentID)
  }

  public func splitTabBar(
    _ controller: BonsplitController,
    shouldCloseTab tab: Bonsplit.Tab,
    inPane pane: PaneID
  ) -> Bool {
    guard !isApplyingProgrammaticSplit else {
      return true
    }
    guard let paneContentID = tabIDMap[tab.id] else {
      return false
    }

    return closePaneContentThroughStore(paneContentID)
  }

  public func splitTabBar(_ controller: BonsplitController, didCloseTab tabId: TabID, fromPane pane: PaneID) {
    tabIDMap[tabId] = nil
    if controller.selectedTab(inPane: pane) == nil {
      paneIDMap[pane] = nil
    }
  }

  public func splitTabBar(_ controller: BonsplitController, didClosePane paneId: PaneID) {
    paneIDMap[paneId] = nil
  }

  private func split(from paneID: PaneID, edge: PaneSplitEdge) {
    let reservation = reservePane()
    let tab = Tab(
      title: reservation.paneContent.effectiveTitle,
      icon: "terminal"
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
      return
    }

    suppressProgrammaticSplitGeometryUntil = Date().addingTimeInterval(0.25)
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
    if case .applied = result {
      focusPaneContent(for: newPaneID)
    } else {
      rollbackRejectedSplit(
        newPaneID: newPaneID,
        createdTabID: tab.id,
        createdPaneContentID: reservation.paneContent.id,
        sourcePaneID: paneID
      )
    }
  }

  private func reconcile(
    appendingPaneContent paneContent: PaneContentRecord?
  ) -> ApplyBonsplitLayoutSnapshotResult {
    let snapshot = BonsplitLayoutSnapshotConverter.snapshot(
      tree: controller.treeSnapshot(),
      geometry: controller.layoutSnapshot(),
      controller: controller,
      paneIDMap: paneIDMap,
      tabIDMap: tabIDMap,
      existingSlotRecordsByID: knownSlotRecordsByID
    )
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
    }
    return result
  }

  private func focusPaneContent(for bonsplitPaneID: PaneID) {
    guard let paneContentID = selectedPaneContentID(for: bonsplitPaneID) else {
      recordIgnoredFocusCallback(nil, paneIDMap[bonsplitPaneID])
      return
    }

    _ = focusPaneContent(paneContentID)
  }

  private func closePaneContentThroughStore(_ paneContentID: PaneContentID) -> Bool {
    switch closePaneContent(paneContentID) {
    case .closed:
      contentByID[paneContentID] = nil
      tabIDMap = tabIDMap.filter { $0.value != paneContentID }
      return true
    case .lastPaneRejected, .paneNotFound, .tabNotFound:
      return false
    }
  }

  private func selectedPaneContentID(for bonsplitPaneID: PaneID) -> PaneContentID? {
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

  private func rollbackRejectedSplit(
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
    suppressProgrammaticSplitGeometryUntil = Date().addingTimeInterval(0.25)
  }

  private func settleCreatedSplitDivider(sourceSlotID: PaneSlotID?, createdSlotID: PaneSlotID) {
    guard
      let sourceSlotID,
      let splitID = splitID(matchingLeafSlotIDs: [sourceSlotID, createdSlotID])
    else {
      return
    }

    _ = controller.setDividerPosition(0.5, forSplit: splitID)
  }

  private func restore(
    node: SerializedSplitLayoutNode,
    into paneID: PaneID,
    slotRecordsByID: [PaneSlotID: PaneSlotRecord],
    paneContentsByID: [PaneContentID: PaneContentRecord]
  ) {
    switch node {
    case .leaf(let slotID):
      paneIDMap[paneID] = slotID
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

      let tab = Tab(title: secondPaneContent.effectiveTitle, icon: "terminal")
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

  private static func selectedPaneContent(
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

  private func recordSplit(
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

  private func splitID(matchingLeafSlotIDs expectedSlotIDs: [PaneSlotID]) -> UUID? {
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

  private static func splitID(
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

  private static func leafSlotIDs(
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

  private static let configuration = BonsplitConfiguration(
    allowSplits: true,
    allowCloseTabs: false,
    allowCloseLastPane: false,
    allowTabReordering: false,
    allowCrossPaneTabMove: false,
    autoCloseEmptyPanes: true,
    contentViewLifecycle: .keepAllAlive,
    newTabPosition: .current,
    appearance: BonsplitWorkspaceTabSurface.clearSharedBackdropAppearance
  )

  private static let clearSharedBackdropAppearance = BonsplitConfiguration.Appearance(
    tabBarHeight: 33,
    tabTitleFontSize: 11,
    animationDuration: 0.15,
    enableAnimations: true,
    chromeColors: .init(
      backgroundHex: IbudoTheme.backgroundHex,
      tabBarBackgroundHex: "#00000000",
      splitButtonBackdropHex: "#00000000",
      paneBackgroundHex: "#00000000",
      borderHex: IbudoTheme.nsForeground.withAlphaComponent(0.10).hexString(includeAlpha: true)
    ),
    usesSharedBackdrop: true
  )
}

extension NSColor {
  fileprivate func hexString(includeAlpha: Bool) -> String {
    let color = usingColorSpace(.sRGB) ?? self
    let red = Int(round(color.redComponent * 255))
    let green = Int(round(color.greenComponent * 255))
    let blue = Int(round(color.blueComponent * 255))
    let alpha = Int(round(color.alphaComponent * 255))

    if includeAlpha {
      return String(format: "#%02X%02X%02X%02X", red, green, blue, alpha)
    }
    return String(format: "#%02X%02X%02X", red, green, blue)
  }
}

private enum BonsplitLayoutSnapshotConverter {
  @MainActor
  static func snapshot(
    tree: ExternalTreeNode,
    geometry: LayoutSnapshot,
    controller: BonsplitController,
    paneIDMap: [PaneID: PaneSlotID],
    tabIDMap: [TabID: PaneContentID],
    existingSlotRecordsByID: [PaneSlotID: PaneSlotRecord]
  ) -> WorkspaceTabLayoutState {
    let paneIDsBySnapshotID = BonsplitIdentifierBridge.paneIDIndex(controller: controller)
    let tabIDsBySnapshotID = BonsplitIdentifierBridge.tabIDIndex(controller: controller)
    let root = convert(tree: tree, paneIDsBySnapshotID: paneIDsBySnapshotID, paneIDMap: paneIDMap)
    let slotRecords = geometry.panes.compactMap { pane -> PaneSlotRecord? in
      guard
        let bonsplitPaneID = paneIDsBySnapshotID[pane.paneId],
        let slotID = paneIDMap[bonsplitPaneID]
      else {
        return nil
      }

      let contentIDs = pane.tabIds.compactMap { snapshotTabID in
        tabIDsBySnapshotID[snapshotTabID].flatMap { tabIDMap[$0] }
      }
      let selectedContentID =
        pane.selectedTabId
        .flatMap { tabIDsBySnapshotID[$0] }
        .flatMap { tabIDMap[$0] }
        ?? contentIDs.first

      return PaneSlotRecord(
        id: slotID,
        contentIDs: contentIDs,
        selectedContentID: selectedContentID,
        createdAt: existingSlotRecordsByID[slotID]?.createdAt
          ?? Date(timeIntervalSince1970: geometry.timestamp),
        updatedAt: Date(timeIntervalSince1970: geometry.timestamp)
      )
    }
    let selectedSlotID = geometry.focusedPaneId
      .flatMap { paneIDsBySnapshotID[$0] }
      .flatMap { paneIDMap[$0] }

    return WorkspaceTabLayoutState(
      root: root,
      selectedSlotID: selectedSlotID,
      slotRecords: slotRecords,
      lastGeometrySnapshot: LayoutGeometrySnapshot(
        frames: geometry.panes.compactMap { pane in
          guard
            let bonsplitPaneID = paneIDsBySnapshotID[pane.paneId],
            let slotID = paneIDMap[bonsplitPaneID]
          else {
            return nil
          }
          return LayoutFrame(
            slotID: slotID,
            x: pane.frame.x,
            y: pane.frame.y,
            width: pane.frame.width,
            height: pane.frame.height
          )
        },
        capturedAt: Date(timeIntervalSince1970: geometry.timestamp)
      )
    )
  }

  private static func convert(
    tree: ExternalTreeNode,
    paneIDsBySnapshotID: [String: PaneID],
    paneIDMap: [PaneID: PaneSlotID]
  ) -> SerializedSplitLayoutNode {
    switch tree {
    case .pane(let pane):
      guard
        let bonsplitPaneID = paneIDsBySnapshotID[pane.id],
        let slotID = paneIDMap[bonsplitPaneID]
      else {
        return .leaf(slotID: PaneSlotID("unknown-\(pane.id)"))
      }
      return .leaf(slotID: slotID)
    case .split(let split):
      return .split(
        SerializedSplitLayoutBranch(
          id: split.id,
          axis: split.orientation == "vertical" ? .vertical : .horizontal,
          ratio: split.dividerPosition,
          first: convert(
            tree: split.first,
            paneIDsBySnapshotID: paneIDsBySnapshotID,
            paneIDMap: paneIDMap
          ),
          second: convert(
            tree: split.second,
            paneIDsBySnapshotID: paneIDsBySnapshotID,
            paneIDMap: paneIDMap
          )
        )
      )
    }
  }
}

private enum BonsplitIdentifierBridge {
  private struct EncodedIdentifier: Decodable {
    let id: String
  }

  @MainActor
  static func paneIDIndex(controller: BonsplitController) -> [String: PaneID] {
    Dictionary(
      uniqueKeysWithValues: controller.allPaneIds.compactMap { paneID in
        externalID(for: paneID).map { ($0, paneID) }
      }
    )
  }

  @MainActor
  static func tabIDIndex(controller: BonsplitController) -> [String: TabID] {
    Dictionary(
      uniqueKeysWithValues: controller.allTabIds.compactMap { tabID in
        externalID(for: tabID).map { ($0, tabID) }
      }
    )
  }

  private static func externalID<ID: Encodable>(for id: ID) -> String? {
    guard
      let data = try? JSONEncoder().encode(id),
      let encodedIdentifier = try? JSONDecoder().decode(EncodedIdentifier.self, from: data)
    else {
      return nil
    }
    return encodedIdentifier.id
  }
}
