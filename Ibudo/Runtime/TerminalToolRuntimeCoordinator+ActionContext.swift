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
    await refreshTools(for: terminalToolRuntimeCoordinator.currentActionContextSnapshot(
      focusedWindowID: focusedWindowID))
    let context = await terminalToolRuntimeCoordinator.contextForCwdSensitiveAction(
      focusedWindowID: focusedWindowID)
    return ordinaryTerminalTools?.resolve(context) ?? context
  }

  func contextForCwdSensitiveAction(
    from context: ActionContextSnapshot
  ) async -> ActionContextSnapshot {
    await refreshTools(for: context)
    let refreshed = await terminalToolRuntimeCoordinator.contextForCwdSensitiveAction(from: context)
    return ordinaryTerminalTools?.resolve(refreshed) ?? refreshed
  }

  /// The pane a cwd-sensitive action targets, read from the server so its cwd is current.
  private func refreshTools(for context: ActionContextSnapshot) async {
    guard let tools = ordinaryTerminalTools,
      let target = terminalToolRuntimeCoordinator.toolsRefreshTarget(in: context)
    else { return }
    await tools.refresh(pane: target)
  }

  /// `portsPanelController`'s lazy initializer does not compile if it awaits the scanner itself.
  func scanPorts() async -> LocalPortSnapshot {
    await localPortScanner.scan(requestID: nil, generation: 0)
  }

  func needsCwdSensitiveActionPreflight(for context: ActionContextSnapshot) -> Bool {
    ordinaryTerminalTools != nil
      && terminalToolRuntimeCoordinator.toolsRefreshTarget(in: context) != nil
  }
}

extension TerminalToolRuntimeCoordinator {
  func currentActionContext(focusedWindowID: String? = nil) -> ActionContextSnapshot {
    let context = currentActionContextSnapshot(focusedWindowID: focusedWindowID)
    recordTerminalContextTrace(in: context)
    return context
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
    recordTerminalContextTrace(in: context)
    return context
  }

  func contextForCwdSensitiveAction(
    from context: ActionContextSnapshot
  ) async -> ActionContextSnapshot {
    let refreshedContext = refreshedActionContext(preserving: context)
    recordTerminalContextTrace(in: refreshedContext)
    return refreshedContext
  }

  /// The local terminal pane whose tools decide a cwd-sensitive action's directory.
  func toolsRefreshTarget(in context: ActionContextSnapshot) -> PaneContentID? {
    if let deliveryTargetPane = context.commandDeliveryTargetPane,
      deliveryTargetPane.kind.isTerminalLike
    {
      return deliveryTargetPane.kind == .terminal ? deliveryTargetPane.id : nil
    }
    guard let lastTerminalLikePane = context.lastTerminalLikePane,
      let tabID = context.workspaceTab?.id,
      let kind = tabStore(containing: tabID)?.tabs.first(where: { $0.id == tabID })?
        .paneContents.first(where: { $0.id == lastTerminalLikePane.id })?.kind
    else { return nil }
    return kind == .terminal ? lastTerminalLikePane.id : nil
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
        now: now()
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
      now: now()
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
