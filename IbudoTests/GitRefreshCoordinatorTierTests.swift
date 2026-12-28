import Foundation
import IbudoCore
import IbudoServices
import XCTest

/// Metadata stays live for the repository on screen; the working tree is watched only while
/// something shows it.
@MainActor
final class GitRefreshCoordinatorTierTests: XCTestCase {
  private let repositoryID = GitRepositoryID(root: "/tmp/tier-project")

  func testMetadataOnlyDemandOpensMetadataWatchAndIgnoresWorkingTreeSignals() async throws {
    let harness = TierHarness()
    let coordinator = harness.makeCoordinator()

    await coordinator.reconcile(
      demands: [try demand(needsWorkingTree: false)],
      presentedSlices: [repositoryID: [.branch, .workingTree, .history]])
    XCTAssertEqual(harness.scopes, [.metadata])
    let catchUp = await harness.refreshes.waitForCount(1)
    XCTAssertEqual(catchUp[0].repositorySlices, [.branch, .history])

    let watch = try XCTUnwrap(harness.watches.last)
    watch.emit(.signal(.worktreeContent(.changed)))
    watch.emit(.signal(.indexReplacement))
    watch.emit(.signal(.refsChanged))
    let effects = await harness.refreshes.waitForCount(2)

    XCTAssertEqual(effects[1].repositorySlices, [.branch, .history], "status is not read without a viewer")
    XCTAssertFalse(effects[1].invalidatesActiveDiffs)
    XCTAssertEqual(effects[1].invalidatedSlices, [.history])
    await coordinator.stop()
  }

  func testWorkingTreeDemandReopensWatchWithAllScopeAndCatchesUp() async throws {
    let harness = TierHarness()
    let coordinator = harness.makeCoordinator()
    await coordinator.reconcile(demands: [try demand(needsWorkingTree: false)])
    let first = try XCTUnwrap(harness.watches.last)

    await coordinator.reconcile(demands: [try demand(needsWorkingTree: true)])

    XCTAssertEqual(harness.scopes, [.metadata, .all])
    XCTAssertTrue(first.wasStopped, "one watch per repository")
    let effects = await harness.refreshes.waitForCount(2)
    XCTAssertEqual(effects[1].triggers, [.context])
    XCTAssertTrue(effects[1].repositorySlices.contains(.workingTree))

    harness.watches[1].emit(.signal(.worktreeContent(.changed)))
    let afterEvent = await harness.refreshes.waitForCount(3)
    XCTAssertEqual(afterEvent[2].repositorySlices, [.workingTree])
    XCTAssertTrue(afterEvent[2].invalidatesActiveDiffs)
    await coordinator.stop()
  }

  func testDroppingWorkingTreeDemandReopensWatchWithMetadataScope() async throws {
    let harness = TierHarness()
    let coordinator = harness.makeCoordinator()
    await coordinator.reconcile(demands: [try demand(needsWorkingTree: true)])
    _ = await harness.refreshes.waitForCount(1)
    await coordinator.reconcile(demands: [try demand(needsWorkingTree: false)])

    XCTAssertEqual(harness.scopes, [.all, .metadata])
    XCTAssertTrue(harness.watches[0].wasStopped)
    let refreshCount = await harness.refreshes.count
    XCTAssertEqual(refreshCount, 1, "narrowing shows nothing new, so closing the palette costs no refresh")
    await coordinator.stop()
  }

