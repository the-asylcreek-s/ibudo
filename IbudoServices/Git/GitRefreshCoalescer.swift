import Foundation
import IbudoCore
import os

public final class GitRefreshOwnershipLease: @unchecked Sendable, Equatable {
  private let lock = NSLock()
  private var valid = true
  private let id = UUID()

  public init() {}

  public func cancel() {
    lock.withLock {
      valid = false
    }
  }

  func withValidAccess<Result>(_ body: () -> Result) -> Result? {
    lock.withLock {
      guard valid else { return nil }
      return body()
    }
  }

  func claimAcquisitionStart() -> Bool {
    withValidAccess { true } == true
  }

  public static func == (lhs: GitRefreshOwnershipLease, rhs: GitRefreshOwnershipLease) -> Bool {
    lhs.id == rhs.id
  }
}

public protocol GitRefreshCoalescerScheduler: Sendable {
  func schedule(
    after duration: Duration,
    _ operation: @escaping @Sendable () async -> Void
  ) async
}

public struct TaskGitRefreshCoalescerScheduler: GitRefreshCoalescerScheduler {
  public init() {}

  public func schedule(
    after duration: Duration,
    _ operation: @escaping @Sendable () async -> Void
  ) async {
    Task {
      try? await Task.sleep(for: duration)
      guard Task.isCancelled == false else { return }
      await operation()
    }
  }
}

public actor ManualGitRefreshCoalescerScheduler: GitRefreshCoalescerScheduler {
  private var operations: [@Sendable () async -> Void] = []

  public init() {}

  public func schedule(
    after duration: Duration,
    _ operation: @escaping @Sendable () async -> Void
  ) {
    operations.append(operation)
  }

  public func advance() async {
    let scheduled = operations
    operations.removeAll()
    for operation in scheduled {
      await operation()
    }
  }
}

public struct GitCoalescedRefreshRequest: Sendable, Equatable {
  public let acquisition: GitRepositoryRefreshAcquisitionIdentity
  public let requestedSlices: Set<GitRepositoryRefreshSlice>
  public let effect: GitRepositoryRefreshEffect
  public let consumerReceipts: Set<GitRefreshConsumerReceipt>
  public let createdAt: Date
  public let ownershipLease: GitRefreshOwnershipLease
  public let hasSafeCachedState: Bool

  public init(
    acquisition: GitRepositoryRefreshAcquisitionIdentity,
    requestedSlices: Set<GitRepositoryRefreshSlice>,
    effect: GitRepositoryRefreshEffect,
    consumerReceipts: Set<GitRefreshConsumerReceipt>,
    createdAt: Date,
    ownershipLease: GitRefreshOwnershipLease,
    hasSafeCachedState: Bool = false
  ) {
    self.acquisition = acquisition
    self.requestedSlices = requestedSlices
    self.effect = effect
    self.consumerReceipts = consumerReceipts
    self.createdAt = createdAt
    self.ownershipLease = ownershipLease
    self.hasSafeCachedState = hasSafeCachedState
  }
}

public struct GitCoalescedRefreshResult: Sendable, Equatable {
  public let request: GitCoalescedRefreshRequest
  public let outcome: GitRepositoryRefreshOutcome?

  public init(
    request: GitCoalescedRefreshRequest,
    outcome: GitRepositoryRefreshOutcome?
  ) {
    self.request = request
    self.outcome = outcome
  }
}

public struct GitRefreshTerminalReceiptPartition: Sendable, Equatable {
  public let currentReceipts: Set<GitRefreshConsumerReceipt>
  public let staleReceipts: Set<GitRefreshConsumerReceipt>
  public let staleReason: String

  public init(
    currentReceipts: Set<GitRefreshConsumerReceipt>,
    staleReceipts: Set<GitRefreshConsumerReceipt>,
    staleReason: String = "consumer_receipts_invalidated"
  ) {
    self.currentReceipts = currentReceipts
    self.staleReceipts = staleReceipts
    self.staleReason = staleReason
  }
}

