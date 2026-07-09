import Foundation
import IbudoCore
import IbudoServices
import XCTest

final class FileWatchProductionSmokeTests: XCTestCase {
  private static let smokeDirectoryLock = NSLock()

  func testRootWatcherEmitsLocalCreateChangeRemove() async throws {
    try requireRealWatcherSmoke()
    let root = try temporaryDirectory()
    defer { Self.removeSmokeDirectory(root) }
    let nested = root.appendingPathComponent("Nested", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let service = LocalFileWatchService()
    let scope = try LocalFileWatchScope.treeRoot(
      workspaceID: WorkspaceID("workspace"),
      workspaceTabID: WorkspaceTabID("tab"),
      rootPath: root.path,
      sourcePaneContentID: PaneContentID("pane")
    )
    let subscription = await service.startWatching(scope)
    defer { subscription.stop() }
    let collector = WatchItemCollector(subscription.items)
    let file = nested.appendingPathComponent("created.txt")

    try await Task.sleep(for: .milliseconds(300))
    let beforeCreate = await collector.eventCount()
    try "one".write(to: file, atomically: true, encoding: .utf8)
    let created = await collector.events(
      matching: { event in
        event.scope == scope
          && event.changedPaths.contains(file.path)
          && [.created, .changed, .rescan, .unknown].contains(event.kind)
      },
      after: beforeCreate,
      count: 1,
      timeout: .seconds(5)
    )
    let beforeChange = await collector.eventCount()
    try "two".write(to: file, atomically: true, encoding: .utf8)
    let changed = await collector.events(
      matching: { event in
        event.scope == scope
          && event.changedPaths.contains(file.path)
          && [.changed, .rescan, .unknown].contains(event.kind)
      },
      after: beforeChange,
      count: 1,
      timeout: .seconds(5)
    )
    let beforeRemove = await collector.eventCount()
    try FileManager.default.removeItem(at: file)
    let removed = await collector.events(
      matching: { event in
        event.scope == scope
          && event.changedPaths.contains(file.path)
          && [.removed, .rescan, .unknown].contains(event.kind)
      },
      after: beforeRemove,
      count: 1,
      timeout: .seconds(5)
    )

    let rootSnapshot = await collector.snapshot()
    XCTAssertFalse(created.isEmpty, rootSnapshot)
    XCTAssertFalse(changed.isEmpty, rootSnapshot)
    XCTAssertFalse(removed.isEmpty, rootSnapshot)
  }

  func testPreviewWatcherEmitsModifyDeleteAndRecreateThroughRecoveryRoot() async throws {
    try requireRealWatcherSmoke()
    let root = try temporaryDirectory()
    defer { Self.removeSmokeDirectory(root) }
    let nested = root.appendingPathComponent("Nested", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let file = nested.appendingPathComponent("preview.txt")
    let sibling = nested.appendingPathComponent("sibling.txt")
    try "start".write(to: file, atomically: true, encoding: .utf8)
    try "sibling".write(to: sibling, atomically: true, encoding: .utf8)
    let service = LocalFileWatchService()
    let scope = try LocalFileWatchScope.previewPane(
      workspaceID: WorkspaceID("workspace"),
      workspaceTabID: WorkspaceTabID("tab"),
      paneID: PaneContentID("preview-pane"),
      context: FilePreviewPaneContext(
        location: try LocalFileLocation(path: file.path, rootPath: root.path)
      ),
      recoveryRootPath: root.path
    )
    let subscription = await service.startWatching(scope)
    defer { subscription.stop() }
    let collector = WatchItemCollector(subscription.items)

    try await Task.sleep(for: .milliseconds(300))
    let beforeSibling = await collector.eventCount()
    let beforeSiblingFailures = await collector.failureCount()
    try "changed sibling".write(to: sibling, atomically: true, encoding: .utf8)
    let siblingEvents = await collector.events(
      after: beforeSibling,
      timeout: .milliseconds(400)
    )
    let afterSiblingFailures = await collector.failureCount()
    let siblingSnapshot = await collector.snapshot()
    XCTAssertEqual(afterSiblingFailures, beforeSiblingFailures)
    XCTAssertFalse(
      siblingEvents.contains { $0.changedPaths.contains(sibling.path) },
      siblingSnapshot
    )

    let beforeModify = await collector.eventCount()
    try "modified".write(to: file, atomically: true, encoding: .utf8)
    let modified = await collector.events(
      matching: {
        $0.scope == scope
          && $0.changedPaths.contains(file.path)
          && [.changed, .rescan, .unknown].contains($0.kind)
      },
      after: beforeModify,
      count: 1,
      timeout: .seconds(5)
    )
    let beforeRemove = await collector.eventCount()
    try FileManager.default.removeItem(at: file)
    let removed = await collector.events(
      matching: {
        $0.scope == scope
          && $0.changedPaths.contains(file.path)
          && [.removed, .rescan, .unknown].contains($0.kind)
      },
      after: beforeRemove,
      count: 1,
      timeout: .seconds(5)
    )
    let beforeRecreate = await collector.eventCount()
    try "recreated".write(to: file, atomically: true, encoding: .utf8)
    let recreated = await collector.events(
      matching: {
        $0.scope == scope
          && $0.changedPaths.contains(file.path)
          && [.created, .changed, .rescan, .unknown].contains($0.kind)
      },
      after: beforeRecreate,
      count: 1,
      timeout: .seconds(5)
    )

    let previewSnapshot = await collector.snapshot()
    XCTAssertFalse(modified.isEmpty, previewSnapshot)
    XCTAssertFalse(removed.isEmpty, previewSnapshot)
    XCTAssertFalse(recreated.isEmpty, previewSnapshot)
  }

  private func requireRealWatcherSmoke() throws {
    guard ProcessInfo.processInfo.environment["IBUDO_REAL_FILE_WATCHER_SMOKE"] == "1" else {
      throw XCTSkip("IBUDO_REAL_FILE_WATCHER_SMOKE=1 is not set")
    }
  }

  private func temporaryDirectory() throws -> URL {
    let base = Self.smokeBaseDirectory()
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let directory =
      base
      .appendingPathComponent("ibudo-file-watch-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private static func smokeBaseDirectory() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent(".ibudo-file-watch-smoke", isDirectory: true)
  }

  private static func removeSmokeDirectory(_ directory: URL) {
    try? FileManager.default.removeItem(at: directory)

    smokeDirectoryLock.lock()
    defer { smokeDirectoryLock.unlock() }

    let base = smokeBaseDirectory()
    let contents =
      (try? FileManager.default.contentsOfDirectory(
        at: base,
        includingPropertiesForKeys: nil
      )) ?? []
    if contents.isEmpty {
      try? FileManager.default.removeItem(at: base)
    }
  }
}

private actor WatchItemCollector {
  private var events: [LocalFileWatchEvent] = []
  private var failures: [LocalFileWatchFailure] = []

  init(_ stream: AsyncStream<LocalFileWatchItem>) {
    Task {
      for await item in stream {
        switch item {
        case .event(let event):
          await append(event)
        case .failure(let failure):
          await append(failure)
        }
      }
    }
  }

  func events(
    after startIndex: Int = 0,
    timeout: Duration
  ) async -> [LocalFileWatchEvent] {
    try? await Task.sleep(for: timeout)
    return Array(events.dropFirst(startIndex))
  }

  func events(
    matching predicate: @escaping @Sendable (LocalFileWatchEvent) -> Bool,
    after startIndex: Int = 0,
    count: Int,
    timeout: Duration
  ) async -> [LocalFileWatchEvent] {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
      let matches = Array(events.dropFirst(startIndex)).filter(predicate)
      if matches.count >= count {
        return Array(matches.prefix(count))
      }
      try? await Task.sleep(for: .milliseconds(50))
    }

    return Array(Array(events.dropFirst(startIndex)).filter(predicate).prefix(count))
  }

  func eventCount() -> Int {
    events.count
  }

  func failureCount() -> Int {
    failures.count
  }

  func snapshot() -> String {
    let eventSummary = events.map { event in
      "\(event.kind.rawValue):\(event.changedPaths.joined(separator: ","))"
    }.joined(separator: " | ")
    let failureSummary = failures.map { failure in
      "\(failure.reason.rawValue):\(failure.diagnosticCode):\(failure.message)"
    }.joined(separator: " | ")
    return "events=[\(eventSummary)] failures=[\(failureSummary)]"
  }

  private func append(_ event: LocalFileWatchEvent) {
    events.append(event)
  }

  private func append(_ failure: LocalFileWatchFailure) {
    failures.append(failure)
  }
}
