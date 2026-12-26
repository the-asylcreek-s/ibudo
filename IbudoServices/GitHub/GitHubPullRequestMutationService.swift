import Foundation
import IbudoCore

public enum GitHubPullRequestMutationFailure: Equatable, Sendable {
  case unavailable
  case confirmationRequired
  case confirmationInvalid(GitHubConfirmationDecision)
  case operationExcluded
  case stalePresentation
  /// The last check before sending could not be read, so nothing was sent.
  case gitHubUnreadable
  case commandNotStarted
  case persistenceFailed
  case ownerUpgradeRequired
  case ownerOperationExcluded
}

public enum GitHubPullRequestMutationAppliedKind: Equatable, Sendable {
  case immediate
  case scheduled
}

public struct GitHubPullRequestMutationResult: Equatable, Sendable {
  public let outcome: GitHubMutationOutcome?
  public let appliedKind: GitHubPullRequestMutationAppliedKind?
  public let failure: GitHubPullRequestMutationFailure?
  public let cleanup: GitHubMergeCleanupProgress?
  public let cleanupSteps: [GitHubMergeCleanupStepResult]
  public let terminationBlocked: Bool
  public let ownerCleanupPending: Bool
  /// GitHub's own reason for refusing.
  public let refusal: String?
  /// Why the server stopped before asking GitHub.
  public let serverRefusal: String?

  init(
    outcome: GitHubMutationOutcome? = nil,
    appliedKind: GitHubPullRequestMutationAppliedKind? = nil,
    failure: GitHubPullRequestMutationFailure? = nil,
    cleanup: GitHubMergeCleanupProgress? = nil,
    cleanupSteps: [GitHubMergeCleanupStepResult] = [],
    terminationBlocked: Bool = false, ownerCleanupPending: Bool = false,
    refusal: String? = nil, serverRefusal: String? = nil
  ) {
    self.outcome = outcome
    self.appliedKind = appliedKind
    self.failure = failure
    self.cleanup = cleanup
    self.cleanupSteps = cleanupSteps
    self.terminationBlocked = terminationBlocked
    self.ownerCleanupPending = ownerCleanupPending
    self.refusal = refusal
    self.serverRefusal = serverRefusal
  }
}

