import Foundation
import GRDB
import IbudoCore

public struct SSHCredentialLinkWrite: Sendable, Equatable {
  public let purpose: SSHCredentialPurpose
  public let credentialID: SSHCredentialID

  public init(
    purpose: SSHCredentialPurpose,
    credentialID: SSHCredentialID
  ) {
    self.purpose = purpose
    self.credentialID = credentialID
  }
}

public struct SSHCredentialLinkedReference: Sendable, Equatable {
  public let purpose: SSHCredentialPurpose
  public let reference: SSHCredentialReference

  public init(purpose: SSHCredentialPurpose, reference: SSHCredentialReference) {
    self.purpose = purpose
    self.reference = reference
  }
}

public struct SSHCredentialProfileMutationResult: Sendable, Equatable {
  public let profile: SSHProfile
  public let cleanupWork: SSHCredentialDeletionCleanupWork

  public init(profile: SSHProfile, cleanupWork: SSHCredentialDeletionCleanupWork) {
    self.profile = profile
    self.cleanupWork = cleanupWork
  }
}

public struct SSHCredentialProfileDeletionResult: Sendable, Equatable {
  public let mutationCommitted: Bool
  public let cleanupWork: SSHCredentialDeletionCleanupWork

  public init(mutationCommitted: Bool, cleanupWork: SSHCredentialDeletionCleanupWork) {
    self.mutationCommitted = mutationCommitted
    self.cleanupWork = cleanupWork
  }
}

public enum SSHCredentialPendingDeletionDisposition: Sendable, Equatable {
  case deleteItem
  case preserveReferencedItem
  case missing
}

extension SSHProfileMutationOutcome {
  public var success: Success? {
    guard case .succeeded(let value) = self else { return nil }
    return value
  }
}

public struct SSHCredentialStore: Sendable {
  let database: AppDatabase
  let commitTimestamp: @Sendable (Database) -> Date
  let profileID: @Sendable (Database) -> UUID

  public init(database: AppDatabase) {
    self.database = database
    self.commitTimestamp = { _ in Date() }
    self.profileID = { _ in UUID() }
  }

  init(
    database: AppDatabase,
    commitTimestamp: @escaping @Sendable (Database) -> Date,
    profileID: @escaping @Sendable (Database) -> UUID = { _ in UUID() }
  ) {
    self.database = database
    self.commitTimestamp = commitTimestamp
    self.profileID = profileID
  }

