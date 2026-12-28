import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices

@MainActor
final class GitHubProductionWorkflowCoordinator: GitHubWorkflowExecuting {
  @TaskLocal static var currentModalSubmissionID: UUID?

  typealias RuntimeProvider = @MainActor () -> IbudoRuntime?

  struct LifecycleTestSeam {
    let beforeModalMutationStart: @MainActor @Sendable () async -> Void
    let beforeMergePresentation: @MainActor @Sendable () async -> Void

    init(
      beforeModalMutationStart: @escaping @MainActor @Sendable () async -> Void = {},
      beforeMergePresentation: @escaping @MainActor @Sendable () async -> Void = {}
    ) {
      self.beforeModalMutationStart = beforeModalMutationStart
      self.beforeMergePresentation = beforeMergePresentation
    }
  }

  let backendProvider: GitHubBackendProvider
  let ownerMutation: GitHubOwnerMutationWorkflow?
  let executor: any GitHubHTTPExecuting
  let gitRunner: any GitCommandRunning
  let operationQueue: GitOperationQueue
  let operationCoordinator: GitHubOperationCoordinator
  let runCleanup: GitHubPullRequestMutationService.RunCleanup
  let focusedRepoStore: GitFocusedRepoRuntimeStore
  let workflowProvider: @MainActor () -> GitHubWorkflowCoordinator?
  let dispatchModal: @MainActor (
    ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation
  ) async throws -> ActionDispatchResult
  let ownsContext: @MainActor (ActionContextSnapshot) -> Bool
  private(set) var discarded = false
  let service: GitHubService
  lazy var modalCoordinator = GitHubModalCoordinator(
    dispatch: { [weak self] request, context, confirmation in
      guard let self, contextIsCurrent(context) else {
        return .unavailable(GitHubActionHandlers.unavailableRuntime())
      }
      do {
        let result = try await dispatchModal(request, context, confirmation)
        // Losing the other Mac cancels this task, and a cancelled task reports nothing.
        if discarded { Task { GestureFailurePresenter.reportAfterReturn(result) } }
        return result
      } catch {
        return .unavailable(
          ActionUnavailable(
            reason: "The GitHub action could not be dispatched.",
            diagnosticCode: "github_dispatch_failed"))
      }
    },
    isValid: { [weak self] _, context in self?.contextIsCurrent(context) == true },
    scheduleSubmission: { [weak self] submission in
      self?.scheduleModalSubmission(submission)
    })

  var createSessions: [String: CreateSession] = [:]
  /// How long the create sheet waits for the branch list before it reports a load failure.
  var createBranchWait = Duration.seconds(5)
  var checkoutServices: [String: GitHubCheckoutPullRequestService] = [:]
  var closeSessions: [String: CloseSession] = [:]
  var mergeSessions: [String: MergeSession] = [:]
  var presentationTasks: [UUID: Task<Void, Never>] = [:]
  var modalSubmissionTasks: [UUID: Task<Void, Never>] = [:]
  var modalSubmissionOperationIDs: [UUID: String] = [:]
  var modalMutationOperationIDs: Set<String> = []
  var retainedModalMutationOperationIDs: Set<String> = []
  var activeCheckoutTasks: [UUID: Task<GitHubCheckoutResult, Never>] = [:]
  var activeCheckoutRepositories: [UUID: GitRepositoryID] = [:]
  var checkoutModalSubmissionIDs: Set<UUID> = []
  let lifecycleTestSeam: LifecycleTestSeam

  struct CreateSession {
    let targetID: String
    let authority: GitHubWorkflowCoordinator.WorkflowAuthority
    var choices: GitHubCreateBranchChoices
    var remoteRepositories: [String: GitHubRepositoryID]
    var validation: CreateValidation?
    var ownerRetry = false
  }

  struct CreateValidation {
    let form: GitHubCreatePullRequestFormValue
    let capture: GitHubCreateLocalCapture
    let authorization: GitHubCreateAuthorization
  }

  struct CloseSession {
    let service: GitHubPullRequestMutationService
    let binding: GitHubCloseConfirmationBinding
  }

