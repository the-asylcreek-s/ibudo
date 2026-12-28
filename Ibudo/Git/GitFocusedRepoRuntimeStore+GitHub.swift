import IbudoCommands
import IbudoCore
import IbudoServices

extension GitFocusedRepoRuntimeStore {
  func projectGitHub(
    workspaceTabID: WorkspaceTabID, localRepositoryID: GitRepositoryID,
    contextGeneration: Int, repository: GitHubRepositoryModel?,
    repositoryTargetID: String?, currentPullRequestTargetID: String?,
    pullRequestTargetIDs: [GitHubPullRequestID: String],
    operationOwnership: GitHubOperationOwnership?, checkoutProgress: GitHubCheckoutProgress? = nil,
    requiresRemoteSelection: Bool = false,
    supportsCurrentBranchFilter: Bool = false, supportsOwnerRecovery: Bool = true,
    accessFailure: GitHubFailureClass? = nil, remoteUnavailable: Bool = false
  ) {
    guard let model = models[workspaceTabID],
      let context = model.state.resolvedContext,
      context.repositoryID == localRepositoryID,
      context.contextGeneration == contextGeneration
    else { return }
    model.projectGitHub(
      localRepositoryID: localRepositoryID, repository: repository, repositoryTargetID: repositoryTargetID,
      currentPullRequestTargetID: currentPullRequestTargetID,
      pullRequestTargetIDs: pullRequestTargetIDs,
      operationOwnership: operationOwnership, checkoutProgress: checkoutProgress,
      requiresRemoteSelection: requiresRemoteSelection,
      supportsCurrentBranchFilter: supportsCurrentBranchFilter, supportsOwnerRecovery: supportsOwnerRecovery,
      accessFailure: accessFailure, remoteUnavailable: remoteUnavailable)
  }

  func currentActionGitHubProjection(
    context: ActionContextSnapshot
  ) -> GitFocusedRepoGitHubProjection? {
    guard let model = currentActionModel(context: context) else { return nil }
    return model.gitHubProjection
  }
}
