import Foundation
import IbudoCore
import XCTest

@testable import IbudoServices

final class ServerFilesServiceTests: XCTestCase {
  private actor Transport: ServerServiceTransport {
    var installation = "owner"
    var epoch = "epoch"
    var methods: [String] = []
    let unavailable: Bool
    init(unavailable: Bool = false) { self.unavailable = unavailable }
    func changeOwner() { installation = "other" }
    func changeEpoch() { epoch = "next" }
    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      if unavailable { throw ServerServiceError.disconnected }
      let envelope = try JSONSerialization.jsonObject(with: request) as! [String: Any]
      let service = envelope["service"] as! [String: Any]
      let method = service["method"] as! String
      methods.append(method)
      let value: Any
      switch method {
      case "server.info":
        value =
          ["hostname": "host", "home": "/owner", "os": "darwin", "methods": []] as [String: Any]
      case "files.list":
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
      default: throw ServerServiceError.unsupported
      }
      return try JSONSerialization.data(withJSONObject: [
        "type": "service",
        "service": [
          "version": 1, "id": service["id"]!,
          "identity": ["serverID": installation, "epoch": epoch],
          "revision": 0, "result": value,
        ],
      ])
    }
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
