import IbudoCommands
import IbudoCore
import IbudoServices

extension GitHubWorkflowCoordinator {
  func openMergePullRequest(
    targetID: String, context: ActionContextSnapshot? = nil
  ) async -> GitActionResult {
    guard !isTerminating else { return .unavailable(Self.terminationUnavailable()) }
    guard let target = targets[targetID],
      let authority = validatedAuthority(
        for: "github.open_merge_pull_request_modal", target: target),
      let summary = authority.pullRequest
    else { return .unavailable(GitHubActionHandlers.missingTarget()) }
    return executorReference.executor.openMerge(
      WorkflowMergePresentationInvocation(
        targetID: targetID, authority: authority, context: context,
        // Each load, including the open sheet's refreshes, starts from the target's current
        // pull request, which an earlier load may have refreshed.
        prepare: { [weak self] in
          guard let self, let target = self.targets[targetID],
            let authority = self.validatedAuthority(
              for: "github.open_merge_pull_request_modal", target: target),
            let summary = authority.pullRequest
          else { return nil }
          return await self.prepareMergePresentation(
            targetID: targetID, target: target, authority: authority, summary: summary)
        }))
  }

  private func prepareMergePresentation(
    targetID: String, target: Target, authority: WorkflowAuthority,
    summary: GitHubPullRequestSummary
  ) async -> WorkflowAuthority? {
    if !GitHubEnvironmentScope.contains(target.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(
        target.localRepositoryID, backend: await self.backendProvider(target.localRepositoryID)
      ) {
        await self.prepareMergePresentation(
          targetID: targetID, target: target, authority: authority, summary: summary)
      }
    }
    do {
      let repository = try await trackedRead {
        try await self.resolveRepository(target.localRepositoryID.root)
      }
      guard repository.id == authority.binding.repositoryID else { return nil }
      async let live = livePullRequest(summary.id)
      let mergeAuthority = try await trackedRead {
        try await self.resolveMergeAuthority(repository, summary.id.number)
      }
      guard !isTerminating else { return nil }
      var summary = summary
      // The merge guard compares against GitHub, so a list older than GitHub
      // (for example, before a new approval) would make every merge attempt fail.
      if let live = await live, live != summary {
        guard let refreshed = await refreshMergeTarget(targetID, authority: authority) else {
          return nil
        }
        summary = refreshed
      }
      guard mergeAuthority.repositoryID == summary.id.repositoryID,
        mergeAuthority.pullRequestNumber == summary.id.number,
        mergeAuthority.baseRefName == summary.baseRefName,
        let currentTarget = targets[targetID],
        let currentAuthority = validatedAuthority(
          for: "github.open_merge_pull_request_modal", target: currentTarget),
        currentAuthority.binding == authority.binding,
        currentAuthority.pullRequest == summary
      else { return nil }
      mergeAuthorities[target.localRepositoryID, default: [:]][summary.id] = mergeAuthority
      guard
        let presentationAuthority = validatedAuthority(
          for: "github.open_merge_pull_request_modal", target: currentTarget),
        presentationAuthority.mergeAuthority == mergeAuthority
      else { return nil }
      return presentationAuthority
    } catch {
      return nil
    }
  }

  private func livePullRequest(_ id: GitHubPullRequestID) async -> GitHubPullRequestSummary? {
    guard let readPullRequest else { return nil }
    return try? await trackedRead { try await readPullRequest(id) }
  }

  /// Refreshes the shown list and rebinds the target to the refreshed pull request.
  private func refreshMergeTarget(
    _ targetID: String, authority: WorkflowAuthority
  ) async -> GitHubPullRequestSummary? {
    await refreshMutationProjections(authority)
    guard !isTerminating, let target = targets[targetID],
      let repository = focusedRepoStore.model(for: target.workspaceTabID)?
        .gitHubProjection.repository,
      let refreshed = Self.projectedPullRequest(target: target, repository: repository)
    else { return nil }
    targets[targetID] = Target(
      id: target.id, localRepositoryID: target.localRepositoryID,
      contextGeneration: target.contextGeneration, workspaceTabID: target.workspaceTabID,
      binding: target.binding, currentQuery: target.currentQuery,
      pullRequest: refreshed, localFullRef: target.localFullRef,
      localHeadObjectID: target.localHeadObjectID,
      workingTreeDirty: target.workingTreeDirty,
      publishedUpstream: target.publishedUpstream, slice: target.slice)
    return refreshed
  }
}
