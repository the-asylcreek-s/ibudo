import Foundation
import IbudoCore
import IbudoDiagnostics

public struct GitRepositoryPendingRefresh: Sendable, Codable, Equatable {
  public let requestID: GitRequestID
  public let refreshGeneration: Int
  public let startedAt: Date
  public let slices: Set<GitRepositoryRefreshSlice>
  public let sliceGenerations: [GitRepositoryRefreshSlice: Int]

  public init(
    requestID: GitRequestID,
    refreshGeneration: Int,
    startedAt: Date,
    slices: Set<GitRepositoryRefreshSlice> = Set(GitRepositoryRefreshSlice.allCases),
    sliceGenerations: [GitRepositoryRefreshSlice: Int] = [:]
  ) {
    self.requestID = requestID
    self.refreshGeneration = refreshGeneration
    self.startedAt = startedAt
    self.slices = slices
    self.sliceGenerations = sliceGenerations
  }
}

public enum GitRepositorySliceRefreshPhase: String, Sendable, Codable, Equatable {
  case idle
  case loading
  case revalidating
  case failed
}

public struct GitRepositorySliceRefreshState: Sendable, Codable, Equatable {
  public let state: GitRepositorySliceRefreshPhase
  public let refreshGeneration: Int
  public let freshness: GitRepositoryStoreFreshness
  public let lastError: GitContractError?

  public init(
    state: GitRepositorySliceRefreshPhase = .idle,
    refreshGeneration: Int = 0,
    freshness: GitRepositoryStoreFreshness = GitRepositoryStoreFreshness(),
    lastError: GitContractError? = nil
  ) {
    self.state = state
    self.refreshGeneration = refreshGeneration
    self.freshness = freshness
    self.lastError = lastError
  }

  public var hasSuccessfulValue: Bool {
    freshness.lastKnownGoodUpdatedAt != nil
  }

  func recordingStart(at date: Date) -> GitRepositorySliceRefreshState {
    GitRepositorySliceRefreshState(
      state: hasSuccessfulValue ? .revalidating : .loading,
      refreshGeneration: refreshGeneration + 1,
      freshness: freshness.recordingStart(at: date),
      lastError: lastError
    )
  }

  func recordingSuccess(at date: Date) -> GitRepositorySliceRefreshState {
    GitRepositorySliceRefreshState(
      state: .idle,
      refreshGeneration: refreshGeneration,
      freshness: freshness.recordingSuccess(at: date),
      lastError: nil
    )
  }

