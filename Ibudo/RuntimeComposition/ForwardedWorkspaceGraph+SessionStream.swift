import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime

extension ForwardedWorkspaceGraph {
  func observeLayout(
    loaded: ServerServiceResult<ServerSessionService.ReadResult>,
    isCurrent: @escaping @MainActor () -> Bool, reload: @escaping @MainActor (Error) -> Void,
    streamSource: (@MainActor () -> SessionEventSource)? = nil
  ) {
    sessionWriter.streamBinding = streamBinding(streamSource: streamSource)
    sessionPersistenceCoordinator.observeLayout(
      loaded: loaded, isCurrent: isCurrent,
      applyMetadata: { [weak self] in self?.terminalMetadata.applyServerMetadata($0) },
      install: { [weak self] rows in
        guard let self else { throw CancellationError() }
        try installRows(rows)
      }, reload: reload)
  }

  func installRows(_ rows: SessionRowSnapshot) throws {
    let installed = try AppShellRestorer.installAuthoritativeLayout(
      rows, in: workspaceStore, projection: projection, terminalRegistry: terminalRuntimeRegistry,
      defaultTerminalCWD: handshake.info.home, isGraphActive: isDisplayed,
      savedTerminalDirectories: sessionPersistenceCoordinator.savedTerminalDirectories,
      savedWorkspaceTabTitles: sessionPersistenceCoordinator.savedWorkspaceTabTitles)
    didChangePanes(removed: installed.removedPanes, inserted: installed.insertedPanes)
    layoutChanges.fire()
    terminalBootstrap.managedSSHRuntime?.rowsChanged()
  }

  /// Nil for a connection that cannot open a stream.
  private func streamBinding(streamSource: (@MainActor () -> SessionEventSource)?)
    -> SessionStreamBinding?
  {
    let makeSource: @MainActor () -> SessionEventSource
    var makeResumedSource: (@MainActor (ServerIdentity, UInt64) -> SessionEventSource)?
    if let streamSource {
      makeSource = streamSource
    } else if case .forwarded? = serverConnection, let serverConnection {
      let identity = handshake.cursor.identity
      makeSource = { SessionEventSource(serverConnection.sessionStream(identity: identity)) }
      makeResumedSource = {
        SessionEventSource(serverConnection.sessionStream(identity: $0, resumeAfter: $1))
      }
    } else {
      return nil
    }
    let applier = SessionBatchApplier(
      workspaceStore: workspaceStore,
      planner: SessionRestorePlanner(
        defaultTerminalCWD: handshake.info.home, usesReportedCWDForRelaunch: false))
    return SessionStreamBinding(
      makeSource: makeSource, makeResumedSource: makeResumedSource, applier: applier,
      apply: { [weak self] batch in
        guard let self else { return .stale }
        // The focused pane of the selected tab, read before a batch can remove it.
        let focused = workspaceStore.selectedTabStore.selectedTab.flatMap { tab in
          tab.focusState.selectedPaneContentID.flatMap {
            paneHasKeyboardFocus($0, in: tab.id) ? $0 : nil
          }
        }
        let outcome = AppShellRestorer.applyBatch(
          batch, applier: applier, in: workspaceStore, projection: projection,
          terminalRegistry: terminalRuntimeRegistry, isGraphActive: isDisplayed)
        guard case .applied(let result) = outcome else { return outcome }
        didChangePanes(removed: result.panes.removed, inserted: result.panes.inserted)
        layoutChanges.fire()
        terminalBootstrap.managedSSHRuntime?.rowsChanged()
        if !result.changedWorkspaces.isEmpty { refreshManagedSSHViewers() }
        // Only a closed focused pane moves the keyboard; other remote changes must not steal it.
        // An open palette keeps it: the selected pane is focused when the palette closes.
        if commandPaletteController?.isOpen != true, let focused,
          result.panes.removed.contains(where: { $0.content.id == focused })
        {
          focusSelectedPane(realizeFocus: isDisplayed)
        }
        return outcome
      },
      reveal: { [weak self] in self?.revealToolPreview($0) })
  }

  /// A tool opened `reveal.paneID` next to the pane the user is typing in. A keyboard anywhere else
  /// stays where it is.
  private func revealToolPreview(_ reveal: ServerSessionEvent.Reveal) {
    let preview = PaneContentID(reveal.paneID)
    guard isDisplayed, let tab = workspaceStore.selectedTabStore.selectedTab,
      paneHasKeyboardFocus(PaneContentID(reveal.sourcePaneID), in: tab.id),
      tab.paneContents.contains(where: { $0.id == preview })
    else { return }
    _ = claimFocus(preview, in: tab.id)
  }

  private func didChangePanes(removed: [SessionPane], inserted: [SessionPane]) {
    for pane in removed {
      if pane.content.kind == .sshTerminal { relay?.closeSSHPane(pane.content.id.rawValue) }
      browserCoordinator.releaseRuntime(for: pane.content.id)
      git?.releaseDiffRuntime(for: pane.content.id)
    }
    for pane in inserted {
      terminalBootstrap.prepareSyncedPane(pane.content, in: pane.tabID)
    }
    if !removed.isEmpty { pagePorts.panesRemoved() }
    pagePorts.rowsChanged()
    surfaceRegistry.refreshSSHAttention()
    observeComposerSelection()
    retryPendingTerminalNotifications()
    panels.profiles.publishPaneProjection(workspaceStore.sshProfilePaneProjection)
    git?.scheduleReconcile()
    git?.reconcileDiffPanes()
    files.reconcile()
    tools.reconcile()
  }
}
