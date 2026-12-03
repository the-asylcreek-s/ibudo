import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import XCTest

@MainActor
extension FileSearchRuntimeTests {
  func testTabReturnKeepsCompletedSQLiteSnapshotDuringWatchRefresh() async throws {
    let fixture = try WatchReloadFixture()
    defer { fixture.cleanup() }
    try fixture.seedCompleted()
    let started = expectation(description: "Both watch scans started")
    started.expectedFulfillmentCount = 2
    let firstStarted = expectation(description: "First watch scan persisted queued status")
    firstStarted.assertForOverFulfill = false
    let store = FileSearchRuntimeStore(
      indexStore: fixture.store,
      rebuildIndex: { request in
        started.fulfill()
        try? await Task.sleep(for: .seconds(30))
        return Self.failedWatchScan(request)
      },
      traceRecorder: RuntimeTraceRecorder(lineSink: { line in
        if line.contains("\"name\":\"file.search.index_started\"") { firstStarted.fulfill() }
      }))
    defer { store.stop() }

    await fixture.selectRoot(in: store)
    store.markActiveRootStaleAndRebuild(scope: try fixture.watchScope(), reason: "changed")
    await fulfillment(of: [firstStarted], timeout: 5)
    await store.reconcileAndRequestIndex(
      context: actionContext(workspaceTabID: "tab-2"), fileTreePanelState: nil,
      liveTabIDs: ["tab-1", "tab-2"])
    await fixture.selectRoot(in: store)
    await fulfillment(of: [started], timeout: 5)

    let snapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(snapshot.root, fixture.replacement)
    XCTAssertEqual(snapshot.status, .stale(.init(indexedCount: 1)))
    XCTAssertEqual(snapshot.records.map(\.relativePath), ["Cached.swift"])
    XCTAssertEqual(
      try fixture.store.recordsForRoot(root: fixture.replacement, limit: 10).status, .queued)
  }

