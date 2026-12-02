import Foundation
import IbudoCore
import IbudoServices

@MainActor
final class GitRefreshCoordinator {
  typealias ResolveLayout =
    @Sendable (GitRepositoryID, GitRequestID) async throws -> GitRepositoryWatchLayout
  typealias StartWatching =
    @Sendable (GitRepositoryWatchLayout) async -> any GitRepositoryWatchSubscription
  typealias Submit =
    @Sendable (
      GitRepositoryID,
      GitRepositoryRefreshEffect,
      Set<GitRefreshConsumerReceipt>
    ) async -> Void
  typealias RemoveAllDemand = @Sendable (GitRepositoryID) async -> Void
  typealias MutationBoundary =
    @Sendable (GitRepositoryID, GitOperationID) async -> Void

  private struct RepositoryRuntime {
    var demands: [GitRepositoryDemandID: GitRepositoryDemand] = [:]
    var presentedSlices: Set<GitRepositoryRefreshSlice> = [.workingTree]
    var layout: GitRepositoryWatchLayout?
    var subscription: (any GitRepositoryWatchSubscription)?
    var consumer: Task<Void, Never>?
    var watchGeneration = 0
    var watchStartedAt: Date?
    var isInstalling = false
    var installEpoch: Int?
    var pollHistory = GitRemotePollHistoryPolicy()
  }

  private let remotePollInterval: Duration
  private let resolveLayout: ResolveLayout
  private let startWatching: StartWatching
  private let submit: Submit
  private let removeAllDemand: RemoveAllDemand
  private let beginMutationGate: MutationBoundary
  private let endMutationGate: MutationBoundary
  private let diagnostics: GitRefreshDiagnostics
  private var repositories: [GitRepositoryID: RepositoryRuntime] = [:]
  private var sidebarDemands: Set<GitRepositoryDemand> = []
  private var changesPaneDemands: Set<GitRepositoryDemand> = []
  private var sidebarPresentedSlices: [GitRepositoryID: Set<GitRepositoryRefreshSlice>] = [:]
  private var changesPanePresentedSlices: [GitRepositoryID: Set<GitRepositoryRefreshSlice>] = [:]
  private var invalidatedReceipts: [GitRepositoryID: Set<GitRefreshConsumerReceipt>] = [:]
  private var reconcileEpoch = 0
  private var isStopped = false
  private var isStopping = false
  private var stopWaiters: [CheckedContinuation<Void, Never>] = []
  private var pendingRemovalCount = 0
  private var removalWaiters: [CheckedContinuation<Void, Never>] = []
  private var immediateSubmissionCounts: [GitRepositoryID: Int] = [:]
  private var immediateSubmissionWaiters: [CheckedContinuation<Void, Never>] = []

  init(
    resolveLayout: @escaping ResolveLayout,
    startWatching: @escaping StartWatching,
    submit: @escaping Submit,
    removeAllDemand: @escaping RemoveAllDemand,
    beginMutationGate: @escaping MutationBoundary = { _, _ in },
    endMutationGate: @escaping MutationBoundary = { _, _ in },
    diagnostics: GitRefreshDiagnostics = GitRefreshDiagnostics(),
    remotePollInterval: Duration = .seconds(5)
  ) {
    self.remotePollInterval = remotePollInterval
    self.resolveLayout = resolveLayout
    self.startWatching = startWatching
    self.submit = submit
    self.removeAllDemand = removeAllDemand
    self.beginMutationGate = beginMutationGate
    self.endMutationGate = endMutationGate
    self.diagnostics = diagnostics
  }

  func beginMutation(repositoryID: GitRepositoryID, operationID: GitOperationID) async {
    guard isStopped == false else { return }
    await beginMutationGate(repositoryID, operationID)
  }

  func endMutation(repositoryID: GitRepositoryID, operationID: GitOperationID) async {
    await endMutationGate(repositoryID, operationID)
  }

