import Foundation
import GRDB
import IbudoCore

public struct SSHProfileStore: Sendable {
  private let database: AppDatabase
  private let commitTimestamp: @Sendable (Database) -> Date
  private let profileID: @Sendable (Database) -> UUID
  private let afterCandidateInsert: @Sendable (Int) -> Void

  public init(database: AppDatabase) {
    self.database = database
    self.commitTimestamp = { _ in Date() }
    self.profileID = { _ in UUID() }
    self.afterCandidateInsert = { _ in }
  }

  init(
    database: AppDatabase,
    commitTimestamp: @escaping @Sendable (Database) -> Date,
    profileID: @escaping @Sendable (Database) -> UUID,
    afterCandidateInsert: @escaping @Sendable (Int) -> Void = { _ in }
  ) {
    self.database = database
    self.commitTimestamp = commitTimestamp
    self.profileID = profileID
    self.afterCandidateInsert = afterCandidateInsert
  }

  public func profile(id: UUID) throws -> SSHProfileReadResult? {
    try database.queue.read { db in
      guard
        let row = try Row.fetchOne(
          db, sql: "SELECT * FROM ssh_profiles WHERE id = ?", arguments: [id.uuidString])
      else { return nil }
      return try readResult(
        row: row, children: try loadChildren(for: id.uuidString, in: db))
    }
  }

  public func listProfiles() throws -> [SSHProfileReadResult] {
    try database.queue.read { db in
      let rows = try Row.fetchAll(db, sql: "SELECT * FROM ssh_profiles ORDER BY rowid")
      let children = try loadChildren(in: db)
      return try rows.map { try readResult(row: $0, children: children) }
    }
  }

  public func insert(profile: SSHProfile) throws {
    _ = try validatedCopy(of: profile)
    try database.queue.write { db in
      try insert(profile, in: db)
    }
  }

  public func insertImportedCandidates(_ selectedCandidates: [SSHProfile]) throws -> [SSHProfile] {
    guard !selectedCandidates.isEmpty else { return [] }
    return try database.queue.write { db in
      try Task.checkCancellation()
      let commitTimestamp = commitTimestamp(db)
      let profiles = try selectedCandidates.map {
        try Task.checkCancellation()
        return try SSHProfile(
          id: profileID(db),
          displayName: $0.displayName,
          address: $0.address,
          username: $0.username,
          port: $0.port,
          authenticationMode: $0.authenticationMode,
          identityFileReferences: $0.identityFileReferences,
          supportedOptions: $0.supportedOptions,
          credentialLinks: $0.credentialLinks,
          tags: $0.tags,
          isFavorite: $0.isFavorite,
          sourceProvenance: $0.sourceProvenance,
          createdAt: commitTimestamp,
          updatedAt: commitTimestamp
        )
      }
      for (index, profile) in profiles.enumerated() {
        try Task.checkCancellation()
        try insert(profile, in: db)
        afterCandidateInsert(index)
      }
      try Task.checkCancellation()
      return profiles
    }
  }

