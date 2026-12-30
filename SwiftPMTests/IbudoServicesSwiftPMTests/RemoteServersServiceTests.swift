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
        profileID: Stub.profileID, identity: Stub.identity)
      XCTFail("Expected Add to fail")
    } catch {
      XCTAssertEqual(
        error as? ServerServiceError,
        .remoteWithPhase(
          code: "server_not_running", message: "No socket", phase: "findServer"))
    }
  }

  func testAddSendsCustomDisplayName() async throws {
    let service = RemoteServersService(
      client: .init(transport: Stub(expectedAddName: "Studio Mac")))
    let row = try await service.add(
      profileID: Stub.profileID, displayName: "Studio Mac", identity: Stub.identity)
    XCTAssertEqual(row.displayName, "Studio Mac")
  }

  func testAddByCodeAndTheProfileCallsSendExactlyTheirFieldsWithTheLongDeadline() async throws {
    let service = RemoteServersService(client: .init(transport: Stub()))
    let row = try await service.add(
      address: "mini.local", code: "K7QF-3MXD-9HTR", identity: Stub.identity)
    XCTAssertEqual(row.displayName, "Remote")
    try await service.setProfile(Stub.profileID, id: Stub.rowID, identity: Stub.identity)
    try await service.removeProfile(id: Stub.rowID, identity: Stub.identity)
  }

  func testRenameSendsServerIDAndDisplayName() async throws {
    let service = RemoteServersService(client: .init(transport: Stub()))
    try await service.rename("Desk Mac", id: Stub.rowID, identity: Stub.identity)
  }

  func testSetEnabledSendsServerIDAndFlagAndDecodesOffRow() async throws {
    let service = RemoteServersService(client: .init(transport: Stub(expectedEnabled: false)))
    try await service.setEnabled(false, id: Stub.rowID, identity: Stub.identity)

    let enableService = RemoteServersService(
      client: .init(transport: Stub(expectedEnabled: true, listOffRow: true)))
    try await enableService.setEnabled(true, id: Stub.rowID, identity: Stub.identity)

    let snapshot = try await enableService.list()
    let row = try XCTUnwrap(snapshot.value.servers.first)
    XCTAssertEqual(row.status, .off)
    XCTAssertEqual(row.disabled, true)
    XCTAssertFalse(row.isEnabled)
    XCTAssertNil(row.reason)
    XCTAssertNil(row.endpoint)
  }

  func testKickSendsAnEmptyPayload() async throws {
    try await RemoteServersService(client: .init(transport: Stub())).kick(identity: Stub.identity)
  }

  private struct Stub: ServerServiceTransport {
    static let profileID = UUID()
    static let rowID = UUID()
    static let identity = ServerIdentity(serverID: "installation", epoch: "process")
    var expectedAddName: String?
    var expectedEnabled: Bool?
    var listOffRow = false

    private func row(named displayName: String) -> [String: Any] {
      if listOffRow {
        return [
          "id": Self.rowID.uuidString, "profileID": Self.profileID.uuidString,
          "displayName": displayName, "installationID": "remote-installation",
          "disabled": true, "status": "off",
        ]
      }
      return [
        "id": Self.rowID.uuidString, "profileID": Self.profileID.uuidString,
        "displayName": displayName, "installationID": "remote-installation",
        "status": "connected",
        "endpoint": ["socketPath": "/forward/socket", "epoch": "remote-epoch"],
      ]
    }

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
          "servers": [row(named: "Remote")],
        ]
      case "servers.add" where payload["code"] != nil:
        // The server refuses a field it does not know.
        XCTAssertEqual(
          payload as? [String: String], ["address": "mini.local", "code": "K7QF-3MXD-9HTR"])
        XCTAssertEqual(timeout, 30)
        response["result"] = row(named: "Remote")
      case "servers.setProfile":
        XCTAssertEqual(
          payload as? [String: String],
          ["id": Self.rowID.uuidString, "profileID": Self.profileID.uuidString])
        XCTAssertEqual(timeout, 30)
        response["result"] = [String: String]()
      case "servers.removeProfile":
        XCTAssertEqual(payload as? [String: String], ["id": Self.rowID.uuidString])
        XCTAssertEqual(timeout, 30)
        response["result"] = [String: String]()
      case "servers.add":
        var expectedPayload = ["profileID": Self.profileID.uuidString]
        expectedPayload["displayName"] = expectedAddName
        XCTAssertEqual(payload as? [String: String], expectedPayload)
        XCTAssertEqual(timeout, 30)
        if let expectedAddName {
          response["result"] = row(named: expectedAddName)
        } else {
          response["error"] = [
            "code": "server_not_running", "message": "No socket", "phase": "findServer",
          ]
        }
      case "servers.rename":
        XCTAssertEqual(
          payload as? [String: String], ["id": Self.rowID.uuidString, "displayName": "Desk Mac"])
        XCTAssertNotNil(service["identity"])
        response["result"] = [String: String]()
      case "servers.kick":
        XCTAssertTrue(payload.isEmpty)
        XCTAssertNotNil(service["identity"])
        response["result"] = [String: String]()
      case "servers.setEnabled":
        XCTAssertEqual(payload["id"] as? String, Self.rowID.uuidString)
        XCTAssertEqual(payload["enabled"] as? Bool, expectedEnabled)
        XCTAssertNotNil(service["identity"])
        response["result"] = [String: String]()
      default:
        XCTFail("Unexpected server method")
      }
      return try JSONSerialization.data(withJSONObject: ["type": "service", "service": response])
    }
  }
}
