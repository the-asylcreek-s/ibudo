import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices

extension GitHubProductionWorkflowCoordinator {
  func openCreate(
    _ invocation: GitHubWorkflowCoordinator.WorkflowPresentationInvocation
  ) -> GitActionResult {
    guard let context = invocation.context,
      let metadata = invocation.authority.metadata,
      invocation.authority.localFullRef != nil
    else { return Self.unavailable() }
    let formID = UUID().uuidString
    let origin = origin(for: context)
    let options = invocation.authority.createPresentationOptions
    let remotes = createPresentationRemotes(options)
    let remoteNames: [String]
    let selectedRemoteName: String?
    if case .requiresPublishedHeadSelection = invocation.authority.createCapability {
      let availableRemoteNames = remotes.keys.sorted()
      if availableRemoteNames.count == 1 {
        remoteNames = []
        selectedRemoteName = availableRemoteNames[0]
      } else {
        remoteNames = availableRemoteNames
        selectedRemoteName = nil
      }
    } else {
      remoteNames = []
      selectedRemoteName = nil
    }
    schedule { [weak self] in
      guard let self else { return }
      guard !Task.isCancelled, self.contextIsCurrent(context) else { return }
      self.createSessions[formID] = CreateSession(
        targetID: invocation.targetID, authority: invocation.authority,
        options: options, remotes: remotes, validation: nil)
      _ = await self.modalCoordinator.presentCreate(
        GitHubCreateModalRequest(
          targetID: invocation.targetID, formID: formID, context: context,
          presentation: GitHubCreatePullRequestFormPresentation(
            repositoryTitle: metadata.repositoryID.nameWithOwner,
            headTitle: self.createHeadTitle(invocation.authority),
            defaultBaseRefName: metadata.defaultBranch,
            remoteNames: remoteNames, selectedRemoteName: selectedRemoteName,
            consequenceTitle: selectedRemoteName == nil
              ? (remoteNames.isEmpty ? "Create PR" : "Select Remote")
              : "Publish & Create PR"),
          didPresent: { [weak self] in
            self?.schedule { [weak self] in
              await self?.refreshCreatePresentation(
                formID: formID, targetID: invocation.targetID,
                authority: invocation.authority, context: context)
            }
          },
          revalidate: { [weak self] form in
            guard let self else {
              return GitHubCreatePullRequestFormValidation(
                consequenceTitle: "Create PR", canSubmit: false)
            }
            return await self.createValidation(
              formID: formID, targetID: invocation.targetID,
              authority: invocation.authority, form: form)
          }),
        origin: origin)
      if self.modalCoordinator.createFormValue(formID) == nil {
        self.createSessions.removeValue(forKey: formID)
      }
    }
    return .succeeded
  }

  func resolveCreateSubmission(
    _ invocation: GitHubWorkflowCoordinator.WorkflowCreateSubmissionInvocation
  ) -> GitHubWorkflowCoordinator.WorkflowCreateRemoteSelection? {
    guard let session = createSessions[invocation.formID],
      session.targetID == invocation.targetID,
      session.authority == invocation.authority,
      let value = modalCoordinator.createFormValue(invocation.formID),
      session.validation?.form == value,
      let name = value.remoteName,
      let remote = session.remotes[name],
      let headFullRef = invocation.authority.localFullRef
    else { return nil }
    return .init(remote: remote, headFullRef: headFullRef)
  }

