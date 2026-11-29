import Foundation
import IbudoCore
import IbudoServices
import XCTest

final class ServerToolOpenServiceTests: XCTestCase {
  func testClaimAndReplyAreBoundToOwnerAndCarryTheClaimToken() async throws {
    let transport = OpenHost()
    let service = ServerToolOpenService(
      client: .init(transport: transport), identity: transport.identity)
    let claim = try await service.claim(tabID: "tab")
    let request = try XCTUnwrap(claim.request)
    let token = try XCTUnwrap(claim.claimToken)
    XCTAssertEqual(request.workspaceTabID, "tab")
    XCTAssertEqual(request.paneContentID, "pane")
    XCTAssertEqual(request.path, "/repo/file")
    XCTAssertEqual(request.rootPath, "/repo")
    XCTAssertNil(request.sshResource)
    XCTAssertEqual(claim.expiresAtUnixMs, 1_800_000_000_000)
    try await service.reply(id: request.id, token: token, failure: "stale pane")
    let methods = await transport.methods
    XCTAssertEqual(methods, ["tools.open.claim", "tools.open.reply"])
  }

  private actor OpenHost: ServerServiceTransport {
    let identity = ServerIdentity(serverID: "owner", epoch: "epoch")
    private(set) var methods: [String] = []

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
      let call = try XCTUnwrap(envelope["service"] as? [String: Any])
      let owner = try XCTUnwrap(call["identity"] as? [String: String])
      XCTAssertEqual(owner, ["serverID": identity.serverID, "epoch": identity.epoch])
      let method = try XCTUnwrap(call["method"] as? String)
      methods.append(method)
      let payload = try XCTUnwrap(call["payload"] as? [String: Any])
      let result: [String: Any]
      if method == "tools.open.claim" {
        XCTAssertGreaterThan(timeout, 20)
        XCTAssertEqual(payload["workspaceTabIDs"] as? [String], ["tab"])
        result = [
          "claimToken": "claim",
          "expiresAtUnixMs": 1_800_000_000_000,
          "request": [
            "id": "request", "workspaceTabID": "tab", "paneContentID": "pane",
            "path": "/repo/file", "rootPath": "/repo",
          ],
        ]
      } else {
        XCTAssertEqual(
          payload as? [String: String],
          ["id": "request", "claimToken": "claim", "failure": "stale pane"])
        result = [:]
      }
      return try JSONSerialization.data(withJSONObject: [
        "type": "service",
        "service": [
          "id": try XCTUnwrap(call["id"] as? String), "version": 1, "revision": 1,
          "result": result, "identity": owner,
        ],
      ])
    }
  }
}