public actor GitRefreshCoalescer {
  public typealias Acquisition =
    @Sendable (GitCoalescedRefreshRequest) async -> GitRepositoryRefreshOutcome?
  public typealias Completion = @Sendable (GitCoalescedRefreshResult) async -> Void
  public typealias MaterializedSlices =
    @Sendable (GitRepositoryID) async -> Set<GitRepositoryRefreshSlice>
  public typealias Invalidate =
    @Sendable (Set<GitRepositoryRefreshSlice>, GitRepositoryID) async -> Void
  public typealias BeforeAcquisition = @Sendable (GitRepositoryID) async -> Void
  public typealias AllowsWatcherBranch = @Sendable (GitRepositoryID) async -> Bool
  public typealias Lifecycle = @Sendable (GitRefreshDiagnostic) async -> Void
  public typealias ClassifyTerminal =
    @Sendable (GitCoalescedRefreshResult) async -> GitRefreshTerminalReceiptPartition

  private struct RepositoryState {
    var pendingEffect = GitRepositoryRefreshEffect.none
    var pendingBranchRequiredWithoutSidebar = false
    var pendingReady = false
    var consumerReceipts: Set<GitRefreshConsumerReceipt> = []
    var createdAt: Date?
    var scheduledToken = 0
    var scheduled = false
    var generation = 0
    var ownershipGeneration: Int?
    var activeID: UUID?
    var activeTask: Task<Void, Never>?
    var activeLease: GitRefreshOwnershipLease?
    var activeEffect = GitRepositoryRefreshEffect.none
    var activeRequestedSlices: Set<GitRepositoryRefreshSlice>?
    var activeReceipts: Set<GitRefreshConsumerReceipt> = []
    var activeCreatedAt: Date?
    var activeGeneration: Int?
    var activePublishes = true
    var removed = false
    var completing = false
    var submissionRevision = 0
    var activeMutationIDs: Set<GitOperationID> = []
    var postMutationQuiet = false
    var postMutationQuietToken = 0
    var drainWaiters: [CheckedContinuation<Void, Never>] = []

    var isDrained: Bool {
      let pendingWatcherIsHeld =
        (activeMutationIDs.isEmpty == false || postMutationQuiet)
        && pendingEffect.triggers == [.watcher]
      return scheduled == false
        && activeID == nil
        && completing == false
        && (pendingEffect == .none || pendingWatcherIsHeld)
    }
  }

  private let watcherDelay: Duration
  private let scheduler: any GitRefreshCoalescerScheduler
  private let repositoryStore: GitRepositoryStore
  private let materializedSlices: MaterializedSlices
  private let invalidate: Invalidate
  private let beforeAcquisition: BeforeAcquisition
  private let allowsWatcherBranch: AllowsWatcherBranch
  private let acquire: Acquisition
  private let didComplete: Completion
  private let lifecycle: Lifecycle
  private let classifyTerminal: ClassifyTerminal
  private var states: [GitRepositoryID: RepositoryState] = [:]
  private static let watcherDelayForTestingLock = OSAllocatedUnfairLock<Duration?>(initialState: nil)
  public static var defaultWatcherDelayForTesting: Duration? {
    get { watcherDelayForTestingLock.withLock { $0 } }
    set { watcherDelayForTestingLock.withLock { $0 = newValue } }
  }

  private static let schedulerForTestingLock =
    OSAllocatedUnfairLock<(any GitRefreshCoalescerScheduler)?>(initialState: nil)
  public static var defaultSchedulerForTesting: (any GitRefreshCoalescerScheduler)? {
    get { schedulerForTestingLock.withLock { $0 } }
    set { schedulerForTestingLock.withLock { $0 = newValue } }
  }

  public init(
    repositoryStore: GitRepositoryStore,
    watcherDelay: Duration? = nil,
    scheduler: (any GitRefreshCoalescerScheduler)? = nil,
    materializedSlices: MaterializedSlices? = nil,
    invalidate: Invalidate? = nil,
    beforeAcquisition: @escaping BeforeAcquisition = { _ in },
    allowsWatcherBranch: @escaping AllowsWatcherBranch = { _ in true },
    acquire: @escaping Acquisition,
    didComplete: @escaping Completion = { _ in },
    lifecycle: @escaping Lifecycle = { _ in },
    classifyTerminal: @escaping ClassifyTerminal = {
      GitRefreshTerminalReceiptPartition(
        currentReceipts: $0.request.consumerReceipts,
        staleReceipts: []
      )
    }
  ) {
    self.repositoryStore = repositoryStore
    self.watcherDelay = watcherDelay ?? Self.defaultWatcherDelayForTesting ?? .milliseconds(275)
    self.scheduler =
      scheduler ?? Self.defaultSchedulerForTesting ?? TaskGitRefreshCoalescerScheduler()
    self.materializedSlices =
      materializedSlices ?? { repositoryID in
        await repositoryStore.materializedSlices(for: repositoryID)
      }
    self.invalidate =
      invalidate ?? { slices, repositoryID in
        await repositoryStore.invalidate(slices: slices, repositoryID: repositoryID)
      }
    self.beforeAcquisition = beforeAcquisition
    self.allowsWatcherBranch = allowsWatcherBranch
    self.acquire = acquire
    self.didComplete = didComplete
    self.lifecycle = lifecycle
    self.classifyTerminal = classifyTerminal
  }

  public func submit(
    repositoryID: GitRepositoryID,
    effect: GitRepositoryRefreshEffect,
    consumerReceipts: Set<GitRefreshConsumerReceipt> = [],
    createdAt: Date = Date()
  ) async {
    await submit(
      repositoryID: repositoryID,
      ownershipGeneration: nil,
      effect: effect,
      consumerReceipts: consumerReceipts,
      createdAt: createdAt
    )
  }

  public func beginMutation(
    repositoryID: GitRepositoryID,
    operationID: GitOperationID
  ) {
    var state = states[repositoryID] ?? RepositoryState()
    state.activeMutationIDs.insert(operationID)
    state.postMutationQuiet = false
    state.postMutationQuietToken += 1
    if state.scheduled {
      state.scheduledToken += 1
      state.scheduled = false
    }
    states[repositoryID] = state
    resumeDrainWaitersIfDrained(repositoryID)
  }

  public func endMutation(
    repositoryID: GitRepositoryID,
    operationID: GitOperationID
  ) async {
    guard var state = states[repositoryID] else { return }
    state.activeMutationIDs.remove(operationID)
    states[repositoryID] = state
    if state.activeMutationIDs.isEmpty {
      await restartPostMutationQuiet(repositoryID)
    }
    resumeDrainWaitersIfDrained(repositoryID)
  }

  public func submit(
    request: GitCoordinatedRefreshRequest,
    routedEffect: GitRepositoryRefreshEffect
  ) async {
    let operationIDs =
      request.operationID.map { routedEffect.operationIDs.union([$0]) }
      ?? routedEffect.operationIDs
    let effect = GitRepositoryRefreshEffect(
      repositorySlices: routedEffect.repositorySlices.union(request.requestedSlices),
      materializedSliceCandidates: routedEffect.materializedSliceCandidates,
      invalidatedSlices: routedEffect.invalidatedSlices,
      invalidatesActiveDiffs: routedEffect.invalidatesActiveDiffs
        || request.invalidatesActiveDiffs,
      operationIDs: operationIDs,
      operationFamilies: routedEffect.operationFamilies,
      triggers: routedEffect.triggers.union([request.trigger]),
      eventCount: routedEffect.eventCount,
      requestCount: max(1, routedEffect.requestCount),
      changedPaths: request.invalidatesActiveDiffs ? .all : routedEffect.changedPaths
    )
    await submit(
      repositoryID: request.acquisition.repositoryID,
      ownershipGeneration: request.acquisition.generation,
      effect: effect,
      consumerReceipts: request.consumerReceipts,
      createdAt: request.createdAt
    )
  }

  private func submit(
    repositoryID: GitRepositoryID,
    ownershipGeneration: Int?,
    effect: GitRepositoryRefreshEffect,
    consumerReceipts: Set<GitRefreshConsumerReceipt>,
    createdAt: Date
  ) async {
    guard effect != .none else { return }
    var state = states[repositoryID] ?? RepositoryState()
    if let ownershipGeneration,
      let currentGeneration = state.ownershipGeneration,
      ownershipGeneration < currentGeneration
    {
      return
    }
    state.removed = false
    var hadSurvivingQueuedWork =
      state.pendingEffect != .none || state.scheduled || state.activeID != nil || state.completing
    var supersededCancellation: GitRefreshDiagnostic?
    if let ownershipGeneration,
      ownershipGeneration > (state.ownershipGeneration ?? Int.min)
    {
      supersededCancellation = cancellationDiagnostic(
        repositoryID: repositoryID,
        state: state,
        reason: state.activeID == nil
          ? "scheduled_ownership_superseded" : "running_ownership_superseded"
      )
      state.activeLease?.cancel()
      state.activeTask?.cancel()
      state.scheduledToken += 1
      state.scheduled = false
      state.activePublishes = false
      state.pendingEffect = .none
      state.pendingBranchRequiredWithoutSidebar = false
      state.pendingReady = false
      state.consumerReceipts = []
      state.createdAt = nil
      state.ownershipGeneration = ownershipGeneration
      hadSurvivingQueuedWork = false
    }
    state.pendingEffect = state.pendingEffect.union(effect)
    if effect.repositorySlices.contains(.branch),
      effect.triggers.contains(.watcher) == false || effect.triggers.contains(.mutation)
    {
      state.pendingBranchRequiredWithoutSidebar = true
    }
    state.consumerReceipts.formUnion(consumerReceipts)
    state.createdAt = min(state.createdAt ?? createdAt, createdAt)
    state.pendingReady = false
    if effect.triggers == [.watcher], state.postMutationQuiet {
      state.postMutationQuietToken += 1
    }
    state.submissionRevision += 1
    let revision = state.submissionRevision
    states[repositoryID] = state

    if let supersededCancellation {
      await lifecycle(supersededCancellation)
    }
    await lifecycle(
      GitRefreshDiagnostic(
        phase: .requested,
        repositoryID: repositoryID,
        effect: effect,
        consumerReceipts: consumerReceipts,
        refreshGeneration: ownershipGeneration,
        startedAt: createdAt,
        endedAt: createdAt
      )
    )
    if hadSurvivingQueuedWork {
      await lifecycle(
        GitRefreshDiagnostic(
          phase: .coalesced,
          repositoryID: repositoryID,
          effect: state.pendingEffect,
          consumerReceipts: state.consumerReceipts,
          refreshGeneration: ownershipGeneration ?? state.ownershipGeneration,
          coalescedCount: max(2, state.pendingEffect.requestCount + state.pendingEffect.eventCount),
          startedAt: state.createdAt ?? createdAt,
          endedAt: createdAt
        )
      )
    }

    await invalidate(effect.invalidatedSlices, repositoryID)

    guard var current = states[repositoryID],
      current.removed == false,
      current.submissionRevision == revision
    else { return }
    current.pendingReady = true
    states[repositoryID] = current
    await dispatchPending(repositoryID)
  }

  public func removeAllDemand(repositoryID: GitRepositoryID) async {
    guard var state = states[repositoryID] else { return }
    let cancellation = cancellationDiagnostic(
      repositoryID: repositoryID,
      state: state,
      reason: state.activeID == nil ? "scheduled_demand_removed" : "running_demand_removed"
    )
    state.activeLease?.cancel()
    state.activeTask?.cancel()
    state.scheduledToken += 1
    state.submissionRevision += 1
    state.scheduled = false
    state.activePublishes = false
    state.removed = true
    state.pendingEffect = .none
    state.pendingBranchRequiredWithoutSidebar = false
    state.pendingReady = false
    state.consumerReceipts = []
    state.createdAt = nil
    state.activeMutationIDs = []
    state.postMutationQuiet = false
    state.postMutationQuietToken += 1
    if state.activeID == nil, state.completing == false {
      states.removeValue(forKey: repositoryID)
      state.drainWaiters.forEach { $0.resume() }
    } else {
      states[repositoryID] = state
    }
    if let cancellation {
      await lifecycle(cancellation)
    }
  }

  public func drain(repositoryID: GitRepositoryID) async {
    while let state = states[repositoryID], state.isDrained == false {
      await withCheckedContinuation { continuation in
        states[repositoryID, default: RepositoryState()].drainWaiters.append(continuation)
      }
    }
  }

  private func dispatchPending(_ repositoryID: GitRepositoryID) async {
    guard let state = states[repositoryID],
      state.activeID == nil,
      state.completing == false,
      state.pendingEffect != .none,
      state.pendingReady
    else { return }
    if state.pendingEffect.triggers == [.watcher] {
      guard state.activeMutationIDs.isEmpty, state.postMutationQuiet == false else { return }
      if state.scheduled == false {
        await schedule(repositoryID)
      }
    } else {
      await promoteOrRun(repositoryID)
    }
  }

  private func restartPostMutationQuiet(_ repositoryID: GitRepositoryID) async {
    guard var state = states[repositoryID], state.activeMutationIDs.isEmpty else { return }
    state.postMutationQuiet = true
    state.postMutationQuietToken += 1
    let token = state.postMutationQuietToken
    states[repositoryID] = state
    await schedulePostMutationQuiet(repositoryID, token: token)
  }

  private func schedulePostMutationQuiet(_ repositoryID: GitRepositoryID, token: Int) async {
    let scheduler = scheduler
    let delay = watcherDelay
    await scheduler.schedule(after: delay) { [weak self] in
      await self?.finishPostMutationQuiet(repositoryID, token: token)
    }
  }

  private func finishPostMutationQuiet(_ repositoryID: GitRepositoryID, token: Int) async {
    guard var state = states[repositoryID], state.postMutationQuiet,
      state.activeMutationIDs.isEmpty
    else { return }
    guard state.postMutationQuietToken == token else {
      await schedulePostMutationQuiet(repositoryID, token: state.postMutationQuietToken)
      return
    }
    state.postMutationQuiet = false
    states[repositoryID] = state
    if state.activeID == nil,
      state.completing == false,
      state.pendingEffect.triggers == [.watcher],
      state.pendingReady
    {
      await promoteOrRun(repositoryID)
    } else {
      await dispatchPending(repositoryID)
    }
    resumeDrainWaitersIfDrained(repositoryID)
  }

  private func schedule(_ repositoryID: GitRepositoryID) async {
    var state = states[repositoryID] ?? RepositoryState()
    state.scheduledToken += 1
    let token = state.scheduledToken
    state.scheduled = true
    states[repositoryID] = state
    let scheduler = scheduler
    let delay = watcherDelay
    await scheduler.schedule(after: delay) { [weak self] in
      await self?.fireScheduled(repositoryID, token: token)
    }
  }

  private func promoteOrRun(_ repositoryID: GitRepositoryID) async {
    guard var state = states[repositoryID], state.activeID == nil else { return }
    state.scheduledToken += 1
    state.scheduled = false
    states[repositoryID] = state
    await fire(repositoryID)
  }

  private func fireScheduled(_ repositoryID: GitRepositoryID, token: Int) async {
    guard var state = states[repositoryID],
      state.scheduled,
      state.scheduledToken == token
    else { return }
    state.scheduled = false
    states[repositoryID] = state
    await fire(repositoryID)
  }

  private func fire(_ repositoryID: GitRepositoryID) async {
    guard var state = states[repositoryID],
      state.activeID == nil,
      state.pendingEffect != .none,
      state.pendingReady,
      state.pendingEffect.triggers != [.watcher]
        || (state.activeMutationIDs.isEmpty && state.postMutationQuiet == false)
    else { return }

    let effect = state.pendingEffect
    let branchRequiredWithoutSidebar = state.pendingBranchRequiredWithoutSidebar
    let receipts = state.consumerReceipts
    let createdAt = state.createdAt ?? Date()
    state.pendingEffect = .none
    state.pendingBranchRequiredWithoutSidebar = false
    state.pendingReady = false
    state.consumerReceipts = []
    state.createdAt = nil
    state.generation += 1
    let activeID = UUID()
    let ownershipLease = GitRefreshOwnershipLease()
    state.activeID = activeID
    state.activeLease = ownershipLease
    state.activeEffect = effect
    state.activeRequestedSlices = nil
    state.activeReceipts = receipts
    state.activeCreatedAt = createdAt
    state.activeGeneration = state.generation
    state.activePublishes = true
    let acquisition = GitRepositoryRefreshAcquisitionIdentity(
      repositoryID: repositoryID,
      generation: state.generation
    )
    let materializedSlices = materializedSlices
    let beforeAcquisition = beforeAcquisition
    let allowsWatcherBranch = allowsWatcherBranch
    let acquire = acquire
    state.activeTask = Task { [weak self] in
      let slices = await materializedSlices(repositoryID)
      guard Task.isCancelled == false,
        await self?.canBeginAcquisition(
          repositoryID, activeID: activeID, ownershipLease: ownershipLease) == true
      else {
        await self?.finish(repositoryID, activeID: activeID, result: nil)
        return
      }
      await beforeAcquisition(repositoryID)
      guard Task.isCancelled == false,
        await self?.canBeginAcquisition(
          repositoryID, activeID: activeID, ownershipLease: ownershipLease) == true,
        Task.isCancelled == false
      else {
        await self?.finish(repositoryID, activeID: activeID, result: nil)
        return
      }
      var requestedSlices = effect.requestedSlices(materializedSlices: slices)
      if effect.triggers.contains(.watcher),
        branchRequiredWithoutSidebar == false,
        await allowsWatcherBranch(repositoryID) == false
      {
        requestedSlices.remove(.branch)
      }
      let request = GitCoalescedRefreshRequest(
        acquisition: acquisition,
        requestedSlices: requestedSlices,
        effect: effect,
        consumerReceipts: receipts,
        createdAt: createdAt,
        ownershipLease: ownershipLease,
        hasSafeCachedState: slices.isEmpty == false
      )
      guard
        await self?.setActiveRequestedSlices(
          request.requestedSlices,
          repositoryID: repositoryID,
          activeID: activeID,
          ownershipLease: ownershipLease
        ) == true
      else {
        await self?.finish(repositoryID, activeID: activeID, result: nil)
        return
      }
      await self?.lifecycle(
        GitRefreshDiagnostic(
          phase: .started,
          repositoryID: repositoryID,
          effect: effect,
          requestedSlices: request.requestedSlices,
          consumerReceipts: receipts,
          refreshGeneration: acquisition.generation,
          cacheHit: request.hasSafeCachedState,
          startedAt: createdAt,
          endedAt: Date()
        )
      )
      let outcome = request.requestedSlices.isEmpty ? nil : await acquire(request)
      await self?.finish(
        repositoryID,
        activeID: activeID,
        result: GitCoalescedRefreshResult(request: request, outcome: outcome)
      )
    }
    states[repositoryID] = state
  }

  private func setActiveRequestedSlices(
    _ slices: Set<GitRepositoryRefreshSlice>,
    repositoryID: GitRepositoryID,
    activeID: UUID,
    ownershipLease: GitRefreshOwnershipLease
  ) -> Bool {
    guard var state = states[repositoryID],
      state.activeID == activeID,
      state.activeLease == ownershipLease,
      state.activePublishes,
      state.removed == false
    else { return false }
    state.activeRequestedSlices = slices
    states[repositoryID] = state
    return true
  }

  private func canBeginAcquisition(
    _ repositoryID: GitRepositoryID,
    activeID: UUID,
    ownershipLease: GitRefreshOwnershipLease
  ) -> Bool {
    guard let state = states[repositoryID] else { return false }
    return state.activeID == activeID
      && state.activeLease == ownershipLease
      && state.activePublishes
      && state.removed == false
      && ownershipLease.withValidAccess { true } == true
  }

  private func finish(
    _ repositoryID: GitRepositoryID,
    activeID: UUID,
    result: GitCoalescedRefreshResult?
  ) async {
    guard var state = states[repositoryID], state.activeID == activeID else { return }
    let shouldPublish = state.activePublishes
    state.activeID = nil
    state.activeTask = nil
    state.activeLease = nil
    state.activeEffect = .none
    state.activeRequestedSlices = nil
    state.activeReceipts = []
    state.activeCreatedAt = nil
    state.activeGeneration = nil
    state.activePublishes = true
    if state.removed {
      let waiters = state.drainWaiters
      states.removeValue(forKey: repositoryID)
      waiters.forEach { $0.resume() }
      return
    }
    if shouldPublish, let result {
      state.completing = true
      states[repositoryID] = state
      let partition = Self.normalized(
        await classifyTerminal(result),
        originalReceipts: result.request.consumerReceipts
      )
      if partition.staleReceipts.isEmpty == false {
        await lifecycle(
          Self.terminalDiagnostic(
            Self.result(result, consumerReceipts: partition.staleReceipts),
            staleReason: partition.staleReason
          )
        )
      }
      if result.request.consumerReceipts.isEmpty || partition.currentReceipts.isEmpty == false {
        let currentResult = Self.result(
          result,
          consumerReceipts: partition.currentReceipts
        )
        await lifecycle(Self.terminalDiagnostic(currentResult))
        await didComplete(currentResult)
      }
      guard var current = states[repositoryID] else { return }
      current.completing = false
      if current.removed {
        let waiters = current.drainWaiters
        states.removeValue(forKey: repositoryID)
        waiters.forEach { $0.resume() }
        return
      }
      states[repositoryID] = current
    } else {
      states[repositoryID] = state
    }

    guard states[repositoryID] != nil else { return }
    await dispatchPending(repositoryID)
    resumeDrainWaitersIfDrained(repositoryID)
  }

  private func resumeDrainWaitersIfDrained(_ repositoryID: GitRepositoryID) {
    guard var state = states[repositoryID], state.isDrained else { return }
    let waiters = state.drainWaiters
    state.drainWaiters.removeAll()
    states[repositoryID] = state
    waiters.forEach { $0.resume() }
  }

  private func cancellationDiagnostic(
    repositoryID: GitRepositoryID,
    state: RepositoryState,
    reason: String
  ) -> GitRefreshDiagnostic? {
    let effect = state.activeID == nil ? state.pendingEffect : state.activeEffect
    guard effect != .none else { return nil }
    let receipts = state.activeID == nil ? state.consumerReceipts : state.activeReceipts
    return GitRefreshDiagnostic(
      phase: .cancelled,
      repositoryID: repositoryID,
      effect: effect,
      requestedSlices: state.activeID == nil ? nil : state.activeRequestedSlices,
      consumerReceipts: receipts,
      refreshGeneration: state.activeGeneration ?? state.ownershipGeneration,
      reason: reason,
      startedAt: state.activeCreatedAt ?? state.createdAt ?? Date(),
      endedAt: Date()
    )
  }

  private static func terminalDiagnostic(
    _ result: GitCoalescedRefreshResult,
    staleReason: String? = nil
  ) -> GitRefreshDiagnostic {
    let outcome = result.outcome
    let error = outcome?.error
    let phase: GitRefreshDiagnosticPhase
    let reason: String?
    if let staleReason {
      phase = .staleDiscarded
      reason = staleReason
    } else if error?.code == .staleResult {
      phase = .staleDiscarded
      reason = "store_rejected_stale_result"
    } else if error?.code == .cancelled {
      phase = .cancelled
      reason = "service_cancelled"
    } else if error != nil {
      phase = .failed
      reason = nil
    } else {
      phase = .completed
      reason = nil
    }
    return GitRefreshDiagnostic(
      phase: phase,
      repositoryID: result.request.acquisition.repositoryID,
      effect: result.request.effect,
      requestedSlices: result.request.requestedSlices,
      consumerReceipts: result.request.consumerReceipts,
      refreshGeneration: result.request.acquisition.generation,
      requestID: outcome?.request.requestID,
      coalescedCount: max(
        1,
        result.request.effect.requestCount + result.request.effect.eventCount
      ),
      cacheHit: result.request.hasSafeCachedState,
      reason: reason,
      diagnosticCode: error?.diagnosticCode,
      operationFamily: error?.operationFamily
        ?? (result.request.effect.operationFamilies.count == 1
          ? result.request.effect.operationFamilies.first : nil),
      startedAt: result.request.createdAt,
      endedAt: Date()
    )
  }

  private static func normalized(
    _ partition: GitRefreshTerminalReceiptPartition,
    originalReceipts: Set<GitRefreshConsumerReceipt>
  ) -> GitRefreshTerminalReceiptPartition {
    let staleReceipts = partition.staleReceipts.intersection(originalReceipts)
    var currentReceipts = partition.currentReceipts
      .intersection(originalReceipts)
      .subtracting(staleReceipts)
    currentReceipts.formUnion(
      originalReceipts.subtracting(staleReceipts).subtracting(currentReceipts)
    )
    return GitRefreshTerminalReceiptPartition(
      currentReceipts: currentReceipts,
      staleReceipts: staleReceipts,
      staleReason: partition.staleReason
    )
  }

  private static func result(
    _ result: GitCoalescedRefreshResult,
    consumerReceipts: Set<GitRefreshConsumerReceipt>
  ) -> GitCoalescedRefreshResult {
    GitCoalescedRefreshResult(
      request: GitCoalescedRefreshRequest(
        acquisition: result.request.acquisition,
        requestedSlices: result.request.requestedSlices,
        effect: result.request.effect,
        consumerReceipts: consumerReceipts,
        createdAt: result.request.createdAt,
        ownershipLease: result.request.ownershipLease,
        hasSafeCachedState: result.request.hasSafeCachedState
      ),
      outcome: result.outcome
    )
  }
}
