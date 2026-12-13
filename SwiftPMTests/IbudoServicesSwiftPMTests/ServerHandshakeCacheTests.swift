import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

struct ServerHandshakeCacheTests {
  private let resource = ServerSSHConnectionResource(
    owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: "connection",
    generation: "generation", terminalID: "terminal", profileID: "profile", profileRevision: 1)

  private func uploadPayload(chunk: Int) throws -> Data {
    var request = ServerSSHUploadRequest(resource: resource, sessionID: "helper")
    request.id = "11111111-2222-3333-4444-555555555555"
    request.offset = Int64(chunk) * 1_024
    request.data = Data(repeating: UInt8(chunk % 255), count: 1_024)
    return try JSONEncoder().encode(request)
  }

  @Test
  func hundredUploadChunksShareOneHandshake() async throws {
    let transport = IdentityTransport()
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    for chunk in 0..<100 {
      _ = try await service.transferRequest(
        resource: resource, sessionID: "helper", method: "ssh.upload.append",
        payload: uploadPayload(chunk: chunk))
    }
    #expect(await transport.count("server.info") == 1)
    #expect(await transport.count("ssh.upload.append") == 100)
    // The chunk reaches the owner exactly as the caller encoded it.
    #expect(await transport.lastAppendData == Data(repeating: 99, count: 1_024))
  }

  @Test
  func staleIdentityRehandshakesBeforeTheNextCall() async throws {
    let transport = IdentityTransport()
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    _ = try await service.transferRequest(
      resource: resource, sessionID: "helper", method: "ssh.upload.append",
      payload: uploadPayload(chunk: 0))
    #expect(await transport.count("server.info") == 1)

    await transport.restart(epoch: "restarted")
    // The cached identity still matches the resource, so the owner is what rejects it.
    await #expect(throws: SSHFileUploadError.staleSession) {
      try await service.transferRequest(
        resource: resource, sessionID: "helper", method: "ssh.upload.append",
        payload: uploadPayload(chunk: 1))
    }
    #expect(await transport.count("server.info") == 1)

    // The failure dropped the cache, so the next lookup sees the new run.
    let identity = try await service.identity()
    #expect(identity == ServerIdentity(serverID: "owner", epoch: "restarted"))
    #expect(await transport.count("server.info") == 2)
    _ = try await service.identity()
    #expect(await transport.count("server.info") == 2)
    await #expect(throws: SSHFileUploadError.staleSession) {
      try await service.transferRequest(
        resource: resource, sessionID: "helper", method: "ssh.upload.append",
        payload: uploadPayload(chunk: 2))
    }
    #expect(await transport.count("server.info") == 2)
  }

  @Test
  func aRemoteErrorKeepsTheVerifiedIdentity() async throws {
    let transport = IdentityTransport()
    let client = ServerServiceClient(transport: transport)
    _ = try await client.verifiedHandshake()
    await transport.failNext(code: "source_changed")
    await #expect(throws: ServerServiceError.remote(code: "source_changed", message: "failed")) {
      try await client.execute(
        method: "ssh.upload.append", payload: ["x": 1], identity: resource.owner,
        returning: ServerSSHUploadStatus.self)
    }
    _ = try await client.verifiedHandshake()
    #expect(await transport.count("server.info") == 1)
  }

  @Test
  func aLostConnectionDropsTheVerifiedIdentity() async throws {
    let transport = IdentityTransport()
    let client = ServerServiceClient(transport: transport)
    _ = try await client.verifiedHandshake()
    await transport.disconnectNext()
    await #expect(throws: ServerServiceError.disconnected) {
      try await client.execute(
        method: "ssh.upload.append", payload: ["x": 1], identity: resource.owner,
        returning: ServerSSHUploadStatus.self)
    }
    _ = try await client.verifiedHandshake()
    #expect(await transport.count("server.info") == 2)
  }

  @Test
  func verifiedHandshakeStillChecksThePinnedServer() async throws {
    let transport = IdentityTransport()
    let client = ServerServiceClient(transport: transport)
    _ = try await client.verifiedHandshake(expectedServerID: "owner")
    await #expect(throws: ServerServiceError.staleIdentity) {
      try await client.verifiedHandshake(expectedServerID: "other")
    }
    #expect(await transport.count("server.info") == 1)
  }

  @Test
  func portScansReuseTheHandshakeAndSurviveARestart() async throws {
    let transport = IdentityTransport()
    let scanner = ServerPortScanner(client: ServerServiceClient(transport: transport))
    #expect(await scanner.scan(requestID: nil, generation: 1).status != .unavailable)
    #expect(await scanner.scan(requestID: nil, generation: 2).status != .unavailable)
    #expect(await transport.count("server.info") == 1)

    await transport.restart(epoch: "restarted")
    let afterRestart = await scanner.scan(requestID: nil, generation: 3)
    #expect(afterRestart.status != .unavailable)
    #expect(afterRestart.host?.identity.epoch == "restarted")
    #expect(await transport.count("server.info") == 2)
  }

  @Test
  func sshConnectionsReuseHandshakeAndSurviveARestart() async throws {
    let transport = IdentityTransport()
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    let first = try await service.connections()
    #expect(first.cursor.identity.epoch == "epoch")
    let second = try await service.connections()
    #expect(second.cursor.identity.epoch == "epoch")
    #expect(await transport.count("server.info") == 1)

    await transport.restart(epoch: "restarted")
    let third = try await service.connections()
    #expect(third.cursor.identity.epoch == "restarted")
    #expect(await transport.count("server.info") == 2)
  }
}

