import Bonsplit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage

@MainActor
struct RuntimeLaunchPreludeAssembly {
  let traceRecorder: RuntimeTraceRecorder
  let localPortDiscoveryStore: LocalPortDiscoveryStore
}

@MainActor
struct RuntimeLaunchFoundationAssembly {
  let prelude: RuntimeLaunchPreludeAssembly
  let usageStore: CommandUsageStore
  let snippetStore: SnippetStore?
  let serverSnippets: ServerSnippetsRuntime?
  let snippetLoader: SnippetRuntimeLoader
  let initialSnippets: [Snippet]
  let initialSnippetLoadState: SnippetsPanelLoadState
  let activityEventStore: any ActivityEventSink
  let usageScoreCache: CommandUsageScoreCache
  let controllerReference: CommandPaletteControllerReference
  let runtimeReference: RuntimeReference
  let persistenceDiagnosticReference: SessionPersistenceDiagnosticReference
  let persistenceSchedulingReference: SessionPersistenceSchedulingReference
  let shellActions: ShellActionHandlers
  let workspaceTabLifecycleRecorder: WorkspaceTabTraceRecorder
  let startupRestoreApplication: StartupRestoreApplicationState
  let workspaceStoreReference: WorkspaceStoreReference
  let surfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry

  var traceRecorder: RuntimeTraceRecorder { prelude.traceRecorder }
  var localPortDiscoveryStore: LocalPortDiscoveryStore { prelude.localPortDiscoveryStore }

  func workspaceStore() -> WorkspaceStore {
    workspaceStoreReference.resolved()
  }
}

@MainActor
enum RuntimeLaunchFoundationComposition {
  static func makePrelude(inputs: RuntimeLaunchInputs) -> RuntimeLaunchPreludeAssembly {
    let traceRecorder =
      inputs.core.runtimeTraceRecorder ?? defaultRuntimeTraceRecorder()
    return RuntimeLaunchPreludeAssembly(
      traceRecorder: traceRecorder,
      localPortDiscoveryStore: LocalPortDiscoveryStore(
        scanner: inputs.core.localPortScanner,
        traceRecorder: AsyncServiceTraceRecorder(traceRecorder: traceRecorder),
        diagnostics: LocalPortDiagnostics(traceRecorder: traceRecorder)
      )
    )
  }

  static func makeFoundation(
    inputs: RuntimeLaunchInputs,
    prelude: RuntimeLaunchPreludeAssembly
  ) -> RuntimeLaunchFoundationAssembly {
    let traceRecorder = prelude.traceRecorder
    let usageStore = CommandUsageStore(database: inputs.core.viewerDatabase)
    let snippetStore = inputs.files.localSnippetStore
    let serverService = ServerSnippetsService(client: inputs.core.localServer.client)
    let snippetsService = inputs.files.snippetsService ?? serverService
    let receiptService =
      inputs.files.snippetsService == nil
      ? serverService : inputs.files.snippetsService as? ServerSnippetsService
    let serverSnippets =
      snippetStore == nil
      ? ServerSnippetsRuntime(
        service: snippetsService,
        recover: {
          guard let receiptService else { throw ServerServiceError.unsupported }
          let result = try await receiptService.mutationResult(operation: $0)
          return try result.value.deleted || result.value.updatedSnippet() != nil
        }) : nil
    let snippetLoader: SnippetRuntimeLoader =
      inputs.files.snippetLoader ?? {
        if let snippetStore { return try snippetStore.listSnippets() }
        return try await snippetsService.listSnippets().value
      }
    let activityEventStore =
      inputs.core.activityEventStore
      ?? ActivityEventStore(database: inputs.core.database)
    let usageScoreCache = usageScoreCache(
      usageStore: usageStore,
      runtimeTraceRecorder: traceRecorder,
      usageScores: inputs.core.usageScores
    )
    usageScoreCache.warmIfNeeded()
    let controllerReference = CommandPaletteControllerReference()
    let runtimeReference = RuntimeReference()
    let persistenceDiagnosticReference = SessionPersistenceDiagnosticReference()
    let shellActions = makeShellActions(
      inputs: inputs,
      controllerReference: controllerReference,
      runtimeReference: runtimeReference,
      traceRecorder: traceRecorder
    )
    let workspaceTabLifecycleRecorder = WorkspaceTabTraceRecorder(
      runtimeTraceRecorder: traceRecorder
    )
    let startupRestoreApplication = AppShellRestorer.startupApplicationState(
      for: inputs.persistence.restorePlan
    )
    return RuntimeLaunchFoundationAssembly(
      prelude: prelude,
      usageStore: usageStore,
      snippetStore: snippetStore,
      serverSnippets: serverSnippets,
      snippetLoader: snippetLoader,
      initialSnippets: [],
      initialSnippetLoadState: .loading,
      activityEventStore: activityEventStore,
      usageScoreCache: usageScoreCache,
      controllerReference: controllerReference,
      runtimeReference: runtimeReference,
      persistenceDiagnosticReference: persistenceDiagnosticReference,
      persistenceSchedulingReference: SessionPersistenceSchedulingReference(),
      shellActions: shellActions,
      workspaceTabLifecycleRecorder: workspaceTabLifecycleRecorder,
      startupRestoreApplication: startupRestoreApplication,
      workspaceStoreReference: WorkspaceStoreReference(connection: .local(inputs.core.localServer)),
      surfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry()
    )
  }

