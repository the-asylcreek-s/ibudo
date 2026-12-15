import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import XCTest

@MainActor
final class FileSearchRuntimeTests: XCTestCase {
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
    let store = harness.store(searchMirror: { mirror, _, query, limit in
      try await gate.query(mirror: mirror, query: query, limit: limit)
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
    await harness.settle(store)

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
    let store = harness.store(searchMirror: { mirror, _, query, limit in
      invocationCount.increment()
      return try await mirror.query(query, limit: limit)
    })

    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: FileSearchQuery(rawText: ""))
    await harness.settle(store)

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
    harness.storedSnapshotsByIdentity[storedRoot] = FileSearchRetainedSnapshot(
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
    harness.storedSnapshotsByIdentity[storedRoot] = FileSearchRetainedSnapshot(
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
    await harness.settle(store)
    let settledAfterReuse = store.currentRootSnapshot(for: "tab-1")
    let snapshotLoadCount = await harness.snapshotLoadStartCount(rootPath: rootContext.rootPath)

    XCTAssertEqual(rootAfterReuse, rebuildingRoot)
    XCTAssertEqual(settledAfterReuse?.root.indexGeneration, rebuildingRoot.indexGeneration.next())
    let mirrorRecords28 = await store.recordsForTesting("tab-1")
    XCTAssertEqual(mirrorRecords28.map(\.basename), ["rebuilt.swift"])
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
    await harness.settleQuiet()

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
    await harness.settle(store)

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
    let mirrorRecords27 = await store.recordsForTesting("tab-1")
    XCTAssertEqual(mirrorRecords27, [])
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
    await harness.settle(store)
    let rebuilt = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))

    await harness.releaseSnapshotLoad(rootPath: rootContext.rootPath)
    await reconcile.value
    let settled = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))

    XCTAssertEqual(settled, rebuilt)
    let mirrorRecords26 = await store.recordsForTesting("tab-1")
    XCTAssertEqual(mirrorRecords26.map(\.basename), ["rebuilt.swift"])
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
    let mirrorRecords25 = await store.recordsForTesting("tab-1")
    XCTAssertEqual(
      mirrorRecords25.map(\.basename), ["Current.swift"])
  }

  func testTabReturnShowsRetainedIndexBeforeTheNextRebuildFinishes() async throws {
    let indexer = ScriptedIndexer()
    let store = FileSearchRuntimeStore(rebuildIndex: { await indexer.index($0) }, traceRecorder: nil)
    let first = try fileTreeRootContext(rootPath: "/workspace/one")
    let second = try fileTreeRootContext(
      rootPath: "/workspace/two", workspaceTabID: "tab-2", sourcePaneContentID: "pane-2")
    let liveTabs: Set<WorkspaceTabID> = ["tab-1", "tab-2"]

    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: first.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: first), liveTabIDs: liveTabs)
    await waitUntil { store.currentRootSnapshot(for: "tab-1")?.status.isReady == true }
    await store.reconcileAndRequestIndex(
      context: actionContext(
        workspaceTabID: "tab-2", paneContentID: "pane-2", localCWD: second.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: second), liveTabIDs: liveTabs)
    await waitUntil { store.currentRootSnapshot(for: "tab-2")?.status.isReady == true }

    await indexer.suspendNextCall()
    await store.reconcileSelectedTab(
      context: actionContext(localCWD: first.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: first), liveTabIDs: liveTabs)
    await indexer.waitUntilSuspended()

    let mirrorRecords24 = await store.recordsForTesting("tab-1")
    XCTAssertEqual(
      mirrorRecords24.map(\.relativePath), ["rebuilt.swift"])

    await indexer.release()
    await waitUntil { store.currentRootSnapshot(for: "tab-1")?.status.isReady == true }
    let mirrorRecords23 = await store.recordsForTesting("tab-1")
    XCTAssertEqual(mirrorRecords23.map(\.relativePath), ["rebuilt.swift"])
  }

  func testRetainedSnapshotOfEarlierRootGenerationComesBackStale() throws {
    let retained = FileSearchRetainedIndexes()
    let original = try fileTreeRootContext(rootPath: "/workspace")
    let record = try searchRecord(rootPath: original.rootPath, path: "/workspace/File.swift")
    let summary = FileSearchIndexSummary(indexedCount: 1)
    retained.retain(
      root: try rootIdentity(from: original), status: .ready(summary), records: [record])

    XCTAssertEqual(
      retained.snapshot(for: original),
      try storedSnapshot(root: original, status: .ready(summary), records: [record]))
    let next = try fileTreeRootContext(rootPath: "/workspace", generation: FileTreeContextGeneration(2))
    XCTAssertEqual(
      retained.snapshot(for: next),
      try storedSnapshot(root: next, status: .stale(summary), records: [record]))
    XCTAssertNil(
      retained.snapshot(for: try fileTreeRootContext(rootPath: "/other")))

    retained.markStale(root: try rootIdentity(from: original))
    XCTAssertEqual(
      retained.snapshot(for: original),
      try storedSnapshot(root: original, status: .stale(summary), records: [record]))

    retained.remove(tabID: "tab-1")
    XCTAssertNil(retained.snapshot(for: original))
  }
}

