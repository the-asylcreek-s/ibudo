import Foundation
import IbudoCore

extension ServerSSHService {
  public func recoveryIntent(id: UUID) async throws -> SSHProfileRecoveryReadOutcome {
    let reply = try await exchange(
      method: "ssh.profiles.recovery", payload: SSHRecoveryReadRequest(id: id),
      returning: SSHRecoveryReply.self
    ).value
    switch reply.outcome {
    case "missing": return .missing
    case "unavailable": return .unavailable
    case "available":
      guard reply.profileID == id, let token = reply.token, let values = reply.values else {
        throw ServerServiceError.invalidResponse
      }
      return .available(
        SSHProfileRecoveryEditorIntent(
          profileID: id, token: try SSHProfileRecoveryToken(encodedValue: token),
          values: try values.validatedValues(), sourceProvenance: reply.sourceProvenance))
    default: throw ServerServiceError.invalidResponse
    }
  }

  public func invalidDeletionToken(id: UUID) async throws -> SSHProfileMutationOutcome<
    SSHInvalidProfileDeletionToken
  > {
    let reply = try await exchange(
      method: "ssh.profiles.invalidDeletionToken", payload: SSHRecoveryReadRequest(id: id),
      returning: SSHRecoveryReply.self
    ).value
    switch reply.outcome {
    case "missing": return .missing
    case "unavailable": return .unavailable
    case "available":
      guard reply.profileID == id, let token = reply.token else {
        throw ServerServiceError.invalidResponse
      }
      return .succeeded(try SSHInvalidProfileDeletionToken(encodedValue: token))
    default: throw ServerServiceError.invalidResponse
    }
  }

  public func recover(id: UUID, token: SSHProfileRecoveryToken, draft: SSHProfileEditableDraft)
    async throws
    -> ServerSSHProfileMutationResult
  {
    let reply = try await exchange(
      method: "ssh.profiles.recover",
      payload: SSHRecoveryMutationRequest(
        id: id, token: token.encodedValue, draft: ServerSSHProfileDraft(draft)),
      returning: ServerSSHProfileMutationResult.self
    ).value
    guard reply.outcome != .succeeded || reply.profile != nil else {
      throw ServerServiceError.invalidResponse
    }
    return reply
  }

  public func deleteInvalid(id: UUID, token: SSHInvalidProfileDeletionToken) async throws
    -> ServerSSHProfileMutationResult
  {
    try await exchange(
      method: "ssh.profiles.deleteInvalid",
      payload: SSHRecoveryMutationRequest(id: id, token: token.encodedValue),
      returning: ServerSSHProfileMutationResult.self
    ).value
  }
}

private struct SSHRecoveryReadRequest: Encodable, Sendable { let id: UUID }
private struct SSHRecoveryMutationRequest: Encodable, Sendable {
  let id: UUID
  let token: String
  var draft: ServerSSHProfileDraft?
}
private struct SSHRecoveryReply: Decodable, Sendable {
  let outcome: String
  let profileID: UUID?
  let token: String?
  let values: ServerSSHRecoveryValues?
  let sourceProvenance: SSHProfileSourceProvenance?
}
