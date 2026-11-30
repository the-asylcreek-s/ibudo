import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoTerminalRuntime

@MainActor
struct RuntimePersistenceObserverAssembly {
  let postDispatchObserver: ActionPostDispatchObserver?
  let workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver?
}

@MainActor
private struct PersistenceMutationInputs {
  let registry: ActionRegistry
  let isDurableSessionAction: (ActionID) -> Bool
  let identity: LocalControlRuntimeIdentity
  let workspaceStore: WorkspaceStore
}

@MainActor
extension RuntimePersistenceComposition {
  static func bindSSHProcessProjection(_ inputs: PersistenceBindingInputs) {
    let dependencies = inputs.dependencies
    let registry = dependencies.terminal.registryAssembly.registry
    let runtimeReference = dependencies.foundation.runtimeReference
    let projectionInvalidationObserver =
      dependencies.inputs.presentation.workspaceProjectionInvalidationObserver
    let traceRecorder = dependencies.foundation.traceRecorder
    let reconnect: @MainActor (PaneContentID) async -> Bool = { paneID in
      guard let runtime = runtimeReference.runtime else { return false }
      return await reconnectSSHPane(
        paneID, runtime: runtime,
        tracing: ActionDispatchTraceContext(runtimeTraceRecorder: traceRecorder))
    }
    dependencies.terminal.bootstrap.reconnectSSHPane = reconnect
    registry.bindManagedSSHReconnectHandler { paneID in
      Task { @MainActor in _ = await reconnect(paneID) }
    }
    registry.bindSSHStartupProgressHandler { paneContentID, progress in
      guard
        let owner = inputs.activeWorkspaceStore.workspace(containingPaneContentID: paneContentID),
        owner.tabStore.updateSSHStartupProgress(progress, for: paneContentID)
      else { return }
      if let tab = owner.tabStore.tabs.first(where: {
        $0.paneContents.contains { $0.id == paneContentID }
      }), let pane = tab.paneContents.first(where: { $0.id == paneContentID }) {
        dependencies.foundation.surfaceRegistry.surface(for: tab.id)?.updatePaneContent(pane)
      }
      if let runtime = runtimeReference.runtime {
        runtime.refreshActionContextProjectionWithoutCommandPaletteRefresh()
        if !progress.isRunning {
          runtime.diffRuntimeCoordinator.resumeChangesAfterExecutionStartup(for: paneContentID)
        }
      } else {
        projectionInvalidationObserver?()
      }
    }
    if let comments = dependencies.inputs.persistence.serverSessionPersistence?.sharedComposerComments {
      registry.bindRemoteCommentHandler { request in
        guard let runtime = runtimeReference.runtime else { return .rejected("tool_unavailable") }
        return await runtime.addRemoteNvimComment(request, to: comments)
      }
    }
    registry.bindRemoteToolTransitionHandler { paneContentID, snapshot in
      guard let runtime = runtimeReference.runtime else { return }
      let previousProviders = runtime.terminalContextProviderSnapshot()
      let previous = previousProviders.remoteToolProvider(for: paneContentID)
      runtime.terminalToolRuntimeCoordinator.terminalContextProviders
        .recordRemoteToolProvider(snapshot, for: paneContentID)
      #if DEBUG
        traceRemoteContextChange(previous: previous, current: snapshot, paneID: paneContentID,
          oldGeneration: previousProviders.generation(for: paneContentID),
          newGeneration: runtime.terminalContextProviderSnapshot().generation(for: paneContentID),
          recorder: traceRecorder)
      #endif
      runtime.refreshActionContextProjectionWithoutCommandPaletteRefresh()
      let controller = runtime.terminalToolRuntimeCoordinator.commandPaletteController
      guard RemoteToolPaletteContext.rowsChanged(previous: previous, current: snapshot),
        let captured = controller.openedContext
      else { return }
      if runtime.workspaceServices.isLocal, captured.selectedPane?.id == paneContentID,
        captured.selectedPane?.kind == .sshTerminal
      {
        refreshSSHFilePalette(in: runtime, for: paneContentID)
      } else if RemoteToolPaletteContext.owningPaneID(in: captured) == paneContentID {
        controller.refreshResultsIfOpen(
          replacingContext:
            RemoteToolPaletteContext.refreshing(captured, current: snapshot))
      }
    }
    registry.bindSSHProcessTransitionHandler { paneContentID, snapshot in
      guard
        let owner = inputs.activeWorkspaceStore.workspace(
          containingPaneContentID: paneContentID
        ),
        owner.tabStore.updateSSHTerminalProcessState(
          snapshot.state,
          for: paneContentID
        )
      else {
        return
      }
      if let runtime = runtimeReference.runtime {
        runtime.refreshActionContextProjectionWithoutCommandPaletteRefresh()
        runtime.refreshSSHProfilePaneProjection()
      } else {
        projectionInvalidationObserver?()
        dependencies.inputs.ssh.publishPaneProjection(in: inputs.activeWorkspaceStore)
      }
    }
    registry.bindSSHRemoteCapabilityTransitionHandler { paneContentID, snapshot in
      guard
        let owner = inputs.activeWorkspaceStore.workspace(
          containingPaneContentID: paneContentID
        ),
        owner.tabStore.updateSSHTerminalRemoteCapability(snapshot, for: paneContentID)
      else {
        return
      }
      if let runtime = runtimeReference.runtime {
        runtime.refreshActionContextProjectionWithoutCommandPaletteRefresh()
        runtime.refreshSSHProfilePaneProjection()
        refreshSSHFilePalette(in: runtime, for: paneContentID)
      } else {
        projectionInvalidationObserver?()
        dependencies.inputs.ssh.publishPaneProjection(in: inputs.activeWorkspaceStore)
      }
    }
    registry.bindSSHRemoteCWDTransitionHandler { paneContentID, snapshot in
      guard
        let owner = inputs.activeWorkspaceStore.workspace(
          containingPaneContentID: paneContentID
        ),
        owner.tabStore.updateSSHTerminalReportedRemoteCWD(
          snapshot?.location,
          for: paneContentID
        )
      else {
        return
      }
      if let runtime = runtimeReference.runtime {
        runtime.refreshActionContextProjectionWithoutCommandPaletteRefresh()
        runtime.refreshSSHProfilePaneProjection()
        refreshSSHFilePalette(in: runtime, for: paneContentID)
      } else {
        projectionInvalidationObserver?()
        dependencies.inputs.ssh.publishPaneProjection(in: inputs.activeWorkspaceStore)
      }
    }
  }

