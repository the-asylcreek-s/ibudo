import Bonsplit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime

@MainActor
struct RuntimeLaunchPersistenceAssembly {
  let workspaceLaunchState: WorkspaceStoreLaunchState
  let activeWorkspaceStore: WorkspaceStore
  let workspaceTabStore: WorkspaceTabStore
  let paneKeyboardFocusState: PaneKeyboardFocusState
  let workspaceRuntimeAccess: WorkspaceRuntimeAccess
  let terminalMetadataCoordinator: TerminalMetadataCoordinator
  let postDispatchObserver: ActionPostDispatchObserver?
  let workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver?
  let terminalExitRouter: TerminalExitRouter
  let actionObservationSuppressor: ActionObservationSuppressor
}

@MainActor
struct RuntimeLaunchPersistenceDependencies {
  let inputs: RuntimeLaunchInputs
  let foundation: RuntimeLaunchFoundationAssembly
  let terminal: TerminalRuntimeCompositionAssembly
  let actions: CommandRoutingLaunchActionAssembly
  let coordinator: SessionPersistenceCoordinator
}

@MainActor
struct PersistenceBindingInputs {
  let dependencies: RuntimeLaunchPersistenceDependencies
  let activeWorkspaceStore: WorkspaceStore
  let workspaceTabStore: WorkspaceTabStore
  let workspaceRuntimeAccess: WorkspaceRuntimeAccess
}

@MainActor
enum RuntimePersistenceComposition {
  static func makeCoordinator(
    inputs: RuntimeLaunchInputs,
    foundation: RuntimeLaunchFoundationAssembly,
    terminal: TerminalRuntimeCompositionAssembly,
    registry: RuntimeLaunchRegistryAssembly
  ) -> SessionPersistenceCoordinator {
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: inputs.persistence.serverSessionPersistence == nil
        ? SessionStore(database: inputs.core.database) : nil,
      serverSessionPersistence: inputs.persistence.serverSessionPersistence,
      writeSnapshotProvider: {
        SessionPersistenceWriteSnapshot(workspaceStore: foundation.workspaceStore())
      },
      actionRegistry: registry.registry,
      paneSurfaceForTab: foundation.surfaceRegistry.surface(for:),
      windowMetadataProvider: inputs.persistence.windowMetadataProvider,
      scheduler: inputs.persistence.sessionPersistenceScheduler,
      activityEventStore: foundation.activityEventStore,
      runtimeTraceRecorder: foundation.traceRecorder,
      startsApplyingRestore: foundation.startupRestoreApplication.appliesRestore,
      startsPreservingStartupRows: foundation.startupRestoreApplication.preservesSavedRows
    )
    if terminal.bootstrap.managedSSHRuntime != nil {
      coordinator.didCommitSSHPaneCreation = { [weak bootstrap = terminal.bootstrap] pane, tabID in
        bootstrap?.connectCommittedSSHPane(pane, in: tabID)
      }
    }
    foundation.persistenceSchedulingReference.coordinator = coordinator
    foundation.persistenceDiagnosticReference.coordinator = coordinator
    inputs.persistence.restoreApplicationCoordinatorHook?(coordinator)
    return coordinator
  }

  static func makeWorkspaceRouting(
    _ dependencies: RuntimeLaunchPersistenceDependencies
  ) throws -> RuntimeLaunchPersistenceAssembly {
    try Builder(dependencies: dependencies).makeAssembly()
  }

  @MainActor
  private struct Builder {
    let dependencies: RuntimeLaunchPersistenceDependencies

    func makeAssembly() throws -> RuntimeLaunchPersistenceAssembly {
      let inputs = dependencies.inputs
      let foundation = dependencies.foundation
      let workspaceLaunchState = AppShellRestorer.makeWorkspaceStoreLaunchState(
        RuntimeLaunchWorkspaceStoreInputs(
          restorePlan: inputs.persistence.restorePlan,
          workspaceIDGenerator: inputs.persistence.workspaceIDGenerator,
          workspaceTabIDGenerator: inputs.persistence.workspaceTabIDGenerator,
          paneContentIDGenerator: inputs.persistence.paneContentIDGenerator,
          defaultTerminalCWD: inputs.terminal.defaultCWD,
          workspaceTabLifecycleRecorder: foundation.workspaceTabLifecycleRecorder,
          runtimeTraceRecorder: foundation.traceRecorder,
          activityEventStore: foundation.activityEventStore
        )
      )
      foundation.workspaceStoreReference.workspaceStore = workspaceLaunchState.workspaceStore
      let activeWorkspaceStore = foundation.workspaceStore()
      let workspaceTabStore = activeWorkspaceStore.selectedTabStore
      let paneKeyboardFocusState = PaneKeyboardFocusState()
      let runtimeReference = foundation.runtimeReference
      let workspaceRuntimeAccess = WorkspaceRuntimeAccess(
        workspaceStore: activeWorkspaceStore,
        bonsplitSurfaceRegistry: foundation.surfaceRegistry,
        terminalContextProviders: {
          runtimeReference.runtime?.terminalContextProviderSnapshot()
            ?? TerminalContextProviderStore().snapshot()
        }
      )
      let focusTabActionContextProvider =
        dependencies.actions.registryAssembly.focusTabActionContextProvider
      focusTabActionContextProvider.lookup = { tabID, focusedWindowID in
        runtimeReference.runtime?.actionContext(
          tabID: tabID,
          focusedWindowID: focusedWindowID
        )
          ?? workspaceRuntimeAccess.actionContext(
            tabID: tabID,
            focusedWindowID: focusedWindowID
          )
      }
      let bindingInputs = PersistenceBindingInputs(
        dependencies: dependencies,
        activeWorkspaceStore: activeWorkspaceStore,
        workspaceTabStore: workspaceTabStore,
        workspaceRuntimeAccess: workspaceRuntimeAccess
      )
      bindSSHProcessProjection(bindingInputs)
      let terminalMetadataCoordinator = makeMetadataBinding(bindingInputs)
      let observers = makePersistenceObservers(bindingInputs)
      let terminalExitRouter = makeTerminalExitRouter(
        bindingInputs,
        workspaceTabMutationObserver: observers.workspaceTabMutationObserver
      )
      let coordinator = dependencies.coordinator
      let actionObservationSuppressor: ActionObservationSuppressor = { request, perform in
        coordinator.withActionMediatedObservationSuppression(
          for: request,
          perform: perform
        )
      }
      return RuntimeLaunchPersistenceAssembly(
        workspaceLaunchState: workspaceLaunchState,
        activeWorkspaceStore: activeWorkspaceStore,
        workspaceTabStore: workspaceTabStore,
        paneKeyboardFocusState: paneKeyboardFocusState,
        workspaceRuntimeAccess: workspaceRuntimeAccess,
        terminalMetadataCoordinator: terminalMetadataCoordinator,
        postDispatchObserver: observers.postDispatchObserver,
        workspaceTabMutationObserver: observers.workspaceTabMutationObserver,
        terminalExitRouter: terminalExitRouter,
        actionObservationSuppressor: actionObservationSuppressor
      )
    }
  }
}

