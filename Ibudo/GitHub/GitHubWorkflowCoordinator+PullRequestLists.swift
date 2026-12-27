import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices
import IbudoStorage

extension GitHubWorkflowCoordinator {
  /// `recoverUnfinished` is off for refreshes nobody asked for, which follow a merge, a close or a
  /// server restart. Those stay quiet when GitHub cannot be reached.
  func refresh(targetID: String, recoverUnfinished: Bool = true) async -> GitActionResult {
    guard !isTerminating else { return .unavailable(Self.terminationUnavailable()) }
    guard let target = targets[targetID] else {
      return .unavailable(GitHubActionHandlers.missingTarget())
    }
    if !GitHubEnvironmentScope.contains(target.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(
        target.localRepositoryID, backend: await self.backendProvider(target.localRepositoryID),
        leasePurpose: .read
      ) {
        await self.refresh(targetID: targetID, recoverUnfinished: recoverUnfinished)
      }
    }
    await awaitRestoration()
    guard restorationCompleted else { return .unavailable(Self.restorationUnavailable()) }
    guard readyTargetIDs.contains(targetID) else {
      return .unavailable(Self.staleAuthorityReason())
    }
    refreshingTargetIDs.insert(targetID)
    defer { refreshingTargetIDs.remove(targetID) }
    mergeAuthorities[target.localRepositoryID] = [:]
    let activityOperationID = beginActivity(actionID: "github.refresh_pull_requests", targetID: targetID)
    do {
      var (preparedTarget, binding) = try await preparePullRequestListTarget(
        targetID: targetID, target: target, isRequested: recoverUnfinished)
      if recoverUnfinished {
        guard await prepareForSync(repositoryID: binding.repositoryID),
          try await trackedRead({
            await self.recoverOwnerOperations(checkout: target.localRepositoryID)
          })
        else {
          await reproject(targetID: targetID)
          finishActivity(
            operationID: activityOperationID, actionID: "github.refresh_pull_requests",
            outcome: .notApplied, diagnosticCode: "github_sync_excluded")
          return .unavailable(Self.syncUnavailable())
        }
        if !usesForwardedOwner(target.localRepositoryID), target.binding != nil {
          (preparedTarget, binding) = try await preparePullRequestListTarget(
            targetID: targetID, target: preparedTarget, isRequested: true, readsAgain: true)
        }
      }
      let current = await refreshCurrentAuthority(
        targetID: targetID, target: preparedTarget, binding: binding)
      // The list does not need the current branch, whose remote can be gone or out of reach.
      guard let refreshedTarget = current ?? targets[targetID],
        isCurrentRepositoryTarget(targetID, target: refreshedTarget)
      else { throw GitHubServiceError.malformedOutput }
      guard
        let selection = await repositoryStore.model(
          for: refreshedTarget.localRepositoryID)?.selectedList
      else { throw GitHubServiceError.malformedOutput }
      let listQuery = try GitHubPullRequestListQuery(
        repositoryID: binding.repositoryID, selection: selection,
        generation: refreshedTarget.contextGeneration)
      listLoadStarts[refreshedTarget.localRepositoryID, default: [:]][selection] = Date()
      let refresh = await repositoryStore.beginListRefresh(
        binding: binding, query: listQuery)
      let token: GitHubRepositoryReadToken
      switch refresh {
      case .started(let startedToken):
        token = startedToken
      case .inFlight:
        finishActivity(
          operationID: activityOperationID, actionID: "github.refresh_pull_requests",
          outcome: .applied)
        return .succeeded
      case .rejected:
        throw GitHubServiceError.malformedOutput
      }
      await reproject(targetID: targetID)
      let accepted = try await trackedRead {
        await self.repositoryStore.refreshList(
          binding: binding, query: listQuery, token: token)
      }
      if !accepted, recoverUnfinished,
        let list = await repositoryStore.model(for: target.localRepositoryID)?.lists[selection],
        list.value != nil, let failure = list.lastError, failure.canPassByItself
      {
        accessFailures[target.localRepositoryID] = failure
      }
      if accepted {
        accessFailures.removeValue(forKey: target.localRepositoryID)
        await clearReadFailures(binding: binding)
      }
      await reproject(targetID: targetID)
      guard accepted else {
        finishActivity(
          operationID: activityOperationID, actionID: "github.refresh_pull_requests",
          outcome: .notApplied, diagnosticCode: "github_refresh_failed")
        return .unavailable(Self.readUnavailable())
      }
      _ = try? await trackedRead {
        await self.repositoryStore.refreshOpenChecks(
          binding: binding, selection: selection)
      }
      await reproject(targetID: targetID)
      guard isCurrentRepositoryTarget(targetID, target: refreshedTarget) else {
        finishActivity(
          operationID: activityOperationID, actionID: "github.refresh_pull_requests",
          outcome: .notApplied, diagnosticCode: "stale_github_target")
        return .unavailable(GitHubActionHandlers.missingTarget())
      }
      finishActivity(
        operationID: activityOperationID, actionID: "github.refresh_pull_requests",
        outcome: .applied)
      return .succeeded
    } catch {
      await reproject(targetID: targetID)
      finishActivity(
        operationID: activityOperationID, actionID: "github.refresh_pull_requests",
        outcome: .notApplied, diagnosticCode: "github_refresh_failed")
      return .unavailable(Self.readUnavailable())
    }
  }

