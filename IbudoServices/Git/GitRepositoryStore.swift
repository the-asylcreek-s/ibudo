import Foundation
import IbudoCore
import IbudoDiagnostics

public struct GitRepositoryPendingRefresh: Sendable, Codable, Equatable {
  public let requestID: GitRequestID
  public let refreshGeneration: Int
  public let startedAt: Date

  public init(requestID: GitRequestID, refreshGeneration: Int, startedAt: Date) {
    self.requestID = requestID
    self.refreshGeneration = refreshGeneration
    self.startedAt = startedAt
  }
}

public struct GitRepositoryStoreFreshness: Sendable, Codable, Equatable {
  public let refreshStartedAt: Date?
  public let refreshSucceededAt: Date?
  public let refreshFailedAt: Date?
  public let staleResultDiscardedAt: Date?
  public let lastKnownGoodUpdatedAt: Date?
  public let lastKnownGoodAge: TimeInterval?

  public init(
    refreshStartedAt: Date? = nil,
    refreshSucceededAt: Date? = nil,
    refreshFailedAt: Date? = nil,
    staleResultDiscardedAt: Date? = nil,
    lastKnownGoodUpdatedAt: Date? = nil,
    lastKnownGoodAge: TimeInterval? = nil
  ) {
    self.refreshStartedAt = refreshStartedAt
    self.refreshSucceededAt = refreshSucceededAt
    self.refreshFailedAt = refreshFailedAt
    self.staleResultDiscardedAt = staleResultDiscardedAt
    self.lastKnownGoodUpdatedAt = lastKnownGoodUpdatedAt
    self.lastKnownGoodAge = lastKnownGoodAge
  }

  func recordingStart(at date: Date) -> GitRepositoryStoreFreshness {
    GitRepositoryStoreFreshness(
      refreshStartedAt: date,
      refreshSucceededAt: refreshSucceededAt,
      refreshFailedAt: refreshFailedAt,
      staleResultDiscardedAt: staleResultDiscardedAt,
      lastKnownGoodUpdatedAt: lastKnownGoodUpdatedAt,
      lastKnownGoodAge: age(from: lastKnownGoodUpdatedAt, to: date)
    )
  }

  func recordingSuccess(at date: Date) -> GitRepositoryStoreFreshness {
    GitRepositoryStoreFreshness(
      refreshStartedAt: refreshStartedAt,
      refreshSucceededAt: date,
      refreshFailedAt: refreshFailedAt,
      staleResultDiscardedAt: staleResultDiscardedAt,
      lastKnownGoodUpdatedAt: date,
      lastKnownGoodAge: 0
    )
  }

  func recordingFailure(at date: Date) -> GitRepositoryStoreFreshness {
    GitRepositoryStoreFreshness(
      refreshStartedAt: refreshStartedAt,
      refreshSucceededAt: refreshSucceededAt,
      refreshFailedAt: date,
      staleResultDiscardedAt: staleResultDiscardedAt,
      lastKnownGoodUpdatedAt: lastKnownGoodUpdatedAt,
      lastKnownGoodAge: age(from: lastKnownGoodUpdatedAt, to: date)
    )
  }

  func recordingStaleDiscard(at date: Date) -> GitRepositoryStoreFreshness {
    GitRepositoryStoreFreshness(
      refreshStartedAt: refreshStartedAt,
      refreshSucceededAt: refreshSucceededAt,
      refreshFailedAt: refreshFailedAt,
      staleResultDiscardedAt: date,
      lastKnownGoodUpdatedAt: lastKnownGoodUpdatedAt,
      lastKnownGoodAge: age(from: lastKnownGoodUpdatedAt, to: date)
    )
  }

  private func age(from date: Date?, to now: Date) -> TimeInterval? {
    date.map { now.timeIntervalSince($0) }
  }
}

