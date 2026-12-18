import Foundation
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

extension RemoteServersRuntimeTests {
  func testNetworkReturnKicksTheServerAndReloadsAnUnavailableWorkspace() async throws {
    let remoteID = "mini-installation"
    let owner = ServerIdentity(serverID: remoteID, epoch: "epoch")
    let rows = ServerSessionSnapshot(rows: try SessionRestoreFixture.validTwoTabRows())
    let blocked = SessionPersistenceTransport(
      replies: [.unavailable("storage_bootstrap_required")], identity: owner)
    let ready = SessionPersistenceTransport(replies: [.layout("ready", rows)], identity: owner)
    let viewer = KickRecordingTransport()
    var reads = 0
    let runtime = RemoteServersRuntime(client: .init(transport: viewer)) { _, epoch in
      reads += 1
      return try await Self.load(reads == 1 ? blocked : ready, epoch: epoch)
    }
    configure(runtime) { _ in RecordingClosePolicyTerminalRuntimeAdapter() }
    runtime.apply(
      try listing(UUID(), owner: owner), identity: ServerIdentity(serverID: "local", epoch: "1"))
    try await waitUntil {
      if case .unavailable = runtime.workspaceSections.first?.status { return true }
      return false
    }

    runtime.networkMayHaveChanged()

    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    for _ in 0..<200 where await viewer.methods.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }
    let methods = await viewer.methods
    XCTAssertEqual(methods, ["servers.kick"])
  }

  private actor KickRecordingTransport: ServerServiceTransport {
    private(set) var methods: [String] = []

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      let outer = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
      let service = try XCTUnwrap(outer["service"] as? [String: Any])
      methods.append(try XCTUnwrap(service["method"] as? String))
      let reply: [String: Any] = [
        "version": 1, "id": try XCTUnwrap(service["id"]),
        "identity": ["serverID": "local", "epoch": "1"], "revision": 1,
        "result": [String: String](),
      ]
      return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
    }
  }
}
