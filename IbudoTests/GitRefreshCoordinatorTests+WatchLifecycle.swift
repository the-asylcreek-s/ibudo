import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import XCTest

@MainActor
extension GitRefreshCoordinatorTests {
  func testFailedWatchStartPublishesCatchUpAndRecordsFailureWithoutFalseStart() async throws {
    let trace = GitRefreshCoordinatorWatchTraceSink()
    let activities = GitRefreshCoordinatorWatchActivityRecorder()
    let diagnostics = GitRefreshDiagnostics(
      traceRecorder: RuntimeTraceRecorder(lineSink: trace.enqueue),
      recordActivity: { await activities.append($0) }
    )
    let refreshes = GitRefreshCoordinatorWatchRefreshRecorder()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      startWatching: { _, _ in
        GitRefreshCoordinatorLifecycleWatch(
          startOutcome: .failed(diagnosticCode: "server_git_watch_unavailable"))
      },
      submit: { _, effect, _ in await refreshes.append(effect) },
      removeAllDemand: { _ in },
      diagnostics: diagnostics
    )

    await coordinator.reconcile(demands: [try watchSidebarDemand(repositoryID)])

    let recordedEffects = await refreshes.effects
    let activityCount = await activities.count
    XCTAssertEqual(recordedEffects.map(\.triggers), [[.context]])
    XCTAssertEqual(activityCount, 1)
    XCTAssertTrue(
      trace.lines.contains {
        $0.contains("\"name\":\"git.watch.subscription_failed\"")
          && $0.contains("server_git_watch_unavailable")
      })
    XCTAssertFalse(
      trace.lines.contains {
        $0.contains("\"name\":\"git.watch.subscription_started\"")
      })
  }

  func testUnexpectedWatchSourceFinishRecordsFailureWhileDemandRemains() async throws {
    let activities = GitRefreshCoordinatorWatchActivityRecorder()
    let diagnostics = GitRefreshDiagnostics(
      recordActivity: { await activities.append($0) }
    )
    let watch = GitRefreshCoordinatorLifecycleWatch(
      startOutcome: .started(at: Date(timeIntervalSince1970: 1))
    )
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      startWatching: { _, _ in watch },
      submit: { _, _, _ in },
      removeAllDemand: { _ in },
      diagnostics: diagnostics
    )

    await coordinator.reconcile(demands: [try watchSidebarDemand(repositoryID)])
    watch.finish()
    await coordinator.waitForWatchStreamCompletion(repositoryID: repositoryID)

    let activityCount = await activities.count
    XCTAssertEqual(activityCount, 1)
  }

  func testScopeChangeDoesNotReportTheStoppedWatchAsFailed() async throws {
    let traceGate = GitRefreshCoordinatorRemovalTraceGate()
    let activities = GitRefreshCoordinatorWatchActivityRecorder()
    let diagnostics = GitRefreshDiagnostics(
      traceRecorder: RuntimeTraceRecorder(lineSink: traceGate.receive),
      recordActivity: { await activities.append($0) }
    )
    let starts = GitRefreshCoordinatorLifecycleCounter()
    let firstWatch = GitRefreshCoordinatorLifecycleWatch()
    let secondWatch = GitRefreshCoordinatorLifecycleWatch()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      startWatching: { _, _ in await starts.increment() == 1 ? firstWatch : secondWatch },
      submit: { _, _, _ in },
      removeAllDemand: { _ in },
      diagnostics: diagnostics
    )
    await coordinator.reconcile(demands: [try watchSidebarDemand(repositoryID)])

    // The stopped watch's stream ends while the stop is still being traced.
    traceGate.arm(for: GitWatchDiagnosticPhase.subscriptionStopped.rawValue)
    let scopeChange = Task { @MainActor in
      await coordinator.reconcile(
        demands: [try self.watchSidebarDemand(repositoryID, needsWorkingTree: false)])
    }
    await traceGate.waitUntilBlocked()
    let streamEnd = Task { @MainActor in
      await coordinator.waitForWatchStreamCompletion(repositoryID: repositoryID)
    }
    await Task.yield()
    traceGate.open()
    try await scopeChange.value
    await streamEnd.value

    let activityCount = await activities.count
    let startCount = await starts.value
    XCTAssertEqual(activityCount, 0)
    XCTAssertEqual(startCount, 2)
    XCTAssertTrue(firstWatch.wasStopped)
    XCTAssertFalse(secondWatch.wasStopped)
  }

  func testRemovedWatchEndingLateLeavesTheReaddedRepositoryWatched() async throws {
    let traceGate = GitRefreshCoordinatorRemovalTraceGate()
    let activities = GitRefreshCoordinatorWatchActivityRecorder()
    let diagnostics = GitRefreshDiagnostics(
      traceRecorder: RuntimeTraceRecorder(lineSink: traceGate.receive),
      recordActivity: { await activities.append($0) }
    )
    let starts = GitRefreshCoordinatorLifecycleCounter()
    let firstWatch = GitRefreshCoordinatorLifecycleWatch(finishesOnStop: false)
    let secondWatch = GitRefreshCoordinatorLifecycleWatch()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      startWatching: { _, _ in await starts.increment() == 1 ? firstWatch : secondWatch },
      submit: { _, _, _ in },
      removeAllDemand: { _ in },
      diagnostics: diagnostics
    )
    let demand = try watchSidebarDemand(repositoryID)
    await coordinator.reconcile(demands: [demand])

    traceGate.arm(for: GitWatchDiagnosticPhase.subscriptionStopped.rawValue)
    let removal = Task { @MainActor in await coordinator.reconcile(demands: []) }
    await traceGate.waitUntilBlocked()
    let readd = Task { @MainActor in await coordinator.reconcile(demands: [demand]) }
    while await starts.value < 2 { await Task.yield() }
    traceGate.open()
    await readd.value

    // The removal waits for the old watch's stream, which ends only now.
    firstWatch.finish()
    await removal.value

    let activityCount = await activities.count
    XCTAssertEqual(activityCount, 0)
    XCTAssertFalse(secondWatch.wasStopped)
  }

  /// Closing an SSH tab fails its watch just before the repository's demand goes away.
  func testRepositoryRemovedWhileItsWatchFailsReportsNothing() async throws {
    let traceGate = GitRefreshCoordinatorRemovalTraceGate()
    let activities = GitRefreshCoordinatorWatchActivityRecorder()
    let diagnostics = GitRefreshDiagnostics(
      traceRecorder: RuntimeTraceRecorder(lineSink: traceGate.receive),
      recordActivity: { await activities.append($0) }
    )
    let watch = GitRefreshCoordinatorLifecycleWatch()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      startWatching: { _, _ in watch },
      submit: { _, _, _ in },
      removeAllDemand: { _ in },
      diagnostics: diagnostics
    )
    await coordinator.reconcile(demands: [try watchSidebarDemand(repositoryID)])

    traceGate.arm(for: GitWatchDiagnosticPhase.eventReceived.rawValue)
    watch.emit(.signal(.failure("server_git_watch_unavailable")))
    await traceGate.waitUntilBlocked()
    let removal = Task { @MainActor in await coordinator.reconcile(demands: []) }
    while watch.wasStopped == false { await Task.yield() }
    traceGate.open()
    await removal.value

    let activityCount = await activities.count
    XCTAssertEqual(activityCount, 0)
  }

  func testProductionFailureFinishSequenceRecordsOneFailureAfterRestartReset() async throws {
    let trace = GitRefreshCoordinatorWatchTraceSink()
    let activities = GitRefreshCoordinatorWatchActivityRecorder()
    let diagnostics = GitRefreshDiagnostics(
      traceRecorder: RuntimeTraceRecorder(lineSink: trace.enqueue),
      recordActivity: { await activities.append($0) }
    )
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let demand = try watchSidebarDemand(repositoryID)
    await diagnostics.recordAutomaticFailure(
      GitRefreshFailureActivity(
        kind: .watcher,
        repositoryID: repositoryID,
        diagnosticCode: "git_watch_stream_failed",
        consumerReceipts: [watchReceipt(demand)]
      )
    )
    let watch = GitRefreshCoordinatorLifecycleWatch(
      startOutcome: .started(at: Date(timeIntervalSince1970: 1)))
    watch.emit(.signal(.failure("server_git_watch_unavailable")))
    watch.emit(.signal(.streamFinished))
    watch.finish()
    let coordinator = GitRefreshCoordinator(
      startWatching: { _, _ in watch },
      submit: { _, _, _ in },
      removeAllDemand: { _ in },
      diagnostics: diagnostics
    )

    await coordinator.reconcile(demands: [demand])
    await activities.waitForCount(2)

    let activityCount = await activities.count
    XCTAssertEqual(activityCount, 2)
    let records = try trace.records()
    let names = records.compactMap { $0["name"] as? String }
    XCTAssertEqual(names.filter { $0 == "git.watch.subscription_failed" }.count, 1)
    XCTAssertLessThan(
      try XCTUnwrap(names.firstIndex(of: "git.watch.subscription_started")),
      try XCTUnwrap(names.firstIndex(of: "git.watch.subscription_failed"))
    )
    XCTAssertFalse(trace.lines.contains { $0.contains("git_watch_stream_finished") })
  }

  func testProductionDemandRebindingPartitionsCurrentAndObsoleteReceipts() async throws {
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      startWatching: { _, _ in GitRefreshCoordinatorLifecycleWatch() },
      submit: { _, _, _ in },
      removeAllDemand: { _ in }
    )
    let oldSidebar = try watchSidebarDemand(repositoryID)
    let oldChanges = try watchDiffDemand(repositoryID)
    await coordinator.reconcile(demands: [oldSidebar, oldChanges])

    let reboundSidebar = try watchSidebarDemand(
      repositoryID,
      contextGeneration: 2,
      providerGeneration: 2,
      sourcePaneContentID: "terminal-rebound"
    )
    await coordinator.reconcile(demands: [reboundSidebar, oldChanges])

    XCTAssertEqual(
      coordinator.terminalReceiptPartition(
        [watchReceipt(oldSidebar), watchReceipt(oldChanges)],
        repositoryID: repositoryID
      ),
      GitRefreshTerminalReceiptPartition(
        currentReceipts: [watchReceipt(oldChanges)],
        staleReceipts: [watchReceipt(oldSidebar)]
      )
    )
    XCTAssertEqual(
      coordinator.terminalReceiptPartition(
        [watchReceipt(reboundSidebar), watchReceipt(oldChanges)],
        repositoryID: repositoryID
      ),
      GitRefreshTerminalReceiptPartition(
        currentReceipts: [watchReceipt(reboundSidebar), watchReceipt(oldChanges)],
        staleReceipts: []
      )
    )
  }

  func testSameRepositoryReaddSurvivesStaleRemovalCleanup() async throws {
    let traceGate = GitRefreshCoordinatorRemovalTraceGate()
    let diagnostics = GitRefreshDiagnostics(
      traceRecorder: RuntimeTraceRecorder(lineSink: traceGate.receive)
    )
    let starts = GitRefreshCoordinatorLifecycleCounter()
    let removals = GitRefreshCoordinatorLifecycleCounter()
    let refreshes = GitRefreshCoordinatorLifecycleRefreshRecorder()
    let firstWatch = GitRefreshCoordinatorLifecycleWatch()
    let secondWatch = GitRefreshCoordinatorLifecycleWatch()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      startWatching: { _, _ in
        await starts.increment() == 1 ? firstWatch : secondWatch
      },
      submit: { _, effect, _ in await refreshes.append(effect) },
      removeAllDemand: { _ in _ = await removals.increment() },
      diagnostics: diagnostics
    )

    await coordinator.reconcile(demands: [try watchSidebarDemand(repositoryID)])
    traceGate.arm(for: GitWatchDiagnosticPhase.subscriptionStopped.rawValue)
    let removal = Task { @MainActor in
      await coordinator.reconcile(demands: [])
    }
    await traceGate.waitUntilBlocked()

    let readd = Task { @MainActor in
      await coordinator.reconcile(
        demands: [try self.watchSidebarDemand(repositoryID, contextGeneration: 2)]
      )
    }
    while await starts.value < 2 {
      await Task.yield()
    }
    traceGate.open()
    await removal.value
    try await readd.value

    secondWatch.emit(.signal(.headReplacement))
    await refreshes.waitForCount(3)

    let removalCount = await removals.value
    let triggers = await refreshes.effects.map(\.triggers)
    XCTAssertEqual(removalCount, 0)
    XCTAssertEqual(
      triggers,
      [
        [.context], [.context], [.watcher],
      ])
    XCTAssertFalse(secondWatch.wasStopped)
  }

  func testSupersedingUnrelatedReconcileStillRemovesOldRepositoryDemand() async throws {
    let traceGate = GitRefreshCoordinatorRemovalTraceGate()
    let diagnostics = GitRefreshDiagnostics(
      traceRecorder: RuntimeTraceRecorder(lineSink: traceGate.receive)
    )
    let starts = GitRefreshCoordinatorLifecycleCounter()
    let removedRoots = GitRefreshCoordinatorRemovedRootRecorder()
    let removedRepositoryID = GitRepositoryID(root: "/tmp/removed")
    let replacementRepositoryID = GitRepositoryID(root: "/tmp/replacement")
    let coordinator = GitRefreshCoordinator(
      startWatching: { _, _ in
        _ = await starts.increment()
        return GitRefreshCoordinatorLifecycleWatch()
      },
      submit: { _, _, _ in },
      removeAllDemand: { repositoryID in await removedRoots.append(repositoryID.root) },
      diagnostics: diagnostics
    )

    await coordinator.reconcile(demands: [try watchSidebarDemand(removedRepositoryID)])
    traceGate.arm(for: GitWatchDiagnosticPhase.subscriptionStopped.rawValue)
    let removal = Task { @MainActor in
      await coordinator.reconcile(demands: [])
    }
    await traceGate.waitUntilBlocked()

    let superseding = Task { @MainActor in
      await coordinator.reconcile(
        demands: [try self.watchSidebarDemand(replacementRepositoryID)]
      )
    }
    while await starts.value < 2 {
      await Task.yield()
    }
    traceGate.open()
    await removal.value
    try await superseding.value

    let values = await removedRoots.values
    XCTAssertEqual(values, [removedRepositoryID.root])
  }

  func testChangesOnlyOptOutKeepsSidebarCatchUpFromSupersededReconcile() async throws {
    let traceGate = GitRefreshCoordinatorRemovalTraceGate()
    let diagnostics = GitRefreshDiagnostics(
      traceRecorder: RuntimeTraceRecorder(lineSink: traceGate.receive)
    )
    let refreshes = GitRefreshCoordinatorLifecycleRefreshRecorder()
    let removedRepositoryID = GitRepositoryID(root: "/tmp/removed")
    let watchedRepositoryID = GitRepositoryID(root: "/tmp/watched")
    let coordinator = GitRefreshCoordinator(
      startWatching: { _, _ in GitRefreshCoordinatorLifecycleWatch() },
      submit: { _, effect, _ in await refreshes.append(effect) },
      removeAllDemand: { _ in },
      diagnostics: diagnostics
    )
    await coordinator.reconcileSidebarDemands([try watchSidebarDemand(removedRepositoryID)])
    await coordinator.reconcileDiffPaneDemands([try watchDiffDemand(watchedRepositoryID)])
    let initialCount = await refreshes.effects.count

    // The sidebar moves to the watched repository; its reconcile suspends while removing the old one.
    traceGate.arm(for: GitWatchDiagnosticPhase.subscriptionStopped.rawValue)
    let sidebarMove = Task { @MainActor in
      await coordinator.reconcileSidebarDemands(
        [try self.watchSidebarDemand(watchedRepositoryID)]
      )
    }
    await traceGate.waitUntilBlocked()

    // A changes-pane reconcile that opted out of catch-up supersedes it.
    await coordinator.reconcileDiffPaneDemands(
      [try watchDiffDemand(watchedRepositoryID, generation: 1)],
      catchUp: false
    )
    let effects = await refreshes.effects.dropFirst(initialCount)
    traceGate.open()
    try await sidebarMove.value

    XCTAssertEqual(effects.map(\.triggers), [[.context]])
    // The changes pane presents history for its Commits menu.
    XCTAssertEqual(effects.map(\.repositorySlices), [[.branch, .workingTree, .history]])
  }

  private func watchSidebarDemand(
    _ repositoryID: GitRepositoryID,
    contextGeneration: Int = 1,
    providerGeneration: UInt64 = 1,
    sourcePaneContentID: PaneContentID = "terminal",
    needsWorkingTree: Bool = true
  ) throws -> GitRepositoryDemand {
    let receipt = try GitSidebarRefreshReceipt(
      workspaceID: "workspace",
      workspaceTabID: "tab",
      sourcePaneContentID: sourcePaneContentID,
      resolvedContextGeneration: contextGeneration,
      terminalProviderGeneration: providerGeneration,
      repositoryID: repositoryID,
      repoRoot: repositoryID.root
    )
    return try GitRepositoryDemand(
      id: GitRepositoryDemandID("sidebar:tab"),
      repositoryID: repositoryID,
      source: .sidebar(receipt),
      needsWorkingTree: needsWorkingTree
    )
  }

  private func watchDiffDemand(
    _ repositoryID: GitRepositoryID,
    generation: Int = 0
  ) throws -> GitRepositoryDemand {
    try GitRepositoryDemand(
      id: GitRepositoryDemandID("changes:changes"),
      repositoryID: repositoryID,
      source: .diffPane(
        GitDiffPaneRefreshReceipt(
          paneContentID: "changes",
          capturedRepositoryID: repositoryID,
          paneAcquisitionGeneration: generation,
          capturedSource: .uncommitted
        )
      )
    )
  }

  private func watchReceipt(_ demand: GitRepositoryDemand) -> GitRefreshConsumerReceipt {
    switch demand.source {
    case .sidebar(let receipt): .sidebar(receipt)
    case .diffPane(let receipt): .diffPane(receipt)
    }
  }
}

