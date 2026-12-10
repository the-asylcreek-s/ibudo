import Foundation
import IbudoCore
import os

public actor GitHubOwnerMutationWorkflow {
  private static let pollIntervalForTestingLock = OSAllocatedUnfairLock<Duration?>(
    initialState: nil)
  public static var pollIntervalForTesting: Duration? {
    get { pollIntervalForTestingLock.withLock { $0 } }
    set { pollIntervalForTestingLock.withLock { $0 = newValue } }
  }
  public enum Failure: Error, Equatable, Sendable {
    case legacyExcluded
    case pendingReceipt
    case staleContext
  }

  public typealias Client = @Sendable (GitRepositoryID) async throws -> ServerGitHubService
  private let client: Client
  private let coordinator: GitHubOperationCoordinator
  private let reconcile: @Sendable (GitHubDurableUnresolvedMutation) async -> Void

  private struct Attempt {
    let owner: ServerGitHubService
    let operationID: String
    let checkout: GitRepositoryID
    let intent: ServerGitHubMutation
  }

  private var pending: [GitHubRepositoryID: Attempt] = [:]
  private var submitting: Set<GitHubRepositoryID> = []
  private var admitted: Set<String> = []
  private var cleanupWaits: [String: Task<Void, Never>] = [:]
  private var waits: [String: Task<ServerGitHubMutationStatus, Never>] = [:]

  public init(
    client: @escaping Client, coordinator: GitHubOperationCoordinator,
    reconcile: @escaping @Sendable (GitHubDurableUnresolvedMutation) async -> Void
  ) {
    self.client = client
    self.coordinator = coordinator
    self.reconcile = reconcile
  }

  func drainLegacy(_ repository: GitHubRepositoryID) async throws {
    try await coordinator.restoreUnresolved()
    if case .reconcile(let record) = await coordinator.syncDisposition(for: repository) {
      await reconcile(record)
    }
    guard await coordinator.syncDisposition(for: repository) == .ordinary else {
      throw Failure.legacyExcluded
    }
  }

  func submit(
    _ intent: ServerGitHubMutation, repository: GitHubRepositoryID,
    checkout: GitRepositoryID, operationID: String,
    onCleanup: (@Sendable (ServerGitHubMutationStatus) async -> Void)? = nil,
    validate: @Sendable () async throws -> Bool = { true }
  ) async throws -> ServerGitHubMutationStatus {
    guard submitting.insert(repository).inserted else { throw Failure.pendingReceipt }
    defer { submitting.remove(repository) }
    let attempt: Attempt
    if let previous = pending[repository], cleanupWaits[previous.operationID] != nil {
      throw Failure.pendingReceipt
    }
    if let previous = pending[repository], previous.checkout == checkout, previous.intent == intent
    {
      try await drainLegacy(repository)
      // Replay the acknowledged user intent to the same installation. The owner
      // returns the original receipt or validates the original guards before dispatch.
      attempt = previous
    } else {
      if let previous = pending[repository] {
        do {
          let status = try await previous.owner.complete(previous.operationID)
          guard status.result != nil else { throw Failure.pendingReceipt }
        } catch ServerServiceError.remote(let code, _) where code == "unknown_operation" {
          // The pinned owner replied that it has no receipt for this operation.
        } catch {
          throw Failure.pendingReceipt
        }
        pending[repository] = nil
      }
      let owner = try await GitHubMergeTiming.read("owner_pin") { try await client(checkout) }
      try owner.requireJournal()
      try await drainLegacy(repository)
      guard try await validate() else { throw Failure.staleContext }
      try Task.checkCancellation()
      attempt = Attempt(owner: owner, operationID: operationID, checkout: checkout, intent: intent)
    }

    await releaseCallerLease(checkout: checkout, owner: attempt.owner)
    try Task.checkCancellation()
    let status: ServerGitHubMutationStatus
    do {
      status = try await attempt.owner.begin(
        attempt.intent, repository: repository, operationID: attempt.operationID)
    } catch ServerGitHubService.Failure.unconfirmed(let owner, let id) {
      pending[repository] = attempt
      throw ServerGitHubService.Failure.unconfirmed(owner: owner, operationID: id)
    }

    admitted.insert(operationID)
    let task = Task {
      await wait(status, stopAtCleanup: onCleanup != nil) {
        try await attempt.owner.complete(attempt.operationID)
      }
    }
    waits[operationID] = task
    let receipt = await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
    waits[operationID] = nil
    pending[repository] = receipt.result == nil ? attempt : nil
    if let onCleanup, receipt.isMergeCleanupPending, !Task.isCancelled, !task.isCancelled {
      cleanupWaits[attempt.operationID] = Task {
        let final = await followCleanup(receipt) {
          try await attempt.owner.complete(attempt.operationID)
        }
        GitHubMergeTiming.current?.markOwnerPhase(final)
        cleanupWaits[attempt.operationID] = nil
        if final.result != nil { pending[repository] = nil }
        if !Task.isCancelled { await onCleanup(final) }
      }
    }
    return receipt
  }

  public func hasPending(_ repository: GitHubRepositoryID, checkout: GitRepositoryID) -> Bool {
    pending[repository]?.checkout == checkout
  }

  public func isAdmitted(_ operationID: String) -> Bool {
    admitted.contains(operationID)
  }

  public func forgetAdmission(_ operationID: String) {
    admitted.remove(operationID)
  }

  public func cancelWaits() {
    for wait in waits.values { wait.cancel() }
    for wait in cleanupWaits.values { wait.cancel() }
  }

  public func listUnfinished(checkout: GitRepositoryID) async throws
    -> [ServerGitHubMutationStatus]
  {
    try await client(checkout).listUnfinished()
  }

  public func recover(
    _ operationID: String, checkout: GitRepositoryID
  ) async throws -> ServerGitHubMutationStatus {
    let owner = try await client(checkout)
    await releaseCallerLease(checkout: checkout, owner: owner)
    let status = try await owner.recover(operationID)
    // Recovery can use another checkout in the repository. Complete is scoped
    // to the original checkout, so follow recovery through the repository list.
    return await wait(status) {
      let unfinished = try await owner.listUnfinished()
      if let current = unfinished.first(where: { $0.operationID == operationID }) {
        return current
      }
      // A receipt from another checkout is available through recover.
      return try await owner.recover(operationID)
    }
  }

  /// The owner's worker takes its own lease on the checkout and rechecks the
  /// mutation guards, so a lease this task holds would only make it refuse.
  private func releaseCallerLease(checkout: GitRepositoryID, owner: ServerGitHubService) async {
    guard let scope = ServerGitOperationScope.current, scope.binding.repositoryID == checkout,
      scope.binding.identity.serverID == owner.ownerIdentity.serverID
    else { return }
    await scope.releaseLease()
  }

  /// The sheet is already gone, so only the receipt can trigger the refresh and
  /// cleanup report. Keep reading through connection failures until it arrives.
  private func followCleanup(
    _ initial: ServerGitHubMutationStatus,
    read: () async throws -> ServerGitHubMutationStatus
  ) async -> ServerGitHubMutationStatus {
    var status = initial
    // A fresh read also catches a worker that finished after `initial` was read.
    var fresh = false
    while status.result == nil, !fresh || status.running, !Task.isCancelled {
      do {
        if fresh { try await Task.sleep(for: Self.pollIntervalForTesting ?? .milliseconds(250)) }
        status = try await read()
        fresh = true
        await GitHubMergeTiming.reportProgress(status)
      } catch ServerServiceError.timeout, ServerServiceError.disconnected,
        ServerServiceError.transport
      {
        try? await Task.sleep(for: Self.pollIntervalForTesting ?? .seconds(1))
      } catch {
        return status
      }
    }
    return status
  }

  private func wait(
    _ initial: ServerGitHubMutationStatus, stopAtCleanup: Bool = false,
    read: () async throws -> ServerGitHubMutationStatus
  ) async -> ServerGitHubMutationStatus {
    var status = initial
    GitHubMergeTiming.current?.markOwnerPhase(status)
    await GitHubMergeTiming.reportProgress(status)
    while status.running && status.result == nil && !(stopAtCleanup && status.isMergeCleanupPending)
    {
      do {
        try await Task.sleep(for: Self.pollIntervalForTesting ?? .milliseconds(250))
        let previous = status.phase
        status = try await read()
        if status.phase != previous {
          GitHubMergeTiming.current?.markOwnerPhase(status)
          await GitHubMergeTiming.reportProgress(status)
        }
      } catch {
        return status
      }
    }
    return status
  }
}

