import Bonsplit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime

@MainActor
extension PaneActionHandlers {
  static func dispatchSplitWithPane(
    request: ActionRequest,
    target: PaneActionTarget,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
    claimPaneKeyboardFocus: PaneKeyboardFocusClaimer?,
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
      return .unavailable(missingPaneSurface)
    }
    guard
      let targetSlotID = payloadString("target_slot_id", in: request).map(
        PaneSlotID.init(rawValue:))
    else {
      return paneUnavailable(
        reason: "Missing pane target slot.", diagnosticCode: "missing_pane_target_slot")
    }
    guard let edge = splitDropEdge(in: request) else {
      return .unavailable(invalidPaneSplitEdge)
    }

    switch surface.performSplitWithPane(
      paneContentID: paneID,
      targetSlotID: targetSlotID,
      edge: edge
    ) {
    case .succeeded:
      if let claimPaneKeyboardFocus {
        return remapSuccessfulPaneFocusClaim(
          claimPaneKeyboardFocus(tabID, paneID, context, .paneFocusAction),
          actionID: "pane.split_with_pane"
        )
      }
      focusRuntimeTerminalIfNeeded(
        paneID: paneID,
        tabID: tabID,
        store: store,
        terminalRuntimeRegistry: terminalRuntimeRegistry
      )
      return succeeded("pane.split_with_pane")
    case .rejected(let code):
      return paneUnavailable(reason: "Split pane was rejected.", diagnosticCode: code)
    case .unavailable(let code):
      return paneUnavailable(reason: "Split pane is unavailable.", diagnosticCode: code)
    }
  }
}