private final class GitRefreshCoordinatorLifecycleWatch:
  GitRepositoryWatchSubscription, @unchecked Sendable
{
  let items: AsyncStream<GitRepositoryWatchItem>
  let startOutcome: GitRepositoryWatchStartOutcome
  private let continuation: AsyncStream<GitRepositoryWatchItem>.Continuation
  private let finishesOnStop: Bool

  init(
    startOutcome: GitRepositoryWatchStartOutcome = .started(at: Date()), finishesOnStop: Bool = true
  ) {
    var continuation: AsyncStream<GitRepositoryWatchItem>.Continuation!
    items = AsyncStream { continuation = $0 }
    self.continuation = continuation
    self.startOutcome = startOutcome
    self.finishesOnStop = finishesOnStop
  }

  func finish() {
    continuation.finish()
  }

  var wasStopped: Bool {
    lock.withLock { stopped }
  }

  func emit(_ item: GitRepositoryWatchItem) {
    continuation.yield(item)
  }

  func stop() {
    lock.withLock { stopped = true }
    if finishesOnStop { continuation.finish() }
  }

  private let lock = NSLock()
  private var stopped = false
}

private actor GitRefreshCoordinatorLifecycleCounter {
  private var count = 0

  func increment() -> Int {
    count += 1
    return count
  }

  var value: Int {
    count
  }
}

