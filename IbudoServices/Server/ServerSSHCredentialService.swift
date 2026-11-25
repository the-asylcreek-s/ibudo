import Foundation
import IbudoCore

/// Credential metadata belongs to the verified local owner's installation and epoch.
public struct ServerSSHCredentialService: Sendable {
  public static let methods: Set<String> = [
    "ssh.credentials.profile", "ssh.credentials.references", "ssh.credentials.preflight",
    "ssh.credentials.create", "ssh.credentials.update", "ssh.credentials.unlink",
    "ssh.credentials.delete", "ssh.credentials.deleteInvalid", "ssh.credentials.advanceUpdatedAt",
    "ssh.credentials.pending.record", "ssh.credentials.pending.upperBound",
    "ssh.credentials.pending.page", "ssh.credentials.pending.prepare",
    "ssh.credentials.pending.complete", "ssh.credentials.pending.discard",
  ]

  private let client: ServerServiceClient
  private let owner: ServerIdentity?

  public init(client: ServerServiceClient, owner: ServerIdentity?) {
    self.client = client
    self.owner = owner
  }

  public func profile(id: UUID) async throws -> SSHProfileReadResult? {
    struct Reply: Decodable { let profile: SSHProfileReadResult? }
    let request = ProfileRequest(id: id)
    let reply: Reply
    do {
      reply = try await call("profile", request, Reply.self)
    } catch ServerServiceError.remote(let code, _) where code == "too_large" {
      reply = try await exchange("profile", request, Reply.self)
    }
    if case .valid(let value) = reply.profile, value.id != id {
      throw ServerServiceError.invalidResponse
    }
    return reply.profile
  }

  public func references(profileID: UUID) async throws -> [SSHCredentialLinkedState] {
    struct Reply: Decodable { let references: [LinkedReference] }
    let reply = try await call("references", ProfileRequest(id: profileID), Reply.self)
    return try validatedReferences(reply.references)
  }

  public func preflight(
    profileID: UUID, revision: SSHProfileRevision
  ) async throws -> SSHCredentialPreflightOutcome {
    struct Reply: Decodable {
      let outcome: String
      let references: [LinkedReference]?
    }
    let reply = try await call(
      "preflight", ProfileRequest(id: profileID, expectedRevision: revision.rawValue), Reply.self)
    switch reply.outcome {
    case "available":
      return .available(
        revision: revision, references: try validatedReferences(reply.references ?? []))
    case "missing": return .missing
    case "stale": return .stale
    case "unavailable": return .unavailable
    default: throw ServerServiceError.invalidResponse
    }
  }

  public func commit(
    _ operation: SSHCredentialProfileOperation, links: [SSHCredentialLinkMutation]
  ) async throws -> SSHCredentialStorageMutationOutcome {
    let links = links.map {
      SSHProfileCredentialLink(purpose: $0.purpose, credentialID: $0.credentialID)
    }
    switch operation {
    case .create(let draft):
      return try await mutate(
        "create", ProfileRequest(draft: ServerSSHProfileDraft(draft), links: links))
    case .update(let id, let revision, let draft):
      return try await mutate(
        "update",
        ProfileRequest(
          id: id, expectedRevision: revision.rawValue, draft: ServerSSHProfileDraft(draft),
          links: links))
    }
  }

  public func unlink(
    profileID: UUID, revision: SSHProfileRevision, purpose: SSHCredentialPurpose
  ) async throws -> SSHCredentialStorageMutationOutcome {
    try await mutate(
      "unlink",
      ProfileRequest(
        id: profileID, expectedRevision: revision.rawValue, purpose: purpose))
  }

  public func deleteProfile(
    id: UUID, revision: SSHProfileRevision
  ) async throws -> SSHCredentialStorageMutationOutcome {
    try await mutate("delete", ProfileRequest(id: id, expectedRevision: revision.rawValue))
  }

  public func deleteInvalidProfile(
    id: UUID, token: SSHInvalidProfileDeletionToken
  ) async throws -> SSHCredentialStorageMutationOutcome {
    try await mutate("deleteInvalid", ProfileRequest(id: id, token: token.encodedValue))
  }

  public func advanceUpdatedAt(_ id: SSHCredentialID) async throws {
    try await acknowledge("advanceUpdatedAt", id)
  }

  public func recordPendingDeletion(_ id: SSHCredentialID) async throws {
    try await acknowledge("pending.record", id)
  }

  public func discardPendingDeletion(_ id: SSHCredentialID) async throws {
    try await acknowledge("pending.discard", id)
  }

  public func completeCleanup(_ id: SSHCredentialID) async throws {
    try await acknowledge("pending.complete", id)
  }

  public func prepareCleanup(_ id: SSHCredentialID) async throws -> SSHCredentialCleanupDisposition
  {
    struct Reply: Decodable { let disposition: String }
    let reply = try await call("pending.prepare", CredentialRequest(credentialID: id), Reply.self)
    switch reply.disposition {
    case "deleteItem": return .deleteItem
    case "preserveReferencedItem": return .preserveReferencedItem
    case "missing": return .missing
    default: throw ServerServiceError.invalidResponse
    }
  }

  public func pendingDeletionDrainUpperBound() async throws -> SSHCredentialPendingDeletionCursor? {
    struct Reply: Decodable { let cursor: Cursor? }
    return try await call("pending.upperBound", Empty(), Reply.self).cursor?.value
  }

