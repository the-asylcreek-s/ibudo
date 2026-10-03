import Foundation
import IbudoCore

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
  public let executionReceipt: GitRemoteExecutionReceipt?
  public let successfulSlices: Set<GitRepositoryRefreshSlice>

  public init(
    request: GitRefreshRequest,
    snapshot: GitRepositorySnapshot?,
    model: GitRepositoryStoreModel?,
    error: GitContractError?,
    executionReceipt: GitRemoteExecutionReceipt? = nil,
    successfulSlices: Set<GitRepositoryRefreshSlice> = []
  ) {
    self.request = request
    self.snapshot = snapshot
    self.model = model
    self.error = error
    self.executionReceipt = executionReceipt
    self.successfulSlices = successfulSlices
  }
}
