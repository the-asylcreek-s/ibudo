import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
extension FileWatchRefreshCoordinatorTests {
  func testVisiblePreviewStartsWatcherAndRefreshesThroughPaneID() async throws {
    let harness = FileWatchCoordinatorHarness()
    let preview = try previewCandidate(path: "/workspace/README.md", paneID: "pane-preview")

    await harness.coordinator.reconcile(
      context: actionContext(keyboardOwnerPane: pane("pane-terminal", kind: .terminal)),
      fileTreePanelState: nil,
      previewCandidates: { [preview] }
    )
    await harness.events.removeAll()
    let previewScopes = await harness.watcher.startedScopes()
    let previewScope = try XCTUnwrap(previewScopes.last)
    try await harness.watcher.emit(
      .changed,
      changedPaths: ["/workspace/README.md"],
      scope: previewScope
    )
    await harness.events.waitForCount(1)
    await harness.yieldCoordinatorWork()

    let startedScopes = await harness.watcher.startedScopes()
    XCTAssertEqual(
      startedScopes,
      [
        try .previewPane(
          workspaceID: "workspace-1",
          workspaceTabID: "tab-1",
          paneID: "pane-preview",
          context: preview.context,
          recoveryRootPath: "/workspace")
      ])
    let events = await harness.events.values()
    XCTAssertEqual(events, ["preview:pane-preview"])
  }

  func testEveryVisiblePreviewIsWatchedAndRefreshedThroughItsOwnPaneID() async throws {
    let harness = FileWatchCoordinatorHarness()
    let first = try previewCandidate(path: "/workspace/first.md", paneID: "pane-first")
    let second = try previewCandidate(path: "/workspace/second.md", paneID: "pane-second")

    await harness.coordinator.reconcile(
      context: actionContext(keyboardOwnerPane: pane("pane-terminal", kind: .terminal)),
      fileTreePanelState: nil,
      previewCandidates: { [first, second] }
    )
    await harness.events.removeAll()
    let scopes = await harness.watcher.startedScopes()
    XCTAssertEqual(scopes.count, 2)
    let secondScope = try XCTUnwrap(scopes.first { $0.previewPaneID == "pane-second" })

    try await harness.watcher.emit(
      .changed, changedPaths: ["/workspace/second.md"], scope: secondScope)
    await harness.events.waitForCount(1)

    let events = await harness.events.values()
    XCTAssertEqual(events, ["preview:pane-second"])
    harness.coordinator.stop()
  }

  func testOnlyThePreviewThatLeavesTheVisibleSetStops() async throws {
    let harness = FileWatchCoordinatorHarness()
    let first = try previewCandidate(path: "/workspace/first.md", paneID: "pane-first")
    let second = try previewCandidate(path: "/workspace/second.md", paneID: "pane-second")
    let visible = MutableFileWatchTestState([first, second])

    await harness.coordinator.reconcile(
      context: actionContext(),
      fileTreePanelState: nil,
      previewCandidates: { visible.value }
    )
    let scopes = await harness.watcher.startedScopes()
    let firstScope = try XCTUnwrap(scopes.first { $0.previewPaneID == "pane-first" })
    let secondScope = try XCTUnwrap(scopes.first { $0.previewPaneID == "pane-second" })

    visible.value = [second]
    await harness.coordinator.reconcile(
      context: actionContext(),
      fileTreePanelState: nil,
      previewCandidates: { visible.value }
    )

    await harness.watcher.waitForStoppedCount(1)
    let stopped = await harness.watcher.stoppedScopes()
    XCTAssertEqual(stopped, [firstScope])
    let started = await harness.watcher.startedScopes()
    XCTAssertEqual(started.count, 2, "The preview that stays is not restarted.")

    await harness.events.removeAll()
    try await harness.watcher.emit(
      .changed, changedPaths: ["/workspace/second.md"], scope: secondScope)
    await harness.events.waitForCount(1)
    let events = await harness.events.values()
    XCTAssertEqual(events, ["preview:pane-second"])
    harness.coordinator.stop()
  }

