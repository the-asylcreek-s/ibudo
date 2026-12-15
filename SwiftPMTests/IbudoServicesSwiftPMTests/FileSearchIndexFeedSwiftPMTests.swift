import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@Suite("FileSearchMirrorDeltaSwiftPMTests")
struct FileSearchMirrorDeltaSwiftPMTests {
  @Test
  func deltaUpsertsAddReplaceAndRemoveRecords() async throws {
    let mirror = FileSearchMirror(records: try [Self.record("a.txt"), Self.record("b.txt"), Self.record("c.txt")])
    let replaced = try Self.record("b.txt", size: 9)

    let update = await mirror.apply(
      delta: FileSearchDelta(
        upserts: [try Self.record("d.txt"), replaced], removedRelativePaths: ["a.txt", "missing.txt"]))
    let result = try await mirror.query(FileSearchQuery(rawText: "txt"), limit: 20)

    #expect(update.recordCount == 3)
    #expect(Set(result.results.map(\.record.relativePath)) == ["b.txt", "c.txt", "d.txt"])
    #expect(result.results.first { $0.record.relativePath == "b.txt" }?.record.byteSize == 9)
  }

  @Test
  func anEmptyDeltaKeepsTheRevision() async throws {
    let mirror = FileSearchMirror(records: try [Self.record("a.txt")])
    let first = await mirror.apply(delta: FileSearchDelta(upserts: [try Self.record("b.txt")]))
    let second = await mirror.apply(delta: FileSearchDelta())
    #expect(second.revision == first.revision)
    #expect(second.recordCount == 2)
  }

  @Test
  func deltasAfterAReplaceSeeTheNewRecords() async throws {
    let mirror = FileSearchMirror(records: try [Self.record("a.txt")])
    _ = await mirror.apply(delta: FileSearchDelta(upserts: [try Self.record("b.txt")]))
    await mirror.replace(records: try [Self.record("x.txt"), Self.record("y.txt")])

    let update = await mirror.apply(delta: FileSearchDelta(removedRelativePaths: ["x.txt", "b.txt"]))

    #expect(update.recordCount == 1)
  }

  private static func record(_ path: String, size: Int = 1) throws -> FileSearchRecord {
    try FileSearchRecord(
      rootPath: "/workspace", absolutePath: "/workspace/\(path)", kind: .file, byteSize: size)
  }
}

@MainActor
@Suite("FileSearchIndexFeedSwiftPMTests")
struct FileSearchIndexFeedSwiftPMTests {
  private actor Script {
    var changes: [Result<FileSearchIndexChange, Error>]
    private(set) var tokens: [FileSearchIndexFeedToken] = []
    init(_ changes: [Result<FileSearchIndexChange, Error>]) { self.changes = changes }

    func next(_ token: FileSearchIndexFeedToken) async throws -> FileSearchIndexChange {
      tokens.append(token)
      guard !changes.isEmpty else {
        try await Task.sleep(nanoseconds: 60_000_000_000)
        throw CancellationError()
      }
      return try changes.removeFirst().get()
    }
  }

  private struct Failure: Error {}

  private func record(_ path: String) throws -> FileSearchRecord {
    try FileSearchRecord(rootPath: "/w", absolutePath: "/w/\(path)", kind: .file)
  }

  private func waitUntil(_ condition: @MainActor () -> Bool) async {
    while !condition() { try? await Task.sleep(nanoseconds: 2_000_000) }
  }