  private func insert(_ profile: SSHProfile, in db: Database) throws {
    let provenance = profile.sourceProvenance
    guard let revision = Int64(exactly: profile.profileRevision) else {
      throw SSHProfileValidationError.invalidRevision
    }
    guard profile.createdAt.timeIntervalSince1970.isFinite,
      profile.updatedAt.timeIntervalSince1970.isFinite,
      profile.lastSuccessfulConnectionAt?.timeIntervalSince1970.isFinite != false
    else { throw SSHProfileValidationError.invalidTimestampOrder }
    try db.execute(
      sql: """
        INSERT INTO ssh_profiles (
          id, profile_revision, display_name, address, username, port, authentication_mode,
          identities_only, add_keys_to_agent, permit_local_command, local_command, is_favorite,
          source_id, source_host_selector, source_declaration_start_line,
          source_declaration_end_line, source_kind, source_importer_version,
          created_at, updated_at, last_successful_connection_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """,
      arguments: [
        profile.id.uuidString, revision, profile.displayName, profile.address,
        profile.username, profile.port.map { Int($0) }, profile.authenticationMode.rawValue,
        profile.supportedOptions.identitiesOnly?.rawValue,
        profile.supportedOptions.addKeysToAgent?.rawValue,
        profile.supportedOptions.permitLocalCommand?.rawValue,
        profile.supportedOptions.localCommand, profile.isFavorite,
        provenance?.sourceID, provenance?.hostSelector,
        provenance.map { Int64($0.declaration.startLine) },
        provenance.map { Int64($0.declaration.endLine) }, provenance?.sourceKind.rawValue,
        provenance.map { Int64($0.importerVersion) }, profile.createdAt.timeIntervalSince1970,
        profile.updatedAt.timeIntervalSince1970,
        profile.lastSuccessfulConnectionAt?.timeIntervalSince1970,
      ]
    )
    try insertValues(
      profile.identityFileReferences.map(\.path), table: "ssh_profile_identity_files",
      column: "path", profileID: profile.id, in: db)
    try insertValues(
      profile.tags, table: "ssh_profile_tags", column: "tag", profileID: profile.id, in: db)
    try insertValues(
      profile.credentialLinks.map { $0.credentialID.rawValue.uuidString },
      table: "ssh_profile_credential_links", column: "credential_id", profileID: profile.id, in: db)
    for (position, assignment) in profile.supportedOptions.setEnv.enumerated() {
      try db.execute(
        sql:
          "INSERT INTO ssh_profile_set_env (profile_id, position, name, value) VALUES (?, ?, ?, ?)",
        arguments: [profile.id.uuidString, position, assignment.name, assignment.value])
    }
    for (position, span) in (provenance?.contributingSpans ?? []).enumerated() {
      try db.execute(
        sql:
          "INSERT INTO ssh_profile_provenance_spans (profile_id, position, source_id, start_line, end_line) VALUES (?, ?, ?, ?, ?)",
        arguments: [
          profile.id.uuidString, position, span.sourceID, Int64(span.startLine),
          Int64(span.endLine),
        ])
    }
  }

  private func insertValues(
    _ values: [String], table: String, column: String, profileID: UUID, in db: Database
  ) throws {
    for (position, value) in values.enumerated() {
      try db.execute(
        sql: "INSERT INTO \(table) (profile_id, position, \(column)) VALUES (?, ?, ?)",
        arguments: [profileID.uuidString, position, value])
    }
  }

  private func readResult(row: Row, children: ProfileChildren) throws -> SSHProfileReadResult {
    guard let id = UUID(uuidString: row["id"] as String) else {
      throw DatabaseError(resultCode: .SQLITE_CORRUPT, message: "Invalid SSH profile identity")
    }
    do {
      return .valid(try decodeProfile(id: id, row: row, children: children))
    } catch let error as SSHProfileValidationError {
      return .invalid(
        try SSHProfileInvalidResult(profileID: id, reasonCodes: [reasonCode(for: error)]))
    } catch let error as RowValidationError {
      return .invalid(
        try SSHProfileInvalidResult(profileID: id, reasonCodes: [error.reasonCode]))
    }
  }

  private func decodeProfile(id: UUID, row: Row, children: ProfileChildren) throws -> SSHProfile {
    let profileID = id.uuidString
    let identityPaths = children.identityPaths[profileID] ?? []
    let tags = children.tags[profileID] ?? []
    let credentialIDs = children.credentialIDs[profileID] ?? []
    let environmentRows = children.environment[profileID] ?? []
    let options = try SSHProfileOptions(
      identitiesOnly: try optionalEnum(
        row["identities_only"] as String?, as: SSHYesNo.self, error: .invalidSupportedOption),
      addKeysToAgent: try optionalEnum(
        row["add_keys_to_agent"] as String?, as: SSHAddKeysToAgentValue.self,
        error: .invalidSupportedOption),
      setEnv: try environmentRows.map {
        try SSHEnvironmentAssignment(name: $0.name, value: $0.value)
      },
      permitLocalCommand: try optionalEnum(
        row["permit_local_command"] as String?, as: SSHYesNo.self,
        error: .invalidSupportedOption),
      localCommand: row["local_command"]
    )
    let provenance = try decodeProvenance(
      profileID: profileID, row: row, children: children)
    return try SSHProfile(
      id: id,
      profileRevision: try unsigned(row["profile_revision"] as Int64, error: .invalidRevision),
      displayName: row["display_name"],
      address: row["address"],
      username: row["username"],
      port: try port(row["port"] as Int64?),
      authenticationMode: try requiredEnum(
        row["authentication_mode"] as String, as: SSHAuthenticationMode.self,
        error: .invalidAuthenticationMode),
      identityFileReferences: try identityPaths.map(SSHIdentityFileReference.init(path:)),
      supportedOptions: options,
      credentialLinks: try credentialIDs.map {
        guard let id = UUID(uuidString: $0) else {
          throw SSHProfileValidationError.invalidCredentialLink
        }
        return SSHProfileCredentialLink(credentialID: SSHCredentialID(id))
      },
      tags: tags,
      isFavorite: row["is_favorite"],
      sourceProvenance: provenance,
      createdAt: Date(timeIntervalSince1970: row["created_at"]),
      updatedAt: Date(timeIntervalSince1970: row["updated_at"]),
      lastSuccessfulConnectionAt: (row["last_successful_connection_at"] as Double?).map(
        Date.init(timeIntervalSince1970:))
    )
  }

