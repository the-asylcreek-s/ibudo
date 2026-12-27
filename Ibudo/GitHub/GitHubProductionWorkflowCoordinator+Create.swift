import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices

extension GitHubProductionWorkflowCoordinator {
  func openCreate(
    _ invocation: GitHubWorkflowCoordinator.WorkflowCreatePresentationInvocation
  ) -> GitActionResult {
    guard let context = invocation.context else { return Self.unavailable() }
    let formID = UUID().uuidString
    let origin = origin(for: context)
    schedule { [weak self] in
      guard let self else { return }
      guard !Task.isCancelled, self.contextIsCurrent(context) else { return }
      _ = await self.modalCoordinator.presentCreate(
        GitHubCreateModalRequest(
          targetID: invocation.targetID, formID: formID, context: context,
          presentation: Self.loadingCreatePresentation(invocation),
          isLoading: true,
          didPresent: { [weak self] in
            self?.schedule { [weak self] in
              await self?.refreshCreatePresentation(
                invocation, formID: formID, context: context)
            }
          },
          revalidate: { [weak self] form in
            guard let self, let authority = self.createSessions[formID]?.authority else {
              return GitHubCreatePullRequestFormValidation(
                consequenceTitle: "Create PR", selectionIsValid: false)
            }
            return await self.createValidation(
              formID: formID, targetID: invocation.targetID,
              authority: authority, form: form)
          },
          searchMetadata: { [weak self] field, query in
            guard let self, self.contextIsCurrent(context),
              let authority = self.createSessions[formID]?.authority,
              let metadata = authority.metadata
            else { throw GitHubServiceError.cancelled }
            return try await GitHubEnvironmentScope.withRepository(
              authority.binding.localRepositoryID,
              backend: await self.backendProvider(authority.binding.localRepositoryID),
              leasePurpose: .read
            ) {
              try await GitHubCreateMetadataService(executor: self.executor)
                .search(repository: metadata.repositoryID, field: field, query: query)
            }
          }),
        origin: origin)
      if self.modalCoordinator.createFormValue(formID) == nil {
        self.createSessions.removeValue(forKey: formID)
      }
    }
    return .succeeded
  }

  /// The sheet opens with only what the binding knows; the default base appears once loaded.
  private static func loadingCreatePresentation(
    _ invocation: GitHubWorkflowCoordinator.WorkflowCreatePresentationInvocation
  ) -> GitHubCreatePullRequestFormPresentation {
    GitHubCreatePullRequestFormPresentation(
      repositoryTitle: invocation.binding.repositoryID.nameWithOwner,
      headTitle: createHeadTitle(invocation.localFullRef),
      defaultBaseRefName: "")
  }

  func refreshCreatePresentation(
    _ invocation: GitHubWorkflowCoordinator.WorkflowCreatePresentationInvocation,
    formID: String, context: ActionContextSnapshot
  ) async {
    let preparation = await invocation.prepare()
    guard !Task.isCancelled, contextIsCurrent(context) else { return }
    let authority: GitHubWorkflowCoordinator.WorkflowAuthority
    switch preparation {
    case .failed(let message):
      modalCoordinator.failCreateLoading(formID: formID, message: message)
      return
    case .ready(let prepared):
      authority = prepared
    }
    guard let metadata = authority.metadata,
      let branchValue = await awaitCreateBranchValue(authority)
    else {
      guard !Task.isCancelled, contextIsCurrent(context) else { return }
      modalCoordinator.failCreateLoading(
        formID: formID, message: GitHubWorkflowCoordinator.createLoadFailedMessage)
      return
    }
    let repositoryID = authority.binding.localRepositoryID
    let loaded = await GitHubEnvironmentScope.withRepository(
      repositoryID, backend: await backendProvider(repositoryID), leasePurpose: .read
    ) {
      await loadCreatePresentation(authority, metadata: metadata, branchValue: branchValue)
    }
    guard !Task.isCancelled, contextIsCurrent(context) else { return }
    switch loaded {
    case .failed(let message):
      modalCoordinator.failCreateLoading(formID: formID, message: message)
    case .loaded(let choices, let remoteRepositories, let presentation):
      createSessions[formID] = CreateSession(
        targetID: invocation.targetID, authority: authority,
        choices: choices, remoteRepositories: remoteRepositories, validation: nil)
      guard modalCoordinator.updateCreate(formID: formID, presentation: presentation) else {
        createSessions.removeValue(forKey: formID)
        return
      }
      modalCoordinator.revalidateCreate(formID: formID)
    }
  }

