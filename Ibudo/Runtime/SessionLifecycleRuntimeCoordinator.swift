import IbudoCore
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
        sessionPersistenceCoordinator?.flushForAppTermination()
      },
      releaseRuntimes: {
        await diffRuntimeCoordinator.releaseAll()
      }
    )
  }

  @discardableResult
  func applicationWillTerminate() -> Task<Void, Never> {
    localControlEndpoint?.stop()
    fileWatchRefreshCoordinator.stop()
    fileSearchRuntimeStore.stop()
    gitRuntimeCoordinator.beginTermination()
    let gitTermination = Task { @MainActor in
      await gitRuntimeCoordinator.finishTermination()
    }
    let diffTermination = diffTerminationSequence.run()
    return Task {
      await gitTermination.value
      await diffTermination.value
    }
  }

  func recordObservedLayoutMutation(
    reason: String,
    refreshActionContextProjection: @MainActor () -> Void
  ) {
    sessionPersistenceCoordinator?.recordObservedLayoutMutation(reason: reason)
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
  func applicationWillTerminate() -> Task<Bool, Never> {
    let gitHubTermination = gitHubWorkflowCoordinator.applicationWillTerminate()
    return Task { @MainActor in
      guard await gitHubTermination.value else { return false }
      terminalToolRuntimeCoordinator.tmuxEventForwarder.stop()
      let sessionTermination = sessionLifecycleRuntimeCoordinator.applicationWillTerminate()
      await sessionTermination.value
      return true
    }
  }

  func recordObservedSessionLayoutMutation(reason: String) {
    sessionLifecycleRuntimeCoordinator.recordObservedLayoutMutation(reason: reason) {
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
