import Foundation
import IbudoCore
import XCTest

@testable import IbudoServices

final class ServerPortScannerTests: XCTestCase {
  private struct Host: ServerServiceTransport {
    var failScan = false
    var changedEpoch = false
    var beganScan: @Sendable () -> Void = {}
    func exchange(_ data: Data, timeout: TimeInterval) async throws -> Data {
      let outer = try JSONSerialization.jsonObject(with: data) as! [String: Any]
      let request = outer["service"] as! [String: Any]
      let isScan = request["method"] as? String == "ports.scan"
      if isScan { beganScan() }
      if isScan && failScan { throw ServerServiceError.disconnected }
      let process = LocalPortProcessResult.success(
        stdout: Data("p123\ncnode\ntIPv4\nn127.0.0.1:43210\n".utf8))
      let metadata = LocalPortProcessResult.success(
        stdout: Data("123 /usr/bin/node node server.js\n".utf8))
      let result: [String: Any] =
        isScan
        ? [
          "listeners": try JSONSerialization.jsonObject(with: JSONEncoder().encode(process)),
          "processes": try JSONSerialization.jsonObject(with: JSONEncoder().encode(metadata)),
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

  func testParsesOwningServerResultsAndDefaultsToRemoteURLPolicy() async {
    let scanner = ServerPortScanner(client: ServerServiceClient(transport: Host()))
    let result = await scanner.scan(requestID: nil, generation: 9)
    XCTAssertEqual(result.status, .ready)
    XCTAssertEqual(result.generation, 9)
    XCTAssertEqual(result.listeners.map(\.port), [43210])
    XCTAssertEqual(result.host?.identity.serverID, "owner-a")
    XCTAssertEqual(result.host?.isLocal, false)
  }

  func testUnavailableOwnerDoesNotFallBackToLocalScanning() async {
    let result = await ServerPortScanner(
      client: ServerServiceClient(transport: Host(failScan: true))
    )
    .scan(requestID: nil, generation: 0)
    XCTAssertEqual(result.status, .unavailable)
    XCTAssertTrue(result.listeners.isEmpty)
  }

  func testEpochChangeRejectsTheScan() async {
    let result = await ServerPortScanner(
      client: ServerServiceClient(transport: Host(changedEpoch: true))
    )
    .scan(requestID: nil, generation: 0)
    XCTAssertEqual(result.status, .unavailable)
    XCTAssertTrue(result.listeners.isEmpty)
  }

  func testFreshnessStartsBeforeServerDiscovery() async throws {
    let timestamp = ScanTimestamp()
    let result = await ServerPortScanner(
      client: ServerServiceClient(transport: Host(beganScan: { timestamp.capture() }))
    )
    .scan(requestID: nil, generation: 0)
    XCTAssertLessThanOrEqual(try XCTUnwrap(result.scannedAt), try XCTUnwrap(timestamp.read()))
    XCTAssertEqual(result.freshness?.refreshedAt, result.scannedAt)
  }

  private final class ScanTimestamp: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date?
    func capture() {
      lock.lock()
      value = Date()
      lock.unlock()
    }
    func read() -> Date? {
      lock.lock()
      defer { lock.unlock() }
      return value
    }
  }
}
