import CoreServices
import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@Suite("GitRepositoryWatchServiceSwiftPMTests")
struct GitRepositoryWatchServiceSwiftPMTests {
  @Test
  func preservesDetailedFlagsAndRoutesLogicalRoles() async throws {
    let source = FakeGitRepositoryWatchSource()
    let subscription = await Self.service(source: source).startWatching(Self.layout)
    let collector = GitWatchItemCollector(subscription.items)

    await source.emit(path: "/tmp/repository/file.txt", flags: [.itemCreated, .itemModified])
    await source.emit(path: "/tmp/repository/.git/index", flags: [.itemRemoved])

    let items = await collector.prefix(2)
    subscription.stop()

    #expect(items[0].event?.roles == [.worktree])
    #expect(items[0].event?.flags == [.itemCreated, .itemModified])
    #expect(items[0].event?.signals == [.worktreeContent(.created), .worktreeContent(.changed)])
    #expect(items[1].event?.roles == [.worktree, .index])
    #expect(items[1].event?.signals.contains(.indexReplacement) == true)
  }

  @Test
  func preservesDroppedRootChangedAndUnknownFlags() async throws {
    let source = FakeGitRepositoryWatchSource()
    let subscription = await Self.service(source: source).startWatching(Self.layout)
    let collector = GitWatchItemCollector(subscription.items)

    await source.emit(
      path: "/tmp/repository",
      flags: [.mustScanSubdirectories, .userDropped, .rootChanged, .unknown]
    )

    let item = try #require(await collector.first())
    subscription.stop()

    #expect(item.event?.signals.contains(.droppedDetail) == true)
    #expect(item.event?.signals.contains(.rootChanged) == true)
    #expect(item.event?.signals.contains(.unknown) == true)
  }

  @Test
  func deleteAndRecreateKeepReplacementSignalsObservable() async throws {
    let source = FakeGitRepositoryWatchSource()
    let subscription = await Self.service(source: source).startWatching(Self.layout)
    let collector = GitWatchItemCollector(subscription.items)

    await source.emit(path: "/tmp/repository/.git/index", flags: [.itemRemoved])
    await source.emit(path: "/tmp/repository/.git/index", flags: [.itemCreated])

    let items = await collector.prefix(2)
    subscription.stop()

    #expect(items[0].event?.flags == [.itemRemoved])
    #expect(items[0].event?.signals.contains(.indexReplacement) == true)
    #expect(items[1].event?.flags == [.itemCreated])
    #expect(items[1].event?.signals.contains(.indexReplacement) == true)
  }

