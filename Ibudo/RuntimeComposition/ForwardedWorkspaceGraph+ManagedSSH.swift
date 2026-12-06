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
    sessionPersistenceCoordinator.connectCreatedSSHPane(pane, tabID: tabID)
    _ = claimFocus(pane.id, in: tabID)
    return .created(pane.id)
  }

  func remoteHelperRetryTarget(_ context: ActionContextSnapshot) -> PaneContentID? {
    guard isDisplayed, servicesAvailable,
      let pane = context.selectedPane, pane.kind == .sshTerminal,
      let owner = workspaceStore.workspace(containingPaneContentID: pane.id),
      owner.workspaceID == context.workspace?.id, owner.workspaceTabID == context.workspaceTab?.id,
      terminalRuntimeRegistry.managedSSHResource(for: pane.id)?.owner == handshake.cursor.identity,
      terminalRuntimeRegistry.canRetrySSHRemoteCapability(for: pane.id)
    else { return nil }
    return pane.id
  }

  func bindManagedSSH() {
    guard CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods.isSubset(
      of: handshake.info.methods)
    else { return }
    let service = managedSSHService
    terminalRuntimeRegistry.bindManagedSSHFileTransfers(to: service)
    if handshake.info.methods.contains("ssh.retry_remote_helper") {
      terminalRuntimeRegistry.bindManagedSSHHelperRetry { try await service.retryRemoteHelper($0) }
    }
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
    sessionPersistenceCoordinator.didCommitSSHPaneCreation = { [weak self] pane, tabID in
      guard let self, servicesAvailable, !retired else { return }
      terminalBootstrap.connectCommittedSSHPane(pane, in: tabID)
    }
    terminalRuntimeRegistry.bindSSHStartupProgressHandler { [weak self] paneID, progress in
      self?.updateSSHPane(paneID) { $0.updateSSHStartupProgress(progress, for: paneID) }
    }
    terminalRuntimeRegistry.bindSSHProcessTransitionHandler { [weak self] paneID, snapshot in
      self?.updateSSHPane(paneID) { $0.updateSSHTerminalProcessState(snapshot.state, for: paneID) }
    }
    terminalBootstrap.reconnectSSHPane = { [weak self] paneID in
      guard let self, isDisplayed, servicesAvailable, !retired,
        handshake.info.methods.contains("ssh.reconnect")
      else { return false }
      return await terminalBootstrap.managedSSHRuntime?.reconnect(paneID) ?? false
    }
    terminalBootstrap.canReconnectSSHPane = { [weak self] paneID in
      guard let self, isDisplayed, servicesAvailable, !retired,
        handshake.info.methods.contains("ssh.reconnect")
      else { return false }
      return terminalBootstrap.managedSSHRuntime?.canReconnect(paneID) ?? false
    }
  }

  /// A close is a server command, so the surface callback returns at once and the result, a
  /// confirmation or a refusal, is handled when the command answers.
  func dispatchSurfaceAction(
    _ request: ActionRequest, confirmation: ActionDispatchConfirmation
  ) -> ActionDispatchResult {
    guard request.id == "pane.close" else { return dispatch(request, confirmation: confirmation) }
    let isStillShown: @MainActor () -> Bool = { [weak self] in
      self.map { $0.isDisplayed && !$0.retired } ?? false
    }
    if let refusal = actionRefusal(request.id) {
      Task { @MainActor [weak self] in
        guard isStillShown() else { return }
        await self?.showCloseFailure(refusal.reason, isStillShown)
      }
      return .unavailable(refusal)
    }
    let context = actionContext()
    Task { @MainActor [weak self] in
      guard let self else { return }
      let message: String
      do {
        var result = try await dispatchAsync(request, context: context, confirmation: confirmation)
        if case .requiresConfirmation(let prompt) = result, isDisplayed,
          RuntimeLaunchBootstrap.confirmAction(prompt)
        {
          result = try await dispatchAsync(
            request, context: context, confirmation: .confirmed(prompt.id))
        }
        switch result {
        case .unavailable(let reason): message = reason.reason
        case .failed(let failure): message = failure.message
        default: return
        }
      } catch {
        message = "The close could not be confirmed. Try again."
      }
      guard isStillShown() else { return }
      await showCloseFailure(message, isStillShown)
    }
    return .succeeded(ActionDispatchReceipt(actionID: request.id))
  }

  private func sshFileAndGitContextChanged(_ paneID: PaneContentID) {
    // A preview recovered to an SSH pane in another tab depends on that pane's session too.
    guard isDisplayed, let tab = workspaceStore.selectedTabStore.selectedTab,
      tab.paneContents.contains(where: {
        $0.id == paneID || $0.filePreviewContext?.location.remote?.sourcePaneContentID == paneID
      })
    else { return }
    files.reconcile()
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

}
