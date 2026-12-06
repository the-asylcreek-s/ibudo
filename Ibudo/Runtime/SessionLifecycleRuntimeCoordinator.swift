import IbudoAppShell
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime

@MainActor
final class SessionLifecycleRuntimeCoordinator {
  private let localControlEndpoint: LocalControlEndpointLifecycle?
  private let fileWatchRefreshCoordinator: FileWatchRefreshCoordinator
  private let fileSearchRuntimeStore: FileSearchRuntimeStore
  private let sessionPersistenceCoordinator: SessionPersistenceCoordinator?
  private let localControlRuntimeIdentity: LocalControlRuntimeIdentity
  private let workspaceStore: WorkspaceStore
  private let gitRuntimeCoordinator: GitRuntimeCoordinator
  private let diffRuntimeCoordinator: DiffRuntimeCoordinator
  private let diffTerminationSequence: DiffRuntimeTerminationSequence

  init(
    localControlEndpoint: LocalControlEndpointLifecycle?,
    fileWatchRefreshCoordinator: FileWatchRefreshCoordinator,
    fileSearchRuntimeStore: FileSearchRuntimeStore,
    sessionPersistenceCoordinator: SessionPersistenceCoordinator?,
    localControlRuntimeIdentity: LocalControlRuntimeIdentity,
    workspaceStore: WorkspaceStore,
    gitRuntimeCoordinator: GitRuntimeCoordinator,
    diffRuntimeCoordinator: DiffRuntimeCoordinator
  ) {
    self.localControlEndpoint = localControlEndpoint
    self.fileWatchRefreshCoordinator = fileWatchRefreshCoordinator
    self.fileSearchRuntimeStore = fileSearchRuntimeStore
    self.sessionPersistenceCoordinator = sessionPersistenceCoordinator
    self.localControlRuntimeIdentity = localControlRuntimeIdentity
    self.workspaceStore = workspaceStore
    self.gitRuntimeCoordinator = gitRuntimeCoordinator
    self.diffRuntimeCoordinator = diffRuntimeCoordinator
    self.diffTerminationSequence = DiffRuntimeTerminationSequence(
      commitRestoreHints: {
        await diffRuntimeCoordinator.commitRestoreHints()
      },
      cancelRuntimes: {
        diffRuntimeCoordinator.beginTermination()
      },
      flushPersistence: {
        await sessionPersistenceCoordinator?.finishSavingForAppTermination()
      },
      releaseRuntimes: {
        await diffRuntimeCoordinator.releaseAll()
      }
    )
  }

  @discardableResult
  func applicationWillTerminate(
    onShutdownCommitted: @escaping @MainActor () -> Void = {}
  ) -> Task<Void, Never> {
    var gitTermination: Task<Void, Never>?
    let diffTermination = diffTerminationSequence.run {
      onShutdownCommitted()
      self.localControlEndpoint?.stop()
      self.fileWatchRefreshCoordinator.stop()
      self.fileSearchRuntimeStore.stop()
      self.gitRuntimeCoordinator.beginTermination()
      gitTermination = Task { @MainActor in
        await self.gitRuntimeCoordinator.finishTermination()
      }
    }
    return Task {
      await diffTermination.value
      await gitTermination?.value
    }
  }

  func recordObservedLayoutMutation(
    reason: String,
    changesStructure: Bool,
    refreshActionContextProjection: @MainActor () -> Void
  ) {
    sessionPersistenceCoordinator?.recordObservedLayoutMutation(
      reason: reason, changesStructure: changesStructure)
    refreshActionContextProjection()
    localControlRuntimeIdentity.recordContextMutation(from: workspaceStore)
  }

  func recordObservedFocusMutation(
    reason: String,
    previouslyFocusedPaneID: PaneContentID?,
    refreshActionContextProjection: @MainActor () -> Void
  ) {
    sessionPersistenceCoordinator?.recordObservedFocusMutation(reason: reason)
    refreshActionContextProjection()
    localControlRuntimeIdentity.recordContextMutation(
      from: workspaceStore,
      additionalFocusedPaneID: previouslyFocusedPaneID
    )
  }

