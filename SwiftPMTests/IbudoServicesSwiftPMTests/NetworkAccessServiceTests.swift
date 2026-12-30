import Foundation
import IbudoCore
import IbudoServices
import XCTest

final class NetworkAccessServiceTests: XCTestCase {
  func testReadDecodesTheReplyAndLeavesOutRoutesItDoesNotKnow() async throws {
    let service = NetworkAccessService(client: .init(transport: Stub()))
    let reading = try await service.read()
    let state = try XCTUnwrap(reading).value

    XCTAssertTrue(state.enabled)
    XCTAssertEqual(state.port, 2704)
    XCTAssertNil(state.error)
    XCTAssertNil(state.pairing)
    XCTAssertEqual(state.addresses.map(\.address), ["10.0.10.10"])
    XCTAssertEqual(state.addresses.map(\.kind), [.lan])
    XCTAssertEqual(state.devices.map(\.route), [nil, .vpn])
    XCTAssertNil(state.devices.first?.lastSeenAt)
    // Go writes up to nine digits of a second.
    XCTAssertNotNil(
      ISO8601Timestamp.date(from: try XCTUnwrap(state.devices.last?.lastSeenAt)))
  }

  func testAServerWithoutNetworkConnectionsIsNotAskedForThem() async throws {
    let service = NetworkAccessService(client: .init(transport: Stub(methods: ["servers.list"])))
    let reading = try await service.read()
    XCTAssertNil(reading)
  }

  func testChangesSendTheirPayloads() async throws {
    let service = NetworkAccessService(client: .init(transport: Stub()))
    try await service.setEnabled(true, identity: Stub.identity)
    try await service.cancelPairing(identity: Stub.identity)
    try await service.removeDevice("0123", identity: Stub.identity)
    let code = try await service.startPairing(identity: Stub.identity)
    XCTAssertEqual(code.code, "K7QF3MXD9HTR")
    XCTAssertEqual(code.address, "mini.local")
  }

  func testWaitsForTheNetworkDomain() async throws {
    let service = NetworkAccessService(client: .init(transport: Stub()))
    let cursor = try await service.waitForChanges(
      after: .init(identity: Stub.identity, revision: 4))
    XCTAssertEqual(cursor.revision, 4)
  }

  private struct Stub: ServerServiceTransport {
    static let identity = ServerIdentity(serverID: "installation", epoch: "process")
    var methods = ["network.read"]

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      let outer = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
      let service = try XCTUnwrap(outer["service"] as? [String: Any])
      let payload = try XCTUnwrap(service["payload"] as? [String: Any])
      let result: [String: Any]
      switch service["method"] as? String {
      case "server.info":
        result = ["hostname": "mini", "home": "/home", "os": "darwin", "methods": methods]
      case "network.read":
        XCTAssertTrue(payload.isEmpty)
        result = [
          "enabled": true, "listening": true, "port": 2704,
          "addresses": [
            ["address": "10.0.10.10", "kind": "lan"], ["address": "2001:db8::1", "kind": "new"],
          ],
          "devices": [
            [
              "id": "0123", "name": "book", "deviceKind": "laptop",
              "addedAt": "2026-12-30T01:02:03Z", "connected": true, "route": "new",
            ],
            [
              "id": "4567", "name": "studio", "deviceKind": "studio",
              "addedAt": "2026-12-30T01:02:03Z", "connected": true, "route": "vpn",
              "lastSeenAt": "2026-12-30T01:02:03.123456789Z",
            ],
          ],
        ]
      case "network.setEnabled":
        XCTAssertEqual(payload as? [String: Bool], ["enabled": true])
        result = [:]
      case "network.startPairing":
        XCTAssertTrue(payload.isEmpty)
        result = [
          "code": "K7QF3MXD9HTR", "address": "mini.local", "expiresAt": "2026-12-30T01:10:00Z",
        ]
      case "network.cancelPairing":
        XCTAssertTrue(payload.isEmpty)
        result = [:]
      case "network.removeDevice":
        XCTAssertEqual(payload as? [String: String], ["id": "0123"])
        result = [:]
      case "changes.wait":
        XCTAssertEqual(payload["domains"] as? [String], ["network"])
        result = [:]
      default:
        XCTFail("Unexpected method")
        result = [:]
      }
      let response: [String: Any] = [
        "version": 1, "id": try XCTUnwrap(service["id"]),
        "identity": ["serverID": "installation", "epoch": "process"], "revision": 4,
        "result": result,
      ]
      return try JSONSerialization.data(withJSONObject: ["type": "service", "service": response])
    }
  }
}