  func reconcile(
    demands: Set<GitRepositoryDemand>,
    presentedSlices: [GitRepositoryID: Set<GitRepositoryRefreshSlice>] = [:]
  ) async {
    sidebarDemands = Set(
      demands.filter {
        if case .sidebar = $0.source { return true }
        return false
      })
    changesPaneDemands = Set(
      demands.filter {
        if case .changesPane = $0.source { return true }
        return false
      })
    sidebarPresentedSlices = presentedSlices
    changesPanePresentedSlices = [:]
    await reconcileCombinedDemands()
  }

  func reconcileSidebarDemands(
    _ demands: Set<GitRepositoryDemand>,
    presentedSlices: [GitRepositoryID: Set<GitRepositoryRefreshSlice>] = [:]
  ) async {
    sidebarDemands = demands
    sidebarPresentedSlices = presentedSlices
    await reconcileCombinedDemands()
  }

  func reconcileChangesPaneDemands(
    _ demands: Set<GitRepositoryDemand>,
    catchUp: Bool = true
  ) async {
    changesPaneDemands = demands
    changesPanePresentedSlices = Dictionary(
      // History feeds the pane's Commits menu; it reloads only on HEAD and ref changes.
      uniqueKeysWithValues: Set(demands.map(\.repositoryID)).map { ($0, [.workingTree, .history]) }
    )
    await reconcileCombinedDemands(allowsConsumerCatchUp: catchUp)
  }

  private func reconcileCombinedDemands(
    allowsConsumerCatchUp: Bool = true
  ) async {
    guard isStopped == false else { return }
    let demands = sidebarDemands.union(changesPaneDemands)
    let presentedSlices = sidebarPresentedSlices.merging(
      changesPanePresentedSlices,
      uniquingKeysWith: { $0.union($1) }
    )
    reconcileEpoch += 1
    let epoch = reconcileEpoch
    diagnostics.recordReconcile(
      phase: .entered,
      epoch: epoch,
      currentEpoch: reconcileEpoch,
      demands: demands,
      allowsConsumerCatchUp: allowsConsumerCatchUp
    )
    func record(
      _ phase: GitReconcileDiagnosticPhase,
      _ operation: GitReconcileAwait? = nil,
      repositoryID: GitRepositoryID
    ) {
      diagnostics.recordReconcile(
        phase: phase,
        epoch: epoch,
        currentEpoch: reconcileEpoch,
        operation: operation,
        repositoryID: repositoryID
      )
    }
    let grouped = Dictionary(grouping: demands) { demand in
      demand.repositoryID
    }
    let removedRepositoryIDs = Set(repositories.keys).subtracting(grouped.keys)
    for repositoryID in removedRepositoryIDs {
      record(.awaitEntered, .removeRepository, repositoryID: repositoryID)
      await removeRepository(repositoryID, reconcileEpoch: epoch)
      record(.awaitReturned, .removeRepository, repositoryID: repositoryID)
      guard isCurrentReconcile(epoch) else {
        record(.superseded, repositoryID: repositoryID)
        return
      }
    }

    for (repositoryID, repositoryDemands) in grouped {
      guard isCurrentReconcile(epoch) else {
        record(.superseded, repositoryID: repositoryID)
        return
      }
      var runtime = repositories[repositoryID] ?? RepositoryRuntime()
      let updatedDemands = Dictionary(
        uniqueKeysWithValues: repositoryDemands.map { ($0.id, $0) }
      )
      let followsSidebar = repositoryDemands.contains {
        if case .sidebar = $0.source { return true }
        return false
      }
      let updatedPresentedSlices = (presentedSlices[repositoryID] ?? [.workingTree]).union(
        followsSidebar ? [.branch, .workingTree] : []
      )
      let previousReceipts = Self.receipts(in: runtime.demands.values)
      let updatedReceipts = Self.receipts(in: updatedDemands.values)
      invalidatedReceipts[repositoryID, default: []].formUnion(
        previousReceipts.subtracting(updatedReceipts)
      )
      invalidatedReceipts[repositoryID]?.subtract(updatedReceipts)
      // Opting out covers only changes-pane demands, which the caller loads directly;
      // sidebar demands and slice growth adopted from a superseded reconcile still catch up.
      let needsConsumerCatchUp =
        updatedDemands.contains { id, demand in
          guard runtime.demands[id] != demand else { return false }
          if allowsConsumerCatchUp { return true }
          if case .changesPane = demand.source { return false }
          return true
        }
        || updatedPresentedSlices.subtracting(runtime.presentedSlices).isEmpty == false
      runtime.demands = updatedDemands
      runtime.presentedSlices = updatedPresentedSlices
      let alreadyWatching = runtime.subscription != nil || runtime.consumer != nil
      repositories[repositoryID] = runtime
      if alreadyWatching, needsConsumerCatchUp {
        record(.awaitEntered, .submitCatchUp, repositoryID: repositoryID)
        await submitCatchUp(
          repositoryID,
          slices: updatedPresentedSlices,
          reconcileEpoch: epoch
        )
        record(.awaitReturned, .submitCatchUp, repositoryID: repositoryID)
      } else if alreadyWatching == false {
        record(.awaitEntered, .installWatchIfNeeded, repositoryID: repositoryID)
        await installWatchIfNeeded(
          repositoryID,
          reconcileEpoch: epoch
        )
        record(.awaitReturned, .installWatchIfNeeded, repositoryID: repositoryID)
        record(.awaitEntered, .submitCatchUp, repositoryID: repositoryID)
        await submitCatchUp(
          repositoryID,
          slices: updatedPresentedSlices,
          reconcileEpoch: epoch
        )
        record(.awaitReturned, .submitCatchUp, repositoryID: repositoryID)
      }
    }
  }