  private static func defaultRuntimeTraceRecorder() -> RuntimeTraceRecorder {
    RuntimeTraceRecorder(
      writer: RuntimeTraceFileWriter(traceURL: AppDiagnosticsBootstrap.runtimeTraceURL())
    )
  }

  private static func usageScoreCache(
    usageStore: CommandUsageStore,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    usageScores: (@Sendable () throws -> [ActionID: Int])?
  ) -> CommandUsageScoreCache {
    let loadUsageScores = usageScores ?? { try usageStore.frecencyScores() }
    return CommandUsageScoreCache(
      loadScores: loadUsageScores,
      recordUse: { actionID in
        try runtimeTraceRecorder.withSpan(
          name: "storage.command_usage.record_use",
          category: .storage,
          attributes: [
            "action.id": .string(
              actionID.rawValue.hasPrefix("palette-item:") ? "palette-item" : actionID.rawValue)
          ]
        ) {
          try usageStore.recordUse(actionID: actionID)
        }
      }
    )
  }

  private static func makeShellActions(
    inputs: RuntimeLaunchInputs,
    controllerReference: CommandPaletteControllerReference,
    runtimeReference: RuntimeReference,
    traceRecorder: RuntimeTraceRecorder
  ) -> ShellActionHandlers {
    inputs.presentation.shellActions
      ?? CommandRoutingLaunchBootstrap.makeDefaultShellActions(
        RuntimeLaunchShellActionInputs(
          controllerReference: controllerReference,
          runtimeTraceRecorder: traceRecorder,
          workspaceServicesIdentity: { runtimeReference.runtime?.workspaceServicesIdentity },
          openSettings: { runtimeReference.runtime?.openSettings() },
          addServer: { runtimeReference.runtime?.openSettings(addServer: true) },
          copyToPasteboard: inputs.presentation.copyToPasteboard,
          needsCwdSensitiveContextPreflight: { context in
            guard let runtime = runtimeReference.runtime, runtime.workspaceServices.isLocal else {
              return false
            }
            return runtime.needsCwdSensitiveActionPreflight(for: context)
          },
          cwdSensitiveContext: { context in
            guard let runtime = runtimeReference.runtime else {
              return context
            }
            return await runtime.contextForCwdSensitiveAction(from: context)
          },
          cwdSensitiveWorkStarted: {
            runtimeReference.runtime?.beginCwdSensitiveTmuxWork()
          },
          cwdSensitiveWorkFinished: {
            runtimeReference.runtime?.finishCwdSensitiveTmuxWork()
          }
        )
      )
  }
}
