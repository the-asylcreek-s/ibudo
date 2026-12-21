import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

/// Stands in for the shared git refresh executor in runtime tests: records coalesced requests,
/// serves snapshots through real repository stores, and hands out controllable watches.
actor RuntimeGitRefreshHarness {
  private var requests: [GitCoalescedRefreshRequest] = []
  private var repositoryStores: [String: GitRepositoryStore] = [:]
  private var snapshot: GitRepositorySnapshot?
  private var watches: [RuntimeGitWatch] = []
  private var watchStartFails = false
  private(set) var watchAttempts = 0
  private var scopes: [GitRepositoryWatchScope] = []
  private var holdNext = false
  private var failNext = false
  private var staleNext = false
  private var emittedSignals = 0
  private var inFlightAcquisitions = 0
  private var heldContinuation: CheckedContinuation<Void, Never>?
  private let files: [GitChangedFile]

  init(
    files: [GitChangedFile] = [],
    snapshot: GitRepositorySnapshot? = nil
  ) {
    self.files = files
    self.snapshot = snapshot
  }

  func acquire(
    _ request: GitCoalescedRefreshRequest,
    store: GitRepositoryStore
  ) async -> GitRepositoryRefreshOutcome? {
    inFlightAcquisitions += 1
    defer { inFlightAcquisitions -= 1 }
    requests.append(request)
    repositoryStores[request.acquisition.repositoryID.root] = store
    let shouldFail = failNext
    failNext = false
    let shouldStale = staleNext
    staleNext = false
    if holdNext {
      holdNext = false
      await withCheckedContinuation { heldContinuation = $0 }
    }
    let storeRequest = await store.beginRefresh(
      repoRoot: request.acquisition.repositoryID.root,
      slices: request.requestedSlices
    )
    if shouldStale {
      return GitRepositoryRefreshOutcome(
        request: storeRequest,
        snapshot: nil,
        model: await store.model(for: request.acquisition.repositoryID.root),
        error: GitContractError(
          code: .staleResult,
          repoRoot: request.acquisition.repositoryID.root,
          operationFamily: .refresh,
          diagnosticCode: "git_refresh_stale",
          retrySuitability: .retryAfterUserAction,
          message: "Stale refresh result."
        )
      )
    }
    if shouldFail {
      return await store.completeRefresh(
        request: storeRequest,
        result: .failure(refreshFailedError()),
        slices: request.requestedSlices,
        ownershipLease: request.ownershipLease
      )
    }
    let snapshot =
      snapshot
      ?? GitRepositorySnapshot(
        repositoryID: request.acquisition.repositoryID,
        displayName: "project",
        branch: GitBranchSnapshot(currentName: "refresh-\(requests.count)"),
        workingTree: GitWorkingTreeSnapshot(
          statusBuckets: Array(Set(files.map(\.bucket))).sorted {
            $0.rawValue < $1.rawValue
          },
          changedFiles: files
        ),
        availability: GitRepositoryAvailability(state: .available)
      )
    return await store.completeRefresh(
      request: storeRequest,
      result: .success(snapshot),
      slices: request.requestedSlices,
      ownershipLease: request.ownershipLease
    )
  }

  func watchScopes() -> [GitRepositoryWatchScope] {
    scopes
  }

  func startWatching(scope: GitRepositoryWatchScope = .all) -> RuntimeGitWatch {
    scopes.append(scope)
    watchAttempts += 1
    guard !watchStartFails else {
      return RuntimeGitWatch(startOutcome: .failed(diagnosticCode: "server_git_watch_unavailable"))
    }
    let watch = RuntimeGitWatch()
    watches.append(watch)
    return watch
  }

  func setWatchStartFails(_ fails: Bool) {
    watchStartFails = fails
  }

  func holdNextAcquisition() {
    holdNext = true
  }

  func failNextAcquisition() {
    failNext = true
  }

  func setSnapshot(_ snapshot: GitRepositorySnapshot) {
    self.snapshot = snapshot
  }

  func staleNextAcquisition() {
    staleNext = true
  }

  func releaseHeldAcquisition() {
    heldContinuation?.resume()
    heldContinuation = nil
  }

  func waitForNoHeldAcquisition(timeout: Duration = .seconds(2)) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while heldContinuation != nil, clock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return heldContinuation == nil
  }

  func emit(_ signal: GitRepositoryWatchSignal) {
    emittedSignals += 1
    watches.last?.emit(.signal(signal))
  }

  func emittedSignalCount() -> Int {
    emittedSignals
  }

  func acquisitionCount() -> Int {
    requests.count
  }

  func watchStartCount() -> Int {
    watches.count
  }

  func watchStopCount() -> Int {
    watches.filter(\.wasStopped).count
  }

  func requestedSlices() -> [Set<GitRepositoryRefreshSlice>] {
    requests.map(\.requestedSlices)
  }

  func recordedRequests() -> [GitCoalescedRefreshRequest] {
    requests
  }

  func storeModel(repoRoot: String) async -> GitRepositoryStoreModel? {
    await repositoryStores[repoRoot]?.model(for: repoRoot)
  }

  func waitForIdle(timeout: Duration = .seconds(2)) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while inFlightAcquisitions > 0, clock.now < deadline {
      try? await Task.sleep(for: .milliseconds(5))
    }
    return inFlightAcquisitions == 0
  }

  func waitForStoreModel(
    repoRoot: String,
    timeout: Duration = .seconds(2),
    where predicate: @Sendable (GitRepositoryStoreModel) -> Bool
  ) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
      if let model = await storeModel(repoRoot: repoRoot), predicate(model) { return true }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return false
  }

  func waitForRequestedSlice(
    _ slice: GitRepositoryRefreshSlice,
    timeout: Duration = .seconds(2)
  ) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while requests.contains(where: { $0.requestedSlices.contains(slice) }) == false,
      clock.now < deadline
    {
      try? await Task.sleep(for: .milliseconds(5))
    }
    return requests.contains { $0.requestedSlices.contains(slice) }
  }

  func waitForAcquisitionCount(_ count: Int, timeout: Duration = .seconds(2)) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while requests.count < count, clock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return requests.count >= count
  }

  func waitForDiffReceiptCount(
    _ count: Int,
    timeout: Duration = .seconds(2)
  ) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while diffReceiptCount < count, clock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return diffReceiptCount >= count
  }

  func diffReceiptCountValue() -> Int {
    diffReceiptCount
  }

  func latestDiffGeneration() -> Int? {
    requests.compactMap(\.latestDiffGeneration).max()
  }

  func waitForRequest(
    operationID: GitOperationID,
    timeout: Duration = .seconds(2)
  ) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while request(operationID: operationID) == nil, clock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return request(operationID: operationID) != nil
  }

  func request(operationID: GitOperationID) -> GitCoalescedRefreshRequest? {
    requests.first { $0.effect.operationIDs == [operationID] }
  }

  private var diffReceiptCount: Int {
    requests.filter { request in
      request.consumerReceipts.contains {
        if case .diffPane = $0 { return true }
        return false
      }
    }.count
  }

  func waitForWatchStartCount(_ count: Int, timeout: Duration = .seconds(2)) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while watches.count < count, clock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return watches.count >= count
  }

  func waitForWatchAttempts(_ count: Int) async -> Bool {
    for _ in 0..<200 where watchAttempts < count { try? await Task.sleep(for: .milliseconds(10)) }
    return watchAttempts >= count
  }

  func waitForWatchStopCount(_ count: Int, timeout: Duration = .seconds(2)) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while watches.filter(\.wasStopped).count < count, clock.now < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return watches.filter(\.wasStopped).count >= count
  }
}

