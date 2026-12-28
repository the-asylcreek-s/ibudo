import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices

extension GitHubProductionWorkflowCoordinator {
  func prepareCheckout(
    _ invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation
  ) async -> GitHubCheckoutAuthorization? {
    if !GitHubEnvironmentScope.contains(invocation.authority.binding.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(
        invocation.authority.binding.localRepositoryID,
        backend: await self.backendProvider(invocation.authority.binding.localRepositoryID)
      ) {
        await self.prepareCheckout(invocation)
      }
    }
    guard let live = checkoutContext(invocation) else { return nil }
    let executionBundle = invocation.authority.workspaceTabID.flatMap {
      focusedRepoStore.model(for: $0)?.executionBundle
    }
    let checkout = GitHubCheckoutPullRequestService(
      runner: gitRunner, queue: operationQueue,
      coordinator: operationCoordinator,
      observe: { [weak self] in
        guard let self else { throw CancellationError() }
        return try await self.observeCheckout(invocation, captured: live)
      },
      refreshLocal: { [weak self] domains in
        await self?.refreshLocal(
          invocation.authority, domains: domains,
          operationID: "github-checkout-\(invocation.targetID)",
          executionBundle: executionBundle)
      },
      refreshCurrentPullRequest: { [weak self] in
        guard let workspaceTabID = invocation.authority.workspaceTabID else { return }
        await self?.workflowProvider()?
          .refreshCurrentAfterLocalMutation(workspaceTabID: workspaceTabID)
      })
    guard let authorization = try? await checkout.prepare(live) else { return nil }
    checkoutServices[invocation.targetID] = checkout
    return authorization
  }

  func checkout(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    let repositoryID = invocation.authority.binding.localRepositoryID
    guard case .checkout(let authorization) = invocation.authorization,
      let checkout = checkoutServices.removeValue(forKey: invocation.targetID)
    else { return Self.unavailableMutation() }
    let run = invocation.authority.workspaceTabID
      .flatMap { focusedRepoStore.model(for: $0)?.state.resolvedContext?.sourcePaneContentID }
      .map {
        GitBellRun(
          checkoutOfPullRequest: authorization.context.presentation.pullRequestID.number,
          repositoryID: repositoryID, operationID: GitOperationID(invocation.operationID),
          paneID: $0)
      }
    run?.began()
    let taskID = UUID()
    let task = Task {
      let backend = await backendProvider(repositoryID)
      return await ServerGitOperationScope.$stopsWhenCancelled.withValue(true) {
        await checkout.checkout(
          authorization, operationID: invocation.operationID, backend: backend)
      }
    }
    activeCheckoutTasks[taskID] = task
    activeCheckoutRepositories[taskID] = repositoryID
    await invocation.publishOperationState()
    if let submissionID = Self.currentModalSubmissionID {
      checkoutModalSubmissionIDs.insert(submissionID)
    }
    let result = await task.value
    activeCheckoutTasks.removeValue(forKey: taskID)
    activeCheckoutRepositories.removeValue(forKey: taskID)
    // An open sheet shows the reason itself.
    let isShownInSheet = Self.currentModalSubmissionID != nil && modalCoordinator.isPresenting
    switch result {
    case .succeeded:
      run?.succeeded()
      return .init(dispatchResult: .succeeded, outcome: .applied)
    case .cancelled:
      let reason =
        "Checkout was cancelled. Refresh Git to check the current branch before trying again."
      // Not dropped like other cancels: the branch may have changed.
      return mutationUnavailable(
        reason: reason, code: "github_checkout_cancelled",
        isAlreadyTold: run.map {
          $0.report($0.unconfirmedTitle, detail: reason, shownElsewhere: isShownInSheet)
        } ?? false)
    case .outcomeUncertain:
      let reason =
        "Checkout may have completed. Refresh Git and check the current branch before trying again."
      var unavailable = ActionUnavailable(
        reason: reason, diagnosticCode: "github_checkout_uncertain")
      unavailable.isAlreadyTold =
        run.map {
          $0.report($0.unconfirmedTitle, detail: reason, shownElsewhere: isShownInSheet)
        } ?? false
      return .init(
        dispatchResult: .unavailable(unavailable), outcome: .unresolved,
        diagnosticCode: "github_checkout_uncertain")
    case .otherWorktree(let message):
      run?.dropped()
      let code = "github_checkout_other_worktree"
      // A modal shows the reason itself; other sources have nowhere to show it.
      if Self.currentModalSubmissionID == nil { GestureFailurePresenter.report(code, message) }
      return mutationUnavailable(reason: message, code: code)
    default:
      let reason = "The pull request was not checked out."
      var detail = reason
      if case .commandFailed(let gitReason) = result, !gitReason.isEmpty { detail = gitReason }
      return mutationUnavailable(
        reason: reason, code: "github_checkout_not_applied",
        isAlreadyTold: run.map {
          $0.report($0.failedTitle, detail: detail, shownElsewhere: isShownInSheet)
        } ?? false)
    }
  }

