import Foundation
import IbudoCore

/// Reads and edits the owning server's profiles without a local storage fallback.
public actor ServerSSHService {
  public let client: ServerServiceClient
  private var serverID: String?

  public init(client: ServerServiceClient) { self.client = client }

  public func identity() async throws -> ServerIdentity {
    let handshake = try await client.verifiedHandshake(expectedServerID: serverID)
    guard serverID == nil || serverID == handshake.cursor.identity.serverID else {
      throw ServerServiceError.staleIdentity
    }
    serverID = handshake.cursor.identity.serverID
    return handshake.cursor.identity
  }

  private func withCurrentIdentity<T>(
    _ operation: (ServerIdentity) async throws -> T
  ) async throws -> T {
    let owner = try await identity()
    do {
      return try await operation(owner)
    } catch ServerServiceError.staleIdentity {
      let refreshed = try await identity()
      guard refreshed != owner else { throw ServerServiceError.staleIdentity }
      return try await operation(refreshed)
    }
  }

  public func operationReceipt(id: String) async throws -> ServerSSHProfileOperationReceipt {
    try await withCurrentIdentity { owner in
      try await SSHProfileExchange(client: client, identity: owner).receipt(id: id)
    }
  }

  /// Retrieve a completed mutation after a lost response without repeating it.
  public func mutationResult(operationID: String) async throws -> ServerSSHProfileMutationResult {
    try await withCurrentIdentity { owner in
      let exchange = SSHProfileExchange(client: client, identity: owner)
      let receipt = try await exchange.receipt(id: operationID)
      return try await exchange.result(receipt, returning: ServerSSHProfileMutationResult.self).value
    }
  }

  public func waitForProfileChanges(after cursor: ServerChangeCursor) async throws -> ServerChangeCursor {
    try await client.waitForChanges(after: cursor, domains: [.sshProfiles])
  }

  public func profiles() async throws -> ServerServiceResult<[SSHProfileReadResult]> {
    struct Empty: Encodable, Sendable {}
    struct ListReply: Decodable, Sendable { let profiles: [SSHProfileReadResult] }
    return try await withCurrentIdentity { owner in
      do {
        let reply = try await client.executeForLocalOwner(
          method: "ssh.profiles.list", payload: Empty(), identity: owner, returning: ListReply.self)
        return ServerServiceResult(value: reply.value.profiles, cursor: reply.cursor)
      } catch {
        guard ServerServiceClient.isTooLarge(error) else { throw error }
        // Only a reply beyond one response needs the staged exchange.
        return try await client.withLocalOwnerEpoch(owner) { epoch in
          try await SSHProfileExchange(client: client, identity: epoch).profiles()
        }
      }
    }
  }

  public func profile(id: UUID) async throws -> SSHProfileReadResult? {
    struct Request: Encodable, Sendable { let id: UUID }
    struct Reply: Decodable, Sendable { let profile: SSHProfileReadResult? }
    let reply: ServerServiceResult<Reply> = try await withCurrentIdentity { owner in
      do {
        return try await client.executeForLocalOwner(
          method: "ssh.profiles.read", payload: Request(id: id), identity: owner,
          returning: Reply.self)
      } catch {
        guard ServerServiceClient.isTooLarge(error) else { throw error }
        return try await client.withLocalOwnerEpoch(owner) { epoch in
          try await SSHProfileExchange(client: client, identity: epoch).execute(
            method: "ssh.profiles.read", payload: Request(id: id), returning: Reply.self)
        }
      }
    }
    return reply.value.profile
  }

  public func create(_ draft: SSHProfileEditableDraft) async throws
    -> ServerSSHProfileMutationResult
  {
    try await mutate("create", request: Mutation(draft: ServerSSHProfileDraft(draft)))
  }

  public func update(id: UUID, revision: SSHProfileRevision, draft: SSHProfileEditableDraft)
    async throws
    -> ServerSSHProfileMutationResult
  {
    try await mutate(
      "update",
      request: Mutation(
        id: id, expectedRevision: revision.rawValue, draft: ServerSSHProfileDraft(draft)))
  }

  public func favorite(id: UUID, revision: SSHProfileRevision, value: Bool) async throws
    -> ServerSSHProfileMutationResult
  {
    try await mutate(
      "favorite", request: Mutation(id: id, expectedRevision: revision.rawValue, isFavorite: value))
  }

  public func duplicate(id: UUID, revision: SSHProfileRevision) async throws
    -> ServerSSHProfileMutationResult
  {
    try await mutate("duplicate", request: Mutation(id: id, expectedRevision: revision.rawValue))
  }

  public func delete(id: UUID, revision: SSHProfileRevision) async throws
    -> ServerSSHProfileMutationResult
  {
    try await mutate("delete", request: Mutation(id: id, expectedRevision: revision.rawValue))
  }

  private func mutate(_ operation: String, request: Mutation) async throws
    -> ServerSSHProfileMutationResult
  {
    let reply = try await exchange(
      method: "ssh.profiles.\(operation)", payload: request,
      returning: ServerSSHProfileMutationResult.self)
    guard operation == "delete" || reply.value.outcome != .succeeded || reply.value.profile != nil
    else {
      throw ServerServiceError.invalidResponse
    }
    return reply.value
  }

  func exchange<Payload: Encodable & Sendable, Value: Decodable & Sendable>(
    method: String, payload: Payload, returning: Value.Type
  ) async throws -> ServerServiceResult<Value> {
    try await withCurrentIdentity { owner in
      try await client.withLocalOwnerEpoch(owner) { epoch in
        try await SSHProfileExchange(client: client, identity: epoch).execute(
          method: method, payload: payload, returning: returning)
      }
    }
  }
  private struct Mutation: Encodable, Sendable {
    var id: UUID?
    var expectedRevision: UInt64?
    var draft: ServerSSHProfileDraft?
    var isFavorite: Bool?
  }
}
