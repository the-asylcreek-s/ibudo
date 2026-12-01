import Bonsplit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime

extension IbudoRuntime {
  func currentActionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    let context = terminalToolRuntimeCoordinator.currentActionContext(focusedWindowID: focusedWindowID)
    return ordinaryTerminalTools?.resolve(context) ?? context
  }

  func actionContext(
    tabID: WorkspaceTabID,
    focusedWindowID: String? = nil
  ) -> ActionContextSnapshot? {
    terminalToolRuntimeCoordinator.actionContext(
      tabID: tabID,
      focusedWindowID: focusedWindowID
    ).map { ordinaryTerminalTools?.resolve($0) ?? $0 }
  }

  func currentActionContextSnapshot(
    focusedWindowID: String? = nil
  ) -> ActionContextSnapshot {
    let context = terminalToolRuntimeCoordinator.currentActionContextSnapshot(
      focusedWindowID: focusedWindowID)
    return ordinaryTerminalTools?.resolve(context) ?? context
  }

  func isKeyboardFocusedBrowserPane(_ paneID: PaneContentID) -> Bool {
    terminalToolRuntimeCoordinator.isKeyboardFocusedBrowserPane(paneID)
  }

  func refreshedPaneContext(
    paneID: PaneContentID,
    tabID: WorkspaceTabID
  ) -> PaneActionContext? {
    terminalToolRuntimeCoordinator.refreshedPaneContext(paneID: paneID, tabID: tabID)
  }

  func refreshedTerminalLikeContext(
    paneID: PaneContentID,
    tabID: WorkspaceTabID
  ) -> TerminalLikeActionContext? {
    terminalToolRuntimeCoordinator.refreshedTerminalLikeContext(
      paneID: paneID,
      tabID: tabID
    )
  }

  func contextForCwdSensitiveAction(
    focusedWindowID: String? = nil
  ) async -> ActionContextSnapshot {
    let context = await terminalToolRuntimeCoordinator.contextForCwdSensitiveAction(
      focusedWindowID: focusedWindowID)
    return ordinaryTerminalTools?.resolve(context) ?? context
  }

  func contextForCwdSensitiveAction(
    from context: ActionContextSnapshot
  ) async -> ActionContextSnapshot {
    let refreshed = await terminalToolRuntimeCoordinator.contextForCwdSensitiveAction(from: context)
    return ordinaryTerminalTools?.resolve(refreshed) ?? refreshed
  }

  func refreshLocalPorts(
    reason: LocalPortRefreshReason = .manual,
    focusedWindowID: String? = nil,
    force: Bool = false
  ) async -> LocalPortRefreshOutcome {
    await terminalToolRuntimeCoordinator.refreshLocalPorts(
      reason: reason,
      focusedWindowID: focusedWindowID,
      force: force
    )
  }

  func needsCwdSensitiveActionPreflight(for context: ActionContextSnapshot) -> Bool {
    terminalToolRuntimeCoordinator.needsCwdSensitiveActionPreflight(for: context)
  }

  func needsTmuxPaletteDispatchContextPreflight(
    for request: ActionRequest,
    context: ActionContextSnapshot
  ) -> Bool {
    terminalToolRuntimeCoordinator.needsTmuxPaletteDispatchContextPreflight(
      for: request,
      context: context
    )
  }
}

