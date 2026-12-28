import IbudoCommands
import IbudoCore
import IbudoDiagnostics

extension ForwardedWorkspaceGraph {
  func inheritComposerDrafts(from previous: ForwardedWorkspaceGraph) {
    guard serverID == previous.serverID else { return }
    let sameEpoch = handshake.cursor.identity.epoch == previous.handshake.cursor.identity.epoch
    for workspace in previous.workspaceStore.workspaces {
      guard let store = workspaceStore.workspaceRuntimeOwner(for: workspace.id)?.tabStore
      else { continue }
      for tab in workspace.tabStore.tabs {
        let state = tab.composerState
        guard case .updated = store.updateComposerDraftBody(state.composerDraft.bodyText, for: tab.id)
        else { continue }
        var presentation = state.presentation
        if presentation.sendPending {
          presentation.sendPending = false
          presentation.sendError = .deliveryFailed(diagnosticCode: .terminalPasteOutcomeUnknown)
        }
        if !sameEpoch, presentation.sendError == .deliveryUnavailable(diagnosticCode: .commentRemovalPending) {
          presentation.sendError = nil
        }
        store.updateComposerPresentation(presentation, for: tab.id)
      }
    }
  }

  func observesComposerTab(_ tabID: WorkspaceTabID) -> Bool {
    isDisplayed && servicesAvailable && workspaceStore.selectedTabStore.selectedTabID == tabID
  }

  func observeComposerSelection() {
    // The composer keeps its comments and the keyboard until the server is reachable again.
    guard servicesAvailable else {
      composerCommentObserver?.pause()
      return
    }
    let tabID = workspaceStore.selectedTabStore.selectedTabID
    if let focus = composerFocus, !observesComposerTab(focus.tabID) { composerFocus = nil }
    composerCommentObserver?.observe(observesComposerTab(tabID) ? [tabID] : [])
  }

  /// Removing a comment writes to the owner.
  func removeComposerSourceComments(_ ids: [ComposerSourceCommentID], tabID: WorkspaceTabID) {
    guard servicesAvailable else { return }
    composerCommentObserver?.remove(ids, tabID: tabID)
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
      },
      copyToPasteboard: pasteboard.textWriter())
    actions.comments = .forwarded(graph: self)
    return actions
  }
}