private extension FileSearchIndexStatus {
  var isReady: Bool {
    if case .ready = self { return true }
    return false
  }
}

private extension FileSearchRuntimeTests {
  func waitUntil(_ condition: @MainActor () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition(), ContinuousClock.now < deadline {
      try? await Task.sleep(nanoseconds: 2_000_000)
    }
  }
}

/// Answers every rebuild with one record; the next call can be held until `release()`.
private actor ScriptedIndexer {
  private var suspendNext = false
  private var isSuspended = false
  private var suspendedWaiters: [CheckedContinuation<Void, Never>] = []
  private var releaseWaiter: CheckedContinuation<Void, Never>?

  func suspendNextCall() { suspendNext = true }

  func waitUntilSuspended() async {
    guard !isSuspended else { return }
    await withCheckedContinuation { suspendedWaiters.append($0) }
  }

  func release() {
    isSuspended = false
    releaseWaiter?.resume()
    releaseWaiter = nil
  }

  func index(_ request: LocalFileSearchIndexRequest) async -> LocalFileSearchIndexResult {
    if suspendNext {
      suspendNext = false
      isSuspended = true
      suspendedWaiters.forEach { $0.resume() }
      suspendedWaiters = []
      await withCheckedContinuation { releaseWaiter = $0 }
    }
    let root = request.rootIdentity!
    let record = try! FileSearchRecord(
      rootPath: root.rootPath, absolutePath: root.rootPath + "/rebuilt.swift", kind: .file,
      generation: root.indexGeneration)
    let status = FileSearchIndexStatus.ready(FileSearchIndexSummary(indexedCount: 1))
    return LocalFileSearchIndexResult(
      rootIdentity: root, records: [record], status: status,
      summary: FileSearchIndexSummary(indexedCount: 1),
      diagnostics: FileSearchDiagnostics(
        rootIdentity: root, status: status, summary: FileSearchIndexSummary(indexedCount: 1),
        resultState: .ready, executedOnMainThread: false))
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
}

private actor SuspendedFileSearchQueryGate {
  private var started: Set<String> = []
  private var startWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
  private var releaseWaiters: [String: CheckedContinuation<Void, Never>] = [:]

  func query(
    mirror: FileSearchMirror,
    query: FileSearchQuery,
    limit: Int
  ) async throws -> FileSearchMirrorResult {
    started.insert(query.rawText)
    startWaiters.removeValue(forKey: query.rawText)?.forEach { $0.resume() }
    await withCheckedContinuation { continuation in
      releaseWaiters[query.rawText] = continuation
    }
    return try await mirror.query(query, limit: limit)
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
