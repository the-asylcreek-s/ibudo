import AppKit
import Bonsplit
import Foundation
import IbudoCommands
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

public enum PaneSurfaceOperationResult: Equatable, Sendable {
  case succeeded
  case unavailable(String)
  case rejected(String)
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
  private let dispatchAction: @MainActor (ActionRequest) -> ActionDispatchResult
  private weak var layoutLifecycleRecorder: PaneLayoutLifecycleRecording?

  private var paneIDMap: [PaneID: PaneSlotID] = [:]
  private var tabIDMap: [TabID: PaneContentID] = [:]
  private var contentByID: [PaneContentID: PaneContentRecord] = [:]
  private var knownSlotRecordsByID: [PaneSlotID: PaneSlotRecord] = [:]
  private var isApplyingProgrammaticSplit = false
  private var suppressCloseSync: Set<PaneContentID> = []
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
    dispatchAction: @escaping @MainActor (ActionRequest) -> ActionDispatchResult = { _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable", diagnosticCode: "dispatch_unavailable"))
    },
    layoutLifecycleRecorder: PaneLayoutLifecycleRecording? = nil
  ) {
    self.workspaceTabID = workspaceTabID
    self.reservePane = reservePane
    self.applySnapshot = applySnapshot
    self.focusPaneContent = focusPaneContent
    self.closePaneContent = closePaneContent
    self.recordIgnoredFocusCallback = recordIgnoredFocusCallback
    self.dispatchAction = dispatchAction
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
    for defaultTabID in defaultTabIDs {
      _ = controller.closeTab(defaultTabID)
    }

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
    installActionMediatedBonsplitRequests()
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
    dispatch(action: "pane.close", paneContentID: paneContentID)
  }

  public func requestToggleMaximizeFromBonsplitChrome(paneContentID: PaneContentID)
    -> ActionDispatchResult
  {
    dispatch(action: "pane.toggle_maximize", paneContentID: paneContentID)
  }

  private func installActionMediatedBonsplitRequests() {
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
  }

  public func updatePaneContentTitle(
    paneContentID: PaneContentID,
    titleOverride: String?
  ) {
    guard contentByID[paneContentID] != nil else {
      return
    }
    contentByID[paneContentID]?.titleOverride = titleOverride
  }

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
    return split(from: paneID, edge: .right)
  }

  public func performSplitDown(targetPaneContentID: PaneContentID) -> PaneSurfaceOperationResult {
    guard let paneID = paneID(for: targetPaneContentID) else {
      return .unavailable("pane_not_found")
    }
    return split(from: paneID, edge: .down)
  }

  public func performClose(paneContentID: PaneContentID) -> PaneSurfaceOperationResult {
    guard let tabID = tabID(for: paneContentID) else {
      return .unavailable("pane_not_found")
    }
    guard let result = closeResult(for: paneContentID) else {
      return .unavailable("pane_not_found")
    }
    switch result {
    case .closed(let closedPaneContentID, _):
      suppressCloseSync.insert(closedPaneContentID)
      defer {
        suppressCloseSync.remove(closedPaneContentID)
      }
      if !controller.closeTab(tabID) {
        return .rejected("pane_operation_rejected")
      }
      return .succeeded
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
    controller.focusPane(paneID)
    switch focusPaneContent(paneContentID) {
    case .focused, .unchanged:
      switch reconcile() {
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
    controller.focusPane(targetPaneID)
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

  private func dispatch(action: ActionID, paneContentID: PaneContentID) -> ActionDispatchResult {
    dispatchAction(
      ActionRequest(
        id: action,
        payload: [
          "workspace_tab_id": .string(workspaceTabID.rawValue),
          "pane_id": .string(paneContentID.rawValue),
        ]
      )
    )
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

    controller.focusPane(targetPaneID)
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
      controller.focusPane(targetPaneID)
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
    let reservation = reservePane()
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

  public func reconcile() -> ApplyBonsplitLayoutSnapshotResult {
    reconcile(appendingPaneContent: nil)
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
    _ = reconcile()
  }

  public func splitTabBar(_ controller: BonsplitController, didFocusPane pane: PaneID) {
    guard !isApplyingProgrammaticSplit else {
      return
    }
    focusPaneContent(for: pane)
    _ = reconcile()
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

  public func splitTabBar(
    _ controller: BonsplitController, didCloseTab tabId: TabID, fromPane pane: PaneID
  ) {
    tabIDMap[tabId] = nil
    if controller.selectedTab(inPane: pane) == nil {
      paneIDMap[pane] = nil
    }
  }

  public func splitTabBar(_ controller: BonsplitController, didClosePane paneId: PaneID) {
    paneIDMap[paneId] = nil
  }

  private func split(from paneID: PaneID, edge: PaneSplitEdge) -> PaneSurfaceOperationResult {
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
      return .rejected("pane_operation_rejected")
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

  private func reconcile(
    appendingPaneContent paneContent: PaneContentRecord?
  ) -> ApplyBonsplitLayoutSnapshotResult {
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
    }
    return result
  }

  private func currentLayoutSnapshot() -> WorkspaceTabLayoutState {
    BonsplitLayoutSnapshotConverter.snapshot(
      tree: controller.treeSnapshot(),
      geometry: controller.layoutSnapshot(),
      controller: controller,
      paneIDMap: paneIDMap,
      tabIDMap: tabIDMap,
      existingSlotRecordsByID: knownSlotRecordsByID
    )
  }

  private func focusPaneContent(for bonsplitPaneID: PaneID) {
    guard let paneContentID = selectedPaneContentID(for: bonsplitPaneID) else {
      recordIgnoredFocusCallback(nil, paneIDMap[bonsplitPaneID])
      return
    }

    _ = focusPaneContent(paneContentID)
  }

  private func closePaneContentThroughStore(_ paneContentID: PaneContentID) -> Bool {
    if suppressCloseSync.remove(paneContentID) != nil {
      return true
    }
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

  private func tabID(for paneContentID: PaneContentID) -> TabID? {
    tabIDMap.first { _, value in value == paneContentID }?.key
  }

  private func paneID(for paneContentID: PaneContentID) -> PaneID? {
    guard let tabID = tabID(for: paneContentID) else {
      return nil
    }

    return paneID(for: tabID)
  }

  private func paneID(for tabID: TabID) -> PaneID? {
    controller.allPaneIds.first(where: { paneID in
      sourceIndex(for: tabID, in: paneID) != nil
    })
  }

  private func sourceIndex(for tabID: TabID, in paneID: PaneID) -> Int? {
    controller.tabs(inPane: paneID).firstIndex { $0.id == tabID }
  }

  private func sourcePaneID(for targetSlotID: PaneSlotID) -> PaneID? {
    paneIDMap.first(where: { $0.value == targetSlotID })?.key
  }

  private func closeResult(for paneContentID: PaneContentID) -> PaneContentCloseResult? {
    guard paneID(for: paneContentID) != nil else {
      return nil
    }
    return closePaneContent(paneContentID)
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

  private func restoreController(to layoutState: WorkspaceTabLayoutState) {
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
        title: initialPaneContent.effectiveTitle,
        icon: "terminal",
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

  private func restoreTabs(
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
          title: content.effectiveTitle,
          icon: "terminal",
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

  private static let clearSharedBackdropAppearance: BonsplitConfiguration.Appearance = {
    var appearance = BonsplitConfiguration.Appearance(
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
    appearance.showSplitButtons = false
    appearance.showContextMenus = false
    return appearance
  }()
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