public struct GitRepositoryStoreModel: Sendable, Codable, Equatable {
  public let repoRoot: String
  public let currentSnapshot: GitRepositorySnapshot
  public let lastKnownGoodSnapshot: GitRepositorySnapshot?
  public let freshness: GitRepositoryStoreFreshness
  public let refreshGeneration: Int
  public let pendingRefreshes: [GitRepositoryPendingRefresh]
  public let pendingOperations: [GitPendingOperation]
  public let lastError: GitContractError?

  public init(
    repoRoot: String,
    currentSnapshot: GitRepositorySnapshot,
    lastKnownGoodSnapshot: GitRepositorySnapshot? = nil,
    freshness: GitRepositoryStoreFreshness = GitRepositoryStoreFreshness(),
    refreshGeneration: Int = 0,
    pendingRefreshes: [GitRepositoryPendingRefresh] = [],
    pendingOperations: [GitPendingOperation] = [],
    lastError: GitContractError? = nil
  ) {
    self.repoRoot = repoRoot
    self.currentSnapshot = currentSnapshot
    self.lastKnownGoodSnapshot = lastKnownGoodSnapshot
    self.freshness = freshness
    self.refreshGeneration = refreshGeneration
    self.pendingRefreshes = pendingRefreshes
    self.pendingOperations = pendingOperations
    self.lastError = lastError
  }
}

public struct GitRepositoryRefreshOutcome: Sendable, Equatable {
  public let request: GitRefreshRequest
  public let snapshot: GitRepositorySnapshot?
  public let model: GitRepositoryStoreModel?
  public let error: GitContractError?

  public init(
    request: GitRefreshRequest,
    snapshot: GitRepositorySnapshot?,
    model: GitRepositoryStoreModel?,
    error: GitContractError?
  ) {
    self.request = request
    self.snapshot = snapshot
    self.model = model
    self.error = error
  }
}