  struct MergeSession {
    let service: GitHubPullRequestMutationService
    let presentation: GitHubPullRequestPresentationIdentity
    let authority: GitHubPullRequestMergeAuthority
    let cleanup: MergeCleanupContext
    let summary: GitHubPullRequestSummary
    let checks: GitHubCheckSummary
    var ownerRetry: (authority: GitHubWorkflowCoordinator.WorkflowAuthority, binding: GitHubMergeConfirmationBinding)?
  }

  struct MergeCleanupContext {
    let localRepositoryID: GitRepositoryID
    let bindingLocalHead: GitHubLocalRefIdentity?
    let pullRequestLocalHead: GitHubLocalRefIdentity?
    let pullRequestLocalHeadIsCurrent: Bool
    let switchTargets: [String: GitHubLocalRefIdentity]
    let switchRemotes: [String: GitHubMergeSwitchRemote]
    let remoteHead: GitHubHeadRefIdentity?
    /// Set only when another worktree has the branch checked out.
    let headWorktreeName: String?
    let baseWorktreeName: String?

    init(
      localRepositoryID: GitRepositoryID,
      bindingLocalHead: GitHubLocalRefIdentity?,
      pullRequestLocalHead: GitHubLocalRefIdentity?,
      pullRequestLocalHeadIsCurrent: Bool,
      switchTargets: [String: GitHubLocalRefIdentity],
      switchRemotes: [String: GitHubMergeSwitchRemote] = [:],
      remoteHead: GitHubHeadRefIdentity?,
      headWorktreeName: String? = nil,
      baseWorktreeName: String? = nil
    ) {
      self.localRepositoryID = localRepositoryID
      self.bindingLocalHead = bindingLocalHead
      self.pullRequestLocalHead = pullRequestLocalHead
      self.pullRequestLocalHeadIsCurrent = pullRequestLocalHeadIsCurrent
      self.switchTargets = switchTargets
      self.switchRemotes = switchRemotes
      self.remoteHead = remoteHead
      self.headWorktreeName = headWorktreeName
      self.baseWorktreeName = baseWorktreeName
    }
  }

  init(
    executor: any GitHubHTTPExecuting,
    gitRunner: any GitCommandRunning,
    operationQueue: GitOperationQueue,
    operationCoordinator: GitHubOperationCoordinator,
    runCleanup: @escaping GitHubPullRequestMutationService.RunCleanup,
    focusedRepoStore: GitFocusedRepoRuntimeStore,
    lifecycleTestSeam: LifecycleTestSeam = LifecycleTestSeam(),
    ownerMutation: GitHubOwnerMutationWorkflow? = nil,
    backendProvider: @escaping GitHubBackendProvider = { _ in nil },
    workflowProvider: (@MainActor () -> GitHubWorkflowCoordinator?)? = nil,
    dispatchModal: (@MainActor (
      ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation
    ) async throws -> ActionDispatchResult)? = nil,
    ownsContext: @escaping @MainActor (ActionContextSnapshot) -> Bool = { _ in true },
    runtimeProvider: @escaping RuntimeProvider = { nil }
  ) {
    self.backendProvider = backendProvider
    self.ownerMutation = ownerMutation
    self.executor = executor
    self.gitRunner = gitRunner
    self.operationQueue = operationQueue
    self.operationCoordinator = operationCoordinator
    self.runCleanup = runCleanup
    self.focusedRepoStore = focusedRepoStore
    self.lifecycleTestSeam = lifecycleTestSeam
    self.workflowProvider = workflowProvider ?? { runtimeProvider()?.gitHubWorkflowCoordinator }
    self.dispatchModal = dispatchModal ?? { request, context, confirmation in
      guard let runtime = runtimeProvider() else {
        return .unavailable(GitHubActionHandlers.unavailableRuntime())
      }
      return try await runtime.actionDispatcher.dispatchAsync(
        request, context: context, confirmation: confirmation)
    }
    self.ownsContext = ownsContext
    service = GitHubService(executor: executor, gitRunner: gitRunner)
  }

  func ownerRetryAuthority(
    formID: String, targetID: String
  ) -> GitHubWorkflowCoordinator.WorkflowAuthority? {
    if let session = createSessions[formID], session.ownerRetry, session.targetID == targetID {
      return session.authority
    }
    if let retry = mergeSessions[formID]?.ownerRetry,
      retry.binding.presentation.acceptedTargetID == targetID
    {
      return retry.authority
    }
    return nil
  }

