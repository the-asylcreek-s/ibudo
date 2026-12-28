import Foundation
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage

typealias GitHubBackendProvider =
  @MainActor @Sendable (GitRepositoryID) async -> GitHubRemoteBackend?

@MainActor
final class GitHubWorkflowCoordinator {
  let backendProvider: GitHubBackendProvider
  let repositoryStore: GitHubRepositoryStore
  let focusedRepoStore: GitFocusedRepoRuntimeStore
  private let operationCoordinator: GitHubOperationCoordinator
  private let restoration: Task<Void, Error>
  let resolveRepository: ResolveRepository
  let resolvePublishedHead: ResolvePublishedHead
  let observeCreateHead: ObserveCreateHead
  let resolveMergeAuthority: ResolveMergeAuthority
  /// Reads one pull request from GitHub. `nil` skips the merge sheet's freshness check.
  let readPullRequest: ReadPullRequest?
  private let reconcileUnresolved: ReconcileUnresolved?
  let ownerMutation: GitHubOwnerMutationWorkflow?
  var projectionDidChange: @MainActor () -> Void = {}
  let forwardedMethods: Set<String>?
  private var ownerMutationsInFlight: Set<GitHubRepositoryID> = []
  var ownerUnfinished: [GitRepositoryID: [ServerGitHubMutationStatus]] = [:]
  var ownerOperationWatches: [GitRepositoryID: Task<Void, Never>] = [:]
  var configReads: [GitRepositoryID: Task<Void, Never>] = [:]
  /// A repository that was looked up before the last of these can be the one that was left.
  var configWrites: [GitRepositoryID: Int] = [:]
  /// Checkouts whose repository could not be looked up, so the next read of the list tries again.
  var unfollowedCheckouts: Set<GitRepositoryID> = []
  static var configSettleDelayForTesting: Duration?
  let activityRecorder: GitHubWorkflowActivityRecorder
  private let browserHandoff: @MainActor () -> GitHubBrowserHandoff
  private let copyToPasteboard: @Sendable (String) -> Bool
  var targets: [String: Target] = [:]
  var localTargets: [WorkspaceTabID: String] = [:]
  var targetRestorations: [String: Task<Void, Never>] = [:]
  var targetReadinessTokens: [String: UUID] = [:]
  var readyTargetIDs: Set<String> = []
  var remoteAvailableRepositories: Set<GitRepositoryID> = []
  var restorationCompleted = false
  private var restorationFailed = false
  let executorReference: GitHubWorkflowExecutorReference
  var pendingConfirmations: [ActionConfirmationID: PendingConfirmation] = [:]
  var isTerminating = false
  var activeMutationCount = 0
  var checkoutProgress: [GitRepositoryID: GitHubCheckoutProgress] = [:]
  var activeReads: [UUID: ActiveRead] = [:]
  var mutationCompletionWaiters: [CheckedContinuation<Void, Never>] = []
  var terminationTask: Task<Bool, Never>?
  var accessFailures: [GitRepositoryID: GitHubFailureClass] = [:]
  var listLoadStarts: [GitRepositoryID: [GitHubPullRequestListSelection: Date]] = [:]
  /// Targets whose Sync already loads the shown list.
  var refreshingTargetIDs: Set<String> = []
  var mergeAuthorities: [GitRepositoryID: [GitHubPullRequestID: GitHubPullRequestMergeAuthority]] =
    [:]

  struct ActiveRead {
    let cancel: @MainActor () -> Void
    let wait: @MainActor () async -> Void
  }
  struct PendingConfirmation: Sendable {
    let targetID: String
    let consequence: ConfirmationConsequence
    let authority: WorkflowAuthority
    let authorization: WorkflowMutationAuthorization
    let context: ActionContextSnapshot?
  }
  init(
    repositoryStore: GitHubRepositoryStore,
    focusedRepoStore: GitFocusedRepoRuntimeStore,
    operationCoordinator: GitHubOperationCoordinator,
    restoration: Task<Void, Error>,
    activityEventStore: (any ActivityEventSink)?,
    traceRecorder: RuntimeTraceRecorder,
    backendProvider: @escaping GitHubBackendProvider = { _ in nil },
    resolveRepository: @escaping ResolveRepository = {
      try await GitHubService().resolveRepository(at: $0)
    },
    resolvePublishedHead: @escaping ResolvePublishedHead = {
      try await GitHubPublishedHeadResolver().resolve(
        localRepositoryID: $0, upstream: $1)
    },
    observeCreateHead: @escaping ObserveCreateHead = {
      try await GitHubService().createHeadObservation(
        repository: $0.remote.repositoryID, fullRef: $0.headFullRef)
    },
    resolveMergeAuthority: @escaping ResolveMergeAuthority = { _, _, _ in
      throw GitHubServiceError.mergeQueueAuthorityUnavailable
    },
    readPullRequest: ReadPullRequest? = nil,
    reconcileUnresolved: ReconcileUnresolved? = nil,
    ownerMutation: GitHubOwnerMutationWorkflow? = nil,
    forwardedMethods: Set<String>? = nil, executorReference: GitHubWorkflowExecutorReference,
    browserHandoff: @escaping @MainActor () -> GitHubBrowserHandoff,
    copyToPasteboard: @escaping @Sendable (String) -> Bool = { _ in false }
  ) {
    self.backendProvider = backendProvider
    self.repositoryStore = repositoryStore
    self.focusedRepoStore = focusedRepoStore
    self.operationCoordinator = operationCoordinator
    self.restoration = restoration
    self.activityRecorder = GitHubWorkflowActivityRecorder(
      store: activityEventStore, traceRecorder: traceRecorder)
    self.resolveRepository = resolveRepository
    self.resolvePublishedHead = resolvePublishedHead
    self.observeCreateHead = observeCreateHead
    self.resolveMergeAuthority = resolveMergeAuthority
    self.readPullRequest = readPullRequest
    self.reconcileUnresolved = reconcileUnresolved
    self.ownerMutation = ownerMutation
    self.forwardedMethods = forwardedMethods
    self.executorReference = executorReference
    self.browserHandoff = browserHandoff
    self.copyToPasteboard = copyToPasteboard
    Task {
      await operationCoordinator.setOwnershipObserver { [weak self] repositoryID in
        await self?.reprojectRepository(repositoryID)
      }
      await awaitRestoration()
    }
  }

