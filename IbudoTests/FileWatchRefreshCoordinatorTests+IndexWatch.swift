import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
extension FileWatchRefreshCoordinatorTests {
  /// The search index follows the server's change feed, so a closed panel needs no watch of its own.
  func testClosedPanelStartsNoWatch() async throws {
    let harness = FileWatchCoordinatorHarness()
    let panel = try fileTreePanel(rootPath: "/workspace")
    _ = harness.reconcileOnRequest(context: { actionContext(activePanelMode: nil) }, panel: { panel })

    await harness.coordinator.reconcile(
      context: actionContext(activePanelMode: nil), fileTreePanelState: panel, previewCandidate: { _ in nil })
    await harness.yieldCoordinatorWork()

    let started = await harness.watcher.startedScopes()
    XCTAssertEqual(started, [])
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