  public func references(profileID: UUID) throws -> [SSHCredentialLinkedReference] {
    try database.queue.read { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT
            \(Self.boundedTextProjection(
              "l.purpose", alias: "purpose",
              maxBytes: SSHCredentialLimits.maxPurposeRawUTF8ByteCount)),
            \(Self.boundedTextProjection(
              "c.id", alias: "id", maxBytes: SSHProfileLimits.maxCredentialIDUTF8ByteCount)),
            CASE WHEN \(Self.validCredentialMetadataSQL(alias: "c"))
              THEN CAST(c.created_at AS REAL) END AS created_at,
            CASE WHEN \(Self.validCredentialMetadataSQL(alias: "c"))
              THEN CAST(c.updated_at AS REAL) END AS updated_at,
            CASE WHEN \(Self.validCredentialMetadataSQL(alias: "c"))
              THEN 1 ELSE 0 END AS valid_metadata
          FROM ssh_profile_credential_links l
          LEFT JOIN ssh_credentials c ON c.id = l.credential_id
          WHERE l.profile_id = ? ORDER BY CASE l.purpose
            WHEN 'login_password' THEN 0
            WHEN 'private_key_passphrase' THEN 1
            WHEN 'administrator_password' THEN 2
            ELSE 3 END
          """,
        arguments: [profileID.uuidString]
      ).map { try Self.linkedReference($0) }
    }
  }

  public func referenceCount(credentialID: SSHCredentialID) throws -> Int {
    try database.queue.read { db in
      try Int.fetchOne(
        db,
        sql: "SELECT COUNT(*) FROM ssh_profile_credential_links WHERE credential_id = ?",
        arguments: [credentialID.rawValue.uuidString]) ?? 0
    }
  }

  public func recordPendingDeletion(credentialID: SSHCredentialID) throws {
    try database.queue.write { db in
      let timestamp = try finiteTimestamp(db)
      try db.execute(
        sql: """
          INSERT INTO ssh_credential_pending_deletions (credential_id, created_at)
          VALUES (?, ?) ON CONFLICT(credential_id) DO NOTHING
          """,
        arguments: [credentialID.rawValue.uuidString, timestamp])
    }
  }

  public func pendingDeletionWork() throws -> SSHCredentialDeletionCleanupWork {
    try database.queue.read { db in
      return try SSHCredentialDeletionCleanupWork(
        credentialIDs: try pendingIDs(
          table: "ssh_credential_pending_deletions",
          limit: SSHCredentialPurpose.allCases.count,
          in: db))
    }
  }

  public func pendingDeletionDrainUpperBound() throws -> (
    createdAt: TimeInterval, credentialID: SSHCredentialID
  )? {
    try database.queue.read { db in
      guard
        let row = try pendingDeletionRows(
          order: "DESC", limit: 1, after: nil, through: nil, in: db
        ).first
      else { return nil }
      return try pendingDeletionPosition(row)
    }
  }

  public func pendingDeletionWork(
    after: (createdAt: TimeInterval, credentialID: SSHCredentialID)?,
    through upperBound: (createdAt: TimeInterval, credentialID: SSHCredentialID)
  ) throws -> (
    work: SSHCredentialDeletionCleanupWork,
    next: (createdAt: TimeInterval, credentialID: SSHCredentialID)?
  ) {
    try database.queue.read { db in
      let rows = try pendingDeletionRows(
        order: "ASC", limit: SSHCredentialPurpose.allCases.count,
        after: after, through: upperBound, in: db)
      let positions = try rows.map(pendingDeletionPosition)
      return (
        try SSHCredentialDeletionCleanupWork(credentialIDs: positions.map(\.credentialID)),
        positions.last
      )
    }
  }

  public func preparePendingDeletion(
    credentialID: SSHCredentialID
  ) throws -> SSHCredentialPendingDeletionDisposition {
    try database.queue.write { db in
      let rawID = credentialID.rawValue.uuidString
      guard
        try Bool.fetchOne(
          db,
          sql:
            "SELECT EXISTS(SELECT 1 FROM ssh_credential_pending_deletions WHERE credential_id = ?)",
          arguments: [rawID]) == true
      else { return .missing }
      if try referenceCount(rawID, in: db) > 0 {
        try db.execute(
          sql: "DELETE FROM ssh_credential_pending_deletions WHERE credential_id = ?",
          arguments: [rawID])
        return .preserveReferencedItem
      }
      return .deleteItem
    }
  }

  public func completePendingDeletion(credentialID: SSHCredentialID) throws {
    try database.queue.write { db in
      let rawID = credentialID.rawValue.uuidString
      guard try referenceCount(rawID, in: db) == 0 else {
        try db.execute(
          sql: "DELETE FROM ssh_credential_pending_deletions WHERE credential_id = ?",
          arguments: [rawID])
        return
      }
      try db.execute(sql: "DELETE FROM ssh_credentials WHERE id = ?", arguments: [rawID])
      try db.execute(
        sql: "DELETE FROM ssh_credential_pending_deletions WHERE credential_id = ?",
        arguments: [rawID])
    }
  }

  public func discardPendingDeletion(credentialID: SSHCredentialID) throws {
    try database.queue.write { db in
      try db.execute(
        sql: "DELETE FROM ssh_credential_pending_deletions WHERE credential_id = ?",
        arguments: [credentialID.rawValue.uuidString])
    }
  }

  public func advanceUpdatedAtAfterSecretMutation(
    credentialID: SSHCredentialID
  ) throws -> SSHCredentialReference? {
    try database.queue.write { db in
      let rawID = credentialID.rawValue.uuidString
      guard
        let row = try Row.fetchOne(
          db,
          sql: """
            SELECT created_at, updated_at,
              CASE WHEN \(Self.validCredentialMetadataSQL(alias: "ssh_credentials"))
                THEN 1 ELSE 0 END AS valid_metadata
            FROM ssh_credentials WHERE id = ?
            """,
          arguments: [rawID])
      else { return nil }
      guard (row["valid_metadata"] as Int64) == 1,
        let created = Self.finiteDate(row["created_at"] as Double),
        let previous = Self.finiteDate(row["updated_at"] as Double)
      else { throw SSHProfileValidationError.invalidCredentialLink }
      let updated = try finiteTimestamp(db)
      guard updated > previous.timeIntervalSince1970 else {
        throw SSHProfileValidationError.invalidTimestampOrder
      }
      try db.execute(
        sql: "UPDATE ssh_credentials SET updated_at = ? WHERE id = ?",
        arguments: [updated, rawID])
      return SSHCredentialReference(
        id: credentialID,
        createdAt: created,
        updatedAt: Date(timeIntervalSince1970: updated))
    }
  }

  public func replaceProfileCredentialLinks(
    profileID: UUID,
    expectedRevision: SSHProfileRevision,
    links: [SSHCredentialLinkWrite]
  ) throws -> SSHProfileMutationOutcome<SSHCredentialProfileMutationResult> {
    guard validLinkWrites(links) else { return .unavailable }
    return try credentialMutation { db in
      guard let stored = try SSHProfileRowCodec.fetch(id: profileID, in: db) else {
        return .missing
      }
      guard stored.revision == Int64(expectedRevision.rawValue) else { return .stale }
      guard let current = try SSHProfileRowCodec.validProfile(stored),
        current.profileRevision < UInt64(Int64.max)
      else { return .unavailable }
      let oldIDs = Set(current.credentialLinks.map(\.credentialID))
      let timestamp = try finiteTimestamp(db)
      guard
        let metadata = try metadataPreparation(
          for: links,
          targetProfileID: profileID,
          existingCredentialIDs: oldIDs,
          in: db)
      else {
        return .unavailable
      }
      try apply(metadata, timestamp: timestamp, in: db)
      try db.execute(
        sql: "DELETE FROM ssh_profile_credential_links WHERE profile_id = ?",
        arguments: [profileID.uuidString])
      for link in links {
        try db.execute(
          sql: """
            INSERT INTO ssh_profile_credential_links (profile_id, purpose, credential_id)
            VALUES (?, ?, ?)
            """,
          arguments: [
            profileID.uuidString, link.purpose.rawValue, link.credentialID.rawValue.uuidString,
          ])
      }
      let cleanup = try recordUnreferenced(
        oldIDs.subtracting(Set(links.map(\.credentialID))), timestamp: timestamp, in: db)
      let profile = try replacing(
        current,
        links: links.map {
          SSHProfileCredentialLink(
            purpose: $0.purpose, credentialID: $0.credentialID)
        }, updatedAt: Date(timeIntervalSince1970: timestamp))
      try db.execute(
        sql: "UPDATE ssh_profiles SET profile_revision = ?, updated_at = ? WHERE id = ?",
        arguments: [Int64(profile.profileRevision), timestamp, profileID.uuidString])
      return .succeeded(
        SSHCredentialProfileMutationResult(
          profile: profile,
          cleanupWork: try SSHCredentialDeletionCleanupWork(credentialIDs: cleanup)))
    }
  }

  public func createProfile(
    draft: SSHProfileEditableDraft,
    links: [SSHCredentialLinkWrite]
  ) throws -> SSHProfileMutationOutcome<SSHCredentialProfileMutationResult> {
    guard validLinkWrites(links) else { return .unavailable }
    return try credentialMutation { db in
      let timestamp = try finiteTimestamp(db)
      let id = profileID(db)
      guard
        let metadata = try metadataPreparation(
          for: links,
          targetProfileID: id,
          existingCredentialIDs: [],
          in: db)
      else {
        return .unavailable
      }
      try apply(metadata, timestamp: timestamp, in: db)
      let profile = try draft.makeProfile(
        id: id,
        credentialLinks: links.map {
          SSHProfileCredentialLink(purpose: $0.purpose, credentialID: $0.credentialID)
        },
        createdAt: Date(timeIntervalSince1970: timestamp),
        updatedAt: Date(timeIntervalSince1970: timestamp))
      try SSHProfileRowCodec.insert(profile, in: db)
      return .succeeded(
        SSHCredentialProfileMutationResult(
          profile: profile,
          cleanupWork: try SSHCredentialDeletionCleanupWork(credentialIDs: [])))
    }
  }

  public func updateProfile(
    id: UUID,
    expectedRevision: SSHProfileRevision,
    draft: SSHProfileEditableDraft,
    links: [SSHCredentialLinkWrite]
  ) throws -> SSHProfileMutationOutcome<SSHCredentialProfileMutationResult> {
    guard validLinkWrites(links) else { return .unavailable }
    return try credentialMutation { db in
      guard let stored = try SSHProfileRowCodec.fetch(id: id, in: db) else { return .missing }
      guard stored.revision == Int64(expectedRevision.rawValue) else { return .stale }
      guard let current = try SSHProfileRowCodec.validProfile(stored),
        current.profileRevision < UInt64(Int64.max)
      else { return .unavailable }
      let oldIDs = Set(current.credentialLinks.map(\.credentialID))
      let timestamp = try finiteTimestamp(db)
      guard
        let metadata = try metadataPreparation(
          for: links,
          targetProfileID: id,
          existingCredentialIDs: oldIDs,
          in: db)
      else {
        return .unavailable
      }
      try apply(metadata, timestamp: timestamp, in: db)
      try db.execute(
        sql: "DELETE FROM ssh_profile_credential_links WHERE profile_id = ?",
        arguments: [id.uuidString])
      for link in links {
        try db.execute(
          sql: """
            INSERT INTO ssh_profile_credential_links (profile_id, purpose, credential_id)
            VALUES (?, ?, ?)
            """,
          arguments: [id.uuidString, link.purpose.rawValue, link.credentialID.rawValue.uuidString])
      }
      let cleanup = try recordUnreferenced(
        oldIDs.subtracting(Set(links.map(\.credentialID))), timestamp: timestamp, in: db)
      let profile = try draft.makeProfile(
        id: current.id,
        profileRevision: current.profileRevision + 1,
        credentialLinks: links.map {
          SSHProfileCredentialLink(purpose: $0.purpose, credentialID: $0.credentialID)
        },
        sourceProvenance: current.sourceProvenance,
        createdAt: current.createdAt,
        updatedAt: Date(timeIntervalSince1970: timestamp),
        lastSuccessfulConnectionAt: current.lastSuccessfulConnectionAt,
        lastLaunchAttemptAt: current.lastLaunchAttemptAt)
      try SSHProfileRowCodec.replaceEditable(profile, in: db)
      return .succeeded(
        SSHCredentialProfileMutationResult(
          profile: profile,
          cleanupWork: try SSHCredentialDeletionCleanupWork(credentialIDs: cleanup)))
    }
  }

  public func unlink(
    profileID: UUID,
    expectedRevision: SSHProfileRevision,
    purpose: SSHCredentialPurpose
  ) throws -> SSHProfileMutationOutcome<SSHCredentialProfileMutationResult> {
    let current = try references(profileID: profileID)
    guard current.contains(where: { $0.purpose == purpose }) else { return .missing }
    return try replaceProfileCredentialLinks(
      profileID: profileID,
      expectedRevision: expectedRevision,
      links: current.filter { $0.purpose != purpose }.map {
        SSHCredentialLinkWrite(purpose: $0.purpose, credentialID: $0.reference.id)
      })
  }

  public func deleteProfile(
    id: UUID,
    expectedRevision: SSHProfileRevision
  ) throws -> SSHProfileMutationOutcome<SSHCredentialProfileDeletionResult> {
    try credentialMutation { db in
      guard let stored = try SSHProfileRowCodec.fetch(id: id, in: db) else { return .missing }
      guard stored.revision == Int64(expectedRevision.rawValue) else { return .stale }
      guard let profile = try SSHProfileRowCodec.validProfile(stored) else { return .unavailable }
      let credentialIDs = Set(profile.credentialLinks.map(\.credentialID))
      try db.execute(sql: "DELETE FROM ssh_profiles WHERE id = ?", arguments: [id.uuidString])
      let cleanup = try recordUnreferenced(
        credentialIDs, timestamp: try finiteTimestamp(db), in: db)
      return .succeeded(
        SSHCredentialProfileDeletionResult(
          mutationCommitted: true,
          cleanupWork: try SSHCredentialDeletionCleanupWork(credentialIDs: cleanup)))
    }
  }

  public func deleteInvalidProfile(
    id: UUID,
    token: SSHInvalidProfileDeletionToken
  ) throws -> SSHProfileMutationOutcome<SSHCredentialProfileDeletionResult> {
    try credentialMutation { db in
      guard
        let digest = try SSHProfileExactFingerprint.digest(id: id, in: db, observe: { _ in })
      else { return .missing }
      guard digest == token.encodedValue else { return .stale }
      guard
        let candidate = try SSHProfileRecoveryReader.candidate(id: id, in: db, observe: { _ in })
      else { return .missing }
      guard case .valid = candidate else {
        let credentialIDs = try safelyTypedCredentialIDs(profileID: id, in: db)
        try db.execute(sql: "DELETE FROM ssh_profiles WHERE id = ?", arguments: [id.uuidString])
        let cleanup = try recordUnreferenced(
          credentialIDs, timestamp: try finiteTimestamp(db), in: db)
        return .succeeded(
          SSHCredentialProfileDeletionResult(
            mutationCommitted: true,
            cleanupWork: try SSHCredentialDeletionCleanupWork(credentialIDs: cleanup)))
      }
      return .unavailable
    }
  }

  private func finiteTimestamp(_ db: Database) throws -> Double {
    let value = commitTimestamp(db).timeIntervalSince1970
    guard value.isFinite else { throw SSHProfileValidationError.invalidTimestampOrder }
    return value
  }

  private func validLinkWrites(_ links: [SSHCredentialLinkWrite]) -> Bool {
    links.count <= SSHCredentialPurpose.allCases.count
      && Set(links.map(\.purpose)).count == links.count
      && SSHProfileCredentialLink.hasValidSharing(
        links.map {
          SSHProfileCredentialLink(purpose: $0.purpose, credentialID: $0.credentialID)
        })
  }

  private func credentialMutation<Success: Sendable & Equatable>(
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

  private func metadataPreparation(
    for links: [SSHCredentialLinkWrite],
    targetProfileID: UUID,
    existingCredentialIDs: Set<SSHCredentialID>,
    in db: Database
  ) throws -> [SSHCredentialID]? {
    var result: [SSHCredentialID] = []
    for credentialID in Set(links.map(\.credentialID)).sorted(
      by: { $0.rawValue.uuidString < $1.rawValue.uuidString })
    {
      let rawID = credentialID.rawValue.uuidString
      if !existingCredentialIDs.contains(credentialID) {
        guard
          try Bool.fetchOne(
            db,
            sql: """
              SELECT NOT EXISTS(
                SELECT 1 FROM ssh_profile_credential_links
                WHERE credential_id = ? AND profile_id <> ?
              )
              """,
            arguments: [rawID, targetProfileID.uuidString]) == true
        else { return nil }
      }
      if let row = try Row.fetchOne(
        db,
        sql: """
          SELECT CASE WHEN \(Self.validCredentialMetadataSQL(alias: "ssh_credentials"))
              THEN 1 ELSE 0 END AS valid_metadata
          FROM ssh_credentials WHERE id = ?
          """,
        arguments: [rawID])
      {
        guard (row["valid_metadata"] as Int64) == 1 else { return nil }
        continue
      }
      guard
        try Bool.fetchOne(
          db,
          sql: """
            SELECT EXISTS(
              SELECT 1 FROM ssh_credential_pending_deletions WHERE credential_id = ?
            )
            """,
          arguments: [rawID]) == true
      else { return nil }
      result.append(credentialID)
    }
    return result
  }

  private func apply(
    _ metadata: [SSHCredentialID],
    timestamp: Double,
    in db: Database
  ) throws {
    for credentialID in metadata {
      let rawID = credentialID.rawValue.uuidString
      try db.execute(
        sql: "INSERT INTO ssh_credentials VALUES (?, ?, ?)",
        arguments: [rawID, timestamp, timestamp])
      try db.execute(
        sql: "DELETE FROM ssh_credential_pending_deletions WHERE credential_id = ?",
        arguments: [rawID])
    }
  }

  private func safelyTypedCredentialIDs(profileID: UUID, in db: Database) throws
    -> Set<SSHCredentialID>
  {
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT rowid,
               typeof(purpose) AS purpose_type,
               length(CAST(purpose AS BLOB)) AS purpose_bytes,
               typeof(credential_id) AS credential_type,
               length(CAST(credential_id AS BLOB)) AS credential_bytes,
               EXISTS(
                 SELECT 1 FROM ssh_credentials c
                 WHERE c.id = l.credential_id AND \(Self.validCredentialMetadataSQL(alias: "c"))
               )
                 AS owns_metadata
        FROM ssh_profile_credential_links l
        WHERE profile_id = ? ORDER BY purpose, rowid LIMIT ?
        """,
      arguments: [profileID.uuidString, SSHProfileLimits.maxCredentialLinks + 1])
    guard rows.count <= SSHProfileLimits.maxCredentialLinks else { return [] }
    var result: Set<SSHCredentialID> = []
    for row in rows {
      guard (row["purpose_type"] as String) == "text",
        (row["purpose_bytes"] as Int64?) ?? Int64.max <= 64,
        (row["credential_type"] as String) == "text",
        (row["credential_bytes"] as Int64?) ?? Int64.max
          <= SSHProfileLimits.maxCredentialIDUTF8ByteCount,
        (row["owns_metadata"] as Int64) == 1,
        let value = try Row.fetchOne(
          db,
          sql: "SELECT purpose, credential_id FROM ssh_profile_credential_links WHERE rowid = ?",
          arguments: [row["rowid"] as Int64]),
        SSHCredentialPurpose(rawValue: value["purpose"] as String) != nil,
        let id = UUID(uuidString: value["credential_id"] as String)
      else { continue }
      result.insert(SSHCredentialID(id))
    }
    return result
  }

