import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices

/// Only credential-linked deletion crosses the local authentication boundary.
struct ServerSSHProfileDeletionComposition: Sendable {
  let backend: ServerSSHProfileActionBackend
  let credentials: ServerSSHCredentialService
  let credentialRuntime: SSHCredentialRuntimeComposition
  let refreshProfiles: @MainActor @Sendable () -> Void

  func delete(_ target: SSHProfileCredentialDeletionTarget) async -> SSHCredentialCoordinationResult
  {
    let outcome: SSHCredentialOutcome
    do {
      let profileID: UUID
      let operation: ServerSSHProfileActionBackend.Operation
      switch target {
      case .valid(let id, let revision):
        profileID = id
        operation = .delete(id, revision)
      case .invalid(let id, let token):
        profileID = id
        operation = .deleteInvalid(id, token)
      }
      if try await !credentials.references(profileID: profileID).isEmpty {
        switch target {
        case .valid(let id, let revision):
          return await credentialRuntime.deleteProfile(profileID: id, expectedRevision: revision)
        case .invalid(let id, let token):
          return await credentialRuntime.deleteInvalidProfile(profileID: id, token: token)
        }
      }
      switch try await backend.deletion(operation) {
      case .succeeded:
        outcome = .saved
        await refreshProfiles()
      // `.itemMissing` is about a saved credential; here the profile itself is gone.
      case .missing, .stale: outcome = .staleProfile
      case .unavailable, .failed: outcome = .profileSaveFailed
      }
    } catch {
      outcome = .profileSaveFailed
    }
    do {
      return try SSHCredentialCoordinationResult(
        outcome: outcome, profileLinksCommitted: outcome == .saved,
        touchedPurposes: [], purposeOutcomes: [])
    } catch {
      preconditionFailure("Empty credential result must be valid")
    }
  }
}
