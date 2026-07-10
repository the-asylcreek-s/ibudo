import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import XCTest

@MainActor
final class FileSearchRuntimeTests: XCTestCase {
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
    harness.snapshotLoadDelays["/workspace"] = 80_000_000
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace", path: "/workspace/README.md")]
    )
    let store = harness.store()

    let reconciliations = (0..<16).map { _ in
      Task { @MainActor in
        await store.reconcileSelectedTab(
          context: actionContext(),
          fileTreePanelState: FileTreePanelState(rootContext: rootContext),
          liveTabIDs: ["tab-1"]
        )
      }
    }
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
    harness.snapshotLoadDelays["/workspace"] = 80_000_000
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace", path: "/workspace/README.md")]
    )
    let store = harness.store()

    async let first: Void = store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    async let second: Void = store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    _ = await (first, second)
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
    harness.snapshotLoadDelays["/workspace/one"] = 60_000_000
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
    try await Task.sleep(nanoseconds: 10_000_000)
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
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
    let harness = FileSearchRuntimeHarness(replaceDelayNanoseconds: 40_000_000)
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
    await harness.waitForReplaceStartCount(1)
    await store.reconcileSelectedTab(
      context: actionContext(localCWD: "/workspace/two"),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.drain()

    let firstRootStatusWrites = await harness.writtenStatuses(for: "/workspace/one")
    XCTAssertEqual(firstRootStatusWrites, [.queued])
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.root.rootPath, "/workspace/two")
  }

  func testRetargetDuringFinalStatusWriteDoesNotPersistStaleReadyStatus() async throws {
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
    await harness.waitForStatusWriteStartCount(2)
    await store.reconcileSelectedTab(
      context: actionContext(localCWD: "/workspace/two"),
      fileTreePanelState: FileTreePanelState(rootContext: secondRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.drain()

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
    await harness.waitForReplacePostCancellationCheckStartCount(1)
    let resetTask = Task { @MainActor in
      store.resetCurrentRoot(
        actionID: "diagnostics.reset_file_search_index",
        target: FileSearchDiagnosticActionTarget(
          actionID: "diagnostics.reset_file_search_index",
          rootPath: "/workspace"
        ),
        context: actionContext()
      )
    }
    Task.detached {
      try? await Task.sleep(nanoseconds: 20_000_000)
      harness.releaseReplaceAfterCancellationCheck()
    }
    let result = await resetTask.value
    harness.releaseReplaceAfterCancellationCheck()
    await harness.drain()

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

private final class FileSearchRuntimeHarness: @unchecked Sendable {
  var storedSnapshots: [String: FileSearchStoredSnapshot] = [:]
  var storedSnapshotsByIdentity: [FileSearchRootIdentity: FileSearchStoredSnapshot] = [:]
  var rebuildResults: [String: LocalFileSearchIndexResult] = [:]
  var searchResults: [String: FileSearchStoredResult] = [:]
  var throwingSearchRoots: Set<String> = []
  var throwingClearRoots: Set<String> = []
  var delayReplaceBeforeWrite = false
  var suspendReplaceAfterCancellationCheck = false
  var suspendReplaceBeforeGate = false
  var snapshotLoadDelays: [String: UInt64] = [:]
  private let scanDelayNanoseconds: UInt64
  private let searchDelayNanoseconds: UInt64
  private let statusWriteDelayNanoseconds: UInt64
  private let replaceDelayNanoseconds: UInt64
  private let staleMarkDelayNanoseconds: UInt64
  private let lock = NSLock()
  private let replaceCondition = NSCondition()
  private var statusWriteStarts: [String] = []
  private var replaceStarts: [String] = []
  private var replacePreGateStarts: [String] = []
  private var replacePostCancellationCheckStarts: [String] = []
  private var releaseSuspendedReplace = false
  private var snapshotLoadStarts: [String] = []
  private var scanStarts: [String] = []
  private var searchStarts: [String] = []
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
  func store() -> FileSearchRuntimeStore {
    FileSearchRuntimeStore(
      loadSnapshot: { [self] rootContext, _ in
        lock.withLock {
          snapshotLoadStarts.append(rootContext.rootPath)
        }
        if let delay = lock.withLock({ snapshotLoadDelays[rootContext.rootPath] }) {
          try await Task.sleep(nanoseconds: delay)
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
          lock.withLock {
            replacePostCancellationCheckStarts.append(root.rootPath)
          }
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
        if !delayReplaceBeforeWrite, replaceDelayNanoseconds > 0 {
          Thread.sleep(forTimeInterval: TimeInterval(replaceDelayNanoseconds) / 1_000_000_000)
        }
      },
      statusWriteWillEnterGate: { [self] root, _ in
        lock.withLock {
          statusWriteStarts.append(root.rootPath)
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
      searchIndex: { [self] root, query, _ in
        lock.withLock {
          searchStarts.append(root.rootPath)
        }
        if searchDelayNanoseconds > 0 {
          try? await Task.sleep(nanoseconds: searchDelayNanoseconds)
        }
        if throwingSearchRoots.contains(root.rootPath) {
          throw FileSearchRuntimeHarnessError.queryFailed
        }
        return searchResults[root.rootPath]
          ?? FileSearchStoredResult(
            root: root, status: .ready(FileSearchIndexSummary()), query: query, results: [])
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
      })
    )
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

  func waitForReplacePostCancellationCheckStartCount(_ count: Int) async {
    for _ in 0..<100 {
      if await replacePostCancellationCheckRootPaths().count >= count {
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

  func waitForSearchStartCount(_ count: Int) async {
    for _ in 0..<100 {
      if await searchStartRootPaths().count >= count {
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

  func replacePostCancellationCheckRootPaths() async -> [String] {
    lock.withLock { replacePostCancellationCheckStarts }
  }

  func searchStartRootPaths() async -> [String] {
    lock.withLock { searchStarts }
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
