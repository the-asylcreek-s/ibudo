import Foundation
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage

@MainActor
final class GitHubWorkflowCoordinator {
  let repositoryStore: GitHubRepositoryStore
  let focusedRepoStore: GitFocusedRepoRuntimeStore
  private let operationCoordinator: GitHubOperationCoordinator
  private let restoration: Task<Void, Error>
  private let resolveRepository: ResolveRepository
  let resolvePublishedHead: ResolvePublishedHead
  let observeCreateHead: ObserveCreateHead
  let resolveCreateRemotes: ResolveCreateRemotes
  let resolveMergeAuthority: ResolveMergeAuthority
  private let reconcileUnresolved: ReconcileUnresolved?
  private let activityRecorder: GitHubWorkflowActivityRecorder
  private let browserHandoff: @MainActor () -> GitHubBrowserHandoff
  var targets: [String: Target] = [:]
  var localTargets: [WorkspaceTabID: String] = [:]
  var targetRestorations: [String: Task<Void, Never>] = [:]
  var targetReadinessTokens: [String: UUID] = [:]
  var readyTargetIDs: Set<String> = []
  var restorationCompleted = false
  private var restorationFailed = false
  let executorReference: GitHubWorkflowExecutorReference
  var pendingConfirmations: [ActionConfirmationID: PendingConfirmation] = [:]
  var isTerminating = false
  var activeMutationCount = 0
  var activeReads: [UUID: ActiveRead] = [:]
  var mutationCompletionWaiters: [CheckedContinuation<Void, Never>] = []
  var terminationTask: Task<Bool, Never>?
  private var accessFailures: [GitRepositoryID: GitHubFailureClass] = [:]
  var createPresentationOptions: [GitRepositoryID: [String: CreatePresentationOption]] = [:]
  var mergeAuthorities: [GitHubPullRequestID: GitHubPullRequestMergeAuthority] = [:]
  var branchDivergence: [WorkspaceTabID: (ahead: Int, behind: Int)] = [:]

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
    activityEventStore: ActivityEventStore,
    traceRecorder: RuntimeTraceRecorder,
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
    resolveCreateRemotes: @escaping ResolveCreateRemotes = { _, _, _ in [:] },
    resolveMergeAuthority: @escaping ResolveMergeAuthority = { _, _ in
      throw GitHubServiceError.mergeQueueAuthorityUnavailable
    },
    reconcileUnresolved: ReconcileUnresolved? = nil,
    executorReference: GitHubWorkflowExecutorReference,
    browserHandoff: @escaping @MainActor () -> GitHubBrowserHandoff
  ) {
    self.repositoryStore = repositoryStore
    self.focusedRepoStore = focusedRepoStore
    self.operationCoordinator = operationCoordinator
    self.restoration = restoration
    self.activityRecorder = GitHubWorkflowActivityRecorder(
      store: activityEventStore, traceRecorder: traceRecorder)
    self.resolveRepository = resolveRepository
    self.resolvePublishedHead = resolvePublishedHead
    self.observeCreateHead = observeCreateHead
    self.resolveCreateRemotes = resolveCreateRemotes
    self.resolveMergeAuthority = resolveMergeAuthority
    self.reconcileUnresolved = reconcileUnresolved
    self.executorReference = executorReference
    self.browserHandoff = browserHandoff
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
      GitRepositoryPath.canonicalRoot(repo.root) == target.localRepositoryID.root,
      repo.contextGeneration == target.contextGeneration
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "The captured GitHub target is stale.",
          diagnosticCode: "stale_github_target"))
    }
    guard readyTargetIDs.contains(targetID) else {
      return .unavailable(Self.staleAuthorityReason())
    }
    guard Self.actionCompatible(request.id, target: target) else {
      return .unavailable(Self.staleAuthorityReason())
    }
    if request.id == "github.refresh_pull_requests" {
      return .available
    }
    if Self.mutationActionIDs.contains(request.id),
      focusedRepoStore.model(for: target.workspaceTabID)?.gitHubProjection
        .operationOwnership?.excludesMutations == true
    {
      return .unavailable(
        ActionUnavailable(
          reason: "GitHub mutations are blocked by an unfinished operation.",
          diagnosticCode: "github_mutation_excluded"))
    }
    guard validatedAuthority(for: request.id, target: target) != nil else {
      return .unavailable(Self.staleAuthorityReason())
    }
    return .available
  }

  func refresh(
    targetID: String, filter: GitHubPullRequestFilter? = nil
  ) async -> GitActionResult {
    guard !isTerminating else { return .unavailable(Self.terminationUnavailable()) }
    guard targets[targetID] != nil else {
      return .unavailable(GitHubActionHandlers.missingTarget())
    }
    await awaitRestoration()
    guard restorationCompleted else { return .unavailable(Self.restorationUnavailable()) }
    guard readyTargetIDs.contains(targetID), let target = targets[targetID] else {
      return .unavailable(Self.staleAuthorityReason())
    }
    let activityOperationID = beginActivity(actionID: "github.refresh_pull_requests")
    do {
      let restoredRepositoryID = target.binding?.repositoryID
      if let restoredRepositoryID {
        guard
          try await trackedRead({
            await self.prepareForSync(repositoryID: restoredRepositoryID)
          })
        else {
          finishActivity(
            operationID: activityOperationID, actionID: "github.refresh_pull_requests",
            outcome: .notApplied, diagnosticCode: "github_sync_excluded")
          return .unavailable(Self.syncUnavailable())
        }
      }
      let resolvedRepository = try await trackedRead {
        try await self.resolveRepository(target.localRepositoryID.root)
      }
      let repositoryID = resolvedRepository.id
      let binding = try GitHubRepositoryBinding(
        localRepositoryID: target.localRepositoryID, repositoryID: repositoryID,
        contextGeneration: target.contextGeneration)
      guard isCurrentRepositoryTarget(targetID, target: target) else {
        finishActivity(
          operationID: activityOperationID, actionID: "github.refresh_pull_requests",
          outcome: .notApplied, diagnosticCode: "stale_github_target")
        return .unavailable(GitHubActionHandlers.missingTarget())
      }
      if restoredRepositoryID != repositoryID {
        guard
          try await trackedRead({
            await self.prepareForSync(repositoryID: repositoryID)
          })
        else {
          finishActivity(
            operationID: activityOperationID, actionID: "github.refresh_pull_requests",
            outcome: .notApplied, diagnosticCode: "github_sync_excluded")
          return .unavailable(Self.syncUnavailable())
        }
      }
      if target.binding?.repositoryID != repositoryID {
        await repositoryStore.detach(localRepositoryID: target.localRepositoryID)
      }
      await repositoryStore.bind(binding)
      guard let metadataToken = await repositoryStore.beginMetadataRead(binding: binding),
        await repositoryStore.acceptMetadata(
          try GitHubRepositoryMetadata(
            repositoryID: repositoryID, url: resolvedRepository.url,
            defaultBranch: resolvedRepository.defaultBranch),
          for: metadataToken, source: .runtime)
      else {
        throw GitHubServiceError.malformedOutput
      }
      if let filter {
        await repositoryStore.selectFilter(filter, for: target.localRepositoryID)
      }
      accessFailures.removeValue(forKey: target.localRepositoryID)
      await repositoryStore.persistBinding(binding)
      let selectedFilter =
        await repositoryStore.model(for: target.localRepositoryID)?
        .selectedFilter ?? .initial
      let listQuery = try GitHubPullRequestListQuery(
        repositoryID: repositoryID, filter: selectedFilter,
        generation: target.contextGeneration)
      let refreshedQuery: GitHubCurrentBranchQueryIdentity?
      if let upstream = target.publishedUpstream {
        do {
          let head = try await trackedRead {
            try await self.resolvePublishedHead(target.localRepositoryID, upstream)
          }
          refreshedQuery = try currentQuery(
            for: target, repositoryID: repositoryID, head: head)
        } catch {
          await repositoryStore.invalidateCurrent(
            localRepositoryID: target.localRepositoryID)
          _ = try await trackedRead {
            await self.repositoryStore.acquireList(binding: binding, query: listQuery)
          }
          targets[targetID] = Target(
            id: target.id, localRepositoryID: target.localRepositoryID,
            contextGeneration: target.contextGeneration,
            workspaceTabID: target.workspaceTabID, binding: binding,
            currentQuery: nil, pullRequest: target.pullRequest,
            localFullRef: target.localFullRef,
            localHeadObjectID: target.localHeadObjectID,
            workingTreeDirty: target.workingTreeDirty,
            publishedUpstream: target.publishedUpstream, slice: target.slice)
          throw error
        }
      } else {
        await repositoryStore.invalidateCurrent(
          localRepositoryID: target.localRepositoryID)
        refreshedQuery = nil
      }
      let accepted: Bool
      if let refreshedQuery {
        accepted = try await trackedRead {
          await self.repositoryStore.syncCurrentAndList(
            binding: binding, currentQuery: refreshedQuery)
        }
      } else {
        accepted = try await trackedRead {
          return await self.repositoryStore.acquireList(binding: binding, query: listQuery)
        }
      }
      guard accepted else {
        await reproject(targetID: targetID)
        finishActivity(
          operationID: activityOperationID, actionID: "github.refresh_pull_requests",
          outcome: .notApplied, diagnosticCode: "github_refresh_failed")
        return .unavailable(Self.readUnavailable())
      }
      guard isCurrentRepositoryTarget(targetID, target: target) else {
        finishActivity(
          operationID: activityOperationID, actionID: "github.refresh_pull_requests",
          outcome: .notApplied, diagnosticCode: "stale_github_target")
        return .unavailable(GitHubActionHandlers.missingTarget())
      }
      if let refreshedQuery, let upstream = target.publishedUpstream {
        await repositoryStore.persistCurrentQuery(
          GitHubPersistedCurrentQuery(query: refreshedQuery, upstream: upstream),
          localRepositoryID: target.localRepositoryID)
      }
      targets[targetID] = Target(
        id: target.id, localRepositoryID: target.localRepositoryID,
        contextGeneration: target.contextGeneration, workspaceTabID: target.workspaceTabID,
        binding: binding, currentQuery: refreshedQuery,
        pullRequest: target.pullRequest, localFullRef: target.localFullRef,
        localHeadObjectID: target.localHeadObjectID,
        workingTreeDirty: target.workingTreeDirty,
        publishedUpstream: target.publishedUpstream, slice: target.slice)
      await capturePresentationState(
        targetID: targetID, target: targets[targetID]!, repository: resolvedRepository)
      finishActivity(
        operationID: activityOperationID, actionID: "github.refresh_pull_requests",
        outcome: .applied)
      await reproject(targetID: targetID)
      return .succeeded
    } catch {
      if let target = targets[targetID] {
        accessFailures[target.localRepositoryID] = Self.failureClass(error)
        await reproject(targetID: targetID)
      }
      finishActivity(
        operationID: activityOperationID, actionID: "github.refresh_pull_requests",
        outcome: .notApplied, diagnosticCode: "github_refresh_failed")
      return .unavailable(Self.readUnavailable())
    }
  }

  func openPullRequest(targetID: String) -> GitActionResult {
    guard !isTerminating else { return .unavailable(Self.terminationUnavailable()) }
    guard let target = targets[targetID],
      let authority = validatedAuthority(for: "github.open_pull_request", target: target),
      let summary = authority.pullRequest
    else {
      return .unavailable(GitHubActionHandlers.missingTarget())
    }
    return browserHandoff().open(
      url: summary.url, repositoryID: summary.id.repositoryID,
      workspaceTabID: target.workspaceTabID)
  }

  func openCreatePullRequest(
    targetID: String, context: ActionContextSnapshot? = nil
  ) -> GitActionResult {
    guard !isTerminating else { return .unavailable(Self.terminationUnavailable()) }
    guard let target = targets[targetID],
      let authority = validatedAuthority(
        for: "github.open_create_pull_request_modal", target: target)
    else { return .unavailable(GitHubActionHandlers.missingTarget()) }
    return executorReference.executor.openCreate(
      WorkflowPresentationInvocation(
        targetID: targetID, authority: authority, context: context))
  }

  func createPullRequest(targetID: String, formID: String) async -> GitActionResult {
    guard !isTerminating else { return .unavailable(Self.terminationUnavailable()) }
    guard let authority = await createMutationAuthority(targetID: targetID, formID: formID)
    else { return .unavailable(Self.staleAuthorityReason()) }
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

  func openMergePullRequest(
    targetID: String, context: ActionContextSnapshot? = nil
  ) -> GitActionResult {
    guard !isTerminating else { return .unavailable(Self.terminationUnavailable()) }
    guard let target = targets[targetID],
      let authority = validatedAuthority(
        for: "github.open_merge_pull_request_modal", target: target)
    else { return .unavailable(GitHubActionHandlers.missingTarget()) }
    return executorReference.executor.openMerge(
      WorkflowPresentationInvocation(
        targetID: targetID, authority: authority, context: context))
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
    }
    guard let target = targets[targetID],
      let authority = validatedAuthority(for: "github.merge_pull_request", target: target)
    else { return .unavailable(GitHubActionHandlers.missingTarget()) }
    let authorization: WorkflowMutationAuthorization
    switch confirmation {
    case .none:
      guard
        let merge = try? await trackedRead({
          await self.executorReference.executor.prepareMerge(
            WorkflowMergePreparationInvocation(
              targetID: targetID, formID: formID, authority: authority))
        })
      else { return .unavailable(Self.staleAuthorityReason()) }
      authorization = .merge(merge)
      return requestConfirmation(
        targetID: targetID, authority: authority, consequence: .merge,
        authorization: authorization, context: context)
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
    await reprojectMatchingTargets(for: targetID)
    return Self.dispatch("github.merge_pull_request", result.dispatchResult)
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
      await operation()
      guard targetReadinessTokens[targetID] == token, targets[targetID] != nil else { return }
      readyTargetIDs.insert(targetID)
      await reproject(targetID: targetID, readinessToken: token)
    }
  }

  func restoreTarget(targetID: String) async {
    await awaitRestoration()
    guard restorationCompleted, var target = targets[targetID] else { return }
    if target.binding == nil,
      let binding = await repositoryStore.restoreBinding(
        localRepositoryID: target.localRepositoryID,
        contextGeneration: target.contextGeneration)
    {
      guard isCurrentRepositoryTarget(targetID, target: target) else { return }
      let restoredCurrent = await repositoryStore.restoreCurrentQuery(
        localRepositoryID: target.localRepositoryID)
      guard isCurrentRepositoryTarget(targetID, target: target) else { return }
      let query = restoredCurrent.flatMap {
        acceptedCurrentQuery(
          $0, target: target, binding: binding) ? $0.query : nil
      }
      target = Target(
        id: target.id, localRepositoryID: target.localRepositoryID,
        contextGeneration: target.contextGeneration, workspaceTabID: target.workspaceTabID,
        binding: binding, currentQuery: query ?? nil, pullRequest: nil,
        localFullRef: target.localFullRef, localHeadObjectID: target.localHeadObjectID,
        workingTreeDirty: target.workingTreeDirty,
        publishedUpstream: target.publishedUpstream,
        slice: .repository)
      targets[targetID] = target
      _ = await repositoryStore.projectCache(
        binding: binding, currentQuery: target.currentQuery)
    }
  }

  private func captureTarget(
    binding: GitHubRepositoryBinding, currentQuery: GitHubCurrentBranchQueryIdentity?,
    pullRequest: GitHubPullRequestSummary, workspaceTabID: WorkspaceTabID,
    localFullRef: String?, localHeadObjectID: GitObjectID,
    workingTreeDirty: Bool, publishedUpstream: GitHubPublishedUpstream?,
    slice: TargetSlice
  ) -> String {
    let id = UUID().uuidString
    targets[id] = Target(
      id: id, localRepositoryID: binding.localRepositoryID,
      contextGeneration: binding.contextGeneration, workspaceTabID: workspaceTabID,
      binding: binding, currentQuery: currentQuery, pullRequest: pullRequest,
      localFullRef: localFullRef,
      localHeadObjectID: localHeadObjectID,
      workingTreeDirty: workingTreeDirty,
      publishedUpstream: publishedUpstream, slice: slice)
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

  private func isCurrentRepositoryTarget(_ targetID: String, target: Target) -> Bool {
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

  private func validatedAuthority(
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
          repository.current.value != nil, repository.current.value! == nil
        else { return nil }
        return workflowAuthority(
          target: target, repository: repository, binding: binding,
          currentQuery: query, pullRequest: nil,
          createCapability: .confirmedNoCurrent(
            query, selectedRemote: nil, liveHead: nil))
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
      let live = Self.acceptedPullRequest(
        target: target, repository: repository,
        runtimeRequired: actionID != "github.open_pull_request"),
      live == captured
    else { return nil }
    if actionID == "github.open_pull_request" {
      return workflowAuthority(
        target: target, repository: repository, binding: binding,
        currentQuery: target.currentQuery, pullRequest: live,
        createCapability: nil)
    }
    guard Self.accepted(repository.metadata, runtimeRequired: true), live.state == .open else {
      return nil
    }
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

  private func createMutationAuthority(targetID: String, formID: String) async
    -> WorkflowAuthority?
  {
    guard let target = targets[targetID],
      let authority = validatedAuthority(for: "github.create_pull_request", target: target)
    else { return nil }
    guard case .requiresPublishedHeadSelection = authority.createCapability else {
      return authority
    }
    guard
      let selection = executorReference.executor.resolveCreateSubmission(
        WorkflowCreateSubmissionInvocation(
          targetID: targetID, formID: formID, authority: authority))
    else { return nil }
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
        await self.repositoryStore.acquireCurrent(binding: authority.binding, query: query)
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

  private func prepareForSync(repositoryID: GitHubRepositoryID) async -> Bool {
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
    guard let target = targets[targetID] else { return }
    let repository = await repositoryStore.model(for: target.localRepositoryID)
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
    let current = repository?.current.value ?? nil
    let currentIsFresh =
      repository.map { Self.accepted($0.current, runtimeRequired: true) } ?? false
    let listProjection = repository?.lists[repository?.selectedFilter ?? .initial]
    let list = listProjection?.value ?? []
    let listIsFresh = listProjection.map { Self.accepted($0, runtimeRequired: true) } ?? false
    var pullRequestTargetIDs: [GitHubPullRequestID: String] = [:]
    var currentTargetID: String?
    if currentIsFresh, let summary = current, let binding,
      let localHeadObjectID = target.localHeadObjectID
    {
      let id = captureTarget(
        binding: binding, currentQuery: currentQuery, pullRequest: summary,
        workspaceTabID: target.workspaceTabID,
        localFullRef: target.localFullRef, localHeadObjectID: localHeadObjectID,
        workingTreeDirty: target.workingTreeDirty,
        publishedUpstream: target.publishedUpstream, slice: .current)
      pullRequestTargetIDs[summary.id] = id
      currentTargetID = id
    }
    for summary in list where listIsFresh && (!currentIsFresh || summary.id != current?.id) {
      guard let binding, let localHeadObjectID = target.localHeadObjectID else { continue }
      let id = captureTarget(
        binding: binding, currentQuery: currentQuery, pullRequest: summary,
        workspaceTabID: target.workspaceTabID,
        localFullRef: target.localFullRef, localHeadObjectID: localHeadObjectID,
        workingTreeDirty: target.workingTreeDirty,
        publishedUpstream: target.publishedUpstream,
        slice: .list(repository?.selectedFilter ?? .initial))
      pullRequestTargetIDs[summary.id] = id
    }
    let ownership: GitHubOperationOwnership?
    if let repositoryID = binding?.repositoryID {
      ownership = await operationCoordinator.ownership(for: repositoryID)
    } else {
      ownership = nil
    }
    focusedRepoStore.projectGitHub(
      workspaceTabID: target.workspaceTabID,
      localRepositoryID: target.localRepositoryID,
      contextGeneration: target.contextGeneration,
      repository: repository, repositoryTargetID: targetID,
      currentPullRequestTargetID: currentTargetID,
      pullRequestTargetIDs: pullRequestTargetIDs,
      operationOwnership: ownership,
      requiresRemoteSelection: target.publishedUpstream == nil && currentQuery == nil,
      accessFailure: accessFailures[target.localRepositoryID])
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
    let operationID = beginActivity(actionID: actionID)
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
    let result = await hook(
      WorkflowMutationInvocation(
        targetID: targetID, authority: authority, formID: formID,
        confirmationID: confirmationID,
        authorization: authorization,
        operationID: operationID,
        publishOperationState: { [weak self] in
          await self?.reprojectMatchingTargets(for: targetID)
        }))
    finishActivity(
      operationID: operationID, actionID: actionID, outcome: result.outcome,
      diagnosticCode: result.diagnosticCode)
    return result
  }

  func trackedRead<Value: Sendable>(
    _ operation: @escaping @MainActor @Sendable () async throws -> Value
  ) async throws -> Value {
    let id = UUID()
    let task = Task { @MainActor in try await operation() }
    activeReads[id] = ActiveRead(
      cancel: { task.cancel() },
      wait: { _ = try? await task.value })
    defer { activeReads.removeValue(forKey: id) }
    return try await task.value
  }

  private func requestConfirmation(
    targetID: String, authority: WorkflowAuthority, consequence: ConfirmationConsequence,
    authorization: WorkflowMutationAuthorization,
    context: ActionContextSnapshot?
  ) -> ActionDispatchResult {
    let confirmationID = UUID().uuidString
    let prompt = Self.confirmationPrompt(
      id: confirmationID, authority: authority, consequence: consequence,
      authorization: authorization)
    pendingConfirmations[confirmationID] = PendingConfirmation(
      targetID: targetID, consequence: consequence, authority: authority,
      authorization: authorization, context: context)
    if consequence != .merge {
      executorReference.executor.presentConfirmation(
        WorkflowConfirmationInvocation(
          targetID: targetID, authority: authority, consequence: consequence,
          prompt: prompt, context: context))
    }
    return .requiresConfirmation(prompt)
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

  private func beginActivity(actionID: ActionID) -> String {
    activityRecorder.begin(actionID: actionID)
  }

  private func finishActivity(
    operationID: String, actionID: ActionID, outcome: GitHubMutationOutcome,
    diagnosticCode: String? = nil
  ) {
    activityRecorder.finish(
      operationID: operationID, actionID: actionID, outcome: outcome,
      diagnosticCode: diagnosticCode)
  }
}
