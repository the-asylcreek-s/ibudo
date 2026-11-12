import Foundation

/// The exact profile change whose server receipt may need to be resumed.
public enum SSHProfileMutationRequest: Equatable, Sendable {
  case create(SSHProfileEditableDraft)
  case update(UUID, SSHProfileRevision, SSHProfileEditableDraft)
  case recover(UUID, SSHProfileRecoveryToken, SSHProfileEditableDraft)
  case duplicate(UUID, SSHProfileRevision)
  case delete(UUID, SSHProfileRevision)
  case deleteInvalid(UUID, SSHInvalidProfileDeletionToken)
  case favorite(UUID, SSHProfileRevision, Bool)
}
