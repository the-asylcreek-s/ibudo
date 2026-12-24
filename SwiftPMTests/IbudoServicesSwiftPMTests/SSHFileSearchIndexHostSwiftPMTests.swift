import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

@MainActor
@Suite("SSHFileSearchIndexHostSwiftPMTests")
struct SSHFileSearchIndexHostSwiftPMTests {
  private static let root = "/srv/project"

  @Test
  func theFirstRequestOpensAndPagesTheSnapshotIntoTheMirror() async throws {
    let remote = FakeIndexRemote(pages: [
      [.init(p: "README.md", k: "file", s: 4), .init(p: "src", k: "directory")],
      [.init(p: "src/main.swift", k: "file", s: 9)],
    ])
    let host = try #require(SSHFileSearchIndexHost(root: Self.root, noise: []))

    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value

    #expect(
      remote.log == [
        "open", "page \(remote.token) 0", "page \(remote.token) 1",
      ])
    guard case .ready(let summary) = host.status else {
      Issue.record("status \(host.status)")
      return
    }
    #expect(summary.indexedCount == 3)
    #expect(try await paths(host, "main") == ["src/main.swift"])
    #expect(try await paths(host, "readme") == ["README.md"])
  }

  @Test
  func theOpenCarriesTheHostsNoiseNames() async throws {
    let remote = FakeIndexRemote(pages: [])
    let host = try #require(SSHFileSearchIndexHost(root: Self.root, noise: ["Pods"]))

    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value

    #expect(remote.openedNoise == [["Pods"]])
  }

  @Test
  func typingAndTheSameSessionSendNothing() async throws {
    let remote = FakeIndexRemote(pages: [[.init(p: "a.txt", k: "file")]])
    let host = try #require(SSHFileSearchIndexHost(root: Self.root, noise: []))
    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value
    remote.log.removeAll()

    for _ in 0..<5 {
      let rebuild = host.requestIndex(paletteSessionID: 1, transport: remote.transport)
      #expect(rebuild == nil)
      _ = try await paths(host, "a")
    }

    #expect(remote.log.isEmpty)
  }

  @Test
  func aNewPaletteSessionRefreshesOnceAndAppliesTheDelta() async throws {
    let remote = FakeIndexRemote(pages: [[.init(p: "old.txt", k: "file"), .init(p: "keep.txt", k: "file")]])
    let host = try #require(SSHFileSearchIndexHost(root: Self.root, noise: []))
    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value
    remote.log.removeAll()
    remote.changes = .init(
      generation: remote.generation, cursor: 5, upserts: [.init(p: "new.txt", k: "file")],
      removes: ["old.txt"])

    await host.requestIndex(paletteSessionID: 2, transport: remote.transport)?.value
    await host.requestIndex(paletteSessionID: 2, transport: remote.transport)?.value

    #expect(remote.log == ["refresh \(remote.generation) 1"])
    #expect(try await paths(host, "txt").sorted() == ["keep.txt", "new.txt"])
    guard case .ready(let summary) = host.status else {
      Issue.record("status \(host.status)")
      return
    }
    #expect(summary.indexedCount == 2)

    // The cursor moved on: the next session continues from it.
    remote.log.removeAll()
    remote.changes = .init(generation: remote.generation, cursor: 5)
    await host.requestIndex(paletteSessionID: 3, transport: remote.transport)?.value
    #expect(remote.log == ["refresh \(remote.generation) 5"])
  }

  @Test
  func aResetOrAFailedRefreshOpensTheIndexAgain() async throws {
    let remote = FakeIndexRemote(pages: [[.init(p: "a.txt", k: "file")]])
    let host = try #require(SSHFileSearchIndexHost(root: Self.root, noise: []))
    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value

    remote.log.removeAll()
    remote.changes = .init(generation: remote.generation, cursor: 0, reset: true)
    remote.pages = [[.init(p: "b.txt", k: "file")]]
    await host.requestIndex(paletteSessionID: 2, transport: remote.transport)?.value
    #expect(remote.log.first?.hasPrefix("refresh") == true && remote.log.contains("open"))
    #expect(try await paths(host, "txt") == ["b.txt"])

    remote.log.removeAll()
    remote.failRefresh = true
    remote.pages = [[.init(p: "c.txt", k: "file")]]
    await host.requestIndex(paletteSessionID: 3, transport: remote.transport)?.value
    #expect(remote.log.contains("open"))
    #expect(try await paths(host, "txt") == ["c.txt"])
  }

  @Test
  func aFailedOpenFailsTheIndexAndTheNextSessionTriesAgain() async throws {
    let remote = FakeIndexRemote(pages: [[.init(p: "a.txt", k: "file")]])
    remote.failOpen = true
    let host = try #require(SSHFileSearchIndexHost(root: Self.root, noise: []))

    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value
    #expect(host.status == .failed(.failedIndexing, nil))

    remote.failOpen = false
    await host.requestIndex(paletteSessionID: 2, transport: remote.transport)?.value
    #expect(try await paths(host, "a") == ["a.txt"])
  }

  @Test
  func anUnreachableHelperReportsRemoteUnavailable() async throws {
    let remote = FakeIndexRemote(pages: [[.init(p: "a.txt", k: "file")]])
    remote.openError = .unavailable
    let host = try #require(SSHFileSearchIndexHost(root: Self.root, noise: []))

    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value

    #expect(host.status == .unavailable(.remoteUnavailable))
  }

  @Test
  func theHelpersLimitsShowAsALimitedIndex() async throws {
    let remote = FakeIndexRemote(pages: [[.init(p: "a.txt", k: "file")]])
    remote.limited = [.recordCount]
    let host = try #require(SSHFileSearchIndexHost(root: Self.root, noise: []))

    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value

    guard case .limited(let summary) = host.status else {
      Issue.record("status \(host.status)")
      return
    }
    #expect(summary.limitReasons == [.recordCount])
  }

  @Test
  func aCallerWithoutAPaletteSessionRefreshesEveryTime() async throws {
    let remote = FakeIndexRemote(pages: [[.init(p: "a.txt", k: "file")]])
    let host = try #require(SSHFileSearchIndexHost(root: Self.root, noise: []))
    await host.requestIndex(paletteSessionID: nil, transport: remote.transport)?.value
    remote.log.removeAll()
    remote.changes = .init(generation: remote.generation, cursor: 1)

    await host.requestIndex(paletteSessionID: nil, transport: remote.transport)?.value
    await host.requestIndex(paletteSessionID: nil, transport: remote.transport)?.value

    #expect(remote.log.count == 2 && remote.log.allSatisfy { $0.hasPrefix("refresh") })
  }

  // MARK: Following a watched folder

  @Test
  func aWatchedFolderIsFollowedByDeltasWithoutRefreshing() async throws {
    let remote = FakeIndexRemote(pages: [[.init(p: "a.txt", k: "file")]])
    remote.watching = true
    let host = try #require(SSHFileSearchIndexHost(root: Self.root, noise: []))
    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value
    #expect(host.reportsChanges)

    remote.queuedChanges = [
      .init(generation: remote.generation, cursor: 2, upserts: [.init(p: "created.txt", k: "file")]),
      .init(generation: remote.generation, cursor: 3, removes: ["a.txt"]),
    ]
    try await eventually("the created file in results") {
      try await paths(host, "txt") == ["created.txt"]
    }

    #expect(remote.log.first == "open")
    #expect(remote.log.contains("changes \(remote.generation) 1"))
    #expect(remote.log.contains("changes \(remote.generation) 2"))
    #expect(!remote.log.contains { $0.hasPrefix("refresh") })
    #expect(host.reportsChanges)
    // A new palette session needs no refresh while the feed is live.
    remote.log.removeAll()
    await host.requestIndex(paletteSessionID: 2, transport: remote.transport)?.value
    #expect(!remote.log.contains { $0.hasPrefix("refresh") || $0 == "open" })
  }

  @Test
  func aFolderTheHelperCannotWatchIsNeverPolledAndRefreshesPerSession() async throws {
    let remote = FakeIndexRemote(pages: [[.init(p: "a.txt", k: "file")]])
    let host = try #require(SSHFileSearchIndexHost(root: Self.root, noise: []))
    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value
    #expect(!host.reportsChanges)
    try await Task.sleep(for: .milliseconds(30))
    remote.changes = .init(generation: remote.generation, cursor: 1)
    await host.requestIndex(paletteSessionID: 2, transport: remote.transport)?.value

    #expect(!remote.log.contains { $0.hasPrefix("changes") })
    #expect(remote.log.last == "refresh \(remote.generation) 1")
  }

  @Test
  func aResetFromTheHelperEndsTheFeedAndTheNextRequestCatchesUp() async throws {
    let remote = FakeIndexRemote(pages: [[.init(p: "a.txt", k: "file")]])
    remote.watching = true
    let host = try #require(SSHFileSearchIndexHost(root: Self.root, noise: []))
    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value

    remote.queuedChanges = [.init(generation: remote.generation, cursor: 0, reset: true)]
    try await eventually("the feed to end") { !host.reportsChanges }
    let polls = remote.log.filter { $0.hasPrefix("changes") }.count
    try await Task.sleep(for: .milliseconds(30))
    #expect(remote.log.filter { $0.hasPrefix("changes") }.count == polls, "an ended feed must not poll")

    // Typing is a request without a new session: it catches up and follows again.
    remote.changes = .init(
      generation: remote.generation, cursor: 4, upserts: [.init(p: "later.txt", k: "file")])
    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value
    #expect(remote.log.contains("refresh \(remote.generation) 1"))
    #expect(try await paths(host, "later") == ["later.txt"])
    #expect(host.reportsChanges)
  }

  @Test
  func theFeedStopsWhenNobodyAsksAndTheNextRequestResumesIt() async throws {
    let remote = FakeIndexRemote(pages: [[.init(p: "a.txt", k: "file")]])
    remote.watching = true
    let host = try #require(SSHFileSearchIndexHost(root: Self.root, noise: [], followIdle: .milliseconds(30)))
    var ends = 0
    host.onFollowingEnded = { ends += 1 }
    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value

    try await eventually("the idle feed to stop") { !host.reportsChanges }
    #expect(ends == 1)
    remote.log.removeAll()
    remote.changes = .init(generation: remote.generation, cursor: 1)
    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value

    #expect(remote.log.first == "refresh \(remote.generation) 1")
    #expect(host.reportsChanges)
  }

  @Test
  func anAuthorizationThatWentStaleEndsTheFeedWithoutRetrying() async throws {
    let remote = FakeIndexRemote(pages: [[.init(p: "a.txt", k: "file")]])
    remote.watching = true
    remote.pollError = .staleContext
    let host = try #require(SSHFileSearchIndexHost(root: Self.root, noise: []))
    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value

    try await eventually("the feed to end") { !host.reportsChanges }
    try await Task.sleep(for: .milliseconds(30))
    #expect(remote.log.filter { $0.hasPrefix("changes") }.count == 1)
  }

  @Test
  func aPollRefusedAfterANewerRequestKeepsFollowing() async throws {
    SSHFileSearchIndexHost.feedRetryDelayForTesting = .milliseconds(3)
    defer { SSHFileSearchIndexHost.feedRetryDelayForTesting = nil }
    let remote = FakeIndexRemote(pages: [[.init(p: "a.txt", k: "file")]])
    remote.watching = true
    remote.holdsNextPoll = true
    let host = try #require(SSHFileSearchIndexHost(root: Self.root, noise: []))
    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value
    try await eventually("the poll to wait") { remote.heldPoll != nil }

    // Focus moved: the newer request has its own authorization, and the old poll is refused.
    host.requestIndex(paletteSessionID: 1, transport: remote.transport)
    remote.heldPoll?.resume()
    remote.queuedChanges = [
      .init(generation: remote.generation, cursor: 2, upserts: [.init(p: "created.txt", k: "file")])
    ]

    try await eventually("the created file in results") {
      try await paths(host, "created") == ["created.txt"]
    }
    #expect(host.reportsChanges)
    #expect(!remote.log.contains { $0.hasPrefix("refresh") })
  }

  @Test
  func aFollowedDeltaTellsTheListenerWithoutAKeystroke() async throws {
    let remote = FakeIndexRemote(pages: [[.init(p: "a.txt", k: "file")]])
    remote.watching = true
    let host = try #require(SSHFileSearchIndexHost(root: Self.root, noise: []))
    var heard = 0
    host.onChange = { heard += 1 }
    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value
    #expect(heard == 0, "the first snapshot is what the request awaits, not a change")

    // Typing in the open palette is a request with a new transport each time; the follow goes on.
    for _ in 0..<3 { host.requestIndex(paletteSessionID: 1, transport: remote.transport) }
    remote.queuedChanges = [
      .init(generation: remote.generation, cursor: 2, upserts: [.init(p: "created.txt", k: "file")])
    ]
    try await eventually("the listener to hear of the delta") { heard == 1 }
    #expect(try await paths(host, "created") == ["created.txt"])
    #expect(host.reportsChanges)
  }

  @Test
  func aCatchUpRefreshTellsTheListenerToo() async throws {
    let remote = FakeIndexRemote(pages: [[.init(p: "a.txt", k: "file")]])
    let host = try #require(SSHFileSearchIndexHost(root: Self.root, noise: []))
    var heard = 0
    host.onChange = { heard += 1 }
    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value
    remote.changes = .init(
      generation: remote.generation, cursor: 3, upserts: [.init(p: "new.txt", k: "file")])
    await host.requestIndex(paletteSessionID: 2, transport: remote.transport)?.value
    #expect(heard == 1)
  }

  @Test
  func aRootThatIsNotACleanAbsolutePathHasNoHost() {
    #expect(SSHFileSearchIndexHost(root: "relative", noise: []) == nil)
    #expect(SSHFileSearchIndexHost(root: "/a/../b", noise: []) == nil)
  }

  @Test
  func theStoreKeysHostsByConnectionGenerationSessionFolderAndNoiseAndKeepsFour() throws {
    let store = SSHFileSearchIndexStore()
    func key(
      connection: String = "c", generation: String = "g", session: String = "s", root: String = "/r",
      noise: [String] = []
    ) -> SSHFileSearchIndexStore.Key {
      .init(
        connectionID: connection, generation: generation, sessionID: session, root: root,
        noise: noise)
    }
    let first = try #require(store.host(for: key()))
    #expect(store.host(for: key()) === first)
    for changed in [
      key(connection: "c2"), key(generation: "g2"), key(session: "s2"), key(root: "/other"),
      key(noise: ["Pods"]),
    ] {
      #expect(store.host(for: changed) !== first)
    }
    // More than four keys went in; the least recently used one is gone.
    #expect(store.host(for: key()) !== first)
    #expect(store.host(for: SSHFileSearchIndexStore.Key(connectionID: "c", generation: "g", sessionID: "s", root: "relative", noise: [])) == nil)
  }

  /// Polls a condition every few milliseconds for up to five seconds.
  private func eventually(
    _ what: String, _ condition: @MainActor () async throws -> Bool
  ) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while try await !condition() {
      if ContinuousClock.now > deadline {
        Issue.record("timed out waiting for \(what)")
        return
      }
      try await Task.sleep(for: .milliseconds(3))
    }
  }

  private func paths(_ host: SSHFileSearchIndexHost, _ text: String) async throws -> [String] {
    try await host.mirror.query(FileSearchQuery(rawText: text), limit: 20, filesOnly: true)
      .results.map(\.record.relativePath)
  }
}

