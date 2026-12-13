import CoreServices
import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@Suite("LocalFileWatchServiceSwiftPMTests")
struct LocalFileWatchServiceSwiftPMTests {
  @Test
  func fakeStreamEmitsEventsAndFailuresWithoutLoadingFiles() async throws {
    let scope = try Self.treeScope(rootPath: "/tmp/ibudo-watch")
    let source = FakeLocalFileWatchSource()
    let service = LocalFileWatchService(source: source)
    let subscription = await service.startWatching(scope)
    let collector = StreamCollector(subscription.items)

    try await source.emitEvent(scope: scope, kind: .created, paths: ["/tmp/ibudo-watch/file.txt"])
    await source.emitFailure(
      scope: scope,
      reason: .streamFailed,
      diagnosticCode: "fake.stream_failed",
      message: "stream failed"
    )

    let items = await collector.prefix(2)
    subscription.stop()

    #expect(items.first?.event?.kind == .created)
    #expect(items.first?.event?.changedPaths == ["/tmp/ibudo-watch/file.txt"])
    #expect(items.last?.failure?.reason == .streamFailed)
  }

  @Test
  func invalidPathReturnsFailureItem() async throws {
    let scope = try Self.treeScope(rootPath: "/tmp/ibudo-watch")
    let source = FakeLocalFileWatchSource()
    let service = LocalFileWatchService(source: source)
    let subscription = await service.startWatching(scope)
    let collector = StreamCollector(subscription.items)

    try await source.emitEvent(scope: scope, kind: .changed, paths: ["/tmp/outside.txt"])

    let item = try #require(await collector.first())
    subscription.stop()

    #expect(item.failure?.reason == .streamFailed)
    #expect(item.failure?.diagnosticCode == "file_watch.event_invalid_path")
  }