  func submitCreate(
    _ invocation: GitHubWorkflowCoordinator.WorkflowMutationInvocation
  ) async -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    guard let formID = invocation.formID,
      let session = createSessions[formID],
      session.targetID == invocation.targetID,
      let form = modalCoordinator.createFormValue(formID), form.isValid,
      let validation = session.validation,
      validation.form == form
    else { return Self.unavailableMutation() }
    registerModalMutationOperation(invocation.operationID)
    defer { unregisterModalMutationOperation(invocation.operationID) }
    await lifecycleTestSeam.beforeModalMutationStart()
    let observer = createObserver(
      root: validation.capture.repositoryID.root, remotes: session.remotes)
    let create = GitHubCreateService(
      commandRunner: commandRunner, gitRunner: gitRunner,
      operationQueue: operationQueue, operationCoordinator: operationCoordinator,
      observeLocal: { try await observer.observe(validation.capture) },
      observeHead: { [service] in
        try await service.createHeadObservation(repository: $0, fullRef: $1)
      },
      readConsequence: { [service] in try await service.createConsequence($0) },
      refreshLocalTruth: { [weak self] _ in
        await self?.refreshLocal(
          invocation.authority, domains: [.branch, .status, .history],
          operationID: "github-create-\(invocation.targetID)")
      },
      refreshApplied: { [weak self] authorization in
        guard let self else { return }
        if authorization.publishPlan.requiresPush {
          await self.refreshLocal(
            invocation.authority, domains: [.branch, .status, .history],
            operationID: "github-create-applied-\(invocation.targetID)")
        }
        let head = switch authorization.publishPlan {
        case .none(let head), .push(_, let head), .publish(_, let head): head
        }
        await self.runtimeProvider()?.gitHubWorkflowCoordinator
          .refreshMutationProjections(
            invocation.authority, appliedCreateHead: head)
      })
    await invocation.publishOperationState()
    let result = await create.submit(
      validation.authorization, title: form.title,
      body: Data(form.body.utf8), draft: form.draft,
      operationID: invocation.operationID)
    if result.formDisposition == .clear {
      createSessions.removeValue(forKey: formID)
    } else {
      invalidateCreateValidation(formID: formID)
    }
    return mapCreateResult(result)
  }

  private func createCapture(
    authority: GitHubWorkflowCoordinator.WorkflowAuthority,
    form: GitHubCreatePullRequestFormValue,
    remotes: [String: GitHubCreateRemoteObservation]
  ) -> GitHubCreateLocalCapture? {
    guard let localFullRef = authority.localFullRef else { return nil }
    let selected = form.remoteName.flatMap { remotes[$0] }
    let headRepositoryID =
      authority.currentQuery?.head.repositoryID
      ?? selected?.repositoryID
    guard let headRepositoryID else { return nil }
    return GitHubCreateLocalCapture(
      repositoryID: authority.binding.localRepositoryID,
      contextGeneration: authority.binding.contextGeneration,
      baseRepositoryID: authority.binding.repositoryID,
      baseRefName: form.baseRefName, headRepositoryID: headRepositoryID,
      headFullRef: authority.currentQuery?.head.fullRef ?? localFullRef,
      existingPullRequest: false,
      selectedRemoteName: selected?.remoteName)
  }

  private func createObserver(
    root: String, remotes: [String: GitHubCreateRemoteObservation]
  ) -> GitHubCreateLocalRepositoryObserver {
    GitHubCreateLocalRepositoryObserver(commandRunner: gitRunner) { [weak self] name in
      if let known = remotes[name] { return known.repositoryID }
      return try await self?.remoteRepositoryID(name: name, root: root)
    }
  }

  private func createPresentationRemotes(
    _ options: [String: GitHubWorkflowCoordinator.CreatePresentationOption]
  ) -> [String: GitHubCreateRemoteObservation] {
    options.reduce(into: [:]) { result, element in
      let option = element.value
      if let remote = option.input.selectedRemote {
        result[element.key] = remote
      } else if let upstream = option.input.upstream {
        result[element.key] = GitHubCreateRemoteObservation(
          remoteName: upstream.remoteName, repositoryID: upstream.repositoryID,
          remoteTrackingFullRef: upstream.remoteTrackingFullRef,
          objectID: upstream.objectID)
      }
    }
  }

  private func refreshCreatePresentationOptions(
    _ authority: GitHubWorkflowCoordinator.WorkflowAuthority
  ) async -> [String: GitHubWorkflowCoordinator.CreatePresentationOption] {
    let capturedOptions = authority.createPresentationOptions
    let remotes = createPresentationRemotes(capturedOptions)
    let observer = createObserver(
      root: authority.binding.localRepositoryID.root, remotes: remotes)
    var refreshed: [String: GitHubWorkflowCoordinator.CreatePresentationOption] = [:]
    for remoteName in capturedOptions.keys.sorted() {
      guard let captured = capturedOptions[remoteName] else { continue }
      let capture = GitHubCreateLocalCapture(
        repositoryID: authority.binding.localRepositoryID,
        contextGeneration: authority.binding.contextGeneration,
        baseRepositoryID: authority.binding.repositoryID,
        baseRefName: captured.input.baseRefName,
        headRepositoryID: captured.input.headRepositoryID,
        headFullRef: captured.input.headFullRef,
        existingPullRequest: false,
        selectedRemoteName: remoteName)
      guard let input = try? await observer.observe(capture),
        input.localFullRef == authority.localFullRef,
        input.localHeadObjectID == authority.localHeadObjectID,
        input.baseRepositoryID == authority.binding.repositoryID,
        input.headRepositoryID == captured.input.headRepositoryID,
        input.headFullRef == captured.input.headFullRef,
        let liveHead = try? await service.createHeadObservation(
          repository: input.headRepositoryID, fullRef: input.headFullRef),
        case .authorized = GitHubCreatePolicy.authorize(input, liveHead: liveHead)
      else { continue }
      refreshed[remoteName] = .init(input: input, liveHead: liveHead)
    }
    return refreshed
  }

  private func refreshCreatePresentation(
    formID: String, targetID: String,
    authority: GitHubWorkflowCoordinator.WorkflowAuthority,
    context: ActionContextSnapshot
  ) async {
    let options = await refreshCreatePresentationOptions(authority)
    guard !Task.isCancelled, contextIsCurrent(context),
      var session = createSessions[formID], session.targetID == targetID,
      session.authority == authority
    else { return }
    session.options = options
    session.remotes = createPresentationRemotes(options)
    session.validation = nil
    createSessions[formID] = session
    modalCoordinator.revalidateCreate(formID: formID)
  }

  private func remoteRepositoryID(name: String, root: String) async throws
    -> GitHubRepositoryID?
  {
    guard let url = await gitOutput(["remote", "get-url", name], root: root) else { return nil }
    return try GitHubPublishedHeadResolver.repositoryID(url)
  }

  private func createValidation(
    formID: String, targetID: String,
    authority: GitHubWorkflowCoordinator.WorkflowAuthority,
    form: GitHubCreatePullRequestFormValue
  ) async -> GitHubCreatePullRequestFormValidation {
    guard var session = createSessions[formID], session.targetID == targetID,
      session.authority == authority
    else { return .init(consequenceTitle: "Create PR", canSubmit: false) }
    session.validation = nil
    createSessions[formID] = session
    guard
      let capture = createCapture(
        authority: authority, form: form, remotes: session.remotes)
    else {
      return .init(
        consequenceTitle: session.remotes.isEmpty ? "Create PR" : "Select Remote",
        canSubmit: false)
    }
    do {
      let option: GitHubWorkflowCoordinator.CreatePresentationOption?
      if let remoteName = form.remoteName {
        option = session.options[remoteName]
      } else if let remoteName = authority.publishedUpstream?.remoteName {
        option = session.options[remoteName]
      } else {
        option = nil
      }
      guard let option else {
        return .init(consequenceTitle: "Create PR", canSubmit: false)
      }
      let captured = option.input
      let input = try GitHubCreatePolicyInput(
        localRepositoryID: captured.localRepositoryID,
        contextGeneration: captured.contextGeneration,
        localFullRef: captured.localFullRef,
        localHeadObjectID: captured.localHeadObjectID,
        baseRepositoryID: captured.baseRepositoryID,
        baseRefName: form.baseRefName,
        headRepositoryID: captured.headRepositoryID,
        headFullRef: captured.headFullRef,
        existingPullRequest: captured.existingPullRequest,
        upstream: captured.upstream,
        selectedRemote: captured.selectedRemote)
      let create = GitHubCreateService(
        commandRunner: commandRunner, gitRunner: gitRunner,
        operationQueue: operationQueue, operationCoordinator: operationCoordinator,
        observeLocal: { input }, observeHead: { _, _ in option.liveHead },
        refreshLocalTruth: { _ in }, refreshApplied: { _ in })
      guard
        case .authorized(let authorization) = create.authorize(
          input, liveHead: option.liveHead)
      else { return .init(consequenceTitle: "Create PR", canSubmit: false) }
      guard var session = createSessions[formID], session.targetID == targetID,
        session.authority == authority,
        modalCoordinator.activeCreateFormValue(formID) == form
      else { return .init(consequenceTitle: "Create PR", canSubmit: false) }
      session.validation = CreateValidation(
        form: form, capture: capture, authorization: authorization)
      createSessions[formID] = session
      let title =
        switch authorization.publishPlan {
        case .none: "Create PR"
        case .push: "Push & Create PR"
        case .publish: "Publish & Create PR"
        }
      return .init(consequenceTitle: title, canSubmit: form.isValid)
    } catch {
      return .init(consequenceTitle: "Create PR", canSubmit: false)
    }
  }

  private func createHeadTitle(
    _ authority: GitHubWorkflowCoordinator.WorkflowAuthority
  ) -> String {
    authority.localFullRef.map {
      String($0.dropFirst("refs/heads/".count))
    } ?? "detached"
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
    let classified = outcome ?? (terminationBlocked ? .unresolved : .notApplied)
    if failure == nil, !terminationBlocked, classified == .applied,
      formDisposition == .clear
    {
      return .init(dispatchResult: .succeeded, outcome: classified)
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

  private func createUnavailable(
    _ code: String, outcome: GitHubMutationOutcome = .notApplied
  ) -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    .init(
      dispatchResult: .unavailable(
        ActionUnavailable(
          reason: "The pull request was not created.", diagnosticCode: code)),
      outcome: outcome, diagnosticCode: code)
  }

  private func gitOutput(_ arguments: [String], root: String) async -> String? {
    let result = await gitRunner.run(
      GitCommandRequest(
        repoRoot: root, arguments: arguments, timeout: 5,
        requestID: GitRequestID(UUID().uuidString)))
    guard result.didStart, result.exitCode == 0, !result.timedOut,
      !result.cancelled, !result.stdoutTruncated,
      let output = String(data: result.stdout, encoding: .utf8)
    else { return nil }
    return output.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
