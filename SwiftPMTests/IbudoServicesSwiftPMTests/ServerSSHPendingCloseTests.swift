import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

struct ServerSSHPendingCloseTests {
  @Test
  func stagedCloseRequiresReleaseAcknowledgement() async throws {
    for losesRelease in [false, true] {
      let transport = PendingCloseStub(losesRelease: losesRelease)
      let service = ServerSSHService(client: ServerServiceClient(transport: transport))
      do {
        try await service.closePendingConnection(Self.operation)
        #expect(!losesRelease)
      } catch {
        #expect(losesRelease)
      }
      let methods = await transport.methods
      #expect(methods.filter { $0 == "ssh.exchange.release" }.count == 1)
      #expect(!methods.contains("ssh.exchange.submit"))
    }
  }

  @Test
  func absentReceiptRequiresSecondDurableLookup() async throws {
    let transport = PendingCloseStub(missingReceipt: true)
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    try await service.closePendingConnection(Self.operation)
    let methods = await transport.methods
    #expect(methods.filter { $0 == "ssh.connections.operation" }.count == 2)
    #expect(!methods.contains("ssh.exchange.release"))
    #expect(!methods.contains("ssh.exchange.submit"))
  }

  @Test
  func oldEpochAbsentOperationCanBeRemovedAfterDurableChecks() async throws {
    let transport = PendingCloseStub(missingReceipt: true, epoch: "replacement")
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    try await service.closePendingConnection(Self.operation)
    let methods = await transport.methods
    #expect(methods.filter { $0 == "ssh.connections.operation" }.count == 2)
    #expect(!methods.contains("ssh.exchange.release"))
    #expect(!methods.contains("ssh.exchange.submit"))
  }

  @Test
  func oldEpochReceiptIsNeverReleased() async throws {
    let transport = PendingCloseStub(epoch: "replacement")
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    await #expect(throws: ServerServiceError.staleIdentity) {
      try await service.closePendingConnection(Self.operation)
    }
    #expect(!(await transport.methods).contains("ssh.exchange.release"))
  }

  static let operation = ServerSSHPendingConnection(
    owner: ServerIdentity(serverID: "owner", epoch: "epoch"), operationID: UUID().uuidString)
}

private actor PendingCloseStub: ServerServiceTransport {
  let losesRelease: Bool
  let missingReceipt: Bool
  let epoch: String
  var methods: [String] = []

  init(losesRelease: Bool = false, missingReceipt: Bool = false, epoch: String = "epoch") {
    self.epoch = epoch
    self.losesRelease = losesRelease
    self.missingReceipt = missingReceipt
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let call = try #require(envelope["service"] as? [String: Any])
    let method = try #require(call["method"] as? String)
    methods.append(method)
    if method == "ssh.exchange.release", losesRelease { throw URLError(.networkConnectionLost) }
    var reply: [String: Any] = [
      "version": 1, "id": try #require(call["id"] as? String),
      "identity": ["serverID": "owner", "epoch": epoch], "revision": 0,
    ]
    if method == "server.info" {
      reply["result"] = ["hostname": "owner", "home": "/home/owner", "os": "darwin", "methods": []]
    } else if method == "ssh.connections.operation" {
      reply["error"] = ["code": "missing_connection", "message": "Missing"]
    } else if method == "ssh.exchange.status", missingReceipt {
      reply["error"] = ["code": "missing_operation", "message": "Missing"]
    } else {
      #expect(["ssh.exchange.status", "ssh.exchange.release"].contains(method))
      reply["result"] = [
        "id": ServerSSHPendingCloseTests.operation.operationID, "state": "staging",
        "received": 2, "size": 2, "revision": 0,
      ]
    }
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
  }
}
