import Foundation
import IbudoCore

extension WorkspaceTabStore {
  @discardableResult
  public func applyBonsplitLayoutSnapshot(
    _ snapshot: WorkspaceTabLayoutState,
    to tabID: WorkspaceTabID? = nil,
    appendingPaneContent paneContent: PaneContentRecord? = nil,
    now: Date = Date()
  ) -> ApplyBonsplitLayoutSnapshotResult {
    let targetTabID = tabID ?? selectedTabID
    guard let index = tabs.firstIndex(where: { $0.id == targetTabID }) else {
      return .tabNotFound(targetTabID)
    }

    var contentIDs = Set(tabs[index].paneContents.map(\.id))
    if let paneContent {
      contentIDs.insert(paneContent.id)
    }

    let validationResult = snapshot.validationResult(contentIDs: contentIDs)
    guard validationResult == .valid else {
      if case .invalid(let reason) = validationResult {
        return .rejected(reason)
      }
      return .rejected("invalid_layout")
    }

    let previousFocusedPaneID = tabs[index].focusState.selectedPaneContentID
    let visiblePaneContentIDs = Set(snapshot.slotRecords.flatMap(\.contentIDs))
    tabs[index].layoutState = snapshot
    if let paneContent, !tabs[index].paneContents.contains(where: { $0.id == paneContent.id }) {
      tabs[index].paneContents.append(paneContent)
    }
    tabs[index].paneContents.removeAll { !visiblePaneContentIDs.contains($0.id) }
    invalidateMissingMaximizedPane(in: &tabs[index], validPaneContentIDs: visiblePaneContentIDs)
    if let selectedPaneID = snapshot.selectedPaneContentID {
      _ = PaneFocusReducer.focus(
        selectedPaneID,
        in: tabs[index].paneContents,
        state: &tabs[index].focusState
      )
      _ = PaneFocusReducer.prune(
        in: tabs[index].paneContents,
        state: &tabs[index].focusState
      )
    } else {
      _ = PaneFocusReducer.prune(
        in: tabs[index].paneContents,
        state: &tabs[index].focusState
      )
      syncLayoutSelectionToFocusedPane(in: &tabs[index], now: now)
    }
    tabs[index].updatedAt = now
    recordFocusTransition(
      from: previousFocusedPaneID,
      to: tabs[index].focusState.selectedPaneContentID,
      in: tabs[index],
      at: now
    )
    return .applied(targetTabID)
  }

  @discardableResult
  public func selectPaneContent(
    _ paneID: PaneContentID,
    in tabID: WorkspaceTabID,
    now: Date = Date()
  ) -> PaneFocusResult {
    guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
      recordPaneFailure(
        paneID: paneID,
        tabID: tabID,
        diagnosticCode: "pane_focus_invalid_tab",
        at: now
      )
      return .tabNotFound(tabID)
    }