  private static func refreshSSHFilePalette(in runtime: IbudoRuntime, for paneID: PaneContentID) {
    let palette = runtime.commandPaletteController
    guard runtime.workspaceServices.isLocal, palette.isOpen,
      palette.openedContext?.selectedPane?.id == paneID,
      palette.openedContext?.selectedPane?.kind == .sshTerminal
    else { return }
    let context = runtime.currentActionContextSnapshot(
      focusedWindowID: palette.openedContext?.focusedWindowID)
    guard context.selectedPane?.id == paneID else { return }
    palette.refreshResultsIfOpen(replacingContext: context)
  }

  static func makeMetadataBinding(
    _ inputs: PersistenceBindingInputs
  ) -> TerminalMetadataCoordinator {
    let dependencies = inputs.dependencies
    let launchInputs = dependencies.inputs
    let foundation = dependencies.foundation
    let terminal = dependencies.terminal
    let runtimeReference = foundation.runtimeReference
    let resolvedWorkspaceStore = foundation.workspaceStore
    let runtimeTraceRecorder = foundation.traceRecorder
    let activityEventStore = foundation.activityEventStore
    let persistenceSchedulingReference = foundation.persistenceSchedulingReference
    let metadataProjectionInvalidationObserver =
      launchInputs.terminal.metadataProjectionInvalidationObserver
    let workspaceProjectionInvalidationObserver =
      launchInputs.presentation.workspaceProjectionInvalidationObserver
    let terminalMetadataVisiblePaneSync = launchInputs.terminal.metadataVisiblePaneSync
    let controllerReference = foundation.controllerReference
    let localControlRuntimeIdentity = terminal.localControlRuntimeIdentity
    let workspaceRuntimeAccess = inputs.workspaceRuntimeAccess
    let assembly = TerminalRuntimeBootstrap.bindMetadata(
      inputs: TerminalRuntimeMetadataInputs(
        workspaceTabStore: inputs.workspaceTabStore,
        registry: terminal.registryAssembly.registry,
        traceRecorder: { event in
          TerminalRuntimeBootstrap.recordTraceEvent(
            event,
            runtimeTraceRecorder: runtimeTraceRecorder,
            activityEventStore: activityEventStore
          )
        },
        activityEventStore: activityEventStore,
        scheduler: launchInputs.terminal.metadataScheduler,
        paneOwnerProvider: { paneContentID in
          resolvedWorkspaceStore().workspace(containingPaneContentID: paneContentID)
        },
        selectedWorkspaceTabStoreProvider: {
          resolvedWorkspaceStore().selectedTabStore
        },
        onSessionMetadataChanged: {
          persistenceSchedulingReference.coordinator?.scheduleDebouncedWrite(
            reason: "terminal.metadata"
          )
        },
        onProjectionInvalidated: {
          metadataProjectionInvalidationObserver?()
        },
        onTerminalWorkingDirectoryReported: { paneID, reportedCWD, didMutateStore in
          if let runtime = runtimeReference.runtime,
            didMutateStore
              || runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).activePaneCWD
                != reportedCWD
          {
            runtime.terminalToolRuntimeCoordinator.scheduleTmuxContextRefreshIfNeeded(
              for: paneID, refreshEvenIfAvailable: true
            )
          }
          guard didMutateStore else { return }
          workspaceProjectionInvalidationObserver?()
          runtimeReference.runtime?.scheduleFileTreeRuntimeReconcile()
          runtimeReference.runtime?.scheduleGitFocusedRepoRuntimeReconcile()
          refreshCommandPaletteResultsIfOpen(
            controller: controllerReference.controller
          ) { focusedWindowID in
            runtimeReference.runtime?.currentActionContext(focusedWindowID: focusedWindowID)
              ?? workspaceRuntimeAccess.selectedActionContext(
                focusedWindowID: focusedWindowID
              )
          }
          localControlRuntimeIdentity.recordContextMutation(
            from: resolvedWorkspaceStore()
          )
        },
        syncVisiblePaneContent: { workspaceTabID, paneContent in
          terminalMetadataVisiblePaneSync?(workspaceTabID, paneContent)
        }
      )
    )
    assembly.coordinator.serverOwnsOrdinaryMetadata = dependencies.coordinator.usesServerTerminalMetadata
    return assembly.coordinator
  }

  static func makePersistenceObservers(
    _ inputs: PersistenceBindingInputs
  ) -> RuntimePersistenceObserverAssembly {
    let dependencies = inputs.dependencies
    let runtimeReference = dependencies.foundation.runtimeReference
    let coordinator = dependencies.coordinator
    let providedPostDispatchObserver = dependencies.inputs.presentation.postDispatchObserver
    let providedWorkspaceTabMutationObserver =
      dependencies.inputs.presentation.workspaceTabMutationObserver
    let mutationInputs = PersistenceMutationInputs(
      registry: dependencies.actions.registryAssembly.registry,
      isDurableSessionAction: coordinator.isDurableSessionAction,
      identity: dependencies.terminal.localControlRuntimeIdentity,
      workspaceStore: inputs.activeWorkspaceStore
    )
    let postDispatchObserver = composeActionPostDispatchObservers(
      providedPostDispatchObserver,
      { request, result in
        guard runtimeReference.runtime?.remoteServers.routedActionTarget.isLocal != false
        else { return }
        coordinator.recordDispatch(request: request, result: result)
        if case .succeeded(let receipt) = result,
          receipt.actionID.rawValue == "workspace_tab.select"
        {
          runtimeReference.runtime?.refreshActionContextProjection()
        }
        if case .succeeded = result {
          if let runtime = runtimeReference.runtime {
            runtime.observeOwnerComposerTabs()
            runtime.terminalMetadataCoordinator.retryPendingNotifications()
            runtime.refreshSSHProfilePaneProjection()
          } else {
            dependencies.inputs.ssh.publishPaneProjection(in: inputs.activeWorkspaceStore)
          }
          if request.id == "file_tree.open_preview" {
            runtimeReference.runtime?.scheduleFilePreviewRuntimeReconcile(
              previewWatchOnly: true
            )
          } else if RuntimePersistenceReconciliationPolicy.contains(request.id) {
            runtimeReference.runtime?.scheduleFilePreviewRuntimeReconcile()
            runtimeReference.runtime?.scheduleFileTreeRuntimeReconcile()
            runtimeReference.runtime?.scheduleGitFocusedRepoRuntimeReconcile()
          }
        }
        recordContextMutationIfNeeded(
          request: request,
          result: result,
          inputs: mutationInputs
        )
      }
    )
    let workspaceTabMutationObserver = composeWorkspaceTabStoreMutationObservers(
      providedWorkspaceTabMutationObserver,
      { notification in
        if case .succeeded = notification.result {
          if let runtime = runtimeReference.runtime {
            runtime.observeOwnerComposerTabs()
            runtime.refreshSSHProfilePaneProjection()
          } else {
            dependencies.inputs.ssh.publishPaneProjection(in: inputs.activeWorkspaceStore)
          }
          runtimeReference.runtime?.removeTerminalContextProviders(
            for: notification.removedTerminalPaneIDs
          )
        }
        coordinator.recordWorkspaceTabStoreMutation(notification)
        recordWorkspaceTabMutationIfNeeded(notification, inputs: mutationInputs)
      }
    )
    return RuntimePersistenceObserverAssembly(
      postDispatchObserver: postDispatchObserver,
      workspaceTabMutationObserver: workspaceTabMutationObserver
    )
  }

  static func makeTerminalExitRouter(
    _ inputs: PersistenceBindingInputs,
    workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver?
  ) -> TerminalExitRouter {
    let dependencies = inputs.dependencies
    let foundation = dependencies.foundation
    let terminal = dependencies.terminal
    let resolvedWorkspaceStore = foundation.workspaceStore
    let terminalRuntimeRegistry = terminal.registryAssembly.registry
    let terminalRuntimeBootstrap = terminal.bootstrap
    let bonsplitWorkspaceTabSurfaceRegistry = foundation.surfaceRegistry
    let runtimeTraceRecorder = foundation.traceRecorder
    let activityEventStore = foundation.activityEventStore
    let runtimeReference = foundation.runtimeReference
    let lastPaneExitPolicy =
      dependencies.inputs.core.configuration?.config.terminal
      .whenLastPaneExits ?? .default
    let assembly = TerminalRuntimeBootstrap.bindExitRouting(
      inputs: TerminalRuntimeExitInputs(
        store: inputs.workspaceTabStore,
        registry: terminalRuntimeRegistry,
        bootstrap: terminalRuntimeBootstrap,
        surfaceRegistry: bonsplitWorkspaceTabSurfaceRegistry,
        lastPaneExitPolicy: lastPaneExitPolicy,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityEventStore,
        paneOwnerProvider: { paneContentID in
          resolvedWorkspaceStore().workspace(containingPaneContentID: paneContentID)
        },
        selectedWorkspaceTabStoreProvider: {
          resolvedWorkspaceStore().selectedTabStore
        },
        workspaceTabMutationObserver: workspaceTabMutationObserver,
        focusPane: { paneID, tabID in
          guard let runtime = runtimeReference.runtime else {
            return
          }
          _ = runtime.focusPaneKeyboardOwner(
            paneID,
            tabID: tabID,
            context: runtime.currentActionContext(focusedWindowID: nil),
            reason: .paneFocusAction
          )
        }
      )
    )
    assembly.router.sessionPersistence = dependencies.coordinator
    return assembly.router
  }

  private static func recordContextMutationIfNeeded(
    request: ActionRequest,
    result: ActionDispatchResult,
    inputs: PersistenceMutationInputs
  ) {
    guard case .succeeded(let receipt) = result else {
      return
    }
    guard
      inputs.isDurableSessionAction(receipt.actionID)
        || actionMutatesSession(receipt.actionID, registry: inputs.registry)
    else {
      return
    }
    inputs.identity.recordContextMutation(from: inputs.workspaceStore)
  }

  private static func recordWorkspaceTabMutationIfNeeded(
    _ notification: WorkspaceTabStoreMutationNotification,
    inputs: PersistenceMutationInputs
  ) {
    guard case .succeeded(let receipt) = notification.result else {
      return
    }
    guard
      notification.persistsSession
        || inputs.isDurableSessionAction(receipt.actionID)
        || actionMutatesSession(receipt.actionID, registry: inputs.registry)
    else {
      return
    }
    inputs.identity.recordContextMutation(from: inputs.workspaceStore)
  }

  private static func actionMutatesSession(
    _ actionID: ActionID,
    registry: ActionRegistry
  ) -> Bool {
    registry.descriptor(for: actionID)?.sideEffects.contains(.mutatesSession) == true
  }
}