@MainActor
private struct PersistenceEndpointInputs {
  let identity: LocalControlRuntimeIdentity
  let workspaceStore: WorkspaceStore
  let commandRoutingRuntime: CommandRoutingRuntime
  let runtimeTraceRecorder: RuntimeTraceRecorder
  let postDispatchObserver: ActionPostDispatchObserver?
  let terminalContextProviders: @MainActor () -> TerminalContextProviderStoreSnapshot
  let nvimLifecycle: LocalControlNvimProviderLifecycle
  let tmuxLifecycle: LocalControlTmuxIdentityLifecycle
  let factory: LocalControlEndpointFactory
}

@MainActor
extension RuntimePersistenceComposition {
  static func startLocalControl(
    inputs: RuntimeLaunchInputs,
    foundation: RuntimeLaunchFoundationAssembly,
    terminal: TerminalRuntimeCompositionAssembly,
    persistence: RuntimeLaunchPersistenceAssembly,
    commandRoutingRuntime: CommandRoutingRuntime
  ) -> LocalControlEndpointLifecycle? {
    let runtimeReference = foundation.runtimeReference
    let tmuxLifecycle = makeTmuxLifecycle(runtimeReference: runtimeReference)
    var nvimLifecycle =
      if inputs.persistence.serverSessionPersistence == nil {
        makeNvimLifecycle(runtimeReference: runtimeReference)
      } else {
        LocalControlNvimProviderLifecycle(acceptsRegistration: false)
      }
    nvimLifecycle.commentFailure = { request, response in
      NvimCommentActivityRecorder.recordLocalFailure(
        request: request, response: response, workspaceStore: persistence.activeWorkspaceStore,
        activityEventStore: foundation.activityEventStore)
    }
    let endpoint = startEndpoint(
      PersistenceEndpointInputs(
        identity: terminal.localControlRuntimeIdentity,
        workspaceStore: persistence.activeWorkspaceStore,
        commandRoutingRuntime: commandRoutingRuntime,
        runtimeTraceRecorder: foundation.traceRecorder,
        postDispatchObserver: persistence.postDispatchObserver,
        terminalContextProviders: {
          runtimeReference.runtime?.terminalContextProviderSnapshot()
            ?? TerminalContextProviderStore().snapshot()
        },
        nvimLifecycle: nvimLifecycle,
        tmuxLifecycle: tmuxLifecycle,
        factory: inputs.tools.localControlEndpointFactory
      )
    )
    terminal.localControlEndpointReference.endpoint = endpoint
    terminal.bootstrap.prepareExistingTerminals(
      in: persistence.workspaceTabStore,
      launchMode: persistence.workspaceLaunchState.initialTerminalLaunchMode
    )
    return endpoint
  }

