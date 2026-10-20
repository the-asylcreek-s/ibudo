import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testAutomaticRefreshFailureDeduplicatesPreservesSafeRowsAndResetsAfterSuccess()
    async throws
  {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let trace = InMemoryTraceLineSink()
    let harness = RuntimeGitRefreshHarness()
    let runtime = try makeCoordinatedRuntime(
      repositoryURL: repo,
      harness: harness,
      lineSink: trace.enqueue
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    await runtime.reconcileGitFocusedRepoRuntime()
    let initialAcquisitionCount = await harness.acquisitionCount()
    let safeBranch = try XCTUnwrap(try resolvedContext(in: runtime).snapshot?.branch.currentName)

    await harness.failNextAcquisition()
    await harness.emit(.headReplacement)
    let firstFailureCompleted = await waitUntilGitContext {
      (try? self.automaticFailureCount(in: runtime)) == 1
    }
    XCTAssertTrue(firstFailureCompleted)
    XCTAssertEqual(try resolvedContext(in: runtime).snapshot?.branch.currentName, safeBranch)
    XCTAssertNil(try focusedGitModel(in: runtime).lastInlineFailure)
    XCTAssertEqual(try automaticFailureCount(in: runtime), 1)

    await harness.failNextAcquisition()
    await harness.emit(.headReplacement)
    let duplicateFailureCompleted = await waitUntilGitContext {
      trace.lines.filter { $0.contains("\"name\":\"git.refresh.failed\"") }.count == 2
    }
    XCTAssertTrue(duplicateFailureCompleted)
    XCTAssertEqual(try automaticFailureCount(in: runtime), 1)

    await harness.emit(.headReplacement)
    let recoveryCompleted = await harness.waitForAcquisitionCount(initialAcquisitionCount + 3)
    XCTAssertTrue(recoveryCompleted)
    let recoveryPublished = await waitUntilGitContext {
      guard let context = try? resolvedContext(in: runtime),
        let branch = context.snapshot?.branch.currentName
      else {
        return false
      }
      return branch != safeBranch
    }
    XCTAssertTrue(recoveryPublished)
    let recoveredBranch = try resolvedContext(in: runtime).snapshot?.branch.currentName

    await harness.staleNextAcquisition()
    await harness.emit(.headReplacement)
    let staleRefreshCompleted = await waitUntilGitContext {
      trace.lines.contains { $0.contains("\"name\":\"git.refresh.stale_discarded\"") }
    }
    XCTAssertTrue(staleRefreshCompleted)
    XCTAssertEqual(try resolvedContext(in: runtime).snapshot?.branch.currentName, recoveredBranch)
    XCTAssertEqual(try automaticFailureCount(in: runtime), 1)

    await harness.failNextAcquisition()
    await harness.emit(.headReplacement)
    let failureAfterRecoveryCompleted = await harness.waitForAcquisitionCount(initialAcquisitionCount + 5)
    XCTAssertTrue(failureAfterRecoveryCompleted)
    let activityDeadline = ContinuousClock.now.advanced(by: .seconds(2))
    while try automaticFailureCount(in: runtime) < 2,
      ContinuousClock.now < activityDeadline
    {
      try? await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(try automaticFailureCount(in: runtime), 2)
    XCTAssertLessThan(
      ContinuousClock.now,
      activityDeadline,
      "Timed out waiting for the post-recovery automatic refresh failure activity."
    )
    XCTAssertTrue(trace.lines.contains { $0.contains("\"name\":\"git.refresh.failed\"") })
    XCTAssertTrue(trace.lines.contains { $0.contains("\"name\":\"git.refresh.completed\"") })
    XCTAssertTrue(trace.lines.contains { $0.contains("\"name\":\"git.refresh.stale_discarded\"") })
    XCTAssertTrue(trace.lines.contains { $0.contains("\"cache.state\":\"miss\"") })
    XCTAssertTrue(trace.lines.contains { $0.contains("\"cache.state\":\"hit\"") })
    XCTAssertFalse(trace.lines.joined().contains(repo.path))
  }

  func testWatchFailuresPreserveSafeConsumersAndLeaveManualRefreshUsable() async throws {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let trace = InMemoryTraceLineSink()
    var publishedRefreshCount = 0
    let harness = RuntimeGitRefreshHarness()
    let layouts = RuntimeGitWatchLayoutController(fails: true)
    let runtime = try makeCoordinatedRuntime(
      repositoryURL: repo,
      harness: harness,
      lineSink: trace.enqueue,
      diffSessionFactory: ChangesPaneRuntimeSessionFactory(),
      watchLayoutResolver: { repositoryID, requestID in
        try await layouts.resolve(repositoryID: repositoryID, requestID: requestID)
      }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    await layouts.waitForCount(1)
    let startupManualCount = await harness.acquisitionCount()
    dispatch("git.refresh", in: runtime)
    let startupManualCompleted = await harness.waitForAcquisitionCount(
      startupManualCount + 1
    )
    XCTAssertTrue(startupManualCompleted)
    let startupSnapshotPublished = await waitUntilGitContext {
      (try? resolvedContext(in: runtime).snapshot) != nil
    }
    XCTAssertTrue(startupSnapshotPublished)
    let initialWatchCatchUpCount = await harness.acquisitionCount()
    try realizeVisibleChanges(path: "", in: runtime)
    let changesPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .changes }?.id
    )
    await layouts.waitForCount(2)
    let initialWatchCatchUpCompleted = await harness.waitForAcquisitionCount(
      initialWatchCatchUpCount + 1
    )
    XCTAssertTrue(initialWatchCatchUpCompleted)
    await waitForCleanChangesPublication(
      changesPaneID, in: runtime, trace: trace, after: &publishedRefreshCount)

    let initialCount = await harness.acquisitionCount()
    dispatch("git.refresh", in: runtime)
    let initialRefreshCompleted = await harness.waitForAcquisitionCount(initialCount + 1)
    XCTAssertTrue(initialRefreshCompleted)
    await waitForCleanChangesPublication(
      changesPaneID, in: runtime, trace: trace, after: &publishedRefreshCount)
    let safeBranch = try XCTUnwrap(try resolvedContext(in: runtime).snapshot?.branch.currentName)
    let safeChangesState = try XCTUnwrap(
      runtime.diffRuntimeCoordinator.changesPresentationState(for: changesPaneID)
    )
    let initialWatchStartCount = await harness.watchStartCount()
    XCTAssertEqual(initialWatchStartCount, 0)
    XCTAssertTrue(
      try watchFailureEvents(in: runtime).contains {
        $0.draft.diagnosticCode == "git_watch_layout_resolution_failed"
      })
    XCTAssertEqual(try resolvedContext(in: runtime).snapshot?.branch.currentName, safeBranch)
    XCTAssertEqual(
      runtime.diffRuntimeCoordinator.changesPresentationState(for: changesPaneID),
      safeChangesState
    )

    await layouts.setFails(false)
    let firstWatchRefreshCount = await harness.acquisitionCount()
    await runtime.reconcileGitFocusedRepoRuntime()
    let firstWatchStarted = await harness.waitForWatchStartCount(1)
    XCTAssertTrue(firstWatchStarted)
    let firstWatchCatchUpCompleted = await harness.waitForAcquisitionCount(
      firstWatchRefreshCount + 1
    )
    XCTAssertTrue(firstWatchCatchUpCompleted)
    await waitForCleanChangesPublication(
      changesPaneID, in: runtime, trace: trace, after: &publishedRefreshCount)
    let streamSafeBranch = try resolvedContext(in: runtime).snapshot?.branch.currentName
    let streamSafeChangesState =
      runtime.diffRuntimeCoordinator.changesPresentationState(for: changesPaneID)

    await harness.emit(.failure("raw stream failure"))
    let streamWatchStopped = await harness.waitForWatchStopCount(1)
    XCTAssertTrue(streamWatchStopped)
    await waitForWatchFailureCount(2, in: runtime)
    XCTAssertEqual(try resolvedContext(in: runtime).snapshot?.branch.currentName, streamSafeBranch)
    XCTAssertEqual(
      runtime.diffRuntimeCoordinator.changesPresentationState(for: changesPaneID),
      streamSafeChangesState
    )

    await layouts.setFails(true)
    let startupRetryCount = await layouts.count
    let startupRetryCatchUpCount = await harness.acquisitionCount()
    await runtime.reconcileGitFocusedRepoRuntime()
    await layouts.waitForCount(startupRetryCount + 1)
    let startupRetryCatchUpCompleted = await harness.waitForAcquisitionCount(
      startupRetryCatchUpCount + 1
    )
    XCTAssertTrue(startupRetryCatchUpCompleted)
    await waitForCleanChangesPublication(
      changesPaneID, in: runtime, trace: trace, after: &publishedRefreshCount)
    XCTAssertNotNil(try resolvedContext(in: runtime).snapshot?.branch.currentName)
    XCTAssertEqual(
      runtime.diffRuntimeCoordinator.changesPresentationState(for: changesPaneID),
      streamSafeChangesState
    )

    await layouts.setFails(false)
    let secondWatchRefreshCount = await harness.acquisitionCount()
    await runtime.reconcileGitFocusedRepoRuntime()
    let secondWatchStarted = await harness.waitForWatchStartCount(2)
    XCTAssertTrue(secondWatchStarted)
    let secondWatchCatchUpCompleted = await harness.waitForAcquisitionCount(
      secondWatchRefreshCount + 1
    )
    XCTAssertTrue(secondWatchCatchUpCompleted)
    await waitForCleanChangesPublication(
      changesPaneID, in: runtime, trace: trace, after: &publishedRefreshCount)
    let rootSafeChangesState =
      runtime.diffRuntimeCoordinator.changesPresentationState(for: changesPaneID)
    await layouts.setFails(true)
    let rootRecoveryCount = await layouts.count
    let rootRecoveryCatchUpCount = await harness.acquisitionCount()
    await harness.emit(.rootChanged)
    await layouts.waitForCount(rootRecoveryCount + 1)
    let rootRecoveryCatchUpCompleted = await harness.waitForAcquisitionCount(
      rootRecoveryCatchUpCount + 1
    )
    XCTAssertTrue(rootRecoveryCatchUpCompleted)
    await waitForCleanChangesPublication(
      changesPaneID, in: runtime, trace: trace, after: &publishedRefreshCount)
    let rootWatchStopped = await harness.waitForWatchStopCount(2)
    XCTAssertTrue(rootWatchStopped)
    XCTAssertNotNil(try resolvedContext(in: runtime).snapshot?.branch.currentName)
    XCTAssertEqual(
      runtime.diffRuntimeCoordinator.changesPresentationState(for: changesPaneID),
      rootSafeChangesState
    )

    let refreshCount = await harness.acquisitionCount()
    dispatch("git.refresh", in: runtime)
    let manualRefreshCompleted = await harness.waitForAcquisitionCount(refreshCount + 1)
    XCTAssertTrue(manualRefreshCompleted)
    await waitForCleanChangesPublication(
      changesPaneID, in: runtime, trace: trace, after: &publishedRefreshCount)
    let recordedRequests = await harness.recordedRequests()
    let manualRequest = try XCTUnwrap(recordedRequests.last)
    XCTAssertTrue(manualRequest.hasSidebarReceipt)
    XCTAssertTrue(manualRequest.hasChangesReceipt)
    XCTAssertEqual(manualRequest.effect.triggers, [.manual])
  }

  func testMixedReceiptFailurePublishesToCurrentChangesWithoutStaleSidebarContext()
    async throws
  {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let trace = InMemoryTraceLineSink()
    let harness = RuntimeGitRefreshHarness()
    let runtime = try makeCoordinatedRuntime(
      repositoryURL: repo,
      harness: harness,
      lineSink: trace.enqueue
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    let sidebarReady = await harness.waitForAcquisitionCount(1)
    XCTAssertTrue(sidebarReady)
    try realizeVisibleChanges(path: "", in: runtime)
    let changesReady = await harness.waitForChangesReceiptCount(1)
    XCTAssertTrue(changesReady)
    let changesPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .changes }?.id
    )

    await harness.holdNextAcquisition()
    await harness.failNextAcquisition()
    let acquisitionCount = await harness.acquisitionCount()
    await harness.emit(.headReplacement)
    let refreshStarted = await harness.waitForAcquisitionCount(acquisitionCount + 1)
    XCTAssertTrue(refreshStarted)
    let recordedRequests = await harness.recordedRequests()
    let heldRequest = try XCTUnwrap(recordedRequests.last)
    try replaceSidebarSourceWithRemote(in: runtime)
    let reconcile = Task { @MainActor in
      await runtime.reconcileGitFocusedRepoRuntime()
    }
    let partitioned = await waitForMixedReceiptPartition(
      heldRequest,
      in: runtime
    )
    XCTAssertTrue(partitioned)
    await harness.releaseHeldAcquisition()
    await reconcile.value
    let refreshCompleted = await harness.waitForNoHeldAcquisition()
    XCTAssertTrue(refreshCompleted)
    let terminalsRecorded = await waitUntilGitContext {
      trace.lines.contains { $0.contains("\"name\":\"git.refresh.stale_discarded\"") }
        && trace.lines.contains { $0.contains("\"name\":\"git.refresh.failed\"") }
    }
    XCTAssertTrue(terminalsRecorded)
    let activityRecorded = await waitUntilGitContext {
      ((try? runtime.activityEventStore.recent(limit: 20)) ?? [])
        .contains { $0.draft.eventType == "git.refresh.automatic.failed" }
    }
    XCTAssertTrue(activityRecorded)
    let failure = try XCTUnwrap(
      try runtime.activityEventStore.recent(limit: 20)
        .first { $0.draft.eventType == "git.refresh.automatic.failed" }
    )
    XCTAssertNil(failure.draft.context.workspaceID)
    XCTAssertEqual(failure.draft.context.paneID, changesPaneID)
    XCTAssertEqual(failure.draft.context.paneKind, .changes)
    let refreshLines = trace.lines.filter { $0.contains("\"name\":\"git.refresh.") }
    let staleLine = try XCTUnwrap(
      refreshLines.last { $0.contains("\"name\":\"git.refresh.stale_discarded\"") },
      refreshLines.joined(separator: "\n")
    )
    let failureLine = try XCTUnwrap(
      trace.lines.last { $0.contains("\"name\":\"git.refresh.failed\"") }
    )
    XCTAssertTrue(staleLine.contains("\"workspace.id\""))
    XCTAssertFalse(staleLine.contains("\"changes_pane.id\""))
    XCTAssertTrue(failureLine.contains("\"changes_pane.id\""))
    XCTAssertFalse(failureLine.contains("\"workspace.id\""))
  }

  func testMixedReceiptSuccessPublishesCurrentChangesAndSeparatesStaleEvidence()
    async throws
  {
    let repo = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let trace = InMemoryTraceLineSink()
    let harness = RuntimeGitRefreshHarness()
    let runtime = try makeCoordinatedRuntime(
      repositoryURL: repo,
      harness: harness,
      lineSink: trace.enqueue
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    dispatch("workspace_tab.toggle_git_sidebar", in: runtime)
    let sidebarReady = await harness.waitForAcquisitionCount(1)
    XCTAssertTrue(sidebarReady)
    try realizeVisibleChanges(path: "", in: runtime)
    let changesReady = await harness.waitForChangesReceiptCount(1)
    XCTAssertTrue(changesReady)
    let changesPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .changes }?.id
    )

    await harness.holdNextAcquisition()
    let acquisitionCount = await harness.acquisitionCount()
    await harness.emit(.headReplacement)
    let refreshStarted = await harness.waitForAcquisitionCount(acquisitionCount + 1)
    XCTAssertTrue(refreshStarted)
    let recordedRequests = await harness.recordedRequests()
    let heldRequest = try XCTUnwrap(recordedRequests.last)
    try replaceSidebarSourceWithRemote(in: runtime)
    let reconcile = Task { @MainActor in
      await runtime.reconcileGitFocusedRepoRuntime()
    }
    let partitioned = await waitForMixedReceiptPartition(
      heldRequest,
      in: runtime
    )
    XCTAssertTrue(partitioned)
    await harness.releaseHeldAcquisition()
    await reconcile.value
    let refreshCompleted = await harness.waitForNoHeldAcquisition()
    XCTAssertTrue(refreshCompleted)
    let terminalsRecorded = await waitUntilGitContext {
      trace.lines.contains { $0.contains("\"name\":\"git.refresh.stale_discarded\"") }
        && trace.lines.contains {
          $0.contains("\"name\":\"git.refresh.completed\"")
            && $0.contains("\"changes_pane.id\"")
        }
        && trace.lines.contains {
          $0.contains("\"name\":\"git.changes_pane.shared_status\"")
            && $0.contains("\"diagnostic.code\":\"git_changes_shared_refresh_accepted\"")
            && $0.contains(changesPaneID.rawValue)
        }
    }
    XCTAssertTrue(terminalsRecorded)
    XCTAssertNil(
      try runtime.activityEventStore.recent(limit: 20)
        .first { $0.draft.eventType == "git.refresh.automatic.failed" }
    )
    let refreshLines = trace.lines.filter { $0.contains("\"name\":\"git.refresh.") }
    let staleLine = try XCTUnwrap(
      refreshLines.last { $0.contains("\"name\":\"git.refresh.stale_discarded\"") },
      refreshLines.joined(separator: "\n")
    )
    let completionLine = try XCTUnwrap(
      trace.lines.last {
        $0.contains("\"name\":\"git.refresh.completed\"")
          && $0.contains("\"changes_pane.id\"")
      }
    )
    XCTAssertTrue(staleLine.contains("\"workspace.id\""))
    XCTAssertFalse(staleLine.contains("\"changes_pane.id\""))
    XCTAssertTrue(completionLine.contains("\"changes_pane.id\""))
    XCTAssertFalse(completionLine.contains("\"workspace.id\""))
  }

  private func replaceSidebarSourceWithRemote(in runtime: IbudoRuntime) throws {
    let terminal = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .terminal }
    )
    let remoteTerminal = PaneContentRecord(
      id: terminal.id,
      displayIndex: terminal.displayIndex,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"),
        reportedRemoteCWD: RemoteLocation(
          authority: "prod",
          path: "/srv/app",
          trust: .reported
        )
      ),
      fallbackTitle: "ssh prod"
    )
    guard
      case .replaced = runtime.workspaceTabStore.replacePaneContent(
        terminal.id,
        with: remoteTerminal,
        in: runtime.workspaceTabStore.selectedTabID
      )
    else {
      throw NSError(domain: "RuntimeGitRefreshMixedReceiptTests", code: 1)
    }
  }

  private func waitForMixedReceiptPartition(
    _ request: GitCoalescedRefreshRequest,
    in runtime: IbudoRuntime
  ) async -> Bool {
    await waitUntilGitContext {
      let partition = runtime.gitRuntimeCoordinator.terminalReceiptPartition(
        request.consumerReceipts,
        repositoryID: request.acquisition.repositoryID
      )
      return partition.currentReceipts.count == 1
        && partition.staleReceipts.count == 1
        && partition.currentReceipts.allSatisfy {
          if case .changesPane = $0 { return true }
          return false
        }
        && partition.staleReceipts.allSatisfy {
          if case .sidebar = $0 { return true }
          return false
        }
    }
  }

  private func automaticFailureCount(in runtime: IbudoRuntime) throws -> Int {
    try runtime.activityEventStore.recent(limit: 20)
      .map(\.draft.eventType)
      .filter { $0 == "git.refresh.automatic.failed" }
      .count
  }

  private func watchFailureEvents(in runtime: IbudoRuntime) throws -> [ActivityEventRecord] {
    try runtime.activityEventStore.recent(limit: 20)
      .filter { $0.draft.eventType == "git.watch.failed" }
  }

  private func waitForWatchFailureCount(_ count: Int, in runtime: IbudoRuntime) async {
    for _ in 0..<200 {
      if (try? watchFailureEvents(in: runtime).count) ?? 0 >= count { return }
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  private func waitForCleanChangesPublication(
    _ paneID: PaneContentID,
    in runtime: IbudoRuntime,
    trace: InMemoryTraceLineSink,
    after publishedCount: inout Int
  ) async {
    for _ in 0..<200 {
      let count = trace.lines.filter {
        $0.contains("\"name\":\"git.changes_pane.refresh\"")
          && $0.contains("\"operation.result\":\"succeeded\"")
      }.count
      if count > publishedCount,
        runtime.diffRuntimeCoordinator.changesPresentationState(for: paneID) == .clean {
        publishedCount = count
        return
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Expected a newly published clean Changes document")
  }

}

private actor RuntimeGitWatchLayoutController {
  private var shouldFail: Bool
  private(set) var count = 0

  init(fails: Bool) {
    shouldFail = fails
  }

  func setFails(_ fails: Bool) {
    shouldFail = fails
  }

  func resolve(
    repositoryID: GitRepositoryID,
    requestID: GitRequestID
  ) throws -> GitRepositoryWatchLayout {
    count += 1
    if shouldFail {
      throw GitContractError(
        code: .commandFailed,
        repoRoot: repositoryID.root,
        operationFamily: .refresh,
        diagnosticCode: "git_watch_layout_resolution_failed",
        retrySuitability: .retryable,
        message: "Watch layout unavailable."
      )
    }
    return try RuntimeGitRefreshHarness.layout(repositoryID)
  }

  func waitForCount(_ expected: Int) async {
    while count < expected { await Task.yield() }
  }
}
