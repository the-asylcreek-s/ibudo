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

  func testWatchChangesAllowLocalSearchToPublishBeforeOneFollowUp() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(root: rootContext, status: .idle)
    await harness.suspendRebuild(rootPath: "/workspace")
    let store = harness.store()
    defer { store.stop() }
    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForScanStartCount(1)
    let firstRoot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1")?.root)
    let scope = try LocalFileWatchScope.treeRoot(
      workspaceID: "workspace-1", workspaceTabID: "tab-1", rootPath: "/workspace",
      sourcePaneContentID: "pane-1")
    for _ in 0..<3 { store.markActiveRootStaleAndRebuild(scope: scope, reason: "changed") }
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.root, firstRoot)
    await harness.releaseRebuild(rootPath: "/workspace")
    await harness.waitForTraceName("file.search.index_completed")
    let published = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(published.root, firstRoot)
    let mirrorRecords4 = await store.recordsForTesting("tab-1")
    XCTAssertEqual(mirrorRecords4.map(\.relativePath), ["rebuilt.swift"])
    let scansAtPublication = await harness.scanStartRootPaths()
    XCTAssertEqual(scansAtPublication.count, 1)

    await harness.waitForScanCount(2)
    await harness.settle(store)
    let finalScans = await harness.scanStartRootPaths()
    XCTAssertEqual(finalScans.count, 2)
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.root.indexGeneration, firstRoot.indexGeneration.next())
  }

  func testSlowLocalQueryPublishesWhileWatchedIndexIsRebuilding() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(root: rootContext, status: .idle)
    await harness.suspendRebuild(rootPath: "/workspace")
    let store = harness.store()
    defer { store.stop() }
    await store.reconcileAndRequestIndex(
      context: actionContext(), fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"])
    await harness.waitForScanStartCount(1)
    let scope = try LocalFileWatchScope.treeRoot(
      workspaceID: "workspace-1", workspaceTabID: "tab-1", rootPath: "/workspace",
      sourcePaneContentID: "pane-1")
    store.markActiveRootStaleAndRebuild(scope: scope, reason: "changed")
    await harness.releaseRebuild(rootPath: "/workspace")
    await harness.waitForTraceName("file.search.index_completed")
    let first = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))

    await harness.suspendRebuild(rootPath: "/workspace")
    await harness.suspendSearch(rootPath: "/workspace")
    store.searchCurrentRoot(tabID: "tab-1", query: FileSearchQuery(rawText: "rebuilt"))
    await harness.waitForSearchStartCount(1)
    await harness.waitForScanStartCount(2)
    let starts = await harness.scanStartRootPaths()
    XCTAssertEqual(starts.count, 2)
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.status, first.status)

    await harness.releaseSearch(rootPath: "/workspace")
    await harness.waitForTraceName("file.search.query_completed")
    let refreshing = store.currentRootSnapshot(for: "tab-1")
    XCTAssertEqual(refreshing?.root, first.root)
    XCTAssertEqual(refreshing?.results.map(\.record.relativePath), ["rebuilt.swift"])
    XCTAssertEqual(refreshing?.hasAcceptedQueryPresentation, true)

    await harness.suspendSearch(rootPath: "/workspace")
    await harness.releaseRebuild(rootPath: "/workspace")
    await harness.waitForSearchStartCount(2)
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.results, refreshing?.results)
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.hasAcceptedQueryPresentation, true)
    await harness.releaseSearch(rootPath: "/workspace")
    await harness.settle(store)
    let refreshed = store.currentRootSnapshot(for: "tab-1")
    XCTAssertEqual(refreshed?.root.indexGeneration, first.root.indexGeneration.next())
    XCTAssertEqual(refreshed?.results.map(\.record.relativePath), ["rebuilt.swift"])
    XCTAssertEqual(refreshed?.results.first?.record.generation, refreshed?.root.indexGeneration)
  }

  func testLocalWatchChangeWaitsUntilLocalWorkspaceIsDisplayed() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext, status: .ready(FileSearchIndexSummary(indexedCount: 0)))
    let store = harness.store()
    defer { store.stop() }
    await store.reconcileAndRequestIndex(
      context: actionContext(), fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"])
    let scope = try LocalFileWatchScope.treeRoot(
      workspaceID: "workspace-1", workspaceTabID: "tab-1", rootPath: "/workspace",
      sourcePaneContentID: "pane-1")
    store.setLocalWorkspaceDisplayed(false)
    for _ in 0..<3 { store.markActiveRootStaleAndRebuild(scope: scope, reason: "changed") }
    await harness.settle(store)
    let offscreenScans = await harness.scanStartRootPaths()
    XCTAssertEqual(offscreenScans, [])

    store.setLocalWorkspaceDisplayed(true)
    await harness.waitForScanStartCount(1)
    let onscreenScans = await harness.scanStartRootPaths()
    XCTAssertEqual(onscreenScans, ["/workspace"])
  }

  func testPacedWatchChangeHeldByHiddenLocalWorkspaceReplaysOnceOnRedisplay() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(root: rootContext, status: .idle)
    await harness.suspendRebuild(rootPath: "/workspace")
    let store = harness.store()
    store.watchRebuildMinimumCooldown = .zero
    defer { store.stop() }
    await store.reconcileAndRequestIndex(
      context: actionContext(), fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"])
    await harness.waitForScanStartCount(1)
    let scope = try LocalFileWatchScope.treeRoot(
      workspaceID: "workspace-1", workspaceTabID: "tab-1", rootPath: "/workspace",
      sourcePaneContentID: "pane-1")
    store.markActiveRootStaleAndRebuild(scope: scope, reason: "changed")
    store.setLocalWorkspaceDisplayed(false)
    await harness.releaseRebuild(rootPath: "/workspace")
    await harness.waitForTraceName("file.search.index_completed")
    await harness.settle(store)
    let hiddenScans = await harness.scanStartRootPaths()
    XCTAssertEqual(hiddenScans.count, 1)
    // Lets the paced follow-up run while hidden; a late run would only weaken this test.
    try await Task.sleep(nanoseconds: 50_000_000)

    store.setLocalWorkspaceDisplayed(true)
    await harness.waitForScanStartCount(2)
    await harness.settle(store)
    let redisplayedScans = await harness.scanStartRootPaths()
    XCTAssertEqual(redisplayedScans.count, 2)
  }

  func testWatcherEventForActiveMatchingRootMarksStaleAndEnqueuesRebuild() async throws {
    let harness = FileSearchRuntimeHarness(scanDelayNanoseconds: 40_000_000)
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    let storedRecord = try searchRecord(rootPath: "/workspace", path: "/workspace/README.md")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [storedRecord]
    )
    let store = harness.store()
    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )

    store.markActiveRootStaleAndRebuild(
      scope: try .treeRoot(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        rootPath: "/workspace",
        sourcePaneContentID: "pane-1"
      ),
      reason: "changed"
    )
    let mirrorRecords3 = await store.recordsForTesting("tab-1")
    XCTAssertEqual(
      mirrorRecords3.map(\.relativePath), ["README.md"])
    await harness.waitForScanCount(1)
    await harness.settle(store)

    let mirrorRecords2 = await store.recordsForTesting("tab-1")
    XCTAssertEqual(
      mirrorRecords2.map(\.relativePath), ["rebuilt.swift"])
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.status, .ready(FileSearchIndexSummary(indexedCount: 1)))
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
    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )

    store.markActiveRootStaleAndRebuild(
      scope: try .treeRoot(
        workspaceID: "workspace-1",
        workspaceTabID: "old-tab",
        rootPath: "/workspace",
        sourcePaneContentID: "pane-1"
      ),
      reason: "changed"
    )
    store.markActiveRootStaleAndRebuild(
      scope: try .treeRoot(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        rootPath: "/workspace",
        sourcePaneContentID: "old-pane"
      ),
      reason: "changed"
    )
    await harness.settle(store)

    let scanRootPaths = await harness.scanRootPaths()
    XCTAssertEqual(scanRootPaths, [])
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.status, .ready(FileSearchIndexSummary(indexedCount: 1)))
  }

  func testStaleSuccessfulRecordsRemainVisibleWhenBackgroundRebuildFails() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    let storedRecord = try searchRecord(rootPath: "/workspace", path: "/workspace/README.md")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext,
      status: .stale(FileSearchIndexSummary(indexedCount: 1)),
      records: [storedRecord]
    )
    harness.rebuildResults["/workspace"] = try indexResult(
      root: rootContext,
      status: .failed(.failedIndexing, FileSearchIndexSummary(indexedCount: 1)),
      records: []
    )
    let store = harness.store()

    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForScanCount(1)
    await harness.settle(store)

    let snapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    let mirrorRecords1 = await store.recordsForTesting("tab-1")
    XCTAssertEqual(mirrorRecords1.map(\.relativePath), ["README.md"])
    XCTAssertEqual(snapshot.status, .stale(.init(indexedCount: 1)))
    let activities = await harness.activityDraftsSnapshot()
    let activity = try XCTUnwrap(activities.first)
    XCTAssertEqual(activities.map(\.eventType), ["file_search.rebuild.failed"])
    XCTAssertEqual(activity.category, .fileTree)
    XCTAssertEqual(activity.severity, .error)
    XCTAssertEqual(activity.status, .failed)
    XCTAssertNil(activity.actionID)
    XCTAssertEqual(activity.diagnosticCode, "file_search_rebuild_failed")
    XCTAssertEqual(activity.metadata["scope"], .string("file_search"))
    XCTAssertEqual(activity.metadata["index_scope"], .string("file_index"))
  }

  func testActiveQueryIsReissuedAfterIndexRebuildCompletes() async throws {
    let harness = FileSearchRuntimeHarness(scanDelayNanoseconds: 40_000_000)
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    let query = FileSearchQuery(rawText: "rebuilt")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(root: rootContext, status: .idle)
    harness.searchResults["/workspace"] = try storedResult(
      root: rootContext, query: query, records: [])
    let store = harness.store()

    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await harness.waitForScanCount(1)
    await harness.settle(store)

    let searchStartRootPaths = await harness.searchStartRootPaths()
    XCTAssertEqual(searchStartRootPaths, ["/workspace", "/workspace"])
  }

}
