import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import XCTest

@MainActor
extension FileSearchRuntimeTests {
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
    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: root),
      liveTabIDs: ["tab-1"]
    )

    await store.reconcileAndRequestIndex(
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
    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: root),
      liveTabIDs: ["tab-1"]
    )

    await store.reconcileAndRequestIndex(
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

    await store.reconcileAndRequestIndex(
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

    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForScanStartCount(1)
    await store.reconcileAndRequestIndex(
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
      await store.reconcileAndRequestIndex(
        context: actionContext(),
        fileTreePanelState: FileTreePanelState(rootContext: rootContext),
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: rootContext.rootPath)
    let reconciliations = (0..<15).map { _ in
      Task { @MainActor in
        await store.reconcileAndRequestIndex(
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
      await store.reconcileAndRequestIndex(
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
      await store.reconcileAndRequestIndex(
        context: actionContext(),
        fileTreePanelState: FileTreePanelState(rootContext: rootContext),
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: rootContext.rootPath)
    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    await harness.releaseSnapshotLoad(rootPath: rootContext.rootPath)
    await first.value
    await store.reconcileAndRequestIndex(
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
    await store.reconcileAndRequestIndex(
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
    await store.reconcileAndRequestIndex(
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

    await store.reconcileAndRequestIndex(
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

      await store.reconcileAndRequestIndex(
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

    await store.reconcileAndRequestIndex(
      context: actionContext(remote: true),
      fileTreePanelState: nil,
      liveTabIDs: ["tab-1"]
    )
    await harness.drain()

    let scanRootPaths = await harness.scanRootPaths()
    XCTAssertEqual(scanRootPaths, [])
    XCTAssertEqual(store.model(for: "tab-1")?.status, .unavailable(.remoteUnavailable))
  }

  func testAnSSHPaneThatIsOnlyTheLastTerminalDoesNotMakeSearchRemote() async throws {
    let harness = FileSearchRuntimeHarness()
    let store = harness.store()
    var context = actionContext(remote: true)
    context.selectedPane = PaneActionContext(id: "diff", index: 1, kind: .diff, title: "Diff")

    await store.reconcileAndRequestIndex(
      context: context, fileTreePanelState: nil, liveTabIDs: ["tab-1"])

    XCTAssertEqual(store.model(for: "tab-1")?.status, .unavailable(.noSelectedRoot))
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

    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForScanCount(1)
    store.searchCurrentRoot(tabID: "tab-1", query: FileSearchQuery(rawText: "old"))
    await store.reconcileAndRequestIndex(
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
      await store.reconcileAndRequestIndex(
        context: actionContext(),
        fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
        liveTabIDs: ["tab-1"]
      )
    }
    await harness.waitForSnapshotLoadStart(rootPath: "/workspace/one")
    await store.reconcileAndRequestIndex(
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

    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForScanCount(1)
    await store.reconcileAndRequestIndex(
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

    await store.reconcileAndRequestIndex(
      context: actionContext(
        workspaceTabID: "tab-1", paneContentID: "pane-1", localCWD: "/workspace/one"),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1", "tab-2"]
    )
    await harness.waitForScanStartCount(1)
    store.searchCurrentRoot(tabID: "tab-1", query: FileSearchQuery(rawText: "old"))
    await harness.waitForSearchStartCount(1)

    await store.reconcileAndRequestIndex(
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

    await store.reconcileAndRequestIndex(
      context: actionContext(
        workspaceTabID: "tab-1", paneContentID: "pane-1", localCWD: "/workspace/one"),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1", "tab-2"]
    )
    await harness.waitForStatusWriteStartCount(1)
    await store.reconcileAndRequestIndex(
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

    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: "/workspace/one"),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForScanStartCount(1)
    await store.reconcileAndRequestIndex(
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

    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: "/workspace/one"),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForStatusWriteStartCount(1)
    await store.reconcileAndRequestIndex(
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

    await store.reconcileAndRequestIndex(
      context: actionContext(
        workspaceTabID: "tab-1", paneContentID: "pane-1", localCWD: "/workspace/one"),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1", "tab-2"]
    )
    store.searchCurrentRoot(tabID: "tab-1", query: FileSearchQuery(rawText: "old"))
    await harness.waitForSearchStartCount(1)
    await store.reconcileAndRequestIndex(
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

    await store.reconcileAndRequestIndex(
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
    await store.reconcileAndRequestIndex(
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

    await store.reconcileAndRequestIndex(
      context: actionContext(localCWD: "/workspace/one"),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1"]
    )
    try await harness.waitForSuspendedStatusWriteStart()
    await store.reconcileAndRequestIndex(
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

}