  /// Shows the list that is held and re-reads it with its checks in the background.
  /// `onlyUnsettled` re-reads just the checks that can still change, once the list was read.
  func selectPullRequestList(
    targetID: String, filter: GitHubPullRequestFilter, showsCurrentBranch: Bool,
    onlyUnsettled: Bool = false
  ) async -> GitActionResult {
    guard !isTerminating, readyTargetIDs.contains(targetID), var target = targets[targetID]
    else { return .unavailable(Self.staleAuthorityReason()) }
    guard !showsCurrentBranch || target.supportsCurrentBranchFilter else {
      return .unavailable(Self.currentBranchUnavailableReason())
    }
    if target.binding == nil {
      guard accessFailures[target.localRepositoryID]?.canPassByItself ?? true,
        let (prepared, _) = try? await preparePullRequestListTarget(
          targetID: targetID, target: target)
      else {
        await reproject(targetID: targetID)
        return .unavailable(Self.readUnavailable())
      }
      target = prepared
    }
    guard let captured = target.binding,
      let selection = try? pullRequestListSelection(
        target: target, filter: filter, showsCurrentBranch: showsCurrentBranch)
    else { return .unavailable(Self.readUnavailable()) }
    let selectionChanged = await repositoryStore.selectList(
      selection, for: target.localRepositoryID)
    await reproject(targetID: targetID)
    if !selectionChanged, refreshingTargetIDs.contains(targetID) { return .succeeded }
    // Another tab on this checkout can rebind the store; the reprojection adopts its binding.
    let binding = targets[targetID]?.binding ?? captured
    guard
      let query = try? GitHubPullRequestListQuery(
        repositoryID: binding.repositoryID, selection: selection,
        generation: target.contextGeneration)
    else { return .unavailable(Self.readUnavailable()) }
    let list = await repositoryStore.model(for: target.localRepositoryID)?.lists[selection]
    // An idle list was never read or its read was interrupted, however recently that started.
    let sharesLastRead = list.map { $0.refreshState != .idle } == true
      && listLoadStarts[target.localRepositoryID]?[selection].map {
        Date().timeIntervalSince($0) < GitPanelPullRequestsProjection.sharedLookInterval
      } == true
    // A read that ended while another list was selected left this list's checks out.
    if list?.hasEndedRead == true, selectionChanged ? sharesLastRead : onlyUnsettled {
      refreshUnsettledChecksInBackground(binding: binding, selection: selection)
      return .succeeded
    }
    if sharesLastRead { return .succeeded }
    listLoadStarts[target.localRepositoryID, default: [:]][selection] = Date()
    let start = await repositoryStore.projectListCache(binding: binding, query: query)
    await reproject(targetID: targetID)
    switch start {
    case .inFlight:
      return .succeeded
    case .rejected:
      return .unavailable(Self.readUnavailable())
    case .started(let token):
      refreshPullRequestListInBackground(binding: binding, query: query, token: token)
    }
    return .succeeded
  }

