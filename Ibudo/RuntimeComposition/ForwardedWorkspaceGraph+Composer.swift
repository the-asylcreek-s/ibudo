import IbudoCommands
import IbudoCore
import IbudoDiagnostics

extension ForwardedWorkspaceGraph {
  func observesComposerTab(_ tabID: WorkspaceTabID) -> Bool {
    isDisplayed && servicesAvailable && workspaceStore.selectedTabStore.selectedTabID == tabID
  }

  func observeComposerSelection() {
    let tabID = workspaceStore.selectedTabStore.selectedTabID
    if let focus = composerFocus, !observesComposerTab(focus.tabID) { composerFocus = nil }
    composerCommentObserver?.observe(observesComposerTab(tabID) ? [tabID] : [])
  }

  func claimComposerFocus(in tabID: WorkspaceTabID) {
    guard observesComposerTab(tabID),
      let paneID = workspaceStore.selectedTabStore.selectedTab?
        .focusState.selectedPaneContentID
    else { return }
    composerFocus = (tabID, paneID)
    surfaceRegistry.surface(for: tabID)?.setKeyboardFocusedPaneContentID(nil)
  }

  func restoreComposerFocus(in tabID: WorkspaceTabID) {
    guard observesComposerTab(tabID), let captured = composerFocus, captured.tabID == tabID
    else { return }
    composerFocus = nil
    _ = claimFocus(captured.paneID, in: tabID)
  }

  func makeComposerActions(trace: RuntimeTraceRecorder) -> ComposerActionHandlers {
    let store = workspaceStore
    var actions = ComposerActionHandlers.storeBacked(
      storeProvider: { store.selectedTabStore },
      storeProviderForContext: { [weak self] context in
        guard let self, let tabID = context.workspaceTab?.id, observesComposerTab(tabID),
          context.workspace?.id == store.selectedWorkspaceID
        else { return nil }
        return store.selectedTabStore
      },
      storeProviderForTabID: { tabID in store.workspace(containingTabID: tabID)?.tabStore },
      terminalRuntimeRegistry: terminalRuntimeRegistry,
      runtimeTraceRecorder: trace,
      refreshActionProjection: { [weak self] in self?.refreshProjection() },
      notifySendFailure: { [weak self] in self?.notifyComposerFailure($0) },
      commentObserver: { [weak self] in self?.composerCommentObserver },
      restoreComposerFocus: { [weak self] tabID in self?.restoreComposerFocus(in: tabID) },
      claimComposerFocus: { [weak self] tabID, _, _ in
        self?.claimComposerFocus(in: tabID)
        return nil
      },
      finishComposerFocusRestoration: { _, _, _ in false },
      focusPaneKeyboardOwner: { [weak self] tabID, paneID, _, _ in
        guard let self, observesComposerTab(tabID) else { return .unavailable(Self.offlineAction) }
        return claimFocus(paneID, in: tabID)
      })
    actions.comments = .forwarded(graph: self)
    return actions
  }
}
