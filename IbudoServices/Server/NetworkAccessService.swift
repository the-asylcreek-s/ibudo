import Foundation
import IbudoCore

public actor NetworkAccessService {
  private let client: ServerServiceClient
  private var serverID: String?

  public init(client: ServerServiceClient) {
    self.client = client
  }

  /// Nil when the server does not offer network connections. A restarted server rejects the cached
  /// identity once, so the read is repeated after a fresh handshake.
  public func read() async throws -> ServerServiceResult<NetworkAccessState>? {
    do {
      return try await readWithVerifiedIdentity()
    } catch ServerServiceError.staleIdentity {
      return try await readWithVerifiedIdentity()
    }
  }

  private func readWithVerifiedIdentity() async throws -> ServerServiceResult<NetworkAccessState>? {
    let handshake = try await client.verifiedHandshake(expectedServerID: serverID)
    serverID = handshake.cursor.identity.serverID
    guard handshake.info.methods.contains("network.read") else { return nil }
    return try await client.execute(
      method: "network.read", payload: Empty(), identity: handshake.cursor.identity)
  }

  public func waitForChanges(after cursor: ServerChangeCursor) async throws -> ServerChangeCursor {
    try await client.waitForChanges(after: cursor, domains: [.network])
  }

  public func setEnabled(_ enabled: Bool, identity: ServerIdentity) async throws {
    _ = try await client.execute(
      method: "network.setEnabled", payload: SetEnabled(enabled: enabled), identity: identity,
      returning: Empty.self)
  }

  public func startPairing(identity: ServerIdentity) async throws -> NetworkPairingCode {
    try await client.execute(
      method: "network.startPairing", payload: Empty(), identity: identity,
      returning: NetworkPairingCode.self
    ).value
  }

  public func cancelPairing(identity: ServerIdentity) async throws {
    _ = try await client.execute(
      method: "network.cancelPairing", payload: Empty(), identity: identity, returning: Empty.self)
  }

  public func removeDevice(_ id: String, identity: ServerIdentity) async throws {
    _ = try await client.execute(
      method: "network.removeDevice", payload: Device(id: id), identity: identity,
      returning: Empty.self)
  }

  private struct Empty: Codable {}
  private struct SetEnabled: Encodable { let enabled: Bool }
  private struct Device: Encodable { let id: String }
}
