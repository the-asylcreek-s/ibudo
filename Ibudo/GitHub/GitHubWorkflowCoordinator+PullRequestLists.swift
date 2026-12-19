import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import IbudoStorage

extension GitHubWorkflowCoordinator {
  /// Branch head object IDs stay out of the key so it does not grow with every commit.
  struct ListLoadKey: Hashable {
    let filter: GitHubPullRequestFilter
    let currentBranch: Bool

    init(_ selection: GitHubPullRequestListSelection) {
      filter = selection.filter
      currentBranch = selection.currentBranch != nil
    }
  }

  func refresh(targetID: String, recoverUnfinished: Bool = true) async -> GitActionResult {
    guard !isTerminating else { return .unavailable(Self.terminationUnavailable()) }
    guard let target = targets[targetID] else {
      return .unavailable(GitHubActionHandlers.missingTarget())
    }
    if !GitHubEnvironmentScope.contains(target.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(target.localRepositoryID, backend: await self.backendProvider(target.localRepositoryID)) {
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
      let (preparedTarget, binding) = try await preparePullRequestListTarget(
        targetID: targetID, target: target)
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
      }
      if !usesForwardedOwner(target.localRepositoryID), target.binding != nil {
        guard
          try await trackedRead({
            await self.repositoryStore.refreshMetadata(binding: binding)
          })
        else { throw GitHubServiceError.repositoryUnresolved }
      }
      let current = await refreshCurrentAuthority(
        targetID: targetID, target: preparedTarget, binding: binding)
      guard
        let refreshedTarget = current
          ?? (usesForwardedOwner(target.localRepositoryID) ? targets[targetID] : nil),
        isCurrentRepositoryTarget(targetID, target: refreshedTarget)
      else { throw GitHubServiceError.malformedOutput }
      guard
        let selection = await repositoryStore.model(
          for: refreshedTarget.localRepositoryID)?.selectedList
      else { throw GitHubServiceError.malformedOutput }
      let listQuery = try GitHubPullRequestListQuery(
        repositoryID: binding.repositoryID, selection: selection,
        generation: refreshedTarget.contextGeneration)
      listLoadStarts[refreshedTarget.localRepositoryID, default: [:]][ListLoadKey(selection)] = Date()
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
      accessFailures.removeValue(forKey: target.localRepositoryID)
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

  func selectPullRequestList(
    targetID: String, filter: GitHubPullRequestFilter, showsCurrentBranch: Bool
  ) async -> GitActionResult {
    guard !isTerminating, readyTargetIDs.contains(targetID), var target = targets[targetID]
    else { return .unavailable(Self.staleAuthorityReason()) }
    guard !showsCurrentBranch || target.supportsCurrentBranchFilter else {
      return .unavailable(Self.currentBranchUnavailableReason())
    }
    if target.binding == nil {
      guard accessFailures[target.localRepositoryID] == nil,
        let (prepared, _) = try? await preparePullRequestListTarget(
          targetID: targetID, target: target)
      else {
        await reproject(targetID: targetID)
        return .unavailable(Self.readUnavailable())
      }
      target = prepared
    }
    guard let binding = target.binding,
      let selection = try? pullRequestListSelection(
        target: target, filter: filter, showsCurrentBranch: showsCurrentBranch),
      let query = try? GitHubPullRequestListQuery(
        repositoryID: binding.repositoryID, selection: selection,
        generation: target.contextGeneration)
    else { return .unavailable(Self.readUnavailable()) }
    let selectionChanged = await repositoryStore.selectList(
      selection, for: target.localRepositoryID)
    await reproject(targetID: targetID)
    // Re-selecting the shown list is the panel's load-on-open request. A list that loaded or failed
    // reloads at most once per cache TTL; Sync retries at any time.
    if !selectionChanged {
      if refreshingTargetIDs.contains(targetID) { return .succeeded }
      let list = await repositoryStore.model(for: target.localRepositoryID)?.lists[selection]
      if list?.value != nil || list?.lastError != nil,
        await listWasStartedWithinCacheTTL(selection, in: target.localRepositoryID)
      {
        refreshUnsettledChecksInBackground(
          targetID: targetID, binding: binding, selection: selection)
        return .succeeded
      }
    }
    listLoadStarts[target.localRepositoryID, default: [:]][ListLoadKey(selection)] = Date()
    let cache = await repositoryStore.projectListCache(binding: binding, query: query)
    await reproject(targetID: targetID)
    switch cache {
    case .fresh:
      if selectionChanged {
        refreshPullRequestChecksInBackground(
          targetID: targetID, binding: binding, selection: selection)
      } else {
        refreshUnsettledChecksInBackground(
          targetID: targetID, binding: binding, selection: selection)
      }
      return .succeeded
    case .inFlight:
      return .succeeded
    case .rejected:
      return .unavailable(Self.readUnavailable())
    case .refresh(let token):
      refreshPullRequestListInBackground(
        targetID: targetID, binding: binding, query: query, token: token)
    }
    return .succeeded
  }

  private func listWasStartedWithinCacheTTL(
    _ selection: GitHubPullRequestListSelection, in repository: GitRepositoryID
  ) async -> Bool {
    guard let started = listLoadStarts[repository]?[ListLoadKey(selection)] else { return false }
    let ttl =
      await repositoryStore.configuredCacheTTL
      ?? TimeInterval(IbudoConfig.defaults.storage.githubCacheTTLMinutes * 60)
    return Date().timeIntervalSince(started) < ttl
  }

  func refreshPullRequestListInBackground(
    targetID: String, binding: GitHubRepositoryBinding,
    query: GitHubPullRequestListQuery,
    token: GitHubRepositoryReadToken? = nil,
    replacingPendingRead: Bool = false
  ) {
    Task { @MainActor [weak self] in
      guard let self else { return }
      await GitHubEnvironmentScope.withRepository(binding.localRepositoryID, backend: await self.backendProvider(binding.localRepositoryID), fresh: true) {
        let refreshToken: GitHubRepositoryReadToken
        if let token {
          refreshToken = token
        } else if replacingPendingRead,
          let token = await self.repositoryStore.beginListRead(binding: binding, query: query)
        {
          refreshToken = token
        } else {
          switch await self.repositoryStore.beginListRefresh(binding: binding, query: query) {
          case .started(let token): refreshToken = token
          case .inFlight, .rejected: return
          }
        }
        await self.reproject(targetID: targetID)
        let accepted = try? await self.trackedRead {
          await self.repositoryStore.refreshList(
            binding: binding, query: query, token: refreshToken)
        }
        await self.reproject(targetID: targetID)
        guard accepted == true else { return }
        _ = try? await self.trackedRead {
          await self.repositoryStore.refreshOpenChecks(
            binding: binding, selection: query.selection)
        }
        await self.reproject(targetID: targetID)
      }
    }
  }

  func refreshPullRequestChecksInBackground(
    targetID: String, binding: GitHubRepositoryBinding,
    selection: GitHubPullRequestListSelection
  ) {
    Task { @MainActor [weak self] in
      guard let self else { return }
      await GitHubEnvironmentScope.withRepository(binding.localRepositoryID, backend: await self.backendProvider(binding.localRepositoryID), fresh: true) {
        _ = try? await self.trackedRead {
          await self.repositoryStore.refreshOpenChecks(
            binding: binding, selection: selection)
        }
        await self.reproject(targetID: targetID)
      }
    }
  }

  private func refreshUnsettledChecksInBackground(
    targetID: String, binding: GitHubRepositoryBinding,
    selection: GitHubPullRequestListSelection
  ) {
    Task { @MainActor [weak self] in
      guard let self else { return }
      await GitHubEnvironmentScope.withRepository(binding.localRepositoryID, backend: await self.backendProvider(binding.localRepositoryID), fresh: true) {
        _ = try? await self.trackedRead {
          await self.repositoryStore.refreshUnsettledChecks(
            binding: binding, selection: selection)
        }
        await self.reproject(targetID: targetID)
      }
    }
  }

  private func pullRequestListSelection(
    target: Target, filter: GitHubPullRequestFilter, showsCurrentBranch: Bool
  ) throws -> GitHubPullRequestListSelection {
    guard showsCurrentBranch else { return GitHubPullRequestListSelection(filter: filter) }
    guard let localFullRef = target.localFullRef,
      let localHeadObjectID = target.localHeadObjectID,
      let upstream = target.publishedUpstream
    else { throw GitHubServiceError.repositoryUnresolved }
    return GitHubPullRequestListSelection(
      filter: filter,
      currentBranch: try GitHubPullRequestCurrentBranchScope(
        localFullRef: localFullRef, localHeadObjectID: localHeadObjectID,
        headFullRef: upstream.headFullRef,
        headObjectID: upstream.remoteTrackingObjectID))
  }

  func refreshCapturedCurrentPullRequest(targetID: String) async -> Bool {
    guard targets[targetID]?.publishedUpstream != nil,
      await waitUntilTargetReady(targetID), !Task.isCancelled, !isTerminating,
      let target = targets[targetID],
      let (prepared, binding) = try? await preparePullRequestListTarget(
        targetID: targetID, target: target),
      !Task.isCancelled
    else { return false }
    return await refreshCurrentAuthority(
      targetID: targetID, target: prepared, binding: binding, skipIfPending: true) != nil
  }

  func preparePullRequestListTarget(
    targetID: String, target: Target
  ) async throws -> (Target, GitHubRepositoryBinding) {
    if !GitHubEnvironmentScope.contains(target.localRepositoryID) {
      return try await GitHubEnvironmentScope.withRepository(target.localRepositoryID, backend: await self.backendProvider(target.localRepositoryID)) {
        try await self.preparePullRequestListTarget(targetID: targetID, target: target)
      }
    }
    if !usesForwardedOwner(target.localRepositoryID), let binding = target.binding,
      await repositoryStore.model(for: target.localRepositoryID)?.binding == binding
    {
      return (target, binding)
    }
    let repository: GitHubResolvedRepository
    do {
      repository = try await trackedRead {
        try await self.resolveRepository(target.localRepositoryID.root)
      }
    } catch {
      if isCurrentRepositoryTarget(targetID, target: target) {
        accessFailures[target.localRepositoryID] = Self.failureClass(error)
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
    guard let token = await repositoryStore.beginMetadataRead(binding: binding),
      await repositoryStore.acceptMetadata(
        try GitHubRepositoryMetadata(
          repositoryID: repository.id, url: repository.url,
          defaultBranch: repository.defaultBranch),
        for: token, source: .runtime)
    else { throw GitHubServiceError.malformedOutput }
    await repositoryStore.persistBinding(binding)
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
      return await GitHubEnvironmentScope.withRepository(target.localRepositoryID, backend: await self.backendProvider(target.localRepositoryID)) {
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
      publishedUpstream: target.publishedUpstream, slice: .current)
  }

}