  func submitImmediate(
    repositoryID: GitRepositoryID,
    trigger: GitRepositoryRefreshTrigger,
    slices: Set<GitRepositoryRefreshSlice>,
    consumerReceipts: Set<GitRefreshConsumerReceipt>
  ) async {
    guard isStopped == false, slices.isEmpty == false else { return }
    immediateSubmissionCounts[repositoryID, default: 0] += 1
    await submit(
      repositoryID,
      GitRepositoryRefreshEffect(
        repositorySlices: slices,
        triggers: [trigger],
        requestCount: 1
      ),
      consumerReceipts
    )
    finishImmediateSubmission(repositoryID)
  }

  func submitImmediate(
    repositoryID: GitRepositoryID,
    effect: GitRepositoryRefreshEffect,
    originatingReceipt: GitSidebarRefreshReceipt? = nil,
    consumerReceipts explicitReceipts: Set<GitRefreshConsumerReceipt> = []
  ) async {
    guard isStopped == false, effect != .none else { return }
    immediateSubmissionCounts[repositoryID, default: 0] += 1
    var consumerReceipts = receipts(for: repositoryID).union(explicitReceipts)
    if let originatingReceipt {
      consumerReceipts.insert(.sidebar(originatingReceipt))
    }
    await submit(repositoryID, effect, consumerReceipts)
    finishImmediateSubmission(repositoryID)
  }

  func stop() async {
    if isStopping {
      await waitForStopCompletion()
      return
    }
    guard isStopped == false else { return }
    isStopped = true
    isStopping = true
    reconcileEpoch += 1
    let immediateRepositoryIDs = Set(immediateSubmissionCounts.keys)
    let runtimeRepositoryIDs = Set(repositories.keys)
    for repositoryID in runtimeRepositoryIDs {
      await removeRepository(repositoryID)
    }
    for repositoryID in immediateRepositoryIDs.subtracting(runtimeRepositoryIDs) {
      await removeAllDemand(repositoryID)
    }
    await waitForImmediateSubmissions()
    for repositoryID in immediateRepositoryIDs {
      await removeAllDemand(repositoryID)
    }
    await waitForPendingRemovals()
    for repositoryID in Array(invalidatedReceipts.keys) {
      await diagnostics.clear(repositoryID: repositoryID)
    }
    invalidatedReceipts.removeAll()
    isStopping = false
    let waiters = stopWaiters
    stopWaiters.removeAll()
    waiters.forEach { $0.resume() }
  }

