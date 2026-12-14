import Bonsplit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage

/// Runtimes composed without an activity sink record nothing.
private struct DiscardingActivityEventSink: ActivityEventSink {
  func submit(_ draft: ActivityEventDraft) throws {}
  func submitReclassification(_ update: ActivityEventReclassification, keepingDisplayName: Bool)
    throws
  {}
  func readEvent(id: String) async throws -> ActivityEventRecord? { nil }
  func failedDiagnostics() async throws -> [FailedActivityDiagnosticsReport] { [] }
  func drain() async {}
}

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
  let layoutChanges: LayoutChangeSignal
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
      inputs.core.runtimeTraceRecorder ?? AppDiagnosticsBootstrap.runtimeTraceRecorder()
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
    let usageStore = CommandUsageStore(database: inputs.core.clientDatabase)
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
      ?? DiscardingActivityEventSink()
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
      layoutChanges: LayoutChangeSignal(),
      persistenceDiagnosticReference: persistenceDiagnosticReference,
      persistenceSchedulingReference: SessionPersistenceSchedulingReference(),
      shellActions: shellActions,
      workspaceTabLifecycleRecorder: workspaceTabLifecycleRecorder,
      startupRestoreApplication: startupRestoreApplication,
      workspaceStoreReference: WorkspaceStoreReference(connection: .local(inputs.core.localServer)),
      surfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry()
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
          showUsageReport: { context in
            runtimeReference.runtime?.showUsageReport(context: context)
              ?? .unavailable(
                ActionUnavailable(
                  reason: "Usage report is not available.", diagnosticCode: "missing_usage_report"))
          },
          setServerEnabledAvailability: makeSetServerEnabledAvailability(runtimeReference),
          setServerEnabled: makeSetServerEnabledHandler(runtimeReference),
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

  private static func makeSetServerEnabledAvailability(
    _ runtimeReference: RuntimeReference
  ) -> ActionAvailabilityEvaluator {
    { request, _ in
      guard Thread.isMainThread else {
        return .unavailable(
          ActionUnavailable(
            reason: "Remote server actions must run on the main thread.",
            diagnosticCode: "remote_server_action_off_main_thread"))
      }
      return MainActor.assumeIsolated {
        guard let runtime = runtimeReference.runtime else {
          return .unavailable(
            ActionUnavailable(
              reason: "Remote servers are unavailable.",
              diagnosticCode: "missing_remote_servers_runtime"))
        }
        guard case .string(let server)? = request.payload["server"] else {
          return .unavailable(
            ActionUnavailable(reason: "Missing remote server.", diagnosticCode: "missing_server"))
        }
        switch runtime.remoteServers.remoteServer(named: server) {
        case .row: return .available
        case .unavailable(let reason): return .unavailable(reason)
        }
      }
    }
  }

  private static func makeSetServerEnabledHandler(
    _ runtimeReference: RuntimeReference
  ) -> AsyncActionHandler {
    enum Resolution {
      case ready(RemoteServersRuntime, RemoteServerRow, Bool)
      case refused(ActionDispatchResult)
    }
    return { request, _, _, _ in
      let resolution = await MainActor.run { () -> Resolution in
        guard let runtime = runtimeReference.runtime else {
          return .refused(
            .unavailable(
              ActionUnavailable(
                reason: "Remote servers are unavailable.",
                diagnosticCode: "missing_remote_servers_runtime")))
        }
        guard case .string(let server)? = request.payload["server"] else {
          return .refused(
            .unavailable(
              ActionUnavailable(
                reason: "Missing remote server.", diagnosticCode: "missing_server")))
        }
        switch runtime.remoteServers.remoteServer(named: server) {
        case .row(let row):
          return .ready(runtime.remoteServers, row, request.id == "servers.turn_on")
        case .unavailable(let reason):
          return .refused(.unavailable(reason))
        }
      }
      switch resolution {
      case .refused(let result):
        return result
      case .ready(let servers, let row, let enabled):
        do {
          try await servers.setEnabled(enabled, id: row.id)
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        } catch {
          let explanation = RemoteServerExplanation(error: error, remoteName: row.displayName)
          return .failed(
            ActionDispatchFailure(
              message: "\(explanation.message) \(explanation.fix)",
              diagnostic: ActionDispatchDiagnostic(
                actionID: request.id,
                domain: .system,
                severity: .error,
                recovery: .retryable,
                message: explanation.message,
                diagnosticCode: "remote_server_toggle_failed"
              )
            ))
        }
      }
    }
  }
}
