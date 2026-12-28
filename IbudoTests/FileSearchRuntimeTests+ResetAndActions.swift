import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
extension FileSearchRuntimeTests {
  func testPublishedRecordsReachTheMirrorAndMainActorStateKeepsOnlyCountAndRevision() async throws {
    let model = FileSearchRuntimeModel(workspaceID: "workspace-1", workspaceTabID: "tab-1")
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    let root = try rootIdentity(from: rootContext)
    _ = model.retarget(rootIdentity: root)
    let records = try [
      FileSearchRecord(rootPath: "/workspace", absolutePath: "/workspace/Dir", kind: .directory),
      FileSearchRecord(rootPath: "/workspace", absolutePath: "/workspace/Needle.swift", kind: .file),
    ]
    let revisionBefore = model.mirrorRevision

    model.publishStored(
      root: root,
      status: .ready(FileSearchIndexSummary(indexedCount: records.count)),
      records: records
    )

    XCTAssertEqual(model.recordCount, 2)
    let mirror = await model.settledMirror()
    let files = try await mirror.query(FileSearchQuery(rawText: "e"), limit: 20, filesOnly: true)
    XCTAssertEqual(files.results.map(\.record.basename), ["Needle.swift"])
    XCTAssertGreaterThan(model.mirrorRevision, revisionBefore)
    XCTAssertEqual(files.revision, model.mirrorRevision)
  }

  func testUserResetClearsCurrentRootAndRecordsActivity() async throws {
    let harness = FileSearchRuntimeHarness()
    let currentRoot = try fileTreeRootContext(rootPath: "/workspace")
    let currentIdentity = try rootIdentity(from: currentRoot)
    harness.storedSnapshotsByIdentity[currentIdentity] = FileSearchRetainedSnapshot(
      root: currentIdentity,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [try searchRecord(rootPath: "/workspace", path: "/workspace/current.swift")]
    )
    let store = harness.store()

    await store.reconcileAndRequestIndex(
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
    let snapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    XCTAssertEqual(snapshot.status, .idle)
    let mirrorRecords22 = await store.recordsForTesting("tab-1")
    XCTAssertEqual(mirrorRecords22, [])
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

  func testResetCancelsInFlightRebuildAndDiscardsItsResult() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(root: rootContext, status: .idle)
    await harness.suspendRebuild(rootPath: "/workspace")
    let store = harness.store()

    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    await harness.waitForScanStartCount(1)
    let result = store.resetCurrentRoot(
      actionID: "diagnostics.reset_file_search_index",
      target: FileSearchDiagnosticActionTarget(
        actionID: "diagnostics.reset_file_search_index",
        rootPath: "/workspace"
      ),
      context: actionContext()
    )
    await harness.releaseRebuild(rootPath: "/workspace")
    await harness.settle(store)

    XCTAssertEqual(result, .succeeded)
    let snapshot = try XCTUnwrap(store.currentRootSnapshot(for: "tab-1"))
    let mirrorRecords21 = await store.recordsForTesting("tab-1")
    XCTAssertEqual(mirrorRecords21, [])
    XCTAssertEqual(snapshot.status, .idle)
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
    await store.reconcileAndRequestIndex(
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
    await harness.settle(store)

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
    await searchStore.reconcileAndRequestIndex(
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

  func testFailedUserRebuildLeavesARow() async throws {
    let harness = FileSearchRuntimeHarness()
    harness.rebuildStatus = .failed(.unreadable, nil)
    let bell = BellStore()
    let store = try await storeWithBell(harness, bell)

    requestRebuild(store)
    await harness.settle(store, until: { bell.items.first?.level != .working })

    XCTAssertEqual(bell.items.map(\.app), ["Could not rebuild the search index for workspace"])
    XCTAssertEqual(bell.items.first?.message, "Check that the folder still exists and can be read.")
    XCTAssertEqual(bell.items.first?.paneID, "pane-1")
  }

  func testRebuildCanceledByANewerOneKeepsTheNewerRing() async throws {
    // Only cancellation ends a scan here, so the newer rebuild is still running at the end.
    let harness = FileSearchRuntimeHarness(scanDelayNanoseconds: 30_000_000_000)
    let bell = BellStore()
    let store = try await storeWithBell(harness, bell)

    requestRebuild(store)
    await harness.waitForScanStartCount(1)
    requestRebuild(store)
    await harness.waitForScanStartCount(2)
    await harness.waitForTraceName("file.search.result_stale_discarded")

    XCTAssertEqual(bell.items.map(\.app), ["Rebuilding the search index for workspace…"])
    store.stop()
  }

  private func storeWithBell(
    _ harness: FileSearchRuntimeHarness, _ bell: BellStore
  ) async throws -> FileSearchRuntimeStore {
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.storedSnapshots["/workspace"] = try storedSnapshot(
      root: rootContext,
      status: .ready(FileSearchIndexSummary(indexedCount: 1)),
      records: [searchRecord(rootPath: "/workspace", path: "/workspace/current.swift")]
    )
    let store = harness.store()
    let notices = ImagePasteNotificationService(
      client: .init(
        authorization: { .denied }, requestAuthorization: { false }, add: { _ in }),
      bell: bell)
    notices.isInFront = { true }
    store.notices = notices
    await store.reconcileAndRequestIndex(
      context: actionContext(),
      fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"]
    )
    return store
  }

  private func requestRebuild(_ store: FileSearchRuntimeStore) {
    _ = store.rebuildCurrentRoot(
      actionID: "diagnostics.rebuild_indexes",
      target: FileSearchDiagnosticActionTarget(
        actionID: "diagnostics.rebuild_indexes",
        rootPath: "/workspace"
      ),
      context: actionContext()
    )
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
    await store.reconcileAndRequestIndex(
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
    await harness.settle(store)

    XCTAssertEqual(result, .succeeded)
    let userActivityEventTypes = await harness.activityEventTypes()
    XCTAssertEqual(
      userActivityEventTypes,
      [
        "file_search.rebuild.started",
        "file_search.rebuild.succeeded",
      ])

    store.requestIndex(tabID: "tab-1", paletteSessionID: 1)
    await harness.waitForScanCount(2)
    await harness.settle(store)

    let scans = await harness.scanRootPaths()
    XCTAssertEqual(scans.count, 2)
    let watcherActivityEventTypes = await harness.activityEventTypes()
    XCTAssertEqual(
      watcherActivityEventTypes,
      [
        "file_search.rebuild.started",
        "file_search.rebuild.succeeded",
      ])
  }
}
