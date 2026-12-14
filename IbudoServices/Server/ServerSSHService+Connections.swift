import Foundation
import IbudoCore

extension ServerSSHService {
  public func connections() async throws -> ServerServiceResult<[ServerSSHConnectionSnapshot]> {
    struct Empty: Encodable, Sendable {}
    struct Reply: Decodable, Sendable { let connections: [ServerSSHConnectionSnapshot] }
    func read(_ owner: ServerIdentity) async throws -> ServerServiceResult<[ServerSSHConnectionSnapshot]> {
      let result = try await client.execute(
        method: "ssh.connections.list", payload: Empty(), identity: owner, returning: Reply.self)
      guard result.value.connections.allSatisfy({ $0.resource.owner.serverID == owner.serverID })
      else { throw ServerServiceError.invalidResponse }
      return ServerServiceResult(value: result.value.connections, cursor: result.cursor)
    }
    let owner = try await identity()
    do {
      return try await read(owner)
    } catch ServerServiceError.staleIdentity {
      let refreshed = try await identity()
      guard refreshed != owner else { throw ServerServiceError.staleIdentity }
      return try await read(refreshed)
    }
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

private struct SSHFilesRequest: Encodable, Sendable {
  let connectionID: String
  let generation: String
  let sessionID: String
  let payload: Data
}