  @Test
  func deltasAreAppliedAndTheCursorAdvances() async throws {
    let script = Script([
      .success(.delta(FileSearchDelta(upserts: [try record("a")]), limited: [], cursor: 5)),
      .success(.delta(FileSearchDelta(removedRelativePaths: ["a"]), limited: [], cursor: 9)),
    ])
    var applied: [FileSearchDelta] = []
    let feed = FileSearchIndexFeed(
      token: FileSearchIndexFeedToken(generation: "g", cursor: 1),
      fetch: { try await script.next($0) },
      apply: { delta, _ in applied.append(delta) },
      reset: {})
    await waitUntil { applied.count == 2 }
    feed.cancel()

    let tokens = await script.tokens
    #expect(tokens.prefix(3) == [
      FileSearchIndexFeedToken(generation: "g", cursor: 1),
      FileSearchIndexFeedToken(generation: "g", cursor: 5),
      FileSearchIndexFeedToken(generation: "g", cursor: 9),
    ])
    #expect(applied.map(\.removedRelativePaths) == [[], ["a"]])
  }

  @Test
  func anEmptyPollWithUnchangedLimitsAppliesNothing() async {
    let script = Script([
      .success(.delta(FileSearchDelta(), limited: [], cursor: 2)),
      .success(.delta(FileSearchDelta(), limited: [.recordCount], cursor: 3)),
    ])
    var limits: [Set<FileSearchLimitReason>] = []
    let feed = FileSearchIndexFeed(
      token: FileSearchIndexFeedToken(generation: "g", cursor: 1),
      fetch: { try await script.next($0) },
      apply: { _, limited in limits.append(limited) },
      reset: {})
    await waitUntil { !limits.isEmpty }
    feed.cancel()

    #expect(limits == [[.recordCount]])
  }

  @Test
  func aResetStopsTheFeedAndAsksToOpenAgain() async {
    let script = Script([.success(.reset)])
    var resets = 0
    let feed = FileSearchIndexFeed(
      token: FileSearchIndexFeedToken(generation: "g", cursor: 1),
      fetch: { try await script.next($0) },
      apply: { _, _ in },
      reset: { resets += 1 })
    await waitUntil { resets == 1 }

    #expect(!feed.isLive)
    #expect(await script.tokens.count == 1)
  }

  @Test
  func aFailedPollRetriesWithTheSameToken() async {
    let script = Script([.failure(Failure()), .success(.delta(FileSearchDelta(), limited: [], cursor: 1))])
    let feed = FileSearchIndexFeed(
      token: FileSearchIndexFeedToken(generation: "g", cursor: 1),
      retryDelay: .milliseconds(5),
      fetch: { try await script.next($0) },
      apply: { _, _ in },
      reset: {})
    while await script.tokens.count < 2 { try? await Task.sleep(nanoseconds: 1_000_000) }
    feed.cancel()

    let tokens = await script.tokens
    #expect(tokens[0] == tokens[1])
  }

  private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var instants: [ContinuousClock.Instant] = []
    func record() { lock.withLock { instants.append(.now) } }
    var all: [ContinuousClock.Instant] { lock.withLock { instants } }
  }

  @Test
  func failedPollsBackOffUpToTheLimit() async {
    let calls = Calls()
    let feed = FileSearchIndexFeed(
      token: FileSearchIndexFeedToken(generation: "g", cursor: 1),
      retryDelay: .milliseconds(10), maxRetryDelay: .milliseconds(40),
      fetch: { _ in
        calls.record()
        throw Failure()
      },
      apply: { _, _ in },
      reset: {})
    while calls.all.count < 5 { try? await Task.sleep(nanoseconds: 1_000_000) }
    feed.cancel()

    let times = calls.all
    let gaps = zip(times.dropFirst(), times).map { $0 - $1 }
    #expect(gaps[0] >= .milliseconds(10))
    #expect(gaps[1] >= .milliseconds(20))
    #expect(gaps[2] >= .milliseconds(40))
    #expect(gaps[3] >= .milliseconds(40))
  }

  @Test
  func aDroppedFeedStopsPolling() async throws {
    let calls = Calls()
    var feed: FileSearchIndexFeed? = FileSearchIndexFeed(
      token: FileSearchIndexFeedToken(generation: "g", cursor: 1),
      retryDelay: .milliseconds(1),
      fetch: { _ in
        calls.record()
        throw Failure()
      },
      apply: { _, _ in },
      reset: {})
    while calls.all.count < 2 { try await Task.sleep(nanoseconds: 1_000_000) }
    feed = nil
    try await Task.sleep(nanoseconds: 30_000_000)
    let settled = calls.all.count
    try await Task.sleep(nanoseconds: 30_000_000)

    #expect(calls.all.count == settled)
    _ = feed
  }

  @Test
  func statusFollowsTheIndexCountAndLimits() {
    let ready = FileSearchIndexStatus.ready(FileSearchIndexSummary(indexedCount: 3))

    guard case .limited(let limited) = ready.updated(recordCount: 7, limited: [.recordCount]) else {
      Issue.record("Expected limited")
      return
    }
    #expect(limited.indexedCount == 7)
    #expect(limited.limitReasons == [.recordCount])
    guard case .ready(let cleared) = FileSearchIndexStatus.limited(limited).updated(recordCount: 2, limited: []) else {
      Issue.record("Expected ready")
      return
    }
    #expect(cleared.indexedCount == 2)
    #expect(FileSearchIndexStatus.failed(.failedIndexing, nil).updated(recordCount: 1, limited: []) == .failed(.failedIndexing, nil))
  }
}
