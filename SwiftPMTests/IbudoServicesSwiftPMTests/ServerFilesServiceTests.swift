import Foundation
import IbudoCore
import XCTest

@testable import IbudoServices

final class ServerFilesServiceTests: XCTestCase {
  private actor Transport: ServerServiceTransport {
    var installation = "owner"
    var epoch = "epoch"
    var methods: [String] = []
    var listNoise: [[String]?] = []
    let unavailable: Bool
    let watchedDirectories: [String]?
    let watchesOneWrite: Bool
    var restartsBeforeEveryStat = false
    init(
      unavailable: Bool = false, watchedDirectories: [String]? = nil, watchesOneWrite: Bool = false
    ) {
      self.unavailable = unavailable
      self.watchedDirectories = watchedDirectories
      self.watchesOneWrite = watchesOneWrite
    }
    func changeOwner() { installation = "other" }
    func changeEpoch() { epoch += "+" }
    func restartBeforeEveryStat() { restartsBeforeEveryStat = true }
    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      if unavailable { throw ServerServiceError.disconnected }
      let envelope = try JSONSerialization.jsonObject(with: request) as! [String: Any]
      let service = envelope["service"] as! [String: Any]
      let method = service["method"] as! String
      methods.append(method)
      if method == "files.stat" {
        if restartsBeforeEveryStat { changeEpoch() }
        if (service["identity"] as! [String: String])["epoch"] != epoch {
          return try reply(
            to: service,
            with: [
              "error": [
                "code": "stale_identity", "message": "stale", "phase": "before_execution",
              ]
            ])
        }
      }
      let value: Any
      switch method {
      case "server.info":
        value =
          ["hostname": "host", "home": "/owner", "os": "darwin", "methods": []] as [String: Any]
      case "files.stat":
        value = ["kind": "file", "size": 5] as [String: Any]
      case "files.list":
        listNoise.append((service["payload"] as! [String: Any])["noise"] as? [String])
        value =
          [
            "entries": [
              ["name": "file10.txt", "kind": "file", "size": 10],
              ["name": "file2.txt", "kind": "file", "size": 2],
              ["name": "folder", "kind": "directory", "size": 0],
              ["name": ".hidden", "kind": "file", "size": 1],
            ], "limited": false, "token": "", "pages": 0,
          ] as [String: Any]
      case "files.read":
        value =
          [
            "kind": "file", "size": 5, "offset": 0,
            "data": Data("hi".utf8).base64EncodedString(), "revision": "revision", "hasMore": false,
          ] as [String: Any]
      case "files.watch":
        let payload = service["payload"] as! [String: Any]
        let after = payload["after"] as! Int
        // One write seen by the third poll; the fourth fails, which ends a test's list of events.
        if watchesOneWrite, after == 3 { throw ServerServiceError.disconnected }
        var reply: [String: Any] = [
          "after": after + 1, "changed": watchesOneWrite ? after == 2 : after != 0,
        ]
        reply["directories"] = watchedDirectories
        if watchedDirectories?.contains("Expanded") == true {
          reply["invalidatedDirectories"] = ["Expanded"]
        }
        value = reply
      default: throw ServerServiceError.unsupported
      }
      return try reply(to: service, with: ["result": value])
    }
    private func reply(to service: [String: Any], with body: [String: Any]) throws -> Data {
      var response: [String: Any] = [
        "version": 1, "id": service["id"]!,
        "identity": ["serverID": installation, "epoch": epoch], "revision": 0,
      ]
      response.merge(body) { _, new in new }
      return try JSONSerialization.data(withJSONObject: ["type": "service", "service": response])
    }
  }

  func testALaterOpenSkipsServerInfo() async throws {
    let transport = Transport()
    let service = ServerFilesService(client: ServerServiceClient(transport: transport))

    _ = try await service.openingStat(root: "/root", path: "/root/file")
    _ = try await service.openingStat(root: "/root", path: "/root/file")

    let methods = await transport.methods
    XCTAssertEqual(methods, ["server.info", "files.stat", "files.stat"])
  }

  func testAnOpenAfterAServerRestartRunsOnceMoreOnTheNewRun() async throws {
    let transport = Transport()
    let service = ServerFilesService(client: ServerServiceClient(transport: transport))
    let first = try await service.openingStat(root: "/root", path: "/root/file")
    await transport.changeEpoch()

    let next = try await service.openingStat(root: "/root", path: "/root/file")

    XCTAssertNotEqual(next.identity.epoch, first.identity.epoch)
    let methods = await transport.methods
    XCTAssertEqual(
      methods, ["server.info", "files.stat", "files.stat", "server.info", "files.stat"])
  }

  func testASecondStaleRefusalSurfaces() async throws {
    let transport = Transport()
    await transport.restartBeforeEveryStat()
    let service = ServerFilesService(client: ServerServiceClient(transport: transport))

    do {
      _ = try await service.openingStat(root: "/root", path: "/root/file")
      XCTFail("Accepted a refused stat")
    } catch { XCTAssertEqual(error as? ServerServiceError, .staleIdentity) }

    let methods = await transport.methods
    XCTAssertEqual(methods.filter { $0 == "files.stat" }.count, 2)
  }

  func testListingSendsTheNoiseNamesAndNoneWithNoiseShown() async throws {
    let transport = Transport()
    let service = ServerFilesService(client: ServerServiceClient(transport: transport))
    let owner = try await service.identity()

    for showNoise in [false, true] {
      _ = try await service.list(
        root: "/root", path: "/root",
        filters: FileTreeFilters(showStaticNoise: showNoise, noise: ["Pods"]), owner: owner)
    }

    let sent = await transport.listNoise
    XCTAssertEqual(sent, [["Pods"], []])
  }

  func testServerListingUsesClientFilteringAndNaturalSort() async throws {
    let transport = Transport()
    let service = ServerFilesService(client: ServerServiceClient(transport: transport))
    let result = await service.list(try request())
    guard case .loaded(let listing, _) = result.state else { return XCTFail("Missing listing") }
    XCTAssertEqual(listing.entries.map(\.name), ["folder", "file2.txt", "file10.txt"])
    let methods = await transport.methods
    XCTAssertEqual(methods, ["server.info", "files.list"])
  }

  func testUnavailableServerNeverReadsExistingViewerDirectory() async throws {
    let root = FileManager.default.temporaryDirectory.path
    let service = ServerFilesService(
      client: ServerServiceClient(transport: Transport(unavailable: true)))
    let result = await service.list(try request(root: root))
    guard case .failed = result.state else { return XCTFail("Must not fall back to local listing") }
  }

  func testInstallationStaysPinnedWhileEpochCanRefresh() async throws {
    let transport = Transport()
    let service = ServerFilesService(client: ServerServiceClient(transport: transport))
    let first = try await service.identity()
    await transport.changeEpoch()
    let next = try await service.identity()
    XCTAssertEqual(first.serverID, next.serverID)
    XCTAssertNotEqual(first.epoch, next.epoch)
    await transport.changeOwner()
    do {
      _ = try await service.identity()
      XCTFail("Accepted another owner")
    } catch { XCTAssertEqual(error as? ServerServiceError, .staleIdentity) }
  }

  func testMalformedChunkCannotBecomePreviewBytes() async throws {
    let service = ServerFilesService(client: ServerServiceClient(transport: Transport()))
    let owner = try await service.identity()
    do {
      _ = try await service.read(root: "/root", path: "/root/file", offset: 0, identity: owner)
      XCTFail("Accepted inconsistent length")
    } catch { XCTAssertEqual(error as? ServerServiceError, .invalidResponse) }
  }

  func testTreeWatchHandlesBothPreciseAndLegacyReplies() async throws {
    let scope = try LocalFileWatchScope.treeRoot(
      workspaceID: "workspace", workspaceTabID: "tab", rootPath: "/owner", sourcePaneContentID: "pane")
    for directories: [String]? in [nil, [], [".", "Expanded"]] {
      let service = ServerFilesService(
        client: ServerServiceClient(transport: Transport(watchedDirectories: directories)))
      let subscription = await LocalFileWatchService(source: ServerFilesWatchSource(service: service, changePacing: .zero))
        .startWatching(scope)
      defer { subscription.stop() }
      var items = subscription.items.makeAsyncIterator()
      guard case .event(let baseline) = await items.next(),
        case .event(let change) = await items.next()
      else { return XCTFail("Missing watch events") }
      XCTAssertEqual(baseline.kind, .rescan)
      XCTAssertEqual(change.kind, directories == nil ? .rescan : .directoryChanges)
      XCTAssertEqual(change.changedPaths, directories?.map { $0 == "." ? "/owner" : "/owner/" + $0 } ?? ["/owner"])
      XCTAssertEqual(change.invalidatedDirectories, directories?.contains("Expanded") == true ? ["/owner/Expanded"] : [])
    }
  }

  func testPreviewWatchRereadsTheFileAtItsFirstBaseline() async throws {
    let scope = try LocalFileWatchScope.previewPane(
      workspaceID: "workspace", workspaceTabID: "tab", paneID: "preview",
      context: FilePreviewPaneContext(location: try LocalFileLocation(path: "/owner/file.txt")),
      recoveryRootPath: "/owner")
    let service = ServerFilesService(
      client: ServerServiceClient(transport: Transport(watchesOneWrite: true)))
    let subscription = await LocalFileWatchService(source: ServerFilesWatchSource(service: service))
      .startWatching(scope)
    defer { subscription.stop() }
    var events: [LocalFileWatchEvent] = []
    for await item in subscription.items {
      guard case .event(let event) = item else { break }
      events.append(event)
    }
    // The baseline and the write; a write before the baseline is in no later answer.
    XCTAssertEqual(events.map(\.kind), [.rescan, .rescan])
    XCTAssertEqual(events.first?.changedPaths, ["/owner/file.txt"])
  }

  func testWatchRoundsShareOneHandshake() async throws {
    let scope = try LocalFileWatchScope.treeRoot(
      workspaceID: "workspace", workspaceTabID: "tab", rootPath: "/owner", sourcePaneContentID: "pane")
    let transport = Transport()
    let service = ServerFilesService(client: ServerServiceClient(transport: transport))
    let subscription = await LocalFileWatchService(source: ServerFilesWatchSource(service: service, changePacing: .zero))
      .startWatching(scope)
    defer { subscription.stop() }
    var items = subscription.items.makeAsyncIterator()
    for _ in 0..<6 { _ = await items.next() }
    let methods = await transport.methods
    XCTAssertGreaterThanOrEqual(methods.filter { $0 == "files.watch" }.count, 6)
    XCTAssertEqual(methods.filter { $0 == "server.info" }.count, 1)
  }

  private func request(root: String = "/owner") throws -> LocalFileTreeListRequest {
    LocalFileTreeListRequest(
      identity: try FileTreeRequestIdentity(
        workspaceID: WorkspaceID("workspace"),
        workspaceTabID: WorkspaceTabID("tab"), panelMode: .files, rootPath: root,
        directoryPath: root,
        sourcePaneContentID: PaneContentID("pane"), contextGeneration: .initial,
        requestID: FileTreeRequestID("request")))
  }
}