  private func decodeProvenance(profileID: String, row: Row, children: ProfileChildren) throws
    -> SSHProfileSourceProvenance?
  {
    let sourceID: String? = row["source_id"]
    let hostSelector: String? = row["source_host_selector"]
    let declarationStart: Int64? = row["source_declaration_start_line"]
    let declarationEnd: Int64? = row["source_declaration_end_line"]
    let sourceKind: String? = row["source_kind"]
    let importerVersion: Int64? = row["source_importer_version"]
    let spanRows = children.spans[profileID] ?? []
    let valuesAreAbsent =
      sourceID == nil && hostSelector == nil && declarationStart == nil
      && declarationEnd == nil && sourceKind == nil && importerVersion == nil
    guard !valuesAreAbsent || !spanRows.isEmpty else { return nil }
    guard let sourceID, let hostSelector, let declarationStart, let declarationEnd,
      let sourceKind, let importerVersion
    else { throw RowValidationError(reasonCode: .invalidSourceProvenance) }
    return try SSHProfileSourceProvenance(
      sourceID: sourceID,
      hostSelector: hostSelector,
      declaration: SSHSourceSpan(
        sourceID: sourceID,
        startLine: try unsigned(
          declarationStart, error: .invalidSourceSpan),
        endLine: try unsigned(
          declarationEnd, error: .invalidSourceSpan)),
      contributingSpans: try spanRows.map {
        try SSHSourceSpan(
          sourceID: $0.sourceID,
          startLine: try unsigned($0.startLine, error: .invalidSourceSpan),
          endLine: try unsigned($0.endLine, error: .invalidSourceSpan))
      },
      sourceKind: try requiredEnum(
        sourceKind, as: SSHProfileSourceKind.self, error: .invalidSourceProvenance),
      importerVersion: try unsigned(
        importerVersion, error: .invalidSourceProvenance)
    )
  }

  private func loadChildren(in db: Database) throws -> ProfileChildren {
    var children = ProfileChildren()
    for row in try Row.fetchAll(
      db,
      sql: "SELECT profile_id, path FROM ssh_profile_identity_files ORDER BY profile_id, position")
    {
      children.identityPaths[row["profile_id"], default: []].append(row["path"])
    }
    for row in try Row.fetchAll(
      db, sql: "SELECT profile_id, tag FROM ssh_profile_tags ORDER BY profile_id, position")
    {
      children.tags[row["profile_id"], default: []].append(row["tag"])
    }
    for row in try Row.fetchAll(
      db,
      sql:
        "SELECT profile_id, credential_id FROM ssh_profile_credential_links ORDER BY profile_id, position"
    ) {
      children.credentialIDs[row["profile_id"], default: []].append(row["credential_id"])
    }
    for row in try Row.fetchAll(
      db,
      sql: "SELECT profile_id, name, value FROM ssh_profile_set_env ORDER BY profile_id, position")
    {
      children.environment[row["profile_id"], default: []].append(
        StoredEnvironment(name: row["name"], value: row["value"]))
    }
    for row in try Row.fetchAll(
      db,
      sql:
        "SELECT profile_id, source_id, start_line, end_line FROM ssh_profile_provenance_spans ORDER BY profile_id, position"
    ) {
      children.spans[row["profile_id"], default: []].append(
        StoredSpan(
          sourceID: row["source_id"], startLine: row["start_line"], endLine: row["end_line"]))
    }
    return children
  }

