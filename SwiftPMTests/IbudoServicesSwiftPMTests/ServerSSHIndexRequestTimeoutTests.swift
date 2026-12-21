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
      .changes(root: "/repo", indexGeneration: "g", cursor: 1), .watch(root: "/repo", after: 1),
      .watchPaths(root: "/repo", after: 1),
    ]
    for request in requests {
      _ = try? await service.indexRequest(
        request, resource: ServerSSHConnectionServiceTests.resource, sessionID: "session")
    }
    let timeouts = await transport.timeouts
    #expect(timeouts.keys.sorted() == [
      "ssh.files.index.changes", "ssh.files.index.open", "ssh.files.index.page", "ssh.files.index.refresh",
      "ssh.files.watch",
    ])
    for (method, timeout) in timeouts {
      #expect(timeout <= UnixServerServiceTransport.maxTimeout, "\(method) asks for \(timeout) s")
    }
    // The long poll must outlast the helper's own 20 s wait.
    #expect(try #require(timeouts["ssh.files.index.changes"]) > 20)
    #expect(try #require(timeouts["ssh.files.watch"]) > 20)
  }

  @Test
  func aPreviewWatchAsksForThePathsView() async throws {
    let transport = IndexTimeoutRecorder()
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    for request in [SSHFileIndexRequest.watch(root: "/repo", after: 1), .watchPaths(root: "/repo", after: 1)] {
      _ = try? await service.indexRequest(
        request, resource: ServerSSHConnectionServiceTests.resource, sessionID: "session")
    }
    #expect(await transport.watchViews == [nil, "paths"])
  }

  /// The local index long poll goes over the same transport, and must outlast the server's 24 s wait.
  @Test
  func theLocalIndexLongPollFitsTheTransportDeadline() async throws {
    let transport = IndexTimeoutRecorder()
    let service = ServerFilesService(client: ServerServiceClient(transport: transport))
    _ = try? await service.indexChanges(
      rootPath: "/repo", token: FileSearchIndexFeedToken(generation: "g", cursor: 1), generation: .initial)
    let timeout = try #require(await transport.timeouts["files.index.changes"])
    #expect(timeout <= UnixServerServiceTransport.maxTimeout)
    #expect(timeout > 24)
  }
}

private actor IndexTimeoutRecorder: ServerServiceTransport {
  var timeouts: [String: TimeInterval] = [:]
  /// The `view` each watch call named, in call order; nil when it named none.
  var watchViews: [String?] = []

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
      if method == "ssh.files.watch" {
        watchViews.append((service["payload"] as? [String: Any])?["view"] as? String)
      }
      reply["error"] = ["code": "stale_session", "message": "Stale"]
    }
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
  }
}