  private func recordUnreferenced(
    _ credentialIDs: Set<SSHCredentialID>,
    timestamp: Double,
    in db: Database
  ) throws -> [SSHCredentialID] {
    var result: [SSHCredentialID] = []
    for id in credentialIDs.sorted(by: { $0.rawValue.uuidString < $1.rawValue.uuidString })
    where try referenceCount(id.rawValue.uuidString, in: db) == 0 {
      try db.execute(
        sql: "DELETE FROM ssh_credentials WHERE id = ?", arguments: [id.rawValue.uuidString])
      try db.execute(
        sql: """
          INSERT INTO ssh_credential_pending_deletions (credential_id, created_at)
          VALUES (?, ?) ON CONFLICT(credential_id) DO NOTHING
          """,
        arguments: [id.rawValue.uuidString, timestamp])
      result.append(id)
    }
    return result
  }

  private func replacing(
    _ profile: SSHProfile,
    links: [SSHProfileCredentialLink],
    updatedAt: Date
  ) throws -> SSHProfile {
    try SSHProfile(
      id: profile.id,
      profileRevision: profile.profileRevision + 1,
      displayName: profile.displayName,
      address: profile.address,
      username: profile.username,
      port: profile.port,
      authenticationMode: profile.authenticationMode,
      identityFileReferences: profile.identityFileReferences,
      supportedOptions: profile.supportedOptions,
      credentialLinks: links,
      tags: profile.tags,
      isFavorite: profile.isFavorite,
      sourceProvenance: profile.sourceProvenance,
      createdAt: profile.createdAt,
      updatedAt: updatedAt,
      lastSuccessfulConnectionAt: profile.lastSuccessfulConnectionAt,
      lastLaunchAttemptAt: profile.lastLaunchAttemptAt)
  }

