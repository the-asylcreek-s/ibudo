import IbudoCore
import IbudoServices

extension GitHubWorkflowCoordinator {
  func model(for localRepositoryID: GitRepositoryID) async -> GitHubRepositoryModel? {
    await repositoryStore.model(for: localRepositoryID)
  }

  func refreshMutationProjections(
    _ authority: WorkflowAuthority,
    appliedCreateHead: GitHubHeadRefIdentity? = nil
  ) async {
    let binding = authority.binding
    guard await repositoryStore.model(for: binding.localRepositoryID)?.binding == binding
    else { return }
    let currentQuery = mutationCurrentQuery(
      authority, appliedCreateHead: appliedCreateHead)
    if let currentQuery {
      if appliedCreateHead != nil {
        await rebindAppliedCreate(authority, currentQuery: currentQuery)
      }
      _ = await repositoryStore.syncCurrentAndList(
        binding: binding, currentQuery: currentQuery)
    } else if let model = await repositoryStore.model(for: binding.localRepositoryID),
      let listQuery = try? GitHubPullRequestListQuery(
        repositoryID: binding.repositoryID, selection: model.selectedList,
        generation: binding.contextGeneration)
    {
      _ = await repositoryStore.refreshList(binding: binding, query: listQuery)
      _ = await repositoryStore.refreshOpenChecks(
        binding: binding, selection: listQuery.selection)
    }
    await reprojectRepository(binding.repositoryID)
  }

  private func mutationCurrentQuery(
    _ authority: WorkflowAuthority,
    appliedCreateHead: GitHubHeadRefIdentity?
  ) -> GitHubCurrentBranchQueryIdentity? {
    guard let appliedCreateHead else { return authority.currentQuery }
    guard let localFullRef = authority.localFullRef,
      let localHeadObjectID = authority.localHeadObjectID
    else { return authority.currentQuery }
    guard let refreshedHead = try? GitHubHeadRefIdentity(
      repositoryID: appliedCreateHead.repositoryID,
      fullRef: appliedCreateHead.fullRef,
      objectID: localHeadObjectID)
    else { return authority.currentQuery }
    return try? GitHubCurrentBranchQueryIdentity(
      repositoryID: authority.binding.repositoryID,
      localFullRef: localFullRef, localHeadObjectID: localHeadObjectID,
      head: refreshedHead, generation: authority.binding.contextGeneration)
  }

  private func rebindAppliedCreate(
    _ authority: WorkflowAuthority,
    currentQuery: GitHubCurrentBranchQueryIdentity
  ) async {
    guard let workspaceTabID = authority.workspaceTabID,
      let targetID = localTargets[workspaceTabID],
      await waitUntilTargetReady(targetID),
      let target = targets[targetID], target.binding == authority.binding,
      target.localFullRef == currentQuery.localFullRef,
      target.localHeadObjectID == currentQuery.localHeadObjectID
    else { return }
    targets[targetID] = Target(
      id: target.id, localRepositoryID: target.localRepositoryID,
      contextGeneration: target.contextGeneration, workspaceTabID: target.workspaceTabID,
      binding: target.binding, currentQuery: currentQuery,
      pullRequest: target.pullRequest, localFullRef: target.localFullRef,
      localHeadObjectID: target.localHeadObjectID,
      workingTreeDirty: target.workingTreeDirty,
      publishedUpstream: target.publishedUpstream, slice: target.slice)
    guard let upstream = target.publishedUpstream,
      upstream.headFullRef == currentQuery.head.fullRef,
      upstream.remoteTrackingObjectID == currentQuery.head.objectID
    else { return }
    await repositoryStore.persistCurrentQuery(
      GitHubPersistedCurrentQuery(query: currentQuery, upstream: upstream),
      localRepositoryID: target.localRepositoryID)
    guard let model = await repositoryStore.model(for: target.localRepositoryID),
      model.selectedList.currentBranch != nil,
      let selection = try? GitHubPullRequestListSelection(
        filter: model.selectedList.filter,
        currentBranch: GitHubPullRequestCurrentBranchScope(
          localFullRef: currentQuery.localFullRef,
          localHeadObjectID: currentQuery.localHeadObjectID,
          headFullRef: upstream.headFullRef,
          headObjectID: upstream.remoteTrackingObjectID))
    else { return }
    _ = await repositoryStore.selectList(selection, for: target.localRepositoryID)
  }

  func refreshCurrentAfterLocalMutation(workspaceTabID: WorkspaceTabID) async {
    guard let context = focusedRepoStore.model(for: workspaceTabID)?.state.resolvedContext
    else { return }
    if !GitHubEnvironmentScope.contains(context.repositoryID) {
      return await GitHubEnvironmentScope.withRepository(context.repositoryID, backend: await self.backendProvider(context.repositoryID)) {
        await self.refreshCurrentAfterLocalMutation(workspaceTabID: workspaceTabID)
      }
    }
    let targetID = captureLocalContext(context)
    guard await waitUntilTargetReady(targetID), let target = targets[targetID],
      let binding = target.binding
    else { return }
    if let upstream = target.publishedUpstream,
      let head = try? await resolvePublishedHead(target.localRepositoryID, upstream),
      let query = try? currentQuery(
        for: target, repositoryID: binding.repositoryID, head: head)
    {
      _ = await repositoryStore.acquireCurrent(binding: binding, query: query)
      targets[targetID] = Target(
        id: target.id, localRepositoryID: target.localRepositoryID,
        contextGeneration: target.contextGeneration, workspaceTabID: target.workspaceTabID,
        binding: binding, currentQuery: query, pullRequest: target.pullRequest,
        localFullRef: target.localFullRef, localHeadObjectID: target.localHeadObjectID,
        workingTreeDirty: target.workingTreeDirty,
        publishedUpstream: target.publishedUpstream, slice: target.slice)
      await repositoryStore.persistCurrentQuery(
        GitHubPersistedCurrentQuery(query: query, upstream: upstream),
        localRepositoryID: target.localRepositoryID)
    } else {
      await repositoryStore.acceptNoCurrent(binding: binding)
    }
    await reproject(targetID: targetID)
  }
}