  func recordingFailure(_ error: GitContractError, at date: Date) -> GitRepositorySliceRefreshState
  {
    GitRepositorySliceRefreshState(
      state: .failed,
      refreshGeneration: refreshGeneration,
      freshness: freshness.recordingFailure(at: date),
      lastError: error
    )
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
  public let branchRefresh: GitRepositorySliceRefreshState
  public let workingTreeRefresh: GitRepositorySliceRefreshState
  public let historyRefresh: GitRepositorySliceRefreshState
  public let stashRefresh: GitRepositorySliceRefreshState
  public let invalidatedSlices: Set<GitRepositoryRefreshSlice>

  public init(
    repoRoot: String,
    currentSnapshot: GitRepositorySnapshot,
    lastKnownGoodSnapshot: GitRepositorySnapshot? = nil,
    freshness: GitRepositoryStoreFreshness = GitRepositoryStoreFreshness(),
    refreshGeneration: Int = 0,
    pendingRefreshes: [GitRepositoryPendingRefresh] = [],
    pendingOperations: [GitPendingOperation] = [],
    lastError: GitContractError? = nil,
    branchRefresh: GitRepositorySliceRefreshState = GitRepositorySliceRefreshState(),
    workingTreeRefresh: GitRepositorySliceRefreshState = GitRepositorySliceRefreshState(),
    historyRefresh: GitRepositorySliceRefreshState = GitRepositorySliceRefreshState(),
    stashRefresh: GitRepositorySliceRefreshState = GitRepositorySliceRefreshState(),
    invalidatedSlices: Set<GitRepositoryRefreshSlice> = []
  ) {
    self.repoRoot = repoRoot
    self.currentSnapshot = currentSnapshot
    self.lastKnownGoodSnapshot = lastKnownGoodSnapshot
    self.freshness = freshness
    self.refreshGeneration = refreshGeneration
    self.pendingRefreshes = pendingRefreshes
    self.pendingOperations = pendingOperations
    self.lastError = lastError
    self.branchRefresh = branchRefresh
    self.workingTreeRefresh = workingTreeRefresh
    self.historyRefresh = historyRefresh
    self.stashRefresh = stashRefresh
    self.invalidatedSlices = invalidatedSlices
  }

  public func refreshState(for slice: GitRepositoryRefreshSlice) -> GitRepositorySliceRefreshState {
    switch slice {
    case .branch: branchRefresh
    case .workingTree: workingTreeRefresh
    case .history: historyRefresh
    case .stash: stashRefresh
    }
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
  private var successfulSnapshotWaitersByRoot:
    [String: [(
      slice: GitRepositoryRefreshSlice,
      afterGeneration: Int,
      continuation: CheckedContinuation<GitRepositorySnapshot?, Never>
    )]] = [:]
  private var successfulRefreshGenerationByRoot: [String: [GitRepositoryRefreshSlice: Int]] = [:]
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
    slices: Set<GitRepositoryRefreshSlice> = Set(GitRepositoryRefreshSlice.allCases),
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
    let branchRefresh =
      slices.contains(.branch)
      ? existing.branchRefresh.recordingStart(at: now) : existing.branchRefresh
    let workingTreeRefresh =
      slices.contains(.workingTree)
      ? existing.workingTreeRefresh.recordingStart(at: now) : existing.workingTreeRefresh
    let historyRefresh =
      slices.contains(.history)
      ? existing.historyRefresh.recordingStart(at: now) : existing.historyRefresh
    let stashRefresh =
      slices.contains(.stash)
      ? existing.stashRefresh.recordingStart(at: now) : existing.stashRefresh
    let sliceGenerations = Dictionary(
      uniqueKeysWithValues: slices.map { slice in
        let refreshState: GitRepositorySliceRefreshState
        switch slice {
        case .branch: refreshState = branchRefresh
        case .workingTree: refreshState = workingTreeRefresh
        case .history: refreshState = historyRefresh
        case .stash: refreshState = stashRefresh
        }
        return (slice, refreshState.refreshGeneration)
      })
    let pendingRefresh = GitRepositoryPendingRefresh(
      requestID: requestID,
      refreshGeneration: generation,
      startedAt: now,
      slices: slices,
      sliceGenerations: sliceGenerations
    )
    let pendingOperations =
      operationID.map {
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
      lastError: existing.lastError,
      branchRefresh: branchRefresh,
      workingTreeRefresh: workingTreeRefresh,
      historyRefresh: historyRefresh,
      stashRefresh: stashRefresh,
      invalidatedSlices: existing.invalidatedSlices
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
    result: Result<GitRepositorySnapshot, GitContractError>,
    slices: Set<GitRepositoryRefreshSlice> = Set(GitRepositoryRefreshSlice.allCases),
    ownershipLease: GitRefreshOwnershipLease? = nil
  ) -> GitRepositoryRefreshOutcome {
    guard let ownershipLease else {
      return completeRefreshAccepted(request: request, result: result, slices: slices)
    }
    return ownershipLease.withValidAccess {
      completeRefreshAccepted(request: request, result: result, slices: slices)
    }
      ?? completeRefreshAccepted(
        request: request,
        result: .failure(Self.cancelledError(repoRoot: request.repoRoot)),
        slices: slices
      )
  }

  private func completeRefreshAccepted(
    request: GitRefreshRequest,
    result: Result<GitRepositorySnapshot, GitContractError>,
    slices: Set<GitRepositoryRefreshSlice>
  ) -> GitRepositoryRefreshOutcome {
    let normalizedRoot = Self.normalizedRepoRoot(request.repoRoot)
    guard var model = modelsByRoot[normalizedRoot] else {
      return staleOutcome(request: request, model: nil, reason: "repo_mismatch")
    }
    guard
      let pendingRefresh = model.pendingRefreshes.first(where: {
        $0.requestID == request.requestID && $0.refreshGeneration == request.refreshGeneration
      })
    else {
      return staleOutcome(request: request, model: model, reason: "refresh_not_pending")
    }
    guard pendingRefresh.slices == slices else {
      let next = modelRecordingStaleDiscard(model, request: request)
      modelsByRoot[normalizedRoot] = next
      return staleOutcome(request: request, model: next, reason: "slice_mismatch")
    }
    guard
      slices.allSatisfy({ slice in
        model.refreshState(for: slice).refreshGeneration == pendingRefresh.sliceGenerations[slice]
      })
    else {
      let next = modelRecordingStaleDiscard(model, request: request)
      modelsByRoot[normalizedRoot] = next
      return staleOutcome(request: request, model: next, reason: "generation_mismatch")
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
      let mergedSnapshot = Self.merging(
        snapshot,
        into: model.currentSnapshot,
        slices: slices
      )
      let freshSnapshot = Self.snapshot(
        mergedSnapshot,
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
        lastError: nil,
        branchRefresh: slices.contains(.branch)
          ? model.branchRefresh.recordingSuccess(at: now) : model.branchRefresh,
        workingTreeRefresh: slices.contains(.workingTree)
          ? model.workingTreeRefresh.recordingSuccess(at: now) : model.workingTreeRefresh,
        historyRefresh: slices.contains(.history)
          ? model.historyRefresh.recordingSuccess(at: now) : model.historyRefresh,
        stashRefresh: slices.contains(.stash)
          ? model.stashRefresh.recordingSuccess(at: now) : model.stashRefresh,
        invalidatedSlices: model.invalidatedSlices.subtracting(slices)
      )
      modelsByRoot[normalizedRoot] = model
      var successfulGenerations = successfulRefreshGenerationByRoot[normalizedRoot] ?? [:]
      for slice in slices {
        successfulGenerations[slice] = max(
          successfulGenerations[slice] ?? 0,
          request.refreshGeneration
        )
      }
      successfulRefreshGenerationByRoot[normalizedRoot] = successfulGenerations
      resumeSuccessfulSnapshotWaiters(for: normalizedRoot)
      return GitRepositoryRefreshOutcome(
        request: request, snapshot: freshSnapshot, model: model, error: nil)
    case .failure(let error):
      let now = clock()
      let pendingOperations = model.pendingOperations.removingRequest(request.requestID)
      let currentSnapshot =
        slices.contains(.workingTree) && Self.confirmedUnavailable(error)
        ? Self.unavailableSnapshot(
          repoRoot: normalizedRoot,
          retainingBranchFrom: model.currentSnapshot,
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
        lastError: error,
        branchRefresh: slices.contains(.branch)
          ? model.branchRefresh.recordingFailure(error, at: now) : model.branchRefresh,
        workingTreeRefresh: slices.contains(.workingTree)
          ? model.workingTreeRefresh.recordingFailure(error, at: now) : model.workingTreeRefresh,
        historyRefresh: slices.contains(.history)
          ? model.historyRefresh.recordingFailure(error, at: now) : model.historyRefresh,
        stashRefresh: slices.contains(.stash)
          ? model.stashRefresh.recordingFailure(error, at: now) : model.stashRefresh,
        invalidatedSlices: model.invalidatedSlices
      )
      modelsByRoot[normalizedRoot] = model
      resumeSuccessfulSnapshotWaiters(for: normalizedRoot)
      return GitRepositoryRefreshOutcome(
        request: request, snapshot: currentSnapshot, model: model, error: error)
    }
  }

  public func model(for repoRoot: String) -> GitRepositoryStoreModel? {
    modelsByRoot[Self.normalizedRepoRoot(repoRoot)]
  }

  public func models() -> [GitRepositoryStoreModel] {
    modelsByRoot.keys.sorted().compactMap { modelsByRoot[$0] }
  }

  public func invalidate(
    slices: Set<GitRepositoryRefreshSlice>,
    repoRoot: String
  ) {
    guard slices.isEmpty == false else { return }
    let normalizedRoot = Self.normalizedRepoRoot(repoRoot)
    let existing = modelsByRoot[normalizedRoot] ?? Self.initialModel(repoRoot: normalizedRoot)
    modelsByRoot[normalizedRoot] = Self.copying(
      existing,
      invalidatedSlices: existing.invalidatedSlices.union(slices)
    )
  }

  public func materializedSlices(
    for repoRoot: String
  ) -> Set<GitRepositoryRefreshSlice> {
    guard let model = modelsByRoot[Self.normalizedRepoRoot(repoRoot)] else { return [] }
    return Set(
      GitRepositoryRefreshSlice.allCases.filter {
        model.refreshState(for: $0).hasSuccessfulValue
      })
  }

  func successfulSnapshotAfterSupersededRefresh(
    repoRoot: String,
    slice: GitRepositoryRefreshSlice,
    afterGeneration: Int
  ) async -> GitRepositorySnapshot? {
    let normalizedRoot = Self.normalizedRepoRoot(repoRoot)
    guard let model = modelsByRoot[normalizedRoot] else { return nil }
    if model.pendingRefreshes.contains(where: {
      $0.refreshGeneration > afterGeneration && $0.slices.contains(slice)
    }) {
      return await withCheckedContinuation { continuation in
        successfulSnapshotWaitersByRoot[normalizedRoot, default: []].append(
          (slice: slice, afterGeneration: afterGeneration, continuation: continuation))
      }
    }
    if successfulRefreshGenerationByRoot[normalizedRoot]?[slice, default: 0] ?? 0
      > afterGeneration,
      model.lastKnownGoodSnapshot != nil,
      model.currentSnapshot.availability.state == .available
    {
      return model.currentSnapshot
    }
    return nil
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
      lastError: existing.lastError,
      branchRefresh: existing.branchRefresh,
      workingTreeRefresh: existing.workingTreeRefresh,
      historyRefresh: existing.historyRefresh,
      stashRefresh: existing.stashRefresh,
      invalidatedSlices: existing.invalidatedSlices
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
      lastError: existing.lastError,
      branchRefresh: existing.branchRefresh,
      workingTreeRefresh: existing.workingTreeRefresh,
      historyRefresh: existing.historyRefresh,
      stashRefresh: existing.stashRefresh,
      invalidatedSlices: existing.invalidatedSlices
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
      lastError: model.lastError,
      branchRefresh: model.branchRefresh,
      workingTreeRefresh: model.workingTreeRefresh,
      historyRefresh: model.historyRefresh,
      stashRefresh: model.stashRefresh,
      invalidatedSlices: model.invalidatedSlices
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
    return GitRepositoryRefreshOutcome(
      request: request, snapshot: model?.currentSnapshot, model: model, error: error)
  }

  private func resumeSuccessfulSnapshotWaiters(for repoRoot: String) {
    guard let waiters = successfulSnapshotWaitersByRoot[repoRoot],
      let model = modelsByRoot[repoRoot]
    else { return }
    var retained:
      [(
        slice: GitRepositoryRefreshSlice,
        afterGeneration: Int,
        continuation: CheckedContinuation<GitRepositorySnapshot?, Never>
      )] = []
    for waiter in waiters {
      if model.pendingRefreshes.contains(where: {
        $0.refreshGeneration > waiter.afterGeneration && $0.slices.contains(waiter.slice)
      }) {
        retained.append(waiter)
      } else if successfulRefreshGenerationByRoot[repoRoot]?[waiter.slice, default: 0] ?? 0
        > waiter.afterGeneration,
        model.lastKnownGoodSnapshot != nil,
        model.currentSnapshot.availability.state == .available
      {
        waiter.continuation.resume(returning: model.currentSnapshot)
      } else {
        waiter.continuation.resume(returning: nil)
      }
    }
    successfulSnapshotWaitersByRoot[repoRoot] = retained.isEmpty ? nil : retained
  }

  private static func initialModel(repoRoot: String) -> GitRepositoryStoreModel {
    let snapshot = GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: repoRoot),
      displayName: displayName(for: repoRoot),
      availability: GitRepositoryAvailability(state: .unavailable)
    )
    return GitRepositoryStoreModel(repoRoot: repoRoot, currentSnapshot: snapshot)
  }