  func testReloadAfterFailedSQLiteWatchRefreshKeepsCompletedRecordsWhileRetrying() async throws {
    let fixture = try WatchReloadFixture()
    defer { fixture.cleanup() }
    try fixture.seedCompleted()
    let failed = expectation(description: "Watch refresh persisted failure")
    let original = FileSearchRuntimeStore(
      indexStore: fixture.store,
      rebuildIndex: { Self.failedWatchScan($0) },
      traceRecorder: RuntimeTraceRecorder(lineSink: { line in
        if line.contains("\"name\":\"file.search.index_failed\"") { failed.fulfill() }
      }))
    defer { original.stop() }
    await fixture.selectRoot(in: original)
    original.markActiveRootStaleAndRebuild(scope: try fixture.watchScope(), reason: "changed")
    await fulfillment(of: [failed], timeout: 5)
    original.stop()

    let started = expectation(description: "Fresh runtime retry started")
    let reopened = FileSearchRuntimeStore(
      indexStore: fixture.store,
      rebuildIndex: { request in
        started.fulfill()
        try? await Task.sleep(for: .seconds(30))
        return Self.failedWatchScan(request)
      },
      traceRecorder: nil)
    defer { reopened.stop() }
    await fixture.selectRoot(in: reopened)
    await fulfillment(of: [started], timeout: 5)

    let snapshot = try XCTUnwrap(reopened.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(snapshot.root, fixture.replacement)
    XCTAssertEqual(snapshot.status, .stale(.init(indexedCount: 1)))
    XCTAssertEqual(snapshot.records.map(\.relativePath), ["Cached.swift"])
  }

  func testFirstSQLiteIndexReportsIndexingWhileScanRuns() async throws {
    let fixture = try WatchReloadFixture()
    defer { fixture.cleanup() }
    let started = expectation(description: "First scan started")
    let store = FileSearchRuntimeStore(
      indexStore: fixture.store,
      rebuildIndex: { request in
        started.fulfill()
        try? await Task.sleep(for: .seconds(30))
        return Self.failedWatchScan(request)
      },
      traceRecorder: nil)
    defer { store.stop() }
    await fixture.selectRoot(in: store)
    await fulfillment(of: [started], timeout: 5)

    let snapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(snapshot.status, .indexing(.init()))
    XCTAssertEqual(snapshot.records, [])
  }

  func testFailedSQLiteReloadRetryKeepsStaleRecordsBeforeAnyQueryIsAccepted() async throws {
    let fixture = try WatchReloadFixture()
    defer { fixture.cleanup() }
    try fixture.seedCompleted()
    let replacement = fixture.replacement
    try fixture.store.upsertRootStatus(
      root: replacement, status: .queued, generation: replacement.indexGeneration,
      contentRevision: replacement.contentRevision)
    let failed = expectation(description: "Reload retry published failure")
    let runtime = FileSearchRuntimeStore(
      indexStore: fixture.store,
      rebuildIndex: { Self.failedWatchScan($0) },
      traceRecorder: RuntimeTraceRecorder(lineSink: { line in
        if line.contains("\"name\":\"file.search.index_failed\"") { failed.fulfill() }
      }))
    defer { runtime.stop() }
    await fixture.selectRoot(in: runtime)
    await fulfillment(of: [failed], timeout: 5)

    let snapshot = try XCTUnwrap(runtime.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(snapshot.root, replacement)
    XCTAssertFalse(snapshot.hasAcceptedQueryPresentation)
    XCTAssertEqual(snapshot.status, .stale(.init(indexedCount: 1)))
    XCTAssertEqual(snapshot.records.map(\.relativePath), ["Cached.swift"])
    XCTAssertEqual(
      try fixture.store.recordsForRoot(root: replacement, limit: 10).status,
      .failed(.failedIndexing, nil))
  }

  nonisolated private static func failedWatchScan(
    _ request: LocalFileSearchIndexRequest
  ) -> LocalFileSearchIndexResult {
    let root = request.rootIdentity!
    let status = FileSearchIndexStatus.failed(.failedIndexing, nil)
    return LocalFileSearchIndexResult(
      rootIdentity: root, records: [], status: status, summary: .init(),
      diagnostics: FileSearchDiagnostics(
        rootIdentity: root, status: status, summary: .init(), resultState: .failed,
        executedOnMainThread: false))
  }

  func testFreshRuntimeLoadsLatestWatcherGeneratedSnapshotForRootScope() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    let baseRoot = try rootIdentity(from: rootContext)
    harness.storedSnapshotsByIdentity[baseRoot] = FileSearchStoredSnapshot(
      root: baseRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [try searchRecord(rootPath: "/workspace", path: "/workspace/old.swift")]
    )
    let firstStore = harness.store()

    await firstStore.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    firstStore.markActiveRootStaleAndRebuild(
      scope: try .treeRoot(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        rootPath: "/workspace",
        sourcePaneContentID: "pane-1"
      ),
      reason: "changed"
    )
    await harness.waitForScanCount(1)
    await harness.drain()

    let freshStore = harness.store()
    await freshStore.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )

    let snapshot = try XCTUnwrap(freshStore.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(snapshot.root.indexGeneration, FileSearchIndexGeneration(1))
    XCTAssertEqual(snapshot.root.contentRevision, FileSearchContentRevision(1))
    XCTAssertEqual(snapshot.status, .ready(FileSearchIndexSummary(indexedCount: 1)))
    XCTAssertEqual(snapshot.records.map(\.relativePath), ["rebuilt.swift"])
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
    XCTAssertEqual(published.records.map(\.relativePath), ["rebuilt.swift"])
    let scansAtPublication = await harness.scanStartRootPaths()
    XCTAssertEqual(scansAtPublication.count, 1)

    await harness.waitForScanCount(2, timeout: .seconds(3))
    await harness.drain()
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
    await harness.waitForScanStartCount(2, timeout: .seconds(3))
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
    await harness.drain()
    let refreshed = store.currentRootSnapshot(for: "tab-1")
    XCTAssertEqual(refreshed?.root.indexGeneration, first.root.indexGeneration.next())
    XCTAssertEqual(refreshed?.results.map(\.record.relativePath), ["rebuilt.swift"])
    XCTAssertEqual(refreshed?.results.first?.record.generation, refreshed?.root.indexGeneration)
  }

  func testLocalWatchPauseGrowsWithRebuildDuration() async throws {
    let harness = FileSearchRuntimeHarness(scanDelayNanoseconds: 250_000_000)
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(root: rootContext, status: .idle)
    let store = harness.store()
    defer { store.stop() }
    await store.reconcileAndRequestIndex(
      context: actionContext(), fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"])
    await harness.waitForTraceName("file.search.index_completed")
    let traces = await harness.traceNames()
    XCTAssertTrue(traces.contains("file.search.index_completed"))
    let scope = try LocalFileWatchScope.treeRoot(
      workspaceID: "workspace-1", workspaceTabID: "tab-1", rootPath: "/workspace",
      sourcePaneContentID: "pane-1")
    store.markActiveRootStaleAndRebuild(scope: scope, reason: "changed")

    // A fixed one-second pause would allow the next scan here. This scan needs at least 2.5 seconds.
    await harness.waitForScanStartCount(2, timeout: .milliseconds(1250))
    let starts = await harness.scanStartRootPaths()
    XCTAssertEqual(starts, ["/workspace"])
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
    await harness.drain()
    let offscreenScans = await harness.scanStartRootPaths()
    XCTAssertEqual(offscreenScans, [])

    store.setLocalWorkspaceDisplayed(true)
    await harness.waitForScanStartCount(1)
    let onscreenScans = await harness.scanStartRootPaths()
    XCTAssertEqual(onscreenScans, ["/workspace"])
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
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.records.map(\.relativePath), ["README.md"])
    await harness.waitForScanCount(1)

    let staleRootPaths = await harness.staleRootPaths()
    XCTAssertEqual(staleRootPaths, ["/workspace"])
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
    await harness.drain()

    let scanRootPaths = await harness.scanRootPaths()
    let staleRootPaths = await harness.staleRootPaths()
    XCTAssertEqual(scanRootPaths, [])
    XCTAssertEqual(staleRootPaths, [])
  }

  func testStopCancelsPendingStaleMarkerWork() async throws {
    let harness = FileSearchRuntimeHarness(staleMarkDelayNanoseconds: 40_000_000)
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
        workspaceTabID: "tab-1",
        rootPath: "/workspace",
        sourcePaneContentID: "pane-1"
      ),
      reason: "changed"
    )
    store.stop()
    await harness.drain()