  /// Remote polls skip history while HEAD has not moved since it was last read.
  func recordCompletedRefresh(_ result: GitCoalescedRefreshResult) {
    let repositoryID = result.request.acquisition.repositoryID
    guard let outcome = result.outcome,
      let snapshot = outcome.model?.currentSnapshot ?? outcome.snapshot
    else { return }
    repositories[repositoryID]?.pollHistory.record(successfulSlices: outcome.successfulSlices, snapshot: snapshot)
  }

  func publishableReceipts(
    _ receipts: Set<GitRefreshConsumerReceipt>,
    repositoryID: GitRepositoryID
  ) -> Set<GitRefreshConsumerReceipt> {
    receipts.subtracting(invalidatedReceipts[repositoryID] ?? [])
  }

  func terminalReceiptPartition(
    _ receipts: Set<GitRefreshConsumerReceipt>,
    repositoryID: GitRepositoryID
  ) -> GitRefreshTerminalReceiptPartition {
    let currentReceipts = publishableReceipts(receipts, repositoryID: repositoryID)
    return GitRefreshTerminalReceiptPartition(
      currentReceipts: currentReceipts,
      staleReceipts: receipts.subtracting(currentReceipts)
    )
  }

  #if DEBUG
    func waitForWatchStreamCompletion(repositoryID: GitRepositoryID) async {
      await repositories[repositoryID]?.consumer?.value
    }
  #endif

  private func installWatchIfNeeded(
    _ repositoryID: GitRepositoryID,
    reconcileEpoch: Int? = nil
  ) async {
    guard reconcileEpoch.map(isCurrentReconcile) ?? (isStopped == false) else { return }
    guard var runtime = repositories[repositoryID],
      runtime.demands.isEmpty == false,
      runtime.subscription == nil
    else {
      return
    }
    if case .ssh = repositoryID.endpoint {
      guard runtime.consumer == nil else { return }
      runtime.consumer = Task { @MainActor [weak self] in
        while !Task.isCancelled {
          do { try await Task.sleep(for: self?.remotePollInterval ?? .seconds(5)) } catch { return }
          guard !Task.isCancelled, let self, let current = self.repositories[repositoryID],
            !current.demands.isEmpty else { return }
          await self.submitImmediate(repositoryID: repositoryID, trigger: .watcher,
            slices: current.pollHistory.pollSlices(presented: current.presentedSlices),
            consumerReceipts: Self.receipts(in: current.demands.values))
        }
      }
      repositories[repositoryID] = runtime
      return
    }
    if runtime.isInstalling, runtime.installEpoch != reconcileEpoch {
      runtime.isInstalling = false
    }
    guard runtime.isInstalling == false else { return }
    runtime.isInstalling = true
    runtime.installEpoch = reconcileEpoch
    runtime.watchGeneration += 1
    let generation = runtime.watchGeneration
    repositories[repositoryID] = runtime

    let layout: GitRepositoryWatchLayout
    do {
      layout = try await resolveLayout(
        repositoryID,
        GitRequestID("git-watch-layout-\(UUID().uuidString)")
      )
    } catch {
      guard reconcileEpoch.map(isCurrentReconcile) ?? (isStopped == false) else { return }
      await recordWatchFailure(
        repositoryID: repositoryID,
        generation: generation,
        diagnosticCode: "git_watch_layout_resolution_failed"
      )
      guard reconcileEpoch.map(isCurrentReconcile) ?? (isStopped == false) else { return }
      clearInstalling(repositoryID, generation: generation)
      return
    }

    guard reconcileEpoch.map(isCurrentReconcile) ?? (isStopped == false),
      isCurrent(repositoryID, generation: generation)
    else { return }
    let subscription = await startWatching(layout)
    guard reconcileEpoch.map(isCurrentReconcile) ?? (isStopped == false),
      isCurrent(repositoryID, generation: generation)
    else {
      subscription.stop()
      return
    }
    switch subscription.startOutcome {
    case .failed(let diagnosticCode):
      subscription.stop()
      await recordWatchFailure(
        repositoryID: repositoryID,
        generation: generation,
        diagnosticCode: diagnosticCode
      )
      clearInstalling(repositoryID, generation: generation)
      return
    case .started(let startedAt):
      runtime = repositories[repositoryID] ?? RepositoryRuntime()
      runtime.watchStartedAt = startedAt
    }

    runtime.layout = layout
    runtime.subscription = subscription
    runtime.isInstalling = false
    runtime.installEpoch = nil
    repositories[repositoryID] = runtime
    await diagnostics.recordWatch(
      GitWatchDiagnostic(
        phase: .subscriptionStarted,
        repositoryID: repositoryID,
        generation: generation,
        startedAt: runtime.watchStartedAt,
        endedAt: runtime.watchStartedAt
      )
    )
    await diagnostics.recordWatchRestart(repositoryID: repositoryID)
    guard isActiveWatch(repositoryID, generation: generation) else { return }
    runtime = repositories[repositoryID] ?? RepositoryRuntime()
    runtime.consumer = Task { [weak self] in
      for await item in subscription.items {
        guard Task.isCancelled == false else { return }
        await self?.consume(item, repositoryID: repositoryID, generation: generation)
      }
      await self?.watchStreamEnded(repositoryID: repositoryID, generation: generation)
    }
    repositories[repositoryID] = runtime
  }

