import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoTerminalRuntime

@MainActor
struct TerminalRuntimeCompositionAssembly {
  let registryAssembly: TerminalRuntimeRegistryAssembly
  let localControlRuntimeIdentity: LocalControlRuntimeIdentity
  let localControlEndpointReference: LocalControlEndpointReference
  let tmuxIdentityRegistry: TmuxIdentityRegistry
  let bootstrap: TerminalRuntimeBootstrap
  let configActions: TerminalConfigActionHandlers
  let configurationOwner: AppConfigurationOwner?
  let tmuxContextProvider: TmuxContextProvider
}

@MainActor
extension TerminalRuntimeBootstrap {
  static func makeCompositionAssembly(
    inputs: RuntimeLaunchInputs,
    foundation: RuntimeLaunchFoundationAssembly
  ) -> TerminalRuntimeCompositionAssembly {
    let runtimeTraceRecorder = foundation.traceRecorder
    let activityEventStore = foundation.activityEventStore
    let workspaceStoreReference = foundation.workspaceStoreReference
    let initialRegistryAssembly = makeRegistryAssembly(
      inputs: TerminalRuntimeRegistryInputs(
        configuration: inputs.core.configuration,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityEventStore,
        adapterFactory: inputs.terminal.adapterFactory,
        sshRemoteCapabilityRuntime: inputs.terminal.sshRemoteCapabilityRuntimeFactory()
      )
    )
    let localControlRuntimeIdentity = LocalControlRuntimeIdentity()
    let localControlEndpointReference = LocalControlEndpointReference()
    let endpointReference = localControlEndpointReference
    let identity = localControlRuntimeIdentity
    let workspaceReference = workspaceStoreReference
    LocalServerService.serverReady = { [endpointReference, identity] serverID in
      guard serverID != identity.appBootID else { return }
      identity.adoptServerID(serverID)
      (endpointReference.endpoint as? LocalControlEndpointRuntime)?.republish(appBootID: serverID)
    }
    let localControlEnvironmentProvider: TerminalLocalControlEnvironmentProvider
    localControlEnvironmentProvider = {
      [endpointReference, identity, workspaceReference] workspaceTabID, _ in
      guard
        let endpoint = endpointReference.endpoint,
        let owner = workspaceReference.resolved().workspace(
          containingTabID: workspaceTabID
        )
      else {
        return nil
      }
      return TerminalLocalControlEnvironmentContext(
        socketPath: endpoint.socketPath,
        appBootID: identity.appBootID,
        workspaceID: owner.workspaceID
      )
    }
    let launchAssembly = makeLaunchAssembly(
      inputs: TerminalRuntimeLaunchInputs(
        registryAssembly: initialRegistryAssembly,
        defaultCWD: inputs.terminal.defaultCWD,
        runtimeTraceRecorder: runtimeTraceRecorder,
        activityEventStore: activityEventStore,
        configuration: inputs.core.configuration,
        localControlEnvironmentProvider: localControlEnvironmentProvider,
        cwdWarningRecorder: { [runtimeTraceRecorder] warning in
          recordCWDWarning(
            warning,
            runtimeTraceRecorder: runtimeTraceRecorder
          )
        }
      )
    )
    let registryAssembly = launchAssembly.registryAssembly
    let configurationOwner = inputs.core.configuration.map {
      AppConfigurationOwner(configuration: $0, activityEventStore: activityEventStore)
    }
    let reloadCoordinator = TerminalConfigReloadCoordinator(
      storeProvider: { workspaceStoreReference.resolved().selectedTabStore },
      allStoreProvider: { workspaceStoreReference.resolved().workspaces.map(\.tabStore) },
      registry: registryAssembly.registry, activityEventStore: activityEventStore)
    configurationOwner?.applyTerminals = reloadCoordinator.reload
    launchAssembly.bootstrap.configurationProvider = { configurationOwner?.current }
    let configurationProvider = TerminalConfigReloadConfigurationProvider(
      configuration: inputs.core.configuration, owner: configurationOwner)

    return TerminalRuntimeCompositionAssembly(
      registryAssembly: registryAssembly,
      localControlRuntimeIdentity: localControlRuntimeIdentity,
      localControlEndpointReference: localControlEndpointReference,
      tmuxIdentityRegistry: TmuxIdentityRegistry(),
      bootstrap: launchAssembly.bootstrap,
      configActions: TerminalConfigActionHandlers.reloadBacked(
        reloadCoordinator, configurationProvider: configurationProvider),
      configurationOwner: configurationOwner,
      tmuxContextProvider: TmuxContextProvider(runner: inputs.tools.tmuxCommandRunner)
    )
  }

  private static func recordCWDWarning(
    _ warning: TerminalCWDResolutionWarning,
    runtimeTraceRecorder: RuntimeTraceRecorder
  ) {
    runtimeTraceRecorder.startSpan(
      name: "terminal.cwd.invalid_fallback",
      category: .paneLifecycle,
      attributes: [
        "workspace_tab_id": .string(warning.workspaceTabID.rawValue),
        "pane_content_id": .string(warning.paneContentID.rawValue),
        "diagnostic.code": .string(warning.diagnosticCode),
      ]
    ).finish(status: .succeeded)
  }
}
