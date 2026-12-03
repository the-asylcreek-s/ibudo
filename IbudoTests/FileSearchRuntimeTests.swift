import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import XCTest

@MainActor
final class FileSearchRuntimeTests: XCTestCase {
  func testSearchCurrentRootRanksCachedRecordsWithoutStorageSearch() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-cached-query-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let databaseURL = directory.appendingPathComponent("search.sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let storageReadCount = LockedCounter()
    let indexStore = FileSearchIndexStore(
      database: database,
      recordReadMeasurement: { _ in storageReadCount.increment() }
    )
    let rootContext = try fileTreeRootContext(rootPath: directory.path)
    let root = try rootIdentity(from: rootContext)
    let cachedRecord = try searchRecord(
      rootPath: rootContext.rootPath,
      path: rootContext.rootPath + "/Sources/Cached.swift"
    )
    try indexStore.upsertRootStatus(
      root: root,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      generation: root.indexGeneration,
      contentRevision: root.contentRevision
    )
    try indexStore.replaceRecords(
      root: root, generation: root.indexGeneration, records: [cachedRecord])
    let store = FileSearchRuntimeStore(indexStore: indexStore, traceRecorder: nil)

    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    XCTAssertGreaterThan(storageReadCount.value, 0)
    storageReadCount.reset()
    store.searchCurrentRoot(tabID: "tab-1", query: FileSearchQuery(rawText: "cached"))
    for _ in 0..<100 where store.currentRootSnapshot(for: "tab-1")?.results.isEmpty == true {
      await Task.yield()
    }

    XCTAssertEqual(storageReadCount.value, 0)
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.results.map(\.record.relativePath),
      ["Sources/Cached.swift"]
    )
  }

  func testNewQueryCancelsSuspendedPreviousQueryAndOnlyPublishesCurrentGeneration() async throws {
    let harness = FileSearchRuntimeHarness()
    let gate = SuspendedFileSearchQueryGate()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    let records = try [
      searchRecord(rootPath: rootContext.rootPath, path: "/workspace/Alpha.swift"),
      searchRecord(rootPath: rootContext.rootPath, path: "/workspace/Beta.swift"),
    ]
    harness.storedSnapshots[rootContext.rootPath] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: records.count)),
      records: records
    )
    let store = harness.store(searchRecords: { records, root, query, limit in
      try await gate.query(records: records, root: root, query: query, limit: limit)
    })

    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: FileSearchQuery(rawText: "Alpha"))
    await gate.waitUntilStarted("Alpha")
    store.searchCurrentRoot(tabID: "tab-1", query: FileSearchQuery(rawText: "Beta"))
    await gate.waitUntilStarted("Beta")
    await gate.release("Alpha")
    await gate.release("Beta")
    await harness.drain()

    let snapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(snapshot.query.rawText, "Beta")
    XCTAssertEqual(snapshot.results.map(\.record.basename), ["Beta.swift"])
  }

  func testEmptyQueryRemainsInactiveAndDoesNotLaunchQueryWork() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots[rootContext.rootPath] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: rootContext.rootPath, path: "/workspace/Cached.swift")]
    )
    let invocationCount = LockedCounter()
    let store = harness.store(searchRecords: { records, root, query, limit in
      invocationCount.increment()
      return try await FileSearchQueryService().query(
        records: records, root: root, query: query, limit: limit)
    })

    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: FileSearchQuery(rawText: ""))
    await harness.drain()

    XCTAssertEqual(invocationCount.value, 0)
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.results, [])
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.hasAcceptedQueryPresentation, false)
  }

  func testSameRootSnapshotReuseDoesNotInvalidateSuspendedQueryIdentity() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    let storedRoot = try FileSearchRootIdentity(
      workspaceID: rootContext.workspaceID,
      workspaceTabID: rootContext.workspaceTabID,
      rootPath: rootContext.rootPath,
      sourcePaneContentID: rootContext.sourcePaneContentID,
      rootGeneration: rootContext.contextGeneration,
      indexGeneration: FileSearchIndexGeneration(1),
      contentRevision: FileSearchContentRevision(1)
    )
    let query = FileSearchQuery(rawText: "current")
    let record = try searchRecord(rootPath: rootContext.rootPath, path: "/workspace/current.swift")
    harness.storedSnapshotsByIdentity[storedRoot] = FileSearchStoredSnapshot(
      root: storedRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [record]
    )
    harness.searchResults[rootContext.rootPath] = try storedResult(
      root: rootContext, query: query, records: [record])
    let store = harness.store()
    let context = actionContext(localCWD: rootContext.rootPath)
    let panelState = FileTreePanelState(rootContext: rootContext)
    await store.reconcileAndRequestIndex(
      context: context,
      fileTreePanelState: panelState,
      liveTabIDs: ["tab-1"]
    )

    await harness.suspendSearch(rootPath: rootContext.rootPath)
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await store.reconcileAndRequestIndex(
      context: context,
      fileTreePanelState: panelState,
      liveTabIDs: ["tab-1"]
    )
    let rootAfterReuse = store.currentRootSnapshot(for: "tab-1")?.root

    await harness.releaseSearch(rootPath: rootContext.rootPath)
    await harness.waitForTraceName("file.search.query_completed")
    let resultsAfterReuse = store.currentRootSnapshot(for: "tab-1")?.results
    let snapshotLoadCount = await harness.snapshotLoadStartCount(rootPath: rootContext.rootPath)

    XCTAssertEqual(rootAfterReuse, storedRoot)
    XCTAssertEqual(resultsAfterReuse?.map(\.record.basename), ["current.swift"])
    XCTAssertEqual(snapshotLoadCount, 1)
  }

  func testSameRootSnapshotReuseDoesNotInvalidateSuspendedRebuildIdentity() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    let storedRoot = try FileSearchRootIdentity(
      workspaceID: rootContext.workspaceID,
      workspaceTabID: rootContext.workspaceTabID,
      rootPath: rootContext.rootPath,
      sourcePaneContentID: rootContext.sourcePaneContentID,
      rootGeneration: rootContext.contextGeneration,
      indexGeneration: FileSearchIndexGeneration(1),
      contentRevision: FileSearchContentRevision(1)
    )
    harness.storedSnapshotsByIdentity[storedRoot] = FileSearchStoredSnapshot(
      root: storedRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [try searchRecord(rootPath: rootContext.rootPath, path: "/workspace/old.swift")]
    )
    let store = harness.store()
    let context = actionContext(localCWD: rootContext.rootPath)
    let panelState = FileTreePanelState(rootContext: rootContext)
    await store.reconcileAndRequestIndex(
      context: context,
      fileTreePanelState: panelState,
      liveTabIDs: ["tab-1"]
    )

    await harness.suspendRebuild(rootPath: rootContext.rootPath)
    store.markActiveRootStaleAndRebuild(
      scope: try .treeRoot(
        workspaceID: rootContext.workspaceID,
        workspaceTabID: rootContext.workspaceTabID,
        rootPath: rootContext.rootPath,
        sourcePaneContentID: rootContext.sourcePaneContentID
      ),
      reason: "changed"
    )
    await harness.waitForScanStartCount(1)
    let rebuildingRoot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1")?.root)
    await store.reconcileAndRequestIndex(
      context: context,
      fileTreePanelState: panelState,
      liveTabIDs: ["tab-1"]
    )
    let rootAfterReuse = store.currentRootSnapshot(for: "tab-1")?.root

    await harness.releaseRebuild(rootPath: rootContext.rootPath)
    await harness.waitForScanCount(1)
    await harness.drain()
    let settledAfterReuse = store.currentRootSnapshot(for: "tab-1")
    let snapshotLoadCount = await harness.snapshotLoadStartCount(rootPath: rootContext.rootPath)

    XCTAssertEqual(rootAfterReuse, rebuildingRoot)
    XCTAssertEqual(settledAfterReuse?.root.indexGeneration, rebuildingRoot.indexGeneration.next())
    XCTAssertEqual(settledAfterReuse?.records.map(\.basename), ["rebuilt.swift"])
    XCTAssertEqual(settledAfterReuse?.status, .ready(FileSearchIndexSummary(indexedCount: 1)))
    XCTAssertEqual(snapshotLoadCount, 1)
  }

  func testConcurrentSameTargetSnapshotReconciliationDeduplicatesLoadAndActivity() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots[rootContext.rootPath] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 0))
    )
    let store = harness.store()
    let context = actionContext(localCWD: rootContext.rootPath)
    let panelState = FileTreePanelState(rootContext: rootContext)
    await harness.suspendSnapshotLoad(rootPath: rootContext.rootPath)

    let first = Task { @MainActor in
      await store.reconcileAndRequestIndex(
        context: context,
        fileTreePanelState: panelState,
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: rootContext.rootPath)
    let second = Task { @MainActor in
      await store.reconcileAndRequestIndex(
        context: context,
        fileTreePanelState: panelState,
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.drain()

    let loadCountWhileSuspended = await harness.snapshotLoadStartCount(
      rootPath: rootContext.rootPath)
    let activeWhileSuspended = store.hasActivePresentationWork(for: "tab-1")
    await harness.releaseSnapshotLoad(rootPath: rootContext.rootPath)
    await first.value
    await second.value

    XCTAssertEqual(loadCountWhileSuspended, 1)
    XCTAssertTrue(activeWhileSuspended)
    XCTAssertFalse(store.hasActivePresentationWork(for: "tab-1"))
  }

  func testCoalescedReconciliationUpgradesQueryRevalidationOnce() async throws {
    let harness = FileSearchRuntimeHarness()
    let activeRoot = try fileTreeRootContext(rootPath: "/workspace/active")
    let inactiveRoot = try fileTreeRootContext(
      rootPath: "/workspace/inactive", generation: FileTreeContextGeneration(2))
    let query = FileSearchQuery(rawText: "swift")
    let record = try searchRecord(
      rootPath: activeRoot.rootPath, path: activeRoot.rootPath + "/Cached.swift")
    harness.storedSnapshots[activeRoot.rootPath] = try storedSnapshot(
      root: activeRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [record]
    )
    harness.storedSnapshots[inactiveRoot.rootPath] = try storedSnapshot(
      root: inactiveRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 0))
    )
    harness.searchResults[activeRoot.rootPath] = try storedResult(
      root: activeRoot, query: query, records: [record])
    harness.searchResults[inactiveRoot.rootPath] = try storedResult(
      root: inactiveRoot, query: query, records: [])
    let store = harness.store()
    let activeContext = actionContext(localCWD: activeRoot.rootPath)
    let activePanelState = FileTreePanelState(rootContext: activeRoot)

    await store.reconcileAndRequestIndex(
      context: activeContext,
      fileTreePanelState: activePanelState,
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: inactiveRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: inactiveRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForSearchStartCount(2)

    harness.throwingSnapshotRoots = [activeRoot.rootPath]
    await store.reconcileAndRequestIndex(
      context: activeContext,
      fileTreePanelState: activePanelState,
      liveTabIDs: ["tab-1"]
    )
    harness.throwingSnapshotRoots = []
    await harness.suspendSnapshotLoad(rootPath: activeRoot.rootPath)

    let first = Task { @MainActor in
      await store.reconcileAndRequestIndex(
        context: activeContext,
        fileTreePanelState: activePanelState,
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: activeRoot.rootPath)
    await store.reconcileAndRequestIndex(
      context: activeContext,
      fileTreePanelState: activePanelState,
      liveTabIDs: ["tab-1"],
      revalidateActiveQueryAfterSnapshot: true
    )
    await harness.releaseSnapshotLoad(rootPath: activeRoot.rootPath)
    await first.value
    await harness.waitForSearchStartCount(3)
    await harness.drain()

    let searchStarts = await harness.searchStartRootPaths()
    XCTAssertEqual(searchStarts, [activeRoot.rootPath, inactiveRoot.rootPath, activeRoot.rootPath])
  }

  func testResetDuringSnapshotLoadRejectsCompletionAndReloadsNextReconcile() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots[rootContext.rootPath] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [try searchRecord(rootPath: rootContext.rootPath, path: "/workspace/Old.swift")]
    )
    let store = harness.store()
    let context = actionContext(localCWD: rootContext.rootPath)
    let panelState = FileTreePanelState(rootContext: rootContext)
    await harness.suspendSnapshotLoad(rootPath: rootContext.rootPath)

    let reconcile = Task { @MainActor in
      await store.reconcileSelectedTab(
        context: context,
        fileTreePanelState: panelState,
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: rootContext.rootPath)
    XCTAssertEqual(
      store.resetCurrentRoot(
        actionID: "diagnostics.reset_file_search_index",
        target: FileSearchDiagnosticActionTarget(
          actionID: "diagnostics.reset_file_search_index", rootPath: rootContext.rootPath),
        context: context
      ),
      .succeeded
    )

    await harness.releaseSnapshotLoad(rootPath: rootContext.rootPath)
    await reconcile.value
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.records, [])
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.status, .idle)
    XCTAssertFalse(store.hasActivePresentationWork(for: "tab-1"))

    await store.reconcileSelectedTab(
      context: context,
      fileTreePanelState: panelState,
      liveTabIDs: ["tab-1"]
    )
    let snapshotLoadRootPaths = await harness.snapshotLoadRootPaths()
    XCTAssertEqual(snapshotLoadRootPaths, [rootContext.rootPath, rootContext.rootPath])
  }

  func testFailedResetDuringSnapshotLoadPreservesCompletionAndReuse() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots[rootContext.rootPath] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [try searchRecord(rootPath: rootContext.rootPath, path: "/workspace/Current.swift")]
    )
    harness.throwingClearRoots = [rootContext.rootPath]
    let store = harness.store()
    let context = actionContext(localCWD: rootContext.rootPath)
    let panelState = FileTreePanelState(rootContext: rootContext)
    await harness.suspendSnapshotLoad(rootPath: rootContext.rootPath)

    let reconcile = Task { @MainActor in
      await store.reconcileAndRequestIndex(
        context: context,
        fileTreePanelState: panelState,
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: rootContext.rootPath)
    let resetResult = store.resetCurrentRoot(
      actionID: "diagnostics.reset_file_search_index",
      target: FileSearchDiagnosticActionTarget(
        actionID: "diagnostics.reset_file_search_index", rootPath: rootContext.rootPath),
      context: context
    )
    await harness.releaseSnapshotLoad(rootPath: rootContext.rootPath)
    await reconcile.value
    await store.reconcileAndRequestIndex(
      context: context,
      fileTreePanelState: panelState,
      liveTabIDs: ["tab-1"]
    )

    let snapshotLoadRootPaths = await harness.snapshotLoadRootPaths()
    XCTAssertNotEqual(resetResult, .succeeded)
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.records.map(\.basename), ["Current.swift"])
    XCTAssertEqual(snapshotLoadRootPaths, [rootContext.rootPath])
  }

  func testStopDuringSnapshotLoadRejectsCompletionAndClearsActivity() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots[rootContext.rootPath] = try storedSnapshot(
      root: rootContext, status: .ready(FileSearchIndexSummary(indexedCount: 0)))
    let store = harness.store()
    await harness.suspendSnapshotLoad(rootPath: rootContext.rootPath)

    let reconcile = Task { @MainActor in
      await store.reconcileAndRequestIndex(
        context: actionContext(localCWD: rootContext.rootPath),
        fileTreePanelState: FileTreePanelState(rootContext: rootContext),
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: rootContext.rootPath)
    store.stop()
    await harness.releaseSnapshotLoad(rootPath: rootContext.rootPath)
    await reconcile.value

    XCTAssertNil(store.model(for: "tab-1"))
    XCTAssertFalse(store.hasActivePresentationWork(for: "tab-1"))
  }

  func testSameScopeRebuildFinishingBeforeSnapshotCannotBeRolledBack() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots[rootContext.rootPath] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [try searchRecord(rootPath: rootContext.rootPath, path: "/workspace/Old.swift")]
    )
    let store = harness.store()
    await harness.suspendSnapshotLoad(rootPath: rootContext.rootPath)

    let reconcile = Task { @MainActor in
      await store.reconcileSelectedTab(
        context: actionContext(localCWD: rootContext.rootPath),
        fileTreePanelState: FileTreePanelState(rootContext: rootContext),
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: rootContext.rootPath)
    store.requestIndex(tabID: "tab-1")
    store.markActiveRootStaleAndRebuild(
      scope: try .treeRoot(
        workspaceID: rootContext.workspaceID,
        workspaceTabID: rootContext.workspaceTabID,
        rootPath: rootContext.rootPath,
        sourcePaneContentID: rootContext.sourcePaneContentID
      ),
      reason: "changed"
    )
    await harness.waitForScanCount(1)
    await harness.drain()
    let rebuilt = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))

    await harness.releaseSnapshotLoad(rootPath: rootContext.rootPath)
    await reconcile.value
    let settled = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))

    XCTAssertEqual(settled, rebuilt)
    XCTAssertEqual(settled.records.map(\.basename), ["rebuilt.swift"])
    XCTAssertEqual(settled.root.indexGeneration, FileSearchIndexGeneration(1))
    XCTAssertFalse(store.hasActivePresentationWork(for: "tab-1"))
  }

  func testAtoBtoAWhileOriginalALoadIsSuspendedUsesFreshToken() async throws {
    let harness = FileSearchRuntimeHarness()
    let firstRoot = try fileTreeRootContext(rootPath: "/workspace/a")
    let secondRoot = try fileTreeRootContext(
      rootPath: "/workspace/b", generation: FileTreeContextGeneration(2))
    harness.storedSnapshots[firstRoot.rootPath] = try storedSnapshot(
      root: firstRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [try searchRecord(rootPath: firstRoot.rootPath, path: "/workspace/a/Current.swift")]
    )
    harness.storedSnapshots[secondRoot.rootPath] = try storedSnapshot(
      root: secondRoot, status: .ready(FileSearchIndexSummary(indexedCount: 0)))
    let store = harness.store()
    await harness.suspendSnapshotLoad(rootPath: firstRoot.rootPath)

    let originalA = Task { @MainActor in
      await store.reconcileAndRequestIndex(
        context: actionContext(localCWD: firstRoot.rootPath),
        fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: firstRoot.rootPath)
    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: secondRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
    let freshA = Task { @MainActor in
      await store.reconcileAndRequestIndex(
        context: actionContext(localCWD: firstRoot.rootPath),
        fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStartCount(2, rootPath: firstRoot.rootPath)
    let loadCountWhileSuspended = await harness.snapshotLoadStartCount(
      rootPath: firstRoot.rootPath)

    await harness.releaseSnapshotLoad(rootPath: firstRoot.rootPath)
    await originalA.value
    await freshA.value
    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: firstRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )

    let finalLoadCount = await harness.snapshotLoadStartCount(rootPath: firstRoot.rootPath)
    XCTAssertEqual(loadCountWhileSuspended, 2)
    XCTAssertEqual(finalLoadCount, 2)
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.records.map(\.basename), ["Current.swift"])
  }

  func testReconciliationTracesFailedAndStaleDiscardedDispositions() async throws {
    let harness = FileSearchRuntimeHarness()
    let failedRoot = try fileTreeRootContext(rootPath: "/workspace/failed")
    let staleRoot = try fileTreeRootContext(
      rootPath: "/workspace/stale", generation: FileTreeContextGeneration(2))
    let currentRoot = try fileTreeRootContext(
      rootPath: "/workspace/current", generation: FileTreeContextGeneration(3))
    harness.throwingSnapshotRoots = [failedRoot.rootPath]
    harness.storedSnapshots[staleRoot.rootPath] = try storedSnapshot(
      root: staleRoot, status: .ready(FileSearchIndexSummary(indexedCount: 0)))
    harness.storedSnapshots[currentRoot.rootPath] = try storedSnapshot(
      root: currentRoot, status: .ready(FileSearchIndexSummary(indexedCount: 0)))
    let store = harness.store()

    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: failedRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: failedRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.suspendSnapshotLoad(rootPath: staleRoot.rootPath)
    let staleReconcile = Task { @MainActor in
      await store.reconcileAndRequestIndex(
        context: actionContext(localCWD: staleRoot.rootPath),
        fileTreePanelState: FileTreePanelState(rootContext: staleRoot),
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: staleRoot.rootPath)
    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: currentRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: currentRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.releaseSnapshotLoad(rootPath: staleRoot.rootPath)
    await staleReconcile.value

    let traces = await harness.traceRecords(named: "file.search.snapshot.reconcile")
    let dispositions = traces.compactMap { record in
      (record["attributes"] as? [String: Any])?["reconciliation.disposition"] as? String
    }
    XCTAssertTrue(dispositions.contains("failed"))
    XCTAssertTrue(dispositions.contains("stale_discarded"))
  }

  func testStorageFailureRetryRevalidatesAcceptedResultsAfterSnapshotRecovery() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    let inactiveRootContext = try fileTreeRootContext(
      rootPath: "/workspace/other", generation: FileTreeContextGeneration(2))
    let query = FileSearchQuery(rawText: "swift")
    let cachedRecord = try searchRecord(
      rootPath: rootContext.rootPath,
      path: rootContext.rootPath + "/Cached.swift"
    )
    let freshRecord = try searchRecord(
      rootPath: rootContext.rootPath,
      path: rootContext.rootPath + "/Fresh.swift"
    )
    harness.storedSnapshots[rootContext.rootPath] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [cachedRecord]
    )
    harness.storedSnapshots[inactiveRootContext.rootPath] = try storedSnapshot(
      root: inactiveRootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 0))
    )
    harness.searchResults[inactiveRootContext.rootPath] = try storedResult(
      root: inactiveRootContext,
      query: query,
      records: []
    )
    harness.searchResults[rootContext.rootPath] = try storedResult(
      root: rootContext,
      query: query,
      records: [cachedRecord]
    )
    let store = harness.store()
    let context = actionContext(localCWD: rootContext.rootPath)
    let panelState = FileTreePanelState(rootContext: rootContext)

    await store.reconcileAndRequestIndex(
      context: context,
      fileTreePanelState: panelState,
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await harness.drain()
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.results.map(\.record.basename),
      ["Cached.swift"]
    )

    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: inactiveRootContext.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: inactiveRootContext),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForSearchStartCount(2)
    await harness.drain()

    harness.throwingSnapshotRoots = [rootContext.rootPath]
    await store.reconcileSelectedTab(
      context: context,
      fileTreePanelState: panelState,
      liveTabIDs: ["tab-1"]
    )
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.status,
      .unavailable(.storageUnavailable)
    )
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.results.map(\.record.basename),
      ["Cached.swift"]
    )

    harness.throwingSnapshotRoots = []
    harness.storedSnapshots[rootContext.rootPath] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [freshRecord]
    )
    harness.searchResults[rootContext.rootPath] = try storedResult(
      root: rootContext,
      query: query,
      records: [freshRecord]
    )

    store.retryFailedActiveRoot(
      rootContext: rootContext,
      context: context,
      fileTreePanelState: panelState,
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForSearchStartCount(3)
    await harness.drain()

    let searchStartCount = await harness.searchStartRootPaths().count
    XCTAssertEqual(searchStartCount, 3)
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.results.map(\.record.basename),
      ["Fresh.swift"]
    )
    XCTAssertFalse(store.hasActivePresentationWork(for: "tab-1"))
  }

  func testStorageFailureRetryRetainsAcceptedEmptyResultsAndDeduplicatesReconciliation()
    async throws
  {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    let inactiveRootContext = try fileTreeRootContext(
      rootPath: "/workspace/other", generation: FileTreeContextGeneration(2))
    let query = FileSearchQuery(rawText: "missing")
    harness.storedSnapshots[rootContext.rootPath] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 0))
    )
    harness.searchResults[rootContext.rootPath] = try storedResult(
      root: rootContext,
      query: query,
      records: []
    )
    harness.storedSnapshots[inactiveRootContext.rootPath] = try storedSnapshot(
      root: inactiveRootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 0))
    )
    harness.searchResults[inactiveRootContext.rootPath] = try storedResult(
      root: inactiveRootContext,
      query: query,
      records: []
    )
    let store = harness.store()
    let context = actionContext(localCWD: rootContext.rootPath)
    let panelState = FileTreePanelState(rootContext: rootContext)

    await store.reconcileAndRequestIndex(
      context: context,
      fileTreePanelState: panelState,
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await harness.drain()

    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: inactiveRootContext.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: inactiveRootContext),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForSearchStartCount(2)
    await harness.drain()

    harness.throwingSnapshotRoots = [rootContext.rootPath]
    await store.reconcileSelectedTab(
      context: context,
      fileTreePanelState: panelState,
      liveTabIDs: ["tab-1"]
    )

    let failed = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(failed.status, .unavailable(.storageUnavailable))
    XCTAssertEqual(failed.query, query)
    XCTAssertEqual(failed.results, [])
    XCTAssertTrue(failed.hasAcceptedQueryPresentation)

    harness.throwingSnapshotRoots = []
    await harness.suspendSnapshotLoad(rootPath: rootContext.rootPath)
    let loadCountBeforeRetry = await harness.snapshotLoadStartCount(
      rootPath: rootContext.rootPath)

    for _ in 0..<2 {
      store.retryFailedActiveRoot(
        rootContext: rootContext,
        context: context,
        fileTreePanelState: panelState,
        liveTabIDs: ["tab-1"]
      )
    }

    await harness.waitForSnapshotLoadStart(rootPath: rootContext.rootPath)
    await harness.drain()
    let loadCountAfterRetry = await harness.snapshotLoadStartCount(rootPath: rootContext.rootPath)
    XCTAssertEqual(loadCountAfterRetry, loadCountBeforeRetry + 1)
    XCTAssertTrue(store.hasActivePresentationWork(for: "tab-1"))

    await harness.releaseSnapshotLoad(rootPath: rootContext.rootPath)
    await harness.waitForSearchStartCount(3)
    await harness.drain()

    let recovered = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(recovered.status, .ready(FileSearchIndexSummary(indexedCount: 0)))
    XCTAssertEqual(recovered.query, query)
    XCTAssertEqual(recovered.results, [])
    XCTAssertTrue(recovered.hasAcceptedQueryPresentation)
    XCTAssertFalse(store.hasActivePresentationWork(for: "tab-1"))
  }

}

private final class LockedCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  var value: Int {
    lock.withLock { count }
  }

  func increment() {
    lock.withLock { count += 1 }
  }

  func reset() {
    lock.withLock { count = 0 }
  }
}

private actor SuspendedFileSearchQueryGate {
  private var started: Set<String> = []
  private var startWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
  private var releaseWaiters: [String: CheckedContinuation<Void, Never>] = [:]

  func query(
    records: [FileSearchRecord],
    root: FileSearchRootIdentity,
    query: FileSearchQuery,
    limit: Int
  ) async throws -> FileSearchQueryResult {
    started.insert(query.rawText)
    startWaiters.removeValue(forKey: query.rawText)?.forEach { $0.resume() }
    await withCheckedContinuation { continuation in
      releaseWaiters[query.rawText] = continuation
    }
    return try await FileSearchQueryService().query(
      records: records, root: root, query: query, limit: limit)
  }

  func waitUntilStarted(_ rawQuery: String) async {
    guard !started.contains(rawQuery) else {
      return
    }
    await withCheckedContinuation { continuation in
      startWaiters[rawQuery, default: []].append(continuation)
    }
  }

  func release(_ rawQuery: String) {
    releaseWaiters.removeValue(forKey: rawQuery)?.resume()
  }
}
