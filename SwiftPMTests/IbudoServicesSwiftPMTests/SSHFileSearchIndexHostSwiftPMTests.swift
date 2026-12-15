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
    let host = try #require(SSHFileSearchIndexHost(root: Self.root))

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
  func typingAndTheSameSessionSendNothing() async throws {
    let remote = FakeIndexRemote(pages: [[.init(p: "a.txt", k: "file")]])
    let host = try #require(SSHFileSearchIndexHost(root: Self.root))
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
    let host = try #require(SSHFileSearchIndexHost(root: Self.root))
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
    let host = try #require(SSHFileSearchIndexHost(root: Self.root))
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
    let host = try #require(SSHFileSearchIndexHost(root: Self.root))

    await host.requestIndex(paletteSessionID: 1, transport: remote.transport)?.value
    #expect(host.status == .failed(.failedIndexing, nil))

    remote.failOpen = false
    await host.requestIndex(paletteSessionID: 2, transport: remote.transport)?.value
    #expect(try await paths(host, "a") == ["a.txt"])
  }

  @Test
  func theHelpersLimitsShowAsALimitedIndex() async throws {
    let remote = FakeIndexRemote(pages: [[.init(p: "a.txt", k: "file")]])
    remote.limited = [.recordCount]
    let host = try #require(SSHFileSearchIndexHost(root: Self.root))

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
    let host = try #require(SSHFileSearchIndexHost(root: Self.root))
    await host.requestIndex(paletteSessionID: nil, transport: remote.transport)?.value
    remote.log.removeAll()
    remote.changes = .init(generation: remote.generation, cursor: 1)

    await host.requestIndex(paletteSessionID: nil, transport: remote.transport)?.value
    await host.requestIndex(paletteSessionID: nil, transport: remote.transport)?.value

    #expect(remote.log.count == 2 && remote.log.allSatisfy { $0.hasPrefix("refresh") })
  }

  @Test
  func aRootThatIsNotACleanAbsolutePathHasNoHost() {
    #expect(SSHFileSearchIndexHost(root: "relative") == nil)
    #expect(SSHFileSearchIndexHost(root: "/a/../b") == nil)
  }

  @Test
  func theStoreKeysHostsByConnectionGenerationSessionAndFolderAndKeepsFour() throws {
    let store = SSHFileSearchIndexStore()
    func key(
      connection: String = "c", generation: String = "g", session: String = "s", root: String = "/r"
    ) -> SSHFileSearchIndexStore.Key {
      .init(connectionID: connection, generation: generation, sessionID: session, root: root)
    }
    let first = try #require(store.host(for: key()))
    #expect(store.host(for: key()) === first)
    for changed in [key(connection: "c2"), key(generation: "g2"), key(session: "s2"), key(root: "/other")] {
      #expect(store.host(for: changed) !== first)
    }
    // Five keys went in; the least recently used one is gone.
    #expect(store.host(for: key()) !== first)
    #expect(store.host(for: SSHFileSearchIndexStore.Key(connectionID: "c", generation: "g", sessionID: "s", root: "relative")) == nil)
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
  var log: [String] = []
  let generation = "gen-1"
  var token: String { "token-\(openCount)" }
  private var openCount = 0

  init(pages: [[SSHFileIndexRecord]]) {
    self.pages = pages
  }

  var transport: SSHFileSearchIndexHost.Transport {
    { [self] request in try handle(request) }
  }

  private func handle(_ request: SSHFileIndexRequest) throws -> SSHFileIndexResponse {
    switch request {
    case .open:
      log.append("open")
      if failOpen { throw SSHRemoteFilesError.helperFailure }
      openCount += 1
      return .opened(
        .init(
          generation: generation, cursor: 1, token: token, pages: pages.count,
          total: pages.reduce(0) { $0 + $1.count }, limited: limited))
    case .page(_, let token, let page):
      log.append("page \(token) \(page)")
      return .page(pages[page])
    case .refresh(_, let indexGeneration, let cursor):
      log.append("refresh \(indexGeneration) \(cursor)")
      if failRefresh { throw SSHRemoteFilesError.helperFailure }
      return .refreshed(changes ?? .init(generation: generation, cursor: cursor))
    }
  }
}