  private func loadChildren(for profileID: String, in db: Database) throws -> ProfileChildren {
    var children = ProfileChildren()
    for row in try Row.fetchAll(
      db,
      sql:
        "SELECT profile_id, path FROM ssh_profile_identity_files WHERE profile_id = ? ORDER BY position",
      arguments: [profileID])
    {
      children.identityPaths[profileID, default: []].append(row["path"])
    }
    for row in try Row.fetchAll(
      db,
      sql: "SELECT profile_id, tag FROM ssh_profile_tags WHERE profile_id = ? ORDER BY position",
      arguments: [profileID])
    {
      children.tags[profileID, default: []].append(row["tag"])
    }
    for row in try Row.fetchAll(
      db,
      sql:
        "SELECT profile_id, credential_id FROM ssh_profile_credential_links WHERE profile_id = ? ORDER BY position",
      arguments: [profileID])
    {
      children.credentialIDs[profileID, default: []].append(row["credential_id"])
    }
    for row in try Row.fetchAll(
      db,
      sql:
        "SELECT profile_id, name, value FROM ssh_profile_set_env WHERE profile_id = ? ORDER BY position",
      arguments: [profileID])
    {
      children.environment[profileID, default: []].append(
        StoredEnvironment(name: row["name"], value: row["value"]))
    }
    for row in try Row.fetchAll(
      db,
      sql:
        "SELECT profile_id, source_id, start_line, end_line FROM ssh_profile_provenance_spans WHERE profile_id = ? ORDER BY position",
      arguments: [profileID])
    {
      children.spans[profileID, default: []].append(
        StoredSpan(
          sourceID: row["source_id"], startLine: row["start_line"], endLine: row["end_line"]))
    }
    return children
  }

  private func validatedCopy(of profile: SSHProfile) throws -> SSHProfile {
    try SSHProfile(
      id: profile.id, profileRevision: profile.profileRevision, displayName: profile.displayName,
      address: profile.address, username: profile.username, port: profile.port,
      authenticationMode: profile.authenticationMode,
      identityFileReferences: profile.identityFileReferences,
      supportedOptions: profile.supportedOptions,
      credentialLinks: profile.credentialLinks, tags: profile.tags, isFavorite: profile.isFavorite,
      sourceProvenance: profile.sourceProvenance, createdAt: profile.createdAt,
      updatedAt: profile.updatedAt, lastSuccessfulConnectionAt: profile.lastSuccessfulConnectionAt)
  }

  private func requiredEnum<T: RawRepresentable>(
    _ value: String, as type: T.Type, error: SSHProfileValidationError
  ) throws -> T where T.RawValue == String {
    guard let result = T(rawValue: value) else { throw error }
    return result
  }

  private func optionalEnum<T: RawRepresentable>(
    _ value: String?, as type: T.Type, error: SSHProfileValidationError
  ) throws -> T? where T.RawValue == String {
    guard let value else { return nil }
    return try requiredEnum(value, as: type, error: error)
  }

  private func port(_ value: Int64?) throws -> UInt16? {
    guard let value else { return nil }
    guard let port = UInt16(exactly: value), port > 0 else {
      throw SSHProfileValidationError.invalidPort
    }
    return port
  }

  private func unsigned<T: FixedWidthInteger>(_ value: Int64, error: SSHProfileValidationError)
    throws -> T where T: UnsignedInteger
  {
    guard let result = T(exactly: value) else { throw error }
    return result
  }

  private func reasonCode(for error: SSHProfileValidationError) -> SSHProfileFieldReasonCode {
    SSHProfileFieldReasonCode(rawValue: error.rawValue) ?? .valueTooLong
  }
}

private struct RowValidationError: Error {
  let reasonCode: SSHProfileFieldReasonCode
}

private struct ProfileChildren {
  var identityPaths: [String: [String]] = [:]
  var tags: [String: [String]] = [:]
  var credentialIDs: [String: [String]] = [:]
  var environment: [String: [StoredEnvironment]] = [:]
  var spans: [String: [StoredSpan]] = [:]
}

private struct StoredEnvironment {
  let name: String
  let value: String
}

private struct StoredSpan {
  let sourceID: String
  let startLine: Int64
  let endLine: Int64
}
