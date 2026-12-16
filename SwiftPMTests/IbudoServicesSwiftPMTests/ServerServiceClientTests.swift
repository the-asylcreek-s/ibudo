import Foundation
import IbudoCore
import XCTest

@testable import IbudoServices

final class ServerServiceClientTests: XCTestCase {
  private struct Stub: ServerServiceTransport {
    var inspectWaitPayload: (@Sendable ([String: Any]) throws -> Void)?
    let change: @Sendable (inout [String: Any]) -> Void

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      let outer = try JSONSerialization.jsonObject(with: request) as! [String: Any]
      let service = outer["service"] as! [String: Any]
      if let inspectWaitPayload {
        XCTAssertEqual(service["method"] as? String, "changes.wait")
        try inspectWaitPayload(XCTUnwrap(service["payload"] as? [String: Any]))
      }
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
    let stub = Stub(
      inspectWaitPayload: { XCTAssertNil($0["domains"]) },
      change: { $0["result"] = [:] })
    let client = ServerServiceClient(transport: stub)
    let cursor = ServerChangeCursor(
      identity: ServerIdentity(serverID: "installation", epoch: "process"), revision: 3)
    let first = try await client.waitForChanges(after: cursor)
    let second = try await client.waitForChanges(after: first)
    XCTAssertEqual(first, second)
    XCTAssertEqual(second.revision, 4)
  }

  func testToolsWaitCarriesTheToolsRevisionAndOtherWaitsOmitIt() async throws {
    let cursor = ServerChangeCursor(
      identity: ServerIdentity(serverID: "installation", epoch: "process"), revision: 3)
    let reply = try await ServerServiceClient(
      transport: Stub(
        inspectWaitPayload: { payload in
          XCTAssertEqual(payload["domains"] as? [String], ["tools"])
          XCTAssertEqual(payload["toolsAfter"] as? UInt64, 7)
          XCTAssertEqual(payload["toolsTerminalID"] as? String, "pane")
        },
        change: { $0["result"] = ["toolsRevision": 7] })
    ).waitForToolsChange(after: cursor, toolsAfter: 7, terminalID: "pane")
    XCTAssertEqual(reply.toolsRevision, 7)
    let oldServer = try await ServerServiceClient(
      transport: Stub(change: { $0["result"] = [:] })
    ).waitForToolsChange(after: cursor, toolsAfter: 7, terminalID: "pane")
    XCTAssertNil(oldServer.toolsRevision, "A server that does not report it leaves the caller to read")
    _ = try await ServerServiceClient(
      transport: Stub(
        inspectWaitPayload: {
          XCTAssertNil($0["toolsAfter"])
          XCTAssertNil($0["toolsTerminalID"])
          XCTAssertNil($0["toolsTerminals"])
        }, change: { $0["result"] = [:] })
    ).waitForChanges(after: cursor, domains: [.session])
  }

  func testToolsTerminalsWaitEncodesTargetsAndDecodesChangedTerminals() async throws {
    let cursor = ServerChangeCursor(
      identity: ServerIdentity(serverID: "installation", epoch: "process"), revision: 3)
    let targets = [ServerToolsWaitTarget(terminalID: "ssh-a", after: 7)]
    let changed = try await ServerServiceClient(
      transport: Stub(
        inspectWaitPayload: { payload in
          XCTAssertEqual(payload["domains"] as? [String], ["tools"])
          let sent = payload["toolsTerminals"] as? [[String: Any]]
          XCTAssertEqual(sent?.count, 1)
          XCTAssertEqual(sent?.first?["terminalID"] as? String, "ssh-a")
          XCTAssertEqual(sent?.first?["after"] as? UInt64, 7)
          XCTAssertNil(payload["toolsAfter"])
          XCTAssertNil(payload["toolsTerminalID"])
        },
        change: { $0["result"] = ["toolsTerminalIDs": ["a"]] })
    ).waitForToolsChange(after: cursor, terminals: targets)
    XCTAssertEqual(changed.toolsTerminalIDs, ["a"])
    let timeout = try await ServerServiceClient(
      transport: Stub(change: { $0["result"] = ["toolsTerminalIDs": [String]()] })
    ).waitForToolsChange(after: cursor, terminals: targets)
    XCTAssertEqual(timeout.toolsTerminalIDs, [])
    let oldServer = try await ServerServiceClient(
      transport: Stub(change: { $0["result"] = [:] })
    ).waitForToolsChange(after: cursor, terminals: targets)
    XCTAssertNil(oldServer.toolsTerminalIDs)
  }

  func testFilteredWaitEncodesDomainNames() async throws {
    let stub = Stub(
      inspectWaitPayload: { payload in
        XCTAssertEqual(payload["after"] as? UInt64, 3)
        XCTAssertEqual(
          payload["domains"] as? [String],
          [
            "session", "snippets", "sshProfiles", "sshConnections", "servers", "activity", "github",
            "storage",
          ])
      },
      change: { $0["result"] = [:] })
    let cursor = ServerChangeCursor(
      identity: ServerIdentity(serverID: "installation", epoch: "process"), revision: 3)
    _ = try await ServerServiceClient(transport: stub).waitForChanges(
      after: cursor,
      domains: [
        .session, .snippets, .sshProfiles, .sshConnections, .servers, .activity, .github, .storage,
      ])
  }
}