  func testSSHKeepsMetadataWatchAndWatchesTheWorkingTreeOnlyWhileSomethingShowsIt() async throws {
    let harness = TierHarness()
    let coordinator = harness.makeCoordinator(remotePollInterval: .milliseconds(5))
    let ssh = try sshRepositoryID()

    await coordinator.reconcile(demands: [try demand(for: ssh, needsWorkingTree: false)])
    XCTAssertEqual(harness.scopes, [.metadata])
    var effects = await harness.refreshes.waitForCount(1)
    XCTAssertFalse(effects[0].repositorySlices.contains(.workingTree), "the metadata catch-up skips the status")
    try await Task.sleep(for: .milliseconds(30))
    var count = await harness.refreshes.count
    XCTAssertEqual(count, 1, "a live metadata watch is not also polled")

    await coordinator.reconcile(demands: [try demand(for: ssh, needsWorkingTree: true)])
    XCTAssertEqual(harness.scopes, [.metadata, .all])
    XCTAssertTrue(harness.watches[0].wasStopped, "one watch per repository")
    effects = await harness.refreshes.waitForCount(2)
    XCTAssertTrue(effects[1].repositorySlices.contains(.workingTree))
    try await Task.sleep(for: .milliseconds(40))
    count = await harness.refreshes.count
    XCTAssertEqual(count, 2, "the catch-up only: a watch that is live is not also polled")

    harness.watches[1].emit(.signal(.worktreeContent(.changed)))
    effects = await harness.refreshes.waitForCount(3)
    XCTAssertEqual(effects[2].triggers, [.watcher])
    XCTAssertTrue(effects[2].repositorySlices.contains(.workingTree))

    await coordinator.reconcile(demands: [try demand(for: ssh, needsWorkingTree: false)])
    XCTAssertEqual(harness.scopes, [.metadata, .all, .metadata])
    XCTAssertTrue(harness.watches[1].wasStopped, "the full watch narrows back to metadata")
    count = await harness.refreshes.count
    try await Task.sleep(for: .milliseconds(30))
    let settled = await harness.refreshes.count
    XCTAssertEqual(settled, count, "narrowing costs no refresh and starts no poll")
    await coordinator.stop()
  }

  func testSSHHostThatCannotWatchDoesNothingForMetadataOnlyDemand() async throws {
    let harness = TierHarness()
    harness.failedStarts = 1000
    harness.failedStartCode = gitWatchUnsupportedCode
    let coordinator = harness.makeCoordinator(remotePollInterval: .milliseconds(5))
    var configReports = 0
    coordinator.configChanged = { _ in configReports += 1 }
    let ssh = try sshRepositoryID()

    await coordinator.reconcile(demands: [try demand(for: ssh, needsWorkingTree: false)])
    await coordinator.reconcile(demands: [try demand(for: ssh, needsWorkingTree: false)])
    try await Task.sleep(for: .milliseconds(40))

    XCTAssertEqual(harness.scopes, [.metadata], "one ask, then nothing asks again")
    let count = await harness.refreshes.count
    XCTAssertEqual(count, 0, "no poll for metadata alone")
    XCTAssertEqual(configReports, 1, "once, when it comes on screen")
    await coordinator.stop()
  }

  func testSSHPollsWhenTheHostCannotWatch() async throws {
    let harness = TierHarness()
    harness.failedStarts = 1000
    harness.failedStartCode = gitWatchUnsupportedCode
    let coordinator = harness.makeCoordinator(remotePollInterval: .milliseconds(5))
    let ssh = try sshRepositoryID()

    await coordinator.reconcile(demands: [try demand(for: ssh, needsWorkingTree: true)])
    _ = await harness.refreshes.waitForCount(3)
    XCTAssertEqual(harness.scopes, [.all], "one ask, then the poll; nothing asks again")

    await coordinator.reconcile(demands: [try demand(for: ssh, needsWorkingTree: false)])
    let settled = await harness.refreshes.count
    try await Task.sleep(for: .milliseconds(40))
    let after = await harness.refreshes.count
    XCTAssertEqual(after, settled, "the poll stops with the working-tree demand")
    await coordinator.stop()
  }

  func testSSHPollsAfterThreeFailedStartsInARow() async throws {
    let harness = TierHarness()
    harness.failedStarts = 1000
    let coordinator = harness.makeCoordinator(
      remotePollInterval: .milliseconds(5),
      restartBackoff: RetryBackoff(initial: .milliseconds(2), maximum: .milliseconds(2)))
    await coordinator.reconcile(demands: [try demand(for: sshRepositoryID(), needsWorkingTree: true)])

    _ = await harness.refreshes.waitForCount(3)
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(harness.scopes.count, 3, "three failures end the asking")
    await coordinator.stop()
  }

  func testSSHWatchThatChangesIsNotDemotedByEarlierFailures() async throws {
    let harness = TierHarness()
    let coordinator = harness.makeCoordinator(
      remotePollInterval: .milliseconds(5),
      restartBackoff: RetryBackoff(initial: .milliseconds(2), maximum: .milliseconds(2)))
    await coordinator.reconcile(demands: [try demand(for: sshRepositoryID(), needsWorkingTree: true)])
    for _ in 0..<5 {
      // Each watch reports a change before it dies, so the count starts over every time.
      let current = harness.watches.count - 1
      harness.watches[current].emit(.signal(.worktreeContent(.changed)))
      harness.watches[current].emit(.signal(.failure("server_git_watch_unavailable")))
      await harness.waitForWatchCount(current + 2)
    }
    XCTAssertEqual(harness.watches.count, 6, "it kept being watched, never polled")
    await coordinator.stop()
  }

