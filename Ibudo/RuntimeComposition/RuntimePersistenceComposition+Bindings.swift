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
    dependencies.terminal.bootstrap.reconnectSSHProfile = { profileID in
      guard let runtime = runtimeReference.runtime else { return false }
      let request = SSHProfilesPanelActionRequests.connect(profileID)
      do {
        let result = try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
          request, context: runtime.currentActionContext(focusedWindowID: "main-window"),
          runtime: runtime.commandRoutingRuntime, source: "ssh_startup_progress",
          tracing: ActionDispatchTraceContext(
            runtimeTraceRecorder: traceRecorder)
        )
        observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
        if case .succeeded = result { return true }
      } catch {}
      return false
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
    registry.bindRemoteCommentHandler { request in
      runtimeReference.runtime?.addRemoteNvimComment(request) ?? .rejected("tool_unavailable")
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
      if RemoteToolPaletteContext.rowsChanged(previous: previous, current: snapshot),
        let captured = controller.openedContext,
        RemoteToolPaletteContext.owningPaneID(in: captured) == paneContentID
      {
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
      } else {
        projectionInvalidationObserver?()
        dependencies.inputs.ssh.publishPaneProjection(in: inputs.activeWorkspaceStore)
      }
    }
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
        coordinator.recordDispatch(request: request, result: result)
        if case .succeeded(let receipt) = result,
          receipt.actionID.rawValue == "workspace_tab.select"
        {
          runtimeReference.runtime?.refreshActionContextProjection()
        }
        if case .succeeded = result {
          if let runtime = runtimeReference.runtime {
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

enum RuntimePersistenceReconciliationPolicy {
  private static let actionIDs: Set<ActionID> = [
    "terminal.new_pane",
    "pane.focus", "pane.focus_left", "pane.focus_right", "pane.focus_up", "pane.focus_down",
    "pane.focus_in_slot", "pane.close", "pane.move_to_tab", "pane.split_down", "pane.split_right",
    "pane.swap", "pane.move_focus", "pane.goto", "pane.go_back", "pane.go_forward", "pane.go_up",
    "pane.go_down", "pane.go_left", "pane.go_right", "pane.toggle_maximize", "pane.unmaximize",
    "pane.arrange_grid", "pane.arrange_horizontal", "pane.arrange_vertical", "pane.arrange_evenly",
    "pane.balance", "file_tree.open_preview", "file_preview.open", "file_preview.refresh",
    "workspace.create", "workspace.select", "workspace.delete", "workspace.next",
    "workspace.previous",
    "workspace_tab.create", "workspace_tab.select", "workspace_tab.close",
    "workspace_tab.toggle_files_sidebar", "workspace_tab.toggle_snippets_sidebar",
    "workspace_tab.toggle_git_sidebar", "workspace_tab.toggle_ssh_sidebar",
    "workspace_tab.toggle_activity_sidebar", "workspace_tab.show_activity_sidebar",
    "workspace_tab.toggle_ports_sidebar", "workspace_tab.goto",
  ]

  static func contains(_ actionID: ActionID) -> Bool {
    actionIDs.contains(actionID)
  }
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