  @Test
  func oneBatchDropsEventsWhoseSignalsWereAlreadyProduced() async throws {
    let source = FakeGitRepositoryWatchSource()
    let subscription = await Self.service(source: source).startWatching(Self.layout)
    let collector = GitWatchItemCollector(subscription.items)

    var batch = (0..<300).map {
      GitRepositoryRawWatchEntry(path: "/tmp/repository/src/file-\($0).swift", flags: [.itemModified])
    }
    batch.append(GitRepositoryRawWatchEntry(path: "/tmp/repository/.git/index", flags: [.itemCreated]))
    batch.append(GitRepositoryRawWatchEntry(path: "/tmp/repository/new.swift", flags: [.itemCreated]))
    await source.emit(batch: batch)
    await source.emit(path: "/tmp/repository/after.swift", flags: [.itemModified])

    let items = await collector.prefix(3)
    subscription.stop()

    // `new.swift` repeats the created signal the index entry already produced.
    #expect(items.compactMap { $0.event?.path } == [
      "/tmp/repository/src/file-0.swift", "/tmp/repository/.git/index", "/tmp/repository/after.swift",
    ])
    #expect(items[1].event?.signals.contains(.indexReplacement) == true)
    // A later callback starts afresh.
    #expect(items[2].event?.signals == [.worktreeContent(.changed)])
  }

  @Test
  func objectAndReflogChurnProducesNoEventsButHeadAndRefsDo() async throws {
    let source = FakeGitRepositoryWatchSource()
    let subscription = await Self.service(source: source).startWatching(Self.layout)
    let collector = GitWatchItemCollector(subscription.items)

    await source.emit(batch: [
      GitRepositoryRawWatchEntry(path: "/tmp/repository/.git/objects", flags: [.itemModified]),
      GitRepositoryRawWatchEntry(path: "/tmp/repository/.git/objects/ab/cdef", flags: [.itemCreated]),
      GitRepositoryRawWatchEntry(path: "/tmp/repository/.git/logs/HEAD", flags: [.itemModified]),
      GitRepositoryRawWatchEntry(path: "/tmp/repository/.git/HEAD", flags: [.itemModified]),
      GitRepositoryRawWatchEntry(path: "/tmp/repository/.git/refs/heads/main", flags: [.itemModified]),
    ])
    await source.emit(path: "/tmp/repository/.git/objects/ff/0001", flags: [.itemCreated])
    await source.emit(path: "/tmp/repository/marker.txt", flags: [.itemModified])

    let items = await collector.prefix(3)
    subscription.stop()

    #expect(items.compactMap { $0.event?.path } == [
      "/tmp/repository/.git/HEAD", "/tmp/repository/.git/refs/heads/main",
      "/tmp/repository/marker.txt",
    ])
  }

  @Test
  func surfacesFailureFinishCancellationAndIdempotentStop() async throws {
    let source = FakeGitRepositoryWatchSource()
    let subscription = await Self.service(source: source).startWatching(Self.layout)
    let collector = GitWatchItemCollector(subscription.items)

    await source.fail("failed")
    let terminalItems = await collector.prefix(2)
    #expect(terminalItems.map(\.signal) == [.failure("failed"), .streamFinished])

    subscription.stop()
    subscription.stop()
    #expect(await collector.finished())
    #expect(await source.stopCount == 1)
  }

  @Test
  func sourceFinishFinishesSubscription() async throws {
    let source = FakeGitRepositoryWatchSource()
    let subscription = await Self.service(source: source).startWatching(Self.layout)
    let collector = GitWatchItemCollector(subscription.items)

    await source.finish()

    let terminal = try #require(await collector.first())
    #expect(terminal.signal == .streamFinished)
    #expect(await collector.finished())
    subscription.stop()
    #expect(await source.stopCount == 1)
  }

  @Test
  func consumerCancellationStopsSource() async throws {
    let source = FakeGitRepositoryWatchSource()
    let subscription = await Self.service(source: source).startWatching(Self.layout)
    let consumer = Task {
      for await _ in subscription.items {}
    }

    consumer.cancel()
    await consumer.value

    #expect(await source.waitForStop(timeout: .seconds(1)))
    #expect(await source.stopCount == 1)
  }

  @Test
  func sourceReceivesDeduplicatedPhysicalLayout() async throws {
    let source = FakeGitRepositoryWatchSource()
    let layout = try GitRepositoryWatchLayout(
      repositoryID: GitRepositoryID(root: "/tmp/repository"),
      worktreeRoot: "/tmp/repository",
      worktreeGitDirectory: "/tmp/repository/.git",
      commonGitDirectory: "/tmp/repository/.git",
      indexPath: "/tmp/repository/.git/admin",
      headPath: "/tmp/repository/.git/admin",
      refsDirectory: "/tmp/repository/.git/refs",
      packedRefsPath: "/tmp/repository/.git/packed-refs",
      stashRefPath: "/tmp/repository/.git/refs/stash"
    )

    let subscription = await Self.service(source: source).startWatching(layout)
    subscription.stop()

    #expect(await source.layouts.first?.watchSources.count == 5)
    #expect(await source.layouts.first?.watchSources.first { $0.path.hasSuffix("/admin") }?.roles
      == [.index, .head])
  }

  @Test
  func productionSourceUsesOnlyDeduplicatedDirectoryRoots() throws {
    let container = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-git-watch-roots-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: container) }
    let worktree = container.appendingPathComponent("worktree", isDirectory: true)
    let worktreeGit = container.appendingPathComponent("admin/worktrees/linked", isDirectory: true)
    let commonGit = container.appendingPathComponent("admin", isDirectory: true)
    try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: worktreeGit, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: commonGit.appendingPathComponent("refs", isDirectory: true),
      withIntermediateDirectories: true
    )
    try Data().write(to: worktreeGit.appendingPathComponent("index"))
    try Data().write(to: worktreeGit.appendingPathComponent("HEAD"))
    try Data().write(to: commonGit.appendingPathComponent("packed-refs"))
    let layout = try GitRepositoryWatchLayout(
      repositoryID: GitRepositoryID(root: worktree.path),
      worktreeRoot: GitRepositoryID(root: worktree.path).root,
      worktreeGitDirectory: worktreeGit.path,
      commonGitDirectory: commonGit.path,
      indexPath: worktreeGit.appendingPathComponent("index").path,
      headPath: worktreeGit.appendingPathComponent("HEAD").path,
      refsDirectory: commonGit.appendingPathComponent("refs").path,
      packedRefsPath: commonGit.appendingPathComponent("packed-refs").path,
      stashRefPath: commonGit.appendingPathComponent("refs/stash").path
    )

    let roots = try FSEventsGitRepositoryWatchSource.physicalWatchDirectories(for: layout)

    #expect(roots.count == 2)
    for root in roots {
      var isDirectory: ObjCBool = false
      #expect(FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory))
      #expect(isDirectory.boolValue)
    }
    #expect(roots.contains(layout.indexPath) == false)
    #expect(roots.contains(layout.headPath) == false)
    #expect(roots.contains(layout.packedRefsPath) == false)
  }

  @Test
  func failedFSEventsStartCleansUpWithoutStoppingOrRetainingRegistration() async throws {
    let fixture = try GitWatchDirectoryLayoutFixture()
    defer { fixture.remove() }
    let lifecycle = FailingStartGitRepositoryFSEventStreamLifecycle()
    let source = FSEventsGitRepositoryWatchSource(lifecycle: lifecycle)
    let service = GitRepositoryWatchService(
      source: source,
      validator: AcceptingGitRepositoryWatchLayoutValidator()
    )
    let subscription = await service.startWatching(fixture.layout)
    let collector = GitWatchItemCollector(subscription.items)

    let items = await collector.prefix(2)

    #expect(
      subscription.startOutcome
        == .failed(diagnosticCode: "git_watch_fsevents_start_failed")
    )
    #expect(items.map(\.signal) == [
      .failure("Unable to start Git FSEvents stream"),
      .streamFinished,
    ])
    #expect(lifecycle.startCount == 1)
    #expect(lifecycle.stopCount == 0)
    #expect(lifecycle.invalidateCount == 1)
    #expect(lifecycle.releaseCount == 1)
    #expect(await source.waitForNoActiveWatchers(timeout: .seconds(1)))
    subscription.stop()
  }

  @Test
  func watcherStaysAliveUntilItsStreamIsReleased() async throws {
    let fixture = try GitWatchDirectoryLayoutFixture()
    defer { fixture.remove() }
    let lifecycle = HoldingGitRepositoryFSEventStreamLifecycle()
    let events = AsyncStream<GitRepositoryRawWatchItem>.makeStream()
    weak var weakWatcher: GitRepositoryFSEventsWatcher?
    do {
      let watcher = try GitRepositoryFSEventsWatcher(
        layout: fixture.layout,
        continuation: events.continuation,
        lifecycle: lifecycle
      )
      weakWatcher = watcher
      guard case .started = watcher.start() else {
        Issue.record("watcher did not start")
        return
      }
      watcher.stop()
      watcher.deliver(path: "/late", flags: [.itemModified])
    }

    // Callbacks queued on the stream's dispatch queue can still fire here.
    #expect(weakWatcher != nil)
    #expect(await events.stream.reduce(into: []) { $0.append($1) } == [])

    lifecycle.releaseHeldStream()
    // FSEvents deallocates the stream, and releases its context, asynchronously.
    let deadline = ContinuousClock.now + .seconds(2)
    while weakWatcher != nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(2))
    }
    #expect(weakWatcher == nil)
  }

  @Test
  func rejectedValidationOpensNoSourceAndReturnsTerminalSignals() async throws {
    let source = FakeGitRepositoryWatchSource()
    let service = GitRepositoryWatchService(
      source: source,
      validator: RejectingGitRepositoryWatchLayoutValidator()
    )
    let subscription = await service.startWatching(Self.layout)
    let collector = GitWatchItemCollector(subscription.items)

    let items = await collector.prefix(2)

    #expect(
      subscription.startOutcome
        == .failed(diagnosticCode: "git_watch_layout_validation_failed")
    )
    #expect(items.map(\.signal) == [
      .failure("Git repository watch layout validation failed"),
      .streamFinished,
    ])
    #expect(await source.layouts.isEmpty)
    #expect(await source.stopCount == 0)
  }

  private static func service(
    source: FakeGitRepositoryWatchSource
  ) -> GitRepositoryWatchService {
    GitRepositoryWatchService(
      source: source,
      validator: AcceptingGitRepositoryWatchLayoutValidator()
    )
  }

  private static let layout = try! GitRepositoryWatchLayout(
    repositoryID: GitRepositoryID(root: "/tmp/repository"),
    worktreeRoot: "/tmp/repository",
    worktreeGitDirectory: "/tmp/repository/.git",
    commonGitDirectory: "/tmp/repository/.git",
    indexPath: "/tmp/repository/.git/index",
    headPath: "/tmp/repository/.git/HEAD",
    refsDirectory: "/tmp/repository/.git/refs",
    packedRefsPath: "/tmp/repository/.git/packed-refs",
    stashRefPath: "/tmp/repository/.git/refs/stash"
  )
}