/// A server whose identity changes only through `restart`, like a process replacement.
private actor IdentityTransport: ServerServiceTransport {
  private var epoch = "epoch"
  private var counts: [String: Int] = [:]
  private var failure: String?
  private var disconnect = false
  private(set) var lastAppendData: Data?

  func count(_ method: String) -> Int { counts[method, default: 0] }
  func restart(epoch: String) { self.epoch = epoch }
  func failNext(code: String) { failure = code }
  func disconnectNext() { disconnect = true }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try #require(envelope["service"] as? [String: Any])
    let method = try #require(service["method"] as? String)
    counts[method, default: 0] += 1
    if method != "server.info" {
      if disconnect {
        disconnect = false
        throw ServerServiceError.disconnected
      }
    }
    var reply: [String: Any] = [
      "version": 1, "id": try #require(service["id"] as? String), "revision": 0,
      "identity": ["serverID": "owner", "epoch": epoch],
    ]
    let requested = service["identity"] as? [String: String]
    if let requested, requested["epoch"] != epoch {
      reply["error"] = [
        "code": "stale_identity", "message": "stale", "phase": "before_execution",
      ]
    } else if let code = failure, method != "server.info" {
      failure = nil
      reply["error"] = ["code": code, "message": "failed"]
    } else {
      switch method {
      case "server.info":
        reply["result"] = [
          "hostname": "owner-host", "home": "/home", "os": "darwin", "methods": ["ports.scan"],
        ]
      case "ssh.upload.append":
        let payload = try #require(service["payload"] as? [String: Any])
        if let encoded = payload["data"] as? String { lastAppendData = Data(base64Encoded: encoded) }
        reply["result"] = [
          "id": payload["id"] as? String ?? "id", "state": "receiving", "received": 1,
          "expectedSize": 1,
        ]
      case "ports.scan":
        reply["result"] = [
          "listeners": try Self.processResult(),
          "processes": try Self.processResult(),
        ]
      case "ssh.connections.list":
        reply["result"] = ["connections": [] as [Any]]
      default:
        reply["result"] = [:] as [String: Any]
      }
    }
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
  }

  private static func processResult() throws -> Any {
    try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(LocalPortProcessResult.success(stdout: Data())))
  }
}