  private static func linkedReference(_ row: Row) throws -> SSHCredentialLinkedReference {
    guard (row["valid_metadata"] as Int64) == 1,
      let purposeRaw: String = row["purpose"],
      let purpose = SSHCredentialPurpose(rawValue: purposeRaw),
      let idRaw: String = row["id"],
      let id = UUID(uuidString: idRaw),
      let createdValue: Double = row["created_at"],
      let updatedValue: Double = row["updated_at"],
      let created = finiteDate(createdValue),
      let updated = finiteDate(updatedValue),
      updated >= created
    else { throw SSHProfileValidationError.invalidCredentialLink }
    return SSHCredentialLinkedReference(
      purpose: purpose,
      reference: SSHCredentialReference(
        id: SSHCredentialID(id),
        createdAt: created,
        updatedAt: updated))
  }

  private static func finiteDate(_ value: Double) -> Date? {
    guard value.isFinite else { return nil }
    return Date(timeIntervalSince1970: value)
  }

  private func pendingIDs(table: String, limit: Int, in db: Database) throws -> [SSHCredentialID] {
    try Row.fetchAll(
      db,
      sql: """
        SELECT
          \(Self.boundedTextProjection(
            "credential_id", alias: "credential_id",
            maxBytes: SSHProfileLimits.maxCredentialIDUTF8ByteCount)),
          CASE WHEN typeof(created_at) IN ('integer', 'real')
              AND CAST(created_at AS REAL)
                BETWEEN -1.7976931348623157e308 AND 1.7976931348623157e308
            THEN 1 ELSE 0 END AS valid_timestamp
        FROM \(table) ORDER BY created_at, credential_id LIMIT ?
        """,
      arguments: [limit]
    )
    .map { row in
      guard (row["valid_timestamp"] as Int64) == 1,
        let rawID: String = row["credential_id"],
        let id = UUID(uuidString: rawID)
      else { throw SSHProfileValidationError.invalidCredentialLink }
      return SSHCredentialID(id)
    }
  }