private final class FailingStartGitRepositoryFSEventStreamLifecycle:
  GitRepositoryFSEventStreamLifecycle, @unchecked Sendable
{
  private let lock = NSLock()
  private var counts = (start: 0, stop: 0, invalidate: 0, release: 0)

  var startCount: Int { withLock { counts.start } }
  var stopCount: Int { withLock { counts.stop } }
  var invalidateCount: Int { withLock { counts.invalidate } }
  var releaseCount: Int { withLock { counts.release } }

  func start(_ stream: FSEventStreamRef) -> Bool {
    withLock { counts.start += 1 }
    return false
  }

  func stop(_ stream: FSEventStreamRef) {
    withLock { counts.stop += 1 }
    FSEventStreamStop(stream)
  }

  func invalidate(_ stream: FSEventStreamRef) {
    withLock { counts.invalidate += 1 }
    FSEventStreamInvalidate(stream)
  }

  func release(_ stream: FSEventStreamRef) {
    withLock { counts.release += 1 }
    FSEventStreamRelease(stream)
  }

  private func withLock<T>(_ body: () -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return body()
  }
}

/// Never starts the stream and keeps it alive on `release` so a test decides when it dies.
private final class HoldingGitRepositoryFSEventStreamLifecycle:
  GitRepositoryFSEventStreamLifecycle, @unchecked Sendable
{
  private let lock = NSLock()
  private var heldStream: FSEventStreamRef?

  func start(_ stream: FSEventStreamRef) -> Bool { true }

  func stop(_ stream: FSEventStreamRef) {}

  func invalidate(_ stream: FSEventStreamRef) {
    FSEventStreamInvalidate(stream)
  }

  func release(_ stream: FSEventStreamRef) {
    lock.lock()
    heldStream = stream
    lock.unlock()
  }

  func releaseHeldStream() {
    lock.lock()
    let stream = heldStream
    heldStream = nil
    lock.unlock()
    if let stream { FSEventStreamRelease(stream) }
  }
}

