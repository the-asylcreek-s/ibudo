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

    await store.reconcileSelectedTab(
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

    await store.reconcileSelectedTab(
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

    await store.reconcileSelectedTab(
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
    await store.reconcileSelectedTab(
      context: context,
      fileTreePanelState: panelState,
      liveTabIDs: ["tab-1"]
    )

    await harness.suspendSearch(rootPath: rootContext.rootPath)
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await store.reconcileSelectedTab(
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
    await store.reconcileSelectedTab(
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
    await store.reconcileSelectedTab(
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
    XCTAssertEqual(settledAfterReuse?.root, rebuildingRoot)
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
      await store.reconcileSelectedTab(
        context: context,
        fileTreePanelState: panelState,
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: rootContext.rootPath)
    let second = Task { @MainActor in
      await store.reconcileSelectedTab(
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

    await store.reconcileSelectedTab(
      context: activeContext,
      fileTreePanelState: activePanelState,
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await store.reconcileSelectedTab(
      context: actionContext(localCWD: inactiveRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: inactiveRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForSearchStartCount(2)

    harness.throwingSnapshotRoots = [activeRoot.rootPath]
    await store.reconcileSelectedTab(
      context: activeContext,
      fileTreePanelState: activePanelState,
      liveTabIDs: ["tab-1"]
    )
    harness.throwingSnapshotRoots = []
    await harness.suspendSnapshotLoad(rootPath: activeRoot.rootPath)

    let first = Task { @MainActor in
      await store.reconcileSelectedTab(
        context: activeContext,
        fileTreePanelState: activePanelState,
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: activeRoot.rootPath)
    await store.reconcileSelectedTab(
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
      await store.reconcileSelectedTab(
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
    await store.reconcileSelectedTab(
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
      await store.reconcileSelectedTab(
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
      await store.reconcileSelectedTab(
        context: actionContext(localCWD: firstRoot.rootPath),
        fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: firstRoot.rootPath)
    await store.reconcileSelectedTab(
      context: actionContext(localCWD: secondRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
    let freshA = Task { @MainActor in
      await store.reconcileSelectedTab(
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
    await store.reconcileSelectedTab(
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

    await store.reconcileSelectedTab(
      context: actionContext(localCWD: failedRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: failedRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.suspendSnapshotLoad(rootPath: staleRoot.rootPath)
    let staleReconcile = Task { @MainActor in
      await store.reconcileSelectedTab(
        context: actionContext(localCWD: staleRoot.rootPath),
        fileTreePanelState: FileTreePanelState(rootContext: staleRoot),
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: staleRoot.rootPath)
    await store.reconcileSelectedTab(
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

    await store.reconcileSelectedTab(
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

    await store.reconcileSelectedTab(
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

    await store.reconcileSelectedTab(
      context: context,
      fileTreePanelState: panelState,
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await harness.drain()

    await store.reconcileSelectedTab(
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

  func testRetargetRestoresCompatibleCachedResultsBeforeStoredSnapshotLoads() async throws {
    let harness = FileSearchRuntimeHarness()
    let firstRoot = try fileTreeRootContext(
      rootPath: "/workspace/one", generation: FileTreeContextGeneration(1))
    let secondRoot = try fileTreeRootContext(
      rootPath: "/workspace/two", generation: FileTreeContextGeneration(2))
    let query = FileSearchQuery(rawText: "needle", includeHidden: true)
    let firstRecord = try searchRecord(
      rootPath: "/workspace/one", path: "/workspace/one/Needle.swift")
    let secondRecord = try searchRecord(
      rootPath: "/workspace/two", path: "/workspace/two/Needle.swift")
    harness.storedSnapshots["/workspace/one"] = try storedSnapshot(
      root: firstRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [firstRecord]
    )
    harness.storedSnapshots["/workspace/two"] = try storedSnapshot(
      root: secondRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [secondRecord]
    )
    harness.searchResults["/workspace/one"] = try storedResult(
      root: firstRoot, query: query, records: [firstRecord])
    harness.searchResults["/workspace/two"] = try storedResult(
      root: secondRoot, query: query, records: [secondRecord])
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(localCWD: firstRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await harness.drain()
    await store.reconcileSelectedTab(
      context: actionContext(localCWD: secondRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForSearchStartCount(2)
    await harness.drain()

    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.results.map(\.record.relativePath),
      ["Needle.swift"]
    )
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.root.rootPath, "/workspace/two")

    await harness.suspendSnapshotLoad(rootPath: "/workspace/one")
    let returnToFirst = Task { @MainActor in
      await store.reconcileSelectedTab(
        context: actionContext(localCWD: firstRoot.rootPath),
        fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: "/workspace/one")

    let restored = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(restored.root.rootPath, "/workspace/one")
    XCTAssertEqual(restored.query, query)
    XCTAssertEqual(restored.results.map(\.record.absolutePath), ["/workspace/one/Needle.swift"])
    XCTAssertEqual(restored.records, [])
    XCTAssertEqual(store.currentRootSearchCandidates(for: "tab-1", matching: "needle")?.records, [])

    await harness.releaseSnapshotLoad(rootPath: "/workspace/one")
    await returnToFirst.value
    await harness.waitForScanCount(1)
    await harness.waitForSearchStartCount(4)
    await harness.drain()

    var searchStartRootPaths = await harness.searchStartRootPaths()
    XCTAssertEqual(
      searchStartRootPaths,
      ["/workspace/one", "/workspace/two", "/workspace/one", "/workspace/one"]
    )

    await store.reconcileSelectedTab(
      context: actionContext(localCWD: firstRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.drain()

    searchStartRootPaths = await harness.searchStartRootPaths()
    let snapshotLoadRootPaths = await harness.snapshotLoadRootPaths()
    let scanRootPaths = await harness.scanRootPaths()
    XCTAssertEqual(
      searchStartRootPaths,
      ["/workspace/one", "/workspace/two", "/workspace/one", "/workspace/one"]
    )
    XCTAssertEqual(snapshotLoadRootPaths, ["/workspace/one", "/workspace/two", "/workspace/one"])
    XCTAssertEqual(scanRootPaths, ["/workspace/one"])
  }

  func testSameRootNewSourcePaneRestoresCacheWithFreshRuntimeIdentity() async throws {
    let harness = FileSearchRuntimeHarness()
    let firstRootContext = try fileTreeRootContext(
      rootPath: "/workspace",
      sourcePaneContentID: "pane-1",
      generation: FileTreeContextGeneration(1)
    )
    let secondRootContext = try fileTreeRootContext(
      rootPath: "/workspace",
      sourcePaneContentID: "pane-2",
      generation: FileTreeContextGeneration(2)
    )
    let firstRoot = try rootIdentity(from: firstRootContext)
    let secondRoot = try rootIdentity(from: secondRootContext)
    let query = FileSearchQuery(rawText: "cached", includeHidden: true)
    let record = try searchRecord(rootPath: "/workspace", path: "/workspace/Cached.swift")
    harness.storedSnapshotsByIdentity[firstRoot] = FileSearchStoredSnapshot(
      root: firstRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [record]
    )
    harness.storedSnapshotsByIdentity[secondRoot] = FileSearchStoredSnapshot(
      root: secondRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [record]
    )
    harness.searchResults["/workspace"] = try storedResult(
      root: firstRootContext, query: query, records: [record])
    harness.rebuildResults["/workspace"] = try indexResult(
      root: secondRootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [record]
    )
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(paneContentID: "pane-1"),
      fileTreePanelState: FileTreePanelState(rootContext: firstRootContext),
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await harness.drain()

    await harness.suspendSnapshotLoad(rootPath: "/workspace")
    let retarget = Task { @MainActor in
      await store.reconcileSelectedTab(
        context: actionContext(paneContentID: "pane-2"),
        fileTreePanelState: FileTreePanelState(rootContext: secondRootContext),
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: "/workspace")

    let restored = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(restored.root, secondRoot)
    XCTAssertFalse(store.model(for: "tab-1")?.accepts(firstRoot) == true)
    XCTAssertEqual(restored.query, query)
    XCTAssertEqual(restored.results.map(\.record.basename), ["Cached.swift"])
    XCTAssertEqual(restored.records, [])
    XCTAssertEqual(store.currentRootSearchCandidates(for: "tab-1", matching: "cached")?.records, [])

    await harness.releaseSnapshotLoad(rootPath: "/workspace")
    await retarget.value
    await harness.waitForScanCount(1)
    await harness.waitForSearchStartCount(3)
    await harness.drain()

    let revalidationRoots = await harness.searchRootIdentities().dropFirst()
    XCTAssertEqual(revalidationRoots.count, 2)
    XCTAssertTrue(revalidationRoots.allSatisfy { $0.sourcePaneContentID == "pane-2" })
    XCTAssertTrue(
      revalidationRoots.allSatisfy { $0.rootGeneration == FileTreeContextGeneration(2) })
  }

  func testRetargetHidesCachedResultsWhenCurrentQueryIdentityChanged() async throws {
    let harness = FileSearchRuntimeHarness()
    let firstRoot = try fileTreeRootContext(rootPath: "/workspace/one")
    let secondRoot = try fileTreeRootContext(rootPath: "/workspace/two")
    let firstQuery = FileSearchQuery(rawText: "first", includeHidden: true)
    let secondQuery = FileSearchQuery(rawText: "second", includeStaticNoise: true)
    let firstRecord = try searchRecord(
      rootPath: firstRoot.rootPath, path: firstRoot.rootPath + "/First.swift")
    harness.storedSnapshots[firstRoot.rootPath] = try storedSnapshot(
      root: firstRoot, status: .ready(FileSearchIndexSummary(indexedCount: 1)))
    harness.storedSnapshots[secondRoot.rootPath] = try storedSnapshot(
      root: secondRoot, status: .ready(FileSearchIndexSummary(indexedCount: 0)))
    harness.searchResults[firstRoot.rootPath] = try storedResult(
      root: firstRoot, query: firstQuery, records: [firstRecord])
    harness.searchResults[secondRoot.rootPath] = try storedResult(
      root: secondRoot, query: secondQuery, records: [])
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(localCWD: firstRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: firstQuery)
    await harness.waitForSearchStartCount(1)
    await harness.drain()
    await store.reconcileSelectedTab(
      context: actionContext(localCWD: secondRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: secondQuery)
    await harness.waitForSearchStartCount(3)
    await harness.drain()

    await harness.suspendSnapshotLoad(rootPath: firstRoot.rootPath)
    let returnToFirst = Task { @MainActor in
      await store.reconcileSelectedTab(
        context: actionContext(localCWD: firstRoot.rootPath),
        fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: firstRoot.rootPath)

    let preparing = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(preparing.root.rootPath, firstRoot.rootPath)
    XCTAssertEqual(preparing.query, secondQuery)
    XCTAssertEqual(preparing.results, [])
    XCTAssertEqual(preparing.records, [])

    await harness.releaseSnapshotLoad(rootPath: firstRoot.rootPath)
    await returnToFirst.value
  }

  func testCachedReadyRootRebuildsOnceAndKeepsRowsThroughFailure() async throws {
    let harness = FileSearchRuntimeHarness(scanDelayNanoseconds: 40_000_000)
    let firstRoot = try fileTreeRootContext(rootPath: "/workspace/one")
    let secondRoot = try fileTreeRootContext(rootPath: "/workspace/two")
    let query = FileSearchQuery(rawText: "cached")
    let cachedRecord = try searchRecord(
      rootPath: firstRoot.rootPath, path: firstRoot.rootPath + "/Cached.swift")
    harness.storedSnapshots[firstRoot.rootPath] = try storedSnapshot(
      root: firstRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [cachedRecord]
    )
    harness.storedSnapshots[secondRoot.rootPath] = try storedSnapshot(
      root: secondRoot, status: .ready(FileSearchIndexSummary(indexedCount: 0)))
    harness.searchResults[firstRoot.rootPath] = try storedResult(
      root: firstRoot, query: query, records: [cachedRecord])
    harness.searchResults[secondRoot.rootPath] = try storedResult(
      root: secondRoot, query: query, records: [])
    harness.rebuildResults[firstRoot.rootPath] = try indexResult(
      root: firstRoot,
      status: .failed(.failedIndexing, FileSearchIndexSummary(indexedCount: 1)),
      records: []
    )
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(localCWD: firstRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await harness.drain()
    await store.reconcileSelectedTab(
      context: actionContext(localCWD: secondRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.drain()
    await store.reconcileSelectedTab(
      context: actionContext(localCWD: firstRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForScanStartCount(1)

    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.results.map(\.record.basename),
      ["Cached.swift"]
    )
    let rebuildingStatus = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1")?.status)
    XCTAssertTrue(
      [.queued, .indexing(FileSearchIndexSummary())].contains(rebuildingStatus))

    await harness.waitForScanCount(1)
    await harness.drain()
    let failed = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    let completedScanRootPaths = await harness.scanRootPaths()
    XCTAssertEqual(failed.results.map(\.record.basename), ["Cached.swift"])
    XCTAssertEqual(
      failed.status,
      .failed(.failedIndexing, FileSearchIndexSummary(indexedCount: 1))
    )
    let scanStartRootPaths = await harness.scanStartRootPaths()
    XCTAssertEqual(scanStartRootPaths, [firstRoot.rootPath])
    XCTAssertEqual(completedScanRootPaths, [firstRoot.rootPath])
  }

  func testCachedReturnQueryFailurePreservesActiveRebuildStatusAndRows() async throws {
    let harness = FileSearchRuntimeHarness()
    let firstRoot = try fileTreeRootContext(rootPath: "/workspace/one")
    let secondRoot = try fileTreeRootContext(rootPath: "/workspace/two")
    let query = FileSearchQuery(rawText: "cached")
    let cachedRecord = try searchRecord(
      rootPath: firstRoot.rootPath, path: firstRoot.rootPath + "/Cached.swift")
    harness.storedSnapshots[firstRoot.rootPath] = try storedSnapshot(
      root: firstRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [cachedRecord]
    )
    harness.storedSnapshots[secondRoot.rootPath] = try storedSnapshot(
      root: secondRoot, status: .ready(FileSearchIndexSummary(indexedCount: 0)))
    harness.searchResults[firstRoot.rootPath] = try storedResult(
      root: firstRoot, query: query, records: [cachedRecord])
    harness.searchResults[secondRoot.rootPath] = try storedResult(
      root: secondRoot, query: query, records: [])
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(localCWD: firstRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await harness.drain()
    await store.reconcileSelectedTab(
      context: actionContext(localCWD: secondRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForSearchStartCount(2)
    await harness.drain()

    harness.throwingSearchRoots.insert(firstRoot.rootPath)
    await harness.suspendSearch(rootPath: firstRoot.rootPath)
    await harness.suspendRebuild(rootPath: firstRoot.rootPath)
    await store.reconcileSelectedTab(
      context: actionContext(localCWD: firstRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForSearchStartCount(3)
    await harness.waitForScanStartCount(1)
    await harness.releaseSearch(rootPath: firstRoot.rootPath)
    await harness.waitForTraceName("file.search.query_failed")

    let rebuilding = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(rebuilding.status, .indexing(FileSearchIndexSummary()))
    XCTAssertEqual(rebuilding.results.map(\.record.basename), ["Cached.swift"])

    harness.throwingSearchRoots.remove(firstRoot.rootPath)
    await harness.releaseRebuild(rootPath: firstRoot.rootPath)
    await harness.waitForScanCount(1)
    await harness.waitForSearchStartCount(4)
    await harness.drain()
  }

  func testQueryFailurePreservesCompatibleRowsButFirstLoadFailureHasNone() async throws {
    let harness = FileSearchRuntimeHarness()
    let root = try fileTreeRootContext(rootPath: "/workspace")
    let query = FileSearchQuery(rawText: "cached")
    let record = try searchRecord(rootPath: root.rootPath, path: root.rootPath + "/Cached.swift")
    harness.storedSnapshots[root.rootPath] = try storedSnapshot(
      root: root, status: .ready(FileSearchIndexSummary(indexedCount: 1)))
    harness.searchResults[root.rootPath] = try storedResult(
      root: root, query: query, records: [record])
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: root),
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await harness.drain()
    harness.throwingSearchRoots.insert(root.rootPath)
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(2)
    await harness.drain()

    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.results.map(\.record.basename),
      ["Cached.swift"]
    )
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.status,
      .failed(.failedQuery, nil))

    let emptyHarness = FileSearchRuntimeHarness()
    emptyHarness.storedSnapshots[root.rootPath] = try storedSnapshot(
      root: root, status: .ready(FileSearchIndexSummary(indexedCount: 0)))
    emptyHarness.throwingSearchRoots.insert(root.rootPath)
    let emptyStore = emptyHarness.store()
    await emptyStore.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: root),
      liveTabIDs: ["tab-1"]
    )
    emptyStore.searchCurrentRoot(tabID: "tab-1", query: query)
    await emptyHarness.waitForSearchStartCount(1)
    await emptyHarness.drain()

    XCTAssertEqual(emptyStore.currentRootSnapshot(for: "tab-1")?.results, [])
    XCTAssertEqual(
      emptyStore.currentRootSnapshot(for: "tab-1")?.status,
      .failed(.failedQuery, nil))
  }

  func testPresentationCacheBoundsResultsEvictsLeastRecentRootAndClearsOnClose() throws {
    let model = FileSearchRuntimeModel(workspaceID: "workspace-1", workspaceTabID: "tab-1")
    let query = FileSearchQuery(rawText: "file", limit: 500)
    var firstRoot: FileSearchRootIdentity?

    for rootIndex in 0..<9 {
      let rootContext = try fileTreeRootContext(rootPath: "/workspace/\(rootIndex)")
      let root = try rootIdentity(from: rootContext)
      if rootIndex == 0 {
        firstRoot = root
      }
      _ = model.retarget(rootIdentity: root)
      let request = try XCTUnwrap(model.beginSearch(root: root, query: query))
      let resultCount = rootIndex == 0 ? 250 : 1
      let results = try (0..<resultCount).map { index in
        FileSearchResult(
          record: try searchRecord(
            rootPath: root.rootPath, path: root.rootPath + "/File-\(index).swift"),
          score: 100
        )
      }
      XCTAssertTrue(
        model.applySearchResult(
          requestIdentity: request,
          query: query,
          status: .ready(FileSearchIndexSummary(indexedCount: resultCount)),
          results: results
        ))
      if rootIndex == 0 {
        XCTAssertEqual(model.results.count, FileSearchPolicy.defaultQueryLimit)
      }
    }

    let evictedRoot = try XCTUnwrap(firstRoot)
    _ = model.retarget(rootIdentity: evictedRoot)
    XCTAssertEqual(model.results, [])

    let retainedRoot = try rootIdentity(from: fileTreeRootContext(rootPath: "/workspace/7"))
    _ = model.retarget(rootIdentity: retainedRoot)
    XCTAssertEqual(model.results.count, 1)
    model.close()
    _ = model.retarget(rootIdentity: retainedRoot)
    XCTAssertEqual(model.results, [])
  }

  func testTabSwitchDropsInactiveIndexRecordsAndRestoresBoundedResultsOnReturn() async throws {
    let harness = FileSearchRuntimeHarness(scanDelayNanoseconds: 40_000_000)
    let firstRoot = try fileTreeRootContext(
      rootPath: "/workspace/one", workspaceTabID: "tab-1", sourcePaneContentID: "pane-1")
    let secondRoot = try fileTreeRootContext(
      rootPath: "/workspace/two", workspaceTabID: "tab-2", sourcePaneContentID: "pane-2")
    let query = FileSearchQuery(rawText: "cached")
    let record = try searchRecord(
      rootPath: firstRoot.rootPath, path: firstRoot.rootPath + "/Cached.swift")
    harness.storedSnapshots[firstRoot.rootPath] = try storedSnapshot(
      root: firstRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [record]
    )
    harness.storedSnapshots[secondRoot.rootPath] = try storedSnapshot(
      root: secondRoot, status: .ready(FileSearchIndexSummary(indexedCount: 0)))
    harness.searchResults[firstRoot.rootPath] = try storedResult(
      root: firstRoot, query: query, records: [record])
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(
        workspaceTabID: "tab-1", paneContentID: "pane-1", localCWD: firstRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1", "tab-2"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await harness.drain()
    await store.reconcileSelectedTab(
      context: actionContext(
        workspaceTabID: "tab-2", paneContentID: "pane-2", localCWD: secondRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1", "tab-2"]
    )

    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.records, [])
    XCTAssertEqual(store.currentRootSearchCandidates(for: "tab-1", matching: "cached")?.records, [])

    await harness.suspendSnapshotLoad(rootPath: firstRoot.rootPath)
    let returnToFirst = Task { @MainActor in
      await store.reconcileSelectedTab(
        context: actionContext(
          workspaceTabID: "tab-1", paneContentID: "pane-1", localCWD: firstRoot.rootPath),
        fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
        liveTabIDs: ["tab-1", "tab-2"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: firstRoot.rootPath)

    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.results.map(\.record.basename),
      ["Cached.swift"]
    )
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.records, [])

    await harness.releaseSnapshotLoad(rootPath: firstRoot.rootPath)
    await returnToFirst.value
    await harness.waitForScanStartCount(1)
    let scanStartRootPaths = await harness.scanStartRootPaths()
    XCTAssertEqual(scanStartRootPaths, [firstRoot.rootPath])
  }

  func testSearchCompletionDoesNotReplaceActiveRebuildStatus() throws {
    let model = FileSearchRuntimeModel(workspaceID: "workspace-1", workspaceTabID: "tab-1")
    let root = try rootIdentity(from: fileTreeRootContext(rootPath: "/workspace"))
    let query = FileSearchQuery(rawText: "cached")
    let record = try searchRecord(rootPath: root.rootPath, path: root.rootPath + "/Cached.swift")
    _ = model.retarget(rootIdentity: root)
    let request = try XCTUnwrap(model.beginSearch(root: root, query: query))
    model.markQueued(root: root)
    model.markIndexing(root: root)

    XCTAssertTrue(
      model.applySearchResult(
        requestIdentity: request,
        query: query,
        status: .ready(FileSearchIndexSummary(indexedCount: 1)),
        results: [FileSearchResult(record: record, score: 100)]
      ))
    XCTAssertEqual(model.status, .indexing(FileSearchIndexSummary()))
    XCTAssertEqual(model.results.map(\.record.basename), ["Cached.swift"])
  }

  func testReadyIndexSearchIsPendingUntilCurrentResultArrives() throws {
    let model = FileSearchRuntimeModel(workspaceID: "workspace-1", workspaceTabID: "tab-1")
    let root = try rootIdentity(from: fileTreeRootContext(rootPath: "/workspace"))
    let query = FileSearchQuery(rawText: "missing")
    _ = model.retarget(rootIdentity: root)
    model.publishStored(
      root: root,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: []
    )

    _ = try XCTUnwrap(model.beginSearch(root: root, query: query))

    XCTAssertTrue(model.isSearching)
    XCTAssertTrue(model.snapshot?.isSearching == true)
    XCTAssertFalse(model.hasAcceptedQueryPresentation)
  }

  func testCompletedEmptySearchClearsPendingState() throws {
    let model = FileSearchRuntimeModel(workspaceID: "workspace-1", workspaceTabID: "tab-1")
    let root = try rootIdentity(from: fileTreeRootContext(rootPath: "/workspace"))
    let query = FileSearchQuery(rawText: "missing")
    _ = model.retarget(rootIdentity: root)
    let request = try XCTUnwrap(model.beginSearch(root: root, query: query))

    XCTAssertTrue(
      model.applySearchResult(
        requestIdentity: request,
        query: query,
        status: .ready(FileSearchIndexSummary(indexedCount: 0)),
        results: []
      ))

    XCTAssertFalse(model.isSearching)
    XCTAssertTrue(model.hasAcceptedQueryPresentation)
    XCTAssertEqual(model.results, [])
  }

  func testSearchFailureClearsPendingState() throws {
    let model = FileSearchRuntimeModel(workspaceID: "workspace-1", workspaceTabID: "tab-1")
    let root = try rootIdentity(from: fileTreeRootContext(rootPath: "/workspace"))
    let query = FileSearchQuery(rawText: "missing")
    _ = model.retarget(rootIdentity: root)
    let request = try XCTUnwrap(model.beginSearch(root: root, query: query))

    XCTAssertTrue(model.applySearchFailure(requestIdentity: request, query: query))

    XCTAssertFalse(model.isSearching)
    XCTAssertEqual(model.status, .failed(.failedQuery, nil))
  }

  func testSearchCancellationAndSupersessionTrackOnlyCurrentQuery() throws {
    let model = FileSearchRuntimeModel(workspaceID: "workspace-1", workspaceTabID: "tab-1")
    let root = try rootIdentity(from: fileTreeRootContext(rootPath: "/workspace"))
    let firstQuery = FileSearchQuery(rawText: "first")
    let secondQuery = FileSearchQuery(rawText: "second")
    _ = model.retarget(rootIdentity: root)
    let firstRequest = try XCTUnwrap(model.beginSearch(root: root, query: firstQuery))
    _ = try XCTUnwrap(model.beginSearch(root: root, query: secondQuery))

    XCTAssertFalse(
      model.applySearchResult(
        requestIdentity: firstRequest,
        query: firstQuery,
        status: .ready(FileSearchIndexSummary()),
        results: []
      ))
    XCTAssertTrue(model.isSearching)

    XCTAssertNil(model.beginSearch(root: root, query: FileSearchQuery(rawText: "")))
    XCTAssertFalse(model.isSearching)
  }

  func testSameQueryRerunClearsAcceptedGenerationAndRejectsItsLateCompletion() throws {
    let model = FileSearchRuntimeModel(workspaceID: "workspace-1", workspaceTabID: "tab-1")
    let root = try rootIdentity(from: fileTreeRootContext(rootPath: "/workspace"))
    let query = FileSearchQuery(rawText: "same")
    let oldRecord = try searchRecord(
      rootPath: root.rootPath, path: root.rootPath + "/Old.swift")
    let currentRecord = try searchRecord(
      rootPath: root.rootPath, path: root.rootPath + "/Current.swift")
    _ = model.retarget(rootIdentity: root)
    let oldRequest = try XCTUnwrap(model.beginSearch(root: root, query: query))
    XCTAssertTrue(
      model.applySearchResult(
        requestIdentity: oldRequest,
        query: query,
        status: .ready(FileSearchIndexSummary(indexedCount: 1)),
        results: [FileSearchResult(record: oldRecord, score: 100)]
      ))

    let currentRequest = try XCTUnwrap(model.beginSearch(root: root, query: query))

    XCTAssertTrue(model.isSearching)
    XCTAssertFalse(model.hasAcceptedQueryPresentation)
    XCTAssertEqual(model.results.map(\.record.basename), ["Old.swift"])
    XCTAssertFalse(
      model.applySearchResult(
        requestIdentity: oldRequest,
        query: query,
        status: .ready(FileSearchIndexSummary(indexedCount: 1)),
        results: [FileSearchResult(record: oldRecord, score: 100)]
      ))
    XCTAssertTrue(model.isSearching)
    XCTAssertTrue(
      model.applySearchResult(
        requestIdentity: currentRequest,
        query: query,
        status: .ready(FileSearchIndexSummary(indexedCount: 1)),
        results: [FileSearchResult(record: currentRecord, score: 100)]
      ))
    XCTAssertFalse(model.isSearching)
    XCTAssertTrue(model.hasAcceptedQueryPresentation)
    XCTAssertEqual(model.results.map(\.record.basename), ["Current.swift"])
  }

  func testRootRetargetClearsPendingSearchState() throws {
    let model = FileSearchRuntimeModel(workspaceID: "workspace-1", workspaceTabID: "tab-1")
    let firstRoot = try rootIdentity(from: fileTreeRootContext(rootPath: "/workspace/one"))
    let secondRoot = try rootIdentity(from: fileTreeRootContext(rootPath: "/workspace/two"))
    _ = model.retarget(rootIdentity: firstRoot)
    _ = try XCTUnwrap(
      model.beginSearch(root: firstRoot, query: FileSearchQuery(rawText: "missing")))

    _ = model.retarget(rootIdentity: secondRoot)

    XCTAssertFalse(model.isSearching)
    XCTAssertEqual(model.snapshot?.root, secondRoot)
  }

  func testResetUnavailableAndCloseClearPendingSearchState() throws {
    let root = try rootIdentity(from: fileTreeRootContext(rootPath: "/workspace"))
    let query = FileSearchQuery(rawText: "missing")

    let resetModel = FileSearchRuntimeModel(workspaceID: "workspace-1", workspaceTabID: "tab-1")
    _ = resetModel.retarget(rootIdentity: root)
    _ = try XCTUnwrap(resetModel.beginSearch(root: root, query: query))
    XCTAssertTrue(resetModel.clearIndex(root: root))
    XCTAssertFalse(resetModel.isSearching)

    let unavailableModel = FileSearchRuntimeModel(
      workspaceID: "workspace-1", workspaceTabID: "tab-1")
    _ = unavailableModel.retarget(rootIdentity: root)
    _ = try XCTUnwrap(unavailableModel.beginSearch(root: root, query: query))
    unavailableModel.markUnavailable(
      .noSelectedRoot, workspaceID: "workspace-1", workspaceTabID: "tab-1")
    XCTAssertFalse(unavailableModel.isSearching)

    let closedModel = FileSearchRuntimeModel(workspaceID: "workspace-1", workspaceTabID: "tab-1")
    _ = closedModel.retarget(rootIdentity: root)
    _ = try XCTUnwrap(closedModel.beginSearch(root: root, query: query))
    closedModel.close()
    XCTAssertFalse(closedModel.isSearching)
  }

  func testSearchFailureDoesNotReplaceActiveRebuildStatus() throws {
    let model = FileSearchRuntimeModel(workspaceID: "workspace-1", workspaceTabID: "tab-1")
    let root = try rootIdentity(from: fileTreeRootContext(rootPath: "/workspace"))
    let query = FileSearchQuery(rawText: "cached")
    let record = try searchRecord(rootPath: root.rootPath, path: root.rootPath + "/Cached.swift")
    _ = model.retarget(rootIdentity: root)
    let successfulRequest = try XCTUnwrap(model.beginSearch(root: root, query: query))
    XCTAssertTrue(
      model.applySearchResult(
        requestIdentity: successfulRequest,
        query: query,
        status: .ready(FileSearchIndexSummary(indexedCount: 1)),
        results: [FileSearchResult(record: record, score: 100)]
      ))
    let failingRequest = try XCTUnwrap(model.beginSearch(root: root, query: query))
    model.markQueued(root: root)
    model.markIndexing(root: root)

    XCTAssertTrue(model.applySearchFailure(requestIdentity: failingRequest, query: query))
    XCTAssertEqual(model.status, .indexing(FileSearchIndexSummary()))
    XCTAssertEqual(model.results.map(\.record.basename), ["Cached.swift"])
  }

  func testMissingSelectionContextDeactivatesPreviousModel() async throws {
    let harness = FileSearchRuntimeHarness()
    let root = try fileTreeRootContext(rootPath: "/workspace")
    let record = try searchRecord(rootPath: root.rootPath, path: root.rootPath + "/Cached.swift")
    harness.storedSnapshots[root.rootPath] = try storedSnapshot(
      root: root,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [record]
    )
    let store = harness.store()
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: root),
      liveTabIDs: ["tab-1"]
    )

    await store.reconcileSelectedTab(
      context: ActionContextSnapshot(),
      fileTreePanelState: nil,
      liveTabIDs: ["tab-1"]
    )

    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.records, [])
    XCTAssertEqual(store.currentRootSearchCandidates(for: "tab-1", matching: "cached")?.records, [])
  }

  func testNonLiveSelectedTabDeactivatesPreviousModel() async throws {
    let harness = FileSearchRuntimeHarness()
    let root = try fileTreeRootContext(rootPath: "/workspace")
    let record = try searchRecord(rootPath: root.rootPath, path: root.rootPath + "/Cached.swift")
    harness.storedSnapshots[root.rootPath] = try storedSnapshot(
      root: root,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [record]
    )
    let store = harness.store()
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: root),
      liveTabIDs: ["tab-1"]
    )

    await store.reconcileSelectedTab(
      context: actionContext(
        workspaceTabID: "tab-2", paneContentID: "pane-2", localCWD: "/workspace/two"),
      fileTreePanelState: nil,
      liveTabIDs: ["tab-1"]
    )

    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.records, [])
    XCTAssertEqual(store.currentRootSearchCandidates(for: "tab-1", matching: "cached")?.records, [])
  }

  func testSelectedLocalRootEnqueuesScanAndPublishesResult() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(root: rootContext, status: .idle)
    harness.rebuildResults["/workspace"] = try indexResult(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace", path: "/workspace/README.md")]
    )
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForScanCount(1)
    await harness.drain()

    let scanRootPaths = await harness.scanRootPaths()
    XCTAssertEqual(scanRootPaths, ["/workspace"])
    let snapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(snapshot.root.rootPath, "/workspace")
    XCTAssertEqual(snapshot.records.map(\.relativePath), ["README.md"])
    XCTAssertEqual(snapshot.status, .ready(FileSearchIndexSummary(indexedCount: 1)))
  }

  func testSameRootReconcileDoesNotRestartActiveQueuedRebuild() async throws {
    let harness = FileSearchRuntimeHarness(scanDelayNanoseconds: 80_000_000)
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(root: rootContext, status: .idle)
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForScanStartCount(1)
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    await harness.drain()
    await harness.drain()

    let scanStartRootPaths = await harness.scanStartRootPaths()
    let writtenStatuses = await harness.writtenStatuses(for: "/workspace")
    XCTAssertEqual(scanStartRootPaths, ["/workspace"])
    XCTAssertEqual(writtenStatuses, [.queued, .ready(FileSearchIndexSummary(indexedCount: 1))])
  }

  func testConcurrentSameRootReconcilesLoadOneStoredSnapshot() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace", path: "/workspace/README.md")]
    )
    let store = harness.store()
    await harness.suspendSnapshotLoad(rootPath: rootContext.rootPath)

    let first = Task { @MainActor in
      await store.reconcileSelectedTab(
        context: actionContext(),
        fileTreePanelState: FileTreePanelState(rootContext: rootContext),
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: rootContext.rootPath)
    let reconciliations = (0..<15).map { _ in
      Task { @MainActor in
        await store.reconcileSelectedTab(
          context: actionContext(),
          fileTreePanelState: FileTreePanelState(rootContext: rootContext),
          liveTabIDs: ["tab-1"]
        )
      }
    }
    await harness.drain()
    let loadCountWhileSuspended = await harness.snapshotLoadStartCount(
      rootPath: rootContext.rootPath)
    XCTAssertEqual(loadCountWhileSuspended, 1)
    await harness.releaseSnapshotLoad(rootPath: rootContext.rootPath)
    await first.value
    for reconciliation in reconciliations {
      await reconciliation.value
    }

    let snapshotLoadRootPaths = await harness.snapshotLoadRootPaths()
    XCTAssertEqual(snapshotLoadRootPaths, ["/workspace"])
  }

  func testRepeatedSameRootReconcilesReusePublishedSnapshot() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace", path: "/workspace/README.md")]
    )
    let store = harness.store()

    for _ in 0..<3 {
      await store.reconcileSelectedTab(
        context: actionContext(),
        fileTreePanelState: FileTreePanelState(rootContext: rootContext),
        liveTabIDs: ["tab-1"]
      )
    }

    let snapshotLoadRootPaths = await harness.snapshotLoadRootPaths()
    XCTAssertEqual(snapshotLoadRootPaths, ["/workspace"])
  }

  func testReconciliationTracesLoadedCoalescedAndReusedDispositions() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace", path: "/workspace/README.md")]
    )
    let store = harness.store()
    await harness.suspendSnapshotLoad(rootPath: rootContext.rootPath)

    let first = Task { @MainActor in
      await store.reconcileSelectedTab(
        context: actionContext(),
        fileTreePanelState: FileTreePanelState(rootContext: rootContext),
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: rootContext.rootPath)
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    await harness.releaseSnapshotLoad(rootPath: rootContext.rootPath)
    await first.value
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )

    let traces = await harness.traceRecords(named: "file.search.snapshot.reconcile")
    let dispositions = traces.compactMap { record in
      (record["attributes"] as? [String: Any])?["reconciliation.disposition"] as? String
    }
    XCTAssertEqual(dispositions.sorted(), ["coalesced", "loaded", "reused"])
    let loaded = try XCTUnwrap(
      traces.first { record in
        (record["attributes"] as? [String: Any])?["reconciliation.disposition"] as? String
          == "loaded"
      })
    let attributes = try XCTUnwrap(loaded["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["record_count"] as? Double, 1)
  }

  func testResetAllowsSameRootReconcileToReloadSnapshot() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace", path: "/workspace/README.md")]
    )
    let store = harness.store()
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )

    _ = store.resetCurrentRoot(
      actionID: "diagnostics.reset_file_search_index",
      target: FileSearchDiagnosticActionTarget(
        actionID: "diagnostics.reset_file_search_index",
        rootPath: "/workspace"
      ),
      context: actionContext()
    )
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )

    let snapshotLoadRootPaths = await harness.snapshotLoadRootPaths()
    XCTAssertEqual(snapshotLoadRootPaths, ["/workspace", "/workspace"])
  }

  func testStartupReconcileStartsPersistedQueuedRebuildWithoutCurrentTask() async throws {
    let harness = FileSearchRuntimeHarness(scanDelayNanoseconds: 40_000_000)
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    let root = try rootIdentity(from: rootContext)
    harness.storedSnapshotsByIdentity[root] = FileSearchStoredSnapshot(
      root: root,
      status: .queued,
      records: []
    )
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForScanStartCount(1)
    await harness.drain()

    let scanStartRootPaths = await harness.scanStartRootPaths()
    XCTAssertEqual(scanStartRootPaths, ["/workspace"])
  }

  func testReadyOrLimitedEmptyIndexSettlesWithoutRebuild() async throws {
    for status in [
      FileSearchIndexStatus.ready(FileSearchIndexSummary(indexedCount: 0)),
      FileSearchIndexStatus.limited(FileSearchIndexSummary(indexedCount: 0)),
    ] {
      let harness = FileSearchRuntimeHarness()
      let rootContext = try fileTreeRootContext(rootPath: "/workspace")
      harness.storedSnapshots["/workspace"] = try storedSnapshot(
        root: rootContext,
        status: status,
        records: []
      )
      let store = harness.store()

      await store.reconcileSelectedTab(
        context: actionContext(),
        fileTreePanelState: FileTreePanelState(rootContext: rootContext),
        liveTabIDs: ["tab-1"]
      )
      await harness.drain()

      let snapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
      let scanStartRootPaths = await harness.scanStartRootPaths()
      XCTAssertEqual(snapshot.status, status)
      XCTAssertEqual(snapshot.records, [])
      XCTAssertEqual(scanStartRootPaths, [])
    }
  }

  func testRemoteOrMissingRootMarksUnavailableWithoutScan() async throws {
    let harness = FileSearchRuntimeHarness()
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(remote: true),
      fileTreePanelState: nil,
      liveTabIDs: ["tab-1"]
    )
    await harness.drain()

    let scanRootPaths = await harness.scanRootPaths()
    XCTAssertEqual(scanRootPaths, [])
    XCTAssertEqual(store.model(for: "tab-1")?.status, .unavailable(.remoteUnavailable))
  }

  func testRootRetargetDiscardsLateScanAndSearchResults() async throws {
    let harness = FileSearchRuntimeHarness(
      scanDelayNanoseconds: 40_000_000, searchDelayNanoseconds: 40_000_000)
    let firstRoot = try fileTreeRootContext(
      rootPath: "/workspace/one", generation: FileTreeContextGeneration(1))
    let secondRoot = try fileTreeRootContext(
      rootPath: "/workspace/two", generation: FileTreeContextGeneration(2))
    harness.storedSnapshots["/workspace/one"] = try storedSnapshot(root: firstRoot, status: .idle)
    harness.storedSnapshots["/workspace/two"] = try storedSnapshot(root: secondRoot, status: .idle)
    harness.rebuildResults["/workspace/one"] = try indexResult(
      root: firstRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace/one", path: "/workspace/one/old.swift")]
    )
    harness.rebuildResults["/workspace/two"] = try indexResult(
      root: secondRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace/two", path: "/workspace/two/new.swift")]
    )
    harness.searchResults["/workspace/one"] = try storedResult(
      root: firstRoot,
      query: FileSearchQuery(rawText: "old"),
      records: [searchRecord(rootPath: "/workspace/one", path: "/workspace/one/old.swift")]
    )
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForScanCount(1)
    store.searchCurrentRoot(tabID: "tab-1", query: FileSearchQuery(rawText: "old"))
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForScanCount(2)
    await harness.drain()

    let snapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(snapshot.root.rootPath, "/workspace/two")
    XCTAssertEqual(snapshot.records.map(\.relativePath), ["new.swift"])
    XCTAssertEqual(snapshot.results, [])
  }

  func testSlowPreviousRootSnapshotLoadCannotOverwriteCurrentRoot() async throws {
    let harness = FileSearchRuntimeHarness()
    let firstRoot = try fileTreeRootContext(
      rootPath: "/workspace/one", generation: FileTreeContextGeneration(1))
    let secondRoot = try fileTreeRootContext(
      rootPath: "/workspace/two", generation: FileTreeContextGeneration(2))
    let secondSearchRoot = try FileSearchRootIdentity(
      workspaceID: secondRoot.workspaceID,
      workspaceTabID: secondRoot.workspaceTabID,
      rootPath: secondRoot.rootPath,
      sourcePaneContentID: secondRoot.sourcePaneContentID,
      rootGeneration: secondRoot.contextGeneration,
      indexGeneration: FileSearchIndexGeneration(1),
      contentRevision: FileSearchContentRevision(1)
    )
    await harness.suspendSnapshotLoad(rootPath: "/workspace/one")
    harness.storedSnapshots["/workspace/one"] = try storedSnapshot(
      root: firstRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace/one", path: "/workspace/one/old.swift")]
    )
    harness.storedSnapshotsByIdentity[secondSearchRoot] = FileSearchStoredSnapshot(
      root: secondSearchRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [try searchRecord(rootPath: "/workspace/two", path: "/workspace/two/current.swift")]
    )
    let store = harness.store()

    let firstReconcile = Task { @MainActor in
      await store.reconcileSelectedTab(
        context: actionContext(),
        fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: "/workspace/one")
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.releaseSnapshotLoad(rootPath: "/workspace/one")
    await firstReconcile.value
    await harness.drain()

    let snapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(snapshot.root, secondSearchRoot)
    XCTAssertEqual(snapshot.records.map(\.relativePath), ["current.swift"])
  }

  func testRemovedTabsCloseRuntimeModelsAndCancelWork() async throws {
    let harness = FileSearchRuntimeHarness(scanDelayNanoseconds: 40_000_000)
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(root: rootContext, status: .idle)
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForScanCount(1)
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: []
    )

    XCTAssertNil(store.model(for: "tab-1"))
  }

  func testSelectedTabSwitchCancelsLiveHiddenTabScanAndSearchWork() async throws {
    let harness = FileSearchRuntimeHarness(
      scanDelayNanoseconds: 40_000_000, searchDelayNanoseconds: 40_000_000)
    let firstRoot = try fileTreeRootContext(
      rootPath: "/workspace/one", workspaceTabID: "tab-1", sourcePaneContentID: "pane-1")
    let secondRoot = try fileTreeRootContext(
      rootPath: "/workspace/two", workspaceTabID: "tab-2", sourcePaneContentID: "pane-2")
    harness.storedSnapshots["/workspace/one"] = try storedSnapshot(root: firstRoot, status: .idle)
    harness.storedSnapshots["/workspace/two"] = try storedSnapshot(root: secondRoot, status: .idle)
    harness.rebuildResults["/workspace/one"] = try indexResult(
      root: firstRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace/one", path: "/workspace/one/old.swift")]
    )
    harness.rebuildResults["/workspace/two"] = try indexResult(
      root: secondRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace/two", path: "/workspace/two/new.swift")]
    )
    harness.searchResults["/workspace/one"] = try storedResult(
      root: firstRoot,
      query: FileSearchQuery(rawText: "old"),
      records: [searchRecord(rootPath: "/workspace/one", path: "/workspace/one/old.swift")]
    )
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(
        workspaceTabID: "tab-1", paneContentID: "pane-1", localCWD: "/workspace/one"),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1", "tab-2"]
    )
    await harness.waitForScanStartCount(1)
    store.searchCurrentRoot(tabID: "tab-1", query: FileSearchQuery(rawText: "old"))
    await harness.waitForSearchStartCount(1)

    await store.reconcileSelectedTab(
      context: actionContext(
        workspaceTabID: "tab-2", paneContentID: "pane-2", localCWD: "/workspace/two"),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1", "tab-2"]
    )
    await harness.waitForScanStartCount(2)
    await harness.drain()

    let oldSnapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(oldSnapshot.root.rootPath, "/workspace/one")
    XCTAssertEqual(oldSnapshot.records, [])
    XCTAssertEqual(oldSnapshot.results, [])
    let selectedSnapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-2"))
    XCTAssertEqual(selectedSnapshot.root.rootPath, "/workspace/two")
    XCTAssertEqual(selectedSnapshot.records.map(\.relativePath), ["new.swift"])
  }

  func testQueuedWriteCancellationDoesNotPublishHiddenTabFailure() async throws {
    let harness = FileSearchRuntimeHarness(statusWriteDelayNanoseconds: 40_000_000)
    let firstRoot = try fileTreeRootContext(
      rootPath: "/workspace/one", workspaceTabID: "tab-1", sourcePaneContentID: "pane-1")
    let secondRoot = try fileTreeRootContext(
      rootPath: "/workspace/two", workspaceTabID: "tab-2", sourcePaneContentID: "pane-2")
    harness.storedSnapshots["/workspace/one"] = try storedSnapshot(root: firstRoot, status: .idle)
    harness.storedSnapshots["/workspace/two"] = try storedSnapshot(
      root: secondRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace/two", path: "/workspace/two/current.swift")]
    )
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(
        workspaceTabID: "tab-1", paneContentID: "pane-1", localCWD: "/workspace/one"),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1", "tab-2"]
    )
    await harness.waitForStatusWriteStartCount(1)
    await store.reconcileSelectedTab(
      context: actionContext(
        workspaceTabID: "tab-2", paneContentID: "pane-2", localCWD: "/workspace/two"),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1", "tab-2"]
    )
    await harness.drain()

    XCTAssertNotEqual(
      store.currentRootSnapshot(for: "tab-1")?.status, .failed(.failedIndexing, nil))
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-2")?.root.rootPath, "/workspace/two")
  }

  func testSameTabRetargetToReadySnapshotCancelsOldScanBeforeStorageWrites() async throws {
    let harness = FileSearchRuntimeHarness(scanDelayNanoseconds: 40_000_000)
    let firstRoot = try fileTreeRootContext(
      rootPath: "/workspace/one", generation: FileTreeContextGeneration(1))
    let secondRoot = try fileTreeRootContext(
      rootPath: "/workspace/two", generation: FileTreeContextGeneration(2))
    let readyRecord = try searchRecord(
      rootPath: "/workspace/two", path: "/workspace/two/current.swift")
    harness.storedSnapshots["/workspace/one"] = try storedSnapshot(root: firstRoot, status: .idle)
    harness.storedSnapshots["/workspace/two"] = try storedSnapshot(
      root: secondRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [readyRecord]
    )
    harness.rebuildResults["/workspace/one"] = try indexResult(
      root: firstRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace/one", path: "/workspace/one/stale.swift")]
    )
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(localCWD: "/workspace/one"),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForScanStartCount(1)
    await store.reconcileSelectedTab(
      context: actionContext(localCWD: "/workspace/two"),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.drain()

    let snapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(snapshot.root.rootPath, "/workspace/two")
    XCTAssertEqual(snapshot.records.map(\.relativePath), ["current.swift"])
    let replacedRootPaths = await harness.replacedRootPaths()
    let firstRootStatusWrites = await harness.writtenStatuses(for: "/workspace/one")
    XCTAssertFalse(replacedRootPaths.contains("/workspace/one"))
    XCTAssertEqual(firstRootStatusWrites, [.queued])
  }

  func testCanceledScanDuringQueuedWriteDoesNotInvokeScanner() async throws {
    let harness = FileSearchRuntimeHarness(statusWriteDelayNanoseconds: 40_000_000)
    let firstRoot = try fileTreeRootContext(
      rootPath: "/workspace/one", generation: FileTreeContextGeneration(1))
    let secondRoot = try fileTreeRootContext(
      rootPath: "/workspace/two", generation: FileTreeContextGeneration(2))
    harness.storedSnapshots["/workspace/one"] = try storedSnapshot(root: firstRoot, status: .idle)
    harness.storedSnapshots["/workspace/two"] = try storedSnapshot(
      root: secondRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace/two", path: "/workspace/two/current.swift")]
    )
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(localCWD: "/workspace/one"),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForStatusWriteStartCount(1)
    await store.reconcileSelectedTab(
      context: actionContext(localCWD: "/workspace/two"),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.drain()

    let scanStartRootPaths = await harness.scanStartRootPaths()
    XCTAssertEqual(scanStartRootPaths, [])
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.root.rootPath, "/workspace/two")
  }

  func testCanceledQueryFailureDoesNotPublishHiddenTabFailure() async throws {
    let harness = FileSearchRuntimeHarness(searchDelayNanoseconds: 40_000_000)
    let firstRoot = try fileTreeRootContext(
      rootPath: "/workspace/one", workspaceTabID: "tab-1", sourcePaneContentID: "pane-1")
    let secondRoot = try fileTreeRootContext(
      rootPath: "/workspace/two", workspaceTabID: "tab-2", sourcePaneContentID: "pane-2")
    harness.throwingSearchRoots.insert("/workspace/one")
    harness.storedSnapshots["/workspace/one"] = try storedSnapshot(
      root: firstRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace/one", path: "/workspace/one/old.swift")]
    )
    harness.storedSnapshots["/workspace/two"] = try storedSnapshot(
      root: secondRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace/two", path: "/workspace/two/current.swift")]
    )
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(
        workspaceTabID: "tab-1", paneContentID: "pane-1", localCWD: "/workspace/one"),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1", "tab-2"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: FileSearchQuery(rawText: "old"))
    await harness.waitForSearchStartCount(1)
    await store.reconcileSelectedTab(
      context: actionContext(
        workspaceTabID: "tab-2", paneContentID: "pane-2", localCWD: "/workspace/two"),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1", "tab-2"]
    )
    await harness.drain()

    XCTAssertNotEqual(store.currentRootSnapshot(for: "tab-1")?.status, .failed(.failedQuery, nil))
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-2")?.root.rootPath, "/workspace/two")
  }

  func testRetargetAfterRecordReplaceSkipsFinalStaleStatusWrite() async throws {
    let harness = FileSearchRuntimeHarness()
    harness.suspendReplaceAfterWrite = true
    let firstRoot = try fileTreeRootContext(
      rootPath: "/workspace/one", generation: FileTreeContextGeneration(1))
    let secondRoot = try fileTreeRootContext(
      rootPath: "/workspace/two", generation: FileTreeContextGeneration(2))
    harness.storedSnapshots["/workspace/one"] = try storedSnapshot(root: firstRoot, status: .idle)
    harness.storedSnapshots["/workspace/two"] = try storedSnapshot(
      root: secondRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace/two", path: "/workspace/two/current.swift")]
    )
    harness.rebuildResults["/workspace/one"] = try indexResult(
      root: firstRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace/one", path: "/workspace/one/stale.swift")]
    )
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(localCWD: "/workspace/one"),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    do {
      try await harness.waitForReplacePostWriteStart()
    } catch {
      harness.releaseReplaceAfterWrite()
      throw error
    }
    let replacedRootPathsBeforeRetarget = await harness.replacedRootPaths()
    XCTAssertEqual(replacedRootPathsBeforeRetarget, ["/workspace/one"])
    let releaseTask = Task.detached {
      defer { harness.releaseReplaceAfterWrite() }
      try await harness.waitForRootInvalidationStart()
      harness.releaseReplaceAfterWrite()
      try await harness.waitForReplaceCompletion()
    }
    await store.reconcileSelectedTab(
      context: actionContext(localCWD: "/workspace/two"),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
    try await releaseTask.value
    try await harness.waitForStaleResultDiscard()

    let firstRootStatusWrites = await harness.writtenStatuses(for: "/workspace/one")
    XCTAssertEqual(firstRootStatusWrites, [.queued])
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.root.rootPath, "/workspace/two")
  }

  func testRetargetDuringFinalStatusWriteDoesNotPersistStaleReadyStatus() async throws {
    let harness = FileSearchRuntimeHarness()
    let firstRoot = try fileTreeRootContext(
      rootPath: "/workspace/one", generation: FileTreeContextGeneration(1))
    let secondRoot = try fileTreeRootContext(
      rootPath: "/workspace/two", generation: FileTreeContextGeneration(2))
    harness.storedSnapshots["/workspace/one"] = try storedSnapshot(root: firstRoot, status: .idle)
    harness.storedSnapshots["/workspace/two"] = try storedSnapshot(
      root: secondRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace/two", path: "/workspace/two/current.swift")]
    )
    harness.rebuildResults["/workspace/one"] = try indexResult(
      root: firstRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace/one", path: "/workspace/one/stale.swift")]
    )
    harness.suspendStatusWrite(
      rootPath: "/workspace/one",
      status: .ready(FileSearchIndexSummary(indexedCount: 1))
    )
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(localCWD: "/workspace/one"),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    try await harness.waitForSuspendedStatusWriteStart()
    await store.reconcileSelectedTab(
      context: actionContext(localCWD: "/workspace/two"),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
    harness.releaseSuspendedStatusWrite()
    try await harness.waitForSuspendedStatusWriteCompletion()
    try await harness.waitForStaleResultDiscard()

    let firstRootStatusWrites = await harness.writtenStatuses(for: "/workspace/one")
    XCTAssertEqual(firstRootStatusWrites, [.queued])
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.root.rootPath, "/workspace/two")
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

    await firstStore.reconcileSelectedTab(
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
    await freshStore.reconcileSelectedTab(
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
    await store.reconcileSelectedTab(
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
    await store.reconcileSelectedTab(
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
    await store.reconcileSelectedTab(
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

    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForScanCount(1)
    await harness.drain()

    let snapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(snapshot.records.map(\.relativePath), ["README.md"])
    XCTAssertEqual(
      snapshot.status, .failed(.failedIndexing, FileSearchIndexSummary(indexedCount: 1)))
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

    await store.reconcileSelectedTab(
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

    await store.reconcileSelectedTab(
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

  func testRootSearchCandidateRecordsUsePrecomputedBoundedFileCache() throws {
    let model = FileSearchRuntimeModel(workspaceID: "workspace-1", workspaceTabID: "tab-1")
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    let root = try rootIdentity(from: rootContext)
    _ = model.retarget(rootIdentity: root)
    let records =
      (try (0..<300).flatMap { index in
        [
          try FileSearchRecord(
            rootPath: "/workspace",
            absolutePath: "/workspace/Dir-\(index)",
            kind: .directory
          ),
          try FileSearchRecord(
            rootPath: "/workspace",
            absolutePath: "/workspace/Package-\(index).app",
            kind: .package
          ),
        ]
      })
      + (try (0..<205).map { index in
        try FileSearchRecord(
          rootPath: "/workspace",
          absolutePath: "/workspace/File-\(index).swift",
          kind: .file
        )
      })
    model.publishStored(
      root: root,
      status: .ready(FileSearchIndexSummary(indexedCount: records.count)),
      records: records
    )

    XCTAssertEqual(model.rootSearchCandidateRecordCache.count, 205)
    XCTAssertFalse(model.rootSearchCandidateRecordCache.contains { $0.kind != .file })
    XCTAssertTrue(model.rootSearchCandidateRecordCache.contains { $0.basename == "File-200.swift" })

    let candidates = model.rootSearchCandidateRecords()

    XCTAssertEqual(candidates.count, FileSearchPolicy.defaultQueryLimit)
    XCTAssertEqual(candidates.first?.basename, "File-0.swift")
    XCTAssertEqual(candidates.last?.basename, "File-199.swift")
    XCTAssertFalse(candidates.contains { $0.kind != .file })
    XCTAssertFalse(candidates.contains { $0.basename == "File-200.swift" })

    let firstTen = model.rootSearchCandidateRecords(limit: 10).map(\.basename)
    XCTAssertEqual(firstTen, (0..<10).map { "File-\($0).swift" })

    let oversizedCandidates = model.rootSearchCandidateRecords(
      limit: FileSearchPolicy.defaultQueryLimit + 50)
    XCTAssertEqual(oversizedCandidates.count, 205)
    XCTAssertTrue(oversizedCandidates.contains { $0.basename == "File-200.swift" })
  }

  func testRootSearchCandidateRecordsRankExactMatchesBeyondDefaultPrefix() throws {
    let model = FileSearchRuntimeModel(workspaceID: "workspace-1", workspaceTabID: "tab-1")
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    let root = try rootIdentity(from: rootContext)
    _ = model.retarget(rootIdentity: root)
    let records =
      try (0..<FileSearchPolicy.defaultQueryLimit).map { index in
        try FileSearchRecord(
          rootPath: "/workspace",
          absolutePath: "/workspace/File-\(index).swift",
          kind: .file
        )
      }
      + [
        try FileSearchRecord(
          rootPath: "/workspace",
          absolutePath: "/workspace/Sources/NeedleFile.swift",
          kind: .file
        )
      ]
    model.publishStored(
      root: root,
      status: .ready(FileSearchIndexSummary(indexedCount: records.count)),
      records: records
    )

    let candidates = model.rootSearchCandidateRecords(matching: "NeedleFile")

    XCTAssertEqual(candidates.first?.basename, "NeedleFile.swift")
    XCTAssertTrue(candidates.contains { $0.basename == "NeedleFile.swift" })
  }

  func testUserResetClearsOnlyCurrentRootAndRecordsActivity() async throws {
    let harness = FileSearchRuntimeHarness()
    let currentRoot = try fileTreeRootContext(rootPath: "/workspace")
    let otherRoot = try fileTreeRootContext(
      rootPath: "/other",
      workspaceTabID: "tab-2",
      sourcePaneContentID: "pane-2"
    )
    let currentIdentity = try rootIdentity(from: currentRoot)
    let otherIdentity = try rootIdentity(from: otherRoot)
    harness.storedSnapshotsByIdentity[currentIdentity] = FileSearchStoredSnapshot(
      root: currentIdentity,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [try searchRecord(rootPath: "/workspace", path: "/workspace/current.swift")]
    )
    harness.storedSnapshotsByIdentity[otherIdentity] = FileSearchStoredSnapshot(
      root: otherIdentity,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [try searchRecord(rootPath: "/other", path: "/other/other.swift")]
    )
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: currentRoot),
      liveTabIDs: ["tab-1", "tab-2"]
    )
    let result = store.resetCurrentRoot(
      actionID: "diagnostics.reset_file_search_index",
      target: FileSearchDiagnosticActionTarget(
        actionID: "diagnostics.reset_file_search_index",
        rootPath: "/workspace"
      ),
      context: actionContext()
    )

    XCTAssertEqual(result, .succeeded)
    let clearedRootPaths = await harness.clearedRootPaths()
    let currentStoredSnapshot = await harness.snapshot(for: currentIdentity)
    let otherStoredSnapshot = await harness.snapshot(for: otherIdentity)
    XCTAssertEqual(clearedRootPaths, ["/workspace"])
    XCTAssertNil(currentStoredSnapshot)
    XCTAssertNotNil(otherStoredSnapshot)
    let snapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(snapshot.status, .idle)
    XCTAssertEqual(snapshot.records, [])
    XCTAssertEqual(snapshot.results, [])
    let resetActivityEventTypes = await harness.activityEventTypes()
    XCTAssertEqual(
      resetActivityEventTypes,
      [
        "file_search.reset.started",
        "file_search.reset.succeeded",
      ])
    let resetActivityMetadata = await harness.activityMetadata()
    XCTAssertTrue(resetActivityMetadata.allSatisfy { $0["scope"] == .string("file_search") })
    XCTAssertTrue(resetActivityMetadata.allSatisfy { $0["index_scope"] == .string("file_index") })
  }

  func testResetCancelsInFlightRebuildBeforeClearingStorage() async throws {
    let harness = FileSearchRuntimeHarness(replaceDelayNanoseconds: 80_000_000)
    harness.delayReplaceBeforeWrite = true
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(root: rootContext, status: .idle)
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForReplaceStartCount(1)
    let result = store.resetCurrentRoot(
      actionID: "diagnostics.reset_file_search_index",
      target: FileSearchDiagnosticActionTarget(
        actionID: "diagnostics.reset_file_search_index",
        rootPath: "/workspace"
      ),
      context: actionContext()
    )
    await harness.drain()

    XCTAssertEqual(result, .succeeded)
    let snapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(snapshot.records, [])
    let recordCount = await harness.recordCount(forRootPath: "/workspace")
    XCTAssertEqual(recordCount, 0)
  }

  func testResetSharesStorageGateWithRebuildPastGuardBeforeStorageWrite() async throws {
    let harness = FileSearchRuntimeHarness()
    harness.suspendReplaceAfterCancellationCheck = true
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(root: rootContext, status: .idle)
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    do {
      try await harness.waitForReplacePostCancellationCheckStart()
    } catch {
      harness.releaseReplaceAfterCancellationCheck()
      throw error
    }
    let releaseTask = Task.detached {
      defer { harness.releaseReplaceAfterCancellationCheck() }
      try await harness.waitForResetStart()
      harness.releaseReplaceAfterCancellationCheck()
      try await harness.waitForReplaceCompletion()
    }
    let result = store.resetCurrentRoot(
      actionID: "diagnostics.reset_file_search_index",
      target: FileSearchDiagnosticActionTarget(
        actionID: "diagnostics.reset_file_search_index",
        rootPath: "/workspace"
      ),
      context: actionContext()
    )
    try await releaseTask.value

    XCTAssertEqual(result, .succeeded)
    let replacedRootPaths = await harness.replacedRootPaths()
    XCTAssertEqual(replacedRootPaths, ["/workspace"])
    let recordCount = await harness.recordCount(forRootPath: "/workspace")
    XCTAssertEqual(recordCount, 0)
    let snapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(snapshot.records, [])
  }

  func testTabSwitchInvalidatesRebuildBeforeStorageGateWrite() async throws {
    let harness = FileSearchRuntimeHarness()
    harness.suspendReplaceBeforeGate = true
    let firstRoot = try fileTreeRootContext(
      rootPath: "/workspace/one",
      workspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1"
    )
    let secondRoot = try fileTreeRootContext(
      rootPath: "/workspace/two",
      workspaceTabID: "tab-2",
      sourcePaneContentID: "pane-2"
    )
    harness.storedSnapshots["/workspace/one"] = try storedSnapshot(root: firstRoot, status: .idle)
    harness.storedSnapshots["/workspace/two"] = try storedSnapshot(
      root: secondRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace/two", path: "/workspace/two/current.swift")]
    )
    harness.rebuildResults["/workspace/one"] = try indexResult(
      root: firstRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace/one", path: "/workspace/one/stale.swift")]
    )
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(
        workspaceTabID: "tab-1", paneContentID: "pane-1", localCWD: "/workspace/one"),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1", "tab-2"]
    )
    await harness.waitForReplacePreGateStartCount(1)
    await store.reconcileSelectedTab(
      context: actionContext(
        workspaceTabID: "tab-2", paneContentID: "pane-2", localCWD: "/workspace/two"),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1", "tab-2"]
    )
    harness.releaseReplaceAfterCancellationCheck()
    await harness.drain()

    let replacedRootPaths = await harness.replacedRootPaths()
    XCTAssertFalse(replacedRootPaths.contains("/workspace/one"))
    let firstRootRecordCount = await harness.recordCount(forRootPath: "/workspace/one")
    XCTAssertEqual(firstRootRecordCount, 0)
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-2")?.root.rootPath, "/workspace/two")
  }

  func testUserRebuildCanceledByResetRecordsTerminalFailureActivity() async throws {
    let harness = FileSearchRuntimeHarness(scanDelayNanoseconds: 80_000_000)
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace", path: "/workspace/current.swift")]
    )
    let store = harness.store()
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )

    _ = store.rebuildCurrentRoot(
      actionID: "diagnostics.rebuild_indexes",
      target: FileSearchDiagnosticActionTarget(
        actionID: "diagnostics.rebuild_indexes",
        rootPath: "/workspace"
      ),
      context: actionContext()
    )
    await harness.waitForScanStartCount(1)
    _ = store.resetCurrentRoot(
      actionID: "diagnostics.reset_file_search_index",
      target: FileSearchDiagnosticActionTarget(
        actionID: "diagnostics.reset_file_search_index",
        rootPath: "/workspace"
      ),
      context: actionContext()
    )
    await harness.drain()

    let eventTypes = await harness.activityEventTypes()
    XCTAssertTrue(eventTypes.contains("file_search.rebuild.started"))
    XCTAssertTrue(eventTypes.contains("file_search.rebuild.failed"))
    XCTAssertFalse(eventTypes.contains("file_search.rebuild.succeeded"))
    let metadata = await harness.activityMetadata()
    XCTAssertTrue(metadata.allSatisfy { $0["scope"] == .string("file_search") })
    XCTAssertTrue(metadata.allSatisfy { $0["index_scope"] == .string("file_index") })
  }

  func testDirectTreeListingAndPreviewOpenStillDispatchAfterReset() async throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-file-search-runtime-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    let fileURL = tempRoot.appendingPathComponent("current.swift")
    try "print(\"ok\")".write(to: fileURL, atomically: true, encoding: .utf8)
    defer {
      try? FileManager.default.removeItem(at: tempRoot)
    }
    let rootPath = tempRoot.path
    let filePath = fileURL.path
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: rootPath)
    harness.storedSnapshots[rootPath] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: rootPath, path: filePath)]
    )
    let searchStore = harness.store()
    let treeStore = FileTreeRuntimeStore(
      loader: { request in
        LocalFileTreeListResult(
          identity: request.identity,
          state: .loaded(
            FileTreeDirectoryListing(
              entries: [
                try! FileTreeEntry(
                  rootPath: rootPath,
                  absolutePath: filePath,
                  kind: .file
                )
              ],
              isLimited: false,
              totalEntryCount: 1
            ),
            request.identity!
          ),
          diagnostics: LocalFileTreeDiagnostics(
            request: request,
            returnedRowCount: 1,
            totalEntryCount: 1,
            rowLimit: 1,
            isLimited: false,
            resultState: .loaded,
            executedOnMainThread: false
          )
        )
      },
      traceRecorder: nil
    )

    let context = actionContext(localCWD: rootPath)
    await treeStore.reconcileSelectedTab(context: context, liveTabIDs: ["tab-1"])
    await searchStore.reconcileSelectedTab(
      context: context,
      fileTreePanelState: treeStore.model(for: "tab-1")?.state,
      liveTabIDs: ["tab-1"]
    )
    _ = searchStore.resetCurrentRoot(
      actionID: "diagnostics.reset_file_search_index",
      target: FileSearchDiagnosticActionTarget(
        actionID: "diagnostics.reset_file_search_index",
        rootPath: rootPath
      ),
      context: context
    )

    let refreshResult = treeStore.refresh(
      FileTreeActionTarget(actionID: "file_tree.refresh"),
      context: context
    )
    let previewResult = treeStore.openPreview(
      FileTreeActionTarget(actionID: "file_tree.open_preview", path: filePath),
      context: context
    ) { location, _ in
      location.path == filePath
        ? .succeeded
        : .failed(
          ActionDispatchFailure(
            message: "Wrong preview location.",
            diagnostic: ActionDispatchDiagnostic(
              actionID: "file_tree.open_preview",
              domain: .fileTree,
              severity: .error,
              recovery: .needsUserAction,
              message: "Wrong preview location.",
              diagnosticCode: "wrong_preview_location"
            )
          ))
    }

    XCTAssertEqual(refreshResult, .succeeded)
    XCTAssertEqual(previewResult, .succeeded)
  }

  func testUserRebuildRecordsActivityButWatcherRebuildDoesNot() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace", path: "/workspace/current.swift")]
    )
    let store = harness.store()
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )

    let result = store.rebuildCurrentRoot(
      actionID: "diagnostics.rebuild_indexes",
      target: FileSearchDiagnosticActionTarget(
        actionID: "diagnostics.rebuild_indexes",
        rootPath: "/workspace"
      ),
      context: actionContext()
    )
    await harness.waitForScanCount(1)
    await harness.drain()

    XCTAssertEqual(result, .succeeded)
    let userActivityEventTypes = await harness.activityEventTypes()
    XCTAssertEqual(
      userActivityEventTypes,
      [
        "file_search.rebuild.started",
        "file_search.rebuild.succeeded",
      ])

    store.markActiveRootStaleAndRebuild(
      scope: try .treeRoot(
        workspaceID: "workspace-1",
        workspaceTabID: "tab-1",
        rootPath: "/workspace",
        sourcePaneContentID: "pane-1"
      ),
      reason: "changed"
    )
    await harness.waitForScanCount(2)
    await harness.drain()

    let watcherActivityEventTypes = await harness.activityEventTypes()
    XCTAssertEqual(
      watcherActivityEventTypes,
      [
        "file_search.rebuild.started",
        "file_search.rebuild.succeeded",
      ])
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

private actor FileSearchRuntimeSuspensionGate {
  private var suspendedRootPaths: Set<String> = []
  private var startedRootPaths: Set<String> = []
  private var startWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
  private var releaseWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

  func suspend(rootPath: String) {
    suspendedRootPaths.insert(rootPath)
    startedRootPaths.remove(rootPath)
  }

  func enter(rootPath: String) async {
    guard suspendedRootPaths.contains(rootPath) else {
      return
    }
    startedRootPaths.insert(rootPath)
    startWaiters.removeValue(forKey: rootPath)?.forEach { $0.resume() }
    await withCheckedContinuation { continuation in
      releaseWaiters[rootPath, default: []].append(continuation)
    }
  }

  func waitForStart(rootPath: String) async {
    guard !startedRootPaths.contains(rootPath) else {
      return
    }
    await withCheckedContinuation { continuation in
      startWaiters[rootPath, default: []].append(continuation)
    }
  }

  func release(rootPath: String) {
    suspendedRootPaths.remove(rootPath)
    startedRootPaths.remove(rootPath)
    releaseWaiters.removeValue(forKey: rootPath)?.forEach { $0.resume() }
  }
}

private final class FileSearchAsyncTestGate: @unchecked Sendable {
  private let started = FileSearchAsyncTestSignal()
  private let released = FileSearchAsyncTestSignal()
  private let completed = FileSearchAsyncTestSignal()

  func enter() async throws {
    started.signal()
    defer { completed.signal() }
    try await released.wait()
  }

  func waitUntilStarted() async throws {
    try await started.wait()
  }

  func release() {
    released.signal()
  }

  func waitUntilCompleted() async throws {
    try await completed.wait()
  }
}

private final class FileSearchAsyncTestSignal: @unchecked Sendable {
  private let lock = NSLock()
  private var pendingSignals = 0
  private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]

  func signal() {
    let waiter = lock.withLock { () -> CheckedContinuation<Void, Error>? in
      guard let entry = waiters.first else {
        pendingSignals += 1
        return nil
      }
      waiters[entry.key] = nil
      return entry.value
    }
    waiter?.resume()
  }

  func wait() async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask {
        try await self.waitForSignal()
      }
      group.addTask {
        try await Task.sleep(for: .seconds(10))
        throw FileSearchAsyncTestSignalError.timedOut
      }
      defer { group.cancelAll() }
      try await group.next()
    }
  }

  private func waitForSignal() async throws {
    let waiterID = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let resumesImmediately = lock.withLock {
          if Task.isCancelled {
            return true
          }
          if pendingSignals > 0 {
            pendingSignals -= 1
            return true
          }
          waiters[waiterID] = continuation
          return false
        }
        if resumesImmediately {
          if Task.isCancelled {
            continuation.resume(throwing: CancellationError())
          } else {
            continuation.resume()
          }
        }
      }
    } onCancel: {
      let waiter = self.lock.withLock { self.waiters.removeValue(forKey: waiterID) }
      waiter?.resume(throwing: CancellationError())
    }
  }
}

private enum FileSearchAsyncTestSignalError: Error {
  case timedOut
}

private final class FileSearchRuntimeHarness: @unchecked Sendable {
  var storedSnapshots: [String: FileSearchStoredSnapshot] = [:]
  var storedSnapshotsByIdentity: [FileSearchRootIdentity: FileSearchStoredSnapshot] = [:]
  var rebuildResults: [String: LocalFileSearchIndexResult] = [:]
  var searchResults: [String: FileSearchStoredResult] = [:]
  var throwingSnapshotRoots: Set<String> = []
  var throwingSearchRoots: Set<String> = []
  var throwingClearRoots: Set<String> = []
  var delayReplaceBeforeWrite = false
  var suspendReplaceAfterCancellationCheck = false
  var suspendReplaceAfterWrite = false
  var suspendReplaceBeforeGate = false
  private let scanDelayNanoseconds: UInt64
  private let searchDelayNanoseconds: UInt64
  private let statusWriteDelayNanoseconds: UInt64
  private let replaceDelayNanoseconds: UInt64
  private let staleMarkDelayNanoseconds: UInt64
  private let lock = NSLock()
  private let snapshotLoadGate = FileSearchRuntimeSuspensionGate()
  private let searchGate = FileSearchRuntimeSuspensionGate()
  private let rebuildGate = FileSearchRuntimeSuspensionGate()
  private let suspendedStatusWriteGate = FileSearchAsyncTestGate()
  private let replacePostCancellationCheckSignal = FileSearchAsyncTestSignal()
  private let replacePostWriteSignal = FileSearchAsyncTestSignal()
  private let replaceCompletionSignal = FileSearchAsyncTestSignal()
  private let rootInvalidationStartSignal = FileSearchAsyncTestSignal()
  private let resetStartSignal = FileSearchAsyncTestSignal()
  private let staleResultDiscardSignal = FileSearchAsyncTestSignal()
  private let replaceCondition = NSCondition()
  private var suspendedStatusWrite: (rootPath: String, status: FileSearchIndexStatus)?
  private var statusWriteStarts: [String] = []
  private var snapshotLoadStarts: [String] = []
  private var replaceStarts: [String] = []
  private var replacePreGateStarts: [String] = []
  private var releaseSuspendedReplace = false
  private var scanStarts: [String] = []
  private var searchStarts: [String] = []
  private var searchRoots: [FileSearchRootIdentity] = []
  private var scans: [String] = []
  private var replacedRoots: [String] = []
  private var replacedRecords: [FileSearchRootIdentity: [FileSearchRecord]] = [:]
  private var statusWrites: [(String, FileSearchIndexStatus)] = []
  private var staleRoots: [String] = []
  private var clearedRoots: [String] = []
  private var activityDrafts: [ActivityEventDraft] = []
  private var traceLines: [String] = []

  init(
    scanDelayNanoseconds: UInt64 = 0,
    searchDelayNanoseconds: UInt64 = 0,
    statusWriteDelayNanoseconds: UInt64 = 0,
    replaceDelayNanoseconds: UInt64 = 0,
    staleMarkDelayNanoseconds: UInt64 = 0
  ) {
    self.scanDelayNanoseconds = scanDelayNanoseconds
    self.searchDelayNanoseconds = searchDelayNanoseconds
    self.statusWriteDelayNanoseconds = statusWriteDelayNanoseconds
    self.replaceDelayNanoseconds = replaceDelayNanoseconds
    self.staleMarkDelayNanoseconds = staleMarkDelayNanoseconds
  }

  @MainActor
  func store(
    searchRecords: FileSearchRuntimeCachedSearcher? = nil
  ) -> FileSearchRuntimeStore {
    FileSearchRuntimeStore(
      loadSnapshot: { [self] rootContext, _ in
        lock.withLock {
          snapshotLoadStarts.append(rootContext.rootPath)
        }
        await snapshotLoadGate.enter(rootPath: rootContext.rootPath)
        if throwingSnapshotRoots.contains(rootContext.rootPath) {
          throw FileSearchRuntimeHarnessError.snapshotFailed
        }
        let matching = lock.withLock {
          storedSnapshotsByIdentity.values
            .filter { snapshot in
              snapshot.root.workspaceID == rootContext.workspaceID
                && snapshot.root.workspaceTabID == rootContext.workspaceTabID
                && snapshot.root.rootPath == rootContext.rootPath
                && snapshot.root.sourcePaneContentID == rootContext.sourcePaneContentID
                && snapshot.root.rootGeneration == rootContext.contextGeneration
            }
            .sorted { lhs, rhs in
              if lhs.root.indexGeneration != rhs.root.indexGeneration {
                return lhs.root.indexGeneration > rhs.root.indexGeneration
              }
              return lhs.root.contentRevision > rhs.root.contentRevision
            }
            .first
        }
        if let matching {
          return matching
        }
        let root = try rootIdentity(from: rootContext)
        return storedSnapshots[root.rootPath]
          ?? FileSearchStoredSnapshot(root: root, status: .idle, records: [])
      },
      writeStatus: { [self] root, status in
        lock.withLock {
          statusWrites.append((root.rootPath, status))
          storedSnapshotsByIdentity[root] = FileSearchStoredSnapshot(
            root: root,
            status: status,
            records: replacedRecords[root] ?? storedSnapshotsByIdentity[root]?.records ?? []
          )
        }
      },
      replaceRecords: { [self] root, records in
        lock.withLock {
          replaceStarts.append(root.rootPath)
        }
        if delayReplaceBeforeWrite, replaceDelayNanoseconds > 0 {
          Thread.sleep(forTimeInterval: TimeInterval(replaceDelayNanoseconds) / 1_000_000_000)
        }
        try Task.checkCancellation()
        if suspendReplaceAfterCancellationCheck {
          replacePostCancellationCheckSignal.signal()
          replaceCondition.lock()
          while !releaseSuspendedReplace {
            replaceCondition.wait()
          }
          replaceCondition.unlock()
        }
        lock.withLock {
          replacedRoots.append(root.rootPath)
          replacedRecords[root] = records
          storedSnapshotsByIdentity[root] = FileSearchStoredSnapshot(
            root: root,
            status: storedSnapshotsByIdentity[root]?.status
              ?? .ready(FileSearchIndexSummary(indexedCount: records.count)),
            records: records
          )
        }
        if suspendReplaceAfterWrite {
          replacePostWriteSignal.signal()
          replaceCondition.lock()
          while !releaseSuspendedReplace {
            replaceCondition.wait()
          }
          replaceCondition.unlock()
        }
        if !delayReplaceBeforeWrite, replaceDelayNanoseconds > 0 {
          Thread.sleep(forTimeInterval: TimeInterval(replaceDelayNanoseconds) / 1_000_000_000)
        }
        replaceCompletionSignal.signal()
      },
      statusWriteWillEnterGate: { [self] root, status in
        lock.withLock {
          statusWriteStarts.append(root.rootPath)
        }
        let shouldSuspend = lock.withLock {
          suspendedStatusWrite?.rootPath == root.rootPath
            && suspendedStatusWrite?.status == status
        }
        if shouldSuspend {
          try await suspendedStatusWriteGate.enter()
        }
        if statusWriteDelayNanoseconds > 0 {
          try await Task.sleep(nanoseconds: statusWriteDelayNanoseconds)
        }
      },
      recordReplaceWillEnterGate: { [self] root, _ in
        lock.withLock {
          replacePreGateStarts.append(root.rootPath)
        }
        if suspendReplaceBeforeGate {
          for _ in 0..<100 {
            if lock.withLock({ releaseSuspendedReplace }) {
              break
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
          }
        }
      },
      rootInvalidationWillEnterGate: { [self] _ in
        rootInvalidationStartSignal.signal()
      },
      clearRoot: { [self] root in
        if throwingClearRoots.contains(root.rootPath) {
          throw FileSearchRuntimeHarnessError.clearFailed
        }
        lock.withLock {
          clearedRoots.append(root.rootPath)
          storedSnapshotsByIdentity = storedSnapshotsByIdentity.filter {
            !$0.key.matchesScope(of: root)
          }
          storedSnapshots[root.rootPath] = nil
        }
      },
      markStoredStale: { [self] root, _ in
        if staleMarkDelayNanoseconds > 0 {
          do {
            try await Task.sleep(nanoseconds: staleMarkDelayNanoseconds)
          } catch {
            return
          }
        }
        lock.withLock {
          staleRoots.append(root.rootPath)
        }
      },
      rebuildIndex: { [self] request in
        let rootPath = request.rootPath
        lock.withLock {
          scanStarts.append(rootPath)
        }
        await rebuildGate.enter(rootPath: rootPath)
        if scanDelayNanoseconds > 0 {
          try? await Task.sleep(nanoseconds: scanDelayNanoseconds)
        }
        lock.withLock {
          scans.append(rootPath)
        }
        if let result = rebuildResults[rootPath] {
          return result
        }
        let record = try! FileSearchRecord(
          rootPath: rootPath,
          absolutePath: rootPath + "/rebuilt.swift",
          kind: .file,
          generation: request.rootIdentity!.indexGeneration
        )
        return LocalFileSearchIndexResult(
          rootIdentity: request.rootIdentity,
          records: [record],
          status: .ready(FileSearchIndexSummary(indexedCount: 1)),
          summary: FileSearchIndexSummary(indexedCount: 1),
          diagnostics: FileSearchDiagnostics(
            rootIdentity: request.rootIdentity!,
            status: .ready(FileSearchIndexSummary(indexedCount: 1)),
            summary: FileSearchIndexSummary(indexedCount: 1),
            resultState: .ready,
            executedOnMainThread: false
          )
        )
      },
      searchRecords: searchRecords ?? { [self] records, root, query, limit in
        lock.withLock {
          searchStarts.append(root.rootPath)
          searchRoots.append(root)
        }
        await searchGate.enter(rootPath: root.rootPath)
        if searchDelayNanoseconds > 0 {
          try? await Task.sleep(nanoseconds: searchDelayNanoseconds)
        }
        if throwingSearchRoots.contains(root.rootPath) {
          throw FileSearchRuntimeHarnessError.queryFailed
        }
        if let result = searchResults[root.rootPath] {
          return FileSearchQueryResult(
            root: root,
            query: result.query,
            results: result.results
          )
        }
        return try await FileSearchQueryService().query(
          records: records, root: root, query: query, limit: limit)
      },
      recordActivity: { [self] draft in
        lock.withLock {
          activityDrafts.append(draft)
        }
      },
      traceRecorder: RuntimeTraceRecorder(lineSink: { [self] line in
        lock.withLock {
          traceLines.append(line)
        }
        if line.contains("\"name\":\"file.search.reset_started\"") {
          resetStartSignal.signal()
        }
        if line.contains("\"name\":\"file.search.result_stale_discarded\"") {
          staleResultDiscardSignal.signal()
        }
      })
    )
  }

  func suspendStatusWrite(rootPath: String, status: FileSearchIndexStatus) {
    lock.withLock {
      suspendedStatusWrite = (rootPath, status)
    }
  }

  func waitForSuspendedStatusWriteStart() async throws {
    try await suspendedStatusWriteGate.waitUntilStarted()
  }

  func releaseSuspendedStatusWrite() {
    suspendedStatusWriteGate.release()
  }

  func waitForSuspendedStatusWriteCompletion() async throws {
    try await suspendedStatusWriteGate.waitUntilCompleted()
  }

  func waitForReplacePostCancellationCheckStart() async throws {
    try await replacePostCancellationCheckSignal.wait()
  }

  func waitForReplacePostWriteStart() async throws {
    try await replacePostWriteSignal.wait()
  }

  func waitForReplaceCompletion() async throws {
    try await replaceCompletionSignal.wait()
  }

  func waitForRootInvalidationStart() async throws {
    try await rootInvalidationStartSignal.wait()
  }

  func waitForResetStart() async throws {
    try await resetStartSignal.wait()
  }

  func waitForStaleResultDiscard() async throws {
    try await staleResultDiscardSignal.wait()
  }

  func suspendSnapshotLoad(rootPath: String) async {
    await snapshotLoadGate.suspend(rootPath: rootPath)
  }

  func waitForSnapshotLoadStart(rootPath: String) async {
    await snapshotLoadGate.waitForStart(rootPath: rootPath)
  }

  func waitForSnapshotLoadStartCount(_ count: Int, rootPath: String) async {
    for _ in 0..<100 {
      if await snapshotLoadStartCount(rootPath: rootPath) >= count {
        return
      }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
  }

  func releaseSnapshotLoad(rootPath: String) async {
    await snapshotLoadGate.release(rootPath: rootPath)
  }

  func snapshotLoadStartCount(rootPath: String) async -> Int {
    lock.withLock { snapshotLoadStarts.count(where: { $0 == rootPath }) }
  }

  func suspendSearch(rootPath: String) async {
    await searchGate.suspend(rootPath: rootPath)
  }

  func releaseSearch(rootPath: String) async {
    await searchGate.release(rootPath: rootPath)
  }

  func suspendRebuild(rootPath: String) async {
    await rebuildGate.suspend(rootPath: rootPath)
  }

  func releaseRebuild(rootPath: String) async {
    await rebuildGate.release(rootPath: rootPath)
  }

  func waitForStatusWriteStartCount(_ count: Int) async {
    for _ in 0..<100 {
      if await statusWriteStartRootPaths().count >= count {
        return
      }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
  }

  func waitForScanStartCount(_ count: Int) async {
    for _ in 0..<100 {
      if await scanStartRootPaths().count >= count {
        return
      }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
  }

  func waitForReplaceStartCount(_ count: Int) async {
    for _ in 0..<100 {
      if await replaceStartRootPaths().count >= count {
        return
      }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
  }

  func waitForReplacePreGateStartCount(_ count: Int) async {
    for _ in 0..<100 {
      if await replacePreGateRootPaths().count >= count {
        return
      }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
  }

  func releaseReplaceAfterCancellationCheck() {
    replaceCondition.lock()
    releaseSuspendedReplace = true
    replaceCondition.broadcast()
    replaceCondition.unlock()
  }

  func releaseReplaceAfterWrite() {
    releaseReplaceAfterCancellationCheck()
  }

  func waitForSearchStartCount(_ count: Int) async {
    for _ in 0..<100 {
      if await searchStartRootPaths().count >= count {
        return
      }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
  }

  func waitForTraceName(_ name: String) async {
    for _ in 0..<100 {
      if await traceNames().contains(name) {
        return
      }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
  }

  func waitForScanCount(_ count: Int) async {
    for _ in 0..<100 {
      if await scanRootPaths().count >= count {
        return
      }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
  }

  func drain() async {
    try? await Task.sleep(nanoseconds: 80_000_000)
  }

  func scanRootPaths() async -> [String] {
    lock.withLock { scans }
  }

  func snapshotLoadRootPaths() async -> [String] {
    lock.withLock { snapshotLoadStarts }
  }

  func statusWriteStartRootPaths() async -> [String] {
    lock.withLock { statusWriteStarts }
  }

  func scanStartRootPaths() async -> [String] {
    lock.withLock { scanStarts }
  }

  func replaceStartRootPaths() async -> [String] {
    lock.withLock { replaceStarts }
  }

  func replacePreGateRootPaths() async -> [String] {
    lock.withLock { replacePreGateStarts }
  }

  func searchStartRootPaths() async -> [String] {
    lock.withLock { searchStarts }
  }

  func searchRootIdentities() async -> [FileSearchRootIdentity] {
    lock.withLock { searchRoots }
  }

  func staleRootPaths() async -> [String] {
    lock.withLock { staleRoots }
  }

  func clearedRootPaths() async -> [String] {
    lock.withLock { clearedRoots }
  }

  func activityEventTypes() async -> [String] {
    lock.withLock { activityDrafts.map(\.eventType) }
  }

  func activityMetadata() async -> [[String: ActivityMetadataValue]] {
    lock.withLock { activityDrafts.map(\.metadata) }
  }

  func activityDraftsSnapshot() async -> [ActivityEventDraft] {
    lock.withLock { activityDrafts }
  }

  func snapshot(for root: FileSearchRootIdentity) async -> FileSearchStoredSnapshot? {
    lock.withLock { storedSnapshotsByIdentity[root] }
  }

  func recordCount(forRootPath rootPath: String) async -> Int {
    lock.withLock {
      storedSnapshotsByIdentity.values
        .filter { $0.root.rootPath == rootPath }
        .reduce(0) { $0 + $1.records.count }
    }
  }

  func replacedRootPaths() async -> [String] {
    lock.withLock { replacedRoots }
  }

  func writtenStatuses(for rootPath: String) async -> [FileSearchIndexStatus] {
    lock.withLock { statusWrites.filter { $0.0 == rootPath }.map(\.1) }
  }

  func traceNames() async -> [String] {
    lock.withLock {
      traceLines.compactMap { line in
        guard
          let data = line.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
          return nil
        }
        return object["name"] as? String
      }
    }
  }

  func traceRecords(named name: String) async -> [[String: Any]] {
    lock.withLock {
      traceLines.compactMap { line in
        guard
          let data = line.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          object["name"] as? String == name
        else {
          return nil
        }
        return object
      }
    }
  }
}

private enum FileSearchRuntimeHarnessError: Error {
  case snapshotFailed
  case queryFailed
  case clearFailed
}

extension FileSearchRootIdentity {
  fileprivate func matchesScope(of root: FileSearchRootIdentity) -> Bool {
    workspaceID == root.workspaceID
      && workspaceTabID == root.workspaceTabID
      && rootPath == root.rootPath
      && sourcePaneContentID == root.sourcePaneContentID
      && rootGeneration == root.rootGeneration
  }
}

private func fileTreeRootContext(
  rootPath: String,
  workspaceTabID: WorkspaceTabID = "tab-1",
  sourcePaneContentID: PaneContentID = "pane-1",
  generation: FileTreeContextGeneration = .initial
) throws -> FileTreeRootContext {
  try FileTreeRootContext(
    workspaceID: "workspace-1",
    workspaceTabID: workspaceTabID,
    rootPath: rootPath,
    sourcePaneContentID: sourcePaneContentID,
    contextGeneration: generation
  )
}

private func actionContext(
  workspaceTabID: WorkspaceTabID = "tab-1",
  paneContentID: PaneContentID = "pane-1",
  localCWD: String = "/workspace",
  remote: Bool = false
) -> ActionContextSnapshot {
  let terminalContext = ResolvedTerminalContextSnapshot(
    workspaceID: "workspace-1",
    workspaceTabID: workspaceTabID,
    paneContentID: paneContentID,
    paneKind: remote ? .sshTerminal : .terminal,
    resolvedAt: Date(),
    localCWD: remote ? nil : localCWD,
    remoteCWD: remote ? RemoteLocation(authority: "prod", path: "/srv/app", trust: .reported) : nil
  )
  let pane = TerminalLikeActionContext(
    id: paneContentID,
    sourcePaneTitle: "Terminal",
    sourcePaneIndex: 0,
    localCWD: remote ? nil : localCWD,
    remoteCWD: remote ? "/srv/app" : nil,
    resolvedTerminalContext: terminalContext
  )
  return ActionContextSnapshot(
    workspace: WorkspaceActionContext(id: "workspace-1", index: 0, name: "Workspace"),
    workspaceTab: WorkspaceTabContext(id: workspaceTabID, index: 0, title: "Main"),
    lastTerminalLikePane: pane,
    activePanelMode: .files
  )
}

private func storedSnapshot(
  root context: FileTreeRootContext,
  status: FileSearchIndexStatus,
  records: [FileSearchRecord] = []
) throws -> FileSearchStoredSnapshot {
  FileSearchStoredSnapshot(
    root: try rootIdentity(from: context),
    status: status,
    records: records
  )
}

private func storedResult(
  root context: FileTreeRootContext,
  query: FileSearchQuery,
  records: [FileSearchRecord]
) throws -> FileSearchStoredResult {
  let root = try rootIdentity(from: context)
  return FileSearchStoredResult(
    root: root,
    status: .ready(FileSearchIndexSummary(indexedCount: records.count)),
    query: query,
    results: records.map { FileSearchResult(record: $0, score: 100) }
  )
}

private func indexResult(
  root context: FileTreeRootContext,
  status: FileSearchIndexStatus,
  records: [FileSearchRecord]
) throws -> LocalFileSearchIndexResult {
  let root = try rootIdentity(from: context)
  let summary = FileSearchIndexSummary(indexedCount: records.count)
  return LocalFileSearchIndexResult(
    rootIdentity: root,
    records: records,
    status: status,
    summary: summary,
    diagnostics: FileSearchDiagnostics(
      rootIdentity: root,
      status: status,
      summary: summary,
      resultState: .ready,
      executedOnMainThread: false
    )
  )
}

private func rootIdentity(from context: FileTreeRootContext) throws -> FileSearchRootIdentity {
  try FileSearchRootIdentity(
    workspaceID: context.workspaceID,
    workspaceTabID: context.workspaceTabID,
    rootPath: context.rootPath,
    sourcePaneContentID: context.sourcePaneContentID,
    rootGeneration: context.contextGeneration
  )
}

private func searchRecord(rootPath: String, path: String) throws -> FileSearchRecord {
  try FileSearchRecord(rootPath: rootPath, absolutePath: path, kind: .file)
}