  private func pendingDeletionRows(
    order: String,
    limit: Int,
    after: (createdAt: TimeInterval, credentialID: SSHCredentialID)?,
    through: (createdAt: TimeInterval, credentialID: SSHCredentialID)?,
    in db: Database
  ) throws -> [Row] {
    var predicates: [String] = []
    var arguments = StatementArguments()
    if let after {
      predicates.append(
        "(created_at > ? OR (created_at = ? AND credential_id > ?))")
      arguments += [after.createdAt, after.createdAt, after.credentialID.rawValue.uuidString]
    }
    if let through {
      predicates.append(
        "(created_at < ? OR (created_at = ? AND credential_id <= ?))")
      arguments += [
        through.createdAt, through.createdAt, through.credentialID.rawValue.uuidString,
      ]
    }
    arguments += [limit]
    return try Row.fetchAll(
      db,
      sql: """
        SELECT
          \(Self.boundedTextProjection(
            "credential_id", alias: "credential_id",
            maxBytes: SSHProfileLimits.maxCredentialIDUTF8ByteCount)),
          CASE WHEN typeof(created_at) IN ('integer', 'real')
              AND CAST(created_at AS REAL)
                BETWEEN -1.7976931348623157e308 AND 1.7976931348623157e308
            THEN CAST(created_at AS REAL) END AS created_at,
          CASE WHEN typeof(created_at) IN ('integer', 'real')
              AND CAST(created_at AS REAL)
                BETWEEN -1.7976931348623157e308 AND 1.7976931348623157e308
            THEN 1 ELSE 0 END AS valid_timestamp
        FROM ssh_credential_pending_deletions
        \(predicates.isEmpty ? "" : "WHERE " + predicates.joined(separator: " AND "))
        ORDER BY created_at \(order), credential_id \(order) LIMIT ?
        """,
      arguments: arguments)
  }

