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
    XCTAssertEqual(claim.expiresInMs, 4_000)
    try await service.reply(id: request.id, token: token, failure: "stale pane")
    let methods = await transport.methods
    XCTAssertEqual(methods, ["tools.open.claim", "tools.open.reply"])
  }

  func testLocalOwnerRestartKeepsClaimingFromTheReplacementEpoch() async throws {
    let launch = ServerIdentity(serverID: "owner", epoch: "launch")
    let transport = RestartedHost(identity: .init(serverID: "owner", epoch: "replacement"))
    let info = try JSONDecoder().decode(ServerInfo.self, from: JSONSerialization.data(withJSONObject: [
      "hostname": "owner", "home": "/home", "os": "darwin", "methods": [],
      "directOwnerGUI": true, "serverOwnedStorage": true,
    ]))
    let client = try ServerServiceClient(transport: transport)
      .pinLocalOwner(.init(info: info, cursor: .init(identity: launch, revision: 0)))
    let service = ServerToolOpenService(client: client, identity: launch)

    let claim = try await service.claim(tabID: "tab")
    XCTAssertEqual(claim.claimToken, "claim")
    try await service.reply(id: "request", token: "claim", failure: nil)
    let calls = await transport.calls
    XCTAssertEqual(calls, [
      "tools.open.claim@launch", "server.info@", "tools.open.claim@replacement",
      "tools.open.reply@replacement",
    ])
  }

  private actor RestartedHost: ServerServiceTransport {
    let identity: ServerIdentity
    private(set) var calls: [String] = []

    init(identity: ServerIdentity) { self.identity = identity }

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
      let call = try XCTUnwrap(envelope["service"] as? [String: Any])
      let method = try XCTUnwrap(call["method"] as? String)
      let epoch = (call["identity"] as? [String: String])?["epoch"]
      calls.append("\(method)@\(epoch ?? "")")
      var reply: [String: Any] = [
        "id": try XCTUnwrap(call["id"] as? String), "version": 1, "revision": 1,
        "identity": ["serverID": identity.serverID, "epoch": identity.epoch],
      ]
      switch method {
      case "server.info":
        reply["result"] = [
          "hostname": "owner", "home": "/home", "os": "darwin", "methods": [],
          "directOwnerGUI": true, "serverOwnedStorage": true,
        ]
      case _ where epoch != identity.epoch:
        reply["error"] = [
          "code": "stale_identity", "message": "restarted", "phase": "before_execution",
        ]
      case "tools.open.claim":
        reply["result"] = ["claimToken": "claim", "expiresInMs": 4_000]
      default:
        reply["result"] = [String: Any]()
      }
      return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
    }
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
          "expiresInMs": 4_000,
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
