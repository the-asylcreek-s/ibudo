import Foundation
import IbudoCore
import IbudoServices
import XCTest

/// What each poll of a scripted change feed answers; once the script runs out, a poll waits.
private final class FeedScript: @unchecked Sendable {
  private let lock = NSLock()
  private var changes: [FileSearchIndexChange]
  private var tokens: [FileSearchIndexFeedToken] = []

  init(_ changes: [FileSearchIndexChange]) { self.changes = changes }

  var polledTokens: [FileSearchIndexFeedToken] { lock.withLock { tokens } }

  func next(_ token: FileSearchIndexFeedToken) async throws -> FileSearchIndexChange {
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
}
