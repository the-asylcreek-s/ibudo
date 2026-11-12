import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

struct ServerSSHConnectionServiceTests {
  @Test
  func pendingConnectionUsesDurableOperationLookupAndChecksOriginalOwner() async throws {
    let operation = ServerSSHPendingConnection(
      owner: Self.resource.owner, operationID: UUID().uuidString)
    for epoch in ["epoch", "replacement"] {
      let transport = SSHConnectionServiceStub(epoch: epoch, operationID: operation.operationID)
      let service = ServerSSHService(client: ServerServiceClient(transport: transport))
      do {
        let snapshot = try await service.pendingConnectionResult(operation)
        #expect(epoch == "epoch")
        #expect(snapshot.resource.connectionID == Self.resource.connectionID)
        #expect(snapshot.resource.operationID == operation.operationID)
      } catch {
        #expect(epoch == "replacement")
        #expect(error as? ServerServiceError == .staleIdentity)
      }
      #expect(
        await transport.methods
          == (epoch == "epoch"
            ? ["server.info", "ssh.connections.operation"] : ["server.info"]))
    }
  }

  @Test
  func restoredResourceRejectsReplacedOwnerEpochBeforeReadingConnection() async throws {
    let transport = SSHConnectionServiceStub(epoch: "new-epoch")
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    do {
      _ = try await service.connection(Self.resource)
      Issue.record("A restored connection crossed owner epochs")
    } catch {
      #expect(error as? ServerServiceError == .staleIdentity)
    }
    #expect(await transport.methods == ["server.info"])
  }

  @Test
  func connectionReadRequiresEveryImmutableResourceField() async throws {
    for replaceTerminal in [false, true] {
      let transport = SSHConnectionServiceStub(epoch: "epoch", replaceTerminal: replaceTerminal)
      let service = ServerSSHService(client: ServerServiceClient(transport: transport))
      do {
        let snapshot = try await service.connection(Self.resource)
        #expect(!replaceTerminal)
        #expect(snapshot.resource == Self.resource)
        #expect(snapshot.state == .connected)
      } catch {
        #expect(replaceTerminal)
        #expect(error as? ServerServiceError == .invalidResponse)
      }
    }
  }

  @Test
  func retiredConnectionRemovalRequiresExactTerminalState() async throws {
    for state in ["lost", "disconnected", "failed", "connected", "connecting"] {
      for replaceTerminal in [false, true] {
        let transport = SSHConnectionServiceStub(
          epoch: "replacement", replaceTerminal: replaceTerminal, state: state)
        let service = ServerSSHService(client: ServerServiceClient(transport: transport))
        let allowed = !replaceTerminal && ["lost", "disconnected", "failed"].contains(state)
        do {
          try await service.closeConnectionForRemoval(Self.resource)
          #expect(allowed)
        } catch {
          #expect(!allowed)
        }
        #expect(await transport.methods == ["server.info", "ssh.connections.read"])
      }
    }
  }

  @Test
  func removalRejectsAnotherInstallationBeforeReading() async throws {
    let transport = SSHConnectionServiceStub(epoch: "replacement", serverID: "other", state: "lost")
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    await #expect(throws: ServerServiceError.staleIdentity) {
      try await service.closeConnectionForRemoval(Self.resource)
    }
    #expect(await transport.methods == ["server.info"])
  }

  static let resource = ServerSSHConnectionResource(
    owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: "connection",
    generation: "generation", terminalID: "terminal", profileID: "profile", profileRevision: 1)
}

private actor SSHConnectionServiceStub: ServerServiceTransport {
  let epoch: String
  let serverID: String
  let state: String
  let replaceTerminal: Bool
  let operationID: String?
  var methods: [String] = []

  init(
    epoch: String, replaceTerminal: Bool = false, operationID: String? = nil,
    serverID: String = "owner", state: String = "connected"
  ) {
    self.serverID = serverID
    self.state = state
    self.epoch = epoch
    self.replaceTerminal = replaceTerminal
    self.operationID = operationID
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try #require(envelope["service"] as? [String: Any])
    let method = try #require(service["method"] as? String)
    methods.append(method)
    var result: [String: Any]
    if method == "server.info" {
      result = ["hostname": "owner", "home": "/home/owner", "os": "darwin", "methods": []]
    } else {
      #expect(method == (operationID == nil ? "ssh.connections.read" : "ssh.connections.operation"))
      var resource = try #require(
        JSONSerialization.jsonObject(
          with: JSONEncoder().encode(ServerSSHConnectionServiceTests.resource))
          as? [String: Any])
      if replaceTerminal { resource["terminalID"] = "replacement" }
      if let operationID { resource["operationID"] = operationID }
      result = ["resource": resource, "state": state, "closed": false]
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "version": 1, "id": try #require(service["id"] as? String),
        "identity": ["serverID": serverID, "epoch": epoch], "revision": 0, "result": result,
      ],
    ])
  }
}
