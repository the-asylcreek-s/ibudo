import Foundation
import IbudoCore

/// Keeps an uncertain profile write tied to its original server receipt.
public actor ServerSSHProfileActionBackend {
  public let service: ServerSSHService
  private var pending: (operation: Operation, owner: ServerIdentity, receiptID: String)?
  private var isMutating = false

  public init(service: ServerSSHService) { self.service = service }

  public typealias Operation = SSHProfileMutationRequest

  public func resumePendingMutation(_ operation: Operation) async throws
    -> ServerSSHProfileMutationResult?
  {
    guard !isMutating else {
      throw ServerServiceError.remote(
        code: "ssh_operation_pending", message: "An SSH profile change is in progress.")
    }
    isMutating = true
    defer { isMutating = false }
    try Task.checkCancellation()
    return try await resolvePending(operation)
  }

  private func resolvePending(_ operation: Operation) async throws
    -> ServerSSHProfileMutationResult?
  {
    if let pending {
      // A receipt dies with the server run that issued it and expires after ten
      // minutes. Holding a dead one would refuse every later profile change.
      guard try await service.identity() == pending.owner else {
        self.pending = nil
        throw Self.outcomeLost
      }
      let result: ServerSSHProfileMutationResult
      do {
        result = try await service.mutationResult(operationID: pending.receiptID)
      } catch ServerServiceError.remote(let code, _) where code != "operation_pending" {
        self.pending = nil
        throw Self.outcomeLost
      } catch {
        throw Self.unconfirmed
      }
      self.pending = nil
      guard pending.operation == operation else {
        throw ServerServiceError.remote(
          code: "ssh_previous_operation_resolved",
          message:
            "The previous profile change has finished. Refresh profiles before making another change."
        )
      }
      return try Self.requireAuthorized(result)
    }
    return nil
  }

  public func mutate(_ operation: Operation) async throws -> ServerSSHProfileMutationResult {
    guard !isMutating else {
      throw ServerServiceError.remote(
        code: "ssh_operation_pending", message: "An SSH profile change is in progress.")
    }
    isMutating = true
    defer { isMutating = false }
    try Task.checkCancellation()
    if let result = try await resolvePending(operation) { return result }
    let owner = try await service.identity()
    do {
      let result: ServerSSHProfileMutationResult
      switch operation {
      case .create(let draft): result = try await service.create(draft)
      case .update(let id, let revision, let draft):
        result = try await service.update(id: id, revision: revision, draft: draft)
      case .recover(let id, let token, let draft):
        result = try await service.recover(id: id, token: token, draft: draft)
      case .duplicate(let id, let revision):
        result = try await service.duplicate(id: id, revision: revision)
      case .delete(let id, let revision):
        result = try await service.delete(id: id, revision: revision)
      case .deleteInvalid(let id, let token):
        result = try await service.deleteInvalid(id: id, token: token)
      case .favorite(let id, let revision, let value):
        result = try await service.favorite(id: id, revision: revision, value: value)
      }
      return try Self.requireAuthorized(result)
    } catch ServerSSHExchangeError.unconfirmed(let receiptID) {
      pending = (operation, owner, receiptID)
      throw Self.unconfirmed
    }
  }

  public func profileMutation(_ operation: Operation) async throws -> SSHProfileMutationOutcome<
    SSHProfile
  > {
    let result = try await mutate(operation)
    switch result.outcome {
    case .succeeded:
      guard let profile = result.profile else { throw ServerServiceError.invalidResponse }
      return .succeeded(profile)
    case .missing: return .missing
    case .stale: return .stale
    case .unavailable, .localAuthenticationRequired: return .unavailable
    }
  }

  public func deletion(_ operation: Operation) async throws -> SSHProfileMutationOutcome<
    SSHProfileMutationAcknowledgement
  > {
    switch try await mutate(operation).outcome {
    case .succeeded: return .succeeded(SSHProfileMutationAcknowledgement())
    case .missing: return .missing
    case .stale: return .stale
    case .unavailable, .localAuthenticationRequired: return .unavailable
    }
  }

  private static var unconfirmed: ServerServiceError {
    .remote(
      code: "ssh_operation_unconfirmed",
      message: "The SSH profile change is unconfirmed. Retry to check its original receipt.")
  }

  private static var outcomeLost: ServerServiceError {
    .remote(
      code: "ssh_operation_outcome_lost",
      message:
        "The server no longer has the result of the profile change. Check the profile list before trying again."
    )
  }

  private static func requireAuthorized(_ result: ServerSSHProfileMutationResult) throws
    -> ServerSSHProfileMutationResult
  {
    guard result.outcome != .localAuthenticationRequired else {
      throw ServerServiceError.remote(
        code: "local_authentication_required",
        message: "Manage saved credentials on the owning Mac.")
    }
    return result
  }
}
