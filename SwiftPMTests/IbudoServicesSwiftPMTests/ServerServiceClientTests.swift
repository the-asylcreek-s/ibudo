import Foundation
import IbudoCore
import XCTest

@testable import IbudoServices

final class ServerServiceClientTests: XCTestCase {
  private struct Stub: ServerServiceTransport {
    let change: @Sendable (inout [String: Any]) -> Void

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      let outer = try JSONSerialization.jsonObject(with: request) as! [String: Any]
      let service = outer["service"] as! [String: Any]
      var response: [String: Any] = [
        "version": 1, "id": service["id"]!,
        "identity": ["serverID": "installation", "epoch": "process"], "revision": 4,
        "result": [
          "hostname": "host", "home": "/home/owner", "os": "darwin",
          "methods": ["server.info", "changes.wait"],
        ],
      ]
      change(&response)
      return try JSONSerialization.data(withJSONObject: ["type": "service", "service": response])
    }
  }

  func testHandshakeBindsInstallationAndEpoch() async throws {
    let handshake = try await ServerServiceClient(transport: Stub { _ in }).handshake(
      expectedServerID: "installation")
    XCTAssertEqual(
      handshake.cursor.identity, ServerIdentity(serverID: "installation", epoch: "process"))
    XCTAssertEqual(handshake.cursor.revision, 4)
    XCTAssertEqual(handshake.info.hostname, "host")
  }

  func testRejectsWrongRequestID() async throws {
    do {
      _ = try await ServerServiceClient(
        transport: Stub {
          $0["id"] = "wrong"
          $0["version"] = 2
        }
      ).handshake()
      XCTFail("accepted wrong request")
    } catch { XCTAssertEqual(error as? ServerServiceError, .requestMismatch) }
  }

  func testRejectsWrongVersionAndInstallation() async throws {
    for (version, mismatch) in [(0, ServerWireVersionMismatch.remoteLower), (2, .viewerLower)] {
      let client = ServerServiceClient(
        transport: Stub {
          $0["version"] = version
          $0["result"] = ["futureShape": true]
        })
      do {
        _ = try await client.handshake()
        XCTFail("accepted version \(version)")
      } catch {
        XCTAssertEqual(error as? ServerServiceError, .versionMismatch(mismatch))
      }
    }
    do {
      _ = try await ServerServiceClient(transport: Stub { _ in }).handshake(
        expectedServerID: "other")
      XCTFail("accepted installation")
    } catch { XCTAssertEqual(error as? ServerServiceError, .staleIdentity) }
  }

  func testWaitRejectsOldEpoch() async throws {
    do {
      _ = try await ServerServiceClient(transport: Stub { $0["result"] = [:] }).waitForChanges(
        after: ServerChangeCursor(
          identity: ServerIdentity(serverID: "installation", epoch: "old"), revision: 0))
      XCTFail("accepted old epoch")
    } catch { XCTAssertEqual(error as? ServerServiceError, .staleIdentity) }
  }

  func testSuccessiveWaitsPreserveCursor() async throws {
    let client = ServerServiceClient(transport: Stub { $0["result"] = [:] })
    let cursor = ServerChangeCursor(
      identity: ServerIdentity(serverID: "installation", epoch: "process"), revision: 3)
    let first = try await client.waitForChanges(after: cursor)
    let second = try await client.waitForChanges(after: first)
    XCTAssertEqual(first, second)
    XCTAssertEqual(second.revision, 4)
  }
}