  private static func copying(
    _ model: GitRepositoryStoreModel,
    invalidatedSlices: Set<GitRepositoryRefreshSlice>
  ) -> GitRepositoryStoreModel {
    GitRepositoryStoreModel(
      repoRoot: model.repoRoot,
      currentSnapshot: model.currentSnapshot,
      lastKnownGoodSnapshot: model.lastKnownGoodSnapshot,
      freshness: model.freshness,
      refreshGeneration: model.refreshGeneration,
      pendingRefreshes: model.pendingRefreshes,
      pendingOperations: model.pendingOperations,
      lastError: model.lastError,
      branchRefresh: model.branchRefresh,
      workingTreeRefresh: model.workingTreeRefresh,
      historyRefresh: model.historyRefresh,
      stashRefresh: model.stashRefresh,
      invalidatedSlices: invalidatedSlices
    )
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
      branches: snapshot.branches,
      configuredRemoteNames: snapshot.configuredRemoteNames,
      workingTree: snapshot.workingTree,
      recentHistory: snapshot.recentHistory,
      stashes: snapshot.stashes,
      availability: snapshot.availability,
      cacheFreshness: freshness,
      pendingOperations: pendingOperations
    )
  }

  private static func merging(
    _ refreshed: GitRepositorySnapshot,
    into cached: GitRepositorySnapshot,
    slices: Set<GitRepositoryRefreshSlice>
  ) -> GitRepositorySnapshot {
    GitRepositorySnapshot(
      repositoryID: refreshed.repositoryID,
      displayName: refreshed.displayName,
      branch: slices.contains(.branch) ? refreshed.branch : cached.branch,
      branches: slices.contains(.branch) ? refreshed.branches : cached.branches,
      configuredRemoteNames: slices.contains(.branch)
        ? refreshed.configuredRemoteNames : cached.configuredRemoteNames,
      workingTree: slices.contains(.workingTree) ? refreshed.workingTree : cached.workingTree,
      recentHistory: slices.contains(.history) ? refreshed.recentHistory : cached.recentHistory,
      stashes: slices.contains(.stash) ? refreshed.stashes : cached.stashes,
      availability: slices.contains(.workingTree) ? refreshed.availability : cached.availability,
      cacheFreshness: cached.cacheFreshness,
      pendingOperations: cached.pendingOperations
    )
  }

  private static func unavailableSnapshot(
    repoRoot: String,
    retainingBranchFrom cached: GitRepositorySnapshot?,
    error: GitContractError,
    now: Date,
    pendingOperations: [GitPendingOperation]
  ) -> GitRepositorySnapshot {
    GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: repoRoot),
      displayName: displayName(for: repoRoot),
      branch: cached?.branch ?? GitBranchSnapshot(),
      branches: cached?.branches ?? [],
      configuredRemoteNames: cached?.configuredRemoteNames ?? [],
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
    case .gitUnavailable, .pathNotAbsolute, .pathMissing, .notARepository, .repoUnavailable,
      .remoteGitUnavailable:
      return true
    case .commandFailed, .parseFailed, .timeout, .cancelled, .staleResult, .operationBusy:
      return false
    }
  }

  private static func cancelledError(repoRoot: String) -> GitContractError {
    GitContractError(
      code: .cancelled,
      repoRoot: repoRoot,
      operationFamily: .refresh,
      diagnosticCode: "git_refresh_ownership_cancelled",
      retrySuitability: .retryable,
      message: "Git repository refresh ownership was cancelled."
    )
  }
}

extension Array where Element == GitRepositoryPendingRefresh {
  fileprivate func removingRequest(_ requestID: GitRequestID) -> [GitRepositoryPendingRefresh] {
    filter { $0.requestID != requestID }
  }
}

extension Array where Element == GitPendingOperation {
  fileprivate func removingRequest(_ requestID: GitRequestID) -> [GitPendingOperation] {
    filter { $0.requestID != requestID }
  }

  fileprivate func removingOperation(_ operationID: GitOperationID) -> [GitPendingOperation] {
    filter { $0.id != operationID }
  }

  fileprivate func removingPendingOperation(_ operation: GitPendingOperation)
    -> [GitPendingOperation]
  {
    filter { $0 != operation }
  }

  fileprivate func replacing(_ operation: GitPendingOperation) -> [GitPendingOperation] {
    removingOperation(operation.id) + [operation]
  }
}

extension GitPendingOperation {
  fileprivate func normalized(repoRoot: String) -> GitPendingOperation {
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
