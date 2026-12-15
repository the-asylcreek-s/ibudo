import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import XCTest

@MainActor
extension FileSearchRuntimeTests {
  func testTabReturnKeepsCompletedSnapshotDuringWatchRefresh() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext,
      status: .stale(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace", path: "/workspace/Cached.swift")]
    )
    await harness.suspendRebuild(rootPath: "/workspace")
    let store = harness.store()
    defer { store.stop() }
    let panelState = FileTreePanelState(rootContext: rootContext)
    let liveTabs: Set<WorkspaceTabID> = ["tab-1", "tab-2"]

    await store.reconcileAndRequestIndex(
      context: actionContext(), fileTreePanelState: panelState, liveTabIDs: liveTabs)
    await harness.waitForScanStartCount(1)
    await store.reconcileAndRequestIndex(
      context: actionContext(workspaceTabID: "tab-2"), fileTreePanelState: nil,
      liveTabIDs: liveTabs)
    await store.reconcileAndRequestIndex(
      context: actionContext(), fileTreePanelState: panelState, liveTabIDs: liveTabs)
    await harness.waitForScanStartCount(2)

    let snapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(snapshot.status, .stale(.init(indexedCount: 1)))
    let mirrorRecords5 = await store.recordsForTesting("tab-1")
    XCTAssertEqual(mirrorRecords5.map(\.relativePath), ["Cached.swift"])
    await harness.releaseRebuild(rootPath: "/workspace")
  }

  /// A root with an index hears of changes from the feed, so a watcher event never rebuilds it.
  func testWatcherEventForAWantedRootStartsNoRebuild() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace", path: "/workspace/README.md")]
    )
    let store = harness.store()
    defer { store.stop() }
    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )

    store.noteActiveRootChange(scope: try treeScope(tabID: "tab-1", sourcePaneContentID: "pane-1"))
    await harness.settle(store)

    let scans = await harness.scanStartRootPaths()
    XCTAssertEqual(scans, [])
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.status, .ready(FileSearchIndexSummary(indexedCount: 1)))
  }

  /// A loaded snapshot nobody asked an index for has no feed, so a change makes it stale.
  func testWatcherEventForAnUnwantedRootMarksItStaleWithoutRebuilding() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace", path: "/workspace/README.md")]
    )
    let store = harness.store()
    defer { store.stop() }
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )

    store.noteActiveRootChange(scope: try treeScope(tabID: "tab-1", sourcePaneContentID: "pane-1"))
    await harness.settle(store)

    let scans = await harness.scanStartRootPaths()
    XCTAssertEqual(scans, [])
    guard case .stale = store.currentRootSnapshot(for: "tab-1")?.status else {
      return XCTFail("Expected a stale snapshot")
    }
  }

  func testWatcherEventForOldRootSourceOrTabIsDiscarded() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace", path: "/workspace/README.md")]
    )
    let store = harness.store()
    defer { store.stop() }
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )

    store.noteActiveRootChange(scope: try treeScope(tabID: "old-tab", sourcePaneContentID: "pane-1"))
    store.noteActiveRootChange(scope: try treeScope(tabID: "tab-1", sourcePaneContentID: "old-pane"))
    await harness.settle(store)

    let scanRootPaths = await harness.scanRootPaths()
    XCTAssertEqual(scanRootPaths, [])
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.status, .ready(FileSearchIndexSummary(indexedCount: 1)))
  }

  private func treeScope(
    tabID: WorkspaceTabID, sourcePaneContentID: PaneContentID
  ) throws -> LocalFileWatchScope {
    try .treeRoot(
      workspaceID: "workspace-1", workspaceTabID: tabID, rootPath: "/workspace",
      sourcePaneContentID: sourcePaneContentID)
  }
}