private struct GitWatchDirectoryLayoutFixture {
  let container: URL
  let layout: GitRepositoryWatchLayout

  init() throws {
    container = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-git-watch-start-\(UUID().uuidString)", isDirectory: true)
    let worktree = container.appendingPathComponent("worktree", isDirectory: true)
    let gitDirectory = worktree.appendingPathComponent(".git", isDirectory: true)
    try FileManager.default.createDirectory(
      at: gitDirectory.appendingPathComponent("refs", isDirectory: true),
      withIntermediateDirectories: true
    )
    try Data().write(to: gitDirectory.appendingPathComponent("HEAD"))
    layout = try GitRepositoryWatchLayout(
      repositoryID: GitRepositoryID(root: worktree.path),
      worktreeRoot: GitRepositoryID(root: worktree.path).root,
      worktreeGitDirectory: gitDirectory.path,
      commonGitDirectory: gitDirectory.path,
      indexPath: gitDirectory.appendingPathComponent("index").path,
      headPath: gitDirectory.appendingPathComponent("HEAD").path,
      refsDirectory: gitDirectory.appendingPathComponent("refs").path,
      packedRefsPath: gitDirectory.appendingPathComponent("packed-refs").path,
      stashRefPath: gitDirectory.appendingPathComponent("refs/stash").path
    )
  }

