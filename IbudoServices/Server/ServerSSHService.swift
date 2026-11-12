import Foundation
import IbudoCore

/// Reads and edits the owning server's profiles without a local storage fallback.
public actor ServerSSHService {
  public let client: ServerServiceClient
  private var serverID: String?

  public init(client: ServerServiceClient) { self.client = client }

  public func identity() async throws -> ServerIdentity {
    let handshake = try await client.handshake(expectedServerID: serverID)
    guard serverID == nil || serverID == handshake.cursor.identity.serverID else {
      throw ServerServiceError.staleIdentity
    }
    serverID = handshake.cursor.identity.serverID
    return handshake.cursor.identity
  }

  public func profiles() async throws -> ServerServiceResult<[SSHProfileReadResult]> {
    struct Reply: Decodable, Sendable { let profiles: [SSHProfileReadResult] }
    let reply = try await client.execute(
      method: "ssh.profiles.list", payload: Empty(), identity: identity(), returning: Reply.self)
    return ServerServiceResult(value: reply.value.profiles, cursor: reply.cursor)
  }

  public func profile(id: UUID) async throws -> SSHProfileReadResult? {
    struct Request: Encodable, Sendable { let id: UUID }
    struct Reply: Decodable, Sendable { let profile: SSHProfileReadResult? }
    return try await client.execute(
      method: "ssh.profiles.read", payload: Request(id: id), identity: identity(),
      returning: Reply.self
    )
    .value.profile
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
    // Do not retry a write when the response is lost. Its revision may already have advanced.
    let reply = try await client.execute(
      method: "ssh.profiles.\(operation)", payload: request, identity: identity(),
      returning: ServerSSHProfileMutationResult.self)
    guard operation == "delete" || reply.value.outcome != .succeeded || reply.value.profile != nil
    else {
      throw ServerServiceError.invalidResponse
    }
    return reply.value
  }

  private struct Empty: Encodable, Sendable {}
  private struct Mutation: Encodable, Sendable {
    var id: UUID?
    var expectedRevision: UInt64?
    var draft: ServerSSHProfileDraft?
    var isFavorite: Bool?
  }
}