@MainActor
private func refreshCommandPaletteResultsIfOpen(
  controller: CommandPaletteController?,
  replacementContext: @MainActor (String?) -> ActionContextSnapshot
) {
  guard let controller, controller.isOpen else {
    return
  }
  controller.refreshResultsIfOpen(
    replacingContext: replacementContext(controller.openedContext?.focusedWindowID)
  )
}

#if DEBUG
extension RuntimePersistenceComposition {
  private static func traceRemoteContextChange(previous: RemoteToolProviderSnapshot?, current: RemoteToolProviderSnapshot?,
    paneID: PaneContentID, oldGeneration: UInt64, newGeneration: UInt64, recorder: RuntimeTraceRecorder) {
    guard oldGeneration != newGeneration else { return }
    var changed: [String] = []
    if previous?.address != current?.address { changed.append("session.address") }
    let old = previous?.registrations ?? [], new = current?.registrations ?? []
    if old.map(\.address) != new.map(\.address) { changed.append("registration.addresses_or_order") }
    for next in new {
      guard let prior = old.first(where: { $0.address == next.address }) else { continue }
      let fields: [(String, Bool)] = [
        ("registration.id", prior.registrationID != next.registrationID),
        ("registration.generation", prior.registrationGeneration != next.registrationGeneration),
        ("capability.id", prior.capabilityID != next.capabilityID),
        ("cwd", prior.cwd != next.cwd), ("capabilities", prior.capabilities != next.capabilities),
        ("current_file", prior.currentFile != next.currentFile), ("buffers", prior.buffers != next.buffers),
        ("is_current", prior.isCurrent != next.isCurrent), ("tmux_pane_id", prior.tmuxPaneID != next.tmuxPaneID),
        ("tmux.server", prior.tmux?.serverID != next.tmux?.serverID),
        ("tmux.session", prior.tmux?.sessionID != next.tmux?.sessionID),
        ("tmux.window", prior.tmux?.windowID != next.tmux?.windowID),
        ("tmux.pane", prior.tmux?.paneID != next.tmux?.paneID),
        ("tmux.targets", prior.tmux?.targets != next.tmux?.targets)]
      changed += fields.filter(\.1).map { "\(next.address.toolKind.rawValue).\($0.0)" }
      for target in next.tmux?.targets ?? [] {
        guard let before = prior.tmux?.targets.first(where: { $0.kind == target.kind && $0.id == target.id }) else { continue }
        if before.name != target.name { changed.append("tmux.target.\(target.kind.rawValue).name") }
        if before.subtitle != target.subtitle { changed.append("tmux.target.\(target.kind.rawValue).subtitle") }
      }
    }
    recorder.startSpan(name: "debug.git_reset.remote_context_delta", category: .action, attributes: [
      "pane.id": .string(paneID.rawValue), "changed.fields": .string(Set(changed).sorted().joined(separator: ",")),
      "provider.generation.old": .number(Double(oldGeneration)), "provider.generation.new": .number(Double(newGeneration)),
      "registration.count.old": .number(Double(old.count)), "registration.count.new": .number(Double(new.count))
    ]).finish(status: .succeeded)
  }
}
#endif