extension GitCoalescedRefreshRequest {
  var hasSidebarReceipt: Bool {
    consumerReceipts.contains {
      if case .sidebar = $0 { return true }
      return false
    }
  }

  var hasDiffReceipt: Bool {
    consumerReceipts.contains {
      if case .diffPane = $0 { return true }
      return false
    }
  }

  var latestDiffGeneration: Int? {
    consumerReceipts.compactMap { receipt in
      guard case .diffPane(let changes) = receipt else { return nil }
      return changes.paneAcquisitionGeneration
    }.max()
  }
}

final class RuntimeGitWatch: GitRepositoryWatchSubscription, @unchecked Sendable {
  let items: AsyncStream<GitRepositoryWatchItem>
  let startOutcome: GitRepositoryWatchStartOutcome
  private let continuation: AsyncStream<GitRepositoryWatchItem>.Continuation
  private let lock = NSLock()
  private var stopped = false

  init(startOutcome: GitRepositoryWatchStartOutcome = .started(at: Date())) {
    self.startOutcome = startOutcome
    var continuation: AsyncStream<GitRepositoryWatchItem>.Continuation!
    items = AsyncStream { continuation = $0 }
    self.continuation = continuation
  }

  func emit(_ item: GitRepositoryWatchItem) {
    continuation.yield(item)
  }

  func stop() {
    lock.withLock { stopped = true }
    continuation.finish()
  }

  var wasStopped: Bool {
    lock.withLock { stopped }
  }
}