  private func consume(
    _ item: GitRepositoryWatchItem,
    repositoryID: GitRepositoryID,
    generation: Int
  ) async {
    guard isActiveWatch(repositoryID, generation: generation) else { return }
    switch item {
    case .event(let event):
      for signal in event.signals {
        await consume(signal, repositoryID: repositoryID, generation: generation)
      }
    case .signal(let signal):
      await consume(signal, repositoryID: repositoryID, generation: generation)
    }
  }

  private func consume(
    _ signal: GitRepositoryWatchSignal,
    repositoryID: GitRepositoryID,
    generation: Int
  ) async {
    guard isActiveWatch(repositoryID, generation: generation) else { return }
    await diagnostics.recordWatch(
      GitWatchDiagnostic(
        phase: .eventReceived,
        repositoryID: repositoryID,
        generation: generation,
        signal: signal
      )
    )
    switch signal {
    case .rootChanged:
      await diagnostics.recordWatch(
        GitWatchDiagnostic(
          phase: .rescanRequested,
          repositoryID: repositoryID,
          generation: generation,
          signal: signal,
          reason: "root_changed"
        )
      )
      await clearWatch(
        repositoryID,
        generation: generation,
        reason: "root_changed",
        cancelConsumer: false
      )
      await installWatchIfNeeded(repositoryID)
      guard isStopped == false, repositories[repositoryID]?.demands.isEmpty == false else {
        return
      }
      let effect = GitRefreshRoutingPolicy.effect(for: .rootChanged)
      await submit(
        repositoryID,
        routed(effect, repositoryID: repositoryID),
        receipts(for: repositoryID)
      )
    case .streamFinished:
      await recordWatchFailure(
        repositoryID: repositoryID,
        generation: generation,
        diagnosticCode: "git_watch_stream_finished"
      )
      await clearWatch(
        repositoryID,
        generation: generation,
        reason: "stream_finished",
        cancelConsumer: false
      )
    case .failure:
      await recordWatchFailure(
        repositoryID: repositoryID,
        generation: generation,
        diagnosticCode: "git_watch_stream_failed"
      )
      await clearWatch(
        repositoryID,
        generation: generation,
        reason: "stream_failed",
        cancelConsumer: false
      )
    default:
      let effect = GitRefreshRoutingPolicy.effect(for: signal)
      guard effect != .none else { return }
      if signal.requiresRescanDiagnostic {
        await diagnostics.recordWatch(
          GitWatchDiagnostic(
            phase: .rescanRequested,
            repositoryID: repositoryID,
            generation: generation,
            signal: signal,
            reason: "event_detail_unavailable"
          )
        )
      }
      await submit(
        repositoryID,
        routed(effect, repositoryID: repositoryID),
        receipts(for: repositoryID)
      )
    }
  }