  @Test
  func stopIsIdempotentAndFinishesStream() async throws {
    let scope = try Self.treeScope(rootPath: "/tmp/ibudo-watch")
    let source = FakeLocalFileWatchSource()
    let service = LocalFileWatchService(source: source)
    let subscription = await service.startWatching(scope)
    let collector = StreamCollector(subscription.items)

    subscription.stop()
    subscription.stop()

    #expect(await collector.finished())
    // The fake records the source stop from an unstructured task after the consumer task is cancelled.
    let deadline = ContinuousClock.now + .seconds(5)
    while await source.stopCount == 0, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await source.stopCount == 1)
  }

  @Test
  func productionSourceRoutesTreeAndPreviewScopesToDifferentWatcherSources() async throws {
    let treeScope = try Self.treeScope(rootPath: "/tmp/ibudo-watch")
    let previewScope = try Self.previewScope(
      path: "/tmp/ibudo-watch/Nested/preview.txt",
      recoveryRoot: "/tmp/ibudo-watch/Nested"
    )
    let treeSource = RecordingLocalFileWatchSource()
    let previewSource = RecordingLocalFileWatchSource()
    let source = ProductionLocalFileWatchSource(
      treeSource: treeSource,
      previewSource: previewSource
    )
    let service = LocalFileWatchService(source: source)

    let treeSubscription = await service.startWatching(treeScope)
    let previewSubscription = await service.startWatching(previewScope)
    treeSubscription.stop()
    previewSubscription.stop()

    #expect(await treeSource.scopes() == [treeScope])
    #expect(await previewSource.scopes() == [previewScope])
  }

  @Test
  func fseventsRenameFlagsMapToUnknownEventKind() {
    let flags = FSEventStreamEventFlags(kFSEventStreamEventFlagItemRenamed)

    #expect(FSEventsLocalFileWatchSource.kind(from: flags) == .unknown)
  }

  @Test
  func oneCallbackBecomesOneEventPerKindWithDuplicatePathsDropped() throws {
    let scope = try Self.treeScope(rootPath: "/tmp/project")
    let modified = FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified)
    let created = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated)

    let items = FSEventsLocalFileWatchSource.batchedItems(
      scope: scope,
      events: [
        ("/tmp/project/a.swift", modified), ("/tmp/project/a.swift", modified),
        ("/tmp/project/b.swift", modified), ("/tmp/project/new.swift", created),
        ("/tmp/project/a.swift", modified | FSEventStreamEventFlags(kFSEventStreamEventFlagItemInodeMetaMod)),
        ("/elsewhere/c.swift", modified),
      ])

    #expect(items.map(Self.summary) == [
      "changed:/tmp/project/a.swift,/tmp/project/b.swift", "created:/tmp/project/new.swift",
    ])
  }

  @Test
  func aRescanFlagMakesTheOtherKindsRedundant() throws {
    let scope = try Self.treeScope(rootPath: "/tmp/project")

    let items = FSEventsLocalFileWatchSource.batchedItems(
      scope: scope,
      events: [
        ("/tmp/project/a.swift", FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified)),
        ("/tmp/project", FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)),
      ])

    #expect(items.map(Self.summary) == ["rescan:/tmp/project"])
  }

  @Test
  func aStormOfPathsCollapsesToOneRootRescan() throws {
    let scope = try Self.treeScope(rootPath: "/tmp/project")
    let created = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated)
    let storm = (0...FSEventsLocalFileWatchSource.maximumBatchPaths).map {
      ("/tmp/project/dir/file-\($0).o", created)
    }

    let items = FSEventsLocalFileWatchSource.batchedItems(scope: scope, events: storm)

    #expect(items.map(Self.summary) == ["rescan:/tmp/project"])
    let atTheLimit = FSEventsLocalFileWatchSource.batchedItems(
      scope: scope, events: Array(storm.dropLast()))
    #expect(atTheLimit.map(Self.summary) == ["created:" + storm.dropLast().map(\.0).joined(separator: ",")])
  }

  @Test
  func gitObjectAndLogChurnIsIgnoredButHeadAndRefsAreNot() throws {
    let scope = try Self.treeScope(rootPath: "/tmp/project")
    let modified = FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified)

    let items = FSEventsLocalFileWatchSource.batchedItems(
      scope: scope,
      events: [
        "/tmp/project/.git/objects", "/tmp/project/.git/objects/ab/cdef", "/tmp/project/.git/logs/HEAD",
        "/tmp/project/sub/.git/objects/pack/pack-1.pack", "/tmp/project/.git/HEAD",
        "/tmp/project/.git/refs/heads/main", "/tmp/project/.git/objects-extra", "/tmp/project/objects/x",
      ].map { ($0, modified) })

    #expect(items.map(Self.summary) == [
      "changed:/tmp/project/.git/HEAD,/tmp/project/.git/refs/heads/main,"
        + "/tmp/project/.git/objects-extra,/tmp/project/objects/x"
    ])
  }

  private static func summary(_ item: LocalFileWatchSourceItem) -> String {
    guard case .rawEvent(_, let kind, let paths, _) = item else { return "failure" }
    return "\(kind.rawValue):" + paths.joined(separator: ",")
  }

  @Test
  func diagnosticsRedactAndBoundPaths() throws {
    let scope = try Self.treeScope(
      rootPath: "/tmp/password=secret-token/" + String(repeating: "a", count: 400)
    )
    let failure = LocalFileWatchFailure(
      scope: scope,
      reason: .startFailed,
      diagnosticCode: "file_watch.start_failed",
      message: "password=secret-message " + String(repeating: "b", count: 400)
    )

    let diagnostics = FileWatchDiagnostics(failure: failure)

    #expect(diagnostics.rootPath.count <= LocalFileTreeDiagnostics.maxPathLength)
    #expect(diagnostics.message.count <= FileWatchDiagnostics.maxMessageLength)
    #expect(diagnostics.rootPath.contains("secret-token") == false)
    #expect(diagnostics.message.contains("secret-message") == false)
    #expect(diagnostics.traceMetadata()["reason"] == "startFailed")
  }

  private static func treeScope(rootPath: String) throws -> LocalFileWatchScope {
    try .treeRoot(
      workspaceID: WorkspaceID("workspace"),
      workspaceTabID: WorkspaceTabID("tab"),
      rootPath: rootPath,
      sourcePaneContentID: PaneContentID("pane")
    )
  }

  private static func previewScope(path: String, recoveryRoot: String) throws -> LocalFileWatchScope {
    try .previewPane(
      workspaceID: WorkspaceID("workspace"),
      workspaceTabID: WorkspaceTabID("tab"),
      paneID: PaneContentID("preview-pane"),
      context: FilePreviewPaneContext(
        location: try LocalFileLocation(path: path, rootPath: recoveryRoot)
      ),
      recoveryRootPath: recoveryRoot
    )
  }
}

