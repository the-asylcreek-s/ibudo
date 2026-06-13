import Bonsplit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

@MainActor
extension PaneActionHandlers {
  static func dispatchSplitRight(
    target: PaneActionTarget,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }

    switch surface.performSplitRight(targetPaneContentID: paneID) {
    case .succeeded:
      return succeeded("pane.split_right")
    case .rejected(let code):
      return .unavailable(
        ActionUnavailable(
          reason: "Split pane was rejected.",
          diagnosticCode: code
        ))
    case .unavailable(let code):
      return paneUnavailable(reason: "Split pane is unavailable.", diagnosticCode: code)
    }
  }

  static func dispatchSplitDown(
    target: PaneActionTarget,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }

    switch surface.performSplitDown(targetPaneContentID: paneID) {
    case .succeeded:
      return succeeded("pane.split_down")
    case .rejected(let code):
      return .unavailable(
        ActionUnavailable(
          reason: "Split pane was rejected.",
          diagnosticCode: code
        ))
    case .unavailable(let code):
      return paneUnavailable(reason: "Split pane is unavailable.", diagnosticCode: code)
    }
  }

  static func dispatchClose(
    target: PaneActionTarget,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }

    switch surface.performClose(paneContentID: paneID) {
    case .succeeded:
      return succeeded("pane.close")
    case .rejected(let code):
      return .unavailable(
        ActionUnavailable(
          reason: "Close pane was rejected.",
          diagnosticCode: code
        ))
    case .unavailable(let code):
      switch code {
      case "last_pane_rejected":
        return .unavailable(
          ActionUnavailable(
            reason: "Cannot close the last pane.",
            diagnosticCode: code
          ))
      default:
        return paneUnavailable(reason: "Close pane is unavailable.", diagnosticCode: code)
      }
    }
  }

  static func dispatchFocus(
    target: PaneActionTarget,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }

    switch surface.performFocus(paneContentID: paneID) {
    case .succeeded:
      return succeeded("pane.focus")
    case .rejected(let code):
      return .unavailable(
        ActionUnavailable(
          reason: "Focus pane was rejected.",
          diagnosticCode: code
        ))
    case .unavailable(let code):
      return paneUnavailable(reason: "Focus pane is unavailable.", diagnosticCode: code)
    }
  }

  static func dispatchFocusAdjacent(
    direction: NavigationDirection,
    target: PaneActionTarget,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }

    switch surface.performFocusAdjacent(direction: direction, from: paneID) {
    case .succeeded:
      return succeeded(adjacentActionID(for: "pane.focus", direction: direction))
    case .rejected(let code):
      return paneUnavailable(reason: "Focus adjacent pane was rejected.", diagnosticCode: code)
    case .unavailable(let code):
      return paneUnavailable(reason: "No adjacent pane is available.", diagnosticCode: code)
    }
  }

  static func dispatchMoveAdjacent(
    direction: NavigationDirection,
    target: PaneActionTarget,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }

    switch surface.performMove(direction: direction, paneContentID: paneID) {
    case .succeeded:
      return succeeded(adjacentActionID(for: "pane.move", direction: direction))
    case .rejected(let code):
      return paneUnavailable(reason: "Move adjacent pane was rejected.", diagnosticCode: code)
    case .unavailable(let code):
      return paneUnavailable(reason: "No adjacent pane is available.", diagnosticCode: code)
    }
  }

  static func dispatchReorderInSlot(
    request: ActionRequest,
    target: PaneActionTarget,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }
    guard let targetIndex = payloadInt("target_index", in: request) else {
      return paneUnavailable(
        reason: "Missing pane reorder target index.", diagnosticCode: "missing_pane_target_index")
    }

    switch surface.performReorderInSlot(paneContentID: paneID, targetIndex: targetIndex) {
    case .succeeded:
      return succeeded("pane.reorder_in_slot")
    case .rejected(let code):
      return paneUnavailable(reason: "Reorder pane was rejected.", diagnosticCode: code)
    case .unavailable(let code):
      return paneUnavailable(reason: "Reorder pane is unavailable.", diagnosticCode: code)
    }
  }

  static func dispatchMoveToSlot(
    request: ActionRequest,
    target: PaneActionTarget,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }
    guard
      let targetSlotID = payloadString("target_slot_id", in: request).map(
        PaneSlotID.init(rawValue:))
    else {
      return paneUnavailable(
        reason: "Missing pane target slot.", diagnosticCode: "missing_pane_target_slot")
    }
    let targetIndex = payloadInt("target_index", in: request)

    switch surface.performMoveToSlot(
      paneContentID: paneID,
      targetSlotID: targetSlotID,
      targetIndex: targetIndex
    ) {
    case .succeeded:
      return succeeded("pane.move_to_slot")
    case .rejected(let code):
      return paneUnavailable(reason: "Move pane was rejected.", diagnosticCode: code)
    case .unavailable(let code):
      return paneUnavailable(reason: "Move pane is unavailable.", diagnosticCode: code)
    }
  }

  static func dispatchSplitWithPane(
    request: ActionRequest,
    target: PaneActionTarget,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }
    guard
      let targetSlotID = payloadString("target_slot_id", in: request).map(
        PaneSlotID.init(rawValue:))
    else {
      return paneUnavailable(
        reason: "Missing pane target slot.", diagnosticCode: "missing_pane_target_slot")
    }
    guard let edge = payloadString("edge", in: request).flatMap(PaneSplitDropEdge.init(rawValue:))
    else {
      return paneUnavailable(
        reason: "Missing pane split edge.", diagnosticCode: "invalid_pane_split_edge")
    }

    switch surface.performSplitWithPane(
      paneContentID: paneID,
      targetSlotID: targetSlotID,
      edge: edge
    ) {
    case .succeeded:
      return succeeded("pane.split_with_pane")
    case .rejected(let code):
      return paneUnavailable(reason: "Split pane was rejected.", diagnosticCode: code)
    case .unavailable(let code):
      return paneUnavailable(reason: "Split pane is unavailable.", diagnosticCode: code)
    }
  }

  static func dispatchRename(
    request: ActionRequest,
    target: PaneActionTarget,
    store: WorkspaceTabStore,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard
      let title = payloadString("title", in: request)?.trimmingCharacters(
        in: .whitespacesAndNewlines)
    else {
      return paneUnavailable(reason: "Missing pane title.", diagnosticCode: "missing_pane_title")
    }
    guard !title.isEmpty else {
      return paneUnavailable(
        reason: "Pane title cannot be empty.", diagnosticCode: "invalid_pane_title")
    }

    switch store.renamePaneContent(paneID, in: tabID, title: title) {
    case .renamed, .cleared:
      surfaceForTab(tabID)?.updatePaneContentTitle(paneContentID: paneID, titleOverride: title)
      return succeeded("pane.rename")
    case .invalidTitle:
      return paneUnavailable(
        reason: "Pane title cannot be empty.", diagnosticCode: "invalid_pane_title")
    case .tabNotFound:
      return paneUnavailable(
        reason: "Workspace tab was not found.", diagnosticCode: "workspace_tab_not_found")
    case .paneNotFound:
      return paneUnavailable(reason: "Pane was not found.", diagnosticCode: "pane_not_found")
    }
  }

  static func dispatchClearTitle(
    target: PaneActionTarget,
    store: WorkspaceTabStore,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }

    switch store.clearPaneContentTitle(paneID, in: tabID) {
    case .cleared, .renamed:
      surfaceForTab(tabID)?.updatePaneContentTitle(paneContentID: paneID, titleOverride: nil)
      return succeeded("pane.clear_title")
    case .invalidTitle:
      return paneUnavailable(
        reason: "Pane title cannot be empty.", diagnosticCode: "invalid_pane_title")
    case .tabNotFound:
      return paneUnavailable(
        reason: "Workspace tab was not found.", diagnosticCode: "workspace_tab_not_found")
    case .paneNotFound:
      return paneUnavailable(reason: "Pane was not found.", diagnosticCode: "pane_not_found")
    }
  }

  static func dispatchToggleMaximize(
    target: PaneActionTarget,
    store: WorkspaceTabStore,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let tabID = target.tabID else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }
    guard let paneID = target.paneID else {
      return paneUnavailable(
        reason: "No focused pane is available.", diagnosticCode: "missing_focused_pane")
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }

    switch surface.performToggleMaximize(paneContentID: paneID) {
    case .succeeded:
      switch store.toggleMaximizedPane(paneID, in: tabID) {
      case .maximized, .restored:
        return succeeded("pane.toggle_maximize")
      case .unavailableSinglePane:
        _ = surface.performToggleMaximize(paneContentID: paneID)
        return paneUnavailable(
          reason: "Pane maximize is not available.", diagnosticCode: "pane_maximize_unavailable")
      case .tabNotFound:
        _ = surface.performToggleMaximize(paneContentID: paneID)
        return paneUnavailable(
          reason: "Workspace tab was not found.", diagnosticCode: "workspace_tab_not_found")
      case .paneNotFound:
        _ = surface.performToggleMaximize(paneContentID: paneID)
        return paneUnavailable(reason: "Pane was not found.", diagnosticCode: "pane_not_found")
      }
    case .rejected(let code):
      return paneUnavailable(reason: "Pane maximize was rejected.", diagnosticCode: code)
    case .unavailable(let code):
      return paneUnavailable(reason: "Pane maximize is not available.", diagnosticCode: code)
    }
  }

  static func selectAdjacentTab(
    store: WorkspaceTabStore,
    context: ActionContextSnapshot,
    offset: Int
  ) -> ActionDispatchResult {
    guard !store.tabs.isEmpty else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    }

    let sourceTabID = context.workspaceTab?.id ?? store.selectedTabID
    guard let selectedIndex = store.tabs.firstIndex(where: { $0.id == sourceTabID }) else {
      return paneUnavailable(
        reason: "Workspace tab was not found.",
        diagnosticCode: "workspace_tab_not_found"
      )
    }

    guard store.tabs.count > 1 else {
      return paneUnavailable(
        reason: offset > 0 ? "No next workspace tab." : "No previous workspace tab.",
        diagnosticCode: offset > 0 ? "no_next_workspace_tab" : "no_previous_workspace_tab"
      )
    }

    let targetIndex = (selectedIndex + offset + store.tabs.count) % store.tabs.count
    _ = store.selectTab(store.tabs[targetIndex].id)
    return succeeded(offset > 0 ? "workspace_tab.next" : "workspace_tab.previous")
  }

}
