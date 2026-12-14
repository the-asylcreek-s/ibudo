import IbudoCore
import IbudoServices

extension GitHubWorkflowCoordinator {
  func workflowAuthority(
    target: Target, repository: GitHubRepositoryModel,
    binding: GitHubRepositoryBinding,
    currentQuery: GitHubCurrentBranchQueryIdentity?,
    pullRequest: GitHubPullRequestSummary?,
    createCapability: CreateCapability?
  ) -> WorkflowAuthority {
    WorkflowAuthority(
      binding: binding, currentQuery: currentQuery, pullRequest: pullRequest,
      createCapability: createCapability, metadata: repository.metadata.value,
      workspaceTabID: target.workspaceTabID, localFullRef: target.localFullRef,
      localHeadObjectID: target.localHeadObjectID,
      workingTreeDirty: target.workingTreeDirty,
      publishedUpstream: target.publishedUpstream,
      mergeAuthority: pullRequest.flatMap { mergeAuthorities[target.localRepositoryID]?[$0.id] },
      checks: pullRequest.flatMap { repository.checks[$0.id]?.value })
  }

  func capturePresentationState(
    targetID: String, target: Target, repository: GitHubResolvedRepository
  ) async {
    if !GitHubEnvironmentScope.contains(target.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(target.localRepositoryID, backend: await self.backendProvider(target.localRepositoryID)) {
        await self.capturePresentationState(targetID: targetID, target: target, repository: repository)
      }
    }
    mergeAuthorities[target.localRepositoryID] = [:]
    let model = await repositoryStore.model(for: target.localRepositoryID)
    if let model {
      let summaries =
        ([model.current.value.flatMap { $0 }].compactMap { $0 }
          + (model.lists[model.selectedList]?.value ?? []))
      for summary in summaries where summary.state == .open && !summary.isDraft {
        if let authority = try? await trackedRead({
          try await self.resolveMergeAuthority(
            repository, summary.id.number, summary.baseRefName)
        }), authority.baseRefName == summary.baseRefName {
          mergeAuthorities[target.localRepositoryID, default: [:]][summary.id] = authority
        }
      }
    }
  }
}
