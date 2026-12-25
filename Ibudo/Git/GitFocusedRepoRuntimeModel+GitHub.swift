import IbudoCore
import IbudoServices

struct GitFocusedRepoGitHubProjection {
  var localRepositoryID: GitRepositoryID?
  var repository: GitHubRepositoryModel?
  var repositoryTargetID: String?
  var currentPullRequestTargetID: String?
  var pullRequestTargetIDs: [GitHubPullRequestID: String] = [:]
  var operationOwnership: GitHubOperationOwnership?
  var checkoutProgress: GitHubCheckoutProgress?
  var requiresRemoteSelection = false
  var supportsCurrentBranchFilter = false
  var supportsOwnerRecovery = true
  /// A finished check found the repository's Git session unreachable.
  var remoteUnavailable = false
  var accessFailure: GitHubFailureClass?
}

extension GitFocusedRepoRuntimeModel {
  func projectGitHub(
    localRepositoryID: GitRepositoryID? = nil,
    repository: GitHubRepositoryModel?, repositoryTargetID: String?,
    currentPullRequestTargetID: String?,
    pullRequestTargetIDs: [GitHubPullRequestID: String],
    operationOwnership: GitHubOperationOwnership?, checkoutProgress: GitHubCheckoutProgress? = nil,
    requiresRemoteSelection: Bool = false,
    supportsCurrentBranchFilter: Bool = false, supportsOwnerRecovery: Bool = true,
    accessFailure: GitHubFailureClass? = nil, remoteUnavailable: Bool = false
  ) {
    gitHubProjection = GitFocusedRepoGitHubProjection(
      localRepositoryID: localRepositoryID, repository: repository, repositoryTargetID: repositoryTargetID,
      currentPullRequestTargetID: currentPullRequestTargetID,
      pullRequestTargetIDs: pullRequestTargetIDs,
      operationOwnership: operationOwnership, checkoutProgress: checkoutProgress,
      requiresRemoteSelection: requiresRemoteSelection,
      supportsCurrentBranchFilter: supportsCurrentBranchFilter, supportsOwnerRecovery: supportsOwnerRecovery,
      remoteUnavailable: remoteUnavailable, accessFailure: accessFailure)
    panelPresentationRevision += 1
    scopeData.revision += 1
  }
}
