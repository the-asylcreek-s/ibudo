import Foundation
import IbudoCore
import IbudoServices
import XCTest

@MainActor
final class RemoteServersRuntimeTests: XCTestCase {
  func testChangeWaitReloadsTheListFromItsReplyRevision() async throws {
    let transport = Stub()
    let runtime = RemoteServersRuntime(client: .init(transport: transport))
    let watching = Task { await runtime.observe() }
    defer { watching.cancel() }

    for _ in 0..<100 {
      if runtime.snapshot?.servers.first?.status == .offline { break }
      try await Task.sleep(for: .milliseconds(10))
    }

    XCTAssertEqual(runtime.snapshot?.servers.first?.status, .offline)
    XCTAssertEqual(runtime.snapshot?.servers.first?.reason?.code, "connection_lost")
    let revisions = await transport.waitRevisions
    XCTAssertEqual(revisions.first, 8)
  }

  func testLostAddReplyChecksForTheSavedProfileWithoutResending() async throws {
    let transport = Stub()
    let runtime = RemoteServersRuntime(client: .init(transport: transport))
    try await runtime.add(profileID: Stub.profileID)
    let addRequests = await transport.addRequests
    XCTAssertEqual(addRequests, 1)
  }

  private actor Stub: ServerServiceTransport {
    static let profileID = UUID()
    private let rowID = UUID()
    private var revision = 8
    private(set) var waitRevisions: [UInt64] = []
    private(set) var addRequests = 0

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      let outer = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
      let service = try XCTUnwrap(outer["service"] as? [String: Any])
      let payload = try XCTUnwrap(service["payload"] as? [String: Any])
      let result: [String: Any]
      let replyRevision: Int
      switch service["method"] as? String {
      case "server.info":
        replyRevision = 1
        result = [
          "hostname": "local", "home": "/home", "os": "darwin", "methods": ["servers.list"],
        ]
      case "servers.list":
        replyRevision = revision
        let rows: [[String: Any]] =
          revision == 8
          ? []
          : [
            [
              "id": rowID.uuidString, "profileID": Self.profileID.uuidString,
              "displayName": "Remote", "installationID": "remote", "status": "offline",
              "reason": ["code": "connection_lost"],
            ]
          ]
        result = ["local": ["hostname": "local", "protocolVersion": 3], "servers": rows]
      case "changes.wait":
        waitRevisions.append(try XCTUnwrap(payload["after"] as? NSNumber).uint64Value)
        if revision == 9 { try await Task.sleep(for: .seconds(30)) }
        revision = 9
        replyRevision = revision
        result = [:]
      case "servers.add":
        addRequests += 1
        revision = 9
        throw ServerServiceError.disconnected
      default:
        XCTFail("Unexpected method")
        throw ServerServiceError.unsupported
      }
      let reply: [String: Any] = [
        "version": 1, "id": try XCTUnwrap(service["id"]),
        "identity": ["serverID": "local", "epoch": "process"], "revision": replyRevision,
        "result": result,
      ]
      return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
    }
  }
}
