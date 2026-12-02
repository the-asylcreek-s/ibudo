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
    let service = GitRepositoryWatchService(
      source: GitRefreshCoordinatorFailedStartSource(),
      validator: GitRefreshCoordinatorAcceptingWatchValidator()
    )
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.watchLayout(repositoryID) },
      startWatching: { layout in await service.startWatching(layout) },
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
          && $0.contains("git_watch_fsevents_start_failed")
      })
    XCTAssertFalse(
      trace.lines.contains {
        $0.contains("\"name\":\"git.watch.subscription_started\"")
      })
  }

  func testFailedWatchLayoutResolutionStillPublishesInitialCatchUp() async throws {
    let trace = GitRefreshCoordinatorWatchTraceSink()
    let refreshes = GitRefreshCoordinatorWatchRefreshRecorder()
    let starts = GitRefreshCoordinatorLifecycleCounter()
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { _, _ in throw CancellationError() },
      startWatching: { _ in
        _ = await starts.increment()
        return GitRefreshCoordinatorLifecycleWatch()
      },
      submit: { _, effect, _ in await refreshes.append(effect) },
      removeAllDemand: { _ in },
      diagnostics: GitRefreshDiagnostics(
        traceRecorder: RuntimeTraceRecorder(lineSink: trace.enqueue))
    )

    await coordinator.reconcile(demands: [try watchSidebarDemand(repositoryID)])

    let startCount = await starts.value
    let effects = await refreshes.effects
    XCTAssertEqual(startCount, 0)
    XCTAssertEqual(effects.map(\.triggers), [[.context]])
    XCTAssertTrue(
      trace.lines.contains {
        $0.contains("\"name\":\"git.watch.subscription_failed\"")
          && $0.contains("git_watch_layout_resolution_failed")
      })
  }

  func testUnexpectedWatchSourceFinishRecordsFailureWhileDemandRemains() async throws {
    let trace = GitRefreshCoordinatorWatchTraceSink()
    let activities = GitRefreshCoordinatorWatchActivityRecorder()
    let diagnostics = GitRefreshDiagnostics(
      traceRecorder: RuntimeTraceRecorder(lineSink: trace.enqueue),
      recordActivity: { await activities.append($0) }
    )
    let watch = GitRefreshCoordinatorLifecycleWatch(
      startOutcome: .started(at: Date(timeIntervalSince1970: 1))
    )
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.watchLayout(repositoryID) },
      startWatching: { _ in watch },
      submit: { _, _, _ in },
      removeAllDemand: { _ in },
      diagnostics: diagnostics
    )

    await coordinator.reconcile(demands: [try watchSidebarDemand(repositoryID)])
    watch.finish()
    await coordinator.waitForWatchStreamCompletion(repositoryID: repositoryID)

    let activityCount = await activities.count
    XCTAssertEqual(activityCount, 1)
    XCTAssertTrue(
      trace.lines.contains {
        $0.contains("\"name\":\"git.watch.subscription_failed\"")
          && $0.contains("git_watch_stream_finished")
      })
    let stopped = try XCTUnwrap(
      trace.records().first { $0["name"] as? String == "git.watch.subscription_stopped" }
    )
    let attributes = try XCTUnwrap(stopped["attributes"] as? [String: Any])
    XCTAssertGreaterThan(try XCTUnwrap(attributes["duration.ms"] as? Double), 1_000)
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
    let service = GitRepositoryWatchService(
      source: GitRefreshCoordinatorImmediateFailureSource(),
      validator: GitRefreshCoordinatorAcceptingWatchValidator()
    )
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.watchLayout(repositoryID) },
      startWatching: { layout in await service.startWatching(layout) },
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
      resolveLayout: { repositoryID, _ in try Self.watchLayout(repositoryID) },
      startWatching: { _ in GitRefreshCoordinatorLifecycleWatch() },
      submit: { _, _, _ in },
      removeAllDemand: { _ in }
    )
    let oldSidebar = try watchSidebarDemand(repositoryID)
    let oldChanges = try watchChangesDemand(repositoryID)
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
      resolveLayout: { repositoryID, _ in try Self.watchLayout(repositoryID) },
      startWatching: { _ in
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
      resolveLayout: { repositoryID, _ in try Self.watchLayout(repositoryID) },
      startWatching: { _ in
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
      resolveLayout: { repositoryID, _ in try Self.watchLayout(repositoryID) },
      startWatching: { _ in GitRefreshCoordinatorLifecycleWatch() },
      submit: { _, effect, _ in await refreshes.append(effect) },
      removeAllDemand: { _ in },
      diagnostics: diagnostics
    )
    await coordinator.reconcileSidebarDemands([try watchSidebarDemand(removedRepositoryID)])
    await coordinator.reconcileChangesPaneDemands([try watchChangesDemand(watchedRepositoryID)])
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
    await coordinator.reconcileChangesPaneDemands(
      [try watchChangesDemand(watchedRepositoryID, generation: 1)],
      catchUp: false
    )
    let effects = await refreshes.effects.dropFirst(initialCount)
    traceGate.open()
    try await sidebarMove.value

    XCTAssertEqual(effects.map(\.triggers), [[.context]])
    // The changes pane presents history for its Commits menu.
    XCTAssertEqual(effects.map(\.repositorySlices), [[.branch, .workingTree, .history]])
  }

  func testSupersededReconcileTracesAwaitReturnAndExit() async throws {
    let trace = GitRefreshCoordinatorWatchTraceSink()
    let gate = GitRefreshCoordinatorRemovalTraceGate()
    let coordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, _ in try Self.watchLayout(repositoryID) },
      startWatching: { _ in GitRefreshCoordinatorLifecycleWatch() },
      submit: { _, _, _ in },
      removeAllDemand: { _ in },
      diagnostics: GitRefreshDiagnostics(
        traceRecorder: RuntimeTraceRecorder(lineSink: { line in
          trace.enqueue(line)
          gate.receive(line)
        })
      )
    )
    let oldRepository = GitRepositoryID(root: "/tmp/old-private-repository")
    let newRepository = GitRepositoryID(root: "/tmp/new-private-repository")
    await coordinator.reconcile(demands: [try watchSidebarDemand(oldRepository)])
    gate.arm(for: GitWatchDiagnosticPhase.subscriptionStopped.rawValue)
    let reconcile = Task { @MainActor in
      await coordinator.reconcile(
        demands: [try self.watchChangesDemand(newRepository, generation: 7)]
      )
    }
    await gate.waitUntilBlocked()
    await coordinator.reconcile(demands: [])
    gate.open()
    try await reconcile.value

    let records = try trace.records().filter {
      ($0["name"] as? String)?.hasPrefix("git.refresh.reconcile_") == true
        && ($0["attributes"] as? [String: Any])?["reconcile.epoch"] as? Int == 2
    }
    XCTAssertEqual(records.compactMap { $0["name"] as? String }, [
      "git.refresh.reconcile_entered",
      "git.refresh.reconcile_await_entered",
      "git.refresh.reconcile_await_returned",
      "git.refresh.reconcile_superseded",
    ])
    let attributes = try records.map {
      try XCTUnwrap($0["attributes"] as? [String: Any])
    }
    XCTAssertEqual(attributes.first?["changes_pane.receipts"] as? String, "changes:7")
    XCTAssertEqual(attributes.first?["reconcile.allows_consumer_catch_up"] as? Bool, true)
    XCTAssertFalse(try XCTUnwrap(attributes.first?["repository.identities"] as? String).isEmpty)
    for attribute in attributes.dropFirst().prefix(2) {
      XCTAssertEqual(attribute["reconcile.await"] as? String, "remove_repository")
    }
    XCTAssertEqual(attributes.map { $0["reconcile.current_epoch"] as? Int }, [2, 2, 3, 3])
    XCTAssertFalse(trace.lines.contains { $0.contains(oldRepository.root) || $0.contains(newRepository.root) })
  }

  private func watchSidebarDemand(
    _ repositoryID: GitRepositoryID,
    contextGeneration: Int = 1,
    providerGeneration: UInt64 = 1,
    sourcePaneContentID: PaneContentID = "terminal"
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
      source: .sidebar(receipt)
    )
  }

  private func watchChangesDemand(
    _ repositoryID: GitRepositoryID,
    generation: Int = 0
  ) throws -> GitRepositoryDemand {
    try GitRepositoryDemand(
      id: GitRepositoryDemandID("changes:changes"),
      repositoryID: repositoryID,
      source: .changesPane(
        GitChangesPaneRefreshReceipt(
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
    case .changesPane(let receipt): .changesPane(receipt)
    }
  }

  nonisolated private static func watchLayout(
    _ repositoryID: GitRepositoryID
  ) throws -> GitRepositoryWatchLayout {
    try GitRepositoryWatchLayout(
      repositoryID: repositoryID,
      worktreeRoot: repositoryID.root,
      worktreeGitDirectory: "\(repositoryID.root)/.git",
      commonGitDirectory: "\(repositoryID.root)/.git",
      indexPath: "\(repositoryID.root)/.git/index",
      headPath: "\(repositoryID.root)/.git/HEAD",
      refsDirectory: "\(repositoryID.root)/.git/refs",
      packedRefsPath: "\(repositoryID.root)/.git/packed-refs",
      stashRefPath: "\(repositoryID.root)/.git/refs/stash"
    )
  }
}

private struct GitRefreshCoordinatorFailedStartSource: GitRepositoryWatchSourceStreaming {
  func stream(for layout: GitRepositoryWatchLayout) async -> GitRepositoryRawWatchSession {
    let items = AsyncStream<GitRepositoryRawWatchItem> { continuation in
      continuation.yield(.failure("Unable to start Git FSEvents stream"))
      continuation.finish()
    }
    return GitRepositoryRawWatchSession(
      items: items,
      startOutcome: .failed(diagnosticCode: "git_watch_fsevents_start_failed")
    )
  }
}

private struct GitRefreshCoordinatorImmediateFailureSource: GitRepositoryWatchSourceStreaming {
  func stream(for layout: GitRepositoryWatchLayout) async -> GitRepositoryRawWatchSession {
    let items = AsyncStream<GitRepositoryRawWatchItem> { continuation in
      continuation.yield(.failure("raw stream failure"))
      continuation.finish()
    }
    return GitRepositoryRawWatchSession(
      items: items,
      startOutcome: .started(at: Date(timeIntervalSince1970: 1))
    )
  }
}

private struct GitRefreshCoordinatorAcceptingWatchValidator:
  GitRepositoryWatchLayoutValidating
{
  func validate(
    _ layout: GitRepositoryWatchLayout,
    requestID: GitRequestID
  ) async throws -> GitRepositoryWatchLayout {
    layout
  }
}

private final class GitRefreshCoordinatorLifecycleWatch:
  GitRepositoryWatchSubscription, @unchecked Sendable
{
  let items: AsyncStream<GitRepositoryWatchItem>
  let startOutcome: GitRepositoryWatchStartOutcome
  private let continuation: AsyncStream<GitRepositoryWatchItem>.Continuation

  init(startOutcome: GitRepositoryWatchStartOutcome = .started(at: Date())) {
    var continuation: AsyncStream<GitRepositoryWatchItem>.Continuation!
    items = AsyncStream { continuation = $0 }
    self.continuation = continuation
    self.startOutcome = startOutcome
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
    continuation.finish()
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
