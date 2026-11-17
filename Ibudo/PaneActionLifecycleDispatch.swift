import Bonsplit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime

private enum PaneTerminalClosePreparation {
  case proceed(shouldDestroyTerminalAfterClose: Bool)
  case result(ActionDispatchResult)
}

@MainActor
private struct PaneCloseLifecycleContext {
  let tabID: WorkspaceTabID
  let paneID: PaneContentID
  let actionContext: ActionContextSnapshot
  let store: WorkspaceTabStore
  let terminalRuntimeRegistry: TerminalRuntimeRegistry?
  let runtimeTraceRecorder: RuntimeTraceRecorder?
  let activityEventStore: ActivityEventStore?
  let confirmation: ActionDispatchConfirmation
  let closingPane: PaneContentRecord?
  let onPaneClosed: PaneClosedHandler?
  let claimPaneKeyboardFocus: PaneKeyboardFocusClaimer?
  let isPaneKeyboardFocused: PaneKeyboardFocusStatusChecker?
}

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

    let result: WorkspaceTabLocalTerminalCreateResult
    if let surface = surfaceForTab(tabID),
      let pane = store.reserveLocalTerminalPaneContent(
        inheritingFrom: paneID,
        in: tabID
      )
    {
      switch surface.performAppendPaneContent(pane) {
      case .succeeded:
        result = .created(pane.id)
      case .unavailable(let reason), .rejected(let reason):
        result = .layoutRejected(reason)
      }
    } else {
      result = store.createLocalTerminalPane(inheritingFrom: paneID, in: tabID)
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

  static func dispatchClose(
    target: PaneActionTarget,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    activityEventStore: ActivityEventStore? = nil,
    lastPaneExitPolicy: TerminalLastPaneExitPolicy = .default,
    confirmation: ActionDispatchConfirmation,
    managedSSHPaneIDs: Set<PaneContentID> = [],
    preflightOnly: Bool = false,
    managedSSHCloseAcknowledged: Bool = false,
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
    if !preflightOnly, !managedSSHCloseAcknowledged,
      store.managedSSHCloseState.coveredPaneIDs.contains(paneID)
    {
      return succeeded("pane.close")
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
        managedSSHPaneIDs: managedSSHPaneIDs,
        preflightOnly: preflightOnly,
        managedSSHCloseAcknowledged: managedSSHCloseAcknowledged,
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

    let closeContext = PaneCloseLifecycleContext(
      tabID: tabID,
      paneID: paneID,
      actionContext: context,
      store: store,
      terminalRuntimeRegistry: terminalRuntimeRegistry,
      runtimeTraceRecorder: runtimeTraceRecorder,
      activityEventStore: activityEventStore,
      confirmation: confirmation,
      closingPane: paneRecord(paneID, in: tabID, store: store),
      onPaneClosed: onPaneClosed,
      claimPaneKeyboardFocus: claimPaneKeyboardFocus,
      isPaneKeyboardFocused: isPaneKeyboardFocused
    )
    let shouldDestroyTerminalAfterClose: Bool
    switch prepareTerminalClose(closeContext) {
    case .proceed(let shouldDestroy):
      shouldDestroyTerminalAfterClose = shouldDestroy
    case .result(let result):
      return result
    }

    if preflightOnly { return succeeded("pane.close") }
    let managedPaneIDs = managedSSHPaneIDs.union(
      ManagedSSHExplicitClose.persistedPaneIDs(in: [closeContext.closingPane].compactMap { $0 }))
    if !managedSSHCloseAcknowledged && !managedPaneIDs.isEmpty {
      return ManagedSSHExplicitClose.failure(actionID: "pane.close")
    }
    return completePaneClose(
      surface.performClose(paneContentID: paneID),
      context: closeContext,
      shouldDestroyTerminalAfterClose: shouldDestroyTerminalAfterClose
    )
  }

  static func dispatchCloseAcknowledged(
    target: PaneActionTarget,
    context: ActionContextSnapshot,
    store: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    activityEventStore: ActivityEventStore? = nil,
    lastPaneExitPolicy: TerminalLastPaneExitPolicy = .default,
    confirmation: ActionDispatchConfirmation = .none,
    managedSSHPaneIDs: Set<PaneContentID>,
    closeManagedSSH: (@MainActor (Set<PaneContentID>) async throws -> Void)?,
    isContextCurrent: @MainActor () -> Bool = { true },
    execute: ActionDispatchExecutor = { $0() },
    onPaneClosed: PaneClosedHandler? = nil,
    onTabClosed: WorkspaceTabClosedHandler? = nil,
    claimPaneKeyboardFocus: PaneKeyboardFocusClaimer? = nil,
    isPaneKeyboardFocused: PaneKeyboardFocusStatusChecker? = nil,
    surfaceForTab: @escaping @MainActor (WorkspaceTabID) -> BonsplitWorkspaceTabSurface?
  ) async -> ActionDispatchResult {
    let tab = target.tabID.flatMap { tabRecord($0, store: store) }
    let pane = target.paneID.flatMap { paneID in tab?.paneContents.first { $0.id == paneID } }
    let managedPaneIDs = managedSSHPaneIDs.union(
      ManagedSSHExplicitClose.persistedPaneIDs(in: [pane].compactMap { $0 }))
    let dispatch: @MainActor @Sendable (Bool, Bool) -> ActionDispatchResult = {
      preflightOnly, acknowledged in
      dispatchClose(
        target: target, context: context, store: store,
        terminalRuntimeRegistry: terminalRuntimeRegistry,
        runtimeTraceRecorder: runtimeTraceRecorder, activityEventStore: activityEventStore,
        lastPaneExitPolicy: lastPaneExitPolicy, confirmation: confirmation,
        managedSSHPaneIDs: managedPaneIDs, preflightOnly: preflightOnly,
        managedSSHCloseAcknowledged: acknowledged,
        onPaneClosed: onPaneClosed, onTabClosed: onTabClosed,
        claimPaneKeyboardFocus: claimPaneKeyboardFocus,
        isPaneKeyboardFocused: isPaneKeyboardFocused, surfaceForTab: surfaceForTab)
    }
    let closeState = store.managedSSHCloseState
    let targets = Set([target.paneID].compactMap { $0 })
    guard closeState.coveredPaneIDs.isDisjoint(with: targets) else {
      return succeeded("pane.close")
    }
    let scope: ManagedSSHCloseState.Scope? = target.paneID.map { paneID in
      if let tab, canCloseSolePaneByClosingWorkspaceTab(
        paneID: paneID, in: tab, store: store, lastPaneExitPolicy: lastPaneExitPolicy
      ) {
        return .tab(tab.id)
      }
      return .pane(paneID)
    }
    if let scope { closeState.begin(scope, covering: targets, managedPaneIDs: managedPaneIDs) }
    defer {
      if let scope { closeState.end(scope, covering: targets, managedPaneIDs: managedPaneIDs) }
    }
    let preflight = execute { dispatch(!managedPaneIDs.isEmpty, false) }
    guard !managedPaneIDs.isEmpty, case .succeeded = preflight else { return preflight }
    guard let closeManagedSSH,
      let tab = store.tabs.first(where: { $0.id == target.tabID })
    else { return ManagedSSHExplicitClose.failure(actionID: "pane.close") }
    let selectedTabID = store.selectedTabID
    do {
      try Task.checkCancellation()
      try await closeManagedSSH(managedPaneIDs)
      try Task.checkCancellation()
    } catch {
      return ManagedSSHExplicitClose.failure(actionID: "pane.close", error: error)
    }
    guard isContextCurrent(), selectedTabID == store.selectedTabID,
      ManagedSSHExplicitClose.layoutIsCurrent(tab, in: store)
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "Pane context changed while closing.", diagnosticCode: "stale_pane_close"))
    }
    return execute { dispatch(false, true) }
  }

  private static func completePaneClose(
    _ result: PaneSurfaceOperationResult,
    context: PaneCloseLifecycleContext,
    shouldDestroyTerminalAfterClose: Bool
  ) -> ActionDispatchResult {
    switch result {
    case .succeeded:
      if shouldDestroyTerminalAfterClose {
        _ = context.terminalRuntimeRegistry?.commitUserClose(context.paneID)
        context.terminalRuntimeRegistry?.destroy(context.paneID)
      }
      context.onPaneClosed?(context.paneID)
      if let claimPaneKeyboardFocus = context.claimPaneKeyboardFocus {
        let claimResult = claimCurrentPaneKeyboardFocusIfNeeded(
          tabID: context.tabID,
          context: context.actionContext,
          store: context.store,
          claimPaneKeyboardFocus: claimPaneKeyboardFocus
        )
        claimCurrentPaneKeyboardFocusAfterCloseSettles(
          tabID: context.tabID,
          context: context.actionContext,
          store: context.store,
          isPaneKeyboardFocused: context.isPaneKeyboardFocused,
          claimPaneKeyboardFocus: claimPaneKeyboardFocus
        )
        return remapSuccessfulPaneFocusClaim(claimResult, actionID: "pane.close")
      } else {
        focusCurrentRuntimeTerminalIfNeeded(
          tabID: context.tabID,
          store: context.store,
          terminalRuntimeRegistry: context.terminalRuntimeRegistry
        )
        focusCurrentRuntimeTerminalAfterCloseSettles(
          tabID: context.tabID,
          store: context.store,
          terminalRuntimeRegistry: context.terminalRuntimeRegistry
        )
      }
      return succeeded("pane.close")
    case .rejected(let code):
      if shouldDestroyTerminalAfterClose {
        context.terminalRuntimeRegistry?.resetUserClosePreflight(context.paneID)
      }
      return .unavailable(
        ActionUnavailable(
          reason: "Close pane was rejected.",
          diagnosticCode: code
        ))
    case .unavailable(let code):
      if shouldDestroyTerminalAfterClose {
        context.terminalRuntimeRegistry?.resetUserClosePreflight(context.paneID)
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

  private static func prepareTerminalClose(
    _ context: PaneCloseLifecycleContext
  ) -> PaneTerminalClosePreparation {
    if let terminalRuntimeRegistry = context.terminalRuntimeRegistry,
      context.closingPane?.kind.isTerminalLike == true
    {
      if case .none = context.confirmation {
        terminalRuntimeRegistry.resetUserClosePreflight(context.paneID)
      }
      switch terminalRuntimeRegistry.preflightUserClose(
        context.paneID,
        reason: closeReason(for: context.confirmation)
      ) {
      case .closed, .notRunning:
        return .proceed(shouldDestroyTerminalAfterClose: true)
      case .requiresConfirmation(let prompt):
        if let activityEventStore = context.activityEventStore {
          TerminalActivityEventRecorder.recordCloseConfirmationRequired(
            prompt,
            workspaceTabID: context.tabID,
            paneContentID: context.paneID,
            paneKind: context.closingPane?.kind ?? .terminal,
            requestedCWD: context.closingPane?.terminalContext?.effectiveCWD,
            activityEventStore: activityEventStore,
            runtimeTraceRecorder: context.runtimeTraceRecorder
          )
        }
        return .result(.requiresConfirmation(prompt))
      case .failed(let failure):
        return .result(
          .failed(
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
          ))
      }
    }
    return .proceed(shouldDestroyTerminalAfterClose: false)
  }

  private static func dispatchCloseSolePaneWorkspaceTab(
    tabID: WorkspaceTabID,
    paneID: PaneContentID,
    store: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry?,
    runtimeTraceRecorder: RuntimeTraceRecorder?,
    activityEventStore: ActivityEventStore?,
    confirmation: ActionDispatchConfirmation,
    managedSSHPaneIDs: Set<PaneContentID>,
    preflightOnly: Bool,
    managedSSHCloseAcknowledged: Bool,
    onTabClosed: WorkspaceTabClosedHandler?
  ) -> ActionDispatchResult {
    guard let closingPane = paneRecord(paneID, in: tabID, store: store) else {
      return paneUnavailable(reason: "Pane was not found.", diagnosticCode: "pane_not_found")
    }

    let result = WorkspaceTabActionHandlers.closeWorkspaceTab(
      tabID,
      store: store,
      terminalRuntimeRegistry: terminalRuntimeRegistry,
      confirmation: confirmation,
      onTabClosed: onTabClosed,
      managedSSHPaneIDs: managedSSHPaneIDs,
      preflightOnly: preflightOnly,
      managedSSHCloseAcknowledged: managedSSHCloseAcknowledged
    )
    if case .requiresConfirmation(let prompt) = result, let activityEventStore {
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
}
