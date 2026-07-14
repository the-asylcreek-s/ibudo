import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class FileWatchRefreshCoordinatorTests: XCTestCase {
  func testVisibleFilesPanelStartsRootWatcherAndHiddenPanelDoesNot() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(rootPath: "/workspace")

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: nil),
      fileTreePanelState: panel,
      previewCandidate: { _ in nil }
    )
    await harness.yieldCoordinatorWork()
    let hiddenStartedScopes = await harness.watcher.startedScopes()
    XCTAssertEqual(hiddenStartedScopes, [])

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: panel,
      previewCandidate: { _ in nil }
    )

    let visibleStartedScopes = await harness.watcher.startedScopes()
    XCTAssertEqual(
      visibleStartedScopes,
      [
        try .treeRoot(
          workspaceID: "workspace-1",
          workspaceTabID: "tab-1",
          rootPath: "/workspace",
          sourcePaneContentID: "pane-terminal")
      ])
  }

  func testVisibleFilesPanelRefreshesRootBeforeStartingWatcher() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(rootPath: "/workspace")

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: panel,
      previewCandidate: { _ in nil }
    )

    let events = await harness.events.values()
    XCTAssertEqual(
      events,
      [
        "tree:/workspace",
        "watch:treeRoot:/workspace",
      ])
  }

  func testRootRetargetStopsOldWatcherAndStartsNewWatcher() async throws {
    let harness = FileWatchCoordinatorHarness()

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: try fileTreePanel(rootPath: "/workspace/one"),
      previewCandidate: { _ in nil }
    )
    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: try fileTreePanel(rootPath: "/workspace/two"),
      previewCandidate: { _ in nil }
    )

    let stoppedScopes = await harness.watcher.stoppedScopes()
    XCTAssertEqual(
      stoppedScopes,
      [
        try .treeRoot(
          workspaceID: "workspace-1",
          workspaceTabID: "tab-1",
          rootPath: "/workspace/one",
          sourcePaneContentID: "pane-terminal")
      ])
    let startedRootPaths = await harness.watcher.startedScopes().map(\.watchRootPath)
    XCTAssertEqual(
      startedRootPaths,
      [
        "/workspace/one", "/workspace/two",
      ])
  }

  func testChangedFileEventRefreshesOnlyAffectedLoadedParentDirectory() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(
      rootPath: "/workspace",
      loadedDirectories: ["/workspace", "/workspace/Sources", "/workspace/Tests"]
    )
    await harness.watchFilesPanel(panel)
    await harness.events.removeAll()

    let changedScopes = await harness.watcher.startedScopes()
    let changedScope = try XCTUnwrap(changedScopes.last)
    try await harness.watcher.emit(
      .changed,
      changedPaths: ["/workspace/Sources/App.swift"],
      scope: changedScope
    )
    await harness.events.waitForCount(1)

    let events = await harness.events.values()
    XCTAssertEqual(events, ["tree:/workspace/Sources"])
  }

  func testTreeEventRoutingUsesCurrentPanelStateAfterChildDirectoryLoads() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = MutableFileWatchTestState(
      try fileTreePanel(rootPath: "/workspace", loadedDirectories: ["/workspace"])
    )

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelStateProvider: { panel.value },
      previewCandidate: { _ in nil }
    )
    await harness.events.removeAll()
    let scopes = await harness.watcher.startedScopes()
    let scope = try XCTUnwrap(scopes.last)

    panel.value = try fileTreePanel(
      rootPath: "/workspace",
      loadedDirectories: ["/workspace", "/workspace/Sources"],
      expandedEntryIDs: ["Sources"]
    )

    try await harness.watcher.emit(
      .changed,
      changedPaths: ["/workspace/Sources/New.swift"],
      scope: scope
    )
    await harness.events.waitForCount(1)

    let events = await harness.events.values()
    XCTAssertEqual(events, ["tree:/workspace/Sources"])
  }

  func testBroadRescanRefreshesRootPlusExpandedLoadedDirectoriesOnly() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(
      rootPath: "/workspace",
      loadedDirectories: ["/workspace", "/workspace/Sources", "/workspace/Tests"],
      expandedEntryIDs: ["Sources", "Unloaded"]
    )
    await harness.watchFilesPanel(panel)
    await harness.events.removeAll()

    let rescanScopes = await harness.watcher.startedScopes()
    let rescanScope = try XCTUnwrap(rescanScopes.last)
    try await harness.watcher.emit(
      .rescan,
      changedPaths: ["/workspace"],
      scope: rescanScope
    )
    await harness.events.waitForCount(2)

    let events = await harness.events.values()
    XCTAssertEqual(
      Set(events),
      Set([
        "tree:/workspace",
        "tree:/workspace/Sources",
      ]))
  }

  func testBroadRescanConsumesTreeEventOnceForFileSearchIntake() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(
      rootPath: "/workspace",
      loadedDirectories: ["/workspace", "/workspace/Sources", "/workspace/Tests"],
      expandedEntryIDs: ["Sources"]
    )
    await harness.watchFilesPanel(panel)
    await harness.events.removeAll()
    let scopes = await harness.watcher.startedScopes()
    let scope = try XCTUnwrap(scopes.last)

    try await harness.watcher.emit(
      .rescan,
      changedPaths: ["/workspace"],
      scope: scope
    )
    await harness.events.waitForCount(2)
    await harness.yieldCoordinatorWork()

    let events = await harness.events.values()
    XCTAssertEqual(
      Set(events),
      Set([
        "tree:/workspace",
        "tree:/workspace/Sources",
      ]))
    XCTAssertEqual(harness.treeConsumptions.kinds(), [.rescan])
    XCTAssertEqual(harness.treeConsumptions.rootPaths(), ["/workspace"])
  }

  func testFocusedPreviewPaneStartsWatcherAndRefreshesThroughPaneID() async throws {
    let harness = FileWatchCoordinatorHarness()
    let preview = try previewCandidate(path: "/workspace/README.md", paneID: "pane-preview")

    await harness.coordinator.reconcile(
      context: actionContext(keyboardOwnerPane: pane("pane-preview", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidate: { $0 == "pane-preview" ? preview : nil }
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

  func testCommandTargetPreviewStartsWatcherAndStopsWhenCommandTargetChanges() async throws {
    let harness = FileWatchCoordinatorHarness()
    let preview = try previewCandidate(path: "/workspace/README.md", paneID: "pane-preview")

    await harness.coordinator.reconcile(
      context: actionContext(deliveryTargetPane: pane("pane-preview", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidate: { $0 == "pane-preview" ? preview : nil }
    )
    let previewScopes = await harness.watcher.startedScopes()
    let previewScope = try XCTUnwrap(previewScopes.last)
    XCTAssertEqual(previewScopes.count, 1)

    await harness.events.removeAll()
    try await harness.watcher.emit(
      .changed,
      changedPaths: ["/workspace/README.md"],
      scope: previewScope
    )
    await harness.events.waitForCount(1)

    let refreshEvents = await harness.events.values()
    XCTAssertEqual(refreshEvents, ["preview:pane-preview"])

    await harness.coordinator.reconcile(
      context: actionContext(deliveryTargetPane: pane("pane-other", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidate: { paneID in
        if paneID == "pane-preview" {
          return preview
        }
        return try? previewCandidate(path: "/workspace/CHANGELOG.md", paneID: "pane-other")
      }
    )

    await harness.watcher.waitForStoppedCount(1)
    let stoppedCount = await harness.watcher.stoppedScopes().count
    XCTAssertEqual(stoppedCount, 1)
    let retargetedScopes = await harness.watcher.startedScopes()
    XCTAssertEqual(retargetedScopes.count, 2)
    XCTAssertEqual(retargetedScopes.last?.workspaceTabID, "tab-1")
  }

  func testSelectedPreviewPaneAloneDoesNotStartOrRetainWatcher() async throws {
    let harness = FileWatchCoordinatorHarness()
    let preview = try previewCandidate(path: "/workspace/README.md", paneID: "pane-preview")

    await harness.coordinator.reconcile(
      context: actionContext(selectedPane: pane("pane-preview", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidate: { $0 == "pane-preview" ? preview : nil }
    )

    let startedScopes = await harness.watcher.startedScopes()
    XCTAssertEqual(startedScopes, [])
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

  func testDrainKeyTrackingClearsAfterCoalescedRefreshCompletes() async throws {
    let harness = FileWatchCoordinatorHarness()
    await harness.watchFilesPanel(try fileTreePanel(rootPath: "/workspace"))
    await harness.events.removeAll()
    let scopes = await harness.watcher.startedScopes()
    let scope = try XCTUnwrap(scopes.last)

    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/a.txt"], scope: scope)
    await harness.events.waitForCount(1)
    await harness.coordinator.drain()

    XCTAssertEqual(harness.coordinator.pendingDrainKeyCountForTests, 0)
  }

  func testDrainKeyTrackingClearsWhenWatcherStopsBeforeThrottleFires() async throws {
    let scheduler = ManualFileWatchScheduler()
    let harness = FileWatchCoordinatorHarness(scheduler: scheduler)
    let panel = try fileTreePanel(rootPath: "/workspace")
    await harness.watchFilesPanel(panel)
    await harness.events.removeAll()
    let scopes = await harness.watcher.startedScopes()
    let scope = try XCTUnwrap(scopes.last)

    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/a.txt"], scope: scope)
    await harness.yieldCoordinatorWork()
    XCTAssertEqual(harness.coordinator.pendingDrainKeyCountForTests, 1)

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: nil),
      fileTreePanelState: panel,
      previewCandidate: { _ in nil }
    )

    XCTAssertEqual(harness.coordinator.pendingDrainKeyCountForTests, 0)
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
      previewCandidate: { $0 == "pane-preview" ? preview : nil }
    )

    let events = await harness.events.values()
    XCTAssertEqual(
      events,
      [
        "preview:pane-preview",
        "watch:previewPane:/workspace",
      ])
  }

  func testStaleWatcherEventsAreDiscardedAfterRetargetAndShutdown() async throws {
    let harness = FileWatchCoordinatorHarness()
    await harness.watchFilesPanel(try fileTreePanel(rootPath: "/workspace/one"))
    let startedScopes = await harness.watcher.startedScopes()
    let oldScope = try XCTUnwrap(startedScopes.last)
    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: try fileTreePanel(rootPath: "/workspace/two"),
      previewCandidate: { _ in nil }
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
      previewCandidate: { _ in nil }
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
      previewCandidate: { _ in nil }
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
      previewCandidate: { _ in nil }
    )
    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: panel,
      previewCandidate: { _ in nil }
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
      previewCandidate: { _ in nil }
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
      previewCandidate: { $0 == "pane-first" ? first : nil }
    )
    let firstStartedScopes = await harness.watcher.startedScopes()
    let firstScope = try XCTUnwrap(firstStartedScopes.last)
    await harness.coordinator.reconcile(
      context: actionContext(deliveryTargetPane: pane("pane-second", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidate: { $0 == "pane-second" ? second : nil }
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
      previewCandidate: { $0 == "pane-preview" ? oldContext : nil }
    )
    let contextStartedScopes = await harness.watcher.startedScopes()
    let oldContextScope = try XCTUnwrap(contextStartedScopes.last)
    await harness.coordinator.reconcile(
      context: actionContext(deliveryTargetPane: pane("pane-preview", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidate: { $0 == "pane-preview" ? newContext : nil }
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
      previewCandidate: { _ in nil }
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

  func testPreviewWatcherEventAfterFocusLeavesBeforeReconcileDoesNotRefreshOldPane()
    async throws
  {
    let scheduler = ManualFileWatchScheduler()
    let harness = FileWatchCoordinatorHarness(scheduler: scheduler)
    let preview = try previewCandidate(path: "/workspace/README.md", paneID: "pane-preview")
    var context = actionContext(
      deliveryTargetPane: pane("pane-preview", kind: .filePreview)
    )

    await harness.coordinator.reconcile(
      contextProvider: { context },
      fileTreePanelStateProvider: { nil },
      previewCandidate: { $0 == "pane-preview" ? preview : nil }
    )
    await harness.events.removeAll()
    let scopes = await harness.watcher.startedScopes()
    let oldScope = try XCTUnwrap(scopes.last)

    context = actionContext(deliveryTargetPane: pane("pane-terminal", kind: .terminal))

    try await harness.watcher.emit(
      .changed,
      changedPaths: ["/workspace/README.md"],
      scope: oldScope
    )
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
      previewCandidate: { $0 == "pane-preview" ? preview.value : nil }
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
      previewCandidate: { _ in nil }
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
      previewCandidate: { _ in nil }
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
      previewCandidate: { _ in nil }
    )

    let startedScopes = await harness.watcher.startedScopes()
    XCTAssertEqual(startedScopes.count, 2)
    XCTAssertEqual(startedScopes.last, firstScope)
  }

  func testWatcherTriggeredPreviewRefreshKeepsReadyContentVisibleThenUpdatesOrShowsMissing()
    async throws
  {
    let loader = ControlledPreviewLoader()
    let location = try LocalFileLocation(path: "/workspace/README.md", rootPath: "/workspace")
    let model = FilePreviewRuntimeModel(
      workspaceID: "workspace-1",
      tabID: "tab-1",
      paneID: "pane-preview",
      context: FilePreviewPaneContext(location: location),
      loader: { request in
        await loader.load(request)
      },
      traceRecorder: nil
    )

    await loader.enqueue(.text("old"))
    await model.load()
    XCTAssertEqual(
      model.content, .text(LocalFilePreviewTextContent(text: "old", totalByteCount: 3)))

    let refreshTask = Task { @MainActor in
      await model.refresh()
    }
    await loader.waitForPendingRequest()
    XCTAssertEqual(model.state.requestIdentity?.paneID, "pane-preview")
    XCTAssertEqual(
      model.content, .text(LocalFilePreviewTextContent(text: "old", totalByteCount: 3)))

    await loader.completePending(.text("new"))
    _ = await refreshTask.value
    XCTAssertEqual(
      model.content, .text(LocalFilePreviewTextContent(text: "new", totalByteCount: 3)))

    await loader.enqueue(.missing)
    await model.refresh()
    guard case .failed(let resolution, _) = model.state else {
      return XCTFail("Expected missing file refresh to use existing failed preview state")
    }
    XCTAssertEqual(resolution, .missing)
  }

  func testLatePreviewRefreshResultsAfterCloseOrRetargetAreDiscarded() async throws {
    let firstLocation = try LocalFileLocation(path: "/workspace/old.md", rootPath: "/workspace")
    let secondLocation = try LocalFileLocation(path: "/workspace/new.md", rootPath: "/workspace")
    let model = FilePreviewRuntimeModel(
      workspaceID: "workspace-1",
      tabID: "tab-1",
      paneID: "pane-preview",
      context: FilePreviewPaneContext(location: firstLocation),
      loader: { request in
        FilePreviewRuntimeLoadResult(
          request: request,
          resolution: .text(.complete),
          metadata: FilePreviewPersistedMetadata(displayName: "old.md", detectedType: .text),
          content: .text(LocalFilePreviewTextContent(text: "old", totalByteCount: 3))
        )
      },
      traceRecorder: nil
    )
    let closeRequest = model.beginLoad()
    model.close()

    let closeApplied = model.apply(loadResult(request: closeRequest, text: "closed"))

    XCTAssertFalse(closeApplied)
    XCTAssertEqual(model.content, .empty)

    let retargetModel = FilePreviewRuntimeModel(
      workspaceID: "workspace-1",
      tabID: "tab-1",
      paneID: "pane-preview",
      context: FilePreviewPaneContext(location: firstLocation),
      loader: { request in
        FilePreviewRuntimeLoadResult(
          request: request,
          resolution: .text(.complete),
          metadata: FilePreviewPersistedMetadata(displayName: "old.md", detectedType: .text),
          content: .text(LocalFilePreviewTextContent(text: "old", totalByteCount: 3))
        )
      },
      traceRecorder: nil
    )
    let retargetRequest = retargetModel.beginLoad()
    retargetModel.replaceContext(FilePreviewPaneContext(location: secondLocation))

    let retargetApplied = retargetModel.apply(loadResult(request: retargetRequest, text: "stale"))

    XCTAssertFalse(retargetApplied)
    XCTAssertEqual(retargetModel.context.location, secondLocation)
    XCTAssertEqual(retargetModel.content, .empty)
  }

  func testWatcherLifecycleAndRefreshEmitRuntimeTraces() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(rootPath: "/workspace")

    await harness.watchFilesPanel(panel)
    let scopes = await harness.watcher.startedScopes()
    let scope = try XCTUnwrap(scopes.last)
    await harness.events.removeAll()

    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/a.txt"], scope: scope)
    await harness.events.waitForCount(1)
    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: nil),
      fileTreePanelState: panel,
      previewCandidate: { _ in nil }
    )
    await harness.yieldCoordinatorWork()

    let traceNames = await harness.traceRecords.names()
    XCTAssertTrue(traceNames.contains("file.watch.subscription_started"))
    XCTAssertTrue(traceNames.contains("file.watch.event_received"))
    XCTAssertTrue(traceNames.contains("file.watch.refresh_enqueued"))
    XCTAssertTrue(traceNames.contains("file.watch.refresh_started"))
    XCTAssertTrue(traceNames.contains("file.watch.refresh_completed"))
    XCTAssertTrue(traceNames.contains("file.watch.subscription_stopped"))

    let receivedTrace = await harness.traceRecords.record(named: "file.watch.event_received")
    let eventReceived = try XCTUnwrap(receivedTrace)
    XCTAssertEqual(eventReceived.attributes["workspace.id"], .string("workspace-1"))
    XCTAssertEqual(eventReceived.attributes["workspace_tab.id"], .string("tab-1"))
    XCTAssertEqual(eventReceived.attributes["scope.type"], .string("panel"))
    XCTAssertEqual(eventReceived.attributes["event.kind"], .string("changed"))
    XCTAssertEqual(eventReceived.attributes["changed_path.count"], .number(1))
    XCTAssertNil(eventReceived.attributes["root.path"])
    XCTAssertFalse(String(describing: eventReceived.attributes).contains("a.txt"))
  }

  func testPreviewWatcherRefreshEmitsPreviewSpecificRuntimeTrace() async throws {
    let harness = FileWatchCoordinatorHarness()
    let preview = try previewCandidate(path: "/workspace/README.md", paneID: "pane-preview")

    await harness.coordinator.reconcile(
      context: actionContext(keyboardOwnerPane: pane("pane-preview", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidate: { $0 == "pane-preview" ? preview : nil }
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

    let previewTraceRecord = await harness.traceRecords.record(
      named: "file.preview.refresh_completed")
    let previewTrace = try XCTUnwrap(previewTraceRecord)
    XCTAssertEqual(previewTrace.status, .succeeded)
    XCTAssertEqual(previewTrace.attributes["workspace.id"], .string("workspace-1"))
    XCTAssertEqual(previewTrace.attributes["workspace_tab.id"], .string("tab-1"))
    XCTAssertEqual(previewTrace.attributes["scope.type"], .string("pane"))
    XCTAssertEqual(previewTrace.attributes["pane.id"], .string("pane-preview"))
    XCTAssertEqual(previewTrace.attributes["refresh.key"], .string("preview_pane"))
    XCTAssertEqual(previewTrace.attributes["event.kind"], .string("changed"))
    XCTAssertEqual(previewTrace.attributes["changed_path.count"], .number(1))
    XCTAssertFalse(String(describing: previewTrace.attributes).contains("README.md"))
  }

  func testCoalescedRefreshAndStaleDiscardEmitRuntimeTraces() async throws {
    let harness = FileWatchCoordinatorHarness()
    await harness.watchFilesPanel(try fileTreePanel(rootPath: "/workspace"))
    await harness.events.removeAll()
    await harness.events.holdTreeRefreshes()
    let startedScopes = await harness.watcher.startedScopes()
    let scope = try XCTUnwrap(startedScopes.last)

    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/a.txt"], scope: scope)
    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/b.txt"], scope: scope)
    await harness.events.waitForCount(1)
    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: nil),
      fileTreePanelState: nil,
      previewCandidate: { _ in nil }
    )
    await harness.events.releaseTreeRefreshes()
    await harness.yieldCoordinatorWork()

    let coalescedTrace = await harness.traceRecords.record(named: "file.watch.refresh_coalesced")
    let coalesced = try XCTUnwrap(coalescedTrace)
    XCTAssertEqual(coalesced.attributes["coalesced.count"], .number(2))
    let traceNames = await harness.traceRecords.names()
    XCTAssertTrue(traceNames.contains("file.watch.refresh_stale_discarded"))
  }

  func testWatcherFailureActivityDedupesUntilSubscriptionRestart() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(rootPath: "/workspace")
    await harness.watchFilesPanel(panel)
    let startedScopes = await harness.watcher.startedScopes()
    let firstScope = try XCTUnwrap(startedScopes.last)

    await harness.watcher.emitFailure(scope: firstScope)
    await harness.watcher.emitFailure(scope: firstScope)
    await harness.yieldCoordinatorWork()

    var activities = await harness.activityEvents.values()
    XCTAssertEqual(activities.map(\.eventType), ["file_tree.watcher.failed"])
    XCTAssertEqual(activities.first?.category, .fileTree)
    XCTAssertEqual(activities.first?.context.scopeType, .panel)
    XCTAssertEqual(activities.first?.context.scopeID, PanelModeID.files.rawValue)
    XCTAssertEqual(activities.first?.diagnosticCode, "file_watch.test_failure")

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: panel,
      previewCandidate: { _ in nil }
    )
    let restartedScopes = await harness.watcher.startedScopes()
    let restartedScope = try XCTUnwrap(restartedScopes.last)
    await harness.watcher.emitFailure(scope: restartedScope)
    await harness.yieldCoordinatorWork()

    activities = await harness.activityEvents.values()
    XCTAssertEqual(
      activities.map(\.eventType),
      [
        "file_tree.watcher.failed",
        "file_tree.watcher.failed",
      ])
  }

  func testPreviewWatcherFailureActivityIsPaneScopedRedactedAndDedupedUntilRestart()
    async throws
  {
    let harness = FileWatchCoordinatorHarness()
    let homePath = FileManager.default.homeDirectoryForCurrentUser.path
    let rootPath = "\(homePath)/ibudo-preview-watch"
    let preview = try previewCandidate(
      path: "\(rootPath)/README.md",
      paneID: "pane-preview",
      rootPath: rootPath
    )

    await harness.coordinator.reconcile(
      context: actionContext(keyboardOwnerPane: pane("pane-preview", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidate: { $0 == "pane-preview" ? preview : nil }
    )
    let scopes = await harness.watcher.startedScopes()
    let scope = try XCTUnwrap(scopes.last)
    await harness.activityEvents.removeAll()

    await harness.watcher.emitFailure(
      scope: scope,
      reason: .startFailed,
      diagnosticCode: "file_watch.preview_start_failed",
      message: "Preview watcher failed for \(rootPath)/README.md."
    )
    await harness.watcher.emitFailure(
      scope: scope,
      reason: .startFailed,
      diagnosticCode: "file_watch.preview_start_failed",
      message: "Preview watcher failed for \(rootPath)/README.md."
    )
    await harness.yieldCoordinatorWork()

    var activities = await harness.activityEvents.values()
    XCTAssertEqual(activities.map(\.eventType), ["file_preview.watcher.failed"])
    let activity = try XCTUnwrap(activities.first)
    XCTAssertEqual(activity.category, .fileTree)
    XCTAssertEqual(activity.context.scopeType, .pane)
    XCTAssertEqual(activity.context.paneKind, .filePreview)
    XCTAssertEqual(activity.context.paneID, "pane-preview")
    XCTAssertEqual(activity.context.scopeID, "pane-preview")
    XCTAssertEqual(activity.diagnosticCode, "file_watch.preview_start_failed")
    XCTAssertEqual(activity.metadata["scope_type"], .string("pane"))
    XCTAssertEqual(activity.metadata["reason"], .string("startFailed"))
    guard case .string(let metadataRootPath)? = activity.metadata["root_path"] else {
      return XCTFail("Expected redacted root path metadata")
    }
    XCTAssertFalse(metadataRootPath.contains(homePath))

    let failedTraceRecord = await harness.traceRecords.record(
      named: "file.watch.subscription_failed")
    let failedTrace = try XCTUnwrap(failedTraceRecord)
    XCTAssertEqual(failedTrace.status, .failed)
    XCTAssertEqual(failedTrace.attributes["scope.type"], .string("pane"))
    XCTAssertEqual(failedTrace.attributes["pane.id"], .string("pane-preview"))
    XCTAssertEqual(
      failedTrace.attributes["diagnostic.code"],
      .string("file_watch.preview_start_failed")
    )

    await harness.coordinator.reconcile(
      context: actionContext(keyboardOwnerPane: pane("pane-preview", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidate: { $0 == "pane-preview" ? preview : nil }
    )
    let restartedScopes = await harness.watcher.startedScopes()
    let restartedScope = try XCTUnwrap(restartedScopes.last)
    await harness.watcher.emitFailure(
      scope: restartedScope,
      reason: .streamFailed,
      diagnosticCode: "file_watch.preview_stream_failed",
      message: "Preview watcher stream failed."
    )
    await harness.yieldCoordinatorWork()

    activities = await harness.activityEvents.values()
    XCTAssertEqual(
      activities.map(\.eventType),
      [
        "file_preview.watcher.failed",
        "file_preview.watcher.failed",
      ])
    XCTAssertEqual(activities.last?.diagnosticCode, "file_watch.preview_stream_failed")
  }

  func testWatcherTriggeredRefreshFailuresRecordScopedActivityEvents() async throws {
    let harness = FileWatchCoordinatorHarness(treeRefreshResult: false, previewRefreshResult: false)
    await harness.watchFilesPanel(try fileTreePanel(rootPath: "/workspace"))
    await harness.activityEvents.removeAll()
    await harness.events.removeAll()
    let treeScopes = await harness.watcher.startedScopes()
    let treeScope = try XCTUnwrap(treeScopes.last)

    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/a.txt"], scope: treeScope)
    await harness.events.waitForCount(1)
    await harness.events.removeAll()
    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/b.txt"], scope: treeScope)
    await harness.events.waitForCount(1)
    await harness.yieldCoordinatorWork()

    let preview = try previewCandidate(path: "/workspace/README.md", paneID: "pane-preview")
    await harness.coordinator.reconcile(
      context: actionContext(keyboardOwnerPane: pane("pane-preview", kind: .filePreview)),
      fileTreePanelState: nil,
      previewCandidate: { $0 == "pane-preview" ? preview : nil }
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

    var activities = await harness.activityEvents.values()
    XCTAssertEqual(
      activities.map(\.eventType),
      [
        "file_tree.watcher.refresh_failed",
        "file_preview.watcher.refresh_failed",
      ])
    XCTAssertEqual(activities.first?.context.scopeType, .panel)
    XCTAssertEqual(activities.last?.context.scopeType, .pane)
    XCTAssertEqual(activities.last?.context.paneKind, .filePreview)
    XCTAssertEqual(activities.last?.context.scopeID, "pane-preview")

    await harness.events.removeAll()
    try await harness.watcher.emit(
      .changed,
      changedPaths: ["/workspace/README.md"],
      scope: previewScope
    )
    await harness.events.waitForCount(1)
    await harness.yieldCoordinatorWork()

    activities = await harness.activityEvents.values()
    XCTAssertEqual(
      activities.map(\.eventType),
      [
        "file_tree.watcher.refresh_failed",
        "file_preview.watcher.refresh_failed",
      ])
  }

  func testFailedCurrentTreeRefreshStillConsumesEventForFileSearchIntake() async throws {
    let harness = FileWatchCoordinatorHarness(treeRefreshResult: false)
    await harness.watchFilesPanel(try fileTreePanel(rootPath: "/workspace"))
    await harness.events.removeAll()
    let treeScopes = await harness.watcher.startedScopes()
    let treeScope = try XCTUnwrap(treeScopes.last)

    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/a.txt"], scope: treeScope)
    await harness.events.waitForCount(1)
    await harness.yieldCoordinatorWork()

    XCTAssertEqual(harness.treeConsumptions.kinds(), [.changed])
    XCTAssertEqual(harness.treeConsumptions.rootPaths(), ["/workspace"])
  }
}

private func actionContext(
  activePanelMode: PanelModeID? = nil,
  workspaceID: WorkspaceID = "workspace-1",
  workspaceTabID: WorkspaceTabID = "tab-1",
  keyboardOwnerPane: PaneActionContext? = nil,
  selectedPane: PaneActionContext? = nil,
  deliveryTargetPane: PaneActionContext? = nil
) -> ActionContextSnapshot {
  ActionContextSnapshot(
    workspace: WorkspaceActionContext(id: workspaceID, index: 0, name: "Workspace"),
    workspaceTab: WorkspaceTabContext(id: workspaceTabID, index: 0, title: "Tab"),
    keyboardOwnerPane: keyboardOwnerPane,
    selectedPane: selectedPane,
    deliveryTargetPane: deliveryTargetPane,
    activePanelMode: activePanelMode
  )
}

private func pane(_ id: PaneContentID, kind: PaneKind) -> PaneActionContext {
  PaneActionContext(id: id, index: 0, kind: kind, title: id.rawValue)
}

private func fileTreePanel(
  rootPath: String,
  loadedDirectories: [String]? = nil,
  expandedEntryIDs: Set<FileTreeEntryID> = []
) throws -> FileTreePanelState {
  let rootContext = try FileTreeRootContext(
    workspaceID: "workspace-1",
    workspaceTabID: "tab-1",
    rootPath: rootPath,
    sourcePaneContentID: "pane-terminal"
  )
  let identity = try FileTreeRequestIdentity(
    workspaceID: "workspace-1",
    workspaceTabID: "tab-1",
    panelMode: .files,
    rootPath: rootPath,
    directoryPath: rootPath,
    sourcePaneContentID: "pane-terminal",
    contextGeneration: rootContext.contextGeneration,
    requestID: FileTreeRequestID("request-1")
  )
  let listing = FileTreeDirectoryListing(entries: [], isLimited: false, totalEntryCount: 0)
  let directories = loadedDirectories ?? [rootPath]
  let states = Dictionary(
    uniqueKeysWithValues: directories.map {
      ($0, FileTreeDirectoryState.loaded(listing, identity))
    })
  return FileTreePanelState(
    rootContext: rootContext,
    directoryState: .loaded(listing, identity),
    directoryStates: states,
    expandedEntryIDs: expandedEntryIDs
  )
}

private func previewCandidate(
  path: String,
  paneID: PaneContentID,
  rootPath: String = "/workspace"
) throws -> FileWatchRefreshCoordinator.PreviewCandidate {
  FileWatchRefreshCoordinator.PreviewCandidate(
    workspaceID: "workspace-1",
    workspaceTabID: "tab-1",
    paneID: paneID,
    context: FilePreviewPaneContext(
      location: try LocalFileLocation(path: path, rootPath: rootPath)),
    recoveryRootPath: rootPath,
    isClosed: false
  )
}

@MainActor
private final class MutableFileWatchTestState<Value>: @unchecked Sendable {
  var value: Value

  init(_ value: Value) {
    self.value = value
  }
}

@MainActor
private final class FileWatchCoordinatorHarness {
  let watcher = RecordingFileWatchStarter()
  let events = RecordedRefreshEvents()
  let traceRecords = RecordedTraceEvents()
  let activityEvents = RecordedActivityEvents()
  let treeConsumptions = RecordedTreeConsumptions()
  let coordinator: FileWatchRefreshCoordinator

  init(
    scheduler: any FileWatchCoalescerScheduler = TaskFileWatchScheduler(),
    treeRefreshResult: Bool = true,
    previewRefreshResult: Bool = true
  ) {
    coordinator = FileWatchRefreshCoordinator(
      startWatching: { [watcher] scope in
        await watcher.start(scope)
      },
      throttle: .milliseconds(1),
      scheduler: scheduler,
      treeRefresh: { [events] _, path in
        _ = await events.recordTree(path)
        return treeRefreshResult
      },
      previewRefresh: { [events] paneID in
        _ = await events.recordPreview(paneID)
        return previewRefreshResult
      },
      treeEventConsumed: { [treeConsumptions] scope, event in
        treeConsumptions.record(scope: scope, event: event)
      },
      watchStarted: { [events] scope in
        await events.recordWatch(scope)
      },
      trace: { [traceRecords] name, attributes, status in
        await traceRecords.record(name: name, attributes: attributes, status: status)
      },
      recordActivity: { [activityEvents] draft in
        await activityEvents.record(draft)
      }
    )
  }

  func watchFilesPanel(_ panel: FileTreePanelState) async {
    await coordinator.reconcile(
      context: actionContext(activePanelMode: .files),
      fileTreePanelState: panel,
      previewCandidate: { _ in nil }
    )
  }

  func treeRefresh(_ tabID: WorkspaceTabID, _ path: String) async -> Bool {
    await events.recordTree(path)
  }

  func yieldCoordinatorWork() async {
    for _ in 0..<10 {
      await Task.yield()
    }
  }

  func waitForPendingDrainKeyCount(_ count: Int) async -> Bool {
    for _ in 0..<50 {
      if coordinator.pendingDrainKeyCountForTests >= count {
        return true
      }
      await Task.yield()
    }
    return coordinator.pendingDrainKeyCountForTests >= count
  }
}

@MainActor
private final class RecordedTreeConsumptions {
  private var consumed: [(LocalFileWatchScope, LocalFileWatchEvent)] = []

  func record(scope: LocalFileWatchScope, event: LocalFileWatchEvent) {
    consumed.append((scope, event))
  }

  func kinds() -> [LocalFileWatchEventKind] {
    consumed.map(\.1.kind)
  }

  func rootPaths() -> [String] {
    consumed.map(\.0.watchRootPath)
  }
}

private actor RecordingFileWatchStarter {
  private var started: [LocalFileWatchScope] = []
  private var stopped: [LocalFileWatchScope] = []
  private var terminated: [LocalFileWatchScope] = []
  private var continuations: [LocalFileWatchScope: AsyncStream<LocalFileWatchItem>.Continuation] =
    [:]
  private var stoppedWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
  private var terminatedWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

  func start(_ scope: LocalFileWatchScope) -> any LocalFileWatchSubscription {
    let stream = AsyncStream<LocalFileWatchItem> { continuation in
      continuations[scope] = continuation
      continuation.onTermination = { [weak self] _ in
        Task {
          await self?.recordTermination(scope)
        }
      }
    }
    started.append(scope)
    return RecordingLocalFileWatchSubscription(scope: scope, stream: stream) { [weak self] scope in
      Task {
        await self?.stop(scope)
      }
    }
  }

  func emit(
    _ kind: LocalFileWatchEventKind,
    changedPaths: [String],
    scope: LocalFileWatchScope
  ) async throws {
    let event = try LocalFileWatchEvent(
      scope: scope,
      kind: kind,
      changedPaths: changedPaths,
      generation: .initial
    )
    continuations[scope]?.yield(.event(event))
  }

  func emitFailure(
    scope: LocalFileWatchScope,
    reason: LocalFileWatchFailureReason = .streamFailed,
    diagnosticCode: String = "file_watch.test_failure",
    message: String = "Test failure."
  ) {
    continuations[scope]?.yield(
      .failure(
        LocalFileWatchFailure(
          scope: scope,
          reason: reason,
          diagnosticCode: diagnosticCode,
          message: message
        )))
  }

  func finish(_ scope: LocalFileWatchScope) {
    continuations[scope]?.finish()
    continuations[scope] = nil
  }

  func startedScopes() -> [LocalFileWatchScope] {
    started
  }

  func stoppedScopes() -> [LocalFileWatchScope] {
    stopped
  }

  func terminatedScopes() -> [LocalFileWatchScope] {
    terminated
  }

  func waitForStoppedCount(_ count: Int) async {
    if stopped.count >= count {
      return
    }
    await withCheckedContinuation { continuation in
      stoppedWaiters.append((count, continuation))
    }
  }

  func waitForTerminatedCount(_ count: Int) async {
    if terminated.count >= count {
      return
    }
    await withCheckedContinuation { continuation in
      terminatedWaiters.append((count, continuation))
    }
  }

  private func stop(_ scope: LocalFileWatchScope) {
    stopped.append(scope)
    continuations[scope]?.finish()
    continuations[scope] = nil
    let ready = stoppedWaiters.filter { stopped.count >= $0.0 }
    stoppedWaiters.removeAll { stopped.count >= $0.0 }
    ready.forEach { $0.1.resume() }
  }

  private func recordTermination(_ scope: LocalFileWatchScope) {
    terminated.append(scope)
    let ready = terminatedWaiters.filter { terminated.count >= $0.0 }
    terminatedWaiters.removeAll { terminated.count >= $0.0 }
    ready.forEach { $0.1.resume() }
  }
}

private final class RecordingLocalFileWatchSubscription: LocalFileWatchSubscription,
  @unchecked Sendable
{
  let scope: LocalFileWatchScope
  let items: AsyncStream<LocalFileWatchItem>
  private let stopHandler: @Sendable (LocalFileWatchScope) -> Void

  init(
    scope: LocalFileWatchScope,
    stream: AsyncStream<LocalFileWatchItem>,
    stopHandler: @escaping @Sendable (LocalFileWatchScope) -> Void
  ) {
    self.scope = scope
    self.items = stream
    self.stopHandler = stopHandler
  }

  func stop() {
    stopHandler(scope)
  }
}

private actor RecordedRefreshEvents {
  private var events: [String] = []
  private var holdTree = false
  private var treeContinuations: [CheckedContinuation<Void, Never>] = []
  private var countWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

  func recordTree(_ path: String) async -> Bool {
    events.append("tree:\(path)")
    resumeCountWaiters()
    if holdTree {
      await withCheckedContinuation { continuation in
        treeContinuations.append(continuation)
      }
    }
    return true
  }

  func recordPreview(_ paneID: PaneContentID) async -> Bool {
    events.append("preview:\(paneID.rawValue)")
    resumeCountWaiters()
    return true
  }

  func recordWatch(_ scope: LocalFileWatchScope) async {
    switch scope {
    case .treeRoot:
      events.append("watch:treeRoot:\(scope.watchRootPath)")
    case .previewPane:
      events.append("watch:previewPane:\(scope.watchRootPath)")
    }
    resumeCountWaiters()
  }

  func holdTreeRefreshes() {
    holdTree = true
  }

  func releaseTreeRefreshes() {
    holdTree = false
    let continuations = treeContinuations
    treeContinuations.removeAll()
    continuations.forEach { $0.resume() }
  }

  func values() -> [String] {
    events
  }

  func removeAll() {
    events.removeAll()
  }

  func waitForCount(_ count: Int) async {
    if events.count >= count {
      return
    }
    await withCheckedContinuation { continuation in
      countWaiters.append((count, continuation))
    }
  }

  private func resumeCountWaiters() {
    let ready = countWaiters.filter { events.count >= $0.0 }
    countWaiters.removeAll { events.count >= $0.0 }
    ready.forEach { $0.1.resume() }
  }
}

private struct RecordedTraceEvent: Sendable {
  var name: String
  var attributes: [String: RuntimeTraceAttributeValue]
  var status: RuntimeTraceStatus
}

private actor RecordedTraceEvents {
  private var records: [RecordedTraceEvent] = []

  func record(
    name: String,
    attributes: [String: RuntimeTraceAttributeValue],
    status: RuntimeTraceStatus
  ) {
    records.append(RecordedTraceEvent(name: name, attributes: attributes, status: status))
  }

  func names() -> [String] {
    records.map(\.name)
  }

  func record(named name: String) -> RecordedTraceEvent? {
    records.first { $0.name == name }
  }
}

private actor RecordedActivityEvents {
  private var events: [ActivityEventDraft] = []

  func record(_ draft: ActivityEventDraft) {
    events.append(draft)
  }

  func values() -> [ActivityEventDraft] {
    events
  }

  func removeAll() {
    events.removeAll()
  }
}

private enum ControlledPreviewResponse {
  case text(String)
  case missing
}

private actor ControlledPreviewLoader {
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

private func loadResult(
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
