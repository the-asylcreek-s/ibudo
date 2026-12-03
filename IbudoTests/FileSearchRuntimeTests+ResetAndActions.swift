import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import XCTest

@MainActor
extension FileSearchRuntimeTests {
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

    await store.reconcileAndRequestIndex(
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

    await store.reconcileAndRequestIndex(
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

    await store.reconcileAndRequestIndex(
      context: actionContext(
        workspaceTabID: "tab-1", paneContentID: "pane-1", localCWD: "/workspace/one"),
      fileTreePanelState: FileTreePanelState(rootContext: firstRoot),
      liveTabIDs: ["tab-1", "tab-2"]
    )
    await harness.waitForReplacePreGateStartCount(1)
    await store.reconcileAndRequestIndex(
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
    await harness.waitForScanCount(2, timeout: .seconds(2))
    await harness.drain()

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
