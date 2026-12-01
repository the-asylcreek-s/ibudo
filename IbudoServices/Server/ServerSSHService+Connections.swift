import Foundation
import IbudoCore

extension ServerSSHService {
  public func connect(
    paneID: PaneContentID, profileID: UUID, revision: SSHProfileRevision, cols: Int = 80, rows: Int = 24,
    beforeSubmit: (@Sendable (ServerSSHPendingConnection) async throws -> Void)? = nil
  ) async throws -> ServerSSHConnectionSnapshot {
    let owner = try await identity()
    let exchange = SSHProfileExchange(client: client, identity: owner)
    let receipt = try await exchange.submit(
      method: "ssh.connect",
      payload: SSHConnectRequest(
        paneID: paneID.rawValue, profileID: profileID, expectedRevision: revision.rawValue, cols: cols, rows: rows),
      beforeSubmit: { operationID in
        try await beforeSubmit?(ServerSSHPendingConnection(owner: owner, operationID: operationID))
      })
    let result = try await exchange.result(
      receipt, returning: ServerSSHConnectionSnapshot.self, releaseResult: beforeSubmit == nil)
    guard result.value.resource.owner == result.cursor.identity,
      result.value.paneID == paneID.rawValue,
      result.value.resource.profileID.caseInsensitiveCompare(profileID.uuidString) == .orderedSame
    else { throw ServerServiceError.invalidResponse }
    return result.value
  }

  public func reconnect(
    paneID: PaneContentID, expectedGeneration: String?, profileID: UUID,
    owner: ServerIdentity
  ) async throws -> ServerSSHConnectionSnapshot {
    let result = try await client.execute(
      method: "ssh.reconnect",
      payload: SSHReconnectRequest(
        paneID: paneID.rawValue, expectedGeneration: expectedGeneration,
        profileID: profileID),
      identity: owner, returning: ServerSSHConnectionSnapshot.self)
    guard result.value.paneID == paneID.rawValue,
      result.value.resource.owner == owner,
      result.value.resource.profileID.caseInsensitiveCompare(profileID.uuidString) == .orderedSame
    else { throw ServerServiceError.invalidResponse }
    return result.value
  }

  public func connections() async throws -> ServerServiceResult<[ServerSSHConnectionSnapshot]> {
    struct Empty: Encodable, Sendable {}
    struct Reply: Decodable, Sendable { let connections: [ServerSSHConnectionSnapshot] }
    let owner = try await identity()
    let result = try await client.execute(
      method: "ssh.connections.list", payload: Empty(), identity: owner, returning: Reply.self)
    guard result.value.connections.allSatisfy({ $0.resource.owner.serverID == owner.serverID })
    else { throw ServerServiceError.invalidResponse }
    return ServerServiceResult(value: result.value.connections, cursor: result.cursor)
  }

  public func pendingConnectionResult(_ operation: ServerSSHPendingConnection) async throws
    -> ServerSSHConnectionSnapshot
  {
    guard try await identity() == operation.owner else { throw ServerServiceError.staleIdentity }
    struct Request: Encodable, Sendable { let operationID: String }
    let snapshot: ServerSSHConnectionSnapshot
    do {
      snapshot = try await client.execute(
        method: "ssh.connections.operation", payload: Request(operationID: operation.operationID),
        identity: operation.owner, returning: ServerSSHConnectionSnapshot.self
      ).value
    } catch ServerServiceError.remote(let code, _) where code == "missing_connection" {
      // Submit can be acknowledged before the owner writes the ledger. Keep the receipt
      // until the pane has saved its resource, just as on the original connect path.
      return try await connectionResult(operation, releaseResult: false)
    }
    guard snapshot.resource.owner == operation.owner,
      snapshot.resource.operationID == operation.operationID
    else { throw ServerServiceError.staleIdentity }
    return snapshot
  }

  public func releaseConnectionReceipt(_ operation: ServerSSHPendingConnection) async throws {
    guard try await identity() == operation.owner else { throw ServerServiceError.staleIdentity }
    await SSHProfileExchange(client: client, identity: operation.owner).release(
      operation.operationID)
  }

  /// Resolve the original connect receipt after a lost response without launching again.
  public func connectionResult(operationID: String) async throws -> ServerSSHConnectionSnapshot {
    let owner = try await identity()
    return try await connectionResult(
      ServerSSHPendingConnection(owner: owner, operationID: operationID), releaseResult: true)
  }

  private func connectionResult(_ operation: ServerSSHPendingConnection, releaseResult: Bool)
    async throws -> ServerSSHConnectionSnapshot
  {
    let exchange = SSHProfileExchange(client: client, identity: operation.owner)
    let receipt = try await exchange.receipt(id: operation.operationID, waitingForCompletion: true)
    let snapshot = try await exchange.result(
      receipt, returning: ServerSSHConnectionSnapshot.self, releaseResult: releaseResult
    ).value
    guard snapshot.resource.owner == operation.owner,
      snapshot.resource.operationID == operation.operationID
    else { throw ServerServiceError.staleIdentity }
    return snapshot
  }