extension ServerGitHubMutationStatus {
  var isMergeCleanupPending: Bool {
    kind == .merge && phase == "cleanup_pending" && result == nil
  }

  var mutationOutcome: GitHubMutationOutcome {
    switch result?.outcome {
    case .applied, .queued: .applied
    case .notApplied: .notApplied
    case nil: .unresolved
    }
  }

  func cleanupReport(
    for requested: GitHubMergeCleanupProgress
  ) -> GitHubMergeCleanupReport {
    let completed = requested.requested.filter { step in
      switch step {
      case .switchBranch: cleanupCompleted & 1 != 0
      case .deleteLocalHead: cleanupCompleted & 2 != 0
      case .deleteRemoteHead: cleanupCompleted & 4 != 0
      }
    }
    let progress =
      (try? GitHubMergeCleanupProgress(
        requested: requested.requested, completed: completed)) ?? requested
    let steps = requested.requested.map { step in
      let issue = result?.cleanupIssues?.first { $0.step == step }
      return GitHubMergeCleanupStepResult(
        step: step, status: completed.contains(step) ? .completed : (issue?.status ?? .failed),
        message: issue?.message, diagnosticCode: issue?.code)
    }
    return GitHubMergeCleanupReport(progress: progress, steps: steps)
  }
}

extension ServerGitHubMutation.PullRequest {
  init(_ presentation: GitHubPullRequestPresentationIdentity) {
    self.init(
      baseRef: "refs/heads/\(presentation.baseRefName)",
      headRepository: presentation.headRepositoryID?.nameWithOwner,
      head: .init(
        fullRef: "refs/heads/\(presentation.headRefName)",
        objectID: presentation.headObjectID.rawValue))
  }
}

extension ServerGitHubMutation.Ref {
  init(_ identity: GitHubLocalRefIdentity) {
    self.init(fullRef: identity.fullRef, objectID: identity.objectID.rawValue)
  }
}
