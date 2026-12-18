import IbudoCore
import IbudoServices
import XCTest

#if !IBUDO_COMPONENT_TESTS
@testable import Ibudo
#endif

@MainActor
final class SSHProfileRuntimeStoreChangeFeedTests: XCTestCase {
  override func setUp() {
    super.setUp()
    SSHProfileRuntimeStore.retryDelayForTesting = .milliseconds(5)
  }

  override func tearDown() {
    SSHProfileRuntimeStore.retryDelayForTesting = nil
    super.tearDown()
  }

  func testStoreRelistsWhenTheServerReportsAProfileChange() async throws {
    let feed = FakeProfileFeed(names: ["Initial"])
    let store = SSHProfileRuntimeStore(changeFeed: feed.changeFeed)
    store.refresh()
    try await waitUntil { store.validProfiles.map(\.displayName) == ["Initial"] }

    await feed.change(to: ["Updated"])
    try await waitUntil { store.validProfiles.map(\.displayName) == ["Updated"] }
    store.cancelLoads()
  }

  func testStoreRetriesAFailedListing() async throws {
    let feed = FakeProfileFeed(names: ["Initial"])
    await feed.failNextLoads(1)
    let store = SSHProfileRuntimeStore(changeFeed: feed.changeFeed)
    store.refresh()
    try await waitUntil { store.validProfiles.map(\.displayName) == ["Initial"] }
    store.cancelLoads()
  }

  func testCancelLoadsStopsFollowingChanges() async throws {
    let feed = FakeProfileFeed(names: ["Initial"])
    let store = SSHProfileRuntimeStore(changeFeed: feed.changeFeed)
    store.refresh()
    try await waitUntil { store.validProfiles.count == 1 }
    try await waitUntilAsync { await feed.waitsStarted == 1 }

    store.cancelLoads(preservingSnapshot: true)
    try await waitUntilAsync { await feed.waitsCancelled == 1 }
    await feed.change(to: ["Updated"])
    let loads = await feed.loads
    XCTAssertEqual(loads, 1)
    XCTAssertEqual(store.validProfiles.map(\.displayName), ["Initial"])
  }

  private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
    try await waitUntilAsync { condition() }
  }

  private func waitUntilAsync(_ condition: @MainActor () async -> Bool) async throws {
    for _ in 0..<1000 {
      if await condition() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("condition not met")
  }
}

private actor FakeProfileFeed {
  private let identity = ServerIdentity(serverID: "owner", epoch: "epoch")
  private var names: [String]
  private var revision: UInt64 = 1
  private var failures = 0
  private(set) var loads = 0
  private(set) var waitsStarted = 0
  private(set) var waitsCancelled = 0

  init(names: [String]) { self.names = names }

  nonisolated var changeFeed: SSHProfileChangeFeed {
    SSHProfileChangeFeed(
      load: { try await self.load() }, wait: { try await self.wait(after: $0) })
  }

  func change(to names: [String]) {
    self.names = names
    revision += 1
  }

  func failNextLoads(_ count: Int) { failures = count }

  private func load() throws -> ServerServiceResult<[SSHProfileReadResult]> {
    if failures > 0 {
      failures -= 1
      throw ServerServiceError.invalidResponse
    }
    loads += 1
    let profiles = try names.map {
      SSHProfileReadResult.valid(
        try SSHProfile(
          id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, displayName: $0,
          address: "feed.example.com", createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 2)))
    }
    return ServerServiceResult(
      value: profiles, cursor: ServerChangeCursor(identity: identity, revision: revision))
  }

  private func wait(after cursor: ServerChangeCursor) async throws -> ServerChangeCursor {
    waitsStarted += 1
    while revision <= cursor.revision {
      do { try await Task.sleep(for: .milliseconds(2)) } catch {
        waitsCancelled += 1
        throw error
      }
    }
    return ServerChangeCursor(identity: identity, revision: revision)
  }
}
