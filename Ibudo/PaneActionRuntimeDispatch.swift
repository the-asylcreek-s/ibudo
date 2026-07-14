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

  static func dispatchClose(
    target: PaneActionTarget,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    activityEventStore: ActivityEventStore? = nil,
    lastPaneExitPolicy: TerminalLastPaneExitPolicy = .default,
    confirmation: ActionDispatchConfirmation,
    onPaneClosed: PaneClosedHandler? = nil,
    onTabClosed: WorkspaceTabClosedHandler? = nil,
    claimPaneKeyboardFocus: PaneKeyboardFocusClaimer?,
    isPaneKeyboardFocused: PaneKeyboardFocusStatusChecker?,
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
    if let tab = tabRecord(tabID, store: store),
      canCloseSolePaneByClosingWorkspaceTab(
        paneID: paneID,
        in: tab,
        store: store,
        lastPaneExitPolicy: lastPaneExitPolicy
      )
    {
      return dispatchCloseSolePaneWorkspaceTab(
        tabID: tabID,
        paneID: paneID,
        store: store,
        terminalRuntimeRegistry: terminalRuntimeRegistry,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityEventStore,
        confirmation: confirmation,
        onTabClosed: onTabClosed
      )
    }
    guard let surface = surfaceForTab(tabID) else {
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }
    if let preflightFailure = closeSurfacePreflightFailure(
      surface.preflightClose(paneContentID: paneID)
    ) {
      return preflightFailure
    }
    if let preflightFailure = closePreflightFailure(paneID: paneID, tabID: tabID, store: store) {
      return preflightFailure
    }

    let shouldDestroyTerminalAfterClose: Bool
    let closingPane = paneRecord(paneID, in: tabID, store: store)
    if let terminalRuntimeRegistry, closingPane?.kind.isTerminalLike == true {
      switch terminalRuntimeRegistry.close(paneID, reason: closeReason(for: confirmation)) {
      case .closed, .notRunning:
        shouldDestroyTerminalAfterClose = true
      case .requiresConfirmation(let prompt):
        if let activityEventStore {
          TerminalActivityEventRecorder.recordCloseConfirmationRequired(
            prompt,
            workspaceTabID: tabID,
            paneContentID: paneID,
            paneKind: closingPane?.kind ?? .terminal,
            requestedCWD: closingPane?.terminalContext?.effectiveCWD,
            activityEventStore: activityEventStore,
            runtimeTraceRecorder: runtimeTraceRecorder
          )
        }
        return .requiresConfirmation(prompt)
      case .failed(let failure):
        return .failed(
          ActionDispatchFailure(
            message: "Terminal close failed.",
            diagnostic: ActionDispatchDiagnostic(
              actionID: "pane.close",
              domain: .system,
              severity: .error,
              recovery: .retryable,
              message: "Terminal close failed.",
              diagnosticCode: failure.code.rawValue
            )
          )
        )
      }
    } else {
      shouldDestroyTerminalAfterClose = false
    }

    switch surface.performClose(paneContentID: paneID) {
    case .succeeded:
      if shouldDestroyTerminalAfterClose {
        terminalRuntimeRegistry?.destroy(paneID)
      }
      onPaneClosed?(paneID)
      if let claimPaneKeyboardFocus {
        let claimResult = claimCurrentPaneKeyboardFocusIfNeeded(
          tabID: tabID,
          context: context,
          store: store,
          claimPaneKeyboardFocus: claimPaneKeyboardFocus
        )
        claimCurrentPaneKeyboardFocusAfterCloseSettles(
          tabID: tabID,
          context: context,
          store: store,
          isPaneKeyboardFocused: isPaneKeyboardFocused,
          claimPaneKeyboardFocus: claimPaneKeyboardFocus
        )
        return remapSuccessfulPaneFocusClaim(claimResult, actionID: "pane.close")
      } else {
        focusCurrentRuntimeTerminalIfNeeded(
          tabID: tabID,
          store: store,
          terminalRuntimeRegistry: terminalRuntimeRegistry
        )
        focusCurrentRuntimeTerminalAfterCloseSettles(
          tabID: tabID,
          store: store,
          terminalRuntimeRegistry: terminalRuntimeRegistry
        )
      }
      return succeeded("pane.close")
    case .rejected(let code):
      if shouldDestroyTerminalAfterClose {
        terminalRuntimeRegistry?.cancelClose(paneID)
      }
      return .unavailable(
        ActionUnavailable(
          reason: "Close pane was rejected.",
          diagnosticCode: code
        ))
    case .unavailable(let code):
      if shouldDestroyTerminalAfterClose {
        terminalRuntimeRegistry?.cancelClose(paneID)
      }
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

  private static func dispatchCloseSolePaneWorkspaceTab(
    tabID: WorkspaceTabID,
    paneID: PaneContentID,
    store: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
    runtimeTraceRecorder: RuntimeTraceRecorder?,
    activityEventStore: ActivityEventStore?,
    confirmation: ActionDispatchConfirmation,
    onTabClosed: WorkspaceTabClosedHandler?
  ) -> ActionDispatchResult {
    guard let closingPane = paneRecord(paneID, in: tabID, store: store) else {
      return paneUnavailable(reason: "Pane was not found.", diagnosticCode: "pane_not_found")
    }

    let terminalCloseBegan: Bool
    if let terminalRuntimeRegistry, closingPane.kind.isTerminalLike {
      switch terminalRuntimeRegistry.close(paneID, reason: closeReason(for: confirmation)) {
      case .closed, .notRunning:
        terminalCloseBegan = true
      case .requiresConfirmation(let prompt):
        if let activityEventStore {
          TerminalActivityEventRecorder.recordCloseConfirmationRequired(
            prompt,
            workspaceTabID: tabID,
            paneContentID: paneID,
            paneKind: closingPane.kind,
            requestedCWD: closingPane.terminalContext?.effectiveCWD,
            activityEventStore: activityEventStore,
            runtimeTraceRecorder: runtimeTraceRecorder
          )
        }
        return .requiresConfirmation(prompt)
      case .failed(let failure):
        return .failed(
          ActionDispatchFailure(
            message: "Terminal close failed.",
            diagnostic: ActionDispatchDiagnostic(
              actionID: "pane.close",
              domain: .system,
              severity: .error,
              recovery: .retryable,
              message: "Terminal close failed.",
              diagnosticCode: failure.code.rawValue
            )
          )
        )
      }
    } else {
      terminalCloseBegan = false
    }

    let result = WorkspaceTabActionHandlers.closeWorkspaceTab(
      tabID,
      store: store,
      terminalRuntimeRegistry: terminalRuntimeRegistry,
      onTabClosed: onTabClosed
    )
    if terminalCloseBegan, case .unavailable = result {
      terminalRuntimeRegistry?.cancelClose(paneID)
    }
    return result
  }

  private static func closeSurfacePreflightFailure(
    _ result: PaneSurfaceOperationResult
  ) -> ActionDispatchResult? {
    switch result {
    case .succeeded:
      return nil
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

  private static func closePreflightFailure(
    paneID: PaneContentID,
    tabID: WorkspaceTabID,
    store: WorkspaceTabStore
  ) -> ActionDispatchResult? {
    guard let tab = store.tabs.first(where: { $0.id == tabID }) else {
      return paneUnavailable(
        reason: "No workspace tab is available.", diagnosticCode: "workspace_tab_not_found")
    }
    guard tab.paneContents.contains(where: { $0.id == paneID }) else {
      return paneUnavailable(reason: "Pane was not found.", diagnosticCode: "pane_not_found")
    }
    guard tab.paneContents.count > 1 else {
      return .unavailable(
        ActionUnavailable(
          reason: "Cannot close the last pane.",
          diagnosticCode: "last_pane_rejected"
        ))
    }
    return nil
  }

  private static func closeReason(
    for confirmation: ActionDispatchConfirmation
  ) -> TerminalCloseReason {
    switch confirmation {
    case .none:
      .userRequested
    case .confirmed(let confirmationID):
      .userConfirmed(confirmationID)
    }
  }

  private static func paneRecord(
    _ paneID: PaneContentID,
    in tabID: WorkspaceTabID,
    store: WorkspaceTabStore
  ) -> PaneContentRecord? {
    store.tabs
      .first { $0.id == tabID }?
      .paneContents
      .first { $0.id == paneID }
  }

  private static func tabRecord(
    _ tabID: WorkspaceTabID,
    store: WorkspaceTabStore
  ) -> WorkspaceTabRecord? {
    store.tabs.first { $0.id == tabID }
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

  private static func remapSuccessfulPaneFocusClaim(
    _ result: ActionDispatchResult,
    actionID: ActionID
  ) -> ActionDispatchResult {
    switch result {
    case .succeeded:
      return succeeded(actionID)
    case .unavailable, .requiresConfirmation, .failed:
      return result
    }
  }

  private static func focusRuntimeTerminalIfNeeded(
    paneID: PaneContentID,
    tabID: WorkspaceTabID,
    store: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?
  ) {
    guard let terminalRuntimeRegistry,
      paneRecord(paneID, in: tabID, store: store)?.kind.isTerminalLike == true
    else {
      return
    }

    terminalRuntimeRegistry.focus(paneID)
  }

  static func focusCurrentRuntimeTerminalIfNeeded(
    tabID: WorkspaceTabID,
    store: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?
  ) {
    guard
      let paneID = store.tabs
        .first(where: { $0.id == tabID })?
        .focusState
        .selectedPaneContentID
    else {
      return
    }

    focusRuntimeTerminalIfNeeded(
      paneID: paneID,
      tabID: tabID,
      store: store,
      terminalRuntimeRegistry: terminalRuntimeRegistry
    )
  }

  private static func currentSelectedPaneID(
    in tabID: WorkspaceTabID,
    store: WorkspaceTabStore
  ) -> PaneContentID? {
    store.tabs
      .first(where: { $0.id == tabID })?
      .focusState
      .selectedPaneContentID
  }

  private static func claimCurrentPaneKeyboardFocusIfNeeded(
    tabID: WorkspaceTabID,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    claimPaneKeyboardFocus: PaneKeyboardFocusClaimer
  ) -> ActionDispatchResult {
    guard let paneID = currentSelectedPaneID(in: tabID, store: store) else {
      return succeeded("pane.focus")
    }
    return claimPaneKeyboardFocus(tabID, paneID, context, .paneFocusAction)
  }

  private static func claimCurrentPaneKeyboardFocusAfterCloseSettles(
    tabID: WorkspaceTabID,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    isPaneKeyboardFocused: PaneKeyboardFocusStatusChecker?,
    claimPaneKeyboardFocus: @escaping PaneKeyboardFocusClaimer
  ) {
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        guard let paneID = currentSelectedPaneID(in: tabID, store: store) else {
          return
        }
        if isPaneKeyboardFocused?(tabID, paneID, context) == true {
          return
        }
        _ = claimCurrentPaneKeyboardFocusIfNeeded(
          tabID: tabID,
          context: context,
          store: store,
          claimPaneKeyboardFocus: claimPaneKeyboardFocus
        )
      }
    }
  }

  private static func focusCurrentRuntimeTerminalAfterCloseSettles(
    tabID: WorkspaceTabID,
    store: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?
  ) {
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        focusCurrentRuntimeTerminalIfNeeded(
          tabID: tabID,
          store: store,
          terminalRuntimeRegistry: terminalRuntimeRegistry
        )
      }
    }
  }

  static func dispatchFocus(
    target: PaneActionTarget,
    store: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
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
      focusRuntimeTerminalIfNeeded(
        paneID: paneID,
        tabID: tabID,
        store: store,
        terminalRuntimeRegistry: terminalRuntimeRegistry
      )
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

  static func dispatchFocusInSlot(
    request: ActionRequest,
    target: PaneActionTarget,
    store: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) -> ActionDispatchResult {
    guard let index = focusInSlotIndex(in: request) else {
      return .unavailable(invalidPaneSlotIndex)
    }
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

    switch surface.performFocusInSlot(index: index, from: paneID) {
    case .succeeded:
      focusCurrentRuntimeTerminalIfNeeded(
        tabID: tabID,
        store: store,
        terminalRuntimeRegistry: terminalRuntimeRegistry
      )
      return succeeded("pane.focus_in_slot")
    case .rejected(let code):
      return .unavailable(
        ActionUnavailable(
          reason: "Focus pane in slot was rejected.",
          diagnosticCode: code
        ))
    case .unavailable(let code):
      return paneUnavailable(reason: "Focus pane in slot is unavailable.", diagnosticCode: code)
    }
  }

  static func dispatchFocusAdjacent(
    direction: NavigationDirection,
    target: PaneActionTarget,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
    navigationBroker: ToolPaneNavigationBroker?,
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

    if let navigationBroker {
      return navigationBroker.focusAdjacent(
        direction: direction,
        tabID: tabID,
        paneID: paneID,
        context: context,
        store: store,
        surface: surface
      )
    }

    switch surface.performFocusAdjacent(direction: direction, from: paneID) {
    case .succeeded:
      focusCurrentRuntimeTerminalIfNeeded(
        tabID: tabID,
        store: store,
        terminalRuntimeRegistry: terminalRuntimeRegistry
      )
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
    context: ActionContextSnapshot,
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

    switch surface.performMove(direction: direction, paneContentID: paneID) {
    case .succeeded:
      if let claimPaneKeyboardFocus {
        return remapSuccessfulPaneFocusClaim(
          claimPaneKeyboardFocus(tabID, paneID, context, .paneFocusAction),
          actionID: adjacentActionID(for: "pane.move", direction: direction)
        )
      }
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
      return paneUnavailable(
        reason: "Pane surface is not available.", diagnosticCode: "missing_pane_surface")
    }
    guard let targetIndex = payloadInt("target_index", in: request) else {
      return paneUnavailable(
        reason: "Missing pane reorder target index.", diagnosticCode: "missing_pane_target_index")
    }

    switch surface.performReorderInSlot(paneContentID: paneID, targetIndex: targetIndex) {
    case .succeeded:
      if let claimPaneKeyboardFocus {
        return remapSuccessfulPaneFocusClaim(
          claimPaneKeyboardFocus(tabID, paneID, context, .paneFocusAction),
          actionID: "pane.reorder_in_slot"
        )
      }
      focusRuntimeTerminalIfNeeded(
        paneID: paneID,
        tabID: tabID,
        store: store,
        terminalRuntimeRegistry: terminalRuntimeRegistry
      )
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
      if let claimPaneKeyboardFocus {
        return remapSuccessfulPaneFocusClaim(
          claimPaneKeyboardFocus(tabID, paneID, context, .paneFocusAction),
          actionID: "pane.move_to_slot"
        )
      }
      focusRuntimeTerminalIfNeeded(
        paneID: paneID,
        tabID: tabID,
        store: store,
        terminalRuntimeRegistry: terminalRuntimeRegistry
      )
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

  static func dispatchRename(
    request: ActionRequest,
    target: PaneActionTarget,
    store: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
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
      refreshPanePresentation(
        paneID,
        store: store,
        terminalRuntimeRegistry: terminalRuntimeRegistry
      )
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
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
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
      refreshPanePresentation(
        paneID,
        store: store,
        terminalRuntimeRegistry: terminalRuntimeRegistry
      )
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

  private static func refreshPanePresentation(
    _ paneID: PaneContentID,
    store: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?
  ) {
    guard let location = store.terminalPaneLocation(for: paneID) else {
      return
    }
    terminalRuntimeRegistry?.updatePanePresentation(
      for: paneID,
      titleSource: location.titleSource,
      hasUserTitleOverride: location.hasUserTitleOverride
    )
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
    offset: Int,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
    claimPaneKeyboardFocus: PaneKeyboardFocusClaimer?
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
    let targetTabID = store.tabs[targetIndex].id
    let actionID = ActionID(offset > 0 ? "workspace_tab.next" : "workspace_tab.previous")
    _ = store.selectTab(targetTabID)
    if let claimPaneKeyboardFocus {
      return remapSuccessfulPaneFocusClaim(
        claimCurrentPaneKeyboardFocusIfNeeded(
          tabID: targetTabID,
          context: context,
          store: store,
          claimPaneKeyboardFocus: claimPaneKeyboardFocus
        ),
        actionID: actionID
      )
    }
    focusCurrentRuntimeTerminalIfNeeded(
      tabID: targetTabID,
      store: store,
      terminalRuntimeRegistry: terminalRuntimeRegistry
    )
    return succeeded(actionID)
  }

  static func selectIndexedTab(
    store: WorkspaceTabStore,
    request: ActionRequest,
    context: ActionContextSnapshot,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
    claimPaneKeyboardFocus: PaneKeyboardFocusClaimer?
  ) -> ActionDispatchResult {
    switch WorkspaceTabGotoTarget.resolve(request: request, tabs: store.tabs) {
    case .success(let targetTab):
      _ = store.selectTab(targetTab.id)
      if let claimPaneKeyboardFocus {
        return remapSuccessfulPaneFocusClaim(
          claimCurrentPaneKeyboardFocusIfNeeded(
            tabID: targetTab.id,
            context: context,
            store: store,
            claimPaneKeyboardFocus: claimPaneKeyboardFocus
          ),
          actionID: "workspace_tab.goto"
        )
      }
      focusCurrentRuntimeTerminalIfNeeded(
        tabID: targetTab.id,
        store: store,
        terminalRuntimeRegistry: terminalRuntimeRegistry
      )
      return succeeded("workspace_tab.goto")
    case .failure(let unavailable):
      return .unavailable(unavailable)
    }
  }

}