  func invalidateCreateSubmission(_ formID: String) {
    createSessions.removeValue(forKey: formID)
    modalCoordinator.invalidateCreate(formID: formID)
  }

  func cancelActiveMutations() {
    cancelActiveCheckoutExecutions()
    modalSubmissionTasks.values.forEach { $0.cancel() }
    modalSubmissionTasks.removeAll()
    modalSubmissionOperationIDs.removeAll()
    checkoutModalSubmissionIDs.removeAll()
    activeCheckoutTasks.removeAll()
  }

  func contextIsCurrent(_ context: ActionContextSnapshot) -> Bool {
    guard !discarded, ownsContext(context), let tabID = context.workspaceTab?.id,
      let live = focusedRepoStore.model(for: tabID)?.state.resolvedContext,
      let repo = context.repo
    else { return false }
    return live.repositoryID.root == GitRepositoryPath.lexicalRoot(repo.root)
      && live.contextGeneration == repo.contextGeneration
  }

  func refreshLocal(
    _ authority: GitHubWorkflowCoordinator.WorkflowAuthority,
    domains: Set<GitOperationRefreshDomain>, operationID: String,
    executionBundle: GitRepositoryServiceBundle? = nil,
    requireCurrentGeneration: Bool = false
  ) async {
    guard !discarded, let workspaceTabID = authority.workspaceTabID,
      let model = focusedRepoStore.model(for: workspaceTabID),
      let context = model.state.resolvedContext,
      context.repositoryID == authority.binding.localRepositoryID,
      !requireCurrentGeneration
        || (!Task.isCancelled && context.contextGeneration == authority.binding.contextGeneration)
    else { return }
    let operation = GitOperationID(operationID)
    let executions = focusedRepoStore.executionRuntime
    executions?.bindOperation(operation, bundle: executionBundle)
    defer { executions?.bindOperation(operation, bundle: nil) }
    let routed = GitRefreshRoutingPolicy.effect(
      for: domains, operationID: GitOperationID(operationID),
      operationFamily: .branch)
    let effect = GitRepositoryRefreshEffect(
      repositorySlices: routed.repositorySlices.union([.history]),
      invalidatedSlices: routed.invalidatedSlices,
      invalidatesActiveDiffs: routed.invalidatesActiveDiffs,
      operationIDs: routed.operationIDs,
      operationFamilies: routed.operationFamilies,
      triggers: routed.triggers, requestCount: routed.requestCount)
    let repositoryID = authority.binding.localRepositoryID
    await focusedRepoStore.beginCoordinatedMutation?(repositoryID, operation)
    if !requireCurrentGeneration
      || (!Task.isCancelled && model.state.resolvedContext?.contextGeneration == context.contextGeneration)
    {
      _ = await model.requestCoordinatedRefresh(effect: effect)
    }
    await focusedRepoStore.endCoordinatedMutation?(repositoryID, operation)
  }

  func origin(for context: ActionContextSnapshot) -> GitPanelFocusOrigin? {
    guard let window = NSApp.keyWindow, let responder = window.firstResponder,
      AppShellRouteContextProvider.actionContext(for: window) == context
    else { return nil }
    return GitPanelFocusOrigin(window: window, responder: responder, context: context)
  }

  func schedule(_ operation: @escaping @MainActor () async -> Void) {
    let id = UUID()
    presentationTasks[id] = Task { @MainActor [weak self] in
      await operation()
      self?.presentationTasks.removeValue(forKey: id)
    }
  }

  func cancelPresentationTasks() {
    presentationTasks.values.forEach { $0.cancel() }
    presentationTasks.removeAll()
  }

  func scheduleModalSubmission(
    _ submission: @escaping @MainActor @Sendable () async -> Void
  ) {
    let id = UUID()
    modalSubmissionTasks[id] = Task { @MainActor [weak self] in
      await Self.$currentModalSubmissionID.withValue(id) {
        await submission()
      }
      self?.modalSubmissionTasks.removeValue(forKey: id)
      self?.modalSubmissionOperationIDs.removeValue(forKey: id)
      self?.checkoutModalSubmissionIDs.remove(id)
    }
  }