  private func awaitCreateBranchValue(
    _ authority: GitHubWorkflowCoordinator.WorkflowAuthority
  ) async -> GitBranchPaletteValue? {
    let deadline = ContinuousClock.now + createBranchWait
    while !Task.isCancelled {
      if let value = createBranchValue(authority) { return value }
      guard ContinuousClock.now < deadline else { return nil }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return nil
  }

  private enum CreateLoad {
    case loaded(
      choices: GitHubCreateBranchChoices, remoteRepositories: [String: GitHubRepositoryID],
      presentation: GitHubCreatePullRequestFormPresentation)
    case failed(String)
  }

  private func loadCreatePresentation(
    _ authority: GitHubWorkflowCoordinator.WorkflowAuthority,
    metadata: GitHubRepositoryMetadata, branchValue: GitBranchPaletteValue
  ) async -> CreateLoad {
    // Sync's remotes can be partial or stale, so the live remotes decide the choices.
    guard
      let remoteRepositories = try? await GitHubCreateRemoteResolver(runner: gitRunner)
        .repositories(
          localRepositoryID: authority.binding.localRepositoryID,
          host: metadata.repositoryID.host,
          headFullRef: authority.localFullRef ?? "refs/heads/\(metadata.defaultBranch)")
    else {
      return .failed(
        "The repository's remotes could not be read. Close this dialog and try again.")
    }
    let choices = createChoices(
      branchValue, metadata: metadata, remoteRepositories: remoteRepositories)
    guard let headFullRef = choices.selectedHeadFullRef,
      let baseFullRef = choices.selectedBaseFullRef,
      let head = choices.heads.first(where: { $0.fullRefName == headFullRef }),
      let base = choices.bases.first(where: { $0.fullRefName == baseFullRef })
    else {
      return .failed(
        "Creating a pull request needs a head branch and a remote-tracking \(metadata.defaultBranch) branch from a \(metadata.repositoryID.nameWithOwner) remote. Fetch the remote and try again."
      )
    }
    let suggestion = await GitHubCreateBranchComparisonService(runner: gitRunner)
      .suggestedDescription(
        repositoryID: authority.binding.localRepositoryID, base: base, head: head)
    return .loaded(
      choices: choices, remoteRepositories: remoteRepositories,
      presentation: createPresentation(
        authority, metadata: metadata, choices: choices,
        remoteNames: remoteRepositories.keys.sorted(), suggestion: suggestion))
  }

  private func createChoices(
    _ branchValue: GitBranchPaletteValue, metadata: GitHubRepositoryMetadata,
    remoteRepositories: [String: GitHubRepositoryID]
  ) -> GitHubCreateBranchChoices {
    GitHubCreateBranchSelectionPolicy.choices(
      branches: branchValue.branches, remoteRepositories: remoteRepositories,
      baseRepositoryID: metadata.repositoryID,
      defaultBaseRefName: metadata.defaultBranch,
      currentLocalFullRef: branchValue.branches.first(where: { $0.isCurrent })?.fullRefName)
  }

  private func createPresentation(
    _ authority: GitHubWorkflowCoordinator.WorkflowAuthority,
    metadata: GitHubRepositoryMetadata, choices: GitHubCreateBranchChoices,
    remoteNames: [String], suggestion: GitHubCreateSuggestedDescription? = nil
  ) -> GitHubCreatePullRequestFormPresentation {
    GitHubCreatePullRequestFormPresentation(
      repositoryTitle: metadata.repositoryID.nameWithOwner,
      headTitle: Self.createHeadTitle(authority.localFullRef),
      defaultBaseRefName: metadata.defaultBranch,
      initialTitle: suggestion?.title ?? "",
      initialBody: suggestion?.body ?? "",
      remoteNames: remoteNames,
      consequenceTitle: remoteNames.isEmpty ? "Create PR" : "Select Remote",
      headBranches: choices.heads, baseBranches: choices.bases,
      selectedHeadFullRef: choices.selectedHeadFullRef,
      selectedBaseFullRef: choices.selectedBaseFullRef)
  }

  func resolveCreateSubmission(
    _ invocation: GitHubWorkflowCoordinator.WorkflowCreateSubmissionInvocation
  ) -> GitHubWorkflowCoordinator.WorkflowCreateRemoteSelection? {
    guard let session = createSessions[invocation.formID],
      session.targetID == invocation.targetID,
      session.authority == invocation.authority,
      let value = modalCoordinator.createFormValue(invocation.formID),
      session.validation.map({ sameCreateSelection($0.form, value) }) == true,
      let head = value.headBranch,
      let name = value.remoteName,
      let repositoryID = session.remoteRepositories[name]
    else { return nil }
    let trackingRef =
      head.kind == .remoteTracking && head.remoteName == name
      ? head.fullRefName : "refs/remotes/\(name)/\(head.refName)"
    let remote = GitHubCreateRemoteObservation(
      remoteName: name, repositoryID: repositoryID,
      remoteTrackingFullRef: trackingRef,
      objectID: session.choices.heads.first(where: { $0.fullRefName == trackingRef })?.objectID)
    return .init(
      remote: remote, headFullRef: "refs/heads/\(head.refName)",
      baseRefName: value.baseBranch?.refName)
  }

  func submitCreate(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    let repositoryID = invocation.authority.binding.localRepositoryID
    if !GitHubEnvironmentScope.contains(repositoryID) {
      return await GitHubEnvironmentScope.withRepository(repositoryID, backend: await self.backendProvider(repositoryID)) {
        await self.submitCreate(invocation)
      }
    }
    guard let formID = invocation.formID,
      let session = createSessions[formID],
      session.targetID == invocation.targetID,
      let form = modalCoordinator.createFormValue(formID), form.isValid,
      let validation = session.validation,
      sameCreateSelection(validation.form, form)
    else { return Self.unavailableMutation() }
    registerModalMutationOperation(invocation.operationID)
    defer { unregisterModalMutationOperation(invocation.operationID) }
    await lifecycleTestSeam.beforeModalMutationStart()
    let observer = createObserver(
      capture: validation.capture,
      repositories: session.remoteRepositories)
    let usesOwner = ownerMutation != nil && repositoryID.endpoint == .local
    let head = switch validation.authorization.publishPlan {
    case .none(let head), .push(_, let head), .publish(_, let head): head
    }
    let create = GitHubCreateService(
      executor: executor, gitRunner: gitRunner,
      operationQueue: operationQueue, operationCoordinator: operationCoordinator,
      observeLocal: { try await observer.observe(validation.capture) },
      observeHead: { [service, remote = validation.capture.selectedRemoteName] repository, fullRef in
        try await service.createHeadObservation(repository: repository, fullRef: fullRef, remote: remote)
      },
      readConsequence: { [service] in try await service.createConsequence($0) },
      refreshLocalTruth: { [weak self] _ in
        guard !usesOwner else { return }
        await self?.refreshLocal(
          invocation.authority, domains: [.branch, .status, .history],
          operationID: "github-create-\(invocation.targetID)")
      },
      refreshApplied: { [weak self] authorization in
        guard let self, !usesOwner else { return }
        if authorization.publishPlan.requiresPush {
          await self.refreshLocal(
            invocation.authority, domains: [.branch, .status, .history],
            operationID: "github-create-applied-\(invocation.targetID)")
        }
        await self.workflowProvider()?
          .refreshMutationProjections(
            invocation.authority, appliedCreateHead: head)
      }, ownerMutation: ownerMutation)
    await invocation.publishOperationState()
    let result = await create.submit(
      validation.authorization, title: form.title,
      body: Data(form.body.utf8), draft: form.draft,
      metadata: GitHubCreatePullRequestMetadata(
        reviewerHandles: form.reviewerHandles, assigneeLogins: form.assigneeLogins,
        labelNames: form.labelNames),
      operationID: invocation.operationID)
    if usesOwner {
      let appliedHead = result.outcome == .applied ? head : nil
      await finishOwnerMutation(
        invocation, outcome: result.outcome, refreshCheckout: result.pushSucceeded,
        appliedCreateHead: appliedHead)
    }
    if result.formDisposition == .clear {
      createSessions.removeValue(forKey: formID)
    } else if let ownerMutation, repositoryID.endpoint == .local,
      await ownerMutation.hasPending(invocation.authority.binding.repositoryID, checkout: repositoryID)
    {
      createSessions[formID]?.ownerRetry = true
    } else {
      createSessions[formID]?.ownerRetry = false
      invalidateCreateValidation(formID: formID)
    }
    let mapped = mapCreateResult(result)
    return createSessions[formID]?.ownerRetry == true ? Self.ownerReceiptPending(mapped) : mapped
  }

  private func createCapture(
    authority: GitHubWorkflowCoordinator.WorkflowAuthority,
    form: GitHubCreatePullRequestFormValue,
    repositories: [String: GitHubRepositoryID]
  ) -> GitHubCreateLocalCapture? {
    guard let head = form.headBranch, let base = form.baseBranch,
      base.repositoryID == authority.binding.repositoryID,
      let remoteName = form.remoteName,
      let headRepositoryID = repositories[remoteName]
    else { return nil }
    return GitHubCreateLocalCapture(
      repositoryID: authority.binding.localRepositoryID,
      contextGeneration: authority.binding.contextGeneration,
      baseRepositoryID: authority.binding.repositoryID,
      baseRefName: base.refName, headRepositoryID: headRepositoryID,
      headFullRef: "refs/heads/\(head.refName)",
      existingPullRequest: false,
      selectedRemoteName: remoteName,
      sourceFullRef: head.fullRefName, sourceKind: head.kind)
  }

  private func createObserver(
    capture: GitHubCreateLocalCapture,
    repositories: [String: GitHubRepositoryID]
  ) -> GitHubCreateLocalRepositoryObserver {
    GitHubCreateLocalRepositoryObserver(commandRunner: gitRunner) { [weak self, service] name in
      guard let expected = repositories[name] else { return nil }
      if GitHubEnvironmentScope.current?.remoteBackend?.forwardedGitHub != nil {
        return try await service.forwardedHead(
          fullRef: capture.headFullRef, remote: name, expected: expected).repositoryID
      }
      let current = try await self?.remoteRepositoryID(name: name, root: capture.repositoryID.root)
      return current == expected ? current : nil
    }
  }

  private func createBranchValue(
    _ authority: GitHubWorkflowCoordinator.WorkflowAuthority
  ) -> GitBranchPaletteValue? {
    guard let workspaceTabID = authority.workspaceTabID,
      let value = focusedRepoStore.model(for: workspaceTabID)?.branchPaletteValue,
      value.repositoryID == authority.binding.localRepositoryID,
      value.contextGeneration == authority.binding.contextGeneration,
      value.acceptedBranchValueAt != nil
    else { return nil }
    return value
  }

  private func createValidation(
    formID: String, targetID: String,
    authority: GitHubWorkflowCoordinator.WorkflowAuthority,
    form: GitHubCreatePullRequestFormValue
  ) async -> GitHubCreatePullRequestFormValidation {
    if !GitHubEnvironmentScope.contains(authority.binding.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(
        authority.binding.localRepositoryID,
        backend: await self.backendProvider(authority.binding.localRepositoryID), leasePurpose: .read
      ) {
        await self.createValidation(formID: formID, targetID: targetID, authority: authority, form: form)
      }
    }
    guard var session = createSessions[formID], session.targetID == targetID,
      session.authority == authority
    else { return .init(consequenceTitle: "Create PR", selectionIsValid: false) }
    guard let head = form.headBranch, let base = form.baseBranch,
      session.choices.heads.contains(head), session.choices.bases.contains(base)
    else {
      return .init(
        consequenceTitle: "Create PR", selectionIsValid: false,
        feedback: "Select a valid Head and Base branch.",
        feedbackKind: .warning)
    }
    if let cached = session.validation,
      sameCreateSelection(cached.form, form)
    {
      session.validation = CreateValidation(
        form: form, capture: cached.capture, authorization: cached.authorization)
      createSessions[formID] = session
      return .init(
        consequenceTitle: createTitle(cached.authorization),
        selectionIsValid: true)
    }
    session.validation = nil
    createSessions[formID] = session
    let comparison = await GitHubCreateBranchComparisonService(runner: gitRunner).compare(
      repositoryID: authority.binding.localRepositoryID, base: base, head: head)
    switch comparison {
    case .noCommitsAhead:
      return .init(
        consequenceTitle: "Create PR", selectionIsValid: false,
        feedback: "\(head.displayName) has no commits ahead of \(base.displayName).",
        feedbackKind: .warning)
    case .staleSelection:
      return .init(
        consequenceTitle: "Create PR", selectionIsValid: false,
        feedback: "The selected branch changed. Reopen the modal and try again.",
        feedbackKind: .warning)
    case .failed:
      return .init(
        consequenceTitle: "Create PR", selectionIsValid: false,
        feedback: "The selected branches could not be compared.")
    case .valid:
      break
    }
    guard
      let capture = createCapture(
        authority: authority, form: form,
        repositories: session.remoteRepositories)
    else {
      return .init(
        consequenceTitle: session.remoteRepositories.isEmpty
          ? "Create PR" : "Select Remote",
        selectionIsValid: false,
        feedback: session.remoteRepositories.isEmpty
          ? "No GitHub remote is available for the selected Head branch." : nil)
    }
    do {
      let observer = createObserver(
        capture: capture, repositories: session.remoteRepositories)
      let input = try await observer.observe(capture)
      let liveHead = try await service.createHeadObservation(
        repository: input.headRepositoryID, fullRef: input.headFullRef, remote: capture.selectedRemoteName)
      let create = GitHubCreateService(
        executor: executor, gitRunner: gitRunner,
        operationQueue: operationQueue, operationCoordinator: operationCoordinator,
        observeLocal: { input }, observeHead: { _, _ in liveHead },
        refreshLocalTruth: { _ in }, refreshApplied: { _ in })
      let authorization: GitHubCreateAuthorization
      switch create.authorize(input, liveHead: liveHead) {
      case .authorized(let authorized): authorization = authorized
      case .unavailable(let reason):
        return .init(
          consequenceTitle: "Create PR", selectionIsValid: false,
          feedback: Self.createUnavailableMessage(reason))
      }
      if authorization.publishPlan.requiresPush, let remote = capture.selectedRemoteName,
        try await !GitHubCreateRemoteResolver(runner: gitRunner).pushes(
          to: capture.headRepositoryID, remote: remote, localRepositoryID: capture.repositoryID,
          service: service)
      {
        return .init(
          consequenceTitle: "Create PR", selectionIsValid: false,
          feedback:
            "\(remote) does not push to \(capture.headRepositoryID.nameWithOwner). Push the branch there first.",
          feedbackKind: .warning)
      }
      guard var session = createSessions[formID], session.targetID == targetID,
        session.authority == authority,
        modalCoordinator.activeCreateFormValue(formID).map({
          sameCreateSelection($0, form)
        }) == true
      else { return .init(consequenceTitle: "Create PR", selectionIsValid: false) }
      session.validation = CreateValidation(
        form: form, capture: capture, authorization: authorization)
      createSessions[formID] = session
      return .init(
        consequenceTitle: createTitle(authorization), selectionIsValid: true)
    } catch {
      return .init(
        consequenceTitle: "Create PR", selectionIsValid: false,
        feedback: "The selected Head branch could not be validated with GitHub.")
    }
  }

  static func createUnavailableMessage(_ reason: GitHubCreateUnavailableReason) -> String {
    switch reason {
    case .detachedHead: "HEAD is detached. Switch to a branch first."
    case .existingPullRequest: "This branch already has an open pull request."
    case .unsupportedHeadOwner:
      "ibùdó cannot create a pull request from this fork. Create it on GitHub."
    case .headIdentityMismatch: "The branch and its remote do not match. Check the branch's upstream."
    case .behindUpstream: "The branch is behind its upstream. Pull first."
    case .invalidUpstream: "The branch's upstream could not be read. Fetch and try again."
    case .remoteSelectionRequired: "Select the remote to push this branch to."
    case .liveTrackingMismatch: "The branch was changed or deleted on GitHub. Fetch and prune, then try again."
    }
  }

  private func sameCreateSelection(
    _ lhs: GitHubCreatePullRequestFormValue,
    _ rhs: GitHubCreatePullRequestFormValue
  ) -> Bool {
    lhs.headBranch == rhs.headBranch
      && lhs.baseBranch == rhs.baseBranch
      && lhs.remoteName == rhs.remoteName
  }

  private func createTitle(_ authorization: GitHubCreateAuthorization) -> String {
    switch authorization.publishPlan {
    case .none: "Create PR"
    case .push: "Push & Create PR"
    case .publish: "Publish & Create PR"
    }
  }

  private func remoteRepositoryID(
    name: String, root: String
  ) async throws -> GitHubRepositoryID? {
    guard
      let url = await gitOutput(
        ["remote", "get-url", "--", name], root: root)
    else { return nil }
    return try await service.pushDestination(GitHubPublishedHeadResolver.repositoryID(url))
  }

  private static func createHeadTitle(_ fullRef: String?) -> String {
    fullRef.map { String($0.dropFirst("refs/heads/".count)) } ?? "detached"
  }

  private func mapCreateResult(
    _ result: GitHubCreateExecutionResult
  ) -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    Self.createDispatchResult(
      outcome: result.outcome, failure: result.failure,
      pushSucceeded: result.pushSucceeded,
      terminationBlocked: result.terminationBlocked,
      formDisposition: result.formDisposition)
  }