    let staleRootPaths = await harness.staleRootPaths()
    XCTAssertEqual(staleRootPaths, [])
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
    await harness.drain()

    let snapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(snapshot.records.map(\.relativePath), ["README.md"])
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

  func testFailedRebuildTracesIndexFailed() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(root: rootContext, status: .idle)
    harness.rebuildResults["/workspace"] = try indexResult(
      root: rootContext,
      status: .failed(.failedIndexing, nil),
      records: []
    )
    let store = harness.store()

    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForScanCount(1)
    await harness.drain()

    let traceNames = await harness.traceNames()
    XCTAssertTrue(traceNames.contains("file.search.index_failed"))
    XCTAssertFalse(traceNames.contains("file.search.index_completed"))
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
    await harness.drain()

    let searchStartRootPaths = await harness.searchStartRootPaths()
    XCTAssertEqual(searchStartRootPaths, ["/workspace", "/workspace"])
  }

}

@MainActor
private struct WatchReloadFixture {
  let directory: URL
  private let database: AppDatabase
  let store: FileSearchIndexStore
  let context: FileTreeRootContext
  let root: FileSearchRootIdentity
  let replacement: FileSearchRootIdentity

  init() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-watch-reload-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    database = try AppDatabase.open(at: directory.appendingPathComponent("search.sqlite"))
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    store = FileSearchIndexStore(database: database)
    context = try fileTreeRootContext(rootPath: directory.path)
    root = try rootIdentity(from: context)
    replacement = try FileSearchRootIdentity(
      workspaceID: root.workspaceID, workspaceTabID: root.workspaceTabID, rootPath: root.rootPath,
      sourcePaneContentID: root.sourcePaneContentID, rootGeneration: root.rootGeneration,
      indexGeneration: root.indexGeneration.next(), contentRevision: root.contentRevision.next())
  }

  func seedCompleted() throws {
    let cached = try searchRecord(rootPath: root.rootPath, path: root.rootPath + "/Cached.swift")
    try store.upsertRootStatus(
      root: root, status: .ready(.init(indexedCount: 1)), generation: root.indexGeneration,
      contentRevision: root.contentRevision)
    try store.replaceRecords(root: root, generation: root.indexGeneration, records: [cached])
  }

  func watchScope() throws -> LocalFileWatchScope {
    try .treeRoot(
      workspaceID: root.workspaceID, workspaceTabID: root.workspaceTabID, rootPath: root.rootPath,
      sourcePaneContentID: root.sourcePaneContentID)
  }

  func selectRoot(in runtime: FileSearchRuntimeStore) async {
    await runtime.reconcileAndRequestIndex(
      context: actionContext(localCWD: root.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: context), liveTabIDs: ["tab-1", "tab-2"])
  }

  func cleanup() {
    try? database.close()
    try? FileManager.default.removeItem(at: directory)
  }
}