/// A remote index the host talks to: it answers like the owner's `ssh.files.index.*` methods and
/// logs each request.
@MainActor
private final class FakeIndexRemote {
  var pages: [[SSHFileIndexRecord]]
  var changes: SSHFileIndexChanges?
  var limited: [FileSearchLimitReason] = []
  var failOpen = false
  var failRefresh = false
  var openError: SSHRemoteFilesError?
  /// The next `changes` call waits for `heldPoll`, then is refused as stale.
  var holdsNextPoll = false
  var heldPoll: CheckedContinuation<Void, Never>?
  /// What the open reply says: the helper watches the folder.
  var watching = false
  /// Deltas the next `changes` calls answer, oldest first; an empty queue ends the wait empty after ~20 ms,
  /// as the helper's wait does.
  var queuedChanges: [SSHFileIndexChanges] = []
  var pollError: SSHRemoteFilesError?
  var log: [String] = []
  var openedNoise: [[String]] = []
  let generation = "gen-1"
  var token: String { "token-\(openCount)" }
  private var openCount = 0

  init(pages: [[SSHFileIndexRecord]]) {
    self.pages = pages
  }

  var transport: SSHFileSearchIndexHost.Transport {
    { [self] request in try await handle(request) }
  }

  private func handle(_ request: SSHFileIndexRequest) async throws -> SSHFileIndexResponse {
    switch request {
    case .open(_, let noise):
      log.append("open")
      openedNoise.append(noise)
      if failOpen { throw SSHRemoteFilesError.helperFailure }
      if let openError { throw openError }
      openCount += 1
      return .opened(
        .init(
          generation: generation, cursor: 1, token: token, pages: pages.count,
          total: pages.reduce(0) { $0 + $1.count }, limited: limited, watching: watching))
    case .page(_, let token, let page):
      log.append("page \(token) \(page)")
      return .page(pages[page])
    case .refresh(_, let indexGeneration, let cursor):
      log.append("refresh \(indexGeneration) \(cursor)")
      if failRefresh { throw SSHRemoteFilesError.helperFailure }
      return .refreshed(changes ?? .init(generation: generation, cursor: cursor))
    case .changes(_, let indexGeneration, let cursor):
      log.append("changes \(indexGeneration) \(cursor)")
      if let pollError { throw pollError }
      if holdsNextPoll {
        holdsNextPoll = false
        await withCheckedContinuation { heldPoll = $0 }
        throw SSHRemoteFilesError.staleContext
      }
      for _ in 0..<10 {
        if !queuedChanges.isEmpty { return .refreshed(queuedChanges.removeFirst()) }
        try await Task.sleep(for: .milliseconds(2))
      }
      return .refreshed(.init(generation: generation, cursor: cursor))
    case .watch, .watchPaths:
      throw SSHRemoteFilesError.unavailable
    }
  }
}
