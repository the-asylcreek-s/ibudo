import Foundation
import IbudoCore
import IbudoServices
import XCTest

final class RemoteServersServiceTests: XCTestCase {
  func testListUsesReplyRevisionAndDecodesEndpoint() async throws {
    let snapshot = try await RemoteServersService(client: .init(transport: Stub())).list()
    XCTAssertEqual(snapshot.cursor.revision, 8)
    XCTAssertEqual(snapshot.value.local.protocolVersion, 3)
    let row = try XCTUnwrap(snapshot.value.servers.first)
    XCTAssertEqual(row.profileID, Stub.profileID)
    XCTAssertEqual(row.status, .connected)
    XCTAssertEqual(row.endpoint?.socketPath, "/forward/socket")
    XCTAssertEqual(row.endpoint?.epoch, "remote-epoch")
  }

  func testAddUsesLongDeadlineAndPreservesFailurePhase() async throws {
    do {
      _ = try await RemoteServersService(client: .init(transport: Stub())).add(
        profileID: Stub.profileID, identity: .init(serverID: "installation", epoch: "process"))
      XCTFail("Expected Add to fail")
    } catch {
      XCTAssertEqual(
        error as? ServerServiceError,
        .remoteWithPhase(
          code: "server_not_running", message: "No socket", phase: "findServer"))
    }
  }

  private struct Stub: ServerServiceTransport {
    static let profileID = UUID()

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      let outer = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
      let service = try XCTUnwrap(outer["service"] as? [String: Any])
      var response: [String: Any] = [
        "version": 1, "id": try XCTUnwrap(service["id"]),
        "identity": ["serverID": "installation", "epoch": "process"], "revision": 4,
      ]
      let payload = try XCTUnwrap(service["payload"] as? [String: Any])
      switch service["method"] as? String {
      case "server.info":
        response["result"] = [
          "hostname": "local", "home": "/home", "os": "darwin", "methods": ["servers.list"],
        ]
      case "servers.list":
        XCTAssertTrue(payload.isEmpty)
        XCTAssertNotNil(service["identity"])
        response["revision"] = 8
        response["result"] = [
          "local": ["hostname": "local", "protocolVersion": 3],
          "servers": [
            [
              "id": UUID().uuidString, "profileID": Self.profileID.uuidString,
              "displayName": "Remote", "installationID": "remote-installation",
              "status": "connected",
              "endpoint": ["socketPath": "/forward/socket", "epoch": "remote-epoch"],
            ]
          ],
        ]
      case "servers.add":
        XCTAssertEqual(payload["profileID"] as? String, Self.profileID.uuidString)
        XCTAssertEqual(timeout, 30)
        response["error"] = [
          "code": "server_not_running", "message": "No socket", "phase": "findServer",
        ]
      default:
        XCTFail("Unexpected server method")
      }
      return try JSONSerialization.data(withJSONObject: ["type": "service", "service": response])
    }
  }
}
