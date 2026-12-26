import Foundation
import IbudoCore
import XCTest

@testable import IbudoServices

final class ServerFilesPagesTests: XCTestCase {
  /// Serves `files.list` / `files.index.open` with `pages` stored pages. Like the server, it frees the
  /// token once the last page is served, so any page asked for afterwards fails.
  private actor Transport: ServerServiceTransport {
    let pages: Int
    /// Earlier pages answer later, so a sequential reader and an unordered one both show.
    let reverseDelay: Bool
    let hangPages: Bool
    private(set) var requested: [Int] = []
    private(set) var served: [Int] = []
    private var released = false
    var onServed: (@Sendable (Int) -> Void)?

    init(pages: Int, reverseDelay: Bool = false, hangPages: Bool = false) {
      self.pages = pages
      self.reverseDelay = reverseDelay
      self.hangPages = hangPages
    }

    func setOnServed(_ handler: @escaping @Sendable (Int) -> Void) { onServed = handler }

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      let envelope = try JSONSerialization.jsonObject(with: request) as! [String: Any]
      let service = envelope["service"] as! [String: Any]
      let method = service["method"] as! String
      let value: Any
      switch method {
      case "server.info":
        value = ["hostname": "h", "home": "/root", "os": "darwin", "methods": []] as [String: Any]
      case "files.list":
        value =
          [
            "entries": [], "omitted": ["Icon\r"], "limited": false, "token": "t", "pages": pages,
          ] as [String: Any]
      case "files.index.open":
        value = [
          "generation": "g", "cursor": 1, "token": "t", "pages": pages, "total": pages,
          "limited": [], "watching": true, "skipped": 0, "depth": 1, "elapsed": 1,
        ] as [String: Any]
      case "files.page":
        let page = (service["payload"] as! [String: Any])["page"] as! Int
        requested.append(page)
        if hangPages { try await Task.sleep(nanoseconds: 60_000_000_000) }
        if reverseDelay { try await Task.sleep(nanoseconds: UInt64(pages - page) * 2_000_000) }
        guard !released else { throw ServerServiceError.remote(code: "stale_cursor", message: "") }
        if page == pages - 1 { released = true }
        served.append(page)
        onServed?(page)
        value = [
          [
            "name": "p\(page)", "path": "/root/p\(page)", "kind": "file", "size": 1,
            "p": "p\(page)", "k": "file", "s": 1,
          ] as [String: Any]
        ]
      default: throw ServerServiceError.unsupported
      }
      return try JSONSerialization.data(withJSONObject: [
        "type": "service",
        "service": [
          "version": 1, "id": service["id"]!,
          "identity": ["serverID": "o", "epoch": "e"], "revision": 0, "result": value,
        ],
      ])
    }
  }

  private final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = true
    var isCurrent: Bool {
      lock.lock()
      defer { lock.unlock() }
      return value
    }
    func expire() {
      lock.lock()
      value = false
      lock.unlock()
    }
  }

  private func list(
    _ transport: Transport, isCurrent: @escaping @Sendable () async -> Bool = { true }
  ) async throws -> FileTreeDirectoryListing {
    let service = ServerFilesService(client: ServerServiceClient(transport: transport))
    let owner = try await service.identity()
    return try await service.list(
      root: "/root", path: "/root", filters: FileTreeFilters(), owner: owner, isCurrent: isCurrent)
  }

  func testBoundedOrderedMapKeepsInputOrderAndLimit() async throws {
    actor Gauge {
      var running = 0
      var peak = 0
      func enter() {
        running += 1
        peak = max(peak, running)
      }
      func leave() { running -= 1 }
    }
    let gauge = Gauge()
    let results = try await boundedOrderedMap(Array(0..<12), limit: 4) { value in
      await gauge.enter()
      try await Task.sleep(nanoseconds: UInt64(12 - value) * 1_000_000)
      await gauge.leave()
      return value
    }
    XCTAssertEqual(results, Array(0..<12))
    let peak = await gauge.peak
    XCTAssertEqual(peak, 4)
  }

  func testPagesLandInOrderAndTheLastPageIsServedLast() async throws {
    struct Entry: Decodable, Sendable { let name: String }
    let transport = Transport(pages: 20, reverseDelay: true)
    let service = ServerFilesService(client: ServerServiceClient(transport: transport))
    let owner = try await service.identity()
    let pages: [[Entry]] = try await service.fetchPages(
      token: "t", pages: 20, root: "/root", owner: owner
    ) {}
    XCTAssertEqual(pages.map { $0.map(\.name) }, (0..<20).map { ["p\($0)"] })
    let served = await transport.served
    XCTAssertEqual(served.last, 19)
    XCTAssertEqual(Set(served), Set(0..<20))
  }

  func testTreeListingReadsEveryPage() async throws {
    let listing = try await list(Transport(pages: 20, reverseDelay: true))
    XCTAssertEqual(listing.entries.count, 20)
    XCTAssertEqual(listing.omitted, ["Icon\r"])
  }

  func testTreeStopsRequestingPagesOnceIdentityIsStale() async throws {
    let transport = Transport(pages: 20, reverseDelay: true)
    let identity = Switch()
    await transport.setOnServed { page in if page == 1 { identity.expire() } }
    do {
      _ = try await list(transport) { identity.isCurrent }
      XCTFail("Accepted a stale listing")
    } catch { XCTAssertEqual(error as? ServerServiceError, .staleIdentity) }
    let requested = await transport.requested
    XCTAssertFalse(requested.contains(19))
    XCTAssertLessThan(requested.count, 20)
  }

  func testTreeRejectsIdentityThatTurnsStaleAfterTheLastPage() async throws {
    let transport = Transport(pages: 6)
    let identity = Switch()
    await transport.setOnServed { page in if page == 5 { identity.expire() } }
    do {
      _ = try await list(transport) { identity.isCurrent }
      XCTFail("Accepted a stale listing")
    } catch { XCTAssertEqual(error as? ServerServiceError, .staleIdentity) }
  }

  func testSearchPagesAllArriveInOrder() async throws {
    let transport = Transport(pages: 20, reverseDelay: true)
    let result = await ServerFilesService(client: ServerServiceClient(transport: transport))
      .rebuild(searchRequest())
    XCTAssertEqual(result.records.count, 20)
    XCTAssertEqual(result.records.map(\.absolutePath), (0..<20).map { "/root/p\($0)" })
    guard case .ready = result.status else { return XCTFail("Not ready") }
    XCTAssertEqual(result.feed, FileSearchIndexFeedToken(generation: "g", cursor: 1))
  }

  func testCancelledSearchStopsIssuingPages() async throws {
    let transport = Transport(pages: 20, hangPages: true)
    let service = ServerFilesService(client: ServerServiceClient(transport: transport))
    let request = searchRequest()
    let task = Task { await service.rebuild(request) }
    while await transport.requested.count < 4 { try await Task.sleep(nanoseconds: 2_000_000) }
    task.cancel()
    let result = await task.value
    guard case .failed = result.status else { return XCTFail("Cancelled search reported a result") }
    XCTAssertTrue(result.records.isEmpty)
    let requested = await transport.requested
    XCTAssertEqual(requested.count, 4)
  }

  private func searchRequest() -> LocalFileSearchIndexRequest {
    LocalFileSearchIndexRequest(
      workspaceID: WorkspaceID("w"), workspaceTabID: WorkspaceTabID("t"), rootPath: "/root",
      sourcePaneContentID: PaneContentID("p"), noise: [])
  }
}
