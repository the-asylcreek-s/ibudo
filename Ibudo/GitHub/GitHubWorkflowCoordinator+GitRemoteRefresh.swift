import IbudoCore
import IbudoServices

extension GitHubWorkflowCoordinator {
  func refreshAfterGitRemoteSync(
    localRepositoryID: GitRepositoryID,
    effect: GitRemoteSyncGitHubRefreshEffect
  ) async {
    if !GitHubEnvironmentScope.contains(localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(
        localRepositoryID, backend: await self.backendProvider(localRepositoryID),
        leasePurpose: .read
      ) {
        await self.refreshAfterGitRemoteSync(localRepositoryID: localRepositoryID, effect: effect)
      }
    }
    guard effect != .none, !isTerminating else { return }
    let targetIDs = localTargets.values.filter {
      targets[$0]?.localRepositoryID == localRepositoryID
    }
    for capturedTargetID in targetIDs {
      let targetID: String
      if effect == .currentBranchAndLists {
        guard !isTerminating, let captured = targets[capturedTargetID],
          let context = focusedRepoStore.model(for: captured.workspaceTabID)?.state.resolvedContext,
          context.repositoryID == localRepositoryID,
          context.contextGeneration == captured.contextGeneration
        else { continue }
        targetID = captureLocalContext(context)
        guard await waitUntilTargetReady(targetID) else { continue }
      } else {
        targetID = capturedTargetID
      }
      guard !isTerminating, readyTargetIDs.contains(targetID),
        let target = targets[targetID], let binding = target.binding
      else { continue }
      guard
        await refreshCurrentAuthority(
          targetID: targetID, target: target, binding: binding) != nil
      else { continue }
      guard !isTerminating, effect == .currentBranchAndLists else { continue }
      if let model = try? await trackedRead({
        await self.repositoryStore.model(for: localRepositoryID)
      }),
        let query = try? GitHubPullRequestListQuery(
          repositoryID: binding.repositoryID,
          selection: model.selectedList,
          generation: binding.contextGeneration)
      {
        guard !isTerminating else { return }
        let accepted = try? await trackedRead {
          await self.repositoryStore.refreshList(binding: binding, query: query)
        }
        if accepted == true { await clearReadFailures(binding: binding) }
        guard !isTerminating else { return }
        _ = try? await trackedRead {
          await self.repositoryStore.refreshUnsettledChecks(
            binding: binding, selection: model.selectedList)
        }
      }
      guard !isTerminating else { return }
      await reproject(targetID: targetID)
    }
  }
}
