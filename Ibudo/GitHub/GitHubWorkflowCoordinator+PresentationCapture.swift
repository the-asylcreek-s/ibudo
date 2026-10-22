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
          try await self.resolveMergeAuthority(repository, summary.id.number)
        }), authority.baseRefName == summary.baseRefName {
          mergeAuthorities[target.localRepositoryID, default: [:]][summary.id] = authority
        }
      }
    }
    await captureCreatePresentationState(
      targetID: targetID, target: target, repositoryID: repository.id)
  }

  func captureCreatePresentationState(
    targetID: String, target: Target, repositoryID: GitHubRepositoryID
  ) async {
    if !GitHubEnvironmentScope.contains(target.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(target.localRepositoryID, backend: await self.backendProvider(target.localRepositoryID)) {
        await self.captureCreatePresentationState(targetID: targetID, target: target, repositoryID: repositoryID)
      }
    }
    guard isCurrentRepositoryTarget(targetID, target: target),
      let model = await repositoryStore.model(for: target.localRepositoryID),
      let fullRef = target.localFullRef,
      let localHead = target.localHeadObjectID, let metadata = model.metadata.value
    else {
      createPresentationOptions[target.localRepositoryID] = [:]
      return
    }
    let remotes =
      (try? await trackedRead {
        try await self.resolveCreateRemotes(
          target.localRepositoryID, fullRef, repositoryID.host)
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
          localHeadObjectID: localHead, baseRepositoryID: repositoryID,
          baseRefName: metadata.defaultBranch, headRepositoryID: remote.repositoryID,
          headFullRef: fullRef, existingPullRequest: false, upstream: upstream,
          selectedRemote: upstream == nil ? remote : nil)
      else { continue }
      options[name] = CreatePresentationOption(input: input, liveHead: liveHead)
    }
    createPresentationOptions[target.localRepositoryID] = options
  }
}