  /// Projects by repository, because a commit replaces the target while the read is running.
  private func refreshPullRequestListInBackground(
    binding: GitHubRepositoryBinding, query: GitHubPullRequestListQuery,
    token: GitHubRepositoryReadToken
  ) {
    readInBackground(binding.localRepositoryID) { [weak self] in
      guard let self else { return }
      let accepted = try? await self.trackedRead {
        await self.repositoryStore.refreshList(binding: binding, query: query, token: token)
      }
      if accepted == true { await self.clearReadFailures(binding: binding) }
      await self.reprojectRepository(binding.repositoryID)
      async let repositoryRead: Void = self.readRestoredRepository(binding: binding)
      if accepted == true {
        _ = try? await self.trackedRead {
          await self.repositoryStore.refreshOpenChecks(
            binding: binding, selection: query.selection)
        }
      }
      await repositoryRead
      await self.reprojectRepository(binding.repositoryID)
    }
  }

  /// Opens a scope of its own, because the caller's can end while the read is running.
  @discardableResult
  func readInBackground(
    _ checkout: GitRepositoryID, _ read: @escaping @MainActor () async -> Void
  ) -> Task<Void, Never> {
    Task { @MainActor [weak self] in
      await ServerGitOperationScope.$current.withValue(nil) {
        guard let self else { return }
        await GitHubEnvironmentScope.withRepository(
          checkout, backend: await self.backendProvider(checkout), fresh: true,
          leasePurpose: .read, operation: read)
      }
    }
  }

  /// GitHub answered, so failures that only said it could not be reached no longer hold.
  func clearReadFailures(binding: GitHubRepositoryBinding) async {
    let checkout = binding.localRepositoryID
    if accessFailures[checkout]?.canPassByItself == true {
      accessFailures.removeValue(forKey: checkout)
    }
    guard await repositoryStore.model(for: checkout)?.metadata.lastError != nil else { return }
    // The new rows do not wait for this read.
    await reprojectRepository(binding.repositoryID)
    _ = try? await trackedRead { await self.repositoryStore.refreshMetadata(binding: binding) }
  }

  /// A restored repository shows its saved details until they are read once, which also notices a
  /// renamed default branch.
  private func readRestoredRepository(binding: GitHubRepositoryBinding) async {
    let checkout = binding.localRepositoryID
    let metadata = await repositoryStore.model(for: checkout)?.metadata
    guard metadata?.source != .runtime || unfollowedCheckouts.contains(checkout),
      metadata?.refreshState != .pending
    else { return }
    await readRepository(of: checkout)
  }

  /// The config names the remotes, so the checkout can belong to another repository now.
  func gitConfigChanged(in checkout: GitRepositoryID) {
    guard !isTerminating else { return }
    configWrites[checkout, default: 0] += 1
    readRepositoryOnceSettled(checkout)
  }

  private func readRepositoryOnceSettled(_ checkout: GitRepositoryID) {
    configReads[checkout]?.cancel()
    configReads[checkout] = Task { @MainActor [weak self] in
      // A rebase in another worktree reports changes in bursts.
      try? await Task.sleep(for: Self.configSettleDelayForTesting ?? .milliseconds(500))
      guard !Task.isCancelled, let self else { return }
      let isKnown = await repositoryStore.model(for: checkout) != nil
      guard isKnown || accessFailures[checkout] != nil else { return }
      await readInBackground(checkout) { [weak self] in
        await self?.readRepository(of: checkout)
      }.value
    }
  }

