import Foundation
import IbudoCore
import IbudoServices

@MainActor
final class GitRefreshCoordinator {
  typealias StartWatching =
    @Sendable (GitRepositoryID, GitRepositoryWatchScope) async -> any GitRepositoryWatchSubscription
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
    var subscription: (any GitRepositoryWatchSubscription)?
    var consumer: Task<Void, Never>?
    var watchGeneration = 0
    var watchStartedAt: Date?
    /// The scope the running watch or poll was opened with.
    var watchScope: GitRepositoryWatchScope?
    var isInstalling = false
    var installEpoch: Int?
    var pollHistory = GitRemotePollHistoryPolicy()
    var restart: Task<Void, Never>?
    var restartBackoff = RetryBackoff()
    /// An SSH watch that failed to start or died without a change reported since.
    var watchFailures = 0
    /// An SSH repository whose host cannot watch it, or whose watch keeps failing, polls instead
    /// until its demand goes away.
    var pollsInstead = false
    /// Nothing watched the repository for a while, so a config write can have been missed.
    var missedConfigWrites = true

    var needsWorkingTree: Bool { demands.values.contains { $0.needsWorkingTree } }
  }

  /// An SSH watch that fails this many times in a row gives way to the poll.
  private static let sshWatchFailureLimit = 3

  private let remotePollInterval: Duration
  private let restartBackoff: RetryBackoff
  private let startWatching: StartWatching
  private let submit: Submit
  private let removeAllDemand: RemoveAllDemand
  private let beginMutationGate: MutationBoundary
  private let endMutationGate: MutationBoundary
  private let diagnostics: GitRefreshDiagnostics
  /// A watch reported that the repository is gone. The owner re-resolves its targets; dropping
  /// the demand then ends the restarts.
  var repositoryGone: (@MainActor (GitRepositoryID) -> Void)?
  /// The repository's config was written, or can have been. Another of its worktrees that
  /// switches reports this too.
  var configChanged: (@MainActor (GitRepositoryID) -> Void)?
  private var repositories: [GitRepositoryID: RepositoryRuntime] = [:]
  private var sidebarDemands: Set<GitRepositoryDemand> = []
  private var diffPaneDemands: Set<GitRepositoryDemand> = []
  private var sidebarPresentedSlices: [GitRepositoryID: Set<GitRepositoryRefreshSlice>] = [:]
  private var diffPanePresentedSlices: [GitRepositoryID: Set<GitRepositoryRefreshSlice>] = [:]
  private var invalidatedReceipts: [GitRepositoryID: Set<GitRefreshConsumerReceipt>] = [:]
  private var reconcileEpoch = 0
  /// Shared by all repositories, so a removed watch never matches the one of a re-added repository.
  private var lastWatchGeneration = 0
  private var isStopped = false
  private var isStopping = false
  private var stopWaiters: [CheckedContinuation<Void, Never>] = []
  private var pendingRemovalCount = 0
  private var removalWaiters: [CheckedContinuation<Void, Never>] = []
  private var immediateSubmissionCounts: [GitRepositoryID: Int] = [:]
  private var immediateSubmissionWaiters: [CheckedContinuation<Void, Never>] = []

  init(
    startWatching: @escaping StartWatching,
    submit: @escaping Submit,
    removeAllDemand: @escaping RemoveAllDemand,
    beginMutationGate: @escaping MutationBoundary = { _, _ in },
    endMutationGate: @escaping MutationBoundary = { _, _ in },
    diagnostics: GitRefreshDiagnostics = GitRefreshDiagnostics(),
    remotePollInterval: Duration = .seconds(5),
    restartBackoff: RetryBackoff = RetryBackoff(maximum: .seconds(30))
  ) {
    self.remotePollInterval = remotePollInterval
    self.restartBackoff = restartBackoff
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
    diffPaneDemands = Set(
      demands.filter {
        if case .diffPane = $0.source { return true }
        return false
      })
    sidebarPresentedSlices = presentedSlices
    diffPanePresentedSlices = [:]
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

  func reconcileDiffPaneDemands(
    _ demands: Set<GitRepositoryDemand>,
    catchUp: Bool = true
  ) async {
    diffPaneDemands = demands
    diffPanePresentedSlices = Dictionary(
      // History feeds the pane's Commits menu; it reloads only on HEAD and ref changes.
      uniqueKeysWithValues: Set(demands.map(\.repositoryID)).map { ($0, [.workingTree, .history]) }
    )
    await reconcileCombinedDemands(allowsConsumerCatchUp: catchUp)
  }

  private func reconcileCombinedDemands(
    allowsConsumerCatchUp: Bool = true
  ) async {
    guard isStopped == false else { return }
    let demands = sidebarDemands.union(diffPaneDemands)
    let presentedSlices = sidebarPresentedSlices.merging(
      diffPanePresentedSlices,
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
      var runtime = repositories[repositoryID] ?? RepositoryRuntime(restartBackoff: restartBackoff)
      let updatedDemands = Dictionary(
        uniqueKeysWithValues: repositoryDemands.map { ($0.id, $0) }
      )
      let followsSidebar = repositoryDemands.contains {
        if case .sidebar = $0.source { return true }
        return false
      }
      let needsWorkingTree = repositoryDemands.contains { $0.needsWorkingTree }
      var updatedPresentedSlices = (presentedSlices[repositoryID] ?? [.workingTree]).union(
        followsSidebar ? [.branch, .workingTree] : []
      )
      if needsWorkingTree == false { updatedPresentedSlices.remove(.workingTree) }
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
          // The tier is the repository's, so a demand turning it on or off is no new consumer.
          guard runtime.demands[id]?.source != demand.source else { return false }
          if allowsConsumerCatchUp { return true }
          if case .diffPane = demand.source { return false }
          return true
        }
        || updatedPresentedSlices.subtracting(runtime.presentedSlices).isEmpty == false
      runtime.demands = updatedDemands
      runtime.presentedSlices = updatedPresentedSlices
      repositories[repositoryID] = runtime
      let desiredScope = Self.watchScope(needsWorkingTree: needsWorkingTree)
      var narrowed = false
      if runtime.watchScope != nil, runtime.watchScope != desiredScope {
        // One watch per repository: a scope change reopens it. Widening catches up on the gap;
        // narrowing shows nothing new, and closing the palette must not cost a refresh.
        await clearWatch(
          repositoryID, generation: runtime.watchGeneration, reason: "scope_changed")
        guard isCurrentReconcile(epoch) else {
          record(.superseded, repositoryID: repositoryID)
          return
        }
        runtime = repositories[repositoryID] ?? runtime
        narrowed = desiredScope != .all
      }
      let alreadyWatching = runtime.subscription != nil || runtime.consumer != nil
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
        // An SSH host that cannot watch is polled for the working tree only; metadata alone has no reader.
        let unwatched = repositories[repositoryID]?.pollsInstead == true && desiredScope != .all
        if unwatched == false, narrowed == false || needsConsumerCatchUp {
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
  }

  private static func watchScope(needsWorkingTree: Bool) -> GitRepositoryWatchScope {
    needsWorkingTree ? .all : .metadata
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
    let scope = Self.watchScope(needsWorkingTree: runtime.needsWorkingTree)
    if runtime.pollsInstead {
      // A poll reads the working tree too, so metadata alone is not worth one.
      if scope == .all { startPoll(repositoryID, scope: scope, runtime: runtime) }
      reportMissedConfigWrites(repositoryID)
      return
    }
    if runtime.isInstalling, runtime.installEpoch != reconcileEpoch {
      runtime.isInstalling = false
    }
    guard runtime.isInstalling == false else { return }
    runtime.isInstalling = true
    runtime.installEpoch = reconcileEpoch
    lastWatchGeneration += 1
    let generation = lastWatchGeneration
    runtime.watchGeneration = generation
    repositories[repositoryID] = runtime

    guard reconcileEpoch.map(isCurrentReconcile) ?? (isStopped == false),
      isCurrent(repositoryID, generation: generation)
    else { return }
    let subscription = await startWatching(repositoryID, scope)
    guard reconcileEpoch.map(isCurrentReconcile) ?? (isStopped == false),
      isCurrent(repositoryID, generation: generation)
    else {
      subscription.stop()
      return
    }
    switch subscription.startOutcome {
    case .failed(let diagnosticCode):
      subscription.stop()
      repositories[repositoryID]?.missedConfigWrites = true
      if fallsBackToPoll(repositoryID, unsupported: diagnosticCode == gitWatchUnsupportedCode) {
        clearInstalling(repositoryID, generation: generation)
        await installWatchIfNeeded(repositoryID, reconcileEpoch: reconcileEpoch)
        return
      }
      await recordWatchFailure(
        repositoryID: repositoryID,
        generation: generation,
        diagnosticCode: diagnosticCode
      )
      clearInstalling(repositoryID, generation: generation)
      scheduleWatchRestart(
        repositoryID, generation: generation, startedAt: nil,
        repositoryGone: diagnosticCode == gitWatchInvalidRepositoryCode)
      return
    case .started(let startedAt):
      runtime = repositories[repositoryID] ?? RepositoryRuntime(restartBackoff: restartBackoff)
      runtime.watchStartedAt = startedAt
    }

    runtime.subscription = subscription
    runtime.watchScope = scope
    runtime.restart?.cancel()
    runtime.restart = nil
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
    runtime = repositories[repositoryID] ?? RepositoryRuntime(restartBackoff: restartBackoff)
    runtime.consumer = Task { [weak self] in
      for await item in subscription.items {
        guard Task.isCancelled == false else { return }
        await self?.consume(item, repositoryID: repositoryID, generation: generation)
      }
      await self?.watchStreamEnded(repositoryID: repositoryID, generation: generation)
    }
    repositories[repositoryID] = runtime
    reportMissedConfigWrites(repositoryID)
  }

  private func reportMissedConfigWrites(_ repositoryID: GitRepositoryID) {
    guard repositories[repositoryID]?.missedConfigWrites == true else { return }
    repositories[repositoryID]?.missedConfigWrites = false
    configChanged?(repositoryID)
  }

  /// The poll that stands in for a watch the host of an SSH repository cannot give.
  private func startPoll(
    _ repositoryID: GitRepositoryID, scope: GitRepositoryWatchScope, runtime: RepositoryRuntime
  ) {
    guard runtime.consumer == nil else { return }
    var runtime = runtime
    runtime.watchScope = scope
    runtime.consumer = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: self?.remotePollInterval ?? .seconds(5)) } catch { return }
        guard !Task.isCancelled, let self, let current = self.repositories[repositoryID],
          !current.demands.isEmpty
        else { return }
        await self.submitImmediate(
          repositoryID: repositoryID, trigger: .watcher,
          slices: current.pollHistory.pollSlices(presented: current.presentedSlices),
          consumerReceipts: Self.receipts(in: current.demands.values))
      }
    }
    repositories[repositoryID] = runtime
  }

  /// Counts a failed SSH watch and says whether the repository polls from now on.
  private func fallsBackToPoll(_ repositoryID: GitRepositoryID, unsupported: Bool) -> Bool {
    guard case .ssh = repositoryID.endpoint, var runtime = repositories[repositoryID] else { return false }
    runtime.watchFailures += 1
    if unsupported || runtime.watchFailures >= Self.sshWatchFailureLimit { runtime.pollsInstead = true }
    repositories[repositoryID] = runtime
    return runtime.pollsInstead
  }

  private func consume(
    _ item: GitRepositoryWatchItem,
    repositoryID: GitRepositoryID,
    generation: Int
  ) async {
    guard isActiveWatch(repositoryID, generation: generation) else { return }
    switch item {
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
    // Closing an SSH tab fails its watch just before the demand goes, which is no failure to report.
    guard isActiveWatch(repositoryID, generation: generation) else { return }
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
      repositories[repositoryID]?.missedConfigWrites = true
      await installWatchIfNeeded(repositoryID)
      guard isStopped == false, repositories[repositoryID]?.demands.isEmpty == false else {
        return
      }
      await submitRouted(
        GitRefreshRoutingPolicy.effect(for: .rootChanged), repositoryID: repositoryID)
    case .streamFinished:
      await watchDied(
        repositoryID: repositoryID, generation: generation,
        reason: "stream_finished", diagnosticCode: "git_watch_stream_finished")
    case .failure(let code):
      await watchDied(
        repositoryID: repositoryID, generation: generation,
        reason: "stream_failed", diagnosticCode: "git_watch_stream_failed",
        repositoryGone: code == gitWatchInvalidRepositoryCode,
        unsupported: code == gitWatchUnsupportedCode)
    default:
      repositories[repositoryID]?.watchFailures = 0
      if signal == .configChanged || signal.requiresRescanDiagnostic { configChanged?(repositoryID) }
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
      await submitRouted(effect, repositoryID: repositoryID)
    }
  }

  private func watchStreamEnded(repositoryID: GitRepositoryID, generation: Int) async {
    guard repositories[repositoryID]?.subscription != nil,
      isCurrent(repositoryID, generation: generation)
    else { return }
    await watchDied(
      repositoryID: repositoryID, generation: generation,
      reason: "stream_ended", diagnosticCode: "git_watch_stream_finished")
  }

  /// Nothing else starts a dead watch again while demand remains.
  private func watchDied(
    repositoryID: GitRepositoryID, generation: Int, reason: String, diagnosticCode: String,
    repositoryGone: Bool = false, unsupported: Bool = false
  ) async {
    let startedAt = repositories[repositoryID]?.watchStartedAt
    // A watch that outlived the cap was healthy, so its death starts the count over.
    if let startedAt, Duration.seconds(Date().timeIntervalSince(startedAt)) > restartBackoff.maximum {
      repositories[repositoryID]?.watchFailures = 0
    }
    repositories[repositoryID]?.missedConfigWrites = true
    if fallsBackToPoll(repositoryID, unsupported: unsupported) {
      await clearWatch(repositoryID, generation: generation, reason: reason, cancelConsumer: false)
      await installWatchIfNeeded(repositoryID)
      return
    }
    await recordWatchFailure(
      repositoryID: repositoryID, generation: generation, diagnosticCode: diagnosticCode)
    await clearWatch(repositoryID, generation: generation, reason: reason, cancelConsumer: false)
    scheduleWatchRestart(
      repositoryID, generation: generation, startedAt: startedAt, repositoryGone: repositoryGone)
  }

  /// A gone repository keeps its backoff too: the owner may find it again, and only dropping
  /// the demand cancels the restart. Only a call that schedules a restart reports, so a
  /// repository that stays unwatchable reports once per backoff step.
  private func scheduleWatchRestart(
    _ repositoryID: GitRepositoryID, generation: Int, startedAt: Date?, repositoryGone: Bool = false
  ) {
    guard isStopped == false, isCurrent(repositoryID, generation: generation),
      var runtime = repositories[repositoryID],
      runtime.subscription == nil, runtime.restart == nil
    else { return }
    // A watch that outlived the cap was healthy, so its death starts the backoff over.
    if let startedAt, Duration.seconds(Date().timeIntervalSince(startedAt)) > runtime.restartBackoff.maximum {
      runtime.restartBackoff.reset()
    }
    let delay = runtime.restartBackoff.nextDelay()
    runtime.restart = Task { @MainActor [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      await self?.restartWatch(repositoryID)
    }
    repositories[repositoryID] = runtime
    if repositoryGone { self.repositoryGone?(repositoryID) }
  }

  private func restartWatch(_ repositoryID: GitRepositoryID) async {
    guard isStopped == false, var runtime = repositories[repositoryID] else { return }
    runtime.restart = nil
    repositories[repositoryID] = runtime
    await installWatchIfNeeded(repositoryID)
    guard repositories[repositoryID]?.subscription != nil else { return }
    // The gap may hide a change.
    await submitRouted(
      GitRefreshRoutingPolicy.effect(for: .droppedDetail), repositoryID: repositoryID)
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
    runtime.restart?.cancel()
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
    let subscription = runtime.subscription
    let startedAt = runtime.watchStartedAt
    if cancelConsumer {
      runtime.consumer?.cancel()
    }
    runtime.subscription = nil
    runtime.consumer = nil
    runtime.watchStartedAt = nil
    runtime.watchScope = nil
    runtime.isInstalling = false
    runtime.installEpoch = nil
    // Stopping ends the stream, so clear the watch first or its consumer reports it as failed.
    repositories[repositoryID] = runtime
    guard let subscription else { return }
    subscription.stop()
    await diagnostics.recordWatch(
      GitWatchDiagnostic(
        phase: .subscriptionStopped,
        repositoryID: repositoryID,
        generation: generation,
        reason: reason,
        startedAt: startedAt,
        endedAt: Date()
      )
    )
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
        case .diffPane(let receipt):
          .diffPane(receipt)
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

  private func submitRouted(
    _ effect: GitRepositoryRefreshEffect, repositoryID: GitRepositoryID
  ) async {
    let routed = routed(effect, repositoryID: repositoryID)
    guard routed.repositorySlices.isEmpty == false
      || routed.materializedSliceCandidates.isEmpty == false
      || routed.invalidatedSlices.isEmpty == false || routed.invalidatesActiveDiffs
    else { return }
    await submit(repositoryID, routed, receipts(for: repositoryID))
  }

  /// Without working-tree demand a watch event refreshes metadata only: nothing shows the status,
  /// and no diff is open to go stale.
  private func routed(
    _ effect: GitRepositoryRefreshEffect,
    repositoryID: GitRepositoryID
  ) -> GitRepositoryRefreshEffect {
    let runtime = repositories[repositoryID]
    let needsWorkingTree = runtime?.needsWorkingTree ?? true
    var repositorySlices = effect.repositorySlices
    if allowsWatcherBranchAcquisition(repositoryID) == false {
      repositorySlices.remove(.branch)
    }
    if needsWorkingTree == false {
      repositorySlices.remove(.workingTree)
    }
    repositorySlices.formUnion(
      effect.materializedSliceCandidates.intersection(runtime?.presentedSlices ?? [])
    )
    return GitRepositoryRefreshEffect(
      repositorySlices: repositorySlices,
      invalidatedSlices: effect.invalidatedSlices,
      invalidatesActiveDiffs: effect.invalidatesActiveDiffs && needsWorkingTree,
      operationIDs: effect.operationIDs,
      triggers: effect.triggers,
      eventCount: effect.eventCount,
      requestCount: effect.requestCount,
      changedPaths: effect.changedPaths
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
