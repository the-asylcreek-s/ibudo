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
  func currentOwnerRemovalUsesOneHandshake() async throws {
    let transport = SSHConnectionServiceStub(epoch: "epoch")
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    try await service.closeConnectionForRemoval(Self.resource)
    let methods = await transport.methods
    #expect(methods.filter { $0 == "server.info" } == ["server.info"])
    #expect(await transport.closed)
  }

  @Test
  func retiredConnectionRemovalClosesOnlyAnExactEndedRecord() async throws {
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
        let methods = await transport.methods
        #expect(methods.prefix(2) == ["server.info", "ssh.connections.read"])
        // Only a closed record is dropped when the server next starts.
        #expect(methods.contains("ssh.exchange.submit") == allowed)
        #expect(await transport.closed == allowed)
      }
    }
  }

  @Test
  func retiredConnectionRemovalAcceptsARecordTheServerDropped() async throws {
    let transport = SSHConnectionServiceStub(epoch: "replacement", missing: true)
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    try await service.closeConnectionForRemoval(Self.resource)
    #expect(await transport.methods == ["server.info", "ssh.connections.read"])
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
  let missing: Bool
  var methods: [String] = []
  var closed = false
  private var received = 0

  init(
    epoch: String, replaceTerminal: Bool = false, operationID: String? = nil,
    serverID: String = "owner", state: String = "connected", missing: Bool = false
  ) {
    self.serverID = serverID
    self.state = state
    self.epoch = epoch
    self.replaceTerminal = replaceTerminal
    self.operationID = operationID
    self.missing = missing
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try #require(envelope["service"] as? [String: Any])
    let method = try #require(service["method"] as? String)
    methods.append(method)
    var reply: [String: Any] = [
      "version": 1, "id": try #require(service["id"] as? String),
      "identity": ["serverID": serverID, "epoch": epoch], "revision": 0,
    ]
    if method == "server.info" {
      reply["result"] = ["hostname": "owner", "home": "/home/owner", "os": "darwin", "methods": []]
    } else if method.hasPrefix("ssh.exchange.") {
      reply["result"] = try exchangeResult(method, payload: service["payload"])
    } else if missing {
      reply["error"] = ["code": "missing_connection", "message": "Missing"]
    } else {
      #expect(method == (operationID == nil ? "ssh.connections.read" : "ssh.connections.operation"))
      reply["result"] = try snapshot()
    }
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
  }

  private func snapshot() throws -> [String: Any] {
    var resource = try #require(
      JSONSerialization.jsonObject(
        with: JSONEncoder().encode(ServerSSHConnectionServiceTests.resource))
        as? [String: Any])
    if replaceTerminal { resource["terminalID"] = "replacement" }
    if let operationID { resource["operationID"] = operationID }
    return ["resource": resource, "state": state, "closed": closed]
  }

  /// The one exchange these tests submit is `ssh.close`.
  private func exchangeResult(_ method: String, payload: Any?) throws -> [String: Any] {
    let id = "11111111-2222-3333-4444-555555555555"
    let payload = try #require(payload as? [String: Any])
    if method == "ssh.exchange.begin" { #expect(payload["method"] as? String == "ssh.close") }
    if method == "ssh.exchange.append" {
      let encoded = try #require(payload["data"] as? String)
      received += try #require(Data(base64Encoded: encoded)).count
    }
    if method == "ssh.exchange.submit" { closed = true }
    let output = try JSONSerialization.data(withJSONObject: snapshot())
    if method == "ssh.exchange.page" {
      return ["id": id, "offset": 0, "size": output.count, "data": output.base64EncodedString()]
    }
    return [
      "id": id, "state": closed ? "completed" : "staging", "received": received,
      "size": output.count, "revision": 0,
    ]
  }
}