private actor GitRefreshCoordinatorLifecycleRefreshRecorder {
  private var recordedEffects: [GitRepositoryRefreshEffect] = []

  func append(_ effect: GitRepositoryRefreshEffect) {
    recordedEffects.append(effect)
  }

  func waitForCount(_ count: Int) async {
    while recordedEffects.count < count {
      await Task.yield()
    }
  }

  var effects: [GitRepositoryRefreshEffect] {
    recordedEffects
  }
}

private actor GitRefreshCoordinatorRemovedRootRecorder {
  private var roots: [String] = []

  func append(_ root: String) {
    roots.append(root)
  }

  var values: [String] {
    roots
  }
}

private final class GitRefreshCoordinatorRemovalTraceGate: @unchecked Sendable {
  private let condition = NSCondition()
  private var phase = ""
  private var armed = false
  private var blocked = false
  private var isOpen = false

  func arm(for phase: String) {
    condition.withLock {
      self.phase = phase
      armed = true
      blocked = false
      isOpen = false
    }
  }

  func receive(_ line: String) {
    condition.lock()
    guard armed, line.contains("\"name\":\"\(phase)\"") else {
      condition.unlock()
      return
    }
    armed = false
    blocked = true
    condition.broadcast()
    while !isOpen {
      condition.wait()
    }
    condition.unlock()
  }