  public func pendingDeletionWork(
    after: SSHCredentialPendingDeletionCursor?, through: SSHCredentialPendingDeletionCursor
  ) async throws -> SSHCredentialPendingDeletionPage {
    struct Request: Encodable, Sendable {
      let after: Cursor?
      let through: Cursor
    }
    struct Reply: Decodable, Sendable {
      let work: SSHCredentialDeletionCleanupWork
      let nextCursor: Cursor?
    }
    let reply = try await call(
      "pending.page",
      Request(after: after.map(Cursor.init), through: Cursor(through)), Reply.self)
    let next = reply.nextCursor?.value
    if let next {
      guard next.credentialID == reply.work.credentialIDs.last,
        after.map({ $0.precedes(next) }) ?? true, !through.precedes(next)
      else { throw ServerServiceError.invalidResponse }
    } else if !reply.work.credentialIDs.isEmpty {
      throw ServerServiceError.invalidResponse
    }
    return SSHCredentialPendingDeletionPage(work: reply.work, nextCursor: next)
  }

  public var coordinatorStorage: SSHCredentialCoordinatorStorage {
    SSHCredentialCoordinatorStorage(
      preflight: preflight,
      recordPendingDeletion: recordPendingDeletion,
      commit: commit,
      advanceUpdatedAt: advanceUpdatedAt,
      pendingDeletionDrainUpperBound: pendingDeletionDrainUpperBound,
      pendingDeletionWork: pendingDeletionWork,
      prepareCleanup: prepareCleanup,
      completeCleanup: completeCleanup,
      discardPendingDeletion: discardPendingDeletion,
      unlink: unlink,
      deleteProfile: deleteProfile)
  }

  private func validatedReferences(
    _ references: [LinkedReference]
  ) throws -> [SSHCredentialLinkedState] {
    guard references.count == Set(references.map(\.purpose)).count,
      references.allSatisfy({ $0.reference.updatedAt >= $0.reference.createdAt })
    else { throw ServerServiceError.invalidResponse }
    return references.map { SSHCredentialLinkedState(purpose: $0.purpose, reference: $0.reference) }
  }

  private func mutate(
    _ method: String, _ request: ProfileRequest
  ) async throws -> SSHCredentialStorageMutationOutcome {
    struct Reply: Decodable {
      let outcome: ServerSSHProfileMutationOutcome
      let profile: SSHProfile?
      let cleanupWork: SSHCredentialDeletionCleanupWork?
    }
    let reply: Reply
    switch method {
    case "create", "update", "unlink":
      reply = try await exchange(method, request, Reply.self)
    default:
      reply = try await call(method, request, Reply.self)
    }
    switch reply.outcome {
    case .succeeded:
      let deletesProfile = method == "delete" || method == "deleteInvalid"
      guard let work = reply.cleanupWork, deletesProfile == (reply.profile == nil),
        request.id == nil || deletesProfile || reply.profile?.id == request.id
      else { throw ServerServiceError.invalidResponse }
      return .committed(profile: reply.profile, cleanupWork: work)
    case .stale: return .stale
    case .missing: return .missing
    case .unavailable, .localAuthenticationRequired: return .unavailable
    }
  }

  private func acknowledge(_ method: String, _ id: SSHCredentialID) async throws {
    _ = try await call(method, CredentialRequest(credentialID: id), Empty.self)
  }

  private func call<Request: Encodable & Sendable, Reply: Decodable & Sendable>(
    _ method: String, _ request: Request, _ type: Reply.Type
  ) async throws -> Reply {
    guard let owner else { throw ServerServiceError.staleIdentity }
    return try await client.executeForLocalOwner(
      method: "ssh.credentials.\(method)", payload: request,
      identity: owner, returning: type
    ).value
  }

  private func exchange<Request: Encodable & Sendable, Reply: Decodable & Sendable>(
    _ method: String, _ request: Request, _ type: Reply.Type
  ) async throws -> Reply {
    guard let owner else { throw ServerServiceError.staleIdentity }
    return try await client.withLocalOwnerEpoch(owner) { epoch in
      let exchange = SSHProfileExchange(client: client, identity: epoch)
      do {
        return try await exchange.execute(
          method: "ssh.credentials.\(method)", payload: request, returning: type
        ).value
      } catch ServerSSHExchangeError.unconfirmed(let operationID) {
        do {
          let receipt = try await exchange.receipt(id: operationID, waitingForCompletion: true)
          return try await exchange.result(receipt, returning: type).value
        } catch is RejectedOwnerEpoch {
          throw ServerSSHExchangeError.unconfirmed(operationID: operationID)
        }
      }
    }
  }

  private struct Empty: Codable, Sendable {}
  private struct LinkedReference: Decodable, Sendable {
    let purpose: SSHCredentialPurpose
    let reference: SSHCredentialReference
  }
  private struct Cursor: Codable, Sendable {
    let createdAt: TimeInterval
    let credentialID: SSHCredentialID

    init(_ value: SSHCredentialPendingDeletionCursor) {
      createdAt = value.createdAt
      credentialID = value.credentialID
    }

    var value: SSHCredentialPendingDeletionCursor {
      SSHCredentialPendingDeletionCursor(createdAt: createdAt, credentialID: credentialID)
    }
  }
  private struct CredentialRequest: Encodable, Sendable { let credentialID: SSHCredentialID }
  private struct ProfileRequest: Encodable, Sendable {
    var id: UUID?
    var expectedRevision: UInt64?
    var draft: ServerSSHProfileDraft?
    var links: [SSHProfileCredentialLink]?
    var purpose: SSHCredentialPurpose?
    var token: String?
  }
}

extension SSHCredentialPendingDeletionCursor {
  fileprivate func precedes(_ other: Self) -> Bool {
    (createdAt, credentialID.rawValue.uuidString) < (
      other.createdAt, other.credentialID.rawValue.uuidString
    )
  }
}
