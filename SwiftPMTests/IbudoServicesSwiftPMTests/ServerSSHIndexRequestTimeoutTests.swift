import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

struct ServerSSHIndexRequestTimeoutTests {
  /// The Unix transport refuses a longer deadline at once with `timeout`, so a request over it can never
  /// reach the owner: every index request, the helper's long poll included, must fit under it.
  @Test
  func everyIndexRequestFitsTheTransportDeadline() async throws {
    let transport = IndexTimeoutRecorder()
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    let requests: [SSHFileIndexRequest] = [
      .open(root: "/repo"), .page(root: "/repo", token: "t", page: 0),
      .refresh(root: "/repo", indexGeneration: "g", cursor: 1),
      .changes(root: "/repo", indexGeneration: "g", cursor: 1),
    ]
    for request in requests {
      _ = try? await service.indexRequest(
        request, resource: ServerSSHConnectionServiceTests.resource, sessionID: "session")
    }
    let timeouts = await transport.timeouts
    #expect(timeouts.keys.sorted() == [
      "ssh.files.index.changes", "ssh.files.index.open", "ssh.files.index.page", "ssh.files.index.refresh",
    ])
    for (method, timeout) in timeouts {
      #expect(timeout <= UnixServerServiceTransport.maxTimeout, "\(method) asks for \(timeout) s")
    }
    // The long poll must outlast the helper's own 20 s wait.
    #expect(try #require(timeouts["ssh.files.index.changes"]) > 20)
  }
}

private actor IndexTimeoutRecorder: ServerServiceTransport {
  var timeouts: [String: TimeInterval] = [:]

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try #require(envelope["service"] as? [String: Any])
    let method = try #require(service["method"] as? String)
    var reply: [String: Any] = [
      "version": 1, "id": try #require(service["id"] as? String),
      "identity": ["serverID": "owner", "epoch": "epoch"], "revision": 0,
    ]
    if method == "server.info" {
      reply["result"] = ["hostname": "owner", "home": "/home/owner", "os": "darwin", "methods": []]
    } else {
      timeouts[method] = timeout
      reply["error"] = ["code": "stale_session", "message": "Stale"]
    }
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
  }
}