  private static func makeNvimLifecycle(
    runtimeReference: RuntimeReference
  ) -> LocalControlNvimProviderLifecycle {
    LocalControlNvimProviderLifecycle(
      tmuxIdentityValidator: LocalControlNvimTmuxIdentityValidator(
        currentRoute: { paneID in
          runtimeReference.runtime?.tmuxIdentityHint(for: paneID)
        },
        paneValidationFailure: { identity, paneID in
          guard let runtime = runtimeReference.runtime else {
            return .paneMissing
          }
          return await runtime.nvimTmuxPaneValidationFailure(identity, for: paneID)
        }
      ),
      register: { provider, paneID in
        runtimeReference.runtime?.recordNvimRegistration(provider, for: paneID) ?? false
      },
      update: { provider, paneID in
        runtimeReference.runtime?.recordNvimUpdate(provider, for: paneID) ?? false
      },
      heartbeat: {
        surfaceIdentity, instanceID, lastSeenAt, staleAfter, receivedAt, paneID in
        runtimeReference.runtime?.recordNvimHeartbeat(
          surfaceIdentity: surfaceIdentity,
          instanceID: instanceID,
          lastSeenAt: lastSeenAt,
          staleAfter: staleAfter,
          receivedAt: receivedAt,
          for: paneID
        ) ?? false
      },
      unregister: { surfaceIdentity, instanceID, paneID in
        runtimeReference.runtime?.unregisterNvimProvider(
          surfaceIdentity: surfaceIdentity,
          instanceID: instanceID,
          for: paneID
        )
          ?? false
      },
      provider: { surfaceIdentity, paneID in
        runtimeReference.runtime?.nvimProvider(surfaceIdentity: surfaceIdentity, for: paneID)
          ?? NvimTerminalContextProviderSnapshot()
      },
      activeProvider: { paneID in
        runtimeReference.runtime?.terminalContextProviderSnapshot().nvimProvider(for: paneID)
          ?? NvimTerminalContextProviderSnapshot()
      },
      surfaceIdentities: { paneID in
        runtimeReference.runtime?.nvimSurfaceIdentities(for: paneID) ?? []
      }
    )
  }

  private static func makeTmuxLifecycle(
    runtimeReference: RuntimeReference
  ) -> LocalControlTmuxIdentityLifecycle {
    var lifecycle = LocalControlTmuxIdentityLifecycle(
      register: { hint, instanceID in
        guard let runtime = runtimeReference.runtime else {
          return .instanceMismatch
        }
        let result = runtime.recordTmuxIdentityHintResult(hint, instanceID: instanceID)
        if result.isAccepted {
          runtime.scheduleTmuxContextRefreshIfNeeded(for: hint.paneContentID)
        }
        return result
      },
      update: { hint, instanceID in
        guard let runtime = runtimeReference.runtime else {
          return .instanceMismatch
        }
        let result = runtime.updateTmuxIdentityHintResult(hint, instanceID: instanceID)
        if result.isAccepted {
          runtime.scheduleTmuxContextRefreshIfNeeded(for: hint.paneContentID)
        }
        return result
      },
      heartbeat: { instanceID, observedAt, paneID in
        runtimeReference.runtime?.refreshTmuxIdentityHint(
          instanceID: instanceID,
          observedAt: observedAt,
          for: paneID
        ) ?? false
      },
      unregister: { instanceID, paneID in
        runtimeReference.runtime?.unregisterTmuxIdentityHint(instanceID: instanceID, for: paneID)
          ?? false
      },
      identityHint: { paneID in
        runtimeReference.runtime?.tmuxIdentityHint(for: paneID)
      }
    )
    lifecycle.contextPreflight = { context in
      guard let runtime = runtimeReference.runtime else {
        return context
      }
      return await runtime.contextForCwdSensitiveAction(from: context)
    }
    return lifecycle
  }

  private static func startEndpoint(
    _ inputs: PersistenceEndpointInputs
  ) -> LocalControlEndpointLifecycle? {
    let span = inputs.runtimeTraceRecorder.startSpan(
      name: "startup.local_control",
      category: .startup
    )
    do {
      let endpoint = try inputs.factory(
        inputs.identity,
        inputs.workspaceStore,
        inputs.commandRoutingRuntime,
        inputs.runtimeTraceRecorder,
        inputs.postDispatchObserver,
        inputs.terminalContextProviders,
        inputs.nvimLifecycle,
        inputs.tmuxLifecycle
      )
      span.finish(
        status: .succeeded,
        attributes: ["local_control.status": .string(endpoint == nil ? "disabled" : "started")]
      )
      return endpoint
    } catch {
      span.finish(
        status: .succeeded,
        attributes: [
          "local_control.status": .string("degraded"),
          "local_control.error": .string(String(describing: error)),
        ]
      )
      return nil
    }
  }
}