public actor GitHubPullRequestMutationService {
  public typealias ReadPresentation =
    @Sendable (GitHubPullRequestID) async throws -> GitHubPullRequestPresentationIdentity
  public typealias ReadSummary =
    @Sendable (GitHubPullRequestID) async throws -> GitHubPullRequestSummary
  public typealias ReadDetail =
    @Sendable (GitHubPullRequestID) async throws -> GitHubPullRequestDetail
  public typealias ReadAuthority =
    @Sendable (GitHubPullRequestID) async throws -> GitHubPullRequestMergeAuthority
  public typealias Refresh = @Sendable (GitHubPullRequestID) async -> Void
  public typealias RunCleanup =
    @Sendable (GitHubDurableUnresolvedMutation) async -> GitHubMergeCleanupReport

  private let githubService: GitHubService
  private let coordinator: GitHubOperationCoordinator
  private let confirmations: GitHubMutationConfirmationAuthority
  private let readPresentation: ReadPresentation
  private let readSummary: ReadSummary
  private let readDetail: ReadDetail
  private let readAuthority: ReadAuthority
  private let refresh: Refresh
  private let runCleanup: RunCleanup?
  private let ownerMutation: GitHubOwnerMutationWorkflow?

  public init(
    executor: any GitHubHTTPExecuting, coordinator: GitHubOperationCoordinator,
    confirmations: GitHubMutationConfirmationAuthority = GitHubMutationConfirmationAuthority(),
    readPresentation: @escaping ReadPresentation,
    readDetail: @escaping ReadDetail,
    readAuthority: @escaping ReadAuthority,
    refresh: @escaping Refresh = { _ in },
    runCleanup: RunCleanup? = nil, timeout: TimeInterval = 30,
    ownerMutation: GitHubOwnerMutationWorkflow? = nil,
    readSummary: ReadSummary? = nil
  ) {
    self.githubService = GitHubService(executor: executor, timeout: timeout)
    self.coordinator = coordinator
    self.confirmations = confirmations
    self.readPresentation = readPresentation
    self.readSummary = readSummary ?? { try await readDetail($0).summary }
    self.readDetail = readDetail
    self.readAuthority = readAuthority
    self.refresh = refresh
    self.runCleanup = runCleanup
    self.ownerMutation = ownerMutation
  }

  public func confirmClose(
    _ binding: GitHubCloseConfirmationBinding
  ) async -> GitHubConfirmationID {
    await confirmations.issue(.close(binding))
  }

  public func confirmMerge(
    _ binding: GitHubMergeConfirmationBinding
  ) async -> GitHubConfirmationID {
    await confirmations.issue(.merge(binding))
  }

  public func close(
    _ binding: GitHubCloseConfirmationBinding, confirmationID: GitHubConfirmationID,
    localRepositoryRoot: String, operationID: String
  ) async -> GitHubPullRequestMutationResult {
    await close(binding, confirmationID: confirmationID,
      workingRepositoryID: GitRepositoryID(root: localRepositoryRoot), operationID: operationID)
  }

  public func merge(
    _ binding: GitHubMergeConfirmationBinding, confirmationID: GitHubConfirmationID,
    localRepositoryRoot: String, operationID: String
  ) async -> GitHubPullRequestMutationResult {
    await merge(binding, confirmationID: confirmationID,
      workingRepositoryID: GitRepositoryID(root: localRepositoryRoot), operationID: operationID)
  }

  public func close(
    _ binding: GitHubCloseConfirmationBinding, confirmationID: GitHubConfirmationID,
    workingRepositoryID: GitRepositoryID, operationID: String
  ) async -> GitHubPullRequestMutationResult {
    if !GitHubEnvironmentScope.contains(workingRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(workingRepositoryID) {
        await self.close(
          binding, confirmationID: confirmationID, workingRepositoryID: workingRepositoryID,
          operationID: operationID)
      }
    }
    let confirmation = await confirmations.consume(confirmationID, matching: .close(binding))
    guard confirmation == .authorized else {
      return .init(failure: .confirmationInvalid(confirmation))
    }
    let id = binding.presentation.pullRequestID
    if let ownerMutation, workingRepositoryID.endpoint == .local {
      let pullRequest = ServerGitHubMutation.PullRequest(binding.presentation)
      return await submitToOwner(
        ownerMutation, intent: .close(number: id.number, pullRequest),
        id: id, checkout: workingRepositoryID, operationID: operationID,
        validate: { try await self.closeFactsMatch(binding.presentation) })
    }
    guard let live = try? await readPresentation(id) else {
      return .init(failure: .gitHubUnreadable)
    }
    guard live == binding.presentation else { return .init(failure: .stalePresentation) }
    guard let detail = try? await readDetail(id) else { return .init(failure: .gitHubUnreadable) }
    guard Self.matches(detail.summary, binding.presentation), detail.summary.state == .open else {
      return .init(failure: .unavailable)
    }
    guard
      let record = try? GitHubDurableUnresolvedMutation(
        operationID: operationID, kind: .close, target: .pullRequest(id),
        intendedConsequence: .close, workingRepositoryID: workingRepositoryID),
      await coordinator.begin(record) == .admitted
    else { return .init(failure: .operationExcluded) }

    let result = await githubService.closePullRequest(id)
    guard result.didDispatch else {
      try? await coordinator.completeActive(record, outcome: .notApplied)
      return .init(failure: .commandNotStarted)
    }
    let outcome = await classifyClose(id)
    let finalized = await finalize(record, outcome: outcome, refusal: result.refusal)
    if outcome != .unresolved { await refresh(id) }
    return finalized
  }

  public func merge(
    _ binding: GitHubMergeConfirmationBinding, confirmationID: GitHubConfirmationID,
    workingRepositoryID: GitRepositoryID, operationID: String,
    confirmedSummary: GitHubPullRequestSummary? = nil,
    onCleanup: (@Sendable (GitHubPullRequestMutationResult) async -> Void)? = nil
  ) async -> GitHubPullRequestMutationResult {
    if !GitHubEnvironmentScope.contains(workingRepositoryID) {
      return await GitHubEnvironmentScope.withRepository(workingRepositoryID) {
        await self.merge(
          binding, confirmationID: confirmationID, workingRepositoryID: workingRepositoryID,
          operationID: operationID, confirmedSummary: confirmedSummary, onCleanup: onCleanup)
      }
    }
    let confirmation = await confirmations.consume(confirmationID, matching: .merge(binding))
    guard confirmation == .authorized else {
      return .init(failure: .confirmationInvalid(confirmation))
    }
    let id = binding.presentation.pullRequestID
    let hasCleanup = !binding.cleanup.requested.isEmpty
    let cleanup = hasCleanup ? binding.cleanup : nil
    let cleanupBindings = hasCleanup ? binding.cleanupBindings : nil
    guard let head = Self.headIdentity(binding.presentation) else {
      return .init(failure: .stalePresentation)
    }
    guard
      let authorization = binding.authorization.authority.authorization(
        selectedMethod: binding.authorization.selectedMethod),
      let intent = Self.durableMergeIntent(
        authorization: authorization, consequence: binding.consequence)
    else { return .init(failure: .operationExcluded) }
    if let ownerMutation, workingRepositoryID.endpoint == .local {
      let pullRequest = ServerGitHubMutation.PullRequest(binding.presentation)
      let method = switch authorization {
      case .ordinary(let method), .queueRequired(let method): method
      }
      let intent = ServerGitHubMutation.merge(number: id.number, .init(
        pullRequest: pullRequest, mode: binding.consequence, method: method,
        switchTarget: cleanupBindings?.switchTarget.map(ServerGitHubMutation.Ref.init),
        switchRemote: cleanupBindings?.switchRemote?.remoteName,
        switchRemoteRef: cleanupBindings?.switchRemote?.fullRef,
        deleteLocalHead: cleanupBindings?.localHead.map(ServerGitHubMutation.Ref.init),
        deleteRemoteHead: cleanupBindings?.remoteHead != nil))
      return await submitToOwner(
        ownerMutation, intent: intent, id: id, checkout: workingRepositoryID,
        operationID: operationID, cleanup: cleanup, onCleanup: onCleanup,
        validate: { try await self.finalMergeFactsMatch(binding, confirmedSummary: confirmedSummary) })
    }
    do {
      guard try await readPresentation(id) == binding.presentation,
        try await finalMergeFactsMatch(binding)
      else {
        return .init(failure: .stalePresentation)
      }
    } catch {
      return .init(failure: .gitHubUnreadable)
    }
    guard
      let record = try? GitHubDurableUnresolvedMutation(
        operationID: operationID, kind: .merge, target: .merge(id, head: head),
        intendedConsequence: .merge(intent), cleanup: cleanup,
        cleanupBindings: cleanupBindings, workingRepositoryID: workingRepositoryID),
      await coordinator.begin(record) == .admitted
    else { return .init(failure: .operationExcluded) }

    let result = await githubService.mergePullRequest(
      id,
      headObjectID: binding.presentation.headObjectID, authorization: authorization)
    guard result.didDispatch else {
      try? await coordinator.completeActive(record, outcome: .notApplied)
      return .init(failure: .commandNotStarted)
    }
    let classification = await classifyMerge(binding)
    // After a lost reply or a server error, a pull request that still reads open may yet be merged.
    let replyIsUnclear = result.outcome == .uncertain || (result.statusCode ?? 0) >= 500
    if classification.outcome == .unresolved
      || classification.outcome == .notApplied && replyIsUnclear
    {
      return await finalize(record, outcome: .unresolved)
    }
    var cleanupProgress: GitHubMergeCleanupProgress?
    var cleanupSteps: [GitHubMergeCleanupStepResult] = []
    if classification.outcome == .applied {
      await refresh(id)
      if classification.kind == .immediate, !binding.cleanup.requested.isEmpty {
        if let report = await runCleanup?(record) {
          cleanupProgress = report.progress
          cleanupSteps = report.steps
        } else {
          cleanupProgress = binding.cleanup
        }
      }
    } else {
      await refresh(id)
    }
    let finalRecord = cleanupProgress.flatMap { try? record.updatingCleanup($0) } ?? record
    do {
      if finalRecord != record {
        try await coordinator.updateActive(record, as: finalRecord)
      }
      try await coordinator.completeActive(finalRecord, outcome: classification.outcome)
    } catch {
      return .init(failure: .persistenceFailed, terminationBlocked: true)
    }
    return .init(
      outcome: classification.outcome, appliedKind: classification.kind,
      cleanup: cleanupProgress, cleanupSteps: cleanupSteps, refusal: result.refusal)
  }

  public func reconcile(_ record: GitHubDurableUnresolvedMutation) async
    -> GitHubPullRequestMutationResult
  {
    let id: GitHubPullRequestID
    let durableHead: GitHubHeadRefIdentity?
    switch (record.kind, record.target) {
    case (.close, .pullRequest(let pullRequestID)):
      id = pullRequestID
      durableHead = nil
    case (.merge, .merge(let pullRequestID, let head)):
      id = pullRequestID
      durableHead = head
    default:
      return .init(failure: .unavailable)
    }
    guard await coordinator.beginReconciliation(record) else {
      return .init(failure: .operationExcluded, terminationBlocked: true)
    }
    let classification:
      (outcome: GitHubMutationOutcome, kind: GitHubPullRequestMutationAppliedKind?)
    switch record.intendedConsequence {
    case .close:
      classification = (await classifyClose(id), nil)
    case .merge(let intent):
      guard let durableHead else {
        try? await coordinator.completeReconciliation(record, outcome: .unresolved)
        return .init(outcome: .unresolved, terminationBlocked: true)
      }
      classification = await classifyPersistedMerge(
        id, head: durableHead, intent: intent)
    case .create:
      return .init(failure: .unavailable)
    }
    guard classification.outcome != .unresolved else {
      try? await coordinator.completeReconciliation(record, outcome: .unresolved)
      return .init(outcome: .unresolved, terminationBlocked: true)
    }
    var cleanupProgress: GitHubMergeCleanupProgress?
    var cleanupSteps: [GitHubMergeCleanupStepResult] = []
    if classification.outcome == .applied, classification.kind == .immediate,
      record.cleanup?.remaining.isEmpty == false
    {
      if let report = await runCleanup?(record) {
        cleanupProgress = report.progress
        cleanupSteps = report.steps
      } else {
        cleanupProgress = record.cleanup
      }
    }
    let finalRecord = cleanupProgress.flatMap { try? record.updatingCleanup($0) } ?? record
    do {
      if finalRecord != record {
        try await coordinator.updateActive(record, as: finalRecord)
      }
      try await coordinator.completeReconciliation(
        finalRecord, outcome: classification.outcome)
    } catch {
      return .init(failure: .persistenceFailed, terminationBlocked: true)
    }
    await refresh(id)
    return .init(
      outcome: classification.outcome, appliedKind: classification.kind,
      cleanup: cleanupProgress, cleanupSteps: cleanupSteps)
  }

  private func submitToOwner(
    _ owner: GitHubOwnerMutationWorkflow, intent: ServerGitHubMutation,
    id: GitHubPullRequestID, checkout: GitRepositoryID, operationID: String,
    cleanup: GitHubMergeCleanupProgress? = nil,
    onCleanup: (@Sendable (GitHubPullRequestMutationResult) async -> Void)? = nil,
    validate: @Sendable () async throws -> Bool
  ) async -> GitHubPullRequestMutationResult {
    let followCleanup: (@Sendable (ServerGitHubMutationStatus) async -> Void)?
    if let cleanup, let onCleanup {
      followCleanup = { [refresh] receipt in
        if receipt.result != nil { await refresh(id) }
        await onCleanup(Self.ownerResult(receipt, cleanup: cleanup))
      }
    } else {
      followCleanup = nil
    }
    do {
      let receipt = try await owner.submit(
        intent, repository: id.repositoryID, checkout: checkout, operationID: operationID,
        onCleanup: followCleanup, validate: validate)
      if followCleanup != nil, receipt.isMergeCleanupPending, !Task.isCancelled {
        return .init(outcome: .applied, appliedKind: .immediate, ownerCleanupPending: true)
      }
      if receipt.result != nil { await refresh(id) }
      return Self.ownerResult(receipt, cleanup: cleanup)
    } catch ServerGitHubService.Failure.upgradeRequired {
      return .init(failure: .ownerUpgradeRequired)
    } catch GitHubOwnerMutationWorkflow.Failure.staleContext {
      return .init(failure: .stalePresentation)
    } catch is GitHubUnreadable {
      return .init(failure: .gitHubUnreadable)
    } catch GitHubOwnerMutationWorkflow.Failure.legacyExcluded,
      GitHubOwnerMutationWorkflow.Failure.pendingReceipt
    {
      return .init(failure: .ownerOperationExcluded)
    } catch ServerServiceError.remote(let code, _) where code == "busy" {
      return .init(failure: .ownerOperationExcluded)
    } catch ServerGitHubService.Failure.unconfirmed {
      return .init(outcome: .unresolved)
    } catch {
      return .init(failure: .commandNotStarted)
    }
  }

  private static func ownerResult(
    _ receipt: ServerGitHubMutationStatus, cleanup: GitHubMergeCleanupProgress?
  ) -> GitHubPullRequestMutationResult {
    let outcome = receipt.mutationOutcome
    let report = receipt.result?.outcome == .applied ? cleanup.map(receipt.cleanupReport) : nil
    return .init(
      outcome: outcome,
      appliedKind: outcome == .applied
        ? (receipt.result?.outcome == .queued ? .scheduled : .immediate) : nil,
      cleanup: report?.progress, cleanupSteps: report?.steps ?? [], refusal: receipt.gitHubRefusal,
      serverRefusal: receipt.serverRefusal)
  }

  private struct GitHubUnreadable: Error {}

  private func closeFactsMatch(
    _ presentation: GitHubPullRequestPresentationIdentity
  ) async throws -> Bool {
    guard let summary = try? await readSummary(presentation.pullRequestID) else {
      throw GitHubUnreadable()
    }
    return summary.state == .open && Self.matches(summary, presentation)
  }

  private enum MergeFact: Sendable {
    case detail(GitHubPullRequestDetail)
    case authority(GitHubPullRequestMergeAuthority)
  }

  private func finalMergeFactsMatch(
    _ binding: GitHubMergeConfirmationBinding, confirmedSummary: GitHubPullRequestSummary? = nil
  ) async throws -> Bool {
    let id = binding.presentation.pullRequestID
    do {
      return try await withThrowingTaskGroup(of: MergeFact.self) { group in
        group.addTask { [readDetail] in .detail(try await readDetail(id)) }
        group.addTask { [readAuthority] in .authority(try await readAuthority(id)) }
        var detail: GitHubPullRequestDetail?
        var authority: GitHubPullRequestMergeAuthority?
        for try await fact in group {
          switch fact {
          case .detail(let live):
            // The check list and the merge state may move between reads; `authorize` below
            // requires a clean one where it gates the merge.
            guard confirmedSummary.map({ $0 == live.summary }) ?? true,
              Self.matches(live.summary, binding.presentation),
              live.checks.counts == binding.checks.counts,
              live.checks.headObjectID == binding.checks.headObjectID
            else {
              group.cancelAll()
              return false
            }
            detail = live
          case .authority(let live):
            guard live == binding.authorization.authority else {
              group.cancelAll()
              return false
            }
            authority = live
          }
        }
        guard let detail, let authority else { return false }
        return GitHubPullRequestMergePolicy.authorize(
          detail: detail, authority: authority,
          selectedMethod: binding.authorization.selectedMethod,
          consequence: binding.consequence) == binding.authorization
      }
    } catch {
      throw GitHubUnreadable()
    }
  }

  private static func matches(
    _ summary: GitHubPullRequestSummary,
    _ presentation: GitHubPullRequestPresentationIdentity
  ) -> Bool {
    summary.id == presentation.pullRequestID && summary.title == presentation.title
      && summary.baseRefName == presentation.baseRefName
      && summary.headRefName == presentation.headRefName
      && summary.headRepositoryID == presentation.headRepositoryID
      && summary.headObjectID == presentation.headObjectID
  }

  private func classifyClose(_ id: GitHubPullRequestID) async -> GitHubMutationOutcome {
    guard let detail = try? await readDetail(id) else { return .unresolved }
    return detail.summary.state == .closed ? .applied : .notApplied
  }

  private func classifyMerge(_ binding: GitHubMergeConfirmationBinding) async
    -> (outcome: GitHubMutationOutcome, kind: GitHubPullRequestMutationAppliedKind?)
  {
    let id = binding.presentation.pullRequestID
    guard let detail = try? await readDetail(id) else { return (.unresolved, nil) }
    guard Self.matchesHead(detail.summary, binding.presentation) else {
      return (.notApplied, nil)
    }
    if detail.summary.state == .merged { return (.applied, .immediate) }
    guard detail.summary.state == .open || detail.summary.state == .closed else {
      return (.unresolved, nil)
    }
    guard binding.consequence == .deferred, detail.summary.state == .open else {
      return (.notApplied, nil)
    }
    guard
      case .queueRequired(let confirmedMethod, _, _, _) =
        binding.authorization.authority.mode
    else { return (.notApplied, nil) }
    guard let authority = try? await readAuthority(id) else { return (.unresolved, nil) }
    return Self.classifyScheduledMerge(authority, confirmedMethod: confirmedMethod)
  }

  private func classifyPersistedMerge(
    _ id: GitHubPullRequestID, head: GitHubHeadRefIdentity,
    intent: GitHubDurableMergeIntent
  ) async -> (outcome: GitHubMutationOutcome, kind: GitHubPullRequestMutationAppliedKind?) {
    guard let detail = try? await readDetail(id) else { return (.unresolved, nil) }
    guard Self.matchesHead(detail.summary, head) else { return (.notApplied, nil) }
    if detail.summary.state == .merged { return (.applied, .immediate) }
    guard detail.summary.state == .open || detail.summary.state == .closed else {
      return (.unresolved, nil)
    }
    guard case .deferred(let confirmedMethod) = intent, detail.summary.state == .open else {
      return (.notApplied, nil)
    }
    guard let authority = try? await readAuthority(id) else { return (.unresolved, nil) }
    return Self.classifyScheduledMerge(authority, confirmedMethod: confirmedMethod)
  }

  private static func durableMergeIntent(
    authorization: GitHubMergeAuthorization, consequence: GitHubMergeConsequence
  ) -> GitHubDurableMergeIntent? {
    switch (authorization, consequence) {
    case (.ordinary, .immediate): .immediate
    case (.queueRequired(let method), .deferred): .deferred(method: method)
    default: nil
    }
  }

  private static func classifyScheduledMerge(
    _ authority: GitHubPullRequestMergeAuthority, confirmedMethod: GitHubMergeMethod
  ) -> (outcome: GitHubMutationOutcome, kind: GitHubPullRequestMutationAppliedKind?) {
    guard
      case .queueRequired(let method, let capability, let entry, let autoMerge) =
        authority.mode
    else { return (.notApplied, nil) }
    guard method == confirmedMethod else { return (.notApplied, nil) }
    switch capability {
    case .alreadyQueued:
      guard entry?.status != .unknown,
        entry != nil || autoMerge?.method == confirmedMethod
      else { return (.unresolved, nil) }
      return (.applied, .scheduled)
    case .canEnqueue:
      return (.notApplied, nil)
    case .unavailable, .unknown:
      return (.unresolved, nil)
    }
  }

  private static func headIdentity(
    _ presentation: GitHubPullRequestPresentationIdentity
  ) -> GitHubHeadRefIdentity? {
    guard let repositoryID = presentation.headRepositoryID else { return nil }
    return try? GitHubHeadRefIdentity(
      repositoryID: repositoryID, fullRef: "refs/heads/\(presentation.headRefName)",
      objectID: presentation.headObjectID)
  }

  private static func matchesHead(
    _ summary: GitHubPullRequestSummary,
    _ presentation: GitHubPullRequestPresentationIdentity
  ) -> Bool {
    guard let expected = headIdentity(presentation) else { return false }
    return matchesHead(summary, expected)
  }

  private static func matchesHead(
    _ summary: GitHubPullRequestSummary, _ expected: GitHubHeadRefIdentity
  ) -> Bool {
    summary.headRepositoryID == expected.repositoryID
      && "refs/heads/\(summary.headRefName)" == expected.fullRef
      && summary.headObjectID == expected.objectID
  }

  private func finalize(
    _ record: GitHubDurableUnresolvedMutation, outcome: GitHubMutationOutcome,
    refusal: String? = nil
  ) async -> GitHubPullRequestMutationResult {
    do {
      if outcome == .unresolved {
        try await coordinator.markUnresolved(record)
      } else {
        try await coordinator.completeActive(record, outcome: outcome)
      }
      return .init(
        outcome: outcome, terminationBlocked: outcome == .unresolved, refusal: refusal)
    } catch {
      return .init(failure: .persistenceFailed, terminationBlocked: true)
    }
  }
}