    let previousFocusedPaneID = tabs[index].focusState.selectedPaneContentID
    let result = PaneFocusReducer.focus(
      paneID,
      in: tabs[index].paneContents,
      state: &tabs[index].focusState
    )
    if case .focused = result {
      syncLayoutSelectionToFocusedPane(in: &tabs[index], now: now)
      tabs[index].updatedAt = now
      recordFocusTransition(from: previousFocusedPaneID, to: paneID, in: tabs[index], at: now)
    } else if case .notFound = result {
      recordPaneFailure(
        paneID: paneID,
        tab: tabs[index],
        previousFocusedPaneID: previousFocusedPaneID,
        diagnosticCode: "pane_focus_missing",
        at: now
      )
    }
    return result
  }

  @discardableResult
  public func focusPaneContent(
    _ paneID: PaneContentID,
    in tabID: WorkspaceTabID,
    now: Date = Date()
  ) -> PaneFocusResult {
    selectPaneContent(paneID, in: tabID, now: now)
  }

  public func recordIgnoredPaneFocusCallback(
    paneID: PaneContentID?,
    in tabID: WorkspaceTabID,
    selectedSlotID: PaneSlotID? = nil,
    now: Date = Date()
  ) {
    guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
      recordPaneFailure(
        paneID: paneID,
        tabID: tabID,
        selectedSlotID: selectedSlotID,
        diagnosticCode: "pane_focus_stale_callback",
        at: now
      )
      return
    }

    recordPaneFailure(
      paneID: paneID,
      tab: tabs[index],
      selectedSlotID: selectedSlotID,
      diagnosticCode: "pane_focus_stale_callback",
      at: now
    )
  }

  @discardableResult
  public func reconcileFocus(
    in tabID: WorkspaceTabID,
    now: Date = Date()
  ) -> PaneFocusResult {
    guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
      return .tabNotFound(tabID)
    }

    let previousFocusedPaneID = tabs[index].focusState.selectedPaneContentID
    let result = PaneFocusReducer.prune(
      in: tabs[index].paneContents,
      state: &tabs[index].focusState
    )
    if case .unchanged = result {
      if syncLayoutSelectionToFocusedPane(in: &tabs[index], now: now) {
        tabs[index].updatedAt = now
      }
      return result
    }
    syncLayoutSelectionToFocusedPane(in: &tabs[index], now: now)
    tabs[index].updatedAt = now
    recordFocusTransition(
      from: previousFocusedPaneID,
      to: tabs[index].focusState.selectedPaneContentID,
      in: tabs[index],
      at: now
    )
    return result
  }

  @discardableResult
  public func closePaneContent(
    _ paneID: PaneContentID,
    in tabID: WorkspaceTabID,
    now: Date = Date()
  ) -> PaneContentCloseResult {
    closePaneContent(paneID, in: tabID, allowingLastPane: false, now: now)
  }

  @discardableResult
  internal func closePaneContent(
    _ paneID: PaneContentID,
    in tabID: WorkspaceTabID,
    allowingLastPane: Bool,
    now: Date
  ) -> PaneContentCloseResult {
    guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
      return .tabNotFound(tabID)
    }
    guard tabs[index].paneContents.contains(where: { $0.id == paneID }) else {
      return .paneNotFound(paneID)
    }
    guard tabs[index].paneContents.count > 1 || allowingLastPane else {
      return .lastPaneRejected
    }

    let previousFocusedPaneID = tabs[index].focusState.selectedPaneContentID
    let closingPaneKind = tabs[index].paneContents.first { $0.id == paneID }?.kind
    let closingSlotID = tabs[index].layoutState.slotRecords
      .first { $0.contentIDs.contains(paneID) }?
      .id
    let previousLayoutOrder = tabs[index].layoutState.root.leafSlotIDs
    tabs[index].paneContents.removeAll { $0.id == paneID }
    if tabs[index].maximizedPaneContentID == paneID {
      tabs[index].maximizedPaneContentID = nil
    }
    tabs[index].layoutState.removeContent(paneID, now: now)
    restoreFocusAfterClose(
      removedPaneID: paneID,
      previousFocusedPaneID: previousFocusedPaneID,
      closingSlotID: closingSlotID,
      previousLayoutOrder: previousLayoutOrder,
      tab: &tabs[index]
    )
    syncLayoutSelectionToFocusedPane(in: &tabs[index], now: now)
    tabs[index].updatedAt = now
    recordFocusTransition(
      from: previousFocusedPaneID,
      to: tabs[index].focusState.selectedPaneContentID,
      in: tabs[index],
      at: now
    )
    paneLifecycleRecorder?.recordClose(
      paneID: paneID,
      context: lifecycleContext(
        for: paneID,
        in: tabs[index],
        paneKind: closingPaneKind,
        previousFocusedPaneID: previousFocusedPaneID
      ),
      at: now
    )
    return .closed(
      closedPaneContentID: paneID,
      selectedPaneContentID: tabs[index].focusState.selectedPaneContentID
    )
  }

  public func preflightClosePaneContent(
    _ paneID: PaneContentID,
    in tabID: WorkspaceTabID
  ) -> PaneContentCloseResult {
    guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
      return .tabNotFound(tabID)
    }
    guard tabs[index].paneContents.contains(where: { $0.id == paneID }) else {
      return .paneNotFound(paneID)
    }
    guard tabs[index].paneContents.count > 1 else {
      return .lastPaneRejected
    }
    return .closed(
      closedPaneContentID: paneID,
      selectedPaneContentID: tabs[index].focusState.selectedPaneContentID
    )
  }

  @discardableResult
  public func replacePaneContent(
    _ oldPaneID: PaneContentID,
    with newPane: PaneContentRecord,
    in tabID: WorkspaceTabID,
    now: Date = Date()
  ) -> PaneContentReplaceResult {
    guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
      return .tabNotFound(tabID)
    }
    guard let paneIndex = tabs[index].paneContents.firstIndex(where: { $0.id == oldPaneID }) else {
      return .paneNotFound(oldPaneID)
    }
    if containsPaneContentID(newPane.id, except: oldPaneID, in: tabID) {
      return .duplicatePaneContentID(newPane.id)
    }

    let previousFocusedPaneID = tabs[index].focusState.selectedPaneContentID
    let oldPaneKind = tabs[index].paneContents[paneIndex].kind
    let oldPaneWasFocused = previousFocusedPaneID == oldPaneID
    tabs[index].paneContents[paneIndex] = newPane
    tabs[index].layoutState.replaceContent(oldPaneID, with: newPane.id, now: now)

    if oldPaneWasFocused {
      _ = PaneFocusReducer.focus(
        newPane.id,
        in: tabs[index].paneContents,
        state: &tabs[index].focusState
      )
    }
    _ = PaneFocusReducer.prune(
      in: tabs[index].paneContents,
      state: &tabs[index].focusState
    )
    syncLayoutSelectionToFocusedPane(in: &tabs[index], now: now)
    tabs[index].updatedAt = now
    recordFocusTransition(
      from: previousFocusedPaneID,
      to: tabs[index].focusState.selectedPaneContentID,
      in: tabs[index],
      at: now
    )
    if oldPaneID != newPane.id {
      paneLifecycleRecorder?.recordClose(
        paneID: oldPaneID,
        context: lifecycleContext(
          for: oldPaneID,
          in: tabs[index],
          paneKind: oldPaneKind,
          previousFocusedPaneID: previousFocusedPaneID
        ),
        at: now
      )
    }
    return .replaced(oldPaneContentID: oldPaneID, newPaneContentID: newPane.id)
  }

  @discardableResult
  public func movePaneContent(
    _ paneID: PaneContentID,
    to targetSlotID: PaneSlotID,
    in tabID: WorkspaceTabID,
    now: Date = Date()
  ) -> PaneContentMoveResult {
    guard let index = tabs.firstIndex(where: { $0.id == tabID }) else {
      return .tabNotFound(tabID)
    }
    guard tabs[index].paneContents.contains(where: { $0.id == paneID }) else {
      return .paneNotFound(paneID)
    }
    guard tabs[index].layoutState.slotRecords.contains(where: { $0.id == targetSlotID }) else {
      return .slotNotFound(targetSlotID)
    }

    let previousFocusedPaneID = tabs[index].focusState.selectedPaneContentID
    tabs[index].layoutState.moveContent(paneID, to: targetSlotID, now: now)
    _ = PaneFocusReducer.prune(
      in: tabs[index].paneContents,
      state: &tabs[index].focusState
    )
    syncLayoutSelectionToFocusedPane(in: &tabs[index], now: now)
    tabs[index].updatedAt = now
    recordFocusTransition(
      from: previousFocusedPaneID,
      to: tabs[index].focusState.selectedPaneContentID,
      in: tabs[index],
      at: now
    )
    return .moved(paneContentID: paneID, targetSlotID: targetSlotID)
  }

}
