import Foundation
import IbudoCore
import XCTest

@testable import IbudoServices

final class ServerPortScannerTests: XCTestCase {
  private struct Host: ServerServiceTransport {
    var failScan = false
    var changedEpoch = false
    func exchange(_ data: Data, timeout: TimeInterval) async throws -> Data {
      let outer = try JSONSerialization.jsonObject(with: data) as! [String: Any]
      let request = outer["service"] as! [String: Any]
      let isScan = request["method"] as? String == "ports.scan"
      if isScan && failScan { throw ServerServiceError.disconnected }
      let result: [String: Any] =
        isScan
        ? [
          "listeners": [
            [
              "port": 3000,
              "addresses": [["address": "0.0.0.0"]],
            ],
            [
              "port": 43210, "pid": 123, "command": "node",
              "addresses": [["address": "127.0.0.1"], ["address": "::1", "ipv6": true]],
            ],
          ]
        ]
        : [
          "hostname": "owner-a", "home": "/Users/owner", "os": "darwin", "methods": ["ports.scan"],
        ]
      return try JSONSerialization.data(withJSONObject: [
        "type": "service",
        "service": [
          "version": 1, "id": request["id"]!, "revision": 0,
          "identity": ["serverID": "owner-a", "epoch": isScan && changedEpoch ? "new" : "epoch"],
          "result": result,
        ],
      ])
    }
  }

  func testDecodesTheOwningServersListenersAndDefaultsToRemoteURLPolicy() async {
    let result = await ServerPortScanner(client: ServerServiceClient(transport: Host())).scan()
    XCTAssertEqual(result.status, .ready)
    XCTAssertEqual(
      result.listeners,
      [
        LocalPortListener(port: 3000, endpoints: [LocalPortEndpoint(address: "0.0.0.0")]),
        LocalPortListener(
          port: 43210, pid: 123, command: "node",
          endpoints: [
            LocalPortEndpoint(address: "127.0.0.1"), LocalPortEndpoint(address: "::1", ipv6: true),
          ]),
      ])
    XCTAssertEqual(result.host?.identity.serverID, "owner-a")
    XCTAssertEqual(result.host?.isLocal, false)
  }

  func testUnavailableOwnerDoesNotFallBackToLocalScanning() async {
    let result = await ServerPortScanner(
      client: ServerServiceClient(transport: Host(failScan: true))
    )
    .scan()
    XCTAssertEqual(result.status, .unavailable)
    XCTAssertTrue(result.listeners.isEmpty)
  }

  func testEpochChangeRejectsTheScan() async {
    let result = await ServerPortScanner(
      client: ServerServiceClient(transport: Host(changedEpoch: true))
    )
    .scan()
    XCTAssertEqual(result.status, .unavailable)
    XCTAssertTrue(result.listeners.isEmpty)
  }
}
