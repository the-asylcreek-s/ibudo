import IbudoCore
import IbudoServices

struct GitFocusedRepoGitHubProjection {
  var repository: GitHubRepositoryModel?
  var repositoryTargetID: String?
  var currentPullRequestTargetID: String?
  var pullRequestTargetIDs: [GitHubPullRequestID: String] = [:]
  var operationOwnership: GitHubOperationOwnership?
  var checkoutProgress: GitHubCheckoutProgress?
  var requiresRemoteSelection = false
  var supportsCurrentBranchFilter = false
  var supportsOwnerRecovery = true
  var remoteAvailable = false
  var accessFailure: GitHubFailureClass?
}

extension GitFocusedRepoRuntimeModel {
  func projectGitHub(
    repository: GitHubRepositoryModel?, repositoryTargetID: String?,
    currentPullRequestTargetID: String?,
    pullRequestTargetIDs: [GitHubPullRequestID: String],
    operationOwnership: GitHubOperationOwnership?, checkoutProgress: GitHubCheckoutProgress? = nil,
    requiresRemoteSelection: Bool = false,
    supportsCurrentBranchFilter: Bool = false, supportsOwnerRecovery: Bool = true,
    accessFailure: GitHubFailureClass? = nil, remoteAvailable: Bool = false
  ) {
    gitHubProjection = GitFocusedRepoGitHubProjection(
      repository: repository, repositoryTargetID: repositoryTargetID,
      currentPullRequestTargetID: currentPullRequestTargetID,
      pullRequestTargetIDs: pullRequestTargetIDs,
      operationOwnership: operationOwnership, checkoutProgress: checkoutProgress,
      requiresRemoteSelection: requiresRemoteSelection,
      supportsCurrentBranchFilter: supportsCurrentBranchFilter, supportsOwnerRecovery: supportsOwnerRecovery,
      remoteAvailable: remoteAvailable, accessFailure: accessFailure)
    panelPresentationRevision += 1
    scopeData.revision += 1
  }
}
