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
  let snippetStore: SnippetStore
  let snippetLoader: SnippetRuntimeLoader
  let initialSnippets: [Snippet]
  let initialSnippetLoadState: SnippetsPanelLoadState
  let activityEventStore: ActivityEventStore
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
    let usageStore = CommandUsageStore(database: inputs.core.database)
    let snippetStore = SnippetStore(database: inputs.core.database)
    let snippetLoader = inputs.files.snippetLoader ?? defaultSnippetLoader(from: snippetStore)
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
      workspaceStoreReference: WorkspaceStoreReference(),
      surfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry()
    )
  }

  private static func defaultRuntimeTraceRecorder() -> RuntimeTraceRecorder {
    RuntimeTraceRecorder(
      writer: RuntimeTraceFileWriter(traceURL: AppDiagnosticsBootstrap.runtimeTraceURL())
    )
  }

  private static func defaultSnippetLoader(from store: SnippetStore) -> SnippetRuntimeLoader {
    { try store.listSnippets() }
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
          openSettings: { runtimeReference.runtime?.openSettings() },
          copyToPasteboard: inputs.presentation.copyToPasteboard,
          needsCwdSensitiveContextPreflight: { context in
            runtimeReference.runtime?.needsCwdSensitiveActionPreflight(for: context) ?? false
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
