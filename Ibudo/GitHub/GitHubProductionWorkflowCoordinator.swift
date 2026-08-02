import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices

@MainActor
final class GitHubProductionWorkflowCoordinator {
  @TaskLocal static var currentModalSubmissionID: UUID?

  typealias RuntimeProvider = @MainActor () -> IbudoRuntime?

  let commandRunner: any GitHubCommandRunning
  let gitRunner: any GitCommandRunning
  let operationQueue: GitOperationQueue
  let operationCoordinator: GitHubOperationCoordinator
  let runCleanup: GitHubPullRequestMutationService.RunCleanup
  let focusedRepoStore: GitFocusedRepoRuntimeStore
  let runtimeProvider: RuntimeProvider
  let service: GitHubService
  lazy var modalCoordinator = GitHubModalCoordinator(
    dispatch: { [weak self] request, context, confirmation in
      guard let runtime = self?.runtimeProvider() else {
        return .unavailable(GitHubActionHandlers.unavailableRuntime())
      }
      do {
        return try await runtime.actionDispatcher.dispatchAsync(
          request, context: context, confirmation: confirmation)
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
  var checkoutServices: [String: GitHubCheckoutPullRequestService] = [:]
  var closeSessions: [String: CloseSession] = [:]
  var mergeSessions: [String: MergeSession] = [:]
  var presentationTasks: [UUID: Task<Void, Never>] = [:]
  var modalSubmissionTasks: [UUID: Task<Void, Never>] = [:]
  var modalSubmissionOperationIDs: [UUID: String] = [:]
  var modalMutationOperationIDs: Set<String> = []
  var retainedModalMutationOperationIDs: Set<String> = []
  var activeCheckoutTasks: [UUID: Task<GitHubCheckoutResult, Never>] = [:]
  var checkoutModalSubmissionIDs: Set<UUID> = []
  var beforeModalMutationStart: @MainActor @Sendable () async -> Void = {}
  var beforeMergePresentation: @MainActor @Sendable () async -> Void = {}

  struct CreateSession {
    let targetID: String
    let authority: GitHubWorkflowCoordinator.WorkflowAuthority
    let remotes: [String: GitHubCreateRemoteObservation]
    var validation: CreateValidation?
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
  }

  struct MergeCleanupContext {
    let localRepositoryID: GitRepositoryID
    let bindingLocalHead: GitHubLocalRefIdentity?
    let pullRequestLocalHead: GitHubLocalRefIdentity?
    let pullRequestLocalHeadIsCurrent: Bool
    let switchTargets: [String: GitHubLocalRefIdentity]
    let remoteHead: GitHubHeadRefIdentity?
  }

  init(
    commandRunner: any GitHubCommandRunning,
    gitRunner: any GitCommandRunning,
    operationQueue: GitOperationQueue,
    operationCoordinator: GitHubOperationCoordinator,
    runCleanup: @escaping GitHubPullRequestMutationService.RunCleanup,
    focusedRepoStore: GitFocusedRepoRuntimeStore,
    runtimeProvider: @escaping RuntimeProvider
  ) {
    self.commandRunner = commandRunner
    self.gitRunner = gitRunner
    self.operationQueue = operationQueue
    self.operationCoordinator = operationCoordinator
    self.runCleanup = runCleanup
    self.focusedRepoStore = focusedRepoStore
    self.runtimeProvider = runtimeProvider
    service = GitHubService(commandRunner: commandRunner)
  }

  func hooks() -> GitHubWorkflowCoordinator.WorkflowHooks {
    GitHubWorkflowCoordinator.WorkflowHooks(
      openCreate: { [weak self] in self?.openCreate($0) ?? Self.unavailable() },
      resolveCreateSubmission: { [weak self] in self?.resolveCreateSubmission($0) },
      invalidateCreateSubmission: { [weak self] formID in
        self?.createSessions.removeValue(forKey: formID)
        self?.modalCoordinator.invalidateCreate(formID: formID)
      },
      submitCreate: { [weak self] in
        guard let self else { return Self.unavailableMutation() }
        return await self.submitCreate($0)
      },
      checkoutPreflight: { [weak self] in await self?.prepareCheckout($0) },
      prepareClose: { [weak self] in await self?.prepareClose($0) },
      prepareMerge: { [weak self] in await self?.prepareMerge($0) },
      presentConfirmation: { [weak self] in self?.presentConfirmation($0) },
      checkout: { [weak self] in
        guard let self else { return Self.unavailableMutation() }
        return await self.checkout($0)
      },
      close: { [weak self] in
        guard let self else { return Self.unavailableMutation() }
        return await self.close($0)
      },
      openMerge: { [weak self] in self?.openMerge($0) ?? Self.unavailable() },
      merge: { [weak self] in
        guard let self else { return Self.unavailableMutation() }
        return await self.merge($0)
      },
      cancelActiveMutations: { [weak self] in self?.cancelActiveCheckoutExecutions() },
      terminatePresentations: { [weak self] in
        guard let self else { return true }
        return await self.terminatePresentations()
      },
      installedRoutes: Set(GitHubWorkflowCoordinator.WorkflowHooks.Route.allCases))
  }

  func contextIsCurrent(_ context: ActionContextSnapshot) -> Bool {
    guard let tabID = context.workspaceTab?.id,
      let live = focusedRepoStore.model(for: tabID)?.state.resolvedContext,
      let repo = context.repo
    else { return false }
    return live.repositoryID.root == GitRepositoryPath.canonicalRoot(repo.root)
      && live.contextGeneration == repo.contextGeneration
  }

  func refreshLocal(
    _ authority: GitHubWorkflowCoordinator.WorkflowAuthority,
    domains: Set<GitOperationRefreshDomain>, operationID: String
  ) async {
    guard let workspaceTabID = authority.workspaceTabID,
      let model = focusedRepoStore.model(for: workspaceTabID)
    else { return }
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
    _ = await model.requestCoordinatedRefresh(effect: effect)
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
    }
  }

  func terminatePresentations() async -> Bool {
    cancelActiveCheckoutExecutions()
    checkoutModalSubmissionIDs.forEach { modalSubmissionTasks[$0]?.cancel() }
    let submissionIDs = Set(modalSubmissionTasks.keys).subtracting(checkoutModalSubmissionIDs)
    var durableOperationIDs: Set<String> = []
    for attempt in 0..<5 {
      do {
        let mappedOperationIDs = Set(modalSubmissionOperationIDs.values)
        for operationID in modalMutationOperationIDs {
          if let record = try await operationCoordinator.terminateStartedMutation(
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

  private func completePresentationTermination() {
    modalSubmissionTasks.values.forEach { $0.cancel() }
    modalSubmissionTasks.removeAll()
    modalSubmissionOperationIDs.removeAll()
    checkoutModalSubmissionIDs.removeAll()
    activeCheckoutTasks.removeAll()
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

  static func unavailable() -> GitActionResult {
    .unavailable(GitHubActionHandlers.unavailableRuntime())
  }

  static func unavailableMutation() -> GitHubWorkflowCoordinator.WorkflowMutationResult {
    .init(
      dispatchResult: unavailable(), outcome: .notApplied,
      diagnosticCode: "missing_github_runtime")
  }
}
