import Foundation
import GRDB
import IbudoCore

extension SSHProfileStore {
  public func createProfile(draft: SSHProfileEditableDraft) throws
    -> SSHProfileMutationOutcome<SSHProfile>
  {
    try mutation {
      let committedAt = commitTimestamp($0)
      let profile = try draft.makeProfile(
        id: profileID($0),
        createdAt: committedAt,
        updatedAt: committedAt)
      try SSHProfileRowCodec.insert(profile, in: $0)
      return .succeeded(profile)
    }
  }

  public func updateProfile(
    id: UUID,
    expectedRevision: SSHProfileRevision,
    draft: SSHProfileEditableDraft
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    try mutation { db in
      guard let stored = try SSHProfileRowCodec.fetch(id: id, in: db) else { return .missing }
      guard stored.revision == Int64(expectedRevision.rawValue) else { return .stale }
      guard let current = try validProfile(stored) else { return .unavailable }
      guard current.profileRevision < UInt64(Int64.max) else { return .unavailable }
      let updated = try draft.makeProfile(
        id: current.id,
        profileRevision: current.profileRevision + 1,
        credentialLinks: current.credentialLinks,
        sourceProvenance: current.sourceProvenance,
        createdAt: current.createdAt,
        updatedAt: commitTimestamp(db),
        lastSuccessfulConnectionAt: current.lastSuccessfulConnectionAt,
        lastLaunchAttemptAt: current.lastLaunchAttemptAt)
      try SSHProfileRowCodec.replaceEditable(updated, in: db)
      return .succeeded(updated)
    }
  }

  public func setFavorite(
    id: UUID,
    expectedRevision: SSHProfileRevision,
    isFavorite: Bool
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    try mutation { db in
      guard let stored = try SSHProfileRowCodec.fetch(id: id, in: db) else { return .missing }
      guard stored.revision == Int64(expectedRevision.rawValue) else { return .stale }
      guard let current = try validProfile(stored) else { return .unavailable }
      guard current.profileRevision < UInt64(Int64.max) else { return .unavailable }
      guard
        let changed = try? SSHProfile(
          id: current.id,
          profileRevision: current.profileRevision + 1,
          displayName: current.displayName,
          address: current.address,
          username: current.username,
          port: current.port,
          authenticationMode: current.authenticationMode,
          identityFileReferences: current.identityFileReferences,
          supportedOptions: current.supportedOptions,
          credentialLinks: current.credentialLinks,
          tags: current.tags,
          isFavorite: isFavorite,
          sourceProvenance: current.sourceProvenance,
          createdAt: current.createdAt,
          updatedAt: commitTimestamp(db),
          lastSuccessfulConnectionAt: current.lastSuccessfulConnectionAt,
          lastLaunchAttemptAt: current.lastLaunchAttemptAt)
      else { return .unavailable }
      try db.execute(
        sql: """
          UPDATE ssh_profiles
          SET is_favorite = ?, profile_revision = ?, updated_at = ?
          WHERE id = ?
          """,
        arguments: [
          isFavorite,
          Int64(changed.profileRevision),
          changed.updatedAt.timeIntervalSince1970,
          id.uuidString,
        ])
      return .succeeded(changed)
    }
  }

  public func duplicateProfile(
    sourceID: UUID,
    expectedRevision: SSHProfileRevision
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    try mutation { db in
      guard let stored = try SSHProfileRowCodec.fetch(id: sourceID, in: db) else {
        return .missing
      }
      guard stored.revision == Int64(expectedRevision.rawValue) else { return .stale }
      guard let source = try validProfile(stored) else { return .unavailable }
      let committedAt = commitTimestamp(db)
      guard let draft = try? SSHProfileRowCodec.draft(from: source) else {
        return .unavailable
      }
      let duplicate = try draft.makeProfile(
        id: profileID(db),
        createdAt: committedAt,
        updatedAt: committedAt)
      try SSHProfileRowCodec.insert(duplicate, in: db)
      return .succeeded(duplicate)
    }
  }

  public func deleteProfile(
    id: UUID,
    expectedRevision: SSHProfileRevision
  ) throws -> SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> {
    try mutation { db in
      guard let stored = try SSHProfileRowCodec.fetch(id: id, in: db) else { return .missing }
      guard stored.revision == Int64(expectedRevision.rawValue) else { return .stale }
      guard let profile = try validProfile(stored), profile.credentialLinks.isEmpty else {
        return .unavailable
      }
      try db.execute(sql: "DELETE FROM ssh_profiles WHERE id = ?", arguments: [id.uuidString])
      return .succeeded(SSHProfileMutationAcknowledgement())
    }
  }

  public func recordLaunchAttempt(
    id: UUID,
    at launchAttemptAt: Date
  ) throws -> SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> {
    guard launchAttemptAt.timeIntervalSince1970.isFinite else {
      throw SSHProfileValidationError.invalidTimestampOrder
    }
    return try mutation { db in
      guard try SSHProfileRowCodec.fetch(id: id, in: db) != nil else { return .missing }
      try db.execute(
        sql: """
          UPDATE ssh_profiles
          SET last_launch_attempt_at = CASE
            WHEN last_launch_attempt_at IS NULL OR last_launch_attempt_at < ? THEN ?
            ELSE last_launch_attempt_at
          END
          WHERE id = ?
          """,
        arguments: [
          launchAttemptAt.timeIntervalSince1970,
          launchAttemptAt.timeIntervalSince1970,
          id.uuidString,
        ])
      return .succeeded(SSHProfileMutationAcknowledgement())
    }
  }

  func validProfile(_ stored: SSHProfileStoredRow) throws -> SSHProfile? {
    do {
      return try SSHProfileRowCodec.decodeProfile(stored)
    } catch is SSHProfileValidationError {
      return nil
    } catch is SSHProfileRowValidationError {
      return nil
    }
  }

  func mutation<Success: Sendable & Equatable>(
    _ body: (Database) throws -> SSHProfileMutationOutcome<Success>
  ) throws -> SSHProfileMutationOutcome<Success> {
    do {
      return try database.queue.write(body)
    } catch let error as DatabaseError
      where error.extendedResultCode.primaryResultCode == .SQLITE_CONSTRAINT
    {
      return .failed(.transactionFailed)
    }
  }
}