  private func watchStreamEnded(repositoryID: GitRepositoryID, generation: Int) async {
    guard repositories[repositoryID]?.subscription != nil,
      isCurrent(repositoryID, generation: generation)
    else { return }
    await recordWatchFailure(
      repositoryID: repositoryID,
      generation: generation,
      diagnosticCode: "git_watch_stream_finished"
    )
    await clearWatch(
      repositoryID,
      generation: generation,
      reason: "stream_ended",
      cancelConsumer: false
    )
  }

  private func removeRepository(
    _ repositoryID: GitRepositoryID,
    reconcileEpoch: Int? = nil
  ) async {
    guard let runtime = repositories.removeValue(forKey: repositoryID) else { return }
    pendingRemovalCount += 1
    invalidatedReceipts[repositoryID, default: []].formUnion(
      Self.receipts(in: runtime.demands.values)
    )
    runtime.subscription?.stop()
    if runtime.subscription != nil {
      await diagnostics.recordWatch(
        GitWatchDiagnostic(
          phase: .subscriptionStopped,
          repositoryID: repositoryID,
          generation: runtime.watchGeneration,
          reason: isStopped ? "runtime_stopped" : "demand_removed",
          startedAt: runtime.watchStartedAt,
          endedAt: Date()
        )
      )
    }
    runtime.consumer?.cancel()
    if repositories[repositoryID] == nil {
      await removeAllDemand(repositoryID)
    }
    await runtime.consumer?.value
    if reconcileEpoch.map(isCurrentReconcile) ?? isStopped {
      await diagnostics.clear(repositoryID: repositoryID)
      if repositories[repositoryID] == nil {
        invalidatedReceipts[repositoryID] = nil
      }
    }
    finishRemoval()
  }

  private func clearWatch(
    _ repositoryID: GitRepositoryID,
    generation: Int,
    reason: String,
    cancelConsumer: Bool = true
  ) async {
    guard var runtime = repositories[repositoryID],
      runtime.watchGeneration == generation
    else {
      return
    }
    runtime.subscription?.stop()
    if runtime.subscription != nil {
      await diagnostics.recordWatch(
        GitWatchDiagnostic(
          phase: .subscriptionStopped,
          repositoryID: repositoryID,
          generation: generation,
          reason: reason,
          startedAt: runtime.watchStartedAt,
          endedAt: Date()
        )
      )
    }
    if cancelConsumer {
      runtime.consumer?.cancel()
    }
    runtime.subscription = nil
    runtime.consumer = nil
    runtime.layout = nil
    runtime.watchStartedAt = nil
    runtime.isInstalling = false
    runtime.installEpoch = nil
    repositories[repositoryID] = runtime
  }

  private func recordWatchFailure(
    repositoryID: GitRepositoryID,
    generation: Int,
    diagnosticCode: String
  ) async {
    await diagnostics.recordWatch(
      GitWatchDiagnostic(
        phase: .subscriptionFailed,
        repositoryID: repositoryID,
        generation: generation,
        reason: "watch_unavailable",
        diagnosticCode: diagnosticCode
      )
    )
    await diagnostics.recordAutomaticFailure(
      GitRefreshFailureActivity(
        kind: .watcher,
        repositoryID: repositoryID,
        diagnosticCode: diagnosticCode,
        consumerReceipts: receipts(for: repositoryID)
      )
    )
  }

  private func clearInstalling(_ repositoryID: GitRepositoryID, generation: Int) {
    guard var runtime = repositories[repositoryID],
      runtime.watchGeneration == generation
    else {
      return
    }
    runtime.isInstalling = false
    runtime.installEpoch = nil
    repositories[repositoryID] = runtime
  }

  private func isCurrent(_ repositoryID: GitRepositoryID, generation: Int) -> Bool {
    guard let runtime = repositories[repositoryID] else { return false }
    return runtime.watchGeneration == generation && runtime.demands.isEmpty == false
  }

