import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

@Suite("FileWatchCoalescerSwiftPMTests")
struct FileWatchCoalescerSwiftPMTests {
  @Test
  func coalescesMultipleEventsPerKeyIntoOneRefreshPerWindow() async throws {
    let scheduler = ManualFileWatchScheduler()
    let recorder = RefreshRecorder()
    let coalescer = FileWatchCoalescer(
      throttle: .milliseconds(275),
      scheduler: scheduler,
      refresh: { key, event in
        await recorder.record(key: key, event: event)
      }
    )
    let key = try Self.treeKey(directoryPath: "/tmp/root")

    let first = try Self.event(path: "/tmp/root/a.txt")
    let latest = try Self.event(path: "/tmp/root/b.txt")
    #expect(await coalescer.submit(key: key, event: first) == nil)
    #expect(await coalescer.submit(key: key, event: latest) == first)

    #expect(await recorder.records.isEmpty)
    await scheduler.advance()
    await coalescer.drain(key)

    let records = await recorder.records
    #expect(records.map(\.key) == [key])
    #expect(records.first?.event.changedPaths == ["/tmp/root/b.txt"])
  }

  @Test
  func sustainedStormDoesNotWaitForQuietFilesystem() async throws {
    let scheduler = ManualFileWatchScheduler()
    let recorder = RefreshRecorder()
    let coalescer = FileWatchCoalescer(
      throttle: .milliseconds(250),
      scheduler: scheduler,
      refresh: { key, event in
        await recorder.record(key: key, event: event)
      }
    )
    let key = try Self.treeKey(directoryPath: "/tmp/root")

    await coalescer.submit(key: key, event: try Self.event(path: "/tmp/root/a.txt"))
    await coalescer.submit(key: key, event: try Self.event(path: "/tmp/root/b.txt"))
    await scheduler.advance()
    await coalescer.drain(key)
    await coalescer.submit(key: key, event: try Self.event(path: "/tmp/root/c.txt"))
    await scheduler.advance()
    await coalescer.drain(key)

    #expect(
      await recorder.records.map(\.event.changedPaths) == [
        ["/tmp/root/b.txt"],
        ["/tmp/root/c.txt"],
      ])
  }

  @Test
  func activeRefreshMergesLatestPendingEventAndRunsOnceAfterCompletion() async throws {
    let scheduler = ManualFileWatchScheduler()
    let gate = RefreshGate()
    let coalescer = FileWatchCoalescer(
      throttle: .milliseconds(250),
      scheduler: scheduler,
      refresh: { key, event in
        await gate.recordAndWait(key: key, event: event)
      }
    )
    let key = try Self.treeKey(directoryPath: "/tmp/root")

    await coalescer.submit(key: key, event: try Self.event(path: "/tmp/root/a.txt"))
    await scheduler.advance()
    await gate.waitForRecordCount(1)
    let pending = try Self.event(path: "/tmp/root/b.txt")
    let latest = try Self.event(path: "/tmp/root/c.txt")
    #expect(await coalescer.submit(key: key, event: pending) == nil)
    #expect(await coalescer.submit(key: key, event: latest) == pending)

    #expect(await gate.records.map(\.event.changedPaths) == [["/tmp/root/a.txt"]])
    await gate.releaseOne()
    await scheduler.advance()
    await coalescer.drain(key)

    #expect(
      await gate.records.map(\.event.changedPaths) == [
        ["/tmp/root/a.txt"],
        ["/tmp/root/c.txt"],
      ])
  }

  @Test
  func distinctKeysDoNotBlockEachOther() async throws {
    let scheduler = ManualFileWatchScheduler()
    let recorder = RefreshRecorder()
    let coalescer = FileWatchCoalescer(
      throttle: .milliseconds(250),
      scheduler: scheduler,
      refresh: { key, event in
        await recorder.record(key: key, event: event)
      }
    )
    let first = try Self.treeKey(directoryPath: "/tmp/root")
    let second = try Self.treeKey(directoryPath: "/tmp/root/sub")

    #expect(
      await coalescer.submit(key: first, event: try Self.event(path: "/tmp/root/a.txt")) == nil)
    #expect(
      await coalescer.submit(key: second, event: try Self.event(path: "/tmp/root/sub/b.txt")) == nil
    )
    await scheduler.advance()
    await coalescer.drain(first)
    await coalescer.drain(second)

    #expect(Set(await recorder.records.map(\.key)) == [first, second])
  }

  private static func treeKey(directoryPath: String) throws -> FileWatchRefreshKey {
    try .treeDirectory(
      FileWatchTreeRefreshKey(
        workspaceID: WorkspaceID("workspace"),
        workspaceTabID: WorkspaceTabID("tab"),
        panelMode: .files,
        rootPath: "/tmp/root",
        directoryPath: directoryPath,
        sourcePaneContentID: PaneContentID("pane")
      ))
  }

  private static func event(path: String) throws -> LocalFileWatchEvent {
    try LocalFileWatchEvent(
      scope: .treeRoot(
        workspaceID: WorkspaceID("workspace"),
        workspaceTabID: WorkspaceTabID("tab"),
        rootPath: "/tmp/root",
        sourcePaneContentID: PaneContentID("pane")
      ),
      kind: .changed,
      changedPaths: [path],
      generation: .initial
    )
  }
}

private actor RefreshRecorder {
  private(set) var records: [(key: FileWatchRefreshKey, event: LocalFileWatchEvent)] = []

  func record(key: FileWatchRefreshKey, event: LocalFileWatchEvent) {
    records.append((key: key, event: event))
  }
}

private actor RefreshGate {
  private(set) var records: [(key: FileWatchRefreshKey, event: LocalFileWatchEvent)] = []
  private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []
  private var releaseContinuations: [CheckedContinuation<Void, Never>] = []

  func recordAndWait(key: FileWatchRefreshKey, event: LocalFileWatchEvent) async {
    records.append((key: key, event: event))
    let shouldWait = records.count == 1
    resumeReadyWaiters()
    guard shouldWait else {
      return
    }
    await withCheckedContinuation { continuation in
      releaseContinuations.append(continuation)
    }
  }

  func waitForRecordCount(_ count: Int) async {
    guard records.count < count else {
      return
    }

    await withCheckedContinuation { continuation in
      waiters.append((count, continuation))
    }
  }

  func releaseOne() {
    releaseContinuations.removeFirst().resume()
  }

  private func resumeReadyWaiters() {
    let ready = waiters.filter { records.count >= $0.0 }
    waiters.removeAll { records.count >= $0.0 }
    ready.forEach { $0.1.resume() }
  }
}
