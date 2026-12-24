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

  func invalidateOwnerMutationProjections(
    binding: GitHubRepositoryBinding, pullRequestID: GitHubPullRequestID?, operationID: String? = nil
  ) async {
    if let pullRequestID {
      mergeAuthorities[binding.localRepositoryID]?[pullRequestID] = nil
    } else {
      mergeAuthorities[binding.localRepositoryID] = nil
    }
    await repositoryStore.invalidateMutationProjections(binding: binding, pullRequestID: pullRequestID)
    if let operationID {
      ownerUnfinished[binding.localRepositoryID]?.removeAll { $0.operationID == operationID }
    }
    await reprojectRepository(binding.repositoryID)
  }

  func refreshOwnerMutationProjections(
    _ authority: WorkflowAuthority, appliedCreateHead: GitHubHeadRefIdentity?,
    refreshCurrent: Bool
  ) async {
    let binding = authority.binding
    let currentQuery = refreshCurrent ? mutationCurrentQuery(
      authority, appliedCreateHead: appliedCreateHead) : nil
    if appliedCreateHead != nil, let currentQuery, ownerMutationCurrentBranchMatches(authority) {
      await rebindAppliedCreate(authority, currentQuery: currentQuery)
    }
    guard !Task.isCancelled,
      let model = await repositoryStore.model(for: binding.localRepositoryID),
      model.binding == binding,
      let query = try? GitHubPullRequestListQuery(
        repositoryID: binding.repositoryID, selection: model.selectedList,
        generation: binding.contextGeneration)
    else { return }
    let listAccepted = await repositoryStore.refreshList(binding: binding, query: query)
    await reprojectRepository(binding.repositoryID)
    guard !Task.isCancelled else { return }

    if let currentQuery, ownerMutationCurrentBranchMatches(authority) {
      _ = await repositoryStore.refreshCurrent(binding: binding, query: currentQuery)
      await reprojectRepository(binding.repositoryID)
    }

    guard listAccepted, !Task.isCancelled else { return }
    _ = await repositoryStore.refreshOpenChecks(
      binding: binding, selection: query.selection, includingCurrent: refreshCurrent)
    await reprojectRepository(binding.repositoryID)
  }

  private func ownerMutationCurrentBranchMatches(_ authority: WorkflowAuthority) -> Bool {
    guard let tabID = authority.workspaceTabID,
      let targetID = localTargets[tabID], let target = targets[targetID],
      target.binding == authority.binding
    else { return false }
    return target.localFullRef == authority.localFullRef
      && target.localHeadObjectID == authority.localHeadObjectID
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
    guard !Task.isCancelled, isCurrentRepositoryTarget(targetID, target: target),
      let model = await repositoryStore.model(for: target.localRepositoryID),
      model.binding == authority.binding, model.selectedList.currentBranch != nil,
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
    let head: GitHubHeadRefIdentity?
    do {
      head =
        if let upstream = target.publishedUpstream {
          try await resolvePublishedHead(target.localRepositoryID, upstream)
        } else { nil }
    } catch {
      await repositoryStore.failCurrent(error, binding: binding)
      return await reproject(targetID: targetID)
    }
    if let upstream = target.publishedUpstream, let head,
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

extension GitHubProductionWorkflowCoordinator {
  func finishOwnerMutation(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation,
    outcome: GitHubMutationOutcome?, refreshCheckout: Bool = false,
    switchTarget: GitHubLocalRefIdentity? = nil,
    appliedCreateHead: GitHubHeadRefIdentity? = nil
  ) async {
    let authority = invocation.authority
    let repositoryID = authority.binding.localRepositoryID
    guard ownerMutation != nil, repositoryID.endpoint == .local,
      let workflow = workflowProvider()
    else { return }

    let terminal = outcome != nil && outcome != .unresolved
    if terminal {
      await workflow.invalidateOwnerMutationProjections(
        binding: authority.binding, pullRequestID: authority.pullRequest?.id,
        operationID: invocation.operationID)
    }

    let shouldRefreshCheckout = refreshCheckout && !Task.isCancelled
    if terminal || shouldRefreshCheckout {
      // Both branches share the outer scope's checkout lease and backend, so they
      // don't wait on each other. Each opens its own GitHub context, so a GitHub
      // timeout in one can't cancel the other's reads.
      scheduleOwnerRefresh(checkout: repositoryID) { [weak self] in
        let backend = GitHubEnvironmentScope.current?.remoteBackend
        let refreshProjections = terminal && !workflow.isTerminating
        async let projections: Void? = refreshProjections
          ? GitHubEnvironmentScope.withRepository(repositoryID, backend: backend, fresh: true) {
            await workflow.refreshOwnerMutationProjections(
              authority, appliedCreateHead: appliedCreateHead, refreshCurrent: switchTarget == nil)
          }
          : nil
        if shouldRefreshCheckout {
          await GitHubEnvironmentScope.withRepository(repositoryID, backend: backend, fresh: true) {
            await self?.refreshOwnerCheckout(
              invocation, workflow: workflow, switchTarget: switchTarget,
              appliedCreateHead: appliedCreateHead)
          }
        }
        _ = await projections
      }
    }

    if terminal {
      schedule { await workflow.refreshOwnerOperations(checkout: repositoryID) }
    } else {
      await workflow.refreshOwnerOperations(checkout: repositoryID)
    }
  }

  private func refreshOwnerCheckout(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation,
    workflow: GitHubWorkflowCoordinator, switchTarget: GitHubLocalRefIdentity?,
    appliedCreateHead: GitHubHeadRefIdentity?
  ) async {
    let authority = invocation.authority
    let originalTargetID = authority.workspaceTabID.flatMap { workflow.localTargets[$0] }
    await refreshLocal(
      authority, domains: [.branch, .status, .history],
      operationID: invocation.operationID, requireCurrentGeneration: true)
    let expectedRef = switchTarget?.fullRef ?? (appliedCreateHead == nil ? nil : authority.localFullRef)
    guard let expectedRef, !Task.isCancelled, !workflow.isTerminating,
      let tabID = authority.workspaceTabID,
      let context = focusedRepoStore.model(for: tabID)?.state.resolvedContext,
      context.repositoryID == authority.binding.localRepositoryID,
      context.contextGeneration == authority.binding.contextGeneration,
      GitHubWorkflowCoordinator.localIdentity(context.snapshot)?.fullRef == expectedRef,
      let targetID = workflow.localTargets[tabID],
      switchTarget != nil || targetID != originalTargetID,
      await workflow.waitUntilTargetReady(targetID)
    else { return }
    _ = await workflow.refresh(targetID: targetID, recoverUnfinished: false)
  }

  private func scheduleOwnerRefresh(
    checkout: GitRepositoryID, _ operation: @escaping @MainActor () async -> Void
  ) {
    schedule { [weak self] in
      guard let self, !Task.isCancelled else { return }
      // The submission's lease ends when dispatch returns.
      await ServerGitOperationScope.$current.withValue(nil) {
        await GitHubEnvironmentScope.withRepository(
          checkout, backend: await self.backendProvider(checkout), fresh: true,
          leasePurpose: .ownerRefresh, operation: operation)
      }
    }
  }
}