  private func pendingDeletionPosition(
    _ row: Row
  ) throws -> (createdAt: TimeInterval, credentialID: SSHCredentialID) {
    guard (row["valid_timestamp"] as Int64) == 1,
      let createdAt: Double = row["created_at"],
      let rawID: String = row["credential_id"],
      let id = UUID(uuidString: rawID)
    else { throw SSHProfileValidationError.invalidCredentialLink }
    return (createdAt, SSHCredentialID(id))
  }

  private static func boundedTextProjection(
    _ expression: String,
    alias: String,
    maxBytes: Int
  ) -> String {
    """
    CASE WHEN typeof(\(expression)) = 'text'
        AND length(CAST(\(expression) AS BLOB)) <= \(maxBytes)
      THEN \(expression) END AS \(alias)
    """
  }

  private static func validCredentialMetadataSQL(alias: String) -> String {
    """
    typeof(\(alias).id) = 'text'
      AND length(CAST(\(alias).id AS BLOB)) <= \(SSHProfileLimits.maxCredentialIDUTF8ByteCount)
      AND typeof(\(alias).created_at) IN ('integer', 'real')
      AND typeof(\(alias).updated_at) IN ('integer', 'real')
      AND CAST(\(alias).created_at AS REAL)
        BETWEEN -1.7976931348623157e308 AND 1.7976931348623157e308
      AND CAST(\(alias).updated_at AS REAL)
        BETWEEN -1.7976931348623157e308 AND 1.7976931348623157e308
      AND CAST(\(alias).created_at AS REAL) <= CAST(\(alias).updated_at AS REAL)
    """
  }

  private func referenceCount(_ rawID: String, in db: Database) throws -> Int {
    try Int.fetchOne(
      db,
      sql: "SELECT COUNT(*) FROM ssh_profile_credential_links WHERE credential_id = ?",
      arguments: [rawID]) ?? 0
  }
}

extension SSHProfileRowCodec {
  static func validProfile(_ stored: SSHProfileStoredRow) throws -> SSHProfile? {
    do {
      return try decodeProfile(stored)
    } catch is SSHProfileValidationError {
      return nil
    } catch is SSHProfileRowValidationError {
      return nil
    }
  }
}
