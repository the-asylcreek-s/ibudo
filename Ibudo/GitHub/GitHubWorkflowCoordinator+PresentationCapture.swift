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
      createPresentationOptions: createPresentationOptions[target.localRepositoryID] ?? [:],
      mergeAuthority: pullRequest.flatMap { mergeAuthorities[$0.id] },
      checks: pullRequest.flatMap { repository.checks[$0.id]?.value })
  }

  func capturePresentationState(
    targetID _: String, target: Target, repository: GitHubResolvedRepository
  ) async {
    mergeAuthorities = mergeAuthorities.filter { $0.key.repositoryID != repository.id }
    let model = await repositoryStore.model(for: target.localRepositoryID)
    if let model {
      let summaries =
        ([model.current.value.flatMap { $0 }].compactMap { $0 }
          + (model.lists[model.selectedFilter]?.value ?? []))
      for summary in summaries where summary.state == .open && !summary.isDraft {
        if let authority = try? await trackedRead({
          try await self.resolveMergeAuthority(repository, summary.id.number)
        }), authority.baseRefName == summary.baseRefName {
          mergeAuthorities[summary.id] = authority
        }
      }
    }
    guard let model, let fullRef = target.localFullRef,
      let localHead = target.localHeadObjectID, let metadata = model.metadata.value,
      let currentResult = model.current.value, currentResult == nil
    else {
      createPresentationOptions[target.localRepositoryID] = [:]
      return
    }
    let remotes =
      (try? await trackedRead {
        try await self.resolveCreateRemotes(
          target.localRepositoryID, fullRef, repository.id.host)
      }) ?? [:]
    let divergence = branchDivergence[target.workspaceTabID] ?? (0, 0)
    var options: [String: CreatePresentationOption] = [:]
    for (name, remote) in remotes {
      guard
        let liveHead = try? await trackedRead({
          try await self.observeCreateHead(
            WorkflowCreateRemoteSelection(remote: remote, headFullRef: fullRef))
        })
      else { continue }
      let upstream: GitHubCreateUpstreamObservation?
      if target.publishedUpstream?.remoteName == name,
        let published = target.publishedUpstream,
        let objectID = remote.objectID
      {
        upstream = GitHubCreateUpstreamObservation(
          remoteName: name, repositoryID: remote.repositoryID,
          remoteTrackingFullRef: published.remoteTrackingFullRef,
          objectID: objectID, ahead: divergence.ahead, behind: divergence.behind)
      } else {
        upstream = nil
      }
      guard
        let input = try? GitHubCreatePolicyInput(
          localRepositoryID: target.localRepositoryID,
          contextGeneration: target.contextGeneration, localFullRef: fullRef,
          localHeadObjectID: localHead, baseRepositoryID: repository.id,
          baseRefName: metadata.defaultBranch, headRepositoryID: remote.repositoryID,
          headFullRef: fullRef, existingPullRequest: false, upstream: upstream,
          selectedRemote: upstream == nil ? remote : nil)
      else { continue }
      options[name] = CreatePresentationOption(input: input, liveHead: liveHead)
    }
    createPresentationOptions[target.localRepositoryID] = options
  }
}
