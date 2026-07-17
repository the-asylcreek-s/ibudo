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

  init(
    localControlEndpoint: LocalControlEndpointLifecycle?,
    fileWatchRefreshCoordinator: FileWatchRefreshCoordinator,
    fileSearchRuntimeStore: FileSearchRuntimeStore,
    sessionPersistenceCoordinator: SessionPersistenceCoordinator?,
    localControlRuntimeIdentity: LocalControlRuntimeIdentity,
    workspaceStore: WorkspaceStore
  ) {
    self.localControlEndpoint = localControlEndpoint
    self.fileWatchRefreshCoordinator = fileWatchRefreshCoordinator
    self.fileSearchRuntimeStore = fileSearchRuntimeStore
    self.sessionPersistenceCoordinator = sessionPersistenceCoordinator
    self.localControlRuntimeIdentity = localControlRuntimeIdentity
    self.workspaceStore = workspaceStore
  }

  func applicationWillTerminate() {
    localControlEndpoint?.stop()
    fileWatchRefreshCoordinator.stop()
    fileSearchRuntimeStore.stop()
    sessionPersistenceCoordinator?.flushForAppTermination()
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
  func applicationWillTerminate() {
    sessionLifecycleRuntimeCoordinator.applicationWillTerminate()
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