  func testDeadStreamRestartsWithBackoffWhileDemandRemains() async throws {
    let harness = TierHarness()
    let coordinator = harness.makeCoordinator(
      restartBackoff: RetryBackoff(initial: .milliseconds(5), maximum: .seconds(30)))
    await coordinator.reconcile(demands: [try demand(needsWorkingTree: false)])

    harness.watches[0].emit(.signal(.failure("server_git_watch_unavailable")))
    await harness.waitForWatchCount(2)
    XCTAssertEqual(harness.scopes, [.metadata, .metadata])
    let effects = await harness.refreshes.waitForCount(2)
    XCTAssertEqual(effects[1].triggers, [.watcher], "the gap may hide a change")

    harness.watches[1].finish()
    await harness.waitForWatchCount(3)
    await coordinator.stop()
  }

  func testAWrittenConfigIsReported() async throws {
    let harness = TierHarness()
    let coordinator = harness.makeCoordinator()
    await coordinator.reconcile(demands: [try demand(needsWorkingTree: false)])
    var reported: [GitRepositoryID] = []
    coordinator.configChanged = { reported.append($0) }

    harness.watches[0].emit(.signal(.headReplacement))
    harness.watches[0].emit(.signal(.configChanged))
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while reported.isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(2))
    }

    XCTAssertEqual(reported, [repositoryID])
    await coordinator.stop()
  }

  func testAConfigThatCanHaveBeenWrittenUnseenIsReported() async throws {
    let harness = TierHarness()
    let coordinator = harness.makeCoordinator(
      restartBackoff: RetryBackoff(initial: .milliseconds(2), maximum: .milliseconds(2)))
    var reports = 0
    coordinator.configChanged = { _ in reports += 1 }
    func waitForReports(_ count: Int, line: UInt = #line) async throws {
      let deadline = ContinuousClock.now.advanced(by: .seconds(5))
      while reports < count, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(2))
      }
      XCTAssertEqual(reports, count, line: line)
    }

    await coordinator.reconcile(demands: [try demand(needsWorkingTree: false)])
    XCTAssertEqual(reports, 1)
    await coordinator.reconcile(demands: [try demand(needsWorkingTree: true)])
    XCTAssertEqual(reports, 1, "a wider watch replaces one that saw everything")

    // Another tab was shown in between.
    await coordinator.reconcile(demands: [])
    await coordinator.reconcile(demands: [try demand(needsWorkingTree: false)])
    XCTAssertEqual(reports, 2)

    harness.watches[2].emit(.signal(.droppedDetail))
    try await waitForReports(3)
    harness.watches[2].emit(.signal(.failure("server_git_watch_unavailable")))
    try await waitForReports(4)
    harness.watches[3].emit(.signal(.rootChanged))
    try await waitForReports(5)
    harness.failedStarts = 1
    await coordinator.reconcile(demands: [try demand(needsWorkingTree: true)])
    try await waitForReports(6)
    await coordinator.stop()
  }

  func testDeletedRepositoryIsReportedAndDroppingItsDemandStopsTheRestarts() async throws {
    let harness = TierHarness()
    let coordinator = harness.makeCoordinator(
      restartBackoff: RetryBackoff(initial: .milliseconds(2), maximum: .milliseconds(2)))
    var reported: [GitRepositoryID] = []
    coordinator.repositoryGone = { reported.append($0) }
    await coordinator.reconcile(demands: [try demand(needsWorkingTree: false)])

    harness.watches[0].emit(.signal(.failure("server_git_watch_unavailable")))
    await harness.waitForWatchCount(2)
    XCTAssertEqual(reported, [], "a watch that failed for another reason says nothing about the repository")

    harness.failedStarts = 1000
    harness.failedStartCode = gitWatchInvalidRepositoryCode
    harness.watches[1].emit(.signal(.failure(gitWatchInvalidRepositoryCode)))
    while reported.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
    XCTAssertEqual(reported.first, repositoryID)

    await coordinator.reconcile(demands: [])
    let starts = harness.scopes.count
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(harness.scopes.count, starts, "no watch starts once the demand is dropped")
    await coordinator.stop()
  }

  func testFailedStartRetriesAndStopCancelsTheRestart() async throws {
    let harness = TierHarness()
    harness.failedStarts = 2
    let coordinator = harness.makeCoordinator(
      restartBackoff: RetryBackoff(initial: .milliseconds(5), maximum: .seconds(30)))
    await coordinator.reconcile(demands: [try demand(needsWorkingTree: false)])
    await harness.waitForWatchCount(1)
    XCTAssertEqual(harness.scopes.count, 3, "two failed starts, then a live watch")

    harness.watches[0].emit(.signal(.failure("server_git_watch_unavailable")))
    await coordinator.stop()
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(harness.watches.count, 1, "stopping cancels the pending restart")
  }

  private func demand(
    for id: GitRepositoryID? = nil, needsWorkingTree: Bool
  ) throws -> GitRepositoryDemand {
    let id = id ?? repositoryID
    let receipt = try GitSidebarRefreshReceipt(
      workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "terminal",
      resolvedContextGeneration: 1, terminalProviderGeneration: 1,
      repositoryID: id, repoRoot: id.root)
    return try GitRepositoryDemand(
      id: GitRepositoryDemandID("sidebar:tab"), repositoryID: id, source: .sidebar(receipt),
      needsWorkingTree: needsWorkingTree)
  }

  private func sshRepositoryID() throws -> GitRepositoryID {
    let profile = try SSHProfileEditableDraft(displayName: "tier", address: "tier.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    return GitRepositoryID(
      root: "/srv/project", endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile)))
  }
}

