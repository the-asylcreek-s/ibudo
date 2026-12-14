import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import XCTest

@MainActor
extension FileSearchRuntimeTests {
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

    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: firstRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await harness.settle(store)
    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: secondRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForSearchStartCount(2)
    await harness.settle(store)

    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.results.map(\.record.relativePath),
      ["Needle.swift"]
    )
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.root.rootPath, "/workspace/two")

    await harness.suspendSnapshotLoad(rootPath: "/workspace/one")
    let returnToFirst = Task { @MainActor in
      await store.reconcileAndRequestIndex(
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
    let rootCandidates = await store.currentRootSearchCandidates(for: "tab-1", matching: "needle")
    XCTAssertEqual(rootCandidates?.records, [])

    await harness.releaseSnapshotLoad(rootPath: "/workspace/one")
    await returnToFirst.value
    await harness.waitForScanCount(1)
    await harness.waitForSearchStartCount(4)
    await harness.settle(store)

    var searchStartRootPaths = await harness.searchStartRootPaths()
    XCTAssertEqual(
      searchStartRootPaths,
      ["/workspace/one", "/workspace/two", "/workspace/one", "/workspace/one"]
    )

    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: firstRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.settle(store)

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
    harness.storedSnapshotsByIdentity[firstRoot] = FileSearchRetainedSnapshot(
      root: firstRoot,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [record]
    )
    harness.storedSnapshotsByIdentity[secondRoot] = FileSearchRetainedSnapshot(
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

    await store.reconcileAndRequestIndex(
      context: actionContext(paneContentID: "pane-1"),
      fileTreePanelState: FileTreePanelState(rootContext: firstRootContext),
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await harness.settle(store)

    await harness.suspendSnapshotLoad(rootPath: "/workspace")
    let retarget = Task { @MainActor in
      await store.reconcileSelectedTab(
        context: actionContext(paneContentID: "pane-2"),
        fileTreePanelState: FileTreePanelState(rootContext: secondRootContext),
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: "/workspace")
    store.requestIndex(tabID: "tab-1")

    let restored = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(restored.root, secondRoot)
    XCTAssertFalse(store.model(for: "tab-1")?.accepts(firstRoot) == true)
    XCTAssertEqual(restored.query, query)
    XCTAssertEqual(restored.results.map(\.record.basename), ["Cached.swift"])
    XCTAssertEqual(restored.records, [])
    let rootCandidates = await store.currentRootSearchCandidates(for: "tab-1", matching: "cached")
    XCTAssertEqual(rootCandidates?.records, [])

    await harness.releaseSnapshotLoad(rootPath: "/workspace")
    await retarget.value
    await harness.waitForScanCount(1)
    await harness.waitForSearchStartCount(3)
    await harness.settle(store)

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

    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: firstRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: firstQuery)
    await harness.waitForSearchStartCount(1)
    await harness.settle(store)
    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: secondRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: secondQuery)
    await harness.waitForSearchStartCount(3)
    await harness.settle(store)

    await harness.suspendSnapshotLoad(rootPath: firstRoot.rootPath)
    let returnToFirst = Task { @MainActor in
      await store.reconcileAndRequestIndex(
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

    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: firstRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await harness.settle(store)
    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: secondRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.settle(store)
    await store.reconcileAndRequestIndex(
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
    await harness.settle(store)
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

    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: firstRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await harness.settle(store)
    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: secondRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForSearchStartCount(2)
    await harness.settle(store)

    harness.throwingSearchRoots.insert(firstRoot.rootPath)
    await harness.suspendSearch(rootPath: firstRoot.rootPath)
    await harness.suspendRebuild(rootPath: firstRoot.rootPath)
    await store.reconcileAndRequestIndex(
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
    await harness.settle(store)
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

    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: root),
      liveTabIDs: ["tab-1"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await harness.settle(store)
    harness.throwingSearchRoots.insert(root.rootPath)
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(2)
    await harness.settle(store)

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
    await emptyStore.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: root),
      liveTabIDs: ["tab-1"]
    )
    emptyStore.searchCurrentRoot(tabID: "tab-1", query: query)
    await emptyHarness.waitForSearchStartCount(1)
    await emptyHarness.settle(emptyStore)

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

    await store.reconcileAndRequestIndex(
      context: actionContext(
        workspaceTabID: "tab-1", paneContentID: "pane-1", localCWD: firstRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1", "tab-2"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: query)
    await harness.waitForSearchStartCount(1)
    await harness.settle(store)
    await store.reconcileAndRequestIndex(
      context: actionContext(
        workspaceTabID: "tab-2", paneContentID: "pane-2", localCWD: secondRoot.rootPath),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1", "tab-2"]
    )

    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.records, [])
    let rootCandidates = await store.currentRootSearchCandidates(for: "tab-1", matching: "cached")
    XCTAssertEqual(rootCandidates?.records, [])

    await harness.suspendSnapshotLoad(rootPath: firstRoot.rootPath)
    let returnToFirst = Task { @MainActor in
      await store.reconcileAndRequestIndex(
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

}
