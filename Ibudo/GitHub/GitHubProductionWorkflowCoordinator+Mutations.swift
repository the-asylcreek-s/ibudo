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
    switch result {
    case .succeeded:
      return .init(dispatchResult: .succeeded, outcome: .applied)
    case .cancelled:
      return mutationUnavailable(
        reason:
          "Checkout was cancelled. Refresh Git to check the current branch before trying again.",
        code: "github_checkout_cancelled")
    case .outcomeUncertain:
      return .init(
        dispatchResult: .unavailable(
          ActionUnavailable(
            reason:
              "Checkout may have completed. Refresh Git and check the current branch before trying again.",
            diagnosticCode: "github_checkout_uncertain")),
        outcome: .unresolved, diagnosticCode: "github_checkout_uncertain")
    case .otherWorktree(let message):
      let code = "github_checkout_other_worktree"
      // A modal shows the reason itself; other sources have nowhere to show it.
      if Self.currentModalSubmissionID == nil { GestureFailurePresenter.report(code, message) }
      return mutationUnavailable(reason: message, code: code)
    default:
      return mutationUnavailable(
        reason: "The pull request was not checked out.",
        code: "github_checkout_not_applied")
    }
  }

  func cancelCheckout(repositoryID: GitRepositoryID) {
    for (id, repository) in activeCheckoutRepositories where repository == repositoryID {
      activeCheckoutTasks[id]?.cancel()
    }
  }

  func prepareClose(
    _ invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowCloseAuthorization? {
    if !GitHubEnvironmentScope.contains(invocation.authority.binding.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(
        invocation.authority.binding.localRepositoryID,
        backend: await self.backendProvider(invocation.authority.binding.localRepositoryID)
      ) {
        await self.prepareClose(invocation)
      }
    }
    guard let presentation = presentationIdentity(invocation) else { return nil }
    let binding = GitHubCloseConfirmationBinding(presentation: presentation)
    let mutation = pullRequestMutationService(
      presentation: presentation, authority: invocation.authority)
    let confirmationID = await mutation.confirmClose(binding)
    closeSessions[invocation.targetID] = CloseSession(
      service: mutation, binding: binding)
    return .init(binding: binding, confirmationID: confirmationID)
  }

  func close(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    let repositoryID = invocation.authority.binding.localRepositoryID
    if !GitHubEnvironmentScope.contains(repositoryID) {
      return await GitHubEnvironmentScope.withRepository(
        repositoryID, backend: await self.backendProvider(repositoryID)
      ) {
        await self.close(invocation)
      }
    }
    guard case .close(let authorization) = invocation.authorization,
      let session = closeSessions.removeValue(forKey: invocation.targetID),
      session.binding == authorization.binding
    else { return Self.unavailableMutation() }
    registerModalMutationOperation(invocation.operationID)
    defer { unregisterModalMutationOperation(invocation.operationID) }
    await lifecycleTestSeam.beforeModalMutationStart()
    await invocation.publishOperationState()
    let result = await session.service.close(
      session.binding, confirmationID: authorization.confirmationID,
      workingRepositoryID: invocation.authority.binding.localRepositoryID,
      operationID: invocation.operationID)
    await finishOwnerMutation(invocation, outcome: result.outcome)
    return mapMutationResult(result, action: "close")
  }

  func presentConfirmation(
    _ invocation: GitHubWorkflowCoordinator.WorkflowConfirmationInvocation
  ) {
    guard let context = invocation.context else { return }
    let origin = origin(for: context)
    schedule { [weak self] in
      guard let self else { return }
      _ = await self.modalCoordinator.presentConfirmation(
        GitHubConfirmationModalRequest(
          actionID: invocation.consequence == .checkout
            ? "github.checkout_pull_request" : "github.close_pull_request",
          targetID: invocation.targetID, context: context,
          prompt: invocation.prompt),
        origin: origin)
    }
  }

  func openMerge(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMergePresentationInvocation
  ) -> GitActionResult {
    guard let context = invocation.context,
      let summary = invocation.authority.pullRequest
    else { return Self.unavailable() }
    let formID = UUID().uuidString
    let origin = origin(for: context)
    schedule { [weak self] in
      guard let self else { return }
      await self.lifecycleTestSeam.beforeMergePresentation()
      guard !Task.isCancelled, self.contextIsCurrent(context) else { return }
      _ = await self.modalCoordinator.presentMerge(
        GitHubMergeModalRequest(
          targetID: invocation.targetID, formID: formID,
          context: context,
          presentation: Self.loadingMergePresentation(summary: summary),
          isLoading: true,
          didPresent: { [weak self] in
            self?.schedule { [weak self] in
              await self?.refreshMergePresentation(
                invocation, formID: formID, context: context)
              await self?.keepMergeSheetFresh(invocation, formID: formID, context: context)
            }
          }),
        origin: origin)
      if self.modalCoordinator.mergeFormValue(formID) == nil {
        self.mergeSessions.removeValue(forKey: formID)
      }
    }
    return .succeeded
  }

  /// Loads the sheet's GitHub facts. A refresh of an open sheet keeps its last good facts
  /// and the user's choices when the read fails.
  func refreshMergePresentation(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMergePresentationInvocation,
    formID: String, context: ActionContextSnapshot, isRefresh: Bool = false
  ) async {
    let repositoryID = invocation.authority.binding.localRepositoryID
    // The loads share one scope and only read, so an open sheet leaves the checkout free.
    let loaded = await GitHubEnvironmentScope.withRepository(
      repositoryID, backend: await backendProvider(repositoryID), leasePurpose: .read
    ) {
      await loadMergePresentation(
        invocation, formID: formID, context: context, reportsFailure: !isRefresh)
    }
    guard let loaded, !Task.isCancelled, contextIsCurrent(context) else { return }
    var session = loaded.session
    session.ownerRetry = mergeSessions[formID]?.ownerRetry
    mergeSessions[formID] = session
    let applied =
      isRefresh
      ? modalCoordinator.refreshMerge(formID: formID, presentation: loaded.presentation)
      : modalCoordinator.updateMerge(formID: formID, presentation: loaded.presentation)
    if !applied { mergeSessions.removeValue(forKey: formID) }
  }

  private func loadMergePresentation(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMergePresentationInvocation,
    formID: String, context: ActionContextSnapshot, reportsFailure: Bool
  ) async -> (session: MergeSession, presentation: GitHubMergePullRequestFormPresentation)? {
    let repositoryID = invocation.authority.binding.localRepositoryID
    let usesOwner = ownerMutation != nil && repositoryID.endpoint == .local
    async let liveChecks = mergeSheetChecks(invocation.authority)
    guard let authority = await invocation.prepare() else {
      // A merge still waiting for its receipt is settled by trying it again, merged or not.
      let refusal =
        mergeSessions[formID]?.ownerRetry == nil
        ? await workflowProvider()?.mergeRefusal(invocation) : nil
      guard !Task.isCancelled, contextIsCurrent(context) else { return nil }
      if let refusal {
        modalCoordinator.failMergeLoading(formID: formID, message: refusal.reason)
        return nil
      }
      guard reportsFailure else { return nil }
      modalCoordinator.failMergeLoading(
        formID: formID,
        message:
          "GitHub merge options could not be loaded. Close this dialog and Sync before trying again."
      )
      return nil
    }
    let prepared = GitHubWorkflowCoordinator.WorkflowPresentationInvocation(
      targetID: invocation.targetID, authority: authority, context: context)
    guard !Task.isCancelled, contextIsCurrent(context),
      let summary = authority.pullRequest,
      let mergeAuthority = authority.mergeAuthority,
      let presentation = presentationIdentity(prepared)
    else { return nil }
    async let cleanupContext = mergeCleanupContext(summary: summary, invocation: prepared)
    guard let checks = await liveChecks else {
      guard reportsFailure, !Task.isCancelled, contextIsCurrent(context) else { return nil }
      modalCoordinator.failMergeLoading(
        formID: formID,
        message:
          "GitHub checks could not be loaded. Close this dialog and Sync before trying again.")
      return nil
    }
    // Only the owner path confirms and merges against what the sheet showed.
    let sheetDetail =
      usesOwner ? GitHubPullRequestDetail(summary: summary, checks: checks) : nil
    let cleanup = await cleanupContext
    guard !Task.isCancelled, contextIsCurrent(context) else { return nil }
    // A push between the two reads leaves checks about the commit before it.
    let isAboutAnotherCommit = checks.headObjectID.map { $0 != summary.headObjectID } ?? false
    let mutation = pullRequestMutationService(
      presentation: presentation, authority: authority)
    return (
      session: MergeSession(
        service: mutation, presentation: presentation,
        authority: mergeAuthority, cleanup: cleanup, summary: summary, sheetDetail: sheetDetail),
      presentation: Self.mergePresentation(
        summary: summary, authority: mergeAuthority, cleanup: cleanup,
        checks: isAboutAnotherCommit ? nil : checks)
    )
  }

  func mergeSheetChecks(
    _ authority: GitHubWorkflowCoordinator.WorkflowAuthority
  ) async -> GitHubCheckSummary? {
    guard let id = authority.pullRequest?.id else { return nil }
    let repositoryID = authority.binding.localRepositoryID
    return try? await GitHubEnvironmentScope.withRepository(
      repositoryID, backend: await backendProvider(repositoryID)
    ) {
      try await service.checks(id)
    }
  }

  func prepareMerge(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMergePreparationInvocation
  ) async throws -> GitHubWorkflowCoordinator.WorkflowMergeAuthorization? {
    if !GitHubEnvironmentScope.contains(invocation.authority.binding.localRepositoryID) {
      return try await GitHubEnvironmentScope.withRepository(
        invocation.authority.binding.localRepositoryID,
        backend: await self.backendProvider(invocation.authority.binding.localRepositoryID),
        leasePurpose: .read
      ) {
        try await self.prepareMerge(invocation)
      }
    }
    guard let session = mergeSessions[invocation.formID],
      let summary = invocation.authority.pullRequest,
      session.presentation.pullRequestID == summary.id
    else { return nil }
    if let retry = session.ownerRetry,
      mergeBinding(
        formID: invocation.formID, authority: invocation.authority,
        checks: retry.binding.checks, mergeAuthority: retry.binding.authorization.authority)
        == retry.binding
    {
      let confirmationID = await session.service.confirmMerge(retry.binding)
      return .init(binding: retry.binding, confirmationID: confirmationID)
    }
    if ownerMutation != nil, invocation.authority.binding.localRepositoryID.endpoint == .local {
      guard let sheetDetail = session.sheetDetail, sheetDetail.summary == summary,
        let binding = mergeBinding(
          formID: invocation.formID, authority: invocation.authority,
          checks: sheetDetail.checks, mergeAuthority: session.authority)
      else { return nil }
      let confirmationID = await session.service.confirmMerge(binding)
      return .init(binding: binding, confirmationID: confirmationID)
    }
    async let detail = service.pullRequestDetail(summary.id)
    async let resolved = service.resolveRepository(summary.id.repositoryID)
    let (liveDetail, repository) = try await (detail, resolved)
    let liveAuthority = try await service.mergeAuthority(
      repository: repository, number: summary.id.number,
      expectedBaseRefName: summary.baseRefName)
    guard liveDetail.summary == summary,
      let binding = mergeBinding(
        formID: invocation.formID, authority: invocation.authority,
        checks: liveDetail.checks, mergeAuthority: liveAuthority)
    else { return nil }
    let confirmationID = await session.service.confirmMerge(binding)
    return .init(binding: binding, confirmationID: confirmationID)
  }

  func merge(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    let repositoryID = invocation.authority.binding.localRepositoryID
    if !GitHubEnvironmentScope.contains(repositoryID) {
      return await GitHubEnvironmentScope.withRepository(
        repositoryID, backend: await self.backendProvider(repositoryID)
      ) {
        await self.merge(invocation)
      }
    }
    guard case .merge(let authorization) = invocation.authorization,
      let formID = invocation.formID,
      let session = mergeSessions[formID],
      mergeBinding(
        formID: formID, authority: invocation.authority,
        checks: authorization.binding.checks,
        mergeAuthority: authorization.binding.authorization.authority)
        == authorization.binding
    else { return Self.unavailableMutation() }
    registerModalMutationOperation(invocation.operationID)
    defer { unregisterModalMutationOperation(invocation.operationID) }
    await lifecycleTestSeam.beforeModalMutationStart()
    await invocation.publishOperationState()
    let result = await session.service.merge(
      authorization.binding, confirmationID: authorization.confirmationID,
      workingRepositoryID: invocation.authority.binding.localRepositoryID,
      operationID: invocation.operationID, confirmedSummary: session.sheetDetail?.summary,
      onCleanup: { [weak self] result in
        await self?.finishMergeAfterDismissal(
          formID: formID, invocation: invocation, binding: authorization.binding, result: result)
      })
    if let ownerMutation, repositoryID.endpoint == .local {
      let pending = await ownerMutation.hasPending(
        invocation.authority.binding.repositoryID, checkout: repositoryID)
      if pending, result.outcome == .unresolved {
        mergeSessions[formID]?.ownerRetry = (invocation.authority, authorization.binding)
      } else if !pending {
        mergeSessions[formID]?.ownerRetry = nil
      }
    }
    let mapped = mapMutationResult(result, action: "merge")
    if ownerMutation != nil, repositoryID.endpoint == .local,
      mapped.diagnosticCode == "github_merge_cleanup_incomplete"
    {
      finishMergeAfterDismissal(
        formID: formID, invocation: invocation, binding: authorization.binding, result: result)
      mergeSessions.removeValue(forKey: formID)
      return .init(dispatchResult: .succeeded, outcome: .applied)
    }
    if !result.ownerCleanupPending {
      await refreshAfterMerge(invocation, binding: authorization.binding, result: result)
    }
    if case .succeeded = mapped.dispatchResult {
      mergeSessions.removeValue(forKey: formID)
    }
    return mergeSessions[formID]?.ownerRetry != nil ? Self.ownerReceiptPending(mapped) : mapped
  }

  private func finishMergeAfterDismissal(
    formID: String, invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation,
    binding: GitHubMergeConfirmationBinding, result: GitHubPullRequestMutationResult
  ) {
    guard !Task.isCancelled, !discarded, workflowProvider()?.isTerminating != true else { return }
    modalCoordinator.afterMergeDismissal(formID: formID) { [weak self] in
      self?.schedule { [weak self] in
        guard let self else { return }
        defer { modalCoordinator.mergeCleanupDidFinish(formID: formID) }
        guard !Task.isCancelled, !discarded, workflowProvider()?.isTerminating != true
        else { return }
        // The sheet only reaches here after the owner confirmed the merge.
        await refreshAfterMerge(invocation, binding: binding, result: result, mergeConfirmed: true)
        guard !Task.isCancelled else { return }
        if result.outcome == .unresolved {
          modalCoordinator.showMergeCleanupIssues(
            "The pull request was merged, but ibùdó could not confirm that branch cleanup "
              + "finished. Refresh the repository to check its branches.")
          return
        }
        guard let cleanup = result.cleanup, !cleanup.remaining.isEmpty else { return }
        modalCoordinator.showMergeCleanupIssues(
          Self.mergeCleanupResultReason(cleanup: cleanup, steps: result.cleanupSteps))
      }
    }
  }

  private func refreshAfterMerge(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation,
    binding: GitHubMergeConfirmationBinding, result: GitHubPullRequestMutationResult,
    mergeConfirmed: Bool = false
  ) async {
    // Cleanup without a receipt may have changed the checkout and the PR lists anyway.
    let cleanupUnconfirmed = mergeConfirmed && result.outcome == .unresolved
    let ranLocalCleanup = result.cleanupSteps.contains {
      $0.step != .deleteRemoteHead && $0.status != .skipped
    }
    await finishOwnerMutation(
      invocation, outcome: cleanupUnconfirmed ? .applied : result.outcome,
      refreshCheckout: ranLocalCleanup || cleanupUnconfirmed,
      switchTarget: result.cleanup?.completed.contains(.switchBranch) == true
        ? binding.cleanupBindings?.switchTarget : nil)
  }

  private func mergeBinding(
    formID: String, authority: GitHubWorkflowCoordinator.WorkflowAuthority,
    checks: GitHubCheckSummary, mergeAuthority: GitHubPullRequestMergeAuthority
  ) -> GitHubMergeConfirmationBinding? {
    guard let form = modalCoordinator.mergeFormValue(formID),
      let session = mergeSessions[formID],
      session.presentation.pullRequestID == authority.pullRequest?.id,
      let authorization = try? GitHubMergeAuthorizationBinding(
        authority: mergeAuthority, selectedMethod: form.method),
      let cleanup = Self.mergeCleanupProgress(form: form, context: session.cleanup)
    else { return nil }
    let cleanupBindings = Self.mergeCleanupBindings(
      form: form, progress: cleanup, context: session.cleanup)
    guard cleanup.requested.isEmpty || cleanupBindings != nil else { return nil }
    return try? GitHubMergeConfirmationBinding(
      presentation: session.presentation, checks: checks,
      authorization: authorization,
      consequence: mergeConsequence(mergeAuthority),
      cleanup: cleanup, cleanupBindings: cleanupBindings)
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

  private func presentationIdentity(
    _ invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation
  ) -> GitHubPullRequestPresentationIdentity? {
    guard let summary = invocation.authority.pullRequest else { return nil }
    return try? GitHubPullRequestPresentationIdentity(
      summary: summary, acceptedTargetID: invocation.targetID,
      contextGeneration: invocation.authority.binding.contextGeneration)
  }

  private func pullRequestMutationService(
    presentation: GitHubPullRequestPresentationIdentity,
    authority: GitHubWorkflowCoordinator.WorkflowAuthority
  ) -> GitHubPullRequestMutationService {
    GitHubPullRequestMutationService(
      executor: executor, coordinator: operationCoordinator,
      readPresentation: { [service] id in
        let summary = try await service.pullRequest(id)
        return try GitHubPullRequestPresentationIdentity(
          summary: summary, acceptedTargetID: presentation.acceptedTargetID,
          contextGeneration: presentation.contextGeneration)
      },
      readDetail: { [service] in try await service.pullRequestDetail($0) },
      readAuthority: { [service] id in
        let repository = try await service.resolveRepository(id.repositoryID)
        return try await service.mergeAuthority(
          repository: repository, number: id.number,
          expectedBaseRefName: presentation.baseRefName)
      },
      refresh: { [weak self] _ in
        guard let self,
          ownerMutation == nil || authority.binding.localRepositoryID.endpoint != .local
        else { return }
        await workflowProvider()?.refreshMutationProjections(authority)
      }, runCleanup: runCleanup, ownerMutation: ownerMutation,
      readSummary: { [service] in try await service.pullRequest($0) })
  }

  static func mergePresentation(
    summary: GitHubPullRequestSummary,
    authority: GitHubPullRequestMergeAuthority,
    cleanup: MergeCleanupContext,
    checks: GitHubCheckSummary? = nil
  ) -> GitHubMergePullRequestFormPresentation {
    let methods: [GitHubMergeMethod]
    let selected: GitHubMergeMethod?
    let queueTitle: String?
    let isSubmissionEnabled: Bool
    var blockers: [GitHubMergeBlocker] = []
    switch authority.mode {
    case .ordinary(let allowed, let defaultMethod):
      methods = GitHubMergeMethod.allCases.filter(allowed.contains)
      selected = defaultMethod ?? methods.first
      queueTitle = nil
      blockers = GitHubPullRequestMergePolicy.blockers(summary: summary, checks: checks)
      // The click compares this summary with a fresh one, so wait for mergeability to settle.
      if blockers.isEmpty, summary.mergeability == .unknown { blockers = [.checkingMergeability] }
      isSubmissionEnabled = selected != nil && blockers.isEmpty
    case .queueRequired(let method, let capability, let entry, _):
      methods = []
      selected = nil
      queueTitle =
        "\(mergeMethodTitle(method)) · \(mergeQueueTitle(capability: capability, entry: entry))"
      isSubmissionEnabled = authority.authorization(selectedMethod: nil) != nil
    }
    let cleanupAllowed: Bool
    if case .ordinary = authority.mode { cleanupAllowed = true } else { cleanupAllowed = false }
    let switchTargets = cleanupAllowed ? cleanup.switchTargets.keys.sorted() : []
    // Never preselect an unrelated branch; without the base, the user picks one.
    let selectedSwitchTarget =
      switchTargets.contains(summary.baseRefName) ? summary.baseRefName : nil
    let localDeletionNote: String? =
      if !cleanupAllowed {
        "Not available for merge queue"
      } else if cleanup.pullRequestLocalHead == nil {
        "No local branch at the pull request head"
      } else if let worktree = cleanup.headWorktreeName {
        "Checked out in \(worktree)"
      } else if cleanup.pullRequestLocalHeadIsCurrent && cleanup.switchTargets.isEmpty {
        "Checked out here, with no branch to switch to"
      } else {
        nil
      }
    return GitHubMergePullRequestFormPresentation(
      targetTitle: summary.title,
      baseTitle: summary.baseRefName,
      headTitle: mergeHeadTitle(summary),
      allowedMethods: methods, selectedMethod: selected,
      queueStatusTitle: queueTitle, isSubmissionEnabled: isSubmissionEnabled,
      canDeleteLocalHead: localDeletionNote == nil,
      canDeleteRemoteHead: cleanupAllowed && cleanup.remoteHead != nil,
      requiresSwitchForLocalDeletion: cleanupAllowed
        && cleanup.pullRequestLocalHead != nil
        && cleanup.pullRequestLocalHeadIsCurrent,
      switchTargets: switchTargets, selectedSwitchTarget: selectedSwitchTarget,
      localDeletionNote: localDeletionNote,
      switchNote: cleanupAllowed
        ? cleanup.baseWorktreeName.map { "\(summary.baseRefName) is checked out in \($0)" } : nil,
      pullRequestNumber: summary.id.number,
      headShortSHA: String(summary.headObjectID.rawValue.prefix(7)),
      blockers: blockers)
  }

  /// The head branch, with the owner only when it lives in another repository.
  static func mergeHeadTitle(_ summary: GitHubPullRequestSummary) -> String {
    switch summary.headRepositoryID {
    case summary.id.repositoryID: summary.headRefName
    case let fork?: "\(fork.nameWithOwner):\(summary.headRefName)"
    case nil: "deleted fork:\(summary.headRefName)"
    }
  }

  private static func loadingMergePresentation(
    summary: GitHubPullRequestSummary
  ) -> GitHubMergePullRequestFormPresentation {
    GitHubMergePullRequestFormPresentation(
      targetTitle: summary.title,
      baseTitle: summary.baseRefName,
      headTitle: mergeHeadTitle(summary),
      allowedMethods: [], selectedMethod: nil,
      isSubmissionEnabled: false,
      pullRequestNumber: summary.id.number,
      headShortSHA: String(summary.headObjectID.rawValue.prefix(7)))
  }

  private static func mergeMethodTitle(_ method: GitHubMergeMethod) -> String {
    switch method {
    case .mergeCommit: "Merge commit"
    case .squash: "Squash"
    case .rebase: "Rebase"
    }
  }

  func mergeCleanupContext(
    summary: GitHubPullRequestSummary,
    invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation
  ) async -> MergeCleanupContext {
    let localRepositoryID = invocation.authority.binding.localRepositoryID
    if !GitHubEnvironmentScope.contains(localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(
        localRepositoryID, backend: await self.backendProvider(localRepositoryID)
      ) {
        await self.mergeCleanupContext(summary: summary, invocation: invocation)
      }
    }
    let bindingLocalHead: GitHubLocalRefIdentity?
    if let fullRef = invocation.authority.localFullRef,
      let objectID = invocation.authority.localHeadObjectID
    {
      bindingLocalHead = try? GitHubLocalRefIdentity(
        fullRef: fullRef, objectID: objectID)
    } else {
      bindingLocalHead = nil
    }
    let snapshot: GitRepositorySnapshot?
    if let tabID = invocation.authority.workspaceTabID {
      snapshot = focusedRepoStore.model(for: tabID)?.state.resolvedContext?.snapshot
    } else {
      snapshot = nil
    }
    let branches: [GitBranchEntry] = snapshot?.branches ?? []
    let pullRequestFullRef = "refs/heads/\(summary.headRefName)"
    let branch = branches.first {
      $0.kind == .local && $0.fullRefName == pullRequestFullRef
        && $0.objectID == summary.headObjectID
    }
    let pullRequestLocalHead = branch.flatMap {
      try? GitHubLocalRefIdentity(fullRef: $0.fullRefName, objectID: $0.objectID)
    }
    let remoteRepositories =
      (try? await GitHubCreateRemoteResolver(runner: gitRunner).repositories(
        localRepositoryID: localRepositoryID, host: summary.id.repositoryID.host,
        headFullRef: "refs/heads/\(summary.baseRefName)")) ?? [:]
    let switchTargetPairs: [(String, GitHubLocalRefIdentity)] = branches.compactMap { branch in
      guard branch.kind == .local, branch.fullRefName != pullRequestFullRef,
        branch.checkedOutWorktreePath == nil,
        Self.mergeSwitchRemote(
          branch: branch, summary: summary, repositories: remoteRepositories) != nil,
        let identity = try? GitHubLocalRefIdentity(
          fullRef: branch.fullRefName, objectID: branch.objectID)
      else { return nil }
      return (branch.displayName, identity)
    }
    let switchTargets = Dictionary(uniqueKeysWithValues: switchTargetPairs)
    let switchRemotePairs: [(String, GitHubMergeSwitchRemote)] = branches.compactMap { branch in
      guard switchTargets[branch.displayName] != nil,
        let remote = Self.mergeSwitchRemote(
          branch: branch, summary: summary, repositories: remoteRepositories)
      else { return nil }
      return (branch.displayName, remote)
    }
    let switchRemotes = Dictionary(uniqueKeysWithValues: switchRemotePairs)
    let remoteHead = Self.remoteCleanupHead(summary: summary)
    let worktreePaths = branches.compactMap(\.checkedOutWorktreePath) + [localRepositoryID.root]
    func otherWorktreeName(_ branch: GitBranchEntry?) -> String? {
      guard let branch, !branch.isCurrent, let path = branch.checkedOutWorktreePath else {
        return nil
      }
      return GitRepositoryPath.distinctName(path, among: worktreePaths)
    }
    let baseBranch = branches.first {
      $0.kind == .local && $0.fullRefName == "refs/heads/\(summary.baseRefName)"
    }
    return MergeCleanupContext(
      localRepositoryID: localRepositoryID, bindingLocalHead: bindingLocalHead,
      pullRequestLocalHead: pullRequestLocalHead,
      pullRequestLocalHeadIsCurrent: branch?.isCurrent == true,
      switchTargets: switchTargets, switchRemotes: switchRemotes,
      remoteHead: remoteHead, headWorktreeName: otherWorktreeName(branch),
      baseWorktreeName: otherWorktreeName(baseBranch))
  }

  static func mergeSwitchRemote(
    branch: GitBranchEntry,
    summary: GitHubPullRequestSummary,
    repositories: [String: GitHubRepositoryID]
  ) -> GitHubMergeSwitchRemote? {
    let configuredIdentity = branch.upstreamFullRefName.flatMap {
      GitBranchParser.remoteIdentity(
        for: $0, configuredRemoteNames: Array(repositories.keys))
    }
    if branch.fullRefName == "refs/heads/\(summary.baseRefName)" {
      let matching = repositories.filter { $0.value == summary.id.repositoryID }
      let remoteName: String?
      if let configuredIdentity,
        repositories[configuredIdentity.remoteName] == summary.id.repositoryID
      {
        remoteName = configuredIdentity.remoteName
      } else if matching.count == 1 {
        remoteName = matching.first?.key
      } else {
        remoteName = nil
      }
      guard let remoteName else { return nil }
      return try? GitHubMergeSwitchRemote(
        remoteName: remoteName,
        fullRef: "refs/heads/\(summary.baseRefName)", repositoryID: summary.id.repositoryID)
    }
    guard let configuredIdentity,
      repositories[configuredIdentity.remoteName] != nil
    else { return nil }
    return try? GitHubMergeSwitchRemote(
      remoteName: configuredIdentity.remoteName,
      fullRef: "refs/heads/\(configuredIdentity.localName)",
      repositoryID: repositories[configuredIdentity.remoteName])
  }

  static func mergeCleanupProgress(
    form: GitHubMergePullRequestFormValue, context: MergeCleanupContext
  ) -> GitHubMergeCleanupProgress? {
    if form.deleteLocalHead && context.pullRequestLocalHead == nil { return nil }
    if form.deleteRemoteHead && context.remoteHead == nil { return nil }
    if let switchTarget = form.switchTarget {
      guard context.switchTargets[switchTarget] != nil
      else { return nil }
    }
    if form.deleteLocalHead && context.pullRequestLocalHeadIsCurrent
      && form.switchTarget == nil
    {
      return nil
    }
    var requested: [GitHubCleanupStep] = []
    if form.switchTarget != nil { requested.append(.switchBranch) }
    if form.deleteLocalHead { requested.append(.deleteLocalHead) }
    if form.deleteRemoteHead { requested.append(.deleteRemoteHead) }
    return try? GitHubMergeCleanupProgress(requested: requested, completed: [])
  }

  static func remoteCleanupHead(
    summary: GitHubPullRequestSummary
  ) -> GitHubHeadRefIdentity? {
    guard let repositoryID = summary.headRepositoryID else { return nil }
    switch summary.crossRepository {
    case .no:
      guard repositoryID == summary.id.repositoryID else { return nil }
    case .yes:
      guard repositoryID != summary.id.repositoryID else { return nil }
    case .unknown:
      return nil
    }
    return try? GitHubHeadRefIdentity(
      repositoryID: repositoryID,
      fullRef: "refs/heads/\(summary.headRefName)",
      objectID: summary.headObjectID)
  }

  static func mergeCleanupBindings(
    form: GitHubMergePullRequestFormValue, progress: GitHubMergeCleanupProgress,
    context: MergeCleanupContext
  ) -> GitHubMergeCleanupBindings? {
    guard !progress.requested.isEmpty else { return nil }
    let localHead = form.deleteLocalHead ? context.pullRequestLocalHead : nil
    let switchTarget = form.switchTarget.flatMap { context.switchTargets[$0] }
    let switchRemote = form.switchTarget.flatMap { context.switchRemotes[$0] }
    let remoteHead = form.deleteRemoteHead ? context.remoteHead : nil
    return try? GitHubMergeCleanupBindings(
      progress: progress, localRepositoryID: context.localRepositoryID,
      localHead: localHead, switchTarget: switchTarget,
      switchRemote: switchRemote, remoteHead: remoteHead)
  }

  private static func mergeQueueTitle(
    capability: GitHubMergeQueueCapability, entry: GitHubMergeQueueEntry?
  ) -> String {
    if let entry {
      return "Merge queue: \(entry.status.rawValue.replacingOccurrences(of: "_", with: " "))"
    }
    switch capability {
    case .canEnqueue: return "Add to merge queue"
    case .alreadyQueued: return "Already in merge queue"
    case .unavailable: return "Merge queue unavailable"
    case .unknown: return "Merge queue status unknown"
    }
  }

  private func mergeConsequence(
    _ authority: GitHubPullRequestMergeAuthority
  ) -> GitHubMergeConsequence {
    switch authority.mode {
    case .ordinary: .immediate
    case .queueRequired: .deferred
    }
  }

  private func mapMutationResult(
    _ result: GitHubPullRequestMutationResult, action: String
  ) -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    if result.failure == .ownerUpgradeRequired { return Self.ownerUpgradeRequired() }
    if result.failure == .ownerOperationExcluded { return Self.mutationExcluded() }
    if result.failure == .gitHubUnreadable {
      let reason = GitHubWorkflowCoordinator.gitHubUnreadableReason()
      return .init(
        dispatchResult: .unavailable(reason), outcome: .notApplied,
        diagnosticCode: reason.diagnosticCode)
    }
    if action == "merge", result.failure == .stalePresentation {
      let code = "github_merge_stale"
      return .init(
        dispatchResult: .unavailable(
          ActionUnavailable(
            reason: "The pull request changed on GitHub after this dialog opened.",
            diagnosticCode: code)),
        outcome: .notApplied, diagnosticCode: code)
    }
    if let refusal = result.refusal, result.outcome == .notApplied {
      return .refused(
        "GitHub refused the \(action)", reason: refusal,
        diagnosticCode: "github_\(action)_not_applied")
    }
    if let reason = result.serverRefusal, result.outcome == .notApplied {
      let code = "github_\(action)_not_applied"
      return .init(
        dispatchResult: .unavailable(ActionUnavailable(reason: reason, diagnosticCode: code)),
        outcome: .notApplied, diagnosticCode: code)
    }
    return Self.mutationDispatchResult(
      outcome: result.outcome, failurePresent: result.failure != nil,
      cleanup: result.cleanup, cleanupSteps: result.cleanupSteps, action: action,
      terminationBlocked: result.terminationBlocked)
  }

  static func mutationDispatchResult(
    outcome: GitHubMutationOutcome?, failurePresent: Bool,
    cleanup: GitHubMergeCleanupProgress?,
    cleanupSteps: [GitHubMergeCleanupStepResult] = [], action: String,
    terminationBlocked: Bool = false
  ) -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    let classified = outcome ?? (terminationBlocked ? .unresolved : .notApplied)
    if action == "merge", outcome == .applied,
      let cleanup, !cleanup.remaining.isEmpty
    {
      let code = "github_merge_cleanup_incomplete"
      let reason = mergeCleanupResultReason(cleanup: cleanup, steps: cleanupSteps)
      return .init(
        dispatchResult: .unavailable(
          ActionUnavailable(
            reason: reason, diagnosticCode: code)),
        outcome: classified, diagnosticCode: code)
    }
    guard !failurePresent, classified == .applied else {
      let code =
        classified == .unresolved
        ? "github_\(action)_unresolved" : "github_\(action)_not_applied"
      let reason =
        classified == .unresolved
        ? "The pull request \(action) outcome is unresolved."
        : "The pull request \(action) was not applied."
      return .init(
        dispatchResult: .unavailable(
          ActionUnavailable(
            reason: reason, diagnosticCode: code)),
        outcome: classified, diagnosticCode: code)
    }
    return .init(dispatchResult: .succeeded, outcome: classified)
  }

  private static func mergeCleanupResultReason(
    cleanup: GitHubMergeCleanupProgress,
    steps: [GitHubMergeCleanupStepResult]
  ) -> String {
    let indexed = Dictionary(uniqueKeysWithValues: steps.map { ($0.step, $0) })
    let details = cleanup.requested.map { step in
      let result = indexed[step]
      let status = result?.status ?? (cleanup.completed.contains(step) ? .completed : .failed)
      let label: String
      switch step {
      case .switchBranch: label = "Switch branch and fast-forward"
      case .deleteLocalHead: label = "Delete local branch"
      case .deleteRemoteHead: label = "Delete remote branch"
      }
      let reason = result?.message.map { " — \($0)" } ?? ""
      return "\(status.rawValue.capitalized): \(label)\(reason)"
    }
    return (["Pull request merged."] + details).joined(separator: "\n")
  }

  private func mutationUnavailable(
    reason: String, code: String,
    outcome: GitHubMutationOutcome = .notApplied
  ) -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    .init(
      dispatchResult: .unavailable(
        ActionUnavailable(
          reason: reason, diagnosticCode: code)),
      outcome: outcome, diagnosticCode: code)
  }
}