public actor GitRepositoryStore {
  public typealias Clock = @Sendable () -> Date
  public typealias RequestIDGenerator = @Sendable () -> GitRequestID

  private var modelsByRoot: [String: GitRepositoryStoreModel] = [:]
  private let traceRecorder: AsyncServiceTraceRecorder?
  private let clock: Clock
  private let requestIDGenerator: RequestIDGenerator
  private let staleAfter: TimeInterval

  public init(
    traceRecorder: AsyncServiceTraceRecorder? = nil,
    clock: @escaping Clock = { Date() },
    requestIDGenerator: @escaping RequestIDGenerator = { GitRequestID(UUID().uuidString) },
    staleAfter: TimeInterval = 10
  ) {
    self.traceRecorder = traceRecorder
    self.clock = clock
    self.requestIDGenerator = requestIDGenerator
    self.staleAfter = staleAfter
  }

  public func beginRefresh(
    repoRoot: String,
    operationID: GitOperationID? = nil,
    workspaceID: WorkspaceID? = nil,
    workspaceTabID: WorkspaceTabID? = nil,
    paneContentID: PaneContentID? = nil,
    panelMode: String? = nil,
    diffSource: String? = nil
  ) -> GitRefreshRequest {
    let normalizedRoot = Self.normalizedRepoRoot(repoRoot)
    let now = clock()
    let existing = modelsByRoot[normalizedRoot] ?? Self.initialModel(repoRoot: normalizedRoot)
    let generation = existing.refreshGeneration + 1
    let requestID = requestIDGenerator()
    let pendingRefresh = GitRepositoryPendingRefresh(
      requestID: requestID,
      refreshGeneration: generation,
      startedAt: now
    )
    let pendingOperations = operationID.map {
      GitPendingOperation(
        id: $0,
        family: .refresh,
        requestID: requestID,
        repoRoot: normalizedRoot,
        startedAt: now,
        retrySuitability: .retryable
      )
    }.map { [$0] } ?? []
    modelsByRoot[normalizedRoot] = GitRepositoryStoreModel(
      repoRoot: normalizedRoot,
      currentSnapshot: existing.currentSnapshot,
      lastKnownGoodSnapshot: existing.lastKnownGoodSnapshot,
      freshness: existing.freshness.recordingStart(at: now),
      refreshGeneration: generation,
      pendingRefreshes: existing.pendingRefreshes + [pendingRefresh],
      pendingOperations: existing.pendingOperations + pendingOperations,
      lastError: existing.lastError
    )

    return GitRefreshRequest(
      repoRoot: normalizedRoot,
      requestID: requestID,
      refreshGeneration: generation,
      operationID: operationID,
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      paneContentID: paneContentID,
      panelMode: panelMode,
      diffSource: diffSource
    )
  }

  public func completeRefresh(
    request: GitRefreshRequest,
    result: Result<GitRepositorySnapshot, GitContractError>
  ) -> GitRepositoryRefreshOutcome {
    let normalizedRoot = Self.normalizedRepoRoot(request.repoRoot)
    guard var model = modelsByRoot[normalizedRoot] else {
      return staleOutcome(request: request, model: nil, reason: "repo_mismatch")
    }
    guard model.refreshGeneration == request.refreshGeneration else {
      let next = modelRecordingStaleDiscard(model, request: request)
      modelsByRoot[normalizedRoot] = next
      return staleOutcome(request: request, model: next, reason: "generation_mismatch")
    }
    guard model.pendingRefreshes.contains(where: {
      $0.requestID == request.requestID && $0.refreshGeneration == request.refreshGeneration
    }) else {
      return staleOutcome(request: request, model: model, reason: "refresh_not_pending")
    }

    switch result {
    case .success(let snapshot):
      let snapshotRoot = Self.normalizedRepoRoot(snapshot.repositoryID.root)
      guard snapshotRoot == normalizedRoot else {
        let next = modelRecordingStaleDiscard(model, request: request)
        modelsByRoot[normalizedRoot] = next
        return staleOutcome(request: request, model: next, reason: "repo_mismatch")
      }
      let now = clock()
      let freshSnapshot = Self.snapshot(
        snapshot,
        repoRoot: normalizedRoot,
        freshness: GitCacheFreshness(updatedAt: now, staleAfter: staleAfter),
        pendingOperations: model.pendingOperations.removingRequest(request.requestID)
      )
      model = GitRepositoryStoreModel(
        repoRoot: normalizedRoot,
        currentSnapshot: freshSnapshot,
        lastKnownGoodSnapshot: freshSnapshot,
        freshness: model.freshness.recordingSuccess(at: now),
        refreshGeneration: model.refreshGeneration,
        pendingRefreshes: model.pendingRefreshes.removingRequest(request.requestID),
        pendingOperations: freshSnapshot.pendingOperations,
        lastError: nil
      )
      modelsByRoot[normalizedRoot] = model
      return GitRepositoryRefreshOutcome(request: request, snapshot: freshSnapshot, model: model, error: nil)
    case .failure(let error):
      let now = clock()
      let pendingOperations = model.pendingOperations.removingRequest(request.requestID)
      let currentSnapshot = Self.confirmedUnavailable(error)
        ? Self.unavailableSnapshot(
          repoRoot: normalizedRoot,
          error: error,
          now: now,
          pendingOperations: pendingOperations
        )
        : Self.snapshot(
          model.currentSnapshot,
          repoRoot: normalizedRoot,
          freshness: model.currentSnapshot.cacheFreshness,
          pendingOperations: pendingOperations
        )
      model = GitRepositoryStoreModel(
        repoRoot: normalizedRoot,
        currentSnapshot: currentSnapshot,
        lastKnownGoodSnapshot: model.lastKnownGoodSnapshot,
        freshness: model.freshness.recordingFailure(at: now),
        refreshGeneration: model.refreshGeneration,
        pendingRefreshes: model.pendingRefreshes.removingRequest(request.requestID),
        pendingOperations: pendingOperations,
        lastError: error
      )
      modelsByRoot[normalizedRoot] = model
      return GitRepositoryRefreshOutcome(request: request, snapshot: currentSnapshot, model: model, error: error)
    }
  }

  public func model(for repoRoot: String) -> GitRepositoryStoreModel? {
    modelsByRoot[Self.normalizedRepoRoot(repoRoot)]
  }

  public func models() -> [GitRepositoryStoreModel] {
    modelsByRoot.keys.sorted().compactMap { modelsByRoot[$0] }
  }

  public func recordPendingOperation(_ operation: GitPendingOperation) {
    guard let repoRoot = operation.repoRoot else { return }
    let normalizedRoot = Self.normalizedRepoRoot(repoRoot)
    let normalizedOperation = operation.normalized(repoRoot: normalizedRoot)
    let existing = modelsByRoot[normalizedRoot] ?? Self.initialModel(repoRoot: normalizedRoot)
    let pendingOperations = existing.pendingOperations.replacing(normalizedOperation)
    let currentSnapshot = Self.snapshot(
      existing.currentSnapshot,
      repoRoot: normalizedRoot,
      freshness: existing.currentSnapshot.cacheFreshness,
      pendingOperations: pendingOperations
    )
    modelsByRoot[normalizedRoot] = GitRepositoryStoreModel(
      repoRoot: normalizedRoot,
      currentSnapshot: currentSnapshot,
      lastKnownGoodSnapshot: existing.lastKnownGoodSnapshot,
      freshness: existing.freshness,
      refreshGeneration: existing.refreshGeneration,
      pendingRefreshes: existing.pendingRefreshes,
      pendingOperations: pendingOperations,
      lastError: existing.lastError
    )
  }

  public func clearPendingOperation(_ operation: GitPendingOperation) {
    guard let repoRoot = operation.repoRoot else { return }
    let normalizedRoot = Self.normalizedRepoRoot(repoRoot)
    guard let existing = modelsByRoot[normalizedRoot] else { return }
    let normalizedOperation = operation.normalized(repoRoot: normalizedRoot)
    let pendingOperations = existing.pendingOperations.removingPendingOperation(normalizedOperation)
    let currentSnapshot = Self.snapshot(
      existing.currentSnapshot,
      repoRoot: normalizedRoot,
      freshness: existing.currentSnapshot.cacheFreshness,
      pendingOperations: pendingOperations
    )
    modelsByRoot[normalizedRoot] = GitRepositoryStoreModel(
      repoRoot: normalizedRoot,
      currentSnapshot: currentSnapshot,
      lastKnownGoodSnapshot: existing.lastKnownGoodSnapshot,
      freshness: existing.freshness,
      refreshGeneration: existing.refreshGeneration,
      pendingRefreshes: existing.pendingRefreshes,
      pendingOperations: pendingOperations,
      lastError: existing.lastError
    )
  }

  private func modelRecordingStaleDiscard(
    _ model: GitRepositoryStoreModel,
    request: GitRefreshRequest
  ) -> GitRepositoryStoreModel {
    let now = clock()
    return GitRepositoryStoreModel(
      repoRoot: model.repoRoot,
      currentSnapshot: model.currentSnapshot,
      lastKnownGoodSnapshot: model.lastKnownGoodSnapshot,
      freshness: model.freshness.recordingStaleDiscard(at: now),
      refreshGeneration: model.refreshGeneration,
      pendingRefreshes: model.pendingRefreshes.removingRequest(request.requestID),
      pendingOperations: model.pendingOperations.removingRequest(request.requestID),
      lastError: model.lastError
    )
  }

  private func staleOutcome(
    request: GitRefreshRequest,
    model: GitRepositoryStoreModel?,
    reason: String
  ) -> GitRepositoryRefreshOutcome {
    let normalizedRoot = Self.normalizedRepoRoot(request.repoRoot)
    let error = GitErrorClassifier.staleResult(
      repoRoot: normalizedRoot,
      operationFamily: .refresh,
      message: "Discarded stale Git refresh result."
    )
    if let traceRecorder {
      let span = traceRecorder.startServiceSpan(
        name: "git.repository.refresh",
        taskID: request.requestID.rawValue
      )
      traceRecorder.recordStaleResultDiscarded(span: span, reason: reason)
      span.finish(status: .cancelled)
    }
    return GitRepositoryRefreshOutcome(request: request, snapshot: model?.currentSnapshot, model: model, error: error)
  }

  private static func initialModel(repoRoot: String) -> GitRepositoryStoreModel {
    let snapshot = GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: repoRoot),
      displayName: displayName(for: repoRoot),
      availability: GitRepositoryAvailability(state: .unavailable)
    )
    return GitRepositoryStoreModel(repoRoot: repoRoot, currentSnapshot: snapshot)
  }

  private static func normalizedRepoRoot(_ repoRoot: String) -> String {
    GitRepositoryPath.canonicalRoot(repoRoot)
  }

  private static func displayName(for repoRoot: String) -> String {
    URL(fileURLWithPath: repoRoot).lastPathComponent
  }

  private static func snapshot(
    _ snapshot: GitRepositorySnapshot,
    repoRoot: String,
    freshness: GitCacheFreshness?,
    pendingOperations: [GitPendingOperation]
  ) -> GitRepositorySnapshot {
    GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: repoRoot),
      displayName: snapshot.displayName,
      branch: snapshot.branch,
      workingTree: snapshot.workingTree,
      recentHistory: snapshot.recentHistory,
      stashes: snapshot.stashes,
      availability: snapshot.availability,
      cacheFreshness: freshness,
      pendingOperations: pendingOperations
    )
  }

  private static func unavailableSnapshot(
    repoRoot: String,
    error: GitContractError,
    now: Date,
    pendingOperations: [GitPendingOperation]
  ) -> GitRepositorySnapshot {
    GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: repoRoot),
      displayName: displayName(for: repoRoot),
      availability: GitRepositoryAvailability(
        state: .unavailable,
        reason: GitErrorClassifier.availabilityReason(for: error)
      ),
      cacheFreshness: GitCacheFreshness(updatedAt: now, staleAfter: 0),
      pendingOperations: pendingOperations
    )
  }

  private static func confirmedUnavailable(_ error: GitContractError) -> Bool {
    switch error.code {
    case .gitUnavailable, .pathNotAbsolute, .pathMissing, .notARepository, .repoUnavailable, .remoteGitUnavailable:
      return true
    case .commandFailed, .parseFailed, .timeout, .cancelled, .staleResult, .operationBusy:
      return false
    }
  }
}

private extension Array where Element == GitRepositoryPendingRefresh {
  func removingRequest(_ requestID: GitRequestID) -> [GitRepositoryPendingRefresh] {
    filter { $0.requestID != requestID }
  }
}

private extension Array where Element == GitPendingOperation {
  func removingRequest(_ requestID: GitRequestID) -> [GitPendingOperation] {
    filter { $0.requestID != requestID }
  }

  func removingOperation(_ operationID: GitOperationID) -> [GitPendingOperation] {
    filter { $0.id != operationID }
  }

  func removingPendingOperation(_ operation: GitPendingOperation) -> [GitPendingOperation] {
    filter { $0 != operation }
  }

  func replacing(_ operation: GitPendingOperation) -> [GitPendingOperation] {
    removingOperation(operation.id) + [operation]
  }
}

private extension GitPendingOperation {
  func normalized(repoRoot: String) -> GitPendingOperation {
    GitPendingOperation(
      id: id,
      family: family,
      requestID: requestID,
      repoRoot: repoRoot,
      startedAt: startedAt,
      retrySuitability: retrySuitability
    )
  }
}