/// Reconnect replaces the pane: a fresh connection to its profile opens next to it, then the
/// old pane closes. The old pane stays when the new connection can't be opened.
@MainActor
enum SSHPaneReconnect {
  typealias Dispatch =
    @MainActor (ActionRequest, ActionDispatchConfirmation) async -> ActionDispatchResult?

  /// Panes with a reconnect in flight; a repeated click must not open a second connection.
  private static var reconnectingPaneIDs: Set<PaneContentID> = []

  static func run(
    _ paneID: PaneContentID, owner: WorkspaceRuntimeOwner?, dispatch: Dispatch
  ) async -> Bool {
    guard reconnectingPaneIDs.insert(paneID).inserted else { return false }
    defer { reconnectingPaneIDs.remove(paneID) }
    guard let owner, let tabID = owner.workspaceTabID,
      let pane = owner.tabStore.tabs.first(where: { $0.id == tabID })?.paneContents
        .first(where: { $0.id == paneID }),
      case .profile(let profileID, _, _) = pane.sshTerminalContext?.launchIdentity
    else { return false }
    let target = ["workspace_tab_id": tabID.rawValue, "pane_id": paneID.rawValue]
    let paneRequest = { (id: ActionID) in
      ActionRequest(id: id, payload: target.mapValues { .string($0) })
    }
    // New panes open after the selected tab of the focused split, so select the old pane first.
    guard case .succeeded = await dispatch(paneRequest("pane.focus"), .none) else { return false }
    let connect = SSHProfilesPanelActionRequests.connect(profileID)
    guard case .succeeded = await dispatch(connect, .none) else { return false }
    let close = paneRequest("pane.close")
    if case .requiresConfirmation(let prompt) = await dispatch(close, .none),
      RuntimeLaunchBootstrap.confirmAction(prompt)
    {
      _ = await dispatch(close, .confirmed(prompt.id))
    }
    return true
  }
}

@MainActor
extension RuntimePersistenceComposition {
  static func reconnectSSHPane(
    _ paneID: PaneContentID, runtime: IbudoRuntime, tracing: ActionDispatchTraceContext
  ) async -> Bool {
    await SSHPaneReconnect.run(paneID, owner: runtime.paneOwner(for: paneID)) {
      request, confirmation in
      await dispatchReconnectStep(
        request, runtime: runtime, tracing: tracing, confirmation: confirmation)
    }
  }

  private static func dispatchReconnectStep(
    _ request: ActionRequest, runtime: IbudoRuntime, tracing: ActionDispatchTraceContext,
    confirmation: ActionDispatchConfirmation = .none
  ) async -> ActionDispatchResult? {
    guard runtime.remoteServers.activeGraph == nil else { return nil }
    guard
      let result = try? await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
        request, context: runtime.currentActionContext(focusedWindowID: "main-window"),
        runtime: runtime.commandRoutingRuntime, source: "ssh_reconnect",
        confirmation: confirmation, tracing: tracing)
    else { return nil }
    observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
    return result
  }
}