  /// Reads which repository the checkout belongs to and follows it to another one. A failure
  /// leaves the rows alone, and says so when the user has to change something.
  private func readRepository(of checkout: GitRepositoryID) async {
    let writes = configWrites[checkout]
    let held = await repositoryStore.model(for: checkout)?.binding
    guard
      let generation = held?.contextGeneration
        ?? visibleTarget(on: checkout)?.contextGeneration
        ?? targets.values.first(where: { $0.localRepositoryID == checkout })?.contextGeneration
    else { return }
    let repository: GitHubResolvedRepository
    let current: GitHubRepositoryBinding
    do {
      repository = try await trackedRead { try await self.resolveRepository(checkout.root) }
      current = try GitHubRepositoryBinding(
        localRepositoryID: checkout, repositoryID: repository.id, contextGeneration: generation)
    } catch {
      guard writes == configWrites[checkout] else { return }
      unfollowedCheckouts.insert(checkout)
      let failure = Self.failureClass(error)
      // An earlier message no longer holds, and one that cannot pass would stop the next look.
      guard !failure.canPassByItself || accessFailures[checkout] != nil else { return }
      accessFailures[checkout] = failure
      for id in tabTargets(on: checkout) { await reproject(targetID: id) }
      return
    }
    let model = await repositoryStore.model(for: checkout)
    let isAnother = current != held
    // A later write brings its own read.
    guard model?.binding == held, writes == configWrites[checkout] else { return }
    // A read that started meanwhile brings the same details.
    if isAnother || model?.metadata.refreshState != .pending {
      await repositoryStore.bind(current)
      try? await acceptResolved(repository, binding: current)
    }
    accessFailures.removeValue(forKey: checkout)
    unfollowedCheckouts.remove(checkout)
    let tabs = tabTargets(on: checkout)
    // A refresh that is still running reads the repository that was left.
    if isAnother { refreshingTargetIDs.subtract(tabs) }
    for id in tabs {
      guard await waitUntilTargetReady(id) else { continue }
      await reproject(targetID: id)
      guard isAnother else { continue }
      _ = await selectPullRequestList(
        targetID: id, filter: GitHubPullRequestListSelection.initial.filter,
        showsCurrentBranch: false)
    }
    // Other tabs read their current branch when they are shown again.
    guard isAnother, let visible = visibleTarget(on: checkout) else { return }
    _ = await refreshCapturedCurrentPullRequest(targetID: visible.id)
  }

  private func tabTargets(on checkout: GitRepositoryID) -> [String] {
    localTargets.values.filter { targets[$0]?.localRepositoryID == checkout }
  }

  private func visibleTarget(on checkout: GitRepositoryID) -> Target? {
    guard let tab = focusedRepoStore.followedWorkspaceTabID,
      let target = localTargets[tab].flatMap({ targets[$0] }),
      target.localRepositoryID == checkout
    else { return nil }
    return target
  }

  private func acceptResolved(
    _ repository: GitHubResolvedRepository, binding: GitHubRepositoryBinding
  ) async throws {
    guard let token = await repositoryStore.beginMetadataRead(binding: binding),
      await repositoryStore.acceptMetadata(
        try GitHubRepositoryMetadata(
          repositoryID: repository.id, url: repository.url,
          defaultBranch: repository.defaultBranch),
        for: token, source: .runtime)
    else { throw GitHubServiceError.malformedOutput }
    await repositoryStore.persistBinding(binding)
  }

  private func refreshUnsettledChecksInBackground(
    binding: GitHubRepositoryBinding, selection: GitHubPullRequestListSelection
  ) {
    readInBackground(binding.localRepositoryID) { [weak self] in
      guard let self else { return }
      _ = try? await self.trackedRead {
        await self.repositoryStore.refreshUnsettledChecks(binding: binding, selection: selection)
      }
      await self.reprojectRepository(binding.repositoryID)
    }
  }

