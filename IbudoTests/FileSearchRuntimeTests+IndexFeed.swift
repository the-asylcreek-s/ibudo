import Foundation
import IbudoCore
import IbudoServices
import XCTest

/// What each poll of a scripted change feed answers; once the script runs out, a poll waits.
private final class FeedScript: @unchecked Sendable {
  private let lock = NSLock()
  private var changes: [FileSearchIndexChange]
  private var tokens: [FileSearchIndexFeedToken] = []
  private var isHeld: Bool

  /// A held script answers nothing until `release()`.
  init(_ changes: [FileSearchIndexChange], held: Bool = false) {
    self.changes = changes
    isHeld = held
  }

  func release() { lock.withLock { isHeld = false } }

  var polledTokens: [FileSearchIndexFeedToken] { lock.withLock { tokens } }

  func next(_ token: FileSearchIndexFeedToken) async throws -> FileSearchIndexChange {
    while lock.withLock({ isHeld }) { try await Task.sleep(for: .milliseconds(2)) }
    let change = lock.withLock { () -> FileSearchIndexChange? in
      tokens.append(token)
      return changes.isEmpty ? nil : changes.removeFirst()
    }
    if let change { return change }
    try await Task.sleep(for: .seconds(60))
    throw CancellationError()
  }
}

@MainActor
extension FileSearchRuntimeTests {
  func testFeedDeltasUpdateTheIndexWithoutARebuild() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.rebuildFeed = FileSearchIndexFeedToken(generation: "g", cursor: 1)
    let script = FeedScript([
      .delta(
        FileSearchDelta(
          upserts: [
            try searchRecord(rootPath: "/workspace", path: "/workspace/created.swift"),
            try searchRecord(rootPath: "/workspace", path: "/workspace/other.swift"),
          ], removedRelativePaths: ["rebuilt.swift"]),
        limited: [], cursor: 2)
    ])
    harness.feedChanges = { _, token in try await script.next(token) }
    let store = harness.store()
    defer { store.stop() }

    await store.reconcileAndRequestIndex(
      context: actionContext(), fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"])
    await harness.waitForTraceName("file.search.index_delta_applied")
    await harness.settle(store)

    let paths = await store.recordsForTesting("tab-1").map(\.relativePath).sorted()
    XCTAssertEqual(paths, ["created.swift", "other.swift"])
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.status, .ready(FileSearchIndexSummary(indexedCount: 2)))
    let scans = await harness.scanStartRootPaths()
    XCTAssertEqual(scans.count, 1, "a delta must not start a rebuild")
    XCTAssertEqual(script.polledTokens.first, FileSearchIndexFeedToken(generation: "g", cursor: 1))
  }

  func testFeedResetRebuildsFromTheServerWhileServingTheCurrentIndex() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.rebuildFeed = FileSearchIndexFeedToken(generation: "g", cursor: 1)
    let script = FeedScript([.reset])
    harness.feedChanges = { _, token in try await script.next(token) }
    let store = harness.store()
    defer { store.stop() }

    await store.reconcileAndRequestIndex(
      context: actionContext(), fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"])
    await harness.waitForScanCount(2)
    await harness.settle(store)

    let scans = await harness.scanRootPaths()
    XCTAssertEqual(scans.count, 2)
    let paths = await store.recordsForTesting("tab-1").map(\.relativePath)
    XCTAssertEqual(paths, ["rebuilt.swift"])
  }

  func testNoiseNameChangeNeverShowsTheOldIndexAsCurrentAndRetriesAFailedRescan() async throws {
    let harness = FileSearchRuntimeHarness()
    harness.rebuiltBasename = { $0.joined() + ".swift" }
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.rebuildFeed = FileSearchIndexFeedToken(generation: "g", cursor: 1)
    harness.feedChanges = { _, _ in
      try await Task.sleep(for: .seconds(60))
      throw CancellationError()
    }
    let store = harness.store()
    defer { store.stop() }
    var noise = ["before"]
    store.noiseNames = { noise }
    await store.reconcileSelectedTab(
      context: actionContext(), fileTreePanelState: FileTreePanelState(rootContext: rootContext),
      liveTabIDs: ["tab-1"])
    store.requestIndex(tabID: "tab-1", paletteSessionID: 1)
    await harness.waitForScanCount(1)
    await harness.settle(store)

    let ready = harness.rebuildStatus
    harness.rebuildStatus = .failed(.failedIndexing, nil)
    noise = ["after"]
    store.noiseNamesDidChange()
    XCTAssertEqual(store.currentRootSnapshot(for: "tab-1")?.status, .queued)
    await harness.waitForScanCount(2)
    await harness.settle(store)
    XCTAssertEqual(
      store.currentRootSnapshot(for: "tab-1")?.status, .failed(.failedIndexing, nil))
    harness.rebuildStatus = ready
    store.requestIndex(tabID: "tab-1", paletteSessionID: 2)
    await harness.settle(store)

    let paths = await store.recordsForTesting("tab-1").map(\.relativePath)
    XCTAssertEqual(paths, ["after.swift"])
  }

  /// The palette ranks in the mirror and refreshes on its revision; only a showing Files panel
  /// needs its own query run again.
  func testFeedDeltasRunThePanelQueryOnlyWhileThePanelShows() async throws {
    let harness = FileSearchRuntimeHarness()
    let rootContext = try fileTreeRootContext(rootPath: "/workspace")
    harness.rebuildFeed = FileSearchIndexFeedToken(generation: "g", cursor: 1)
    let script = FeedScript(
      try (2...4).map { cursor in
        .delta(
          FileSearchDelta(upserts: [
            try searchRecord(rootPath: "/workspace", path: "/workspace/new\(cursor).swift")
          ]), limited: [], cursor: UInt64(cursor))
      }, held: true)
    harness.feedChanges = { _, token in try await script.next(token) }
    let store = harness.store()
    defer { store.stop() }
    let panel = FileTreePanelState(rootContext: rootContext)
    let hidden = actionContext(activePanelMode: nil)

    await store.reconcileAndRequestIndex(
      context: hidden, fileTreePanelState: panel, liveTabIDs: ["tab-1"])
    await harness.waitForScanCount(1)
    await harness.settle(store)
    store.searchCurrentRoot(tabID: "tab-1", query: FileSearchQuery(rawText: "new"))
    await harness.waitForSearchStartCount(1)
    await harness.settle(store)
    script.release()
    for _ in 0..<1000 {
      if await store.recordsForTesting("tab-1").count >= 4 { break }
      try await Task.sleep(for: .milliseconds(2))
    }
    await harness.settle(store)

    let whileHidden = await harness.searchStartRootPaths()
    XCTAssertEqual(whileHidden.count, 1, "deltas must not re-rank while no search is showing")

    await store.reconcileSelectedTab(
      context: actionContext(), fileTreePanelState: panel, liveTabIDs: ["tab-1"])
    await harness.waitForSearchStartCount(2)
    await harness.settle(store)
    let afterShow = await harness.searchStartRootPaths()
    XCTAssertEqual(afterShow.count, 2, "showing the panel runs the query once against the new mirror")
  }
}