  func registerModalMutationOperation(_ operationID: String) {
    modalMutationOperationIDs.insert(operationID)
    if let submissionID = Self.currentModalSubmissionID {
      modalSubmissionOperationIDs[submissionID] = operationID
    }
  }

  func unregisterModalMutationOperation(_ operationID: String) {
    if !retainedModalMutationOperationIDs.contains(operationID) {
      modalMutationOperationIDs.remove(operationID)
      if let ownerMutation { Task { await ownerMutation.forgetAdmission(operationID) } }
    }
  }

  func terminatePresentations() async -> Bool {
    var durableOperationIDs: Set<String> = []
    for attempt in 0..<5 {
      do {
        let submissionIDs = Set(modalSubmissionTasks.keys).subtracting(
          checkoutModalSubmissionIDs)
        let mappedOperationIDs = Set(modalSubmissionOperationIDs.values)
        for operationID in modalMutationOperationIDs {
          if await ownerMutation?.isAdmitted(operationID) == true {
            durableOperationIDs.insert(operationID)
          } else if let record = try await operationCoordinator.terminateStartedMutation(
            operationID: operationID)
          {
            durableOperationIDs.insert(record.operationID)
          } else if !modalMutationOperationIDs.contains(operationID)
            || !mappedOperationIDs.contains(operationID)
              && modalSubmissionTasks.isEmpty
          {
            durableOperationIDs.insert(operationID)
          }
        }
        let waitingForSubmission = submissionIDs.contains { submissionID in
          guard modalSubmissionTasks[submissionID] != nil else { return false }
          guard let operationID = modalSubmissionOperationIDs[submissionID] else { return true }
          return modalMutationOperationIDs.contains(operationID)
            && !durableOperationIDs.contains(operationID)
        }
        let waitingForOperation = !modalMutationOperationIDs.isSubset(
          of: durableOperationIDs)
        if !waitingForSubmission, !waitingForOperation {
          retainedModalMutationOperationIDs.subtract(durableOperationIDs)
          modalMutationOperationIDs.subtract(durableOperationIDs)
          await ownerMutation?.cancelWaits()
          completePresentationTermination()
          return true
        }
      } catch is CancellationError {
        showTerminationFailure()
        return false
      } catch {
        retainedModalMutationOperationIDs.formUnion(modalMutationOperationIDs)
      }
      if attempt < 4 {
        do {
          try await Task.sleep(for: .milliseconds(50))
        } catch {
          showTerminationFailure()
          return false
        }
      }
    }
    retainedModalMutationOperationIDs.formUnion(modalMutationOperationIDs)
    showTerminationFailure()
    return false
  }

  func discardForwardedPresentation() {
    discarded = true
    cancelActiveMutations()
    completePresentationTermination()
    if let ownerMutation { Task { await ownerMutation.cancelWaits() } }
  }

  private func completePresentationTermination() {
    cancelPresentationTasks()
    createSessions.removeAll()
    checkoutServices.removeAll()
    closeSessions.removeAll()
    mergeSessions.removeAll()
    modalCoordinator.shutdown()
  }

  private func showTerminationFailure() {
    modalCoordinator.showTerminationPersistenceFailure()
  }

  func cancelActiveCheckoutExecutions() {
    activeCheckoutTasks.values.forEach { $0.cancel() }
  }

  static func ownerReceiptPending(
    _ result: GitHubWorkflowCoordinator.WorkflowMutationResult
  ) -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    guard result.outcome == .unresolved,
      case .unavailable(let failure) = result.dispatchResult
    else { return result }
    let code = GitHubModalCoordinator.ownerReceiptPendingCode
    return .init(
      dispatchResult: .unavailable(ActionUnavailable(
        reason: failure.reason, diagnosticCode: code)),
      outcome: .unresolved, diagnosticCode: code)
  }

  static func unavailable() -> GitActionResult {
    .unavailable(GitHubActionHandlers.unavailableRuntime())
  }

  static func unavailableMutation() -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    .init(
      dispatchResult: unavailable(), outcome: .notApplied,
      diagnosticCode: "missing_github_runtime")
  }
}
