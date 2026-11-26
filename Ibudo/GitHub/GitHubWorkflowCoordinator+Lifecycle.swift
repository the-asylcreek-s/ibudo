import Foundation
import IbudoCore

extension GitHubWorkflowCoordinator {
  func captureLocalContext(_ context: GitFocusedRepoContext) -> String {
    let localIdentity = Self.localIdentity(context.snapshot)
    branchDivergence[context.workspaceTabID] = (
      context.snapshot?.branch.aheadCount ?? 0,
      context.snapshot?.branch.behindCount ?? 0
    )
    var invalidateCurrent = false
    if let existingID = localTargets[context.workspaceTabID],
      let existing = targets[existingID],
      existing.localRepositoryID == context.repositoryID,
      existing.contextGeneration == context.contextGeneration,
      existing.localFullRef == localIdentity?.fullRef,
      existing.localHeadObjectID == localIdentity?.objectID,
      existing.workingTreeDirty == localIdentity?.workingTreeDirty,
      existing.publishedUpstream == localIdentity?.upstream
    {
      return existingID
    }
    if let oldID = localTargets[context.workspaceTabID], let oldTarget = targets[oldID] {
      targets.removeValue(forKey: oldID)
      targetRestorations.removeValue(forKey: oldID)
      targetReadinessTokens.removeValue(forKey: oldID)
      readyTargetIDs.remove(oldID)
      if oldTarget.localRepositoryID == context.repositoryID {
        invalidateCurrent = true
      }
    }
    remoteAvailableRepositories.remove(context.repositoryID)
    let id = UUID().uuidString
    targets[id] = Target(
      id: id, localRepositoryID: context.repositoryID,
      contextGeneration: context.contextGeneration, workspaceTabID: context.workspaceTabID,
      binding: nil, currentQuery: nil, pullRequest: nil,
      localFullRef: localIdentity?.fullRef, localHeadObjectID: localIdentity?.objectID,
      workingTreeDirty: localIdentity?.workingTreeDirty ?? false,
      publishedUpstream: localIdentity?.upstream,
      slice: .repository)
    localTargets[context.workspaceTabID] = id
    scheduleReadiness(targetID: id) {
      if invalidateCurrent {
        await self.repositoryStore.invalidateCurrent(localRepositoryID: context.repositoryID)
      }
      await self.restoreTarget(targetID: id)
      await self.restoreOwnerOperations(targetID: id)
    }
    return id
  }

  func waitUntilTargetReady(_ targetID: String) async -> Bool {
    guard let restoration = targetRestorations[targetID] else {
      return readyTargetIDs.contains(targetID)
    }
    await restoration.value
    return readyTargetIDs.contains(targetID)
  }

  func waitUntilRestored() async -> Bool {
    await awaitRestoration()
    return restorationCompleted
  }

  func invalidateCurrent(localRepositoryID: GitRepositoryID) async {
    await repositoryStore.invalidateCurrent(localRepositoryID: localRepositoryID)
    targets = targets.filter {
      $0.value.localRepositoryID != localRepositoryID || $0.value.pullRequest == nil
    }
    readyTargetIDs.formIntersection(targets.keys)
    targetRestorations = targetRestorations.filter { targets[$0.key] != nil }
    targetReadinessTokens = targetReadinessTokens.filter { targets[$0.key] != nil }
  }

  func applicationWillTerminate() -> Task<Bool, Never> {
    if let terminationTask { return terminationTask }
    isTerminating = true
    let task = Task { @MainActor in
      guard await executorReference.executor.terminatePresentations() else {
        isTerminating = false
        terminationTask = nil
        return false
      }
      pendingConfirmations.removeAll()
      let restorations = Array(targetRestorations.values)
      restorations.forEach { $0.cancel() }
      targetRestorations.removeAll()
      targetReadinessTokens.removeAll()
      readyTargetIDs.removeAll()
      ownerOperationWatches.values.forEach { $0.cancel() }
      ownerOperationWatches.removeAll()
      let reads = Array(activeReads.values)
      reads.forEach { $0.cancel() }
      executorReference.executor.cancelActiveMutations()
      for restoration in restorations { await restoration.value }
      for read in reads { await read.wait() }
      await waitForActiveMutations()
      return true
    }
    terminationTask = task
    return task
  }

  private func waitForActiveMutations() async {
    guard activeMutationCount > 0 else { return }
    await withCheckedContinuation { mutationCompletionWaiters.append($0) }
  }

  func finishActiveMutation() {
    activeMutationCount -= 1
    guard activeMutationCount == 0 else { return }
    let waiters = mutationCompletionWaiters
    mutationCompletionWaiters.removeAll()
    waiters.forEach { $0.resume() }
  }
}