@MainActor
private final class TierHarness {
  let refreshes = TierRefreshRecorder()
  private(set) var scopes: [GitRepositoryWatchScope] = []
  private(set) var watches: [TierWatch] = []
  /// Starts that fail before one succeeds.
  var failedStarts = 0
  var failedStartCode = "server_git_watch_unavailable"

  func makeCoordinator(
    remotePollInterval: Duration = .seconds(5),
    restartBackoff: RetryBackoff = RetryBackoff(maximum: .seconds(30))
  ) -> GitRefreshCoordinator {
    GitRefreshCoordinator(
      startWatching: { [self] _, scope in await MainActor.run { start(scope) } },
      submit: { [refreshes] _, effect, _ in await refreshes.append(effect) },
      removeAllDemand: { _ in },
      remotePollInterval: remotePollInterval,
      restartBackoff: restartBackoff)
  }

  private func start(_ scope: GitRepositoryWatchScope) -> any GitRepositoryWatchSubscription {
    scopes.append(scope)
    if failedStarts > 0 {
      failedStarts -= 1
      return TierWatch(startOutcome: .failed(diagnosticCode: failedStartCode))
    }
    let watch = TierWatch()
    watches.append(watch)
    return watch
  }

  func waitForWatchCount(_ count: Int) async {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while watches.count < count, ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(2))
    }
    XCTAssertGreaterThanOrEqual(watches.count, count)
  }
}

private actor TierRefreshRecorder {
  private var effects: [GitRepositoryRefreshEffect] = []

  var count: Int { effects.count }

  func append(_ effect: GitRepositoryRefreshEffect) {
    effects.append(effect)
  }

  func waitForCount(_ count: Int) async -> [GitRepositoryRefreshEffect] {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while effects.count < count, ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(2))
    }
    return effects
  }
}

private final class TierWatch: GitRepositoryWatchSubscription, @unchecked Sendable {
  let items: AsyncStream<GitRepositoryWatchItem>
  let startOutcome: GitRepositoryWatchStartOutcome
  private let continuation: AsyncStream<GitRepositoryWatchItem>.Continuation
  private let lock = NSLock()
  private var stopped = false

  init(startOutcome: GitRepositoryWatchStartOutcome = .started(at: Date())) {
    var continuation: AsyncStream<GitRepositoryWatchItem>.Continuation!
    items = AsyncStream { continuation = $0 }
    self.continuation = continuation
    self.startOutcome = startOutcome
  }

  var wasStopped: Bool { lock.withLock { stopped } }

  func emit(_ item: GitRepositoryWatchItem) { continuation.yield(item) }

  func finish() { continuation.finish() }

  func stop() {
    lock.withLock { stopped = true }
    continuation.finish()
  }
}
