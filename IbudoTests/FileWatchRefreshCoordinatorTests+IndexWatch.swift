import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
extension FileWatchRefreshCoordinatorTests {
  func testClosedPanelWatchesOnlyAfterIndexRequestAndForwardsChangesToSearch() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(rootPath: "/workspace")
    let reconciles = harness.reconcileOnRequest(context: { actionContext(activePanelMode: nil) }, panel: { panel })

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: nil), fileTreePanelState: panel, previewCandidate: { _ in nil })
    await harness.yieldCoordinatorWork()
    let beforeRequest = await harness.watcher.startedScopes()
    XCTAssertEqual(beforeRequest, [], "A closed panel with no index request starts no watch.")

    harness.coordinator.noteIndexRequested(tabID: "tab-1")
    harness.coordinator.noteIndexRequested(tabID: "tab-1")
    let started = await harness.waitForStartedCount(1)
    XCTAssertEqual(reconciles.value, 1, "Repeated requests for a watched root do not reconcile.")
    let treeEvents = await harness.events.values().filter { $0.hasPrefix("tree:") }
    XCTAssertEqual(treeEvents, [], "Nothing refreshes the closed panel's tree.")

    let scope = try XCTUnwrap(started.first)
    try await harness.watcher.emit(.rescan, changedPaths: ["/workspace"], scope: scope)
    try await harness.watcher.emit(.changed, changedPaths: ["/workspace/new.txt"], scope: scope)
    await harness.traceRecords.waitForCount(2, named: "file.watch.event_received")
    await harness.yieldCoordinatorWork()
    XCTAssertEqual(
      harness.treeConsumptions.kinds(), [.changed],
      "The first event only reports what the scan read; the later change reaches the search index.")
    let treeRefreshes = await harness.events.values().filter { $0.hasPrefix("tree:") }
    XCTAssertEqual(treeRefreshes, [])
    harness.coordinator.stop()
  }

  func testIndexRequestIsDroppedWhenTheRootChanges() async throws {
    let harness = FileWatchCoordinatorHarness()
    let one = try fileTreePanel(rootPath: "/workspace/one")
    let two = try fileTreePanel(rootPath: "/workspace/two")
    let panel = MutableFileWatchTestState(one)
    _ = harness.reconcileOnRequest(context: { actionContext(activePanelMode: nil) }, panel: { panel.value })

    harness.coordinator.noteIndexRequested(tabID: "tab-1")
    _ = await harness.waitForStartedCount(1)

    panel.value = two
    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: nil), fileTreePanelState: two, previewCandidate: { _ in nil })
    await harness.watcher.waitForStoppedCount(1)
    let stopped = await harness.watcher.stoppedScopes().map(\.watchRootPath)
    XCTAssertEqual(stopped, ["/workspace/one"])

    panel.value = one
    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: nil), fileTreePanelState: one, previewCandidate: { _ in nil })
    await harness.yieldCoordinatorWork()
    let started = await harness.watcher.startedScopes().map(\.watchRootPath)
    XCTAssertEqual(started, ["/workspace/one"], "The request does not follow the tab back.")
    harness.coordinator.stop()
  }

  func testOpeningThePanelOnARequestedRootKeepsTheWatchAndRefreshesTheRoot() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(rootPath: "/workspace")
    _ = harness.reconcileOnRequest(context: { actionContext(activePanelMode: nil) }, panel: { panel })
    harness.coordinator.noteIndexRequested(tabID: "tab-1")
    _ = await harness.waitForStartedCount(1)

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: .files), fileTreePanelState: panel,
      previewCandidate: { _ in nil })
    let opened = await harness.events.values().filter { $0.hasPrefix("tree:") }
    XCTAssertEqual(opened, ["tree:/workspace"])

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: nil), fileTreePanelState: panel, previewCandidate: { _ in nil })
    await harness.yieldCoordinatorWork()
    let started = await harness.watcher.startedScopes()
    let stopped = await harness.watcher.stoppedScopes()
    XCTAssertEqual(started.count, 1, "The panel and the search share one watch.")
    XCTAssertEqual(stopped, [], "A requested root stays watched after the panel closes.")
    harness.coordinator.stop()
  }

  func testFailedOrEndedWatchRestartsThroughReconcile() async throws {
    let harness = FileWatchCoordinatorHarness(
      retryBackoff: RetryBackoff(initial: .milliseconds(2), maximum: .milliseconds(4)))
    let panel = try fileTreePanel(rootPath: "/workspace")
    let reconciles = harness.reconcileOnRequest(
      context: { actionContext(activePanelMode: .files) }, panel: { panel })
    await harness.watchFilesPanel(panel)
    var started = await harness.waitForStartedCount(1)
    let scope = try XCTUnwrap(started.first)

    await harness.watcher.emitFailure(scope: scope)
    started = await harness.waitForStartedCount(2)
    XCTAssertEqual(started.count, 2)
    XCTAssertEqual(reconciles.value, 1, "One failure schedules one retry.")

    try await harness.watcher.emit(.rescan, changedPaths: ["/workspace"], scope: scope)
    await harness.watcher.finish(scope)
    started = await harness.waitForStartedCount(3)
    XCTAssertEqual(started.count, 3, "A stream that ends restarts too.")
    harness.coordinator.stop()
  }
}

extension FileWatchCoordinatorHarness {
  /// Runs a reconcile with the given providers whenever the coordinator asks for one.
  func reconcileOnRequest(
    context: @escaping @MainActor () -> ActionContextSnapshot,
    panel: @escaping @MainActor () -> FileTreePanelState
  ) -> MutableFileWatchTestState<Int> {
    let count = MutableFileWatchTestState(0)
    coordinator.scheduleReconcile = { [coordinator] in
      count.value += 1
      Task { @MainActor in
        await coordinator.reconcile(
          context: context(), fileTreePanelState: panel(), previewCandidate: { _ in nil })
      }
    }
    return count
  }

  func waitForStartedCount(_ count: Int) async -> [LocalFileWatchScope] {
    _ = await waitUntil { await self.watcher.startedScopes().count >= count }
    return await watcher.startedScopes()
  }

  func waitUntil(_ condition: @MainActor () async -> Bool) async -> Bool {
    for _ in 0..<1000 {
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(2))
    }
    return false
  }
}
