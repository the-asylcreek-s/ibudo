import Foundation
import GRDB
import IbudoCore

extension SSHProfileStore {
  public func recoveryIntent(id: UUID) throws -> SSHProfileRecoveryReadOutcome {
    try database.queue.read { db in
      guard
        let candidate = try SSHProfileRecoveryReader.candidate(
          id: id, in: db, observe: recoveryObservation)
      else { return .missing }
      guard case .recoverable(let values, let preserved) = candidate else { return .unavailable }
      guard
        let digest = try SSHProfileExactFingerprint.digest(
          id: id, in: db, observe: recoveryObservation)
      else { return .missing }
      let token = try SSHProfileRecoveryToken(
        encodedValue: digest)
      return .available(
        SSHProfileRecoveryEditorIntent(
          profileID: id,
          token: token,
          values: values,
          sourceProvenance: preserved.provenance
        ))
    }
  }

  public func recoverProfile(
    id: UUID,
    token: SSHProfileRecoveryToken,
    draft: SSHProfileEditableDraft
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    try mutation { db in
      guard
        let digest = try SSHProfileExactFingerprint.digest(
          id: id, in: db, observe: recoveryObservation)
      else { return .missing }
      guard digest == token.encodedValue else { return .stale }
      guard
        let candidate = try SSHProfileRecoveryReader.candidate(
          id: id, in: db, observe: recoveryObservation),
        case .recoverable(_, let preserved) = candidate,
        preserved.revision < UInt64(Int64.max)
      else { return .unavailable }
      let recovered = try draft.makeProfile(
        id: id,
        profileRevision: preserved.revision + 1,
        credentialLinks: preserved.credentialLinks,
        sourceProvenance: preserved.provenance,
        createdAt: preserved.createdAt,
        updatedAt: commitTimestamp(db),
        lastSuccessfulConnectionAt: preserved.lastSuccessfulConnectionAt,
        lastLaunchAttemptAt: preserved.lastLaunchAttemptAt)
      _ = try SSHProfileLaunchSnapshot(profile: recovered)
      try SSHProfileRowCodec.replaceEditable(recovered, in: db)
      return .succeeded(recovered)
    }
  }

  public func invalidDeletionToken(id: UUID) throws
    -> SSHProfileMutationOutcome<SSHInvalidProfileDeletionToken>
  {
    try database.queue.read { db in
      guard
        let candidate = try SSHProfileRecoveryReader.candidate(
          id: id, in: db, observe: recoveryObservation)
      else { return .missing }
      guard case .valid = candidate else {
        guard
          let digest = try SSHProfileExactFingerprint.digest(
            id: id, in: db, observe: recoveryObservation)
        else { return .missing }
        return .succeeded(try SSHInvalidProfileDeletionToken(encodedValue: digest))
      }
      return .unavailable
    }
  }

  public func deleteInvalidProfile(
    id: UUID,
    token: SSHInvalidProfileDeletionToken
  ) throws -> SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> {
    try mutation { db in
      guard
        let digest = try SSHProfileExactFingerprint.digest(
          id: id, in: db, observe: recoveryObservation)
      else { return .missing }
      guard digest == token.encodedValue else { return .stale }
      guard
        let candidate = try SSHProfileRecoveryReader.candidate(
          id: id, in: db, observe: recoveryObservation)
      else { return .missing }
      guard case .valid = candidate else {
        guard
          try Bool.fetchOne(
            db,
            sql: """
              SELECT NOT EXISTS(
                SELECT 1 FROM ssh_profile_credential_links WHERE profile_id = ?
              )
              """,
            arguments: [id.uuidString]) == true
        else { return .unavailable }
        try db.execute(sql: "DELETE FROM ssh_profiles WHERE id = ?", arguments: [id.uuidString])
        return .succeeded(SSHProfileMutationAcknowledgement())
      }
      return .unavailable
    }
  }
}
