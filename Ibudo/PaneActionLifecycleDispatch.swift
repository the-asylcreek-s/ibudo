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
  static func dispatchNewTerminal(
    target: PaneActionTarget,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    terminalRuntimeBootstrap: TerminalRuntimeBootstrap?,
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

    let newPaneID = SessionPersistenceCoordinator.replayID("new_pane_id").map { PaneContentID($0) }
    let result: WorkspaceTabLocalTerminalCreateResult
    if let surface = surfaceForTab(tabID),
      let pane = store.reserveLocalTerminalPaneContent(
        inheritingFrom: paneID,
        in: tabID, paneID: newPaneID
      )
    {
      switch surface.performAppendPaneContent(pane) {
      case .succeeded:
        result = .created(pane.id)
      case .unavailable(let reason), .rejected(let reason):
        result = .layoutRejected(reason)
      }
    } else {
      result = store.createLocalTerminalPane(inheritingFrom: paneID, in: tabID, paneID: newPaneID)
    }

    switch result {
    case .created(let createdPaneID):
      if let pane = paneRecord(createdPaneID, in: tabID, store: store) {
        terminalRuntimeBootstrap?.prepare(pane, in: tabID)
      }
      if let claimPaneKeyboardFocus {
        return remapSuccessfulPaneFocusClaim(
          claimPaneKeyboardFocus(tabID, createdPaneID, context, .paneFocusAction),
          actionID: "terminal.new_pane"
        )
      }
      return succeeded("terminal.new_pane")
    case .tabNotFound:
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "missing_workspace_tab")
    case .layoutRejected(let reason):
      return paneUnavailable(
        reason: "New terminal pane was rejected.", diagnosticCode: reason)
    }
  }

  static func dispatchSplitRight(
    target: PaneActionTarget,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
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
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }

    let previousPaneIDs = paneContentIDs(in: tabID, store: store)
    switch surface.performSplitRight(targetPaneContentID: paneID) {
    case .succeeded:
      if let claimPaneKeyboardFocus,
        let focusPaneID = createdPaneContentID(
          in: tabID,
          previousPaneIDs: previousPaneIDs,
          store: store
        )
      {
        return remapSuccessfulPaneFocusClaim(
          claimPaneKeyboardFocus(tabID, focusPaneID, context, .paneFocusAction),
          actionID: "pane.split_right"
        )
      }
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
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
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
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }

    let previousPaneIDs = paneContentIDs(in: tabID, store: store)
    switch surface.performSplitDown(targetPaneContentID: paneID) {
    case .succeeded:
      if let claimPaneKeyboardFocus,
        let focusPaneID = createdPaneContentID(
          in: tabID,
          previousPaneIDs: previousPaneIDs,
          store: store
        )
      {
        return remapSuccessfulPaneFocusClaim(
          claimPaneKeyboardFocus(tabID, focusPaneID, context, .paneFocusAction),
          actionID: "pane.split_down"
        )
      }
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

  private static func paneContentIDs(
    in tabID: WorkspaceTabID,
    store: WorkspaceTabStore
  ) -> Set<PaneContentID> {
    Set(store.tabs.first { $0.id == tabID }?.paneContents.map(\.id) ?? [])
  }

  private static func createdPaneContentID(
    in tabID: WorkspaceTabID,
    previousPaneIDs: Set<PaneContentID>,
    store: WorkspaceTabStore
  ) -> PaneContentID? {
    store.tabs
      .first { $0.id == tabID }?
      .paneContents
      .map(\.id)
      .first { !previousPaneIDs.contains($0) }
  }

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