  func remove() {
    try? FileManager.default.removeItem(at: container)
  }
}

private struct AcceptingGitRepositoryWatchLayoutValidator:
  GitRepositoryWatchLayoutValidating
{
  func validate(
    _ layout: GitRepositoryWatchLayout,
    requestID: GitRequestID
  ) async throws -> GitRepositoryWatchLayout {
    layout
  }
}

private struct RejectingGitRepositoryWatchLayoutValidator:
  GitRepositoryWatchLayoutValidating
{
  func validate(
    _ layout: GitRepositoryWatchLayout,
    requestID: GitRequestID
  ) async throws -> GitRepositoryWatchLayout {
    throw GitRepositoryWatchLayoutResolverError.repositoryMismatch
  }
}

private actor FakeGitRepositoryWatchSource: GitRepositoryWatchSourceStreaming {
  private var continuation: AsyncStream<GitRepositoryRawWatchItem>.Continuation?
  private(set) var layouts: [GitRepositoryWatchLayout] = []
  private(set) var stopCount = 0

  func stream(for layout: GitRepositoryWatchLayout) async -> GitRepositoryRawWatchSession {
    layouts.append(layout)
    let items = AsyncStream<GitRepositoryRawWatchItem> { continuation in
      self.continuation = continuation
      continuation.onTermination = { _ in
        Task { await self.recordStop() }
      }
    }
    return GitRepositoryRawWatchSession(
      items: items,
      startOutcome: .started(at: Date())
    )
  }

  func emit(path: String, flags: GitRepositoryRawWatchFlags) {
    continuation?.yield(.event(path: path, flags: flags))
  }

  func emit(batch: [GitRepositoryRawWatchEntry]) {
    continuation?.yield(.batch(batch))
  }

  func fail(_ message: String) {
    continuation?.yield(.failure(message))
  }

  func finish() {
    continuation?.finish()
  }

  func waitForStop(timeout: Duration) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
      if stopCount > 0 {
        return true
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return stopCount > 0
  }

  private func recordStop() {
    stopCount += 1
  }
}

private actor GitWatchItemCollector {
  private var items: [GitRepositoryWatchItem] = []
  private var didFinish = false
  private var itemWaiters: [(Int, CheckedContinuation<[GitRepositoryWatchItem], Never>)] = []
  private var finishWaiters: [CheckedContinuation<Bool, Never>] = []

  init(_ stream: AsyncStream<GitRepositoryWatchItem>) {
    Task {
      for await item in stream {
        await append(item)
      }
      await finish()
    }
  }

  func first() async -> GitRepositoryWatchItem? {
    await prefix(1).first
  }

  func prefix(_ count: Int) async -> [GitRepositoryWatchItem] {
    guard items.count < count, didFinish == false else {
      return Array(items.prefix(count))
    }
    return await withCheckedContinuation { itemWaiters.append((count, $0)) }
  }

  func finished() async -> Bool {
    guard didFinish == false else {
      return true
    }
    return await withCheckedContinuation { finishWaiters.append($0) }
  }

  private func append(_ item: GitRepositoryWatchItem) {
    items.append(item)
    resumeItems()
  }

  private func finish() {
    didFinish = true
    resumeItems()
    let waiters = finishWaiters
    finishWaiters.removeAll()
    waiters.forEach { $0.resume(returning: true) }
  }

  private func resumeItems() {
    let ready = itemWaiters.filter { items.count >= $0.0 || didFinish }
    itemWaiters.removeAll { items.count >= $0.0 || didFinish }
    ready.forEach { $0.1.resume(returning: Array(items.prefix($0.0))) }
  }
}

private extension GitRepositoryWatchItem {
  var event: GitRepositoryWatchEvent? {
    guard case .event(let event) = self else { return nil }
    return event
  }

  var signal: GitRepositoryWatchSignal? {
    guard case .signal(let signal) = self else { return nil }
    return signal
  }
}