extension TerminalToolRuntimeCoordinator {
  func currentActionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    let context = currentActionContextSnapshot(focusedWindowID: focusedWindowID)
    recordTerminalContextTrace(in: context)
    scheduleTmuxContextRefreshIfNeeded(in: context)
    return context
  }

  func preparePanelContext() async {
    var refreshedPaneID: PaneContentID?
    while let target = tmuxRefreshTarget(in: currentActionContextSnapshot()),
      target.id != refreshedPaneID,
      canRefreshTmuxContext(for: target)
    {
      let provider = terminalContextProviders.snapshot().tmuxProvider(for: target.id)
      if provider.status == .available {
        scheduleTmuxContextRefreshIfNeeded(for: target.id)
      }
      guard let refresh = pendingTmuxWork.scheduledRefreshTask(for: target.id) else { return }
      await refresh.value
      refreshedPaneID = target.id
    }
  }

  func currentActionContextSnapshot(
    focusedWindowID: String? = nil
  ) -> ActionContextSnapshot {
    actionContextWithGitRepoContext(
      actionContextWithPaneKeyboardOwner(
        workspacePaneRuntimeCoordinator.selectedActionContext(
          focusedWindowID: focusedWindowID
        )
      )
    )
  }

  func actionContext(
    tabID: WorkspaceTabID,
    focusedWindowID: String? = nil
  ) -> ActionContextSnapshot? {
    workspacePaneRuntimeCoordinator.actionContext(
      tabID: tabID,
      focusedWindowID: focusedWindowID
    )
    .map(actionContextWithPaneKeyboardOwner)
    .map(actionContextWithGitRepoContext)
  }

  func isKeyboardFocusedBrowserPane(_ paneID: PaneContentID) -> Bool {
    guard let owner = paneOwner(for: paneID), let tabID = owner.workspaceTabID else {
      return false
    }
    guard workspacePaneRuntimeCoordinator.paneKeyboardOwner(in: tabID) == paneID else {
      return false
    }
    return refreshedPaneContext(paneID: paneID, tabID: tabID)?.kind == .browser
  }

  func contextForCwdSensitiveAction(
    focusedWindowID: String? = nil
  ) async -> ActionContextSnapshot {
    let context = workspacePaneRuntimeCoordinator.selectedActionContext(
      focusedWindowID: focusedWindowID
    )
    let target = tmuxRefreshTarget(in: context)
    if let target, canRefreshTmuxContext(for: target) {
      await refreshTmuxContextForCwdSensitiveAction(target)
    }
    var refreshedContext = workspacePaneRuntimeCoordinator.selectedActionContext(
      focusedWindowID: focusedWindowID
    )
    if let target,
      let refreshedTarget = tmuxRefreshTarget(in: refreshedContext),
      !tmuxRefreshTargetsMatch(target, refreshedTarget),
      canRefreshTmuxContext(for: refreshedTarget)
    {
      await refreshTmuxContextForCwdSensitiveAction(refreshedTarget)
      refreshedContext = workspacePaneRuntimeCoordinator.selectedActionContext(
        focusedWindowID: focusedWindowID
      )
    }
    recordTerminalContextTrace(in: refreshedContext)
    return refreshedContext
  }

  func contextForCwdSensitiveAction(
    from context: ActionContextSnapshot
  ) async -> ActionContextSnapshot {
    let target = tmuxRefreshTarget(in: context)
    if let target, canRefreshTmuxContext(for: target) {
      await refreshTmuxContextForCwdSensitiveAction(target)
    }
    let refreshedContext = refreshedActionContext(preserving: context)
    recordTerminalContextTrace(in: refreshedContext)
    return refreshedContext
  }

  func refreshTmuxContextForCwdSensitiveAction(
    _ target: (id: PaneContentID, kind: PaneKind)
  ) async {
    if let scheduledRefresh = pendingTmuxWork.scheduledRefreshTask(for: target.id) {
      await scheduledRefresh.value
      return
    }
    await refreshTmuxTerminalContext(for: target.id, paneKind: target.kind, now: tmuxNow())
  }

  func refreshLocalPorts(
    reason: LocalPortRefreshReason = .manual,
    focusedWindowID: String? = nil,
    force: Bool = false
  ) async -> LocalPortRefreshOutcome {
    await preparePanelContext()
    let context = workspacePaneRuntimeCoordinator.selectedActionContext(
      focusedWindowID: focusedWindowID
    )
    return await localPortDiscoveryStore.refresh(
      reason: reason,
      context: localPortRequestContext(from: context),
      force: force
    )
  }

  func needsCwdSensitiveActionPreflight(for context: ActionContextSnapshot) -> Bool {
    guard let target = tmuxRefreshTarget(in: context) else {
      return false
    }
    return canRefreshTmuxContext(for: target)
  }

  func localPortRequestContext(
    from context: ActionContextSnapshot
  ) -> LocalPortRequestContext {
    let terminalContext =
      context.keyboardOwnerPane?.resolvedTerminalContext
      ?? context.lastTerminalLikePane?.resolvedTerminalContext
    let sshContext = terminalContext.flatMap {
      sshTerminalContext(for: $0.paneContentID, in: context.workspaceTab?.id)
    }
    return LocalPortRequestContext(
      workspaceID: context.workspace?.id,
      workspaceTabID: context.workspaceTab?.id,
      paneContentID: terminalContext?.paneContentID,
      localCWD: terminalContext?.localCWD,
      remoteContextState: Self.localPortRemoteContext(from: terminalContext, sshContext: sshContext)
    )
  }

  func sshTerminalContext(
    for paneID: PaneContentID,
    in tabID: WorkspaceTabID?
  ) -> SSHTerminalPaneContext? {
    let store = tabID.flatMap { tabStore(containing: $0) } ?? selectedWorkspaceTabStore
    let tab = tabID.flatMap { id in store.tabs.first { $0.id == id } } ?? store.selectedTab
    return tab?.paneContents.first { $0.id == paneID }?.sshTerminalContext
  }

  static func localPortRemoteContext(
    from terminalContext: ResolvedTerminalContextSnapshot?,
    sshContext: SSHTerminalPaneContext?
  ) -> LocalPortRemoteContextState? {
    guard let remoteCWD = terminalContext?.remoteCWD else {
      return nil
    }
    return LocalPortRemoteContextState(
      requestedRemoteCWD: remoteCWD.trust == .requested ? remoteCWD : nil,
      reportedRemoteCWD: remoteCWD.trust == .reported ? remoteCWD : nil,
      processState: sshContext?.processState ?? .notStarted,
      capabilityState: sshContext?.remoteCapabilityState ?? .notStarted
    )
  }

  func needsTmuxPaletteDispatchContextPreflight(
    for request: ActionRequest,
    context: ActionContextSnapshot
  ) -> Bool {
    guard Self.tmuxPaletteDispatchActionIDs.contains(request.id),
      let target = tmuxPaletteDispatchRefreshTarget(for: request, context: context),
      canRefreshTmuxContext(for: target)
    else {
      return false
    }
    return currentTmuxProvider(for: target.id, now: tmuxNow()).status == .stale
  }

  func tmuxPaletteDispatchRefreshTarget(
    for request: ActionRequest,
    context: ActionContextSnapshot
  ) -> (id: PaneContentID, kind: PaneKind)? {
    if let payload = request.payload["pane_id"] {
      guard case .string(let value) = payload, !value.isEmpty else {
        return nil
      }
      let paneID = PaneContentID(value)
      guard let kind = paneKind(for: paneID, in: context) else {
        return nil
      }
      return (paneID, kind)
    }
    return tmuxRefreshTarget(in: context)
  }

  func refreshedActionContext(
    preserving context: ActionContextSnapshot
  ) -> ActionContextSnapshot {
    guard let tabID = context.workspaceTab?.id else {
      return context
    }
    let refreshed =
      workspacePaneRuntimeCoordinator.actionContext(
        tabID: tabID,
        focusedWindowID: context.focusedWindowID
      ) ?? context
    let keyboardOwnerPane =
      context.keyboardOwnerPane.flatMap { pane in
        refreshedPaneContext(paneID: pane.id, tabID: tabID)
      } ?? context.keyboardOwnerPane
    let selectedPane =
      context.selectedPane.flatMap { pane in
        refreshedPaneContext(paneID: pane.id, tabID: tabID)
      } ?? context.selectedPane
    let deliveryTargetPane =
      context.deliveryTargetPane.flatMap { pane in
        refreshedPaneContext(paneID: pane.id, tabID: tabID)
      } ?? context.deliveryTargetPane
    let lastTerminalLikePane =
      context.lastTerminalLikePane.flatMap { pane in
        refreshedTerminalLikeContext(paneID: pane.id, tabID: tabID)
      } ?? context.lastTerminalLikePane
    let updated = ActionContextSnapshot(
      focusedWindowID: context.focusedWindowID,
      modalState: refreshed.modalState,
      configState: refreshed.configState,
      keymapState: refreshed.keymapState,
      workspace: refreshed.workspace ?? context.workspace,
      workspaceTab: refreshed.workspaceTab ?? context.workspaceTab,
      keyboardOwnerPane: keyboardOwnerPane,
      selectedPane: selectedPane,
      deliveryTargetPane: deliveryTargetPane,
      lastTerminalLikePane: lastTerminalLikePane,
      activePanelMode: refreshed.activePanelMode,
      selectedPanelItemID: refreshed.selectedPanelItemID
    )
    return gitRuntimeCoordinator.actionContextWithRepoContext(updated)
  }

  func actionContextWithPaneKeyboardOwner(
    _ context: ActionContextSnapshot
  ) -> ActionContextSnapshot {
    guard
      let tabID = context.workspaceTab?.id,
      let paneID = workspacePaneRuntimeCoordinator.paneKeyboardOwner(in: tabID)
    else {
      return context
    }
    guard let keyboardOwnerPane = refreshedPaneContext(paneID: paneID, tabID: tabID) else {
      workspacePaneRuntimeCoordinator.clearPaneKeyboardOwner()
      return context
    }
    var updated = context
    updated.keyboardOwnerPane = keyboardOwnerPane
    return updated
  }

  func actionContextWithGitRepoContext(
    _ context: ActionContextSnapshot
  ) -> ActionContextSnapshot {
    gitRuntimeCoordinator.actionContextWithRepoContext(context)
  }

  func refreshedPaneContext(
    paneID: PaneContentID,
    tabID: WorkspaceTabID
  ) -> PaneActionContext? {
    guard
      let owner = paneOwner(for: paneID),
      owner.workspaceTabID == tabID,
      let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
      let pane = tab.paneContents.first(where: { $0.id == paneID })
    else {
      return nil
    }
    let terminalContext =
      pane.kind.isTerminalLike
      ? TerminalContextResolver.resolve(
        pane: pane,
        workspaceID: owner.workspaceID,
        workspaceTabID: tabID,
        providers: terminalContextProviders.snapshot(),
        now: tmuxNow()
      )
      : nil
    return PaneActionContext(
      id: pane.id,
      index: pane.displayIndex,
      kind: pane.kind,
      title: pane.effectiveTitle,
      localCWD: terminalContext?.localCWD,
      remoteCWD: terminalContext?.remoteCWD?.path,
      resolvedTerminalContext: terminalContext
    )
  }

  func refreshedTerminalLikeContext(
    paneID: PaneContentID,
    tabID: WorkspaceTabID
  ) -> TerminalLikeActionContext? {
    guard
      let owner = paneOwner(for: paneID),
      owner.workspaceTabID == tabID,
      let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
      let pane = tab.paneContents.first(where: { $0.id == paneID && $0.kind.isTerminalLike })
    else {
      return nil
    }
    let terminalContext = TerminalContextResolver.resolve(
      pane: pane,
      workspaceID: owner.workspaceID,
      workspaceTabID: tabID,
      providers: terminalContextProviders.snapshot(),
      now: tmuxNow()
    )
    return TerminalLikeActionContext(
      id: pane.id,
      sourcePaneTitle: pane.effectiveTitle,
      sourcePaneIndex: pane.displayIndex,
      localCWD: terminalContext.localCWD,
      remoteCWD: terminalContext.remoteCWD?.path,
      resolvedTerminalContext: terminalContext
    )
  }

  func terminalContextProviderDidMutate(recordingLocalControlMutation: Bool = true) {
    refreshActionContextProjection(refreshingCommandPaletteContext: true)
    if recordingLocalControlMutation {
      localControlRuntimeIdentity.recordContextMutation(from: workspaceStore)
    }
  }

  func recordTerminalContextTrace(in context: ActionContextSnapshot) {
    let recorder = TerminalContextTraceRecorder(runtimeTraceRecorder: runtimeTraceRecorder)
    var recordedPaneIDs = Set<PaneContentID>()
    for resolvedContext in [
      context.commandDeliveryTargetPane?.resolvedTerminalContext,
      context.lastTerminalLikePane?.resolvedTerminalContext,
    ].compactMap({ $0 }) where recordedPaneIDs.insert(resolvedContext.paneContentID).inserted {
      recorder.record(resolvedContext)
    }
  }

}

extension IbudoRuntime {
  var selectedWorkspaceTabStore: WorkspaceTabStore {
    workspacePaneRuntimeCoordinator.selectedWorkspaceTabStore
  }

  var workspaceTabStore: WorkspaceTabStore {
    selectedWorkspaceTabStore
  }

  func tabStore(containing tabID: WorkspaceTabID) -> WorkspaceTabStore? {
    workspacePaneRuntimeCoordinator.tabStore(containing: tabID)
  }

  func paneOwner(for paneContentID: PaneContentID) -> WorkspaceRuntimeOwner? {
    workspacePaneRuntimeCoordinator.paneOwner(for: paneContentID)
  }

  func paneKeyboardOwner(in tabID: WorkspaceTabID) -> PaneContentID? {
    workspacePaneRuntimeCoordinator.paneKeyboardOwner(in: tabID)
  }

}