final class ServerFilesSearchRecordTests: XCTestCase {
  private func record(_ path: String, root: String = "/repo") throws -> FileSearchRecord {
    try ServerFilesService.indexRecord(
      relativePath: path, kind: "file", size: 3, modified: 1, root: root, generation: .initial)
  }

  func testACleanRelativePathBuildsTheSameRecordAsTheValidatingInit() throws {
    for path in ["a.txt", "src/App.swift", ".hidden/x", "node_modules/p/i.js"] {
      let expected = try FileSearchRecord(
        rootPath: "/repo", absolutePath: "/repo/" + path, kind: .file, byteSize: 3,
        modificationDate: Date(timeIntervalSince1970: 1))
      XCTAssertEqual(try record(path), expected, path)
    }
    let atRoot = try FileSearchRecord(
      rootPath: "/", absolutePath: "/etc/hosts", kind: .file, byteSize: 3,
      modificationDate: Date(timeIntervalSince1970: 1))
    XCTAssertEqual(try record("etc/hosts", root: "/"), atRoot)
  }

  func testAPathThatIsNotCleanIsStillValidated() throws {
    XCTAssertThrowsError(try record("../escape.txt"))
    // The validating init normalizes this one, so the record is the clean path's.
    XCTAssertEqual(try record("src/./a.txt").relativePath, "src/a.txt")
  }
}
