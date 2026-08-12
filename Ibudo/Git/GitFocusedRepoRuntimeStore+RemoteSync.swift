import IbudoAppShell
import IbudoCore

extension GitFocusedRepoRuntimeStore {
  func publishRemoteSync(
    repositoryID: GitRepositoryID, projection: GitRemoteSyncProjection
  ) {
    let repositoryID = GitRepositoryID(root: repositoryID.root)
    remoteSyncProjections[repositoryID] = projection
    for model in models.values { reprojectRemoteSync(model) }
  }

  func clearRemoteSyncProjections() {
    remoteSyncProjections = [:]
    for model in models.values { model.projectRemoteSync(nil) }
  }

  func currentRemoteSyncProjection(
    repositoryID: GitRepositoryID
  ) -> GitRemoteSyncProjection? {
    remoteSyncProjections[GitRepositoryID(root: repositoryID.root)]
  }

  func currentRemoteSyncContextGeneration(
    for repositoryID: GitRepositoryID
  ) -> Int? {
    guard let followedWorkspaceTabID,
      let model = models[followedWorkspaceTabID],
      !model.isRetargeting,
      let context = model.state.resolvedContext,
      context.repositoryID == GitRepositoryID(root: repositoryID.root)
    else { return nil }
    return context.contextGeneration
  }

  func matchesRemoteSyncExecutionContext(
    _ executionContext: GitRemoteSyncExecutionContext,
    repositoryID: GitRepositoryID
  ) -> Bool {
    guard let model = models[executionContext.workspaceTabID],
      !model.isRetargeting,
      let context = model.state.resolvedContext
    else { return false }
    return context.workspaceID == executionContext.workspaceID
      && context.workspaceTabID == executionContext.workspaceTabID
      && context.sourcePaneContentID == executionContext.sourcePaneContentID
      && context.contextGeneration == executionContext.contextGeneration
      && context.repositoryID == GitRepositoryID(root: repositoryID.root)
  }

  func reprojectRemoteSync(_ model: GitFocusedRepoRuntimeModel) {
    guard !model.isRetargeting, let context = model.state.resolvedContext else {
      model.projectRemoteSync(nil)
      return
    }
    model.projectRemoteSync(
      remoteSyncProjections[context.repositoryID].map {
        GitPanelRemoteSyncProjection(
          contextGeneration: context.contextGeneration,
          projection: $0
        )
      })
  }
}