  static func createDispatchResult(
    outcome: GitHubMutationOutcome?, failure: GitHubCreateExecutionFailure?,
    pushSucceeded: Bool = false,
    terminationBlocked: Bool = false,
    formDisposition: GitHubCreateFormDisposition
  ) -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    if failure == .ownerUpgradeRequired { return ownerUpgradeRequired() }
    if failure == .ownerOperationExcluded { return mutationExcluded() }
    if failure == .stateUnreadable {
      return .init(
        dispatchResult: .unavailable(ActionUnavailable(
          reason: "The latest state could not be read, so the pull request was not created. Try again.",
          diagnosticCode: "github_unreadable")),
        outcome: .notApplied, diagnosticCode: "github_unreadable")
    }
    let classified = outcome ?? (terminationBlocked ? .unresolved : .notApplied)
    if failure == nil, !terminationBlocked, classified == .applied,
      formDisposition == .clear
    {
      return .init(dispatchResult: .succeeded, outcome: classified)
    }
    if case .ownerRefused(let reason) = failure, classified == .notApplied {
      return .refused(
        pushSucceeded
          ? "The branch was pushed, but GitHub refused the pull request"
          : "GitHub refused the pull request",
        reason: reason, diagnosticCode: "github_create_rejected")
    }
    if case .rejected(let message) = failure, classified == .notApplied {
      let reason = pushSucceeded ? "The branch was pushed. \(message)" : message
      return .init(
        dispatchResult: .unavailable(
          ActionUnavailable(
            reason: reason, diagnosticCode: "github_create_rejected")),
        outcome: classified, diagnosticCode: "github_create_rejected")
    }
    if case .ownerMetadataIncomplete(let message) = failure, classified == .applied {
      return .init(
        dispatchResult: .unavailable(ActionUnavailable(
          reason: message.flatMap { $0.isEmpty ? nil : $0 }
            ?? "The pull request was created, but GitHub did not apply all metadata.",
          diagnosticCode: "github_create_metadata_incomplete")),
        outcome: classified, diagnosticCode: "github_create_metadata_incomplete")
    }
    if case .metadataUpdateFailed = failure, classified == .applied {
      return .init(
        dispatchResult: .unavailable(
          ActionUnavailable(
            reason:
              "The pull request was created, but some of its details could not be confirmed. Check it on GitHub.",
            diagnosticCode: "github_create_metadata_incomplete")),
        outcome: classified, diagnosticCode: "github_create_metadata_incomplete")
    }
    let code =
      classified == .unresolved
      ? "github_create_unresolved"
      : pushSucceeded ? "github_create_pushed_not_created" : "github_create_not_applied"
    let reason: String
    if classified == .unresolved {
      reason =
        pushSucceeded
        ? "The branch was pushed, but pull request creation is unresolved."
        : "Pull request creation is unresolved."
    } else {
      reason =
        pushSucceeded
        ? "The branch was pushed, but the pull request was not created."
        : "The pull request was not created."
    }
    return .init(
      dispatchResult: .unavailable(
        ActionUnavailable(
          reason: reason, diagnosticCode: code)),
      outcome: classified, diagnosticCode: code)
  }

  private func invalidateCreateValidation(formID: String) {
    guard var session = createSessions[formID] else { return }
    session.validation = nil
    createSessions[formID] = session
    modalCoordinator.invalidateCreateValidation(formID: formID)
  }

  private func gitOutput(_ arguments: [String], root: String) async -> String? {
    let result = await gitRunner.run(
      GitCommandRequest(
        repoRoot: root, repositoryID: GitHubEnvironmentScope.current?.repositoryID, arguments: arguments, timeout: 5,
        requestID: GitRequestID(UUID().uuidString)))
    guard result.didStart, result.exitCode == 0, !result.timedOut,
      !result.cancelled, !result.stdoutTruncated,
      let output = String(data: result.stdout, encoding: .utf8)
    else { return nil }
    return output.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
