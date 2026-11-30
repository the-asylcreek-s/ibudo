import IbudoAppShell
import IbudoCommands
import IbudoCore
@_spi(WorkspaceLifecycle) import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime

/// Owner-held SSH connections shown in a forwarded workspace: creation, status projection and
/// reconnect. The owning server runs the SSH process; this viewer reads and closes it.
extension ForwardedWorkspaceGraph {
  func createManagedSSHPane(
    _ identity: SSHPaneLaunchIdentity, context: ActionContextSnapshot
  ) -> SSHPaneCreationResult {
    if let refusal = actionRefusal("ssh.connect_profile") { return .unavailable(refusal) }
    guard isDisplayed, let tabID = context.workspaceTab?.id,
      let owner = workspaceStore.workspace(containingTabID: tabID),
      owner.workspaceID == workspaceStore.selectedWorkspaceID
    else { return .unavailable(Self.offlineAction) }
    let store = owner.tabStore
    let pane: PaneContentRecord
    if let surface = surfaceRegistry.surface(for: tabID) {
      guard let reserved = store.reserveSSHTerminalPaneContent(
        launchIdentity: identity, in: tabID),
        case .succeeded = surface.performAppendPaneContent(reserved)
      else { return .unavailable(Self.unsupportedAction) }
      pane = reserved
    } else {
      guard case .created(let paneID) = store.createSSHTerminalPane(
        launchIdentity: identity, in: tabID),
        let created = store.tabs.first(where: { $0.id == tabID })?
          .paneContents.first(where: { $0.id == paneID })
      else { return .unavailable(Self.unsupportedAction) }
      pane = created
    }
    terminalBootstrap.prepare(pane, in: tabID)
    _ = claimFocus(pane.id, in: tabID)
    return .succeeded
  }

  func bindManagedSSH() {
    guard CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods.isSubset(
      of: handshake.info.methods)
    else { return }
    let service = managedSSHService
    terminalRuntimeRegistry.bindManagedSSHFileTransfers(to: service)
    terminalRuntimeRegistry.bindManagedSSHTools(managedSSHTools(service))
    terminalRuntimeRegistry.bindRemoteToolTransitionHandler { [weak self] pane, snapshot in
      self?.tools.managedSnapshotChanged(pane, snapshot: snapshot)
      self?.sshFileAndGitContextChanged(pane)
    }
    terminalRuntimeRegistry.bindSSHRemoteCapabilityTransitionHandler { [weak self] paneID, snapshot in
      guard let self else { return }
      updateSSHPane(paneID) { $0.updateSSHTerminalRemoteCapability(snapshot, for: paneID) }
      sshFileAndGitContextChanged(paneID)
    }
    terminalRuntimeRegistry.bindSSHRemoteCWDTransitionHandler { [weak self] paneID, snapshot in
      guard let self else { return }
      updateSSHPane(paneID) { $0.updateSSHTerminalReportedRemoteCWD(snapshot?.location, for: paneID) }
      guard isDisplayed else { return }
      sshFileAndGitContextChanged(paneID)
      if workspaceStore.selectedTabStore.selectedTab?.focusState.selectedPaneContentID == paneID {
        files.onSSHSearchContextChanged?()
      }
    }
    terminalBootstrap.managedSSHRuntime = ManagedSSHConnectionRuntime(
      service: service, registry: terminalRuntimeRegistry, workspaceStore: { [workspaceStore] in
        workspaceStore
      },
      persist: { [weak self] in
        guard let self, servicesAvailable else { return false }
        return await sessionPersistenceCoordinator.writeNowAndWait(reason: "ssh.connection")
      },
      didUpdate: { [weak self] pane, tabID in
        guard let self, !retired else { return }
        surfaceRegistry.surface(for: tabID)?.updatePaneContent(pane)
        if isDisplayed {
          refreshProjection()
        } else {
          retryPendingTerminalNotifications()
        }
      },
      didPrepare: { [weak self] paneID in
        guard let self, isDisplayed else { return }
        terminalBootstrap.repairPreparedTerminalHost(paneID)
        if workspaceStore.selectedTabStore.selectedTab?.focusState.selectedPaneContentID == paneID {
          terminalRuntimeRegistry.focus(paneID)
        }
      }, didConnect: { [weak self] in self?.panels.refreshProfiles() },
      supportsClose: handshake.info.methods.contains("ssh.close"))
    terminalRuntimeRegistry.bindSSHStartupProgressHandler { [weak self] paneID, progress in
      self?.updateSSHPane(paneID) { $0.updateSSHStartupProgress(progress, for: paneID) }
    }
    terminalRuntimeRegistry.bindSSHProcessTransitionHandler { [weak self] paneID, snapshot in
      self?.updateSSHPane(paneID) { $0.updateSSHTerminalProcessState(snapshot.state, for: paneID) }
    }
    terminalBootstrap.reconnectSSHPane = { [weak self] paneID in
      await self?.reconnectSSHPane(paneID) ?? false
    }
    terminalRuntimeRegistry.bindManagedSSHReconnectHandler { [weak self] paneID in
      Task { @MainActor in _ = await self?.reconnectSSHPane(paneID) }
    }
  }

  private func sshFileAndGitContextChanged(_ paneID: PaneContentID) {
    guard isDisplayed, let tab = workspaceStore.selectedTabStore.selectedTab,
      tab.paneContents.contains(where: { $0.id == paneID })
    else { return }
    files.tree.reconcile()
    git?.scheduleReconcile()
  }

  private func updateSSHPane(_ paneID: PaneContentID, _ update: (WorkspaceTabStore) -> Bool) {
    guard !retired, let owner = workspaceStore.workspace(containingPaneContentID: paneID),
      update(owner.tabStore),
      let tab = owner.tabStore.tabs.first(where: { $0.paneContents.contains { $0.id == paneID } }),
      let pane = tab.paneContents.first(where: { $0.id == paneID })
    else { return }
    surfaceRegistry.surface(for: tab.id)?.updatePaneContent(pane)
    if isDisplayed { refreshProjection() }
  }

  private func reconnectSSHPane(_ paneID: PaneContentID) async -> Bool {
    await SSHPaneReconnect.run(
      paneID, owner: workspaceStore.workspace(containingPaneContentID: paneID)
    ) { [weak self] request, confirmation in
      guard let self, isDisplayed, !retired else { return nil }
      let result = try? await dispatchAsync(request, confirmation: confirmation)
      if request.id == "pane.close" { await reportReconnectCloseFailure(result) }
      return result
    }
  }

  /// The replacement is already open, so a failed close leaves both panes; say why, as a close does.
  private func reportReconnectCloseFailure(_ result: ActionDispatchResult?) async {
    let message: String
    switch result {
    case .unavailable(let reason): message = reason.reason
    case .failed(let failure): message = failure.message
    case nil: message = "The close could not be confirmed. Try again."
    default: return
    }
    let isStillShown: @MainActor () -> Bool = { [weak self] in
      self.map { $0.isDisplayed && !$0.retired } ?? false
    }
    guard isStillShown() else { return }
    await ImagePasteNotificationService.shared.notifyCloseFailure(
      message: message, isStillShown: isStillShown)
  }
}
