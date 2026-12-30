import Foundation
import IbudoCore

public actor RemoteServersService {
  private let client: ServerServiceClient
  private var serverID: String?

  public init(client: ServerServiceClient) {
    self.client = client
  }

  /// A restarted server rejects the cached identity once. The read is repeated after a fresh handshake.
  public func list() async throws -> ServerServiceResult<RemoteServersSnapshot> {
    do {
      return try await listWithVerifiedIdentity()
    } catch ServerServiceError.staleIdentity {
      return try await listWithVerifiedIdentity()
    }
  }

  private func listWithVerifiedIdentity() async throws -> ServerServiceResult<RemoteServersSnapshot> {
    let handshake = try await client.verifiedHandshake(expectedServerID: serverID)
    serverID = handshake.cursor.identity.serverID
    return try await client.execute(
      method: "servers.list", payload: Empty(), identity: handshake.cursor.identity)
  }

  public func waitForChanges(after cursor: ServerChangeCursor) async throws -> ServerChangeCursor {
    try await client.waitForChanges(after: cursor, domains: [.servers])
  }

  public func add(
    profileID: UUID, displayName: String? = nil, identity: ServerIdentity
  ) async throws -> RemoteServerRow {
    try await client.execute(
      method: "servers.add", payload: Add(profileID: profileID, displayName: displayName),
      identity: identity,
      timeout: 30, returning: RemoteServerRow.self
    ).value
  }

  public func add(
    address: String, code: String, displayName: String? = nil, identity: ServerIdentity
  ) async throws -> RemoteServerRow {
    try await client.execute(
      method: "servers.add",
      payload: AddWithCode(address: address, code: code, displayName: displayName),
      identity: identity,
      timeout: 30, returning: RemoteServerRow.self
    ).value
  }

  public func setProfile(_ profileID: UUID, id: UUID, identity: ServerIdentity) async throws {
    _ = try await client.execute(
      method: "servers.setProfile", payload: SetProfile(id: id, profileID: profileID),
      identity: identity, timeout: 30, returning: Empty.self)
  }

  /// The server may have to move to another route before it answers.
  public func removeProfile(id: UUID, identity: ServerIdentity) async throws {
    _ = try await client.execute(
      method: "servers.removeProfile", payload: Row(id: id), identity: identity, timeout: 30,
      returning: Empty.self)
  }

  public func rename(_ displayName: String, id: UUID, identity: ServerIdentity) async throws {
    _ = try await client.execute(
      method: "servers.rename", payload: Rename(id: id, displayName: displayName),
      identity: identity, returning: Empty.self)
  }

  public func setColor(_ color: String, id: UUID, identity: ServerIdentity) async throws {
    _ = try await client.execute(
      method: "servers.setColor", payload: SetColor(id: id, color: color), identity: identity,
      returning: Empty.self)
  }

  public func setEnabled(_ enabled: Bool, id: UUID, identity: ServerIdentity) async throws {
    _ = try await client.execute(
      method: "servers.setEnabled", payload: SetEnabled(id: id, enabled: enabled),
      identity: identity, returning: Empty.self)
  }

  public func retry(id: UUID, identity: ServerIdentity) async throws {
    _ = try await client.execute(
      method: "servers.retry", payload: Row(id: id), identity: identity, returning: Empty.self)
  }

  public func kick(identity: ServerIdentity) async throws {
    _ = try await client.execute(
      method: "servers.kick", payload: Empty(), identity: identity, returning: Empty.self)
  }

  public func remove(id: UUID, identity: ServerIdentity) async throws {
    _ = try await client.execute(
      method: "servers.remove", payload: Row(id: id), identity: identity, returning: Empty.self)
  }

  private struct Empty: Codable {}
  private struct Add: Encodable {
    let profileID: UUID
    let displayName: String?
  }
  private struct AddWithCode: Encodable {
    let address: String
    let code: String
    let displayName: String?
  }
  private struct SetProfile: Encodable {
    let id: UUID
    let profileID: UUID
  }
  private struct Rename: Encodable {
    let id: UUID
    let displayName: String
  }
  private struct Row: Encodable { let id: UUID }
  private struct SetColor: Encodable {
    let id: UUID
    let color: String
  }
  private struct SetEnabled: Encodable {
    let id: UUID
    let enabled: Bool
  }
}