  private func isActiveWatch(_ repositoryID: GitRepositoryID, generation: Int) -> Bool {
    isCurrent(repositoryID, generation: generation)
      && repositories[repositoryID]?.subscription != nil
  }

  private func isCurrentReconcile(_ epoch: Int) -> Bool {
    isStopped == false && reconcileEpoch == epoch
  }

  private func waitForPendingRemovals() async {
    while pendingRemovalCount > 0 {
      await withCheckedContinuation { removalWaiters.append($0) }
    }
  }

  private func waitForStopCompletion() async {
    guard isStopping else { return }
    await withCheckedContinuation { stopWaiters.append($0) }
  }

  private func waitForImmediateSubmissions() async {
    while immediateSubmissionCounts.isEmpty == false {
      await withCheckedContinuation { immediateSubmissionWaiters.append($0) }
    }
  }

  private func finishImmediateSubmission(_ repositoryID: GitRepositoryID) {
    let remaining = (immediateSubmissionCounts[repositoryID] ?? 1) - 1
    immediateSubmissionCounts[repositoryID] = remaining > 0 ? remaining : nil
    guard immediateSubmissionCounts.isEmpty else { return }
    let waiters = immediateSubmissionWaiters
    immediateSubmissionWaiters.removeAll()
    waiters.forEach { $0.resume() }
  }

  private func finishRemoval() {
    pendingRemovalCount -= 1
    guard pendingRemovalCount == 0 else { return }
    let waiters = removalWaiters
    removalWaiters.removeAll()
    waiters.forEach { $0.resume() }
  }

  private func receipts(for repositoryID: GitRepositoryID)
    -> Set<GitRefreshConsumerReceipt>
  {
    guard let demands = repositories[repositoryID]?.demands.values else { return [] }
    return Self.receipts(in: demands)
  }

  private static func receipts<Demands: Sequence>(
    in demands: Demands
  ) -> Set<GitRefreshConsumerReceipt> where Demands.Element == GitRepositoryDemand {
    Set(
      demands.compactMap { demand in
        switch demand.source {
        case .sidebar(let receipt):
          .sidebar(receipt)
        case .changesPane(let receipt):
          .changesPane(receipt)
        }
      })
  }

  private func submitCatchUp(
    _ repositoryID: GitRepositoryID,
    slices: Set<GitRepositoryRefreshSlice>,
    reconcileEpoch: Int
  ) async {
    guard slices.isEmpty == false, isCurrentReconcile(reconcileEpoch) else { return }
    await submit(
      repositoryID,
      GitRepositoryRefreshEffect(
        repositorySlices: slices,
        triggers: [.context],
        requestCount: 1
      ),
      receipts(for: repositoryID)
    )
  }

  private func routed(
    _ effect: GitRepositoryRefreshEffect,
    repositoryID: GitRepositoryID
  ) -> GitRepositoryRefreshEffect {
    let runtime = repositories[repositoryID]
    var repositorySlices = effect.repositorySlices
    if allowsWatcherBranchAcquisition(repositoryID) == false {
      repositorySlices.remove(.branch)
    }
    repositorySlices.formUnion(
      effect.materializedSliceCandidates.intersection(runtime?.presentedSlices ?? [])
    )
    return GitRepositoryRefreshEffect(
      repositorySlices: repositorySlices,
      invalidatedSlices: effect.invalidatedSlices,
      invalidatesActiveDiffs: effect.invalidatesActiveDiffs,
      operationIDs: effect.operationIDs,
      triggers: effect.triggers,
      eventCount: effect.eventCount,
      requestCount: effect.requestCount
    )
  }

  func allowsWatcherBranchAcquisition(_ repositoryID: GitRepositoryID) -> Bool {
    repositories[repositoryID]?.demands.values.contains {
      if case .sidebar = $0.source { return true }
      return false
    } ?? false
  }
}

extension GitRepositoryWatchSignal {
  fileprivate var requiresRescanDiagnostic: Bool {
    switch self {
    case .droppedDetail, .unknown, .unclassifiable:
      true
    default:
      false
    }
  }
}
