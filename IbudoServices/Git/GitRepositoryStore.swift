import Foundation
import IbudoCore
import IbudoDiagnostics

public actor GitRepositoryStore {
  public typealias Clock = @Sendable () -> Date
  public typealias RequestIDGenerator = @Sendable () -> GitRequestID

  private var modelsByRepository: [GitRepositoryID: GitRepositoryStoreModel] = [:]
  private var successfulSnapshotWaitersByRepository:
    [GitRepositoryID: [(
      slice: GitRepositoryRefreshSlice,
      afterGeneration: Int,
      continuation: CheckedContinuation<GitRepositorySnapshot?, Never>
    )]] = [:]
  private var successfulRefreshGenerationByRepository: [GitRepositoryID: [GitRepositoryRefreshSlice: Int]] = [:]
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
    repositoryID: GitRepositoryID,
    slices: Set<GitRepositoryRefreshSlice> = Set(GitRepositoryRefreshSlice.allCases),
    operationID: GitOperationID? = nil,
    workspaceID: WorkspaceID? = nil,
    workspaceTabID: WorkspaceTabID? = nil,
    paneContentID: PaneContentID? = nil,
    panelMode: String? = nil,
    diffSource: String? = nil
  ) -> GitRefreshRequest {
    let now = clock()
    let existing = modelsByRepository[repositoryID] ?? Self.initialModel(repositoryID: repositoryID)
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
          repoRoot: repositoryID.root,
          repositoryID: repositoryID,
          startedAt: now,
          retrySuitability: .retryable
        )
      }.map { [$0] } ?? []
    modelsByRepository[repositoryID] = GitRepositoryStoreModel(
      repoRoot: repositoryID.root,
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
      repoRoot: repositoryID.root,
      repositoryID: repositoryID,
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
    let repositoryID = request.repositoryID
    guard var model = modelsByRepository[repositoryID] else {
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
      modelsByRepository[repositoryID] = next
      return staleOutcome(request: request, model: next, reason: "slice_mismatch")
    }
    guard
      slices.allSatisfy({ slice in
        model.refreshState(for: slice).refreshGeneration == pendingRefresh.sliceGenerations[slice]
      })
    else {
      let next = modelRecordingStaleDiscard(model, request: request)
      modelsByRepository[repositoryID] = next
      return staleOutcome(request: request, model: next, reason: "generation_mismatch")
    }

    switch result {
    case .success(let snapshot):
      guard snapshot.repositoryID == repositoryID else {
        let next = modelRecordingStaleDiscard(model, request: request)
        modelsByRepository[repositoryID] = next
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
        repoRoot: repositoryID.root,
        freshness: GitCacheFreshness(updatedAt: now, staleAfter: staleAfter),
        pendingOperations: model.pendingOperations.removingRequest(request.requestID)
      )
      model = GitRepositoryStoreModel(
        repoRoot: repositoryID.root,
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
      modelsByRepository[repositoryID] = model
      var successfulGenerations = successfulRefreshGenerationByRepository[repositoryID] ?? [:]
      for slice in slices {
        successfulGenerations[slice] = max(
          successfulGenerations[slice] ?? 0,
          request.refreshGeneration
        )
      }
      successfulRefreshGenerationByRepository[repositoryID] = successfulGenerations
      resumeSuccessfulSnapshotWaiters(for: repositoryID)
      return GitRepositoryRefreshOutcome(
        request: request, snapshot: freshSnapshot, model: model, error: nil)
    case .failure(let error):
      let now = clock()
      let pendingOperations = model.pendingOperations.removingRequest(request.requestID)
      let currentSnapshot =
        slices.contains(.workingTree) && Self.confirmedUnavailable(error)
        ? Self.unavailableSnapshot(
          repoRoot: repositoryID.root,
          retainingBranchFrom: model.currentSnapshot,
          error: error,
          now: now,
          pendingOperations: pendingOperations
        )
        : Self.snapshot(
          model.currentSnapshot,
          repoRoot: repositoryID.root,
          freshness: model.currentSnapshot.cacheFreshness,
          pendingOperations: pendingOperations
        )
      model = GitRepositoryStoreModel(
        repoRoot: repositoryID.root,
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
      modelsByRepository[repositoryID] = model
      resumeSuccessfulSnapshotWaiters(for: repositoryID)
      return GitRepositoryRefreshOutcome(
        request: request, snapshot: currentSnapshot, model: model, error: error)
    }
  }

  public func model(for repositoryID: GitRepositoryID) -> GitRepositoryStoreModel? {
    modelsByRepository[repositoryID]
  }

  public func models() -> [GitRepositoryStoreModel] {
    modelsByRepository.values.sorted {
      if $0.repoRoot != $1.repoRoot { return $0.repoRoot < $1.repoRoot }
      return $0.currentSnapshot.displayName < $1.currentSnapshot.displayName
    }
  }

  public func invalidate(
    slices: Set<GitRepositoryRefreshSlice>,
    repositoryID: GitRepositoryID
  ) {
    guard slices.isEmpty == false else { return }
    let existing = modelsByRepository[repositoryID] ?? Self.initialModel(repositoryID: repositoryID)
    modelsByRepository[repositoryID] = Self.copying(
      existing,
      invalidatedSlices: existing.invalidatedSlices.union(slices)
    )
  }

  public func materializedSlices(
    for repositoryID: GitRepositoryID
  ) -> Set<GitRepositoryRefreshSlice> {
    guard let model = modelsByRepository[repositoryID] else { return [] }
    return Set(
      GitRepositoryRefreshSlice.allCases.filter {
        model.refreshState(for: $0).hasSuccessfulValue
      })
  }

  func successfulSnapshotAfterSupersededRefresh(
    repositoryID: GitRepositoryID,
    slice: GitRepositoryRefreshSlice,
    afterGeneration: Int
  ) async -> GitRepositorySnapshot? {
    guard let model = modelsByRepository[repositoryID] else { return nil }
    if model.pendingRefreshes.contains(where: {
      $0.refreshGeneration > afterGeneration && $0.slices.contains(slice)
    }) {
      return await withCheckedContinuation { continuation in
        successfulSnapshotWaitersByRepository[repositoryID, default: []].append(
          (slice: slice, afterGeneration: afterGeneration, continuation: continuation))
      }
    }
    if successfulRefreshGenerationByRepository[repositoryID]?[slice, default: 0] ?? 0
      > afterGeneration,
      model.lastKnownGoodSnapshot != nil,
      model.currentSnapshot.availability.state == .available
    {
      return model.currentSnapshot
    }
    return nil
  }

  public func recordPendingOperation(_ operation: GitPendingOperation) {
    guard let repositoryID = operation.repositoryID else { return }
    let normalizedOperation = operation
    let existing = modelsByRepository[repositoryID] ?? Self.initialModel(repositoryID: repositoryID)
    let pendingOperations = existing.pendingOperations.replacing(normalizedOperation)
    let currentSnapshot = Self.snapshot(
      existing.currentSnapshot,
      repoRoot: repositoryID.root,
      freshness: existing.currentSnapshot.cacheFreshness,
      pendingOperations: pendingOperations
    )
    modelsByRepository[repositoryID] = GitRepositoryStoreModel(
      repoRoot: repositoryID.root,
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
    guard let repositoryID = operation.repositoryID else { return }
    guard let existing = modelsByRepository[repositoryID] else { return }
    let normalizedOperation = operation
    let pendingOperations = existing.pendingOperations.removingPendingOperation(normalizedOperation)
    let currentSnapshot = Self.snapshot(
      existing.currentSnapshot,
      repoRoot: repositoryID.root,
      freshness: existing.currentSnapshot.cacheFreshness,
      pendingOperations: pendingOperations
    )
    modelsByRepository[repositoryID] = GitRepositoryStoreModel(
      repoRoot: repositoryID.root,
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
    let repositoryID = request.repositoryID
    let error = GitErrorClassifier.staleResult(
      repoRoot: repositoryID.root,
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

  private func resumeSuccessfulSnapshotWaiters(for repositoryID: GitRepositoryID) {
    guard let waiters = successfulSnapshotWaitersByRepository[repositoryID],
      let model = modelsByRepository[repositoryID]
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
      } else if successfulRefreshGenerationByRepository[repositoryID]?[waiter.slice, default: 0] ?? 0
        > waiter.afterGeneration,
        model.lastKnownGoodSnapshot != nil,
        model.currentSnapshot.availability.state == .available
      {
        waiter.continuation.resume(returning: model.currentSnapshot)
      } else {
        waiter.continuation.resume(returning: nil)
      }
    }
    successfulSnapshotWaitersByRepository[repositoryID] = retained.isEmpty ? nil : retained
  }

  private static func initialModel(repositoryID: GitRepositoryID) -> GitRepositoryStoreModel {
    let snapshot = GitRepositorySnapshot(
      repositoryID: repositoryID,
      displayName: displayName(for: repositoryID.root),
      availability: GitRepositoryAvailability(state: .unavailable)
    )
    return GitRepositoryStoreModel(repoRoot: repositoryID.root, currentSnapshot: snapshot)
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
      repositoryID: snapshot.repositoryID,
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
      repositoryID: cached?.repositoryID ?? GitRepositoryID(root: repoRoot),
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