  func availability(
    _ request: ActionRequest, context: ActionContextSnapshot
  ) -> ActionAvailability {
    guard !isTerminating else { return .unavailable(Self.terminationUnavailable()) }
    guard restorationCompleted else {
      return .unavailable(
        ActionUnavailable(
          reason: restorationFailed
            ? "GitHub operation restoration failed." : "GitHub operations are restoring.",
          diagnosticCode: restorationFailed
            ? "github_restoration_failed" : "github_restoration_pending"))
    }
    guard case .string(let targetID) = request.payload["target_id"],
      let target = targets[targetID], let repo = context.repo,
      context.workspaceTab?.id == target.workspaceTabID,
      target.localRepositoryID.endpoint == .local
        || focusedRepoStore.model(for: target.workspaceTabID)?.state.resolvedContext?.repositoryID
          == target.localRepositoryID,
      GitRepositoryPath.lexicalRoot(repo.root) == target.localRepositoryID.root,
      repo.contextGeneration == target.contextGeneration
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "The captured GitHub target is stale.",
          diagnosticCode: "stale_github_target"))
    }
    if target.localRepositoryID.endpoint != .local,
      !remoteAvailableRepositories.contains(target.localRepositoryID)
    {
      return .unavailable(GitHubActionHandlers.remoteUnavailable())
    }
    if request.id == "github.cancel_checkout" {
      return checkoutProgress[target.localRepositoryID] == .running
        ? .available : .unavailable(Self.staleAuthorityReason())
    }
    if Self.mutationActionIDs.contains(request.id),
      checkoutProgress[target.localRepositoryID] != nil
    {
      return .unavailable(
        ActionUnavailable(
          reason: "A pull request checkout is already running.",
          diagnosticCode: "github_checkout_pending"))
    }
    guard readyTargetIDs.contains(targetID) else {
      return .unavailable(Self.staleAuthorityReason())
    }
    guard Self.actionCompatible(request.id, target: target) else {
      return .unavailable(Self.staleAuthorityReason())
    }
    if request.id == "github.refresh_pull_requests"
      || request.id == "github.select_pull_request_list"
    {
      return .available
    }
    if isOwnerFormRetry(request, targetID: targetID) { return .available }
    if Self.mutationActionIDs.contains(request.id),
      target.binding.map({ ownerMutationsInFlight.contains($0.repositoryID) }) == true
        || focusedRepoStore.model(for: target.workspaceTabID)?.gitHubProjection
          .operationOwnership?.excludesMutations == true
    {
      return .unavailable(
        ActionUnavailable(
          reason: "GitHub mutations are blocked by an unfinished operation.",
          diagnosticCode: "github_mutation_excluded"))
    }
    // The sheet's loading step decides whether a pull request can be created.
    guard request.id == "github.open_create_pull_request_modal"
      ? target.binding != nil : validatedAuthority(for: request.id, target: target) != nil
    else { return .unavailable(authorityRefusal(for: request.id, target: target)) }
    return .available
  }

  func cancelCheckout(targetID: String) async -> GitActionResult {
    guard let target = targets[targetID], checkoutProgress[target.localRepositoryID] == .running
    else { return .unavailable(Self.staleAuthorityReason()) }
    checkoutProgress[target.localRepositoryID] = .cancelling
    executorReference.executor.cancelCheckout(repositoryID: target.localRepositoryID)
    await reprojectMatchingTargets(for: targetID)
    return .succeeded
  }

  func openPullRequest(
    targetID: String, destination: WebLinkDestination? = nil
  ) -> GitActionResult {
    guard !isTerminating else { return .unavailable(Self.terminationUnavailable()) }
    guard let target = targets[targetID],
      let authority = validatedAuthority(for: "github.open_pull_request", target: target),
      let summary = authority.pullRequest
    else {
      return .unavailable(GitHubActionHandlers.missingTarget())
    }
    return browserHandoff().open(
      url: summary.url, repositoryID: summary.id.repositoryID,
      workspaceTabID: target.workspaceTabID, destination: destination)
  }

  func openCheckLink(_ url: URL, workspaceTabID: WorkspaceTabID) -> GitActionResult {
    guard !isTerminating else { return .unavailable(Self.terminationUnavailable()) }
    return browserHandoff().openCheckLink(url, workspaceTabID: workspaceTabID)
  }

  func copyPullRequestURL(targetID: String) -> GitActionResult {
    guard !isTerminating else { return .unavailable(Self.terminationUnavailable()) }
    guard let target = targets[targetID],
      let authority = validatedAuthority(for: "github.copy_pull_request_url", target: target),
      let summary = authority.pullRequest
    else {
      return .unavailable(GitHubActionHandlers.missingTarget())
    }
    return browserHandoff().copy(
      url: summary.url, repositoryID: summary.id.repositoryID,
      copyToPasteboard: copyToPasteboard)
  }

  func createPullRequest(targetID: String, formID: String) async -> GitActionResult {
    guard !isTerminating else { return .unavailable(Self.terminationUnavailable()) }
    guard let authority = await createMutationAuthority(targetID: targetID, formID: formID)
    else { return .unavailable(await createAuthorityRefusal(targetID: targetID)) }
    let result = await runMutation(
      actionID: "github.create_pull_request", targetID: targetID, formID: formID,
      confirmationID: nil, authority: authority,
      hook: { [executorReference] in await executorReference.executor.submitCreate($0) })
    await reprojectMatchingTargets(for: targetID)
    return result.dispatchResult
  }

  func checkoutPullRequest(
    targetID: String, confirmation: ActionDispatchConfirmation,
    context: ActionContextSnapshot? = nil
  ) async -> ActionDispatchResult {
    guard !isTerminating else { return .unavailable(Self.terminationUnavailable()) }
    let confirmed: PendingConfirmation?
    if case .confirmed(let confirmationID) = confirmation {
      guard
        let pending = consumeConfirmation(
          confirmationID, targetID: targetID, consequence: .checkout)
      else { return .unavailable(GitHubActionHandlers.missingConfirmation()) }
      confirmed = pending
    } else {
      confirmed = nil
    }
    guard let target = targets[targetID],
      let authority = validatedAuthority(for: "github.checkout_pull_request", target: target)
    else { return .unavailable(GitHubActionHandlers.missingTarget()) }
    let authorization: WorkflowMutationAuthorization
    switch confirmation {
    case .none:
      guard
        let checkout = try? await trackedRead({
          await self.executorReference.executor.prepareCheckout(
            WorkflowPresentationInvocation(targetID: targetID, authority: authority))
        }),
        checkout.context
          == Self.checkoutContext(
            targetID: targetID, target: target, authority: authority)
      else { return .unavailable(Self.staleAuthorityReason()) }
      guard !isTerminating else { return .unavailable(Self.terminationUnavailable()) }
      authorization = .checkout(checkout)
      if checkout.context.workingTreeDirty {
        guard checkout.confirmationID != nil else {
          return .unavailable(Self.staleAuthorityReason())
        }
        return requestConfirmation(
          targetID: targetID, authority: authority, consequence: .checkout,
          authorization: authorization, context: context)
      }
      guard checkout.confirmationID == nil else {
        return .unavailable(Self.staleAuthorityReason())
      }
    case .confirmed:
      guard let confirmed, confirmed.authority == authority,
        case .checkout(let checkout) = confirmed.authorization,
        checkout.context
          == Self.checkoutContext(
            targetID: targetID, target: target, authority: authority),
        checkout.confirmationID != nil
      else { return .unavailable(GitHubActionHandlers.missingConfirmation()) }
      authorization = .checkout(checkout)
    }
    let result = await runMutation(
      actionID: "github.checkout_pull_request", targetID: targetID, formID: nil,
      confirmationID: nil, authorization: authorization,
      authority: authority,
      hook: { [executorReference] in await executorReference.executor.checkout($0) })
    await reprojectMatchingTargets(for: targetID)
    return Self.dispatch("github.checkout_pull_request", result.dispatchResult)
  }

  func closePullRequest(
    targetID: String, confirmation: ActionDispatchConfirmation,
    context: ActionContextSnapshot? = nil
  ) async -> ActionDispatchResult {
    guard !isTerminating else { return .unavailable(Self.terminationUnavailable()) }
    let confirmed: PendingConfirmation?
    if case .confirmed(let confirmationID) = confirmation {
      confirmed = consumeConfirmation(
        confirmationID, targetID: targetID, consequence: .close)
      guard confirmed != nil else {
        return .unavailable(GitHubActionHandlers.missingConfirmation())
      }
    } else {
      confirmed = nil
    }
    guard let target = targets[targetID],
      let authority = validatedAuthority(for: "github.close_pull_request", target: target)
    else { return .unavailable(GitHubActionHandlers.missingTarget()) }
    let authorization: WorkflowMutationAuthorization
    switch confirmation {
    case .none:
      guard
        let close = try? await trackedRead({
          await self.executorReference.executor.prepareClose(
            WorkflowPresentationInvocation(targetID: targetID, authority: authority))
        }),
        close.binding
          == Self.closeBinding(
            targetID: targetID, target: target, authority: authority)
      else { return .unavailable(Self.staleAuthorityReason()) }
      authorization = .close(close)
      return requestConfirmation(
        targetID: targetID, authority: authority, consequence: .close,
        authorization: authorization, context: context)
    case .confirmed:
      guard let confirmed, confirmed.authority == authority,
        case .close(let close) = confirmed.authorization,
        close.binding
          == Self.closeBinding(
            targetID: targetID, target: target, authority: authority)
      else { return .unavailable(GitHubActionHandlers.missingConfirmation()) }
      authorization = .close(close)
    }
    let result = await runMutation(
      actionID: "github.close_pull_request", targetID: targetID, formID: nil,
      confirmationID: nil, authorization: authorization,
      authority: authority,
      hook: { [executorReference] in await executorReference.executor.close($0) })
    await reprojectMatchingTargets(for: targetID)
    return Self.dispatch("github.close_pull_request", result.dispatchResult)
  }

  func mergePullRequest(
    targetID: String, formID: String, confirmation: ActionDispatchConfirmation,
    context: ActionContextSnapshot? = nil
  ) async -> ActionDispatchResult {
    guard !isTerminating else { return .unavailable(Self.terminationUnavailable()) }
    let confirmed: PendingConfirmation?
    if case .confirmed(let confirmationID) = confirmation {
      confirmed = consumeConfirmation(
        confirmationID, targetID: targetID, consequence: .merge)
      guard confirmed != nil else {
        return .unavailable(GitHubActionHandlers.missingConfirmation())
      }
    } else {
      confirmed = nil
      // `prepareMerge` decides whether what the list read since the sheet opened matters.
      followShownPullRequest(targetID: targetID)
    }
    guard let target = targets[targetID],
      let authority = executorReference.executor.ownerRetryAuthority(formID: formID, targetID: targetID)
        ?? validatedAuthority(for: "github.merge_pull_request", target: target)
    else { return .unavailable(GitHubActionHandlers.missingTarget()) }
    let timing = GitHubMergeTiming(recorder: activityRecorder.traceRecorder)
    defer { timing.finishWithoutBegin() }
    return await GitHubMergeTiming.$current.withValue(timing) {
      let authorization: WorkflowMutationAuthorization
      switch confirmation {
      case .none:
        do {
          guard
            let merge = try await trackedRead({
              try await self.executorReference.executor.prepareMerge(
                WorkflowMergePreparationInvocation(
                  targetID: targetID, formID: formID, authority: authority))
            })
          else { return .unavailable(Self.staleAuthorityReason()) }
          authorization = .merge(merge)
        } catch {
          return .unavailable(Self.gitHubUnreadableReason())
        }
      case .confirmed:
        guard let confirmed, confirmed.authority == authority,
          case .merge = confirmed.authorization
        else { return .unavailable(GitHubActionHandlers.missingConfirmation()) }
        authorization = confirmed.authorization
      }
      let result = await runMutation(
        actionID: "github.merge_pull_request", targetID: targetID, formID: formID,
        confirmationID: nil, authorization: authorization,
        authority: authority,
        hook: { [executorReference] in await executorReference.executor.merge($0) })
      // The sheet closes or shows its failure as soon as this returns.
      timing.mark(
        "github.merge.sheet_result",
        attributes: [
          "outcome": .string("\(result.outcome)"),
          "diagnostic.code": .string(result.diagnosticCode ?? "none"),
        ])
      await reprojectMatchingTargets(for: targetID)
      return Self.dispatch("github.merge_pull_request", result.dispatchResult)
    }
  }

  func reclassifyMutationActivity(
    operationID: String, actionID: ActionID, outcome: GitHubMutationOutcome,
    diagnosticCode: String? = nil
  ) {
    finishActivity(
      operationID: operationID, actionID: actionID, outcome: outcome,
      diagnosticCode: diagnosticCode)
  }

  func scheduleReadiness(
    targetID: String, after pendingRestoration: Task<Void, Never>? = nil,
    operation: @escaping @MainActor () async -> Void
  ) {
    let token = UUID()
    targetReadinessTokens[targetID] = token
    readyTargetIDs.remove(targetID)
    targetRestorations[targetID] = Task {
      if let pendingRestoration { await pendingRestoration.value }
      guard targetReadinessTokens[targetID] == token, targets[targetID] != nil else { return }
      let remoteID = targets[targetID].map(\.localRepositoryID).flatMap { $0.endpoint == .local ? nil : $0 }
      if let remoteID { remoteAvailableRepositories.remove(remoteID) }
      await operation()
      if let remoteID, let backend = await backendProvider(remoteID), await backend.isAvailable(),
        targetReadinessTokens[targetID] == token, targets[targetID] != nil
      {
        remoteAvailableRepositories.insert(remoteID)
      }
      guard targetReadinessTokens[targetID] == token, targets[targetID] != nil else { return }
      readyTargetIDs.insert(targetID)
      await reproject(targetID: targetID, readinessToken: token)
    }
  }

  /// Shows a newly focused repository's held rows while its connection or the owner's unfinished
  /// merges are checked. Without target IDs, they offer no actions and do not count as a look.
  func projectHeldRepository(targetID: String) async {
    guard let target = targets[targetID],
      focusedRepoStore.model(for: target.workspaceTabID)?.gitHubProjection.localRepositoryID
        != target.localRepositoryID,
      let repository = await repositoryStore.model(for: target.localRepositoryID),
      !isTerminating, isCurrentRepositoryTarget(targetID, target: target)
    else { return }
    focusedRepoStore.projectGitHub(
      workspaceTabID: target.workspaceTabID, localRepositoryID: target.localRepositoryID,
      contextGeneration: target.contextGeneration, repository: repository,
      repositoryTargetID: nil, currentPullRequestTargetID: nil, pullRequestTargetIDs: [:],
      operationOwnership: nil, supportsCurrentBranchFilter: target.supportsCurrentBranchFilter,
      supportsOwnerRecovery: supportsOwnerRecovery)
    projectionDidChange()
  }

  func restoreTarget(targetID: String) async {
    await awaitRestoration()
    guard restorationCompleted, let target = targets[targetID],
      let binding = await repositoryStore.restoreBinding(
        localRepositoryID: target.localRepositoryID,
        contextGeneration: target.contextGeneration),
      isCurrentRepositoryTarget(targetID, target: target)
    else { return }
    let restoredCurrent = await repositoryStore.restoreCurrentQuery(
      localRepositoryID: target.localRepositoryID)
    guard isCurrentRepositoryTarget(targetID, target: target) else { return }
    let query = restoredCurrent.flatMap {
      acceptedCurrentQuery($0, target: target, binding: binding) ? $0.query : nil
    }
    targets[targetID] = Target(
      id: target.id, localRepositoryID: target.localRepositoryID,
      contextGeneration: target.contextGeneration, workspaceTabID: target.workspaceTabID,
      binding: binding, currentQuery: query, pullRequest: nil,
      localFullRef: target.localFullRef, localHeadObjectID: target.localHeadObjectID,
      workingTreeDirty: target.workingTreeDirty,
      publishedUpstream: target.publishedUpstream, slice: .repository)
    _ = await repositoryStore.projectCache(binding: binding, currentQuery: query)
  }

  /// Keeps `heldID` while the row it stands for is unchanged, so repeated reads do not pile up targets.
  func captureTarget(
    binding: GitHubRepositoryBinding, currentQuery: GitHubCurrentBranchQueryIdentity?,
    pullRequest: GitHubPullRequestSummary, workspaceTabID: WorkspaceTabID,
    localFullRef: String?, localHeadObjectID: GitObjectID?,
    workingTreeDirty: Bool, publishedUpstream: GitHubPublishedUpstream?,
    slice: TargetSlice, reusing heldID: String?
  ) -> String {
    func target(_ id: String) -> Target {
      Target(
        id: id, localRepositoryID: binding.localRepositoryID,
        contextGeneration: binding.contextGeneration, workspaceTabID: workspaceTabID,
        binding: binding, currentQuery: currentQuery, pullRequest: pullRequest,
        localFullRef: localFullRef,
        localHeadObjectID: localHeadObjectID,
        workingTreeDirty: workingTreeDirty,
        publishedUpstream: publishedUpstream, slice: slice)
    }
    if let heldID, readyTargetIDs.contains(heldID), targets[heldID] == target(heldID) { return heldID }
    let id = UUID().uuidString
    targets[id] = target(id)
    readyTargetIDs.insert(id)
    return id
  }

  func currentQuery(
    for target: Target, repositoryID: GitHubRepositoryID,
    head: GitHubHeadRefIdentity
  ) throws -> GitHubCurrentBranchQueryIdentity? {
    guard let localFullRef = target.localFullRef,
      let localHeadObjectID = target.localHeadObjectID
    else { return nil }
    return try GitHubCurrentBranchQueryIdentity(
      repositoryID: repositoryID, localFullRef: localFullRef,
      localHeadObjectID: localHeadObjectID,
      head: head,
      generation: target.contextGeneration)
  }

  private func acceptedCurrentQuery(
    _ current: GitHubPersistedCurrentQuery, target: Target,
    binding: GitHubRepositoryBinding
  ) -> Bool {
    guard let upstream = target.publishedUpstream else { return false }
    let query = current.query
    return current.upstream == upstream
      && query.repositoryID == binding.repositoryID
      && query.generation == target.contextGeneration
      && query.localFullRef == target.localFullRef
      && query.localHeadObjectID == target.localHeadObjectID
      && query.head.repositoryID.host == binding.repositoryID.host
      && query.head.fullRef == upstream.headFullRef
      && query.head.objectID != nil
  }

  func isCurrentRepositoryTarget(_ targetID: String, target: Target) -> Bool {
    guard localTargets[target.workspaceTabID] == targetID,
      let current = targets[targetID]
    else { return false }
    return current.localRepositoryID == target.localRepositoryID
      && current.contextGeneration == target.contextGeneration
      && current.localFullRef == target.localFullRef
      && current.localHeadObjectID == target.localHeadObjectID
      && current.workingTreeDirty == target.workingTreeDirty
      && current.publishedUpstream == target.publishedUpstream
  }

  func validatedAuthority(
    for actionID: ActionID, target: Target
  ) -> WorkflowAuthority? {
    guard let binding = target.binding,
      binding.localRepositoryID == target.localRepositoryID,
      binding.contextGeneration == target.contextGeneration,
      let repository = focusedRepoStore.model(for: target.workspaceTabID)?
        .gitHubProjection.repository,
      repository.binding == binding
    else { return nil }

    if actionID == "github.open_create_pull_request_modal"
      || actionID == "github.create_pull_request"
    {
      guard Self.accepted(repository.metadata, runtimeRequired: true) else { return nil }
      if let query = target.currentQuery {
        guard Self.accepted(repository.current, runtimeRequired: true),
          repository.current.value != nil
        else { return nil }
        let createCapability: CreateCapability =
          if repository.current.value.flatMap({ $0 }) == nil {
            .confirmedNoCurrent(
              query, selectedRemote: nil, liveHead: nil)
          } else {
            .requiresSelectedBaseValidation(query)
          }
        return workflowAuthority(
          target: target, repository: repository, binding: binding,
          currentQuery: query, pullRequest: nil,
          createCapability: createCapability)
      }
      guard target.publishedUpstream == nil,
        let localFullRef = target.localFullRef,
        let localHeadObjectID = target.localHeadObjectID,
        target.currentQuery == nil
      else { return nil }
      return workflowAuthority(
        target: target, repository: repository, binding: binding,
        currentQuery: nil, pullRequest: nil,
        createCapability: .requiresPublishedHeadSelection(
          localFullRef: localFullRef, localHeadObjectID: localHeadObjectID))
    }

    guard let captured = target.pullRequest,
      let live = Self.projectedPullRequest(target: target, repository: repository),
      live == captured
    else { return nil }
    if actionID == "github.open_pull_request" || actionID == "github.copy_pull_request_url" {
      return workflowAuthority(
        target: target, repository: repository, binding: binding,
        currentQuery: target.currentQuery, pullRequest: live,
        createCapability: nil)
    }
    guard live.state == .open else { return nil }
    if usesForwardedOwner(target.localRepositoryID), actionID == "github.checkout_pull_request",
      target.localHeadObjectID == nil
    { return nil }
    if actionID == "github.checkout_pull_request"
      || actionID == "github.open_merge_pull_request_modal"
      || actionID == "github.merge_pull_request"
    {
      guard live.headRepositoryID != nil else { return nil }
    }
    return workflowAuthority(
      target: target, repository: repository, binding: binding,
      currentQuery: target.currentQuery, pullRequest: live,
      createCapability: nil)
  }

  private func createAuthorityRefusal(targetID: String) async -> ActionUnavailable {
    guard let target = targets[targetID],
      await repositoryStore.model(for: target.localRepositoryID)?.current.lastError != nil
    else { return Self.staleAuthorityReason() }
    return Self.gitHubUnreadableReason()
  }

  private func createMutationAuthority(targetID: String, formID: String) async
    -> WorkflowAuthority?
  {
    if let retry = executorReference.executor.ownerRetryAuthority(formID: formID, targetID: targetID) {
      return retry
    }
    guard let target = targets[targetID],
      let authority = validatedAuthority(for: "github.create_pull_request", target: target)
    else { return nil }
    if !GitHubEnvironmentScope.contains(target.localRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(
        target.localRepositoryID, backend: await self.backendProvider(target.localRepositoryID)
      ) {
        await self.createMutationAuthority(targetID: targetID, formID: formID)
      }
    }
    if case .confirmedNoCurrent(let query, _, _) = authority.createCapability {
      let currentAccepted = try? await trackedRead {
        await self.repositoryStore.refreshCurrent(binding: authority.binding, query: query)
      }
      guard currentAccepted == true,
        isCurrentRepositoryTarget(targetID, target: target),
        let repository = await repositoryStore.model(for: target.localRepositoryID),
        Self.accepted(repository.current, runtimeRequired: true)
      else { return nil }
      await reproject(targetID: targetID)
      if repository.current.value.flatMap({ $0 }) != nil {
        executorReference.executor.invalidateCreateSubmission(formID)
        return nil
      }
      guard repository.current.value != nil else { return nil }
      return authority
    }
    if case .requiresSelectedBaseValidation = authority.createCapability {
      return authority
    }
    guard case .requiresPublishedHeadSelection = authority.createCapability else { return nil }
    guard
      let selection = executorReference.executor.resolveCreateSubmission(
        WorkflowCreateSubmissionInvocation(
          targetID: targetID, formID: formID, authority: authority))
    else { return nil }
    if let baseRefName = selection.baseRefName {
      guard !baseRefName.isEmpty,
        selection.headFullRef.hasPrefix("refs/heads/"),
        selection.remote.repositoryID.host == authority.binding.repositoryID.host,
        selection.remote.remoteTrackingFullRef
          == "refs/remotes/\(selection.remote.remoteName)/\(selection.headFullRef.dropFirst("refs/heads/".count))"
      else { return nil }
      return authority
    }
    do {
      guard
        selection.remote.remoteTrackingFullRef
          == "refs/remotes/\(selection.remote.remoteName)/\(selection.headFullRef.dropFirst("refs/heads/".count))",
        selection.headFullRef == target.localFullRef
      else { return nil }
      let liveHead = try await trackedRead {
        try await self.observeCreateHead(selection)
      }
      guard liveHead.repositoryID == selection.remote.repositoryID,
        liveHead.fullRef == selection.headFullRef
      else { return nil }
      guard isCurrentRepositoryTarget(targetID, target: target),
        let query = try currentQuery(
          for: target, repositoryID: authority.binding.repositoryID,
          head: liveHead.identity)
      else { return nil }
      let currentAccepted = try await trackedRead {
        await self.repositoryStore.refreshCurrent(binding: authority.binding, query: query)
      }
      guard currentAccepted,
        isCurrentRepositoryTarget(targetID, target: target)
      else { return nil }
      targets[targetID] = Target(
        id: target.id, localRepositoryID: target.localRepositoryID,
        contextGeneration: target.contextGeneration, workspaceTabID: target.workspaceTabID,
        binding: target.binding, currentQuery: query, pullRequest: target.pullRequest,
        localFullRef: target.localFullRef, localHeadObjectID: target.localHeadObjectID,
        workingTreeDirty: target.workingTreeDirty,
        publishedUpstream: target.publishedUpstream, slice: target.slice)
      await reproject(targetID: targetID)
      guard let repository = await repositoryStore.model(for: target.localRepositoryID),
        Self.accepted(repository.current, runtimeRequired: true)
      else { return nil }
      if repository.current.value.flatMap({ $0 }) != nil {
        executorReference.executor.invalidateCreateSubmission(formID)
        return nil
      }
      guard repository.current.value != nil, let metadata = repository.metadata.value
      else { return nil }
      let policyInput = try GitHubCreatePolicyInput(
        localRepositoryID: target.localRepositoryID,
        contextGeneration: target.contextGeneration,
        localFullRef: query.localFullRef,
        localHeadObjectID: query.localHeadObjectID,
        baseRepositoryID: authority.binding.repositoryID,
        baseRefName: metadata.defaultBranch,
        headRepositoryID: selection.remote.repositoryID,
        headFullRef: selection.headFullRef,
        existingPullRequest: false,
        upstream: nil,
        selectedRemote: selection.remote)
      guard
        case .authorized = GitHubCreatePolicy.authorize(
          policyInput, liveHead: liveHead)
      else { return nil }
      return WorkflowAuthority(
        binding: authority.binding, currentQuery: query, pullRequest: nil,
        createCapability: .confirmedNoCurrent(
          query, selectedRemote: selection.remote, liveHead: liveHead),
        metadata: authority.metadata, workspaceTabID: authority.workspaceTabID,
        localFullRef: authority.localFullRef,
        localHeadObjectID: authority.localHeadObjectID,
        workingTreeDirty: authority.workingTreeDirty,
        publishedUpstream: authority.publishedUpstream)
    } catch {
      return nil
    }
  }

  func awaitRestoration() async {
    guard !restorationCompleted, !restorationFailed else { return }
    do {
      try await restoration.value
      restorationCompleted = true
    } catch {
      restorationFailed = true
    }
  }

  func prepareForSync(repositoryID: GitHubRepositoryID) async -> Bool {
    switch await operationCoordinator.syncDisposition(for: repositoryID) {
    case .ordinary:
      return true
    case .startupNotRestored, .refusedActiveMutation:
      return false
    case .reconcile(let record):
      guard let reconcileUnresolved, let outcome = await reconcileUnresolved(record) else {
        return false
      }
      finishActivity(
        operationID: record.operationID, actionID: Self.actionID(for: record.kind),
        outcome: outcome)
      return await operationCoordinator.syncDisposition(for: repositoryID) == .ordinary
    }
  }

  private func reprojectMatchingTargets(for targetID: String) async {
    guard let repositoryID = targets[targetID]?.binding?.repositoryID else { return }
    await reprojectRepository(repositoryID)
  }
  func reprojectRepository(_ repositoryID: GitHubRepositoryID) async {
    let matching = localTargets.values.filter {
      targets[$0]?.binding?.repositoryID == repositoryID
    }
    for id in matching { await reproject(targetID: id) }
  }

  func reproject(targetID: String, readinessToken: UUID? = nil) async {
    guard readyTargetIDs.contains(targetID), let captured = targets[targetID] else { return }
    let repository = await repositoryStore.model(for: captured.localRepositoryID)
    // The current branch's query can arrive while the store answers.
    guard !isTerminating, isCurrentRepositoryTarget(targetID, target: captured),
      let target = targets[targetID]
    else { return }
    if let readinessToken {
      guard targetReadinessTokens[targetID] == readinessToken,
        isCurrentRepositoryTarget(targetID, target: target)
      else { return }
    }
    let binding = repository?.binding
    let currentQuery: GitHubCurrentBranchQueryIdentity? = binding.flatMap {
      guard let query = target.currentQuery,
        query.repositoryID == $0.repositoryID,
        query.generation == target.contextGeneration,
        query.localFullRef == target.localFullRef,
        query.localHeadObjectID == target.localHeadObjectID,
        target.publishedUpstream.map { query.head.fullRef == $0.headFullRef } ?? true
      else { return nil }
      return query
    }
    if let binding {
      targets[targetID] = Target(
        id: target.id, localRepositoryID: target.localRepositoryID,
        contextGeneration: target.contextGeneration, workspaceTabID: target.workspaceTabID,
        binding: binding, currentQuery: currentQuery,
        pullRequest: target.pullRequest, localFullRef: target.localFullRef,
        localHeadObjectID: target.localHeadObjectID,
        workingTreeDirty: target.workingTreeDirty,
        publishedUpstream: target.publishedUpstream, slice: target.slice)
    }
    let selectedList = repository?.selectedList ?? .initial
    let listProjection = repository?.lists[selectedList]
    let list = listProjection?.value ?? []
    let held = focusedRepoStore.model(for: target.workspaceTabID)?.gitHubProjection
    var pullRequestTargetIDs: [GitHubPullRequestID: String] = [:]
    for summary in list {
      guard let binding,
        usesForwardedOwner(target.localRepositoryID) || target.localHeadObjectID != nil
      else { continue }
      let id = captureTarget(
        binding: binding, currentQuery: currentQuery, pullRequest: summary,
        workspaceTabID: target.workspaceTabID,
        localFullRef: target.localFullRef, localHeadObjectID: target.localHeadObjectID,
        workingTreeDirty: target.workingTreeDirty,
        publishedUpstream: target.publishedUpstream,
        slice: .list(selectedList), reusing: held?.pullRequestTargetIDs[summary.id])
      pullRequestTargetIDs[summary.id] = id
    }
    let ownership: GitHubOperationOwnership?
    if let repositoryID = binding?.repositoryID {
      ownership = await operationCoordinator.ownership(for: repositoryID)
        ?? ownerOwnership(checkout: target.localRepositoryID, repository: repositoryID)
    } else {
      ownership = nil
    }
    guard !isTerminating, isCurrentRepositoryTarget(targetID, target: target) else { return }
    focusedRepoStore.projectGitHub(
      workspaceTabID: target.workspaceTabID,
      localRepositoryID: target.localRepositoryID,
      contextGeneration: target.contextGeneration,
      repository: repository, repositoryTargetID: targetID,
      currentPullRequestTargetID: currentPullRequestTarget(target, repository: repository, query: currentQuery),
      pullRequestTargetIDs: pullRequestTargetIDs,
      operationOwnership: ownership, checkoutProgress: checkoutProgress[target.localRepositoryID],
      requiresRemoteSelection: target.publishedUpstream == nil && currentQuery == nil,
      supportsCurrentBranchFilter: target.supportsCurrentBranchFilter,
      supportsOwnerRecovery: supportsOwnerRecovery,
      accessFailure: accessFailures[target.localRepositoryID],
      remoteUnavailable: isRemoteUnavailable(target.localRepositoryID))
    projectionDidChange()
  }

  /// A check still running in any tab leaves the answer open.
  private func isRemoteUnavailable(_ repositoryID: GitRepositoryID) -> Bool {
    repositoryID.endpoint != .local && !remoteAvailableRepositories.contains(repositoryID)
      && !localTargets.values.contains {
        targets[$0]?.localRepositoryID == repositoryID && !readyTargetIDs.contains($0)
      }
  }

  private func runMutation(
    actionID: ActionID, targetID: String, formID: String?, confirmationID: String?,
    authorization: WorkflowMutationAuthorization? = nil,
    authority suppliedAuthority: WorkflowAuthority? = nil,
    hook: @MainActor (WorkflowMutationInvocation) async -> WorkflowMutationResult
  ) async -> WorkflowMutationResult {
    guard !isTerminating else {
      return WorkflowMutationResult(
        dispatchResult: .unavailable(Self.terminationUnavailable()),
        outcome: .notApplied, diagnosticCode: "github_terminating")
    }
    activeMutationCount += 1
    defer { finishActiveMutation() }
    let mergeID = actionID == "github.merge_pull_request" ? GitHubMergeTiming.current?.operationID : nil
    let operationID = beginActivity(
      actionID: actionID, targetID: targetID, operationID: mergeID ?? UUID().uuidString)
    guard let target = targets[targetID],
      let authority = suppliedAuthority ?? validatedAuthority(for: actionID, target: target)
    else {
      let result = WorkflowMutationResult(
        dispatchResult: .unavailable(GitHubActionHandlers.missingTarget()),
        outcome: .notApplied, diagnosticCode: "stale_github_authority")
      finishActivity(
        operationID: operationID, actionID: actionID, outcome: result.outcome,
        diagnosticCode: result.diagnosticCode)
      return result
    }
    let ownerRepository = ownerMutation != nil && authority.binding.localRepositoryID.endpoint == .local
      && actionID != "github.checkout_pull_request" ? authority.binding.repositoryID : nil
    if let ownerRepository, !ownerMutationsInFlight.insert(ownerRepository).inserted {
      let result = GitHubProductionWorkflowCoordinator.mutationExcluded()
      finishActivity(operationID: operationID, actionID: actionID, outcome: result.outcome,
        diagnosticCode: result.diagnosticCode)
      return result
    }
    defer { if let ownerRepository { ownerMutationsInFlight.remove(ownerRepository) } }
    if actionID == "github.checkout_pull_request" {
      guard checkoutProgress[authority.binding.localRepositoryID] == nil else {
        finishActivity(
          operationID: operationID, actionID: actionID, outcome: .notApplied,
          diagnosticCode: "github_checkout_pending")
        return .init(
          dispatchResult: .unavailable(Self.staleAuthorityReason()), outcome: .notApplied)
      }
      checkoutProgress[authority.binding.localRepositoryID] = .running
    }
    let result = await hook(
      WorkflowMutationInvocation(
        targetID: targetID, authority: authority, formID: formID,
        confirmationID: confirmationID,
        authorization: authorization,
        operationID: operationID,
        publishOperationState: { [weak self] in
          await self?.reprojectMatchingTargets(for: targetID)
        }))
    if actionID == "github.checkout_pull_request" {
      checkoutProgress[authority.binding.localRepositoryID] = nil
    }
    finishActivity(
      operationID: operationID, actionID: actionID, outcome: result.outcome,
      diagnosticCode: result.diagnosticCode, message: result.activityMessage)
    if actionID == "github.checkout_pull_request" { await reprojectMatchingTargets(for: targetID) }
    return result
  }

  func trackedRead<Value: Sendable>(
    _ operation: @escaping @MainActor @Sendable () async throws -> Value
  ) async throws -> Value {
    guard !isTerminating else { throw CancellationError() }
    let id = UUID()
    let task = Task { @MainActor in try await operation() }
    activeReads[id] = ActiveRead(
      cancel: { task.cancel() },
      wait: { _ = try? await task.value })
    defer { activeReads.removeValue(forKey: id) }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private func consumeConfirmation(
    _ confirmationID: ActionConfirmationID, targetID: String,
    consequence: ConfirmationConsequence
  ) -> PendingConfirmation? {
    guard let pending = pendingConfirmations.removeValue(forKey: confirmationID) else {
      return nil
    }
    guard pending.targetID == targetID, pending.consequence == consequence else { return nil }
    return pending
  }
}
