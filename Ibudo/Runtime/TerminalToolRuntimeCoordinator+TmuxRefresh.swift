import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoTerminalRuntime

extension IbudoRuntime {
  func refreshFocusedTmuxTerminalContext(now: Date? = nil) async {
    await terminalToolRuntimeCoordinator.refreshFocusedTmuxTerminalContext(now: now)
  }

  func waitForPendingTmuxWork() async {
    await terminalToolRuntimeCoordinator.waitForPendingTmuxWork()
  }

  func beginCwdSensitiveTmuxWork() {
    terminalToolRuntimeCoordinator.beginCwdSensitiveTmuxWork()
  }

  func finishCwdSensitiveTmuxWork() {
    terminalToolRuntimeCoordinator.finishCwdSensitiveTmuxWork()
  }

  func scheduleTmuxContextRefreshIfNeeded(for paneID: PaneContentID) {
    terminalToolRuntimeCoordinator.scheduleTmuxContextRefreshIfNeeded(for: paneID)
  }
}

extension TerminalToolRuntimeCoordinator {
  func refreshFocusedTmuxTerminalContext(now: Date? = nil) async {
    let context = workspacePaneRuntimeCoordinator.selectedActionContext()
    await refreshTmuxTerminalContext(in: context, now: now ?? tmuxNow())
  }

  func waitForPendingTmuxWork() async {
    await pendingTmuxWork.waitForPendingWork()
  }

  func beginCwdSensitiveTmuxWork() {
    pendingTmuxWork.beginCwdSensitiveWork()
  }

  func finishCwdSensitiveTmuxWork() {
    pendingTmuxWork.finishCwdSensitiveWork()
  }

  func refreshTmuxTerminalContext(in context: ActionContextSnapshot, now: Date) async {
    guard let target = tmuxRefreshTarget(in: context) else {
      return
    }
    await refreshTmuxTerminalContext(for: target.id, paneKind: target.kind, now: now)
  }

  func refreshTmuxTerminalContext(
    for paneID: PaneContentID,
    paneKind: PaneKind,
    now: Date,
    preferredClientTarget: String? = nil,
    normalizeActivePaneFromGeometry: Bool = false
  ) async {
    guard let owner = paneOwner(for: paneID), let workspaceTabID = owner.workspaceTabID else {
      return
    }
    let hint = terminalContextProviders.tmuxIdentityHint(for: paneID)
    let traceRecorder = TmuxRuntimeTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)
    traceRecorder.recordQueryDetected(
      workspaceID: owner.workspaceID,
      workspaceTabID: workspaceTabID,
      paneID: paneID,
      tmuxPaneID: hint?.tmuxPaneID
    )
    let refreshedProvider = await tmuxContextProvider.refresh(
      TmuxContextRefreshRequest(
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        paneKind: paneKind,
        hint: hint,
        preferredClientTarget: preferredClientTarget,
        previousProvider: terminalContextProviders.snapshot().tmuxProvider(for: paneID),
        now: now
      )
    )
    guard paneOwner(for: paneID)?.workspaceTabID == workspaceTabID else {
      return
    }
    let provider =
      normalizeActivePaneFromGeometry
      ? refreshedProvider.normalizedActivePaneProvider() : refreshedProvider
    recordTmuxTerminalContextProvider(provider, for: paneID)
    switch provider.status {
    case .available:
      traceRecorder.recordQuerySucceeded(
        workspaceID: owner.workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider
      )
    case .stale:
      traceRecorder.recordQueryStale(
        workspaceID: owner.workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider,
        diagnosticCode: provider.toolContext?.displayDetails.first
          ?? TmuxTerminalContextDiagnosticCode.staleContext.rawValue
      )
    default:
      traceRecorder.recordQueryFailed(
        workspaceID: owner.workspaceID,
        workspaceTabID: workspaceTabID,
        paneID: paneID,
        provider: provider,
        diagnosticCode: provider.toolContext?.displayDetails.first
          ?? TmuxTerminalContextDiagnosticCode.commandFailed.rawValue
      )
    }
  }

  func scheduleTmuxContextRefreshIfNeeded(in context: ActionContextSnapshot) {
    guard let target = tmuxRefreshTarget(in: context), target.kind == .terminal else {
      return
    }
    guard usableTmuxIdentityHintExists(for: target.id) else {
      return
    }
    let provider = currentTmuxProvider(for: target.id, now: tmuxNow())
    guard
      provider.status == .notRegistered || provider.status == .stale
        || provider.status == .unavailable
    else {
      return
    }
    pendingTmuxWork.scheduleRefresh(for: target.id) { [weak self] in
      guard let self else {
        return
      }
      await self.refreshTmuxTerminalContext(in: context, now: self.tmuxNow())
    }
  }

  func scheduleTmuxContextRefreshIfNeeded(
    for paneID: PaneContentID,
    refreshEvenIfAvailable: Bool = false
  ) {
    guard currentPaneKind(for: paneID) == .terminal else {
      return
    }
    guard usableTmuxIdentityHintExists(for: paneID) else {
      return
    }
    let provider = currentTmuxProvider(for: paneID, now: tmuxNow())
    guard
      refreshEvenIfAvailable || provider.status == .notRegistered || provider.status == .stale
        || provider.status == .unavailable
    else {
      return
    }
    pendingTmuxWork.scheduleRefresh(
      for: paneID, refreshAgainIfPending: refreshEvenIfAvailable
    ) { [weak self] in
      guard let self else {
        return
      }
      await self.refreshTmuxTerminalContext(
        for: paneID,
        paneKind: .terminal,
        now: self.tmuxNow()
      )
    }
  }

  func tmuxRefreshTarget(in context: ActionContextSnapshot) -> (
    id: PaneContentID, kind: PaneKind
  )? {
    if let deliveryTargetPane = context.commandDeliveryTargetPane,
      deliveryTargetPane.kind.isTerminalLike
    {
      return (deliveryTargetPane.id, deliveryTargetPane.kind)
    }
    guard
      let lastTerminalLikePane = context.lastTerminalLikePane,
      let kind = paneKind(for: lastTerminalLikePane.id, in: context)
    else {
      return nil
    }
    return (lastTerminalLikePane.id, kind)
  }

  func canRefreshTmuxContext(for target: (id: PaneContentID, kind: PaneKind)) -> Bool {
    target.kind == .terminal && usableTmuxIdentityHintExists(for: target.id)
  }

  func tmuxRefreshTargetsMatch(
    _ lhs: (id: PaneContentID, kind: PaneKind),
    _ rhs: (id: PaneContentID, kind: PaneKind)
  ) -> Bool {
    lhs.id == rhs.id && lhs.kind == rhs.kind
  }

  func paneKind(for paneID: PaneContentID, in context: ActionContextSnapshot) -> PaneKind? {
    guard let tabID = context.workspaceTab?.id else {
      return nil
    }
    return tabStore(containing: tabID)?.tabs
      .first { $0.id == tabID }?
      .paneContents
      .first { $0.id == paneID }?
      .kind
  }

  func currentPaneKind(for paneID: PaneContentID) -> PaneKind? {
    guard let owner = paneOwner(for: paneID), let tabID = owner.workspaceTabID else {
      return nil
    }
    return owner.tabStore.tabs
      .first { $0.id == tabID }?
      .paneContents
      .first { $0.id == paneID }?
      .kind
  }

  func usableTmuxIdentityHintExists(for paneID: PaneContentID) -> Bool {
    guard let hint = terminalContextProviders.tmuxIdentityHint(for: paneID) else {
      return false
    }
    return hint.socketPath?.isEmpty == false || hint.socketName?.isEmpty == false
  }

}