  func waitUntilBlocked() async {
    while condition.withLock({ blocked == false }) {
      await Task.yield()
    }
  }

  func open() {
    condition.withLock {
      isOpen = true
      condition.broadcast()
    }
  }
}

private actor GitRefreshCoordinatorWatchRefreshRecorder {
  private var recordedEffects: [GitRepositoryRefreshEffect] = []

  func append(_ effect: GitRepositoryRefreshEffect) {
    recordedEffects.append(effect)
  }

  var effects: [GitRepositoryRefreshEffect] {
    recordedEffects
  }
}

private actor GitRefreshCoordinatorWatchActivityRecorder {
  private var activities: [GitRefreshFailureActivity] = []

  func append(_ activity: GitRefreshFailureActivity) {
    activities.append(activity)
  }

  var count: Int {
    activities.count
  }

  func waitForCount(_ expectedCount: Int) async {
    while activities.count < expectedCount {
      await Task.yield()
    }
  }
}

private final class GitRefreshCoordinatorWatchTraceSink: @unchecked Sendable {
  private let lock = NSLock()
  private var storedLines: [String] = []

  func enqueue(_ line: String) {
    lock.withLock { storedLines.append(line) }
  }

  var lines: [String] {
    lock.withLock { storedLines }
  }

  func records() throws -> [[String: Any]] {
    try lines.map {
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
    }
  }
}
