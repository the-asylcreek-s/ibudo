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
          guard let self else { return nil }
          self.followShownPullRequest(targetID: targetID)
          guard let target = self.targets[targetID],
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
        target.localRepositoryID, backend: await self.backendProvider(target.localRepositoryID),
        leasePurpose: .read
      ) {
        await self.prepareMergePresentation(
          targetID: targetID, target: target, authority: authority, summary: summary)
      }
    }
    do {
      // The live read needs nothing from the repository, so it overlaps both reads below.
      async let live = livePullRequest(summary.id)
      let repository = try await trackedRead {
        try await self.resolveRepository(target.localRepositoryID.root)
      }
      guard repository.id == authority.binding.repositoryID else { return nil }
      let mergeAuthority = try await trackedRead {
        try await self.resolveMergeAuthority(
          repository, summary.id.number, summary.baseRefName)
      }
      guard !isTerminating else { return nil }
      var summary = summary
      // The merge guard compares against GitHub, so a list older than GitHub
      // (for example, before a new approval) would make every merge attempt fail.
      if let live = await live, live != summary {
        guard let refreshed = await adoptLivePullRequest(live, targetID: targetID, authority: authority)
        else { return nil }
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

  /// Rebinds the target to the pull request GitHub just reported, without waiting for the
  /// lists to be read again; they refresh in the background.
  private func adoptLivePullRequest(
    _ live: GitHubPullRequestSummary, targetID: String, authority: WorkflowAuthority
  ) async -> GitHubPullRequestSummary? {
    guard live.id == authority.pullRequest?.id,
      await repositoryStore.replacePullRequest(live, binding: authority.binding)
    else { return nil }
    await reprojectRepository(authority.binding.repositoryID)
    guard !isTerminating, let target = targets[targetID],
      let repository = focusedRepoStore.model(for: target.workspaceTabID)?
        .gitHubProjection.repository,
      let refreshed = Self.projectedPullRequest(target: target, repository: repository),
      refreshed == live
    else { return nil }
    refreshProjectionsInBackground(authority)
    targets[targetID]?.pullRequest = refreshed
    return refreshed
  }

  /// A read behind the open sheet can find newer facts first and give the row a new target, so
  /// the sheet's own target follows what the list shows.
  private func followShownPullRequest(targetID: String) {
    guard let shown = shownPullRequest(targetID: targetID) else { return }
    targets[targetID]?.pullRequest = shown
  }

  /// The newest version on screen of the pull request `targetID` was made for.
  func shownPullRequest(targetID: String) -> GitHubPullRequestSummary? {
    guard let target = targets[targetID],
      let repository = focusedRepoStore.model(for: target.workspaceTabID)?
        .gitHubProjection.repository,
      let shown = Self.projectedPullRequest(target: target, repository: repository),
      shown.id == target.pullRequest?.id
    else { return nil }
    return shown
  }

  /// Why the pull request can never be merged now, such as someone else having merged it.
  /// Asks GitHub when the row is gone, since the Open list drops a merged pull request.
  func mergeRefusal(
    _ invocation: WorkflowMergePresentationInvocation
  ) async -> ActionUnavailable? {
    var pullRequest = shownPullRequest(targetID: invocation.targetID)
    if pullRequest == nil, let id = invocation.authority.pullRequest?.id {
      pullRequest = await livePullRequest(id)
    }
    return pullRequest.flatMap {
      Self.pullRequestRefusal(
        for: "github.merge_pull_request", pullRequest: $0, forwardedWithoutLocalHead: false)
    }
  }

  private func refreshProjectionsInBackground(_ authority: WorkflowAuthority) {
    readInBackground(authority.binding.localRepositoryID) { [weak self] in
      _ = try? await self?.trackedRead { await self?.refreshMutationProjections(authority) }
    }
  }
}