  func cancelCheckout(repositoryID: GitRepositoryID) {
    for (id, repository) in activeCheckoutRepositories where repository == repositoryID {
      activeCheckoutTasks[id]?.cancel()
    }
  }

  private func checkoutContext(
    _ invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation
  ) -> GitHubCheckoutLiveContext? {
    let authority = invocation.authority
    guard let presentation = presentationIdentity(invocation),
      let objectID = authority.localHeadObjectID
    else { return nil }
    return GitHubCheckoutLiveContext(
      presentation: presentation,
      localRepositoryID: authority.binding.localRepositoryID,
      localFullRef: authority.localFullRef, localHeadObjectID: objectID,
      workingTreeDirty: authority.workingTreeDirty)
  }

  private func observeCheckout(
    _ invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation,
    captured: GitHubCheckoutLiveContext
  ) async throws -> GitHubCheckoutLiveContext {
    guard let workspaceTabID = invocation.authority.workspaceTabID,
      let context = focusedRepoStore.model(for: workspaceTabID)?.state.resolvedContext,
      context.repositoryID == captured.localRepositoryID,
      context.contextGeneration == captured.presentation.contextGeneration
    else { throw CancellationError() }
    let resolved = try await service.resolveRepository(
      at: captured.localRepositoryID.root,
      candidateHost: captured.presentation.pullRequestID.repositoryID.host)
    guard resolved.id == captured.presentation.pullRequestID.repositoryID else {
      throw CancellationError()
    }
    let summary = try await service.pullRequest(captured.presentation.pullRequestID)
    let presentation = try GitHubPullRequestPresentationIdentity(
      summary: summary, acceptedTargetID: captured.presentation.acceptedTargetID,
      contextGeneration: context.contextGeneration)
    let observedRoot = try await checkoutGitOutput(
      ["rev-parse", "--show-toplevel"], root: captured.localRepositoryID.root)
    guard GitRepositoryPath.lexicalRoot(observedRoot) == captured.localRepositoryID.root else {
      throw CancellationError()
    }
    let fullRef = try await checkoutGitOptionalOutput(
      ["symbolic-ref", "--quiet", "HEAD"], root: captured.localRepositoryID.root)
    let objectID = try GitObjectID(
      try await checkoutGitOutput(
        ["rev-parse", "HEAD"], root: captured.localRepositoryID.root))
    let status = try await checkoutGitData(
      ["status", "--porcelain=v1", "-z"], root: captured.localRepositoryID.root)
    return GitHubCheckoutLiveContext(
      presentation: presentation, localRepositoryID: context.repositoryID,
      localFullRef: fullRef, localHeadObjectID: objectID,
      workingTreeDirty: !status.isEmpty)
  }

  private func checkoutGitOutput(_ arguments: [String], root: String) async throws -> String {
    let data = try await checkoutGitData(arguments, root: root)
    guard let output = String(data: data, encoding: .utf8) else { throw CancellationError() }
    return output.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func checkoutGitOptionalOutput(
    _ arguments: [String], root: String
  ) async throws -> String? {
    let result = await gitRunner.run(
      GitCommandRequest(
        repoRoot: root, repositoryID: GitHubEnvironmentScope.current?.repositoryID,
        arguments: arguments, timeout: 5,
        requestID: GitRequestID(UUID().uuidString)))
    guard result.didStart, !result.timedOut, !result.cancelled,
      !result.stdoutTruncated
    else { throw CancellationError() }
    guard result.exitCode == 0 else { return nil }
    guard let output = String(data: result.stdout, encoding: .utf8) else {
      throw CancellationError()
    }
    return output.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func checkoutGitData(_ arguments: [String], root: String) async throws -> Data {
    let result = await gitRunner.run(
      GitCommandRequest(
        repoRoot: root, repositoryID: GitHubEnvironmentScope.current?.repositoryID,
        arguments: arguments, timeout: 5,
        requestID: GitRequestID(UUID().uuidString)))
    guard result.didStart, result.exitCode == 0, !result.timedOut,
      !result.cancelled, !result.stdoutTruncated
    else { throw CancellationError() }
    return result.stdout
  }
}