  private func pullRequestListSelection(
    target: Target, filter: GitHubPullRequestFilter, showsCurrentBranch: Bool
  ) throws -> GitHubPullRequestListSelection {
    guard showsCurrentBranch else { return GitHubPullRequestListSelection(filter: filter) }
    guard let localFullRef = target.localFullRef, let upstream = target.publishedUpstream
    else { throw GitHubServiceError.repositoryUnresolved }
    return GitHubPullRequestListSelection(
      filter: filter,
      currentBranch: try GitHubPullRequestCurrentBranchScope(
        localFullRef: localFullRef, remoteName: upstream.remoteName,
        headFullRef: upstream.headFullRef))
  }

  func refreshCapturedCurrentPullRequest(targetID: String) async -> Bool {
    guard targets[targetID]?.publishedUpstream != nil,
      await waitUntilTargetReady(targetID), !Task.isCancelled, !isTerminating,
      let target = targets[targetID],
      let (prepared, binding) = try? await preparePullRequestListTarget(
        targetID: targetID, target: target),
      !Task.isCancelled
    else { return false }
    guard
      await refreshCurrentAuthority(
        targetID: targetID, target: prepared, binding: binding, skipIfPending: true) != nil
    else { return false }
    await showMovedCurrentPullRequest(binding: binding)
    return true
  }

  /// After a push the current branch is read but no list is, so the pull request's rows take over
  /// what was read and only its checks are read again.
  private func showMovedCurrentPullRequest(binding: GitHubRepositoryBinding) async {
    guard let model = await repositoryStore.model(for: binding.localRepositoryID),
      let current = model.current.value.flatMap({ $0 }),
      model.lists.values.contains(where: { list in
        list.value?.contains {
          $0.id == current.id && $0.headObjectID != current.headObjectID
        } == true
      }), await repositoryStore.replacePullRequest(current, binding: binding)
    else { return }
    await reprojectRepository(binding.repositoryID)
    refreshUnsettledChecksInBackground(binding: binding, selection: model.selectedList)
  }

  /// `isRequested` is for a read the user asked for, which says so when GitHub cannot be reached.
  /// A background one leaves a repository that is on screen as it is. `readsAgain` looks up a
  /// repository that is already known, because the checkout can belong to another one now.
  func preparePullRequestListTarget(
    targetID: String, target: Target, isRequested: Bool = false, readsAgain: Bool = false
  ) async throws -> (Target, GitHubRepositoryBinding) {
    if !GitHubEnvironmentScope.contains(target.localRepositoryID) {
      return try await GitHubEnvironmentScope.withRepository(
        target.localRepositoryID, backend: await self.backendProvider(target.localRepositoryID),
        leasePurpose: .read
      ) {
        try await self.preparePullRequestListTarget(
          targetID: targetID, target: target, isRequested: isRequested, readsAgain: readsAgain)
      }
    }
    if !readsAgain, !usesForwardedOwner(target.localRepositoryID), let binding = target.binding,
      await repositoryStore.model(for: target.localRepositoryID)?.binding == binding
    {
      return (target, binding)
    }
    let writes = configWrites[target.localRepositoryID]
    defer {
      // The remotes can have changed since they were read.
      if writes != configWrites[target.localRepositoryID], !isTerminating {
        readRepositoryOnceSettled(target.localRepositoryID)
      }
    }
    let repository: GitHubResolvedRepository
    do {
      repository = try await trackedRead {
        try await self.resolveRepository(target.localRepositoryID.root)
      }
    } catch {
      let failure = Self.failureClass(error)
      let isOnScreen = await repositoryStore.model(for: target.localRepositoryID) != nil
      if isRequested || !isOnScreen || !failure.canPassByItself,
        isCurrentRepositoryTarget(targetID, target: target)
      {
        accessFailures[target.localRepositoryID] = failure
      }
      throw error
    }
    guard !Task.isCancelled, isCurrentRepositoryTarget(targetID, target: target) else {
      throw GitHubServiceError.cancelled
    }
    let binding = try GitHubRepositoryBinding(
      localRepositoryID: target.localRepositoryID, repositoryID: repository.id,
      contextGeneration: target.contextGeneration)
    await repositoryStore.bind(binding)
    try await acceptResolved(repository, binding: binding)
    guard !Task.isCancelled, isCurrentRepositoryTarget(targetID, target: target) else {
      throw GitHubServiceError.cancelled
    }
    // A concurrent refresh may have updated the target while the repository resolved; keep its state.
    let live = targets[targetID] ?? target
    let prepared = Target(
      id: live.id, localRepositoryID: live.localRepositoryID,
      contextGeneration: live.contextGeneration, workspaceTabID: live.workspaceTabID,
      binding: binding, currentQuery: live.currentQuery,
      pullRequest: live.pullRequest, localFullRef: live.localFullRef,
      localHeadObjectID: live.localHeadObjectID,
      workingTreeDirty: live.workingTreeDirty,
      publishedUpstream: live.publishedUpstream, slice: live.slice)
    targets[targetID] = prepared
    accessFailures.removeValue(forKey: target.localRepositoryID)
    return (prepared, binding)
  }