  func recordCurrentLocalControlFocusObservation() {
    localControlRuntimeIdentity.recordCurrentFocusObservation(from: workspaceStore)
  }
}

extension IbudoRuntime {
  func applicationWillTerminate(
    onShutdownCommitted: @escaping @MainActor () -> Void = {},
    confirmQuit: @escaping @MainActor () -> Bool = ApplicationQuitConfirmation.confirm
  ) -> Task<Bool, Never> {
    return Task { @MainActor in
      let requiresConfirmation = terminalRuntimeRegistry.needsConfirmQuit
      let span = runtimeTraceRecorder.startSpan(
        name: "app.quit", category: .action,
        attributes: ["confirmation_required": .bool(requiresConfirmation)])
      if requiresConfirmation {
        span.addEvent(name: "confirmation.shown")
        let confirmed = confirmQuit()
        span.addEvent(name: confirmed ? "confirmation.accepted" : "confirmation.cancelled")
        recordQuitActivity(
          eventType: confirmed ? "app.quit.confirmed" : "app.quit.cancelled",
          summary: confirmed ? "Quit confirmed" : "Quit cancelled",
          message: confirmed
            ? "Terminal sessions may be interrupted when Ibudo quits."
            : "Ibudo and its terminal sessions stayed open.",
          traceContext: span.context)
        guard confirmed else {
          span.cancel(attributes: ["outcome": .string("cancelled")])
          return false
        }
      }
      span.addEvent(name: "shutdown.started")
      let gitHubTermination = gitHubWorkflowCoordinator.applicationWillTerminate()
      guard await gitHubTermination.value else {
        recordQuitActivity(
          eventType: "app.quit.blocked", summary: "Quit blocked",
          message: "Ibudo stayed open because GitHub operations could not be shut down safely.",
          blocked: true, traceContext: span.context)
        span.finish(status: .failed, attributes: [
          "outcome": .string("blocked"), "shutdown_stage": .string("github"),
          "diagnostic.code": .string("app_quit_shutdown_blocked"),
        ])
        return false
      }
      let sessionTermination = sessionLifecycleRuntimeCoordinator.applicationWillTerminate {
        onShutdownCommitted()
        self.terminalToolRuntimeCoordinator.tmuxEventForwarder.stop()
        self.terminalMetadataCoordinator.stopObservingNotifications()
      }
      await sessionTermination.value
      await activityEventStore.drain(within: .seconds(3))
      span.finish(attributes: ["outcome": .string("ready_to_terminate")])
      return true
    }
  }

  private func recordQuitActivity(
    eventType: String, summary: String, message: String,
    blocked: Bool = false, traceContext: RuntimeTraceContext
  ) {
    _ = ActivityLaunchRecorder.append(
      ActivityEventDraft(
        category: .system, eventType: eventType,
        severity: blocked ? .warning : .info, status: blocked ? .blocked : .succeeded,
        summary: summary, message: message,
        diagnosticCode: blocked ? "app_quit_shutdown_blocked" : nil,
        recovery: blocked ? .retryable : nil,
        context: ActivityEventContext(scopeType: .app),
        traceID: traceContext.traceID, spanID: traceContext.spanID),
      store: activityEventStore, runtimeTraceRecorder: runtimeTraceRecorder)
  }

  func recordObservedSessionLayoutMutation(reason: String, changesStructure: Bool = false) {
    sessionLifecycleRuntimeCoordinator.recordObservedLayoutMutation(
      reason: reason, changesStructure: changesStructure
    ) {
      refreshActionContextProjection()
      refreshSSHProfilePaneProjection()
    }
  }

  func recordObservedSessionFocusMutation(
    reason: String,
    previouslyFocusedPaneID: PaneContentID? = nil
  ) {
    sessionLifecycleRuntimeCoordinator.recordObservedFocusMutation(
      reason: reason,
      previouslyFocusedPaneID: previouslyFocusedPaneID
    ) {
      refreshActionContextProjection()
    }
  }

  func recordCurrentLocalControlFocusObservation() {
    sessionLifecycleRuntimeCoordinator.recordCurrentLocalControlFocusObservation()
  }
}
