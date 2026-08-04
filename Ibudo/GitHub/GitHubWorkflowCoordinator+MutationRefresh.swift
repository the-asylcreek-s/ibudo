import IbudoCore
import IbudoServices

extension GitHubWorkflowCoordinator {
  func model(for localRepositoryID: GitRepositoryID) async -> GitHubRepositoryModel? {
    await repositoryStore.model(for: localRepositoryID)
  }

  func refreshMutationProjections(_ authority: WorkflowAuthority) async {
    let binding = authority.binding
    guard await repositoryStore.model(for: binding.localRepositoryID)?.binding == binding
    else { return }
    if let query = authority.currentQuery {
      _ = await repositoryStore.acquireCurrent(binding: binding, query: query)
    }
    if let model = await repositoryStore.model(for: binding.localRepositoryID),
      let query = try? GitHubPullRequestListQuery(
        repositoryID: binding.repositoryID, selection: model.selectedList,
        generation: binding.contextGeneration)
    {
      _ = await repositoryStore.acquireList(binding: binding, query: query)
      await reprojectRepository(binding.repositoryID)
      _ = await repositoryStore.refreshOpenChecks(
        binding: binding, selection: query.selection)
    }
    await reprojectRepository(binding.repositoryID)
  }

  func refreshCurrentAfterLocalMutation(workspaceTabID: WorkspaceTabID) async {
    guard let context = focusedRepoStore.model(for: workspaceTabID)?.state.resolvedContext
    else { return }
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
