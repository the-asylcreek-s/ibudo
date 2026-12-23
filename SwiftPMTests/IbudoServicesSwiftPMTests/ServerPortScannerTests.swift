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
    let result = await ServerPortScanner(client: ServerServiceClient(transport: Host())).scan(nil)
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
    .scan(nil)
    XCTAssertEqual(result.status, .unavailable)
    XCTAssertTrue(result.listeners.isEmpty)
  }

  func testEpochChangeRejectsTheScan() async {
    let result = await ServerPortScanner(
      client: ServerServiceClient(transport: Host(changedEpoch: true))
    )
    .scan(nil)
    XCTAssertEqual(result.status, .unavailable)
    XCTAssertTrue(result.listeners.isEmpty)
  }

  private final class SSHHost: ServerServiceTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [[String: Any]] = []
    let failure: String?

    init(failure: String? = nil) { self.failure = failure }

    var requests: [[String: Any]] { lock.withLock { sent } }

    func exchange(_ data: Data, timeout: TimeInterval) async throws -> Data {
      let outer = try JSONSerialization.jsonObject(with: data) as! [String: Any]
      let request = outer["service"] as! [String: Any]
      lock.withLock { sent.append(request) }
      var reply: [String: Any] = [
        "version": 1, "id": request["id"]!, "revision": 0,
        "identity": ["serverID": "owner-a", "epoch": "epoch"],
      ]
      if let failure {
        reply["error"] = ["code": failure, "message": "failed"]
      } else {
        reply["result"] = ["listeners": [["port": 8080, "addresses": [["address": "::"]]]]]
      }
      return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
    }
  }

  private func target(connected: Bool = true, sessionID: String? = "session") -> PortScanTarget {
    PortScanTarget(
      paneID: PaneContentID("pane"), hostName: "build box",
      resource: ServerSSHConnectionResource(
        owner: ServerIdentity(serverID: "owner-a", epoch: "epoch"), connectionID: "connection",
        generation: "generation", terminalID: "terminal", profileID: "profile", profileRevision: 1),
      connected: connected, sessionID: sessionID)
  }

  func testScansAnSSHHostOverItsOwnersConnection() async throws {
    let host = SSHHost()
    let result = await ServerPortScanner(client: ServerServiceClient(transport: host))
      .scan(target())
    XCTAssertEqual(result.status, .ready)
    XCTAssertEqual(result.listeners.map(\.port), [8080])
    XCTAssertEqual(result.target, target())
    XCTAssertNil(result.host)
    let request = try XCTUnwrap(host.requests.first)
    XCTAssertEqual(request["method"] as? String, "ssh.ports.scan")
    XCTAssertEqual(
      request["payload"] as? [String: String],
      ["connectionID": "connection", "generation": "generation", "sessionID": "session"])
    XCTAssertEqual(
      request["identity"] as? [String: String], ["serverID": "owner-a", "epoch": "epoch"])
  }

  func testSSHHostFailuresSayWhatToDo() async {
    for (code, status) in [
      ("stale_generation", LocalPortScanStatus.notConnected),
      ("helper_unavailable", .helperNotReady),
      ("stale_session", .helperNotReady),
      ("unsupported_method", .helperOutdated),
      ("timeout", .unavailable),
    ] {
      let result = await ServerPortScanner(
        client: ServerServiceClient(transport: SSHHost(failure: code))
      )
      .scan(target())
      XCTAssertEqual(result.status, status, code)
      XCTAssertEqual(result.target, target())
    }
  }

  func testAPaneThatCannotScanSendsNothing() async {
    let host = SSHHost()
    let scanner = ServerPortScanner(client: ServerServiceClient(transport: host))
    let disconnected = await scanner.scan(target(connected: false))
    XCTAssertEqual(disconnected.status, .notConnected)
    let starting = await scanner.scan(target(sessionID: nil))
    XCTAssertEqual(starting.status, .helperNotReady)
    XCTAssertTrue(host.requests.isEmpty)
  }
}
