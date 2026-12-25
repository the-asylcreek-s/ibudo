import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import XCTest

/// The store loads the stored snapshot on reconcile but scans only roots something asked for.
@MainActor
extension FileSearchRuntimeTests {
  func testReconcileLoadsTheStoredSnapshotButStartsNoScan() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(root: rootContext, status: .idle)
    let store = harness.store()

    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"])
    await harness.settle(store)

    let loads = await harness.snapshotLoadRootPaths()
    let scans = await harness.scanStartRootPaths()
    XCTAssertEqual(loads, ["/workspace"])
    XCTAssertEqual(scans, [])
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.status, .idle)
  }

  func testRequestIndexStartsOneScanAndLeavesAUsableIndexAlone() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(root: rootContext, status: .idle)
    let store = harness.store()
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"])

    store.requestIndex(tabID: "tab-1")
    store.requestIndex(tabID: "tab-1")
    await harness.waitForScanCount(1)
    await harness.settle(store)
    store.requestIndex(tabID: "tab-1")
    await harness.settle(store)

    let scans = await harness.scanStartRootPaths()
    XCTAssertEqual(scans, ["/workspace"])
    guard case .ready = store.currentRootSnapshot(for: "tab-1")?.status else {
      return XCTFail("The scanned root should be ready")
    }
  }

  func testRequestWhileTheSnapshotLoadsScansAfterTheLoad() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(root: rootContext, status: .idle)
    let store = harness.store()
    await harness.suspendSnapshotLoad(rootPath: "/workspace")
    let reconcile = Task { @MainActor in
      await store.reconcileSelectedTab(
        context: actionContext(),
        fileTreePanelState: FileTreePanelState(rootContext: rootContext),
        liveTabIDs: ["tab-1"])
    }
    await harness.waitForSnapshotLoadStart(rootPath: "/workspace")

    store.requestIndex(tabID: "tab-1")
    await harness.settleQuiet()
    let scansDuringLoad = await harness.scanStartRootPaths()
    XCTAssertEqual(scansDuringLoad, [])

    await harness.releaseSnapshotLoad(rootPath: "/workspace")
    await reconcile.value
    await harness.waitForScanCount(1)
    let scans = await harness.scanStartRootPaths()
    XCTAssertEqual(scans, ["/workspace"])
  }

  func testWantedFlagFollowsTheRootNotTheTab() async throws {
    let harness = FileSearchRuntimeHarness()
    let first = try fileTreeRootContext(rootPath: "/workspace/one")
    let second = try fileTreeRootContext(rootPath: "/workspace/two")
    harness.storedSnapshots["/workspace/one"] = try storedSnapshot(root: first, status: .idle)
    harness.storedSnapshots["/workspace/two"] = try storedSnapshot(root: second, status: .idle)
    let store = harness.store()
    func reconcile(_ root: FileTreeRootContext, tab: WorkspaceTabID = "tab-1") async {
      await store.reconcileSelectedTab(
        context: actionContext(workspaceTabID: tab, localCWD: root.rootPath),
        fileTreePanelState: FileTreePanelState(rootContext: root),
        liveTabIDs: ["tab-1", "tab-2"])
    }

    await reconcile(first)
    store.requestIndex(tabID: "tab-1")
    await harness.waitForScanCount(1)
    await harness.settle(store)

    // A new root in the same tab does not inherit the request.
    await reconcile(second)
    await harness.settle(store)
    var scans = await harness.scanStartRootPaths()
    XCTAssertEqual(scans, ["/workspace/one"])

    // The first root stays wanted through a tab switch and a root change: returning rebuilds it.
    await store.reconcileSelectedTab(
      context: actionContext(workspaceTabID: "tab-2", paneContentID: "pane-2"),
      fileTreePanelState: nil, liveTabIDs: ["tab-1", "tab-2"])
    await reconcile(first)
    await harness.waitForScanCount(2)
    scans = await harness.scanStartRootPaths()
    XCTAssertEqual(scans, ["/workspace/one", "/workspace/one"])
  }

  func testScanStartedBeforeANoiseNameChangeDoesNotPublish() async throws {
    let harness = FileSearchRuntimeHarness()
    harness.rebuiltBasename = { $0.joined() + ".swift" }
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    let store = harness.store()
    var noise = ["before"]
    store.noiseNames = { noise }
    await harness.suspendRebuild(rootPath: "/workspace")
    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"])
    await harness.waitForScanStartCount(1)

    noise = ["after"]
    store.noiseNamesDidChange()
    await harness.waitForScanStartCount(2)
    await harness.releaseRebuild(rootPath: "/workspace")
    await harness.waitForScanCount(2)
    await harness.settle(store)

    let records = await store.recordsForTesting("tab-1")
    XCTAssertEqual(records.map(\.relativePath), ["after.swift"])
    let publications = await harness.traceNames().filter { $0 == "file.search.index_completed" }
    XCTAssertEqual(publications.count, 1)
  }

  func testNoiseNameChangeRescansALoadedIndexOnTheFirstSearch() async throws {
    let harness = FileSearchRuntimeHarness()
    harness.rebuiltBasename = { $0.joined() + ".swift" }
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace", path: "/workspace/Old.swift")])
    let store = harness.store()
    var noise = ["before"]
    store.noiseNames = { noise }
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"])
    await harness.settle(store)

    noise = ["after"]
    store.noiseNamesDidChange()
    await harness.settle(store)
    let scansBeforeSearch = await harness.scanStartRootPaths()
    XCTAssertEqual(scansBeforeSearch, [])
    store.requestIndex(tabID: "tab-1")
    await harness.waitForScanCount(1)
    await harness.settle(store)

    let records = await store.recordsForTesting("tab-1")
    XCTAssertEqual(records.map(\.relativePath), ["after.swift"])
  }

  func testFileChangeOnAnUnrequestedRootMarksTheLoadedIndexStaleWithoutScanning() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace", path: "/workspace/Old.swift")])
    let store = harness.store()
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"])
    let scope = try LocalFileWatchScope.treeRoot(
      workspaceID: "workspace-1", workspaceTabID: "tab-1", rootPath: "/workspace",
      sourcePaneContentID: "pane-1")

    store.noteActiveRootChange(scope: scope)
    await harness.settle(store)

    let scansAfterChange = await harness.scanStartRootPaths()
    let stale = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(scansAfterChange, [])
    XCTAssertEqual(stale.status, .stale(FileSearchIndexSummary(indexedCount: 1)))
    let mirrorRecords11 = await store.recordsForTesting("tab-1")
    XCTAssertEqual(mirrorRecords11.map(\.relativePath), ["Old.swift"], "Stale rows stay searchable.")

    // Further changes leave it stale, and the first request rebuilds.
    store.noteActiveRootChange(scope: scope)
    await harness.settle(store)
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.status, .stale(FileSearchIndexSummary(indexedCount: 1)))

    // A tab round trip does not bring back a current index.
    await store.reconcileSelectedTab(
      context: actionContext(workspaceTabID: "tab-2", paneContentID: "pane-2"),
      fileTreePanelState: nil, liveTabIDs: ["tab-1", "tab-2"])
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1", "tab-2"])
    await harness.settle(store)
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.status, .stale(FileSearchIndexSummary(indexedCount: 1)))
    let scansAfterRoundTrip = await harness.scanStartRootPaths()
    XCTAssertEqual(scansAfterRoundTrip, [])
    store.requestIndex(tabID: "tab-1")
    await harness.waitForScanCount(1)
  }

  func testReturningToAnUnrequestedRootMarksTheLoadedIndexStaleWithoutScanning() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace", path: "/workspace/Old.swift")])
    let store = harness.store()
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"])
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.status,
      .ready(FileSearchIndexSummary(indexedCount: 1)))

    // Changes while the root is inactive are not watched.
    await store.reconcileSelectedTab(
      context: actionContext(workspaceTabID: "tab-2", paneContentID: "pane-2"),
      fileTreePanelState: nil, liveTabIDs: ["tab-1", "tab-2"])
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1", "tab-2"])
    await harness.settle(store)

    let scans = await harness.scanStartRootPaths()
    let snapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(scans, [])
    XCTAssertEqual(snapshot.status, .stale(FileSearchIndexSummary(indexedCount: 1)))
  }

  func testFileChangeOnARootWithNoIndexDoesNothing() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(root: rootContext, status: .idle)
    let store = harness.store()
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"])

    store.noteActiveRootChange(
      scope: try .treeRoot(
        workspaceID: "workspace-1", workspaceTabID: "tab-1", rootPath: "/workspace",
        sourcePaneContentID: "pane-1"))
    await harness.settle(store)

    let scans = await harness.scanStartRootPaths()
    XCTAssertEqual(scans, [])
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.status, .idle)
  }

  func testRepeatedRequestsDoNotRescanARootThatStaysUnavailable() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(root: rootContext, status: .idle)
    harness.rebuildResults["/workspace"] = try indexResult(
      root: rootContext, status: .unavailable(.missing), records: [])
    let store = harness.store()
    await store.reconcileSelectedTab(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"])

    store.requestIndex(tabID: "tab-1")
    await harness.waitForScanCount(1)
    await harness.settle(store)
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.status, .unavailable(.missing))
    for _ in 0..<3 {
      store.requestIndex(tabID: "tab-1")
      await harness.settle(store)
    }

    let scans = await harness.scanStartRootPaths()
    XCTAssertEqual(scans, ["/workspace"], "Searching again must not rescan an unavailable root.")
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.status, .unavailable(.missing))
  }
}
