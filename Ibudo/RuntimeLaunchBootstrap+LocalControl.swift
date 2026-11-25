import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics

@MainActor
extension RuntimeLaunchBootstrap {
  static func defaultLocalControlEndpointFactory(
    discoveryStore: LocalControlDiscoveryStore,
    profileSearchRuntime: SSHProfileRuntimeStore,
    remoteServers: @escaping @MainActor () -> RemoteServersRuntime? = { nil }
  ) -> LocalControlEndpointFactory {
    {
      identity, workspaceStore, commandRoutingRuntime, runtimeTraceRecorder, postDispatchObserver,
      terminalContextProviders, nvimLifecycle, tmuxLifecycle in
      try LocalControlEndpointRuntime.start(
        store: discoveryStore,
        identity: identity,
        workspaceStore: workspaceStore,
        dispatcher: commandRoutingRuntime.dispatcher,
        runtimeTraceRecorder: runtimeTraceRecorder,
        bundleID: Bundle.main.bundleIdentifier ?? "com.ibudo.app",
        pid: getpid(),
        capabilities: LocalControlActionAllowlist.endpointCapabilityStrings,
        actions: LocalControlActionAllowlist.allowedActionIDs.map(\.rawValue),
        terminalContextProviders: terminalContextProviders,
        nvimLifecycle: nvimLifecycle,
        tmuxLifecycle: tmuxLifecycle,
        contextPreflight: tmuxLifecycle.contextPreflight,
        sshProfilesSnapshot: { profileSearchRuntime.snapshot },
        remoteServers: remoteServers,
        runAction: { request, context, confirmation in
          let result = commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(request)
          {
            dispatchWithTrace(
              request,
              context: context,
              runtime: commandRoutingRuntime,
              source: "local_control",
              confirmation: confirmation,
              tracing: ActionDispatchTraceContext(runtimeTraceRecorder: runtimeTraceRecorder)
            )
          }
          if !SSHSecretInsertionActionID.contains(request.id) {
            postDispatchObserver?(request, result)
          }
          return result
        },
        runActionAsync: localControlAsyncRunner(
          commandRoutingRuntime: commandRoutingRuntime,
          runtimeTraceRecorder: runtimeTraceRecorder,
          postDispatchObserver: postDispatchObserver)
      )
    }
  }

  static func localControlAsyncRunner(
    commandRoutingRuntime: CommandRoutingRuntime,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    postDispatchObserver: ActionPostDispatchObserver?
  ) -> LocalControlAsyncActionRunner {
    return { request, context, confirmation in
      let result = try await dispatchWithTraceAsync(
        request,
        context: context,
        runtime: commandRoutingRuntime,
        source: "local_control",
        confirmation: confirmation,
        tracing: ActionDispatchTraceContext(runtimeTraceRecorder: runtimeTraceRecorder)
      )
      postDispatchObserver?(request, result)
      return result
    }
  }
}