private actor FakeLocalFileWatchSource: LocalFileWatchSource {
  private var continuation: AsyncStream<LocalFileWatchSourceItem>.Continuation?
  private(set) var stopCount = 0

  func stream(for scope: LocalFileWatchScope) async -> AsyncStream<LocalFileWatchSourceItem> {
    AsyncStream { continuation in
      self.continuation = continuation
      continuation.onTermination = { _ in
        Task { await self.recordStop() }
      }
    }
  }

  func emitEvent(
    scope: LocalFileWatchScope,
    kind: LocalFileWatchEventKind,
    paths: [String]
  ) async throws {
    continuation?.yield(.rawEvent(scope: scope, kind: kind, changedPaths: paths))
  }

  func emitFailure(
    scope: LocalFileWatchScope,
    reason: LocalFileWatchFailureReason,
    diagnosticCode: String,
    message: String
  ) {
    continuation?.yield(.failure(LocalFileWatchFailure(
      scope: scope,
      reason: reason,
      diagnosticCode: diagnosticCode,
      message: message
    )))
  }

  private func recordStop() {
    stopCount += 1
  }
}

private actor RecordingLocalFileWatchSource: LocalFileWatchSource {
  private var recordedScopes: [LocalFileWatchScope] = []

  func stream(for scope: LocalFileWatchScope) async -> AsyncStream<LocalFileWatchSourceItem> {
    recordedScopes.append(scope)
    return AsyncStream { continuation in
      continuation.finish()
    }
  }

  func scopes() -> [LocalFileWatchScope] {
    recordedScopes
  }
}

private actor StreamCollector {
  private var items: [LocalFileWatchItem] = []
  private var isFinished = false
  private var itemWaiters: [(Int, CheckedContinuation<[LocalFileWatchItem], Never>)] = []
  private var finishWaiters: [CheckedContinuation<Bool, Never>] = []

  init(_ stream: AsyncStream<LocalFileWatchItem>) {
    Task {
      for await item in stream {
        await append(item)
      }
      await finish()
    }
  }

  func first() async -> LocalFileWatchItem? {
    await prefix(1).first
  }

  func prefix(_ count: Int) async -> [LocalFileWatchItem] {
    guard items.count < count, isFinished == false else {
      return Array(items.prefix(count))
    }

    return await withCheckedContinuation { continuation in
      itemWaiters.append((count, continuation))
    }
  }

  func finished() async -> Bool {
    guard isFinished == false else {
      return true
    }

    return await withCheckedContinuation { continuation in
      finishWaiters.append(continuation)
    }
  }

  private func append(_ item: LocalFileWatchItem) {
    items.append(item)
    resumeReadyItemWaiters()
  }

  private func finish() {
    isFinished = true
    resumeReadyItemWaiters()
    let waiters = finishWaiters
    finishWaiters.removeAll()
    waiters.forEach { $0.resume(returning: true) }
  }

  private func resumeReadyItemWaiters() {
    let ready = itemWaiters.filter { items.count >= $0.0 || isFinished }
    itemWaiters.removeAll { items.count >= $0.0 || isFinished }
    ready.forEach { waiter in
      waiter.1.resume(returning: Array(items.prefix(waiter.0)))
    }
  }
}

private extension LocalFileWatchItem {
  var event: LocalFileWatchEvent? {
    guard case .event(let event) = self else {
      return nil
    }
    return event
  }

  var failure: LocalFileWatchFailure? {
    guard case .failure(let failure) = self else {
      return nil
    }
    return failure
  }
}
