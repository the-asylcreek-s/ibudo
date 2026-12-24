import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime

@MainActor
struct TerminalRuntimeCompositionAssembly {
  let registryAssembly: TerminalRuntimeRegistryAssembly
  let localControlRuntimeIdentity: LocalControlRuntimeIdentity
  let localControlEndpointReference: LocalControlEndpointReference
  let bootstrap: TerminalRuntimeBootstrap
  let configActions: TerminalConfigActionHandlers
  let configurationOwner: AppConfigurationOwner?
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
        adapterFactory: inputs.terminal.adapterFactory ?? { _, _, _ in
          LocalTerminalServer.makeTerminalRuntimeAdapter(connection: workspaceStoreReference.connection)
        },
        pasteboard: inputs.presentation.pasteboard
      )
    )
    let localControlRuntimeIdentity = LocalControlRuntimeIdentity()
    let localControlEndpointReference = LocalControlEndpointReference()
    let endpointReference = localControlEndpointReference
    let identity = localControlRuntimeIdentity
    let workspaceReference = workspaceStoreReference
    inputs.core.localServer.serverReady = { [endpointReference, identity] serverID in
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
    launchAssembly.bootstrap.workspaceIDProvider = { [workspaceReference] tabID in
      workspaceReference.resolved().workspace(containingTabID: tabID)?.workspaceID
    }
    // This Mac's SSH service must not serve another server's panes.
    // Without it the registry refuses them.
    if let service = inputs.ssh.connectionService,
      case .local = workspaceStoreReference.connection
    {
      launchAssembly.registryAssembly.registry.bindManagedSSHFileTransfers(to: service)
      launchAssembly.registryAssembly.registry.bindManagedSSHHelperRetry { resource in
        await GestureFailurePresenter.reporting("The remote helper could not be restarted.") {
          try await service.retryRemoteHelper(resource)
        }
      }
      launchAssembly.registryAssembly.registry.bindManagedSSHGitTransport {
        resource, sessionID, receipt in
        ServerSSHGitTransport(
          service: service,
          connection: ServerSSHGitConnection(resource: resource, sessionID: sessionID),
          receipt: receipt,
          watchNoise: { @MainActor in
            foundation.runtimeReference.runtime?.filesSettings.noise
              ?? FileTreePolicy.defaultNoiseNames
          })
      }
      launchAssembly.registryAssembly.registry.bindManagedSSHTools(managedSSHTools(service))
      launchAssembly.bootstrap.managedSSHRuntime = ManagedSSHConnectionRuntime(
        service: service, registry: launchAssembly.registryAssembly.registry,
        workspaceStore: { workspaceStoreReference.resolved() },
        didUpdate: { pane, tabID in
          inputs.ssh.refreshProfiles()
          foundation.surfaceRegistry.surface(for: tabID)?.updatePaneContent(pane)
          foundation.runtimeReference.runtime?
            .refreshActionContextProjectionWithoutCommandPaletteRefresh()
        },
        didPrepare: { [weak bootstrap = launchAssembly.bootstrap] paneID in
          bootstrap?.repairPreparedTerminalHost(paneID)
        },
        sessionCommands: { foundation.runtimeReference.runtime?.sessionCommands },
        configuration: { [weak bootstrap = launchAssembly.bootstrap] in
          bootstrap?.managedSSHConfiguration()
        })
    }
    let registryAssembly = launchAssembly.registryAssembly
    let configurationOwner = inputs.core.configuration.map {
      AppConfigurationOwner(
        configuration: $0, activityEventStore: activityEventStore,
        ghosttyFonts: { TerminalConfigRuntimeBridge().ghosttyFontDefaults(configuration: $0) })
    }
    let reloadCoordinator = TerminalConfigReloadCoordinator(
      storeProvider: { workspaceStoreReference.resolved().selectedTabStore },
      allStoreProvider: { workspaceStoreReference.resolved().workspaces.map(\.tabStore) },
      registry: registryAssembly.registry,
      forwardedTargets: {
        (foundation.runtimeReference.runtime?.remoteServers.liveGraphs ?? []).map {
          ForwardedTerminalReloadTarget(
            stores: $0.workspaceStore.workspaces.map(\.tabStore),
            registry: $0.terminalRuntimeRegistry)
        }
      },
      activityEventStore: activityEventStore)
    configurationOwner?.applyTerminals = reloadCoordinator.reload
    configurationOwner?.resolveTheme = { await AppThemeCoordinator.shared.resolveAndApply($0) }
    AppThemeCoordinator.shared.reloadTerminals = { [weak configurationOwner] in
      configurationOwner?.reloadTerminalsForTheme()
    }
    launchAssembly.bootstrap.configurationProvider = { configurationOwner?.current }
    let configurationProvider = TerminalConfigReloadConfigurationProvider(
      configuration: inputs.core.configuration, owner: configurationOwner)

    return TerminalRuntimeCompositionAssembly(
      registryAssembly: registryAssembly,
      localControlRuntimeIdentity: localControlRuntimeIdentity,
      localControlEndpointReference: localControlEndpointReference,
      bootstrap: launchAssembly.bootstrap,
      configActions: TerminalConfigActionHandlers.reloadBacked(
        reloadCoordinator, configurationProvider: configurationProvider),
      configurationOwner: configurationOwner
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

@MainActor
func managedSSHTools(_ service: ServerSSHService) -> ManagedSSHRemoteToolOperations {
  ManagedSSHRemoteToolOperations(
    read: { try await service.tools($0, sessionID: $1) },
    action: { try await service.toolAction($0, sessionID: $1, payload: $2) })
}