  func refreshCurrentAuthority(
    targetID: String, target: Target, binding: GitHubRepositoryBinding, skipIfPending: Bool = false
  ) async -> Target? {
    if !GitHubEnvironmentScope.contains(target.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(
        target.localRepositoryID, backend: await self.backendProvider(target.localRepositoryID),
        leasePurpose: .read
      ) {
        await self.refreshCurrentAuthority(
          targetID: targetID, target: target, binding: binding, skipIfPending: skipIfPending)
      }
    }
    guard let upstream = target.publishedUpstream else { return target }
    let query: GitHubCurrentBranchQueryIdentity
    do {
      let head = try await trackedRead {
        try await self.resolvePublishedHead(target.localRepositoryID, upstream)
      }
      guard
        let resolvedQuery = try currentQuery(
          for: target, repositoryID: binding.repositoryID, head: head)
      else { return nil }
      query = resolvedQuery
    } catch {
      return nil
    }
    guard !Task.isCancelled, isCurrentRepositoryTarget(targetID, target: target),
      (try? await trackedRead {
        await self.repositoryStore.refreshCurrent(
          binding: binding, query: query, skipIfPending: skipIfPending)
      }) == true,
      !Task.isCancelled, isCurrentRepositoryTarget(targetID, target: target)
    else { return nil }
    let refreshedTarget = Target(
      id: target.id, localRepositoryID: target.localRepositoryID,
      contextGeneration: target.contextGeneration, workspaceTabID: target.workspaceTabID,
      binding: binding, currentQuery: query, pullRequest: target.pullRequest,
      localFullRef: target.localFullRef, localHeadObjectID: target.localHeadObjectID,
      workingTreeDirty: target.workingTreeDirty,
      publishedUpstream: target.publishedUpstream, slice: target.slice)
    targets[targetID] = refreshedTarget
    await repositoryStore.persistCurrentQuery(
      GitHubPersistedCurrentQuery(query: query, upstream: upstream),
      localRepositoryID: target.localRepositoryID)
    await reproject(targetID: targetID)
    return refreshedTarget
  }

  func currentPullRequestTarget(
    _ target: Target, repository: GitHubRepositoryModel?, query: GitHubCurrentBranchQueryIdentity?
  ) -> String? {
    guard let repository, let query, Self.accepted(repository.current, runtimeRequired: true),
      let summary = repository.current.value.flatMap({ $0 })
    else { return nil }
    return captureTarget(
      binding: repository.binding, currentQuery: query, pullRequest: summary,
      workspaceTabID: target.workspaceTabID, localFullRef: target.localFullRef,
      localHeadObjectID: target.localHeadObjectID, workingTreeDirty: target.workingTreeDirty,
      publishedUpstream: target.publishedUpstream, slice: .current,
      reusing: focusedRepoStore.model(for: target.workspaceTabID)?.gitHubProjection
        .currentPullRequestTargetID)
  }

}
