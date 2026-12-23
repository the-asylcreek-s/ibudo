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
      serverSessionPersistence: inputs.persistence.serverSessionPersistence,
      writeSnapshotProvider: {
        SessionPersistenceWriteSnapshot(workspaceStore: foundation.workspaceStore())
      },
      actionRegistry: registry.registry,
      windowMetadataProvider: inputs.persistence.windowMetadataProvider,
      scheduler: inputs.persistence.sessionPersistenceScheduler,
      activityEventStore: foundation.activityEventStore,
      runtimeTraceRecorder: foundation.traceRecorder,
      startsApplyingRestore: foundation.startupRestoreApplication.appliesRestore
    )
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
      foundation.surfaceRegistry.workspaceStore = foundation.workspaceStore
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
      bindTerminalProcessExit(bindingInputs)
      return RuntimeLaunchPersistenceAssembly(
        workspaceLaunchState: workspaceLaunchState,
        activeWorkspaceStore: activeWorkspaceStore,
        workspaceTabStore: workspaceTabStore,
        paneKeyboardFocusState: paneKeyboardFocusState,
        workspaceRuntimeAccess: workspaceRuntimeAccess,
        terminalMetadataCoordinator: terminalMetadataCoordinator,
        postDispatchObserver: observers.postDispatchObserver,
        workspaceTabMutationObserver: observers.workspaceTabMutationObserver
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
  let contextPreflight: LocalControlContextReadPreflight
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
        contextPreflight: { context in
          guard let runtime = runtimeReference.runtime else { return context }
          return await runtime.contextForCwdSensitiveAction(from: context)
        },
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
        inputs.contextPreflight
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