  public func connection(_ resource: ServerSSHConnectionResource) async throws
    -> ServerSSHConnectionSnapshot
  {
    try await requireOwner(resource)
    let result = try await client.execute(
      method: "ssh.connections.read", payload: SSHConnectionReference(resource),
      identity: resource.owner, returning: ServerSSHConnectionSnapshot.self)
    return try validateConnection(result.value, resource: resource)
  }

  public func retryRemoteHelper(_ resource: ServerSSHConnectionResource) async throws {
    try await requireOwner(resource)
    let result = try await client.execute(
      method: "ssh.retry_remote_helper", payload: SSHConnectionReference(resource),
      identity: resource.owner, returning: ServerSSHConnectionSnapshot.self)
    _ = try validateConnection(result.value, resource: resource)
  }

  public func closeConnection(_ resource: ServerSSHConnectionResource) async throws
    -> ServerSSHConnectionSnapshot
  {
    try await requireOwner(resource)
    return try await closeConnectionWithVerifiedOwner(resource)
  }

  private func closeConnectionWithVerifiedOwner(_ resource: ServerSSHConnectionResource)
    async throws -> ServerSSHConnectionSnapshot
  {
    let result = try await SSHProfileExchange(client: client, identity: resource.owner).execute(
      method: "ssh.close", payload: SSHConnectionReference(resource),
      returning: ServerSSHConnectionSnapshot.self)
    let snapshot = try validateConnection(result.value, resource: resource)
    guard snapshot.closed else { throw ServerServiceError.invalidResponse }
    return snapshot
  }

  /// Closing a restored pane may reconcile a retired run of the same installation.
  /// This does not authorize attachment or mutations against an old resource.
  public func closeConnectionForRemoval(_ resource: ServerSSHConnectionResource) async throws {
    let owner = try await identity()
    guard owner.serverID == resource.owner.serverID else { throw ServerServiceError.staleIdentity }
    if owner == resource.owner {
      _ = try await closeConnectionWithVerifiedOwner(resource)
      return
    }
    do {
      let result = try await client.execute(
        method: "ssh.connections.read", payload: SSHConnectionReference(resource),
        identity: owner, returning: ServerSSHConnectionSnapshot.self)
      let snapshot = try validateConnection(result.value, resource: resource)
      if snapshot.closed { return }
      guard [.lost, .disconnected, .failed].contains(snapshot.state) else {
        throw ServerServiceError.staleIdentity
      }
      // The server drops only closed records when it starts, so an ended record
      // left open would stay in its ledger for good.
      let closed = try await SSHProfileExchange(client: client, identity: owner).execute(
        method: "ssh.close", payload: SSHConnectionReference(resource),
        returning: ServerSSHConnectionSnapshot.self)
      guard try validateConnection(closed.value, resource: resource).closed else {
        throw ServerServiceError.invalidResponse
      }
    } catch ServerServiceError.remote(let code, _) where code == "missing_connection" {
      // A record closed before an earlier restart is already gone.
    }
  }

  public func filesRequest(
    _ payload: Data, resource: ServerSSHConnectionResource, sessionID: String
  ) async throws
    -> RemoteCapabilityFrame
  {
    do {
      try await requireOwner(resource)
      return try await SSHProfileExchange(client: client, identity: resource.owner).execute(
        method: "ssh.files.request",
        payload: SSHFilesRequest(
          connectionID: resource.connectionID, generation: resource.generation,
          sessionID: sessionID,
          payload: payload),
        returning: RemoteCapabilityFrame.self
      ).value
    } catch ServerServiceError.staleIdentity {
      throw SSHRemoteFilesError.staleContext
    } catch ServerServiceError.remote(let code, _)
      where
      code == "stale_generation" || code == "stale_session"
    {
      throw SSHRemoteFilesError.staleContext
    } catch ServerServiceError.remote("helper_unavailable", _) {
      throw SSHRemoteFilesError.unavailable
    }
  }

  func requireOwner(_ resource: ServerSSHConnectionResource) async throws {
    guard try await identity() == resource.owner else { throw ServerServiceError.staleIdentity }
  }

  private func validateConnection(
    _ snapshot: ServerSSHConnectionSnapshot, resource: ServerSSHConnectionResource
  ) throws -> ServerSSHConnectionSnapshot {
    guard snapshot.resource == resource else { throw ServerServiceError.invalidResponse }
    return snapshot
  }
}

struct SSHConnectionReference: Encodable, Sendable {
  let connectionID: String
  let generation: String

  init(_ resource: ServerSSHConnectionResource) {
    connectionID = resource.connectionID
    generation = resource.generation
  }
}

private struct SSHConnectRequest: Encodable, Sendable {
  let paneID: String
  let profileID: UUID
  let expectedRevision: UInt64
  let cols: Int
  let rows: Int
}

private struct SSHFilesRequest: Encodable, Sendable {
  let connectionID: String
  let generation: String
  let sessionID: String
  let payload: Data
}

private struct SSHReconnectRequest: Encodable, Sendable {
  let paneID: String
  let expectedGeneration: String?
  let profileID: UUID

  enum CodingKeys: String, CodingKey {
    case paneID, expectedGeneration, profileID
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(paneID, forKey: .paneID)
    try container.encode(expectedGeneration, forKey: .expectedGeneration)
    try container.encode(profileID, forKey: .profileID)
  }
}
