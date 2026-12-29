import Bonsplit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime

struct PaneActionTarget {
  let tabID: WorkspaceTabID?
  let paneID: PaneContentID?
  let paneIDWasRequested: Bool

  @MainActor
  static func resolve(
    request: ActionRequest,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore
  ) -> PaneActionTarget {
    let requestedTabID = payloadString("workspace_tab_id", in: request).map(
      WorkspaceTabID.init(rawValue:))
    let requestedPaneID = payloadString("pane_id", in: request).map(PaneContentID.init(rawValue:))
    return PaneActionTarget(
      tabID: requestedTabID ?? context.workspaceTab?.id ?? store.selectedTabID,
      paneID: requestedPaneID ?? context.selectedOrCurrentPane?.id
        ?? store.selectedTab?.focusState.selectedPaneContentID,
      paneIDWasRequested: requestedPaneID != nil
    )
  }

  private static func payloadString(_ key: String, in request: ActionRequest) -> String? {
    guard case .string(let value)? = request.payload[key] else {
      return nil
    }
    return value
  }
}

@MainActor
extension PaneActionHandlers {
  static let missingPaneSurface = ActionUnavailable(
    reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")

  static let invalidPaneSplitEdge = ActionUnavailable(
    reason: "Pane split edge is invalid.", diagnosticCode: "invalid_pane_split_edge")

  static func arrangementAvailability(
    request: ActionRequest,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    surfaceForTab: PaneActionSurfaceLookup
  ) -> ActionAvailability {
    let source = focusedPaneAvailability(request: request, context: context, store: store)
    guard case .available = source else { return source }
    guard let tab = targetTab(request: request, context: context, store: store),
      surfaceForTab(tab.id) != nil
    else { return .unavailable(missingPaneSurface) }
    guard request.id != "pane.reorder_in_slot" else { return .available }
    if request.id == "pane.split_with_pane", splitDropEdge(in: request) == nil {
      return .unavailable(invalidPaneSplitEdge)
    }
    guard let slot = payloadString("target_slot_id", in: request),
      tab.layoutState.slotRecords.contains(where: { $0.id.rawValue == slot })
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "Destination slot is not in the addressed workspace tab.",
          diagnosticCode: "pane_target_slot_not_found"
        ))
    }
    return .available
  }

  static func closeAvailability(
    request: ActionRequest,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    lastPaneExitPolicy: TerminalLastPaneExitPolicy = .default
  ) -> ActionAvailability {
    guard let selectedTab = targetTab(request: request, context: context, store: store) else {
      return .unavailable(
        ActionUnavailable(
          reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
      )
    }
    if case .unavailable(let unavailable) = focusedPaneAvailability(
      request: request,
      context: context,
      store: store
    ) {
      return .unavailable(unavailable)
    }
    guard
      let targetPaneID = targetPaneID(
        request: request,
        context: context,
        store: store,
        tab: selectedTab
      )
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "No focused pane is available.",
          diagnosticCode: "missing_focused_pane"
        ))
    }

    guard selectedTab.paneContents.count > 1 else {
      if canCloseSolePaneByClosingWorkspaceTab(
        paneID: targetPaneID,
        in: selectedTab,
        store: store,
        lastPaneExitPolicy: lastPaneExitPolicy
      ) {
        return .available
      }
      return .unavailable(
        ActionUnavailable(
          reason: "Cannot close the last pane.",
          diagnosticCode: "last_pane_rejected"
        ))
    }

    return .available
  }

  static func canCloseSolePaneByClosingWorkspaceTab(
    paneID: PaneContentID,
    in tab: WorkspaceTabRecord,
    store: WorkspaceTabStore,
    lastPaneExitPolicy: TerminalLastPaneExitPolicy
  ) -> Bool {
    guard store.tabs.count > 1, tab.paneContents.count == 1,
      tab.paneContents.first?.id == paneID
    else { return false }
    // Closing the floating pane closes its tab whatever the policy says.
    if tab.id == store.floatingTabID { return true }
    if case .closeWorkspaceTab = lastPaneExitPolicy { return true }
    return false
  }

  static func focusedPaneAvailability(
    request: ActionRequest,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore
  ) -> ActionAvailability {
    guard let selectedTab = targetTab(request: request, context: context, store: store) else {
      return .unavailable(
        ActionUnavailable(
          reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
      )
    }
    let requestedPaneID = payloadString("pane_id", in: request).map(PaneContentID.init(rawValue:))
    if let paneID = requestedPaneID {
      if !selectedTab.paneContents.contains(where: { $0.id == paneID }) {
        return .unavailable(
          ActionUnavailable(
            reason: "Pane was not found.",
            diagnosticCode: "pane_not_found"
          ))
      }
    } else if let paneID = context.selectedOrCurrentPane?.id,
      !selectedTab.paneContents.contains(where: { $0.id == paneID })
    {
      return .unavailable(
        ActionUnavailable(
          reason: "Pane was not found.",
          diagnosticCode: "pane_not_found"
        ))
    }
    guard
      targetPaneID(
        request: request,
        context: context,
        store: store,
        tab: selectedTab
      ) != nil
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "No focused pane is available.",
          diagnosticCode: "missing_focused_pane"
        ))
    }
    return .available
  }

  static func adjacentPaneAvailability(
    request: ActionRequest,
    direction: NavigationDirection,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionAvailability {
    adjacentTargetAvailability(
      request: request,
      context: context,
      store: store,
      surfaceForTab: surfaceForTab,
      hasTarget: { surface, paneID in
        surface.adjacentSlotID(direction: direction, from: paneID) != nil
      }
    )
  }

  static func focusPaneNavigationAvailability(
    request: ActionRequest,
    direction: NavigationDirection,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionAvailability {
    adjacentTargetAvailability(
      request: request,
      context: context,
      store: store,
      surfaceForTab: surfaceForTab,
      hasTarget: { surface, paneID in
        surface.hasAdjacentPane(direction: direction, from: paneID)
      }
    )
  }

  private static func adjacentTargetAvailability(
    request: ActionRequest,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?,
    hasTarget: (BonsplitWorkspaceTabSurface, PaneContentID) -> Bool
  ) -> ActionAvailability {
    if case .unavailable(let unavailable) = focusedPaneAvailability(
      request: request, context: context, store: store)
    {
      return .unavailable(unavailable)
    }
    guard let tab = targetTab(request: request, context: context, store: store) else {
      return .unavailable(
        ActionUnavailable(
          reason: "No workspace tab is available.",
          diagnosticCode: "missing_workspace_tab"
        ))
    }
    let tabID = tab.id
    guard let paneID = targetPaneID(request: request, context: context, store: store, tab: tab)
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "No focused pane is available.",
          diagnosticCode: "missing_focused_pane"
        ))
    }
    guard let surface = surfaceForTab(tabID) else {
      return .unavailable(
        ActionUnavailable(
          reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
      )
    }
    guard hasTarget(surface, paneID) else {
      return .unavailable(
        ActionUnavailable(
          reason: "No adjacent pane is available.",
          diagnosticCode: "pane_adjacent_target_missing"
        ))
    }
    return .available
  }

  static func focusInSlotAvailability(
    request: ActionRequest,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionAvailability {
    if case .unavailable(let unavailable) = focusedPaneAvailability(
      request: request, context: context, store: store)
    {
      return .unavailable(unavailable)
    }
    guard focusInSlotIndex(in: request) != nil else {
      return .unavailable(invalidPaneSlotIndex)
    }
    guard let tab = targetTab(request: request, context: context, store: store) else {
      return .unavailable(
        ActionUnavailable(
          reason: "No workspace tab is available.",
          diagnosticCode: "missing_workspace_tab"
        ))
    }
    guard targetPaneID(request: request, context: context, store: store, tab: tab) != nil else {
      return .unavailable(
        ActionUnavailable(
          reason: "No focused pane is available.",
          diagnosticCode: "missing_focused_pane"
        ))
    }
    guard surfaceForTab(tab.id) != nil else {
      return .unavailable(
        ActionUnavailable(
          reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
      )
    }
    return .available
  }

  static var invalidPaneSlotIndex: ActionUnavailable {
    ActionUnavailable(
      reason: "Pane slot index is invalid.",
      diagnosticCode: "invalid_pane_slot_index"
    )
  }

  /// Whether the pane has a border to move on `axis`, or for nil, whether the tab has any. A
  /// maximized pane hides them. Read from the stored layout: the palette asks for every ⌘K amount.
  static func borderAvailability(
    request: ActionRequest,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    axis: SerializedSplitAxis?
  ) -> ActionAvailability {
    if case .unavailable(let unavailable) = focusedPaneAvailability(
      request: request, context: context, store: store)
    {
      return .unavailable(unavailable)
    }
    guard let tab = targetTab(request: request, context: context, store: store),
      let paneID = targetPaneID(request: request, context: context, store: store, tab: tab),
      tab.maximizedPaneContentID == nil,
      let slot = tab.layoutState.slotRecords.first(where: { $0.contentIDs.contains(paneID) }),
      axis.map({ tab.layoutState.root.hasDivider(beside: slot.id, along: $0) })
        ?? (tab.layoutState.slotRecords.count > 1)
    else { return .unavailable(noBorderToMove) }
    return .available
  }

  static let noBorderToMove = ActionUnavailable(
    reason: "There is no border to move here.", diagnosticCode: "pane_divider_missing")

  static func maximizeAvailability(
    request: ActionRequest,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore
  ) -> ActionAvailability {
    guard let selectedTab = targetTab(request: request, context: context, store: store) else {
      return .unavailable(
        ActionUnavailable(
          reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
      )
    }
    if case .unavailable(let unavailable) = focusedPaneAvailability(
      request: request, context: context, store: store)
    {
      return .unavailable(unavailable)
    }
    guard
      let targetPaneContentID = targetPaneID(
        request: request,
        context: context,
        store: store,
        tab: selectedTab
      )
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "No focused pane is available.",
          diagnosticCode: "missing_focused_pane"
        ))
    }
    guard selectedTab.layoutState.slotRecords.count > 1 else {
      return .unavailable(
        ActionUnavailable(
          reason: "Pane maximize is not available.",
          diagnosticCode: "pane_maximize_unavailable"
        ))
    }
    guard selectedTab.paneContents.contains(where: { $0.id == targetPaneContentID }) else {
      return .unavailable(
        ActionUnavailable(
          reason: "Pane was not found.",
          diagnosticCode: "pane_not_found"
        ))
    }
    return .available
  }

  static func workspaceTabNextAvailability(
    store: WorkspaceTabStore,
    context: ActionContextSnapshot,
    direction: Int
  ) -> ActionAvailability {
    guard !store.tabs.isEmpty else {
      return .unavailable(
        ActionUnavailable(
          reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
      )
    }
    let sourceTabID = context.workspaceTab?.id ?? store.selectedTabID
    guard store.tabs.contains(where: { $0.id == sourceTabID }) else {
      return .unavailable(
        ActionUnavailable(
          reason: "Workspace tab was not found.",
          diagnosticCode: "workspace_tab_not_found"
        ))
    }

    guard store.visibleTabs.count > 1 else {
      return .unavailable(
        ActionUnavailable(
          reason: direction > 0 ? "No next workspace tab." : "No previous workspace tab.",
          diagnosticCode: direction > 0 ? "no_next_workspace_tab" : "no_previous_workspace_tab"
        ))
    }
    return .available
  }

  nonisolated static func payloadString(_ key: String, in request: ActionRequest) -> String? {
    guard case .string(let value)? = request.payload[key] else {
      return nil
    }
    return value
  }

  nonisolated static func payloadInt(_ key: String, in request: ActionRequest) -> Int? {
    guard case .number(let value)? = request.payload[key] else {
      return nil
    }
    return Int(exactly: value)
  }

  nonisolated static func focusInSlotIndex(in request: ActionRequest) -> Int? {
    guard let index = payloadInt("index", in: request),
      PaneActionPayloadConstraints.focusInSlotIndices.contains(index)
    else { return nil }
    return index
  }

  nonisolated static func splitDropEdge(in request: ActionRequest) -> PaneSplitDropEdge? {
    payloadString("edge", in: request).flatMap(PaneSplitDropEdge.init(rawValue:))
  }

  private static func targetTab(
    request: ActionRequest,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore
  ) -> WorkspaceTabRecord? {
    let requestedTabID = payloadString("workspace_tab_id", in: request).map(
      WorkspaceTabID.init(rawValue:))
    if let requestedTabID {
      return store.tabs.first(where: { $0.id == requestedTabID })
    }

    if let contextTabID = context.workspaceTab?.id,
      let targetTab = store.tabs.first(where: { $0.id == contextTabID })
    {
      return targetTab
    }

    return store.selectedTab
  }

  static func targetPaneID(
    request: ActionRequest,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    tab: WorkspaceTabRecord
  ) -> PaneContentID? {
    let requestedPaneID = payloadString("pane_id", in: request).map(PaneContentID.init(rawValue:))
    if let paneID = requestedPaneID,
      tab.paneContents.contains(where: { $0.id == paneID })
    {
      return paneID
    }

    if requestedPaneID != nil {
      return nil
    }

    if let paneID = context.selectedOrCurrentPane?.id,
      tab.paneContents.contains(where: { $0.id == paneID })
    {
      return paneID
    }

    guard let selectedPaneContentID = tab.focusState.selectedPaneContentID,
      tab.paneContents.contains(where: { $0.id == selectedPaneContentID })
    else {
      return nil
    }

    return selectedPaneContentID
  }
}