  func testPreviewThatIsNotVisibleIsNeverWatched() async throws {
    let harness = FileWatchCoordinatorHarness()

    await harness.coordinator.reconcile(
      context: actionContext(selectedPane: pane("pane-preview", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidates: { [] }
    )

    let startedScopes = await harness.watcher.startedScopes()
    XCTAssertEqual(startedScopes, [])
  }

  func testRemotePreviewIsWatchedByTheRemoteWatcherOnlyWhereOneIsConfigured() async throws {
    let remote = try remotePreviewCandidate(path: "/srv/app/main.go", paneID: "pane-remote")
    let without = FileWatchCoordinatorHarness()
    await without.coordinator.reconcile(
      context: actionContext(), fileTreePanelState: nil, previewCandidates: { [remote] })
    let withoutLocal = await without.watcher.startedScopes()
    XCTAssertEqual(withoutLocal, [])
    without.coordinator.stop()

    let configured = FileWatchCoordinatorHarness(watchesRemoteTrees: true)
    await configured.coordinator.reconcile(
      context: actionContext(), fileTreePanelState: nil, previewCandidates: { [remote] })
    let local = await configured.watcher.startedScopes()
    let remoteScopes = await configured.remoteWatcher.startedScopes()
    XCTAssertEqual(local, [])
    XCTAssertEqual(remoteScopes.map(\.watchRootPath), ["/srv/app"])
    configured.coordinator.stop()
  }

  func testAFailedPreviewWatchRestartsWithoutTouchingTheOtherPreview() async throws {
    let harness = FileWatchCoordinatorHarness(
      retryBackoff: RetryBackoff(initial: .milliseconds(2), maximum: .milliseconds(4)))
    let first = try previewCandidate(path: "/workspace/first.md", paneID: "pane-first")
    let second = try previewCandidate(path: "/workspace/second.md", paneID: "pane-second")
    let reconciles = MutableFileWatchTestState(0)
    let reconcile: @MainActor () async -> Void = { [coordinator = harness.coordinator] in
      await coordinator.reconcile(
        context: actionContext(), fileTreePanelState: nil, previewCandidates: { [first, second] })
    }
    harness.coordinator.scheduleReconcile = {
      reconciles.value += 1
      Task { @MainActor in await reconcile() }
    }
    await reconcile()
    var started = await harness.waitForStartedCount(2)
    let firstScope = try XCTUnwrap(started.first { $0.previewPaneID == "pane-first" })

    await harness.watcher.emitFailure(scope: firstScope)
    started = await harness.waitForStartedCount(3)

    XCTAssertEqual(started.map(\.previewPaneID), ["pane-first", "pane-second", "pane-first"])
    XCTAssertEqual(reconciles.value, 1, "One failure schedules one retry.")
    harness.coordinator.stop()
  }

  func testWatcherBurstsAreCoalescedWithLatestPendingRerun() async throws {
    let harness = FileWatchCoordinatorHarness()
    await harness.watchFilesPanel(try fileTreePanel(rootPath: "/workspace"))
    await harness.events.removeAll()
    await harness.events.holdTreeRefreshes()
    let burstScopes = await harness.watcher.startedScopes()
    let scope = try XCTUnwrap(burstScopes.last)

    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/a.txt"], scope: scope)
    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/b.txt"], scope: scope)
    await harness.events.waitForCount(1)
    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/c.txt"], scope: scope)
    let heldEvents = await harness.events.values()
    XCTAssertEqual(heldEvents, ["tree:/workspace"])

    await harness.events.releaseTreeRefreshes()
    await harness.events.waitForCount(2)

    let events = await harness.events.values()
    XCTAssertEqual(
      events,
      [
        "tree:/workspace",
        "tree:/workspace",
      ])
  }

  func testManualRefreshSeamsBypassWatcherCoalescingForTreeAndPreview() async {
    let harness = FileWatchCoordinatorHarness()
    await harness.coordinator.refreshTreeImmediately(tabID: "tab-1", path: "/workspace")
    await harness.coordinator.refreshPreviewImmediately(paneID: "pane-preview")

    let events = await harness.events.values()
    XCTAssertEqual(
      events,
      [
        "tree:/workspace",
        "preview:pane-preview",
      ])
  }

  func testPreviewBecomingFocusedRefreshesBeforeStartingWatcher() async throws {
    let harness = FileWatchCoordinatorHarness()
    let preview = try previewCandidate(path: "/workspace/README.md", paneID: "pane-preview")

    await harness.coordinator.reconcile(
      context: actionContext(keyboardOwnerPane: pane("pane-preview", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidates: { [preview] }
    )

    let events = await harness.events.values()
    XCTAssertEqual(
      events,
      [
        "preview:pane-preview",
        "watch:previewPane:/workspace",
      ])
  }

  func testPreviewSkipsRedundantInitialRefreshWhenAlreadyLoadingOrJustLoaded() async throws {
    let harness = FileWatchCoordinatorHarness()
    var preview = try previewCandidate(path: "/workspace/README.md", paneID: "pane-preview")
    preview.skipInitialRefresh = true

    await harness.coordinator.reconcile(
      context: actionContext(keyboardOwnerPane: pane("pane-preview", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidates: { [preview] }
    )

    let events = await harness.events.values()
    XCTAssertEqual(events, ["watch:previewPane:/workspace"])
  }

  func testStaleWatcherEventsAreDiscardedAfterRetargetAndShutdown() async throws {
    let harness = FileWatchCoordinatorHarness()
    await harness.watchFilesPanel(try fileTreePanel(rootPath: "/workspace/one"))
    let startedScopes = await harness.watcher.startedScopes()
    let oldScope = try XCTUnwrap(startedScopes.last)
    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: try fileTreePanel(rootPath: "/workspace/two"),
      previewCandidates: { [] }
    )
    await harness.events.removeAll()

    try await harness.watcher.emit(
      .changed, changedPaths: ["/workspace/one/a.txt"], scope: oldScope)
    for _ in 0..<5 {
      await Task.yield()
    }
    harness.coordinator.stop()

    let events = await harness.events.values()
    let stoppedCount = await harness.watcher.stoppedScopes().count
    XCTAssertEqual(events, [])
    XCTAssertGreaterThanOrEqual(stoppedCount, 2)
  }

  func testTreeWatcherEventAfterSelectedTabChangesBeforeReconcileDoesNotRefreshOldTab()
    async throws
  {
    let scheduler = ManualFileWatchScheduler()
    let harness = FileWatchCoordinatorHarness(scheduler: scheduler)
    let panel = try fileTreePanel(rootPath: "/workspace")
    var context = actionContext(activePanelMode: .files, workspaceTabID: "tab-1")

    await harness.coordinator.reconcile(
      contextProvider: { context },
      fileTreePanelStateProvider: { panel },
      previewCandidates: { [] }
    )
    await harness.events.removeAll()
    let scopes = await harness.watcher.startedScopes()
    let oldScope = try XCTUnwrap(scopes.last)

    context = actionContext(activePanelMode: .files, workspaceTabID: "tab-2")

    try await harness.watcher.emit(
      .changed,
      changedPaths: ["/workspace/a.txt"],
      scope: oldScope
    )
    await harness.yieldCoordinatorWork()

    let events = await harness.events.values()
    XCTAssertEqual(events, [])
    XCTAssertEqual(harness.coordinator.pendingDrainKeyCountForTests, 0)
  }

  func testTreeRefreshQueuedBeforeSelectedTabChangesRevalidatesBeforeExecution()
    async throws
  {
    let scheduler = ManualFileWatchScheduler()
    let harness = FileWatchCoordinatorHarness(scheduler: scheduler)
    let panel = try fileTreePanel(rootPath: "/workspace")
    var context = actionContext(activePanelMode: .files, workspaceTabID: "tab-1")

    await harness.coordinator.reconcile(
      contextProvider: { context },
      fileTreePanelStateProvider: { panel },
      previewCandidates: { [] }
    )
    await harness.events.removeAll()
    let scopes = await harness.watcher.startedScopes()
    let oldScope = try XCTUnwrap(scopes.last)

    try await harness.watcher.emit(
      .changed,
      changedPaths: ["/workspace/a.txt"],
      scope: oldScope
    )
    let treeRefreshQueued = await harness.waitForPendingDrainKeyCount(1)
    XCTAssertTrue(treeRefreshQueued)
    context = actionContext(activePanelMode: .files, workspaceTabID: "tab-2")
    await scheduler.advance()
    await harness.yieldCoordinatorWork()

    let events = await harness.events.values()
    XCTAssertEqual(events, [])
  }

  func testRepeatedSameScopeFilesReconcileKeepsSingleWatcherAndDoesNotRefreshAgain()
    async throws
  {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(rootPath: "/workspace")

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: panel,
      previewCandidates: { [] }
    )
    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: panel,
      previewCandidates: { [] }
    )

    let scopes = await harness.watcher.startedScopes()
    let events = await harness.events.values()
    XCTAssertEqual(scopes.count, 1)
    XCTAssertEqual(
      events,
      [
        "tree:/workspace",
        "watch:treeRoot:/workspace",
      ])
  }

  func testBackgroundFilesPanelStopsSelectedTabWatcherBeforeBootstrapWiring()
    async throws
  {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(rootPath: "/workspace")
    await harness.watchFilesPanel(panel)

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: nil),
      fileTreePanelState: panel,
      previewCandidates: { [] }
    )

    await harness.watcher.waitForStoppedCount(1)
    let stoppedScopes = await harness.watcher.stoppedScopes()
    XCTAssertEqual(stoppedScopes.count, 1)
  }

  func testStalePreviewWatcherEventsAfterRetargetCloseOrContextChangeDoNotRefreshOldTarget()
    async throws
  {
    let harness = FileWatchCoordinatorHarness()
    let first = try previewCandidate(path: "/workspace/first.md", paneID: "pane-first")
    let second = try previewCandidate(path: "/workspace/second.md", paneID: "pane-second")

    await harness.coordinator.reconcile(
      context: actionContext(deliveryTargetPane: pane("pane-first", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidates: { [first] }
    )
    let firstStartedScopes = await harness.watcher.startedScopes()
    let firstScope = try XCTUnwrap(firstStartedScopes.last)
    await harness.coordinator.reconcile(
      context: actionContext(deliveryTargetPane: pane("pane-second", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidates: { [second] }
    )
    await harness.events.removeAll()

    try await harness.watcher.emit(
      .changed,
      changedPaths: ["/workspace/first.md"],
      scope: firstScope
    )
    await harness.yieldCoordinatorWork()
    let eventsAfterRetarget = await harness.events.values()
    XCTAssertEqual(eventsAfterRetarget, [])

    let oldContext = try previewCandidate(path: "/workspace/context-old.md", paneID: "pane-preview")
    let newContext = try previewCandidate(path: "/workspace/context-new.md", paneID: "pane-preview")
    await harness.coordinator.reconcile(
      context: actionContext(deliveryTargetPane: pane("pane-preview", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidates: { [oldContext] }
    )
    let contextStartedScopes = await harness.watcher.startedScopes()
    let oldContextScope = try XCTUnwrap(contextStartedScopes.last)
    await harness.coordinator.reconcile(
      context: actionContext(deliveryTargetPane: pane("pane-preview", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidates: { [newContext] }
    )
    await harness.events.removeAll()

    try await harness.watcher.emit(
      .changed,
      changedPaths: ["/workspace/context-old.md"],
      scope: oldContextScope
    )
    await harness.yieldCoordinatorWork()
    let eventsAfterContextChange = await harness.events.values()
    XCTAssertEqual(eventsAfterContextChange, [])

    let closeStartedScopes = await harness.watcher.startedScopes()
    let closeScope = try XCTUnwrap(closeStartedScopes.last)
    await harness.coordinator.reconcile(
      context: actionContext(deliveryTargetPane: pane("pane-terminal", kind: .terminal)),
      fileTreePanelState: nil,
      previewCandidates: { [] }
    )
    await harness.events.removeAll()

    try await harness.watcher.emit(
      .changed,
      changedPaths: ["/workspace/context-new.md"],
      scope: closeScope
    )
    await harness.yieldCoordinatorWork()
    let eventsAfterClose = await harness.events.values()
    XCTAssertEqual(eventsAfterClose, [])
  }

  func testPreviewWatcherEventAfterFocusLeavesStillRefreshesThePreview() async throws {
    let harness = FileWatchCoordinatorHarness()
    let preview = try previewCandidate(path: "/workspace/README.md", paneID: "pane-preview")
    var context = actionContext(keyboardOwnerPane: pane("pane-preview", kind: .filePreview))

    await harness.coordinator.reconcile(
      contextProvider: { context },
      fileTreePanelStateProvider: { nil },
      previewCandidates: { [preview] }
    )
    await harness.events.removeAll()
    let scopes = await harness.watcher.startedScopes()
    let scope = try XCTUnwrap(scopes.last)

    context = actionContext(keyboardOwnerPane: pane("pane-terminal", kind: .terminal))
    try await harness.watcher.emit(
      .changed, changedPaths: ["/workspace/README.md"], scope: scope)
    await harness.events.waitForCount(1)

    let events = await harness.events.values()
    XCTAssertEqual(events, ["preview:pane-preview"])
    harness.coordinator.stop()
  }

  func testPreviewWatcherEventAfterVisibilityEndsBeforeReconcileDoesNotRefresh() async throws {
    let scheduler = ManualFileWatchScheduler()
    let harness = FileWatchCoordinatorHarness(scheduler: scheduler)
    let preview = try previewCandidate(path: "/workspace/README.md", paneID: "pane-preview")
    let visible = MutableFileWatchTestState([preview])

    await harness.coordinator.reconcile(
      contextProvider: { actionContext() },
      fileTreePanelStateProvider: { nil },
      previewCandidates: { visible.value }
    )
    await harness.events.removeAll()
    let scopes = await harness.watcher.startedScopes()
    let oldScope = try XCTUnwrap(scopes.last)

    visible.value = []
    try await harness.watcher.emit(
      .changed, changedPaths: ["/workspace/README.md"], scope: oldScope)
    await harness.yieldCoordinatorWork()

    let events = await harness.events.values()
    XCTAssertEqual(events, [])
    XCTAssertEqual(harness.coordinator.pendingDrainKeyCountForTests, 0)
  }

  func testPreviewRefreshQueuedBeforeRetargetRevalidatesBeforeExecution()
    async throws
  {
    let scheduler = ManualFileWatchScheduler()
    let harness = FileWatchCoordinatorHarness(scheduler: scheduler)
    let preview = MutableFileWatchTestState(
      try previewCandidate(path: "/workspace/old.md", paneID: "pane-preview")
    )
    let context = actionContext(
      deliveryTargetPane: pane("pane-preview", kind: .filePreview)
    )

    await harness.coordinator.reconcile(
      contextProvider: { context },
      fileTreePanelStateProvider: { nil },
      previewCandidates: { [preview.value] }
    )
    await harness.events.removeAll()
    let scopes = await harness.watcher.startedScopes()
    let oldScope = try XCTUnwrap(scopes.last)

    try await harness.watcher.emit(
      .changed,
      changedPaths: ["/workspace/old.md"],
      scope: oldScope
    )
    let previewRefreshQueued = await harness.waitForPendingDrainKeyCount(1)
    XCTAssertTrue(previewRefreshQueued)
    preview.value = try previewCandidate(path: "/workspace/new.md", paneID: "pane-preview")
    await scheduler.advance()
    await harness.yieldCoordinatorWork()

    let events = await harness.events.values()
    XCTAssertEqual(events, [])
  }

  func testConsumerStreamTerminatesWhenWatcherLifecycleEnds() async throws {
    let harness = FileWatchCoordinatorHarness()
    await harness.watchFilesPanel(try fileTreePanel(rootPath: "/workspace"))

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: nil),
      fileTreePanelState: nil,
      previewCandidates: { [] }
    )

    await harness.watcher.waitForTerminatedCount(1)
    let terminatedScopes = await harness.watcher.terminatedScopes()
    XCTAssertEqual(terminatedScopes.count, 1)
    XCTAssertEqual(terminatedScopes.first?.watchRootPath, "/workspace")
  }

  func testFinishedWatcherStreamClearsActiveScopeAndAllowsSameScopeRetry() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(rootPath: "/workspace")
    await harness.watchFilesPanel(panel)
    let firstStartedScopes = await harness.watcher.startedScopes()
    let firstScope = try XCTUnwrap(firstStartedScopes.last)

    await harness.watcher.finish(firstScope)
    await harness.watcher.waitForTerminatedCount(1)
    await harness.coordinator.waitForWatchStreamCompletion(for: firstScope)
    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: panel,
      previewCandidates: { [] }
    )

    let startedScopes = await harness.watcher.startedScopes()
    XCTAssertEqual(startedScopes.count, 2)
    XCTAssertEqual(startedScopes.last, firstScope)
  }

  func testWatcherFailureClearsActiveScopeAndAllowsSameScopeRetry() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(rootPath: "/workspace")
    await harness.watchFilesPanel(panel)
    let firstStartedScopes = await harness.watcher.startedScopes()
    let firstScope = try XCTUnwrap(firstStartedScopes.last)

    await harness.watcher.emitFailure(scope: firstScope)
    await harness.watcher.waitForStoppedCount(1)
    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: panel,
      previewCandidates: { [] }
    )

    let startedScopes = await harness.watcher.startedScopes()
    XCTAssertEqual(startedScopes.count, 2)
    XCTAssertEqual(startedScopes.last, firstScope)
  }

}
enum ControlledPreviewResponse {
  case text(String)
  case missing
}

actor ControlledPreviewLoader {
  private var queuedResponses: [ControlledPreviewResponse] = []
  private var pending:
    (FilePreviewRuntimeLoadRequest, CheckedContinuation<FilePreviewRuntimeLoadResult, Never>)?
  private var pendingWaiters: [CheckedContinuation<Void, Never>] = []

  func enqueue(_ response: ControlledPreviewResponse) {
    queuedResponses.append(response)
  }

  func load(_ request: FilePreviewRuntimeLoadRequest) async -> FilePreviewRuntimeLoadResult {
    if !queuedResponses.isEmpty {
      return result(request: request, response: queuedResponses.removeFirst())
    }

    return await withCheckedContinuation { continuation in
      pending = (request, continuation)
      let waiters = pendingWaiters
      pendingWaiters.removeAll()
      waiters.forEach { $0.resume() }
    }
  }

  func waitForPendingRequest() async {
    if pending != nil {
      return
    }
    await withCheckedContinuation { continuation in
      pendingWaiters.append(continuation)
    }
  }

  func completePending(_ response: ControlledPreviewResponse) {
    guard let pending else {
      return
    }
    self.pending = nil
    pending.1.resume(returning: result(request: pending.0, response: response))
  }

  private func result(
    request: FilePreviewRuntimeLoadRequest,
    response: ControlledPreviewResponse
  ) -> FilePreviewRuntimeLoadResult {
    switch response {
    case .text(let text):
      FilePreviewRuntimeLoadResult(
        request: request,
        resolution: .text(.complete),
        metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .text),
        content: .text(LocalFilePreviewTextContent(text: text, totalByteCount: text.count))
      )
    case .missing:
      FilePreviewRuntimeLoadResult(
        request: request,
        resolution: .missing,
        metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .missing),
        content: .empty
      )
    }
  }
}

func loadResult(
  request: FilePreviewRuntimeLoadRequest,
  text: String
) -> FilePreviewRuntimeLoadResult {
  FilePreviewRuntimeLoadResult(
    request: request,
    resolution: .text(.complete),
    metadata: FilePreviewPersistedMetadata(displayName: "README.md", detectedType: .text),
    content: .text(LocalFilePreviewTextContent(text: text, totalByteCount: text.count))
  )
}
