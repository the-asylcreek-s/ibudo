import Foundation
import GRDB
import IbudoCore

struct SSHProfileStoredRow {
  let id: UUID?
  let row: Row
  let children: SSHProfileStoredChildren

  var revision: Int64? {
    guard case .int64(let value) = (row["profile_revision"] as DatabaseValue).storage else {
      return nil
    }
    return value
  }
}

struct SSHProfileStoredChildren {
  var identityFiles: [SSHProfilePositionedString] = []
  var tags: [SSHProfilePositionedString] = []
  var credentialLinks: [SSHProfileStoredCredentialLink] = []
  var environment: [SSHProfileStoredEnvironment] = []
  var provenanceSpans: [SSHProfileStoredSpan] = []
  var invalidReason: SSHProfileFieldReasonCode?
}

struct SSHProfileStoredCredentialLink {
  let purpose: String
  let credentialID: String
  let ownsMetadata: Bool
}

struct SSHProfilePositionedString {
  let position: Int64
  let value: String
}

struct SSHProfileStoredEnvironment {
  let position: Int64
  let name: String
  let value: String
}

struct SSHProfileStoredSpan {
  let position: Int64
  let sourceID: String
  let startLine: Int64
  let endLine: Int64
}

enum SSHProfileRowCodec {
  private static let parentTextBounds: [(String, Int, Bool)] = [
    ("id", SSHProfileLimits.maxProfileIDUTF8ByteCount, false),
    ("display_name", SSHProfileLimits.maxDisplayNameUTF8ByteCount, false),
    ("address", SSHProfileLimits.maxAddressUTF8ByteCount, false),
    ("username", SSHProfileLimits.maxUsernameUTF8ByteCount, true),
    ("authentication_mode", SSHProfileLimits.maxAuthenticationModeRawUTF8ByteCount, false),
    ("identities_only", SSHProfileLimits.maxYesNoOptionRawUTF8ByteCount, true),
    ("add_keys_to_agent", SSHProfileLimits.maxAddKeysToAgentRawUTF8ByteCount, true),
    ("permit_local_command", SSHProfileLimits.maxYesNoOptionRawUTF8ByteCount, true),
    ("local_command", SSHProfileLimits.maxLocalCommandUTF8ByteCount, true),
    ("proxy_command", SSHProfileLimits.maxProxyCommandUTF8ByteCount, true),
    ("strict_host_key_checking", SSHProfileLimits.maxYesNoOptionRawUTF8ByteCount, true),
    ("user_known_hosts_file", SSHProfileLimits.maxKnownHostsPathUTF8ByteCount, true),
    ("log_level", SSHProfileLimits.maxYesNoOptionRawUTF8ByteCount, true),
    ("source_id", SSHSourceProvenanceLimits.maxSourceIDUTF8ByteCount, true),
    ("source_host_selector", SSHSourceProvenanceLimits.maxHostSelectorUTF8ByteCount, true),
    ("source_kind", SSHSourceProvenanceLimits.maxSourceKindRawUTF8ByteCount, true),
  ]

  static func fetch(id: UUID, in db: Database) throws -> SSHProfileStoredRow? {
    guard
      let row = try Row.fetchOne(
        db,
        sql: parentSelectSQL(whereClause: "WHERE id = ?"),
        arguments: [id.uuidString])
    else { return nil }
    return SSHProfileStoredRow(
      id: id,
      row: row,
      children: try loadChildren(for: id.uuidString, in: db))
  }

  static func fetchAll(
    in db: Database,
    observe: @escaping (SSHProfileRecoveryReadObservation) -> Void
  ) throws -> [SSHProfileStoredRow] {
    let children = try loadAllChildren(in: db, observe: observe)
    let cursor = try Row.fetchCursor(
      db,
      sql: parentSelectSQL(whereClause: "ORDER BY rowid")
    )
    var profiles: [SSHProfileStoredRow] = []
    while let row = try cursor.next() {
      let storedID: String? = row["id"]
      let id = storedID.flatMap(UUID.init(uuidString:))
      profiles.append(
        SSHProfileStoredRow(
          id: id,
          row: row.copy(),
          children: storedID.flatMap { children[$0] } ?? SSHProfileStoredChildren()))
    }
    return profiles
  }

  static func readResult(_ stored: SSHProfileStoredRow) throws -> SSHProfileReadResult {
    guard stored.id != nil else {
      return .invalid(
        try SSHProfileInvalidResult(profileID: nil, reasonCodes: [.invalidSourceIdentity]))
    }
    do {
      return .valid(try decodeProfile(stored))
    } catch let error as SSHProfileValidationError {
      return .invalid(
        try SSHProfileInvalidResult(
          profileID: stored.id,
          reasonCodes: [reasonCode(for: error)]))
    } catch let error as SSHProfileRowValidationError {
      return .invalid(
        try SSHProfileInvalidResult(profileID: stored.id, reasonCodes: [error.reasonCode]))
    }
  }

  static func decodeProfile(_ stored: SSHProfileStoredRow) throws -> SSHProfile {
    guard let id = stored.id else {
      throw SSHProfileRowValidationError(reasonCode: .invalidSourceIdentity)
    }
    let row = stored.row
    if let reason = parentStorageReason(row) ?? stored.children.invalidReason {
      throw SSHProfileRowValidationError(reasonCode: reason)
    }
    let options = try SSHProfileOptions(
      identitiesOnly: try optionalEnum(
        row["identities_only"] as String?,
        as: SSHYesNo.self,
        error: .invalidSupportedOption),
      addKeysToAgent: try optionalEnum(
        row["add_keys_to_agent"] as String?,
        as: SSHAddKeysToAgentValue.self,
        error: .invalidSupportedOption),
      setEnv: try stored.children.environment.map {
        try SSHEnvironmentAssignment(name: $0.name, value: $0.value)
      },
      permitLocalCommand: try optionalEnum(
        row["permit_local_command"] as String?,
        as: SSHYesNo.self,
        error: .invalidSupportedOption),
      localCommand: row["local_command"],
      proxyCommand: row["proxy_command"],
      connectTimeout: try optionalConnectTimeout(row["connect_timeout"] as Int64?),
      strictHostKeyChecking: try optionalEnum(row["strict_host_key_checking"] as String?, as: SSHStrictHostKeyChecking.self, error: .invalidSupportedOption),
      userKnownHostsFile: row["user_known_hosts_file"],
      logLevel: try optionalEnum(row["log_level"] as String?, as: SSHLogLevel.self, error: .invalidSupportedOption))
    return try SSHProfile(
      id: id,
      profileRevision: try unsigned(row["profile_revision"] as Int64, error: .invalidRevision),
      displayName: row["display_name"],
      address: row["address"],
      username: row["username"],
      port: try port(row["port"] as Int64?),
      authenticationMode: try requiredEnum(
        row["authentication_mode"] as String,
        as: SSHAuthenticationMode.self,
        error: .invalidAuthenticationMode),
      identityFileReferences: try stored.children.identityFiles.map {
        try SSHIdentityFileReference(path: $0.value)
      },
      supportedOptions: options,
      credentialLinks: try stored.children.credentialLinks.map {
        guard let purpose = SSHCredentialPurpose(rawValue: $0.purpose),
          let id = UUID(uuidString: $0.credentialID), $0.ownsMetadata
        else {
          throw SSHProfileValidationError.invalidCredentialLink
        }
        return SSHProfileCredentialLink(purpose: purpose, credentialID: SSHCredentialID(id))
      },
      tags: stored.children.tags.map(\.value),
      isFavorite: row["is_favorite"],
      sourceProvenance: try decodeProvenance(stored),
      createdAt: Date(timeIntervalSince1970: row["created_at"]),
      updatedAt: Date(timeIntervalSince1970: row["updated_at"]),
      lastSuccessfulConnectionAt: (row["last_successful_connection_at"] as Double?).map(
        Date.init(timeIntervalSince1970:)),
      lastLaunchAttemptAt: (row["last_launch_attempt_at"] as Double?).map(
        Date.init(timeIntervalSince1970:)))
  }

  static func validatedCopy(of profile: SSHProfile) throws -> SSHProfile {
    try SSHProfile(
      id: profile.id,
      profileRevision: profile.profileRevision,
      displayName: profile.displayName,
      address: profile.address,
      username: profile.username,
      port: profile.port,
      authenticationMode: profile.authenticationMode,
      identityFileReferences: profile.identityFileReferences,
      supportedOptions: profile.supportedOptions,
      credentialLinks: profile.credentialLinks,
      tags: profile.tags,
      isFavorite: profile.isFavorite,
      sourceProvenance: profile.sourceProvenance,
      createdAt: profile.createdAt,
      updatedAt: profile.updatedAt,
      lastSuccessfulConnectionAt: profile.lastSuccessfulConnectionAt,
      lastLaunchAttemptAt: profile.lastLaunchAttemptAt)
  }

  static func draft(from profile: SSHProfile) throws -> SSHProfileEditableDraft {
    try SSHProfileEditableDraft(
      displayName: profile.displayName,
      address: profile.address,
      username: profile.username,
      port: profile.port,
      identityFilePaths: profile.identityFileReferences.map(\.path),
      tags: profile.tags,
      isFavorite: profile.isFavorite,
      identitiesOnly: profile.supportedOptions.identitiesOnly,
      addKeysToAgent: profile.supportedOptions.addKeysToAgent,
      setEnv: profile.supportedOptions.setEnv,
      permitLocalCommand: profile.supportedOptions.permitLocalCommand,
      localCommand: profile.supportedOptions.localCommand,
      proxyCommand: profile.supportedOptions.proxyCommand,
      connectTimeout: profile.supportedOptions.connectTimeout,
      strictHostKeyChecking: profile.supportedOptions.strictHostKeyChecking,
      userKnownHostsFile: profile.supportedOptions.userKnownHostsFile,
      logLevel: profile.supportedOptions.logLevel)
  }

  private static func parentSelectSQL(whereClause: String) -> String {
    let textColumns = parentTextBounds.map { column, maxBytes, _ in
      boundedTextProjection(column, maxBytes: maxBytes)
    }.joined(separator: ",\n")
    return """
      SELECT
        \(textColumns),
        profile_revision, port, connect_timeout, is_favorite,
        source_declaration_start_line, source_declaration_end_line, source_importer_version,
        created_at, updated_at, last_successful_connection_at, last_launch_attempt_at
      FROM ssh_profiles \(whereClause)
      """
  }

  private static func boundedTextProjection(_ column: String, maxBytes: Int) -> String {
    """
    CASE WHEN typeof(\(column)) = 'text'
           AND length(CAST(\(column) AS BLOB)) <= \(maxBytes)
         THEN \(column) END AS \(column),
    typeof(\(column)) AS \(column)__type,
    length(CAST(\(column) AS BLOB)) AS \(column)__bytes
    """
  }

  static func insert(_ profile: SSHProfile, in db: Database) throws {
    let provenance = profile.sourceProvenance
    guard let revision = Int64(exactly: profile.profileRevision) else {
      throw SSHProfileValidationError.invalidRevision
    }
    try validateTimestamps(profile)
    try db.execute(
      sql: """
        INSERT INTO ssh_profiles (
          id, profile_revision, display_name, address, username, port, authentication_mode,
          identities_only, add_keys_to_agent, permit_local_command, local_command,
          proxy_command, connect_timeout, strict_host_key_checking, user_known_hosts_file, log_level, is_favorite,
          source_id, source_host_selector, source_declaration_start_line,
          source_declaration_end_line, source_kind, source_importer_version,
          created_at, updated_at, last_successful_connection_at, last_launch_attempt_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """,
      arguments: [
        profile.id.uuidString,
        revision,
        profile.displayName,
        profile.address,
        profile.username,
        profile.port.map { Int($0) },
        profile.authenticationMode.rawValue,
        profile.supportedOptions.identitiesOnly?.rawValue,
        profile.supportedOptions.addKeysToAgent?.rawValue,
        profile.supportedOptions.permitLocalCommand?.rawValue,
        profile.supportedOptions.localCommand,
        profile.supportedOptions.proxyCommand,
        profile.supportedOptions.connectTimeout.map { Int64($0) },
        profile.supportedOptions.strictHostKeyChecking?.rawValue,
        profile.supportedOptions.userKnownHostsFile,
        profile.supportedOptions.logLevel?.rawValue,
        profile.isFavorite,
        provenance?.sourceID,
        provenance?.hostSelector,
        provenance.map { Int64($0.declaration.startLine) },
        provenance.map { Int64($0.declaration.endLine) },
        provenance?.sourceKind.rawValue,
        provenance.map { Int64($0.importerVersion) },
        profile.createdAt.timeIntervalSince1970,
        profile.updatedAt.timeIntervalSince1970,
        profile.lastSuccessfulConnectionAt?.timeIntervalSince1970,
        profile.lastLaunchAttemptAt?.timeIntervalSince1970,
      ])
    try insertEditableChildren(profile, in: db)
    for link in profile.credentialLinks {
      try db.execute(
        sql: """
          INSERT INTO ssh_profile_credential_links (profile_id, purpose, credential_id)
          VALUES (?, ?, ?)
          """,
        arguments: [
          profile.id.uuidString, link.purpose.rawValue, link.credentialID.rawValue.uuidString,
        ])
    }
    for (position, span) in (provenance?.contributingSpans ?? []).enumerated() {
      try db.execute(
        sql: """
          INSERT INTO ssh_profile_provenance_spans
          (profile_id, position, source_id, start_line, end_line) VALUES (?, ?, ?, ?, ?)
          """,
        arguments: [
          profile.id.uuidString,
          position,
          span.sourceID,
          Int64(span.startLine),
          Int64(span.endLine),
        ])
    }
  }

  static func replaceEditable(_ profile: SSHProfile, in db: Database) throws {
    guard let revision = Int64(exactly: profile.profileRevision) else {
      throw SSHProfileValidationError.invalidRevision
    }
    try validateTimestamps(profile)
    try db.execute(
      sql: """
        UPDATE ssh_profiles SET
          profile_revision = ?, display_name = ?, address = ?, username = ?, port = ?,
          authentication_mode = ?, identities_only = ?, add_keys_to_agent = ?,
          permit_local_command = ?, local_command = ?, proxy_command = ?, connect_timeout = ?,
          strict_host_key_checking = ?, user_known_hosts_file = ?, log_level = ?,
          is_favorite = ?, updated_at = ?
        WHERE id = ?
        """,
      arguments: [
        revision,
        profile.displayName,
        profile.address,
        profile.username,
        profile.port.map { Int($0) },
        profile.authenticationMode.rawValue,
        profile.supportedOptions.identitiesOnly?.rawValue,
        profile.supportedOptions.addKeysToAgent?.rawValue,
        profile.supportedOptions.permitLocalCommand?.rawValue,
        profile.supportedOptions.localCommand,
        profile.supportedOptions.proxyCommand,
        profile.supportedOptions.connectTimeout.map { Int64($0) },
        profile.supportedOptions.strictHostKeyChecking?.rawValue,
        profile.supportedOptions.userKnownHostsFile,
        profile.supportedOptions.logLevel?.rawValue,
        profile.isFavorite,
        profile.updatedAt.timeIntervalSince1970,
        profile.id.uuidString,
      ])
    for table in ["ssh_profile_identity_files", "ssh_profile_tags", "ssh_profile_set_env"] {
      try db.execute(
        sql: "DELETE FROM \(table) WHERE profile_id = ?", arguments: [profile.id.uuidString])
    }
    try insertEditableChildren(profile, in: db)
  }

  private static func insertEditableChildren(_ profile: SSHProfile, in db: Database) throws {
    try insertValues(
      profile.identityFileReferences.map(\.path),
      table: "ssh_profile_identity_files",
      column: "path",
      profileID: profile.id,
      in: db)
    try insertValues(
      profile.tags,
      table: "ssh_profile_tags",
      column: "tag",
      profileID: profile.id,
      in: db)
    for (position, assignment) in profile.supportedOptions.setEnv.enumerated() {
      try db.execute(
        sql:
          "INSERT INTO ssh_profile_set_env (profile_id, position, name, value) VALUES (?, ?, ?, ?)",
        arguments: [profile.id.uuidString, position, assignment.name, assignment.value])
    }
  }

  private static func insertValues(
    _ values: [String],
    table: String,
    column: String,
    profileID: UUID,
    in db: Database
  ) throws {
    for (position, value) in values.enumerated() {
      try db.execute(
        sql: "INSERT INTO \(table) (profile_id, position, \(column)) VALUES (?, ?, ?)",
        arguments: [profileID.uuidString, position, value])
    }
  }

  static func decodeProvenance(_ stored: SSHProfileStoredRow) throws
    -> SSHProfileSourceProvenance?
  {
    let row = stored.row
    let sourceID: String? = row["source_id"]
    let hostSelector: String? = row["source_host_selector"]
    let declarationStart: Int64? = row["source_declaration_start_line"]
    let declarationEnd: Int64? = row["source_declaration_end_line"]
    let sourceKind: String? = row["source_kind"]
    let importerVersion: Int64? = row["source_importer_version"]
    let spans = stored.children.provenanceSpans
    let absent =
      sourceID == nil && hostSelector == nil && declarationStart == nil
      && declarationEnd == nil && sourceKind == nil && importerVersion == nil
    guard !absent || !spans.isEmpty else { return nil }
    guard let sourceID, let hostSelector, let declarationStart, let declarationEnd,
      let sourceKind, let importerVersion
    else { throw SSHProfileRowValidationError(reasonCode: .invalidSourceProvenance) }
    return try SSHProfileSourceProvenance(
      sourceID: sourceID,
      hostSelector: hostSelector,
      declaration: SSHSourceSpan(
        sourceID: sourceID,
        startLine: try unsigned(declarationStart, error: .invalidSourceSpan),
        endLine: try unsigned(declarationEnd, error: .invalidSourceSpan)),
      contributingSpans: try spans.map {
        try SSHSourceSpan(
          sourceID: $0.sourceID,
          startLine: try unsigned($0.startLine, error: .invalidSourceSpan),
          endLine: try unsigned($0.endLine, error: .invalidSourceSpan))
      },
      sourceKind: try requiredEnum(
        sourceKind,
        as: SSHProfileSourceKind.self,
        error: .invalidSourceProvenance),
      importerVersion: try unsigned(importerVersion, error: .invalidSourceProvenance))
  }

  private static func validateTimestamps(_ profile: SSHProfile) throws {
    guard profile.createdAt.timeIntervalSince1970.isFinite,
      profile.updatedAt.timeIntervalSince1970.isFinite,
      profile.lastSuccessfulConnectionAt?.timeIntervalSince1970.isFinite != false,
      profile.lastLaunchAttemptAt?.timeIntervalSince1970.isFinite != false
    else { throw SSHProfileValidationError.invalidTimestampOrder }
  }

  private static func requiredEnum<T: RawRepresentable>(
    _ value: String,
    as type: T.Type,
    error: SSHProfileValidationError
  ) throws -> T where T.RawValue == String {
    guard let result = T(rawValue: value) else { throw error }
    return result
  }

  private static func optionalEnum<T: RawRepresentable>(
    _ value: String?,
    as type: T.Type,
    error: SSHProfileValidationError
  ) throws -> T? where T.RawValue == String {
    guard let value else { return nil }
    return try requiredEnum(value, as: type, error: error)
  }

  private static func optionalConnectTimeout(_ raw: Int64?) throws -> UInt32? {
    guard let raw else { return nil }
    guard let value = UInt32(exactly: raw), value <= SSHProfileLimits.maxConnectTimeout else {
      throw SSHProfileValidationError.invalidSupportedOption
    }
    return value
  }

  private static func port(_ value: Int64?) throws -> UInt16? {
    guard let value else { return nil }
    guard let port = UInt16(exactly: value), port > 0 else {
      throw SSHProfileValidationError.invalidPort
    }
    return port
  }

  private static func unsigned<T: FixedWidthInteger>(
    _ value: Int64,
    error: SSHProfileValidationError
  ) throws -> T where T: UnsignedInteger {
    guard let result = T(exactly: value) else { throw error }
    return result
  }

  private static func reasonCode(for error: SSHProfileValidationError)
    -> SSHProfileFieldReasonCode
  {
    SSHProfileFieldReasonCode(rawValue: error.rawValue) ?? .valueTooLong
  }

  private static func parentStorageReason(_ row: Row) -> SSHProfileFieldReasonCode? {
    for (column, maxBytes, nullable) in parentTextBounds {
      let storageType: String = row["\(column)__type"]
      if nullable && storageType == "null" { continue }
      let byteCount: Int64? = row["\(column)__bytes"]
      guard storageType == "text", let byteCount, byteCount <= maxBytes else {
        return parentTextReason(column)
      }
    }
    guard hasStorage(row, "profile_revision", allowed: [.int64]) else {
      return .invalidRevision
    }
    guard hasStorage(row, "port", allowed: [.null, .int64]) else { return .invalidPort }
    guard let favorite = integerValue(row, "is_favorite"), favorite == 0 || favorite == 1 else {
      return .invalidSupportedOption
    }
    for column in [
      "source_declaration_start_line", "source_declaration_end_line", "source_importer_version",
    ] where !hasStorage(row, column, allowed: [.null, .int64]) {
      return .invalidSourceProvenance
    }
    for column in ["created_at", "updated_at"]
    where !hasStorage(row, column, allowed: [.int64, .double]) {
      return .invalidTimestampOrder
    }
    if !hasStorage(row, "connect_timeout", allowed: [.null, .int64]) { return .invalidSupportedOption }
    for column in ["last_successful_connection_at", "last_launch_attempt_at"]
    where !hasStorage(row, column, allowed: [.null, .int64, .double]) {
      return .invalidTimestampOrder
    }
    return nil
  }

  private static func parentTextReason(_ column: String) -> SSHProfileFieldReasonCode {
    switch column {
    case "id": .invalidSourceIdentity
    case "authentication_mode": .invalidAuthenticationMode
    case "source_id", "source_host_selector", "source_kind": .invalidSourceProvenance
    case "username": .invalidUsername
    case "local_command": .invalidLocalCommandPolicy
    case "proxy_command", "strict_host_key_checking", "user_known_hosts_file", "log_level": .invalidSupportedOption
    case "identities_only", "add_keys_to_agent", "permit_local_command":
      .invalidSupportedOption
    default: .valueTooLong
    }
  }

  private static func hasStorage(
    _ row: Row,
    _ column: String,
    allowed: [StoredValueKind]
  ) -> Bool {
    allowed.contains(StoredValueKind((row[column] as DatabaseValue).storage))
  }

  private static func stringValue(_ row: Row, _ column: String) -> String? {
    guard case .string(let value) = (row[column] as DatabaseValue).storage else { return nil }
    return value
  }

  private static func integerValue(_ row: Row, _ column: String) -> Int64? {
    guard case .int64(let value) = (row[column] as DatabaseValue).storage else { return nil }
    return value
  }

  private static func loadChildren(for profileID: String, in db: Database) throws
    -> SSHProfileStoredChildren
  {
    var children = SSHProfileStoredChildren()
    let identities = try positionedStrings(
      table: "ssh_profile_identity_files",
      column: "path",
      maxCount: SSHProfileLimits.maxIdentityReferences,
      profileID: profileID,
      in: db)
    children.identityFiles = identities.values
    children.invalidReason = identities.invalidReason
    let tags = try positionedStrings(
      table: "ssh_profile_tags",
      column: "tag",
      maxCount: SSHProfileLimits.maxTags,
      profileID: profileID,
      in: db)
    children.tags = tags.values
    children.invalidReason = children.invalidReason ?? tags.invalidReason
    let credentials = try credentialLinks(profileID: profileID, in: db)
    children.credentialLinks = credentials.values
    children.invalidReason = children.invalidReason ?? credentials.invalidReason
    if try legacyCredentialLinkExists(profileID: profileID, in: db) {
      children.invalidReason = children.invalidReason ?? .invalidCredentialLink
    }
    let environmentRows = try Row.fetchAll(
      db,
      sql: """
        SELECT position,
          \(boundedTextProjection(
            "name", maxBytes: SSHProfileLimits.maxEnvironmentNameUTF8ByteCount)),
          \(boundedTextProjection(
            "value", maxBytes: SSHProfileLimits.maxEnvironmentValueUTF8ByteCount))
        FROM ssh_profile_set_env
        WHERE profile_id = ? ORDER BY position LIMIT ?
        """,
      arguments: [profileID, SSHProfileLimits.maxSetEnvEntries + 1])
    if environmentRows.count > SSHProfileLimits.maxSetEnvEntries {
      children.invalidReason = children.invalidReason ?? .tooManyValues
    }
    for row in environmentRows.prefix(SSHProfileLimits.maxSetEnvEntries) {
      guard let position = integerValue(row, "position"),
        let name = stringValue(row, "name"), let value = stringValue(row, "value")
      else {
        children.invalidReason = children.invalidReason ?? .invalidEnvironmentAssignment
        continue
      }
      children.environment.append(
        SSHProfileStoredEnvironment(position: position, name: name, value: value))
    }
    let provenanceRows = try Row.fetchAll(
      db,
      sql: """
        SELECT position,
          \(boundedTextProjection(
            "source_id", maxBytes: SSHSourceProvenanceLimits.maxSourceIDUTF8ByteCount)),
          start_line, end_line FROM ssh_profile_provenance_spans
        WHERE profile_id = ? ORDER BY position LIMIT ?
        """,
      arguments: [profileID, SSHSourceProvenanceLimits.maxContributingSpans + 1])
    if provenanceRows.count > SSHSourceProvenanceLimits.maxContributingSpans {
      children.invalidReason = children.invalidReason ?? .tooManyContributingSpans
    }
    for row in provenanceRows.prefix(SSHSourceProvenanceLimits.maxContributingSpans) {
      guard let position = integerValue(row, "position"),
        let sourceID = stringValue(row, "source_id"),
        let startLine = integerValue(row, "start_line"),
        let endLine = integerValue(row, "end_line")
      else {
        children.invalidReason = children.invalidReason ?? .invalidSourceProvenance
        continue
      }
      children.provenanceSpans.append(
        SSHProfileStoredSpan(
          position: position, sourceID: sourceID, startLine: startLine, endLine: endLine))
    }
    return children
  }

  private static func positionedStrings(
    table: String,
    column: String,
    maxCount: Int,
    profileID: String,
    in db: Database
  ) throws -> (values: [SSHProfilePositionedString], invalidReason: SSHProfileFieldReasonCode?) {
    let reason: SSHProfileFieldReasonCode =
      switch table {
      case "ssh_profile_identity_files": .invalidIdentityFilePath
      default: .valueTooLong
      }
    var values: [SSHProfilePositionedString] = []
    var invalidReason: SSHProfileFieldReasonCode?
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT position, \(boundedTextProjection(column, maxBytes: childTextBound(table)))
        FROM \(table) WHERE profile_id = ? ORDER BY position LIMIT ?
        """,
      arguments: [profileID, maxCount + 1])
    if rows.count > maxCount { invalidReason = .tooManyValues }
    for row in rows.prefix(maxCount) {
      guard let position = integerValue(row, "position"), let value = stringValue(row, column)
      else {
        invalidReason = reason
        continue
      }
      values.append(SSHProfilePositionedString(position: position, value: value))
    }
    return (values, invalidReason)
  }

  private static func childTextBound(_ table: String) -> Int {
    switch table {
    case "ssh_profile_identity_files": SSHProfileLimits.maxIdentityPathUTF8ByteCount
    case "ssh_profile_tags": SSHProfileLimits.maxTagUTF8ByteCount
    default: 0
    }
  }

  private static func credentialLinks(
    profileID: String,
    in db: Database
  ) throws -> (values: [SSHProfileStoredCredentialLink], invalidReason: SSHProfileFieldReasonCode?)
  {
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT
          \(boundedTextProjection("purpose", maxBytes: 64)),
          \(boundedTextProjection(
            "credential_id", maxBytes: SSHProfileLimits.maxCredentialIDUTF8ByteCount)),
          EXISTS(
            SELECT 1 FROM ssh_credentials c
            WHERE c.id = l.credential_id AND \(validCredentialMetadataSQL(alias: "c"))
          ) AS owns_metadata
        FROM ssh_profile_credential_links l
        WHERE profile_id = ? ORDER BY CASE purpose
          WHEN 'login_password' THEN 0
          WHEN 'private_key_passphrase' THEN 1
          WHEN 'administrator_password' THEN 2
          ELSE 3 END
        LIMIT ?
        """,
      arguments: [profileID, SSHProfileLimits.maxCredentialLinks + 1])
    var invalidReason: SSHProfileFieldReasonCode?
    if rows.count > SSHProfileLimits.maxCredentialLinks { invalidReason = .tooManyValues }
    var values: [SSHProfileStoredCredentialLink] = []
    for row in rows.prefix(SSHProfileLimits.maxCredentialLinks) {
      guard let purpose = stringValue(row, "purpose"),
        let credentialID = stringValue(row, "credential_id"),
        integerValue(row, "owns_metadata") == 1
      else {
        invalidReason = .invalidCredentialLink
        continue
      }
      values.append(
        SSHProfileStoredCredentialLink(
          purpose: purpose, credentialID: credentialID, ownsMetadata: true))
    }
    return (values, invalidReason)
  }

  private static func legacyCredentialLinkExists(profileID: String, in db: Database) throws -> Bool
  {
    try Bool.fetchOne(
      db,
      sql: """
        SELECT EXISTS(
          SELECT 1 FROM ssh_profile_credential_links_legacy_invalid WHERE profile_id = ?
        )
        """,
      arguments: [profileID]) == true
  }

  private static func loadAllCredentialLinks(
    in db: Database,
    children: inout [String: SSHProfileStoredChildren],
    observe: (SSHProfileRecoveryReadObservation) -> Void
  ) throws {
    let cursor = try Row.fetchCursor(
      db,
      sql: """
        SELECT
          \(boundedTextProjection(
            "profile_id", maxBytes: SSHProfileLimits.maxProfileIDUTF8ByteCount)),
          \(boundedTextProjection("purpose", maxBytes: 64)),
          \(boundedTextProjection(
            "credential_id", maxBytes: SSHProfileLimits.maxCredentialIDUTF8ByteCount)),
          EXISTS(
            SELECT 1 FROM ssh_credentials c
            WHERE c.id = l.credential_id AND \(validCredentialMetadataSQL(alias: "c"))
          ) AS owns_metadata
        FROM ssh_profile_credential_links l ORDER BY profile_id, CASE purpose
          WHEN 'login_password' THEN 0
          WHEN 'private_key_passphrase' THEN 1
          WHEN 'administrator_password' THEN 2
          ELSE 3 END
        """)
    var retained: [String: Int] = [:]
    var maximum = 0
    while let row = try cursor.next() {
      guard let profileID = stringValue(row, "profile_id") else { continue }
      let count = retained[profileID, default: 0]
      guard count < SSHProfileLimits.maxCredentialLinks + 1 else {
        children[profileID, default: SSHProfileStoredChildren()].invalidReason = .tooManyValues
        continue
      }
      retained[profileID] = count + 1
      maximum = max(maximum, count + 1)
      guard let purpose = stringValue(row, "purpose"),
        let credentialID = stringValue(row, "credential_id"),
        integerValue(row, "owns_metadata") == 1
      else {
        children[profileID, default: SSHProfileStoredChildren()].invalidReason =
          children[profileID]?.invalidReason ?? .invalidCredentialLink
        continue
      }
      children[profileID, default: SSHProfileStoredChildren()].credentialLinks.append(
        SSHProfileStoredCredentialLink(
          purpose: purpose, credentialID: credentialID, ownsMetadata: true))
    }
    observe(
      .listChildMetadata(
        table: "ssh_profile_credential_links",
        maximumRetainedRowCount: maximum,
        limit: SSHProfileLimits.maxCredentialLinks + 1))
    let legacyCursor = try Row.fetchCursor(
      db,
      sql: """
        SELECT \(boundedTextProjection(
          "profile_id", maxBytes: SSHProfileLimits.maxProfileIDUTF8ByteCount))
        FROM ssh_profile_credential_links_legacy_invalid ORDER BY profile_id, position, rowid
        """)
    var legacyMaximum = 0
    var legacyRetained: [String: Int] = [:]
    while let row = try legacyCursor.next() {
      guard let profileID = stringValue(row, "profile_id") else { continue }
      let count = legacyRetained[profileID, default: 0]
      legacyRetained[profileID] = min(count + 1, SSHProfileLimits.maxCredentialLinks + 1)
      legacyMaximum = max(legacyMaximum, min(count + 1, SSHProfileLimits.maxCredentialLinks + 1))
      children[profileID, default: SSHProfileStoredChildren()].invalidReason =
        children[profileID]?.invalidReason ?? .invalidCredentialLink
    }
    observe(
      .listChildMetadata(
        table: "ssh_profile_credential_links_legacy_invalid",
        maximumRetainedRowCount: legacyMaximum,
        limit: SSHProfileLimits.maxCredentialLinks + 1))
  }

  private static func loadAllChildren(
    in db: Database,
    observe: @escaping (SSHProfileRecoveryReadObservation) -> Void
  ) throws
    -> [String: SSHProfileStoredChildren]
  {
    var children: [String: SSHProfileStoredChildren] = [:]
    let identityColumns =
      "position, "
      + boundedTextProjection(
        "path", maxBytes: SSHProfileLimits.maxIdentityPathUTF8ByteCount)
    let tagColumns =
      "position, "
      + boundedTextProjection(
        "tag", maxBytes: SSHProfileLimits.maxTagUTF8ByteCount)
    let environmentColumns =
      "position, "
      + boundedTextProjection(
        "name", maxBytes: SSHProfileLimits.maxEnvironmentNameUTF8ByteCount)
      + ", "
      + boundedTextProjection(
        "value", maxBytes: SSHProfileLimits.maxEnvironmentValueUTF8ByteCount)
    let provenanceColumns =
      "position, "
      + boundedTextProjection(
        "source_id", maxBytes: SSHSourceProvenanceLimits.maxSourceIDUTF8ByteCount)
      + ", start_line, end_line"
    try loadBoundedChildren(
      table: "ssh_profile_identity_files",
      columns: identityColumns,
      limit: SSHProfileLimits.maxIdentityReferences + 1,
      malformedReason: .invalidIdentityFilePath,
      overflowReason: .tooManyValues,
      in: db,
      children: &children,
      observe: observe
    ) { row, values in
      guard let position = integerValue(row, "position"), let value = stringValue(row, "path")
      else { return false }
      values.identityFiles.append(SSHProfilePositionedString(position: position, value: value))
      return true
    }
    try loadBoundedChildren(
      table: "ssh_profile_tags",
      columns: tagColumns,
      limit: SSHProfileLimits.maxTags + 1,
      malformedReason: .valueTooLong,
      overflowReason: .tooManyValues,
      in: db,
      children: &children,
      observe: observe
    ) { row, values in
      guard let position = integerValue(row, "position"), let value = stringValue(row, "tag")
      else { return false }
      values.tags.append(SSHProfilePositionedString(position: position, value: value))
      return true
    }
    try loadAllCredentialLinks(in: db, children: &children, observe: observe)
    try loadBoundedChildren(
      table: "ssh_profile_set_env",
      columns: environmentColumns,
      limit: SSHProfileLimits.maxSetEnvEntries + 1,
      malformedReason: .invalidEnvironmentAssignment,
      overflowReason: .tooManyValues,
      in: db,
      children: &children,
      observe: observe
    ) { row, values in
      guard let position = integerValue(row, "position"),
        let name = stringValue(row, "name"), let value = stringValue(row, "value")
      else { return false }
      values.environment.append(
        SSHProfileStoredEnvironment(position: position, name: name, value: value))
      return true
    }
    try loadBoundedChildren(
      table: "ssh_profile_provenance_spans",
      columns: provenanceColumns,
      limit: SSHSourceProvenanceLimits.maxContributingSpans + 1,
      malformedReason: .invalidSourceProvenance,
      overflowReason: .tooManyContributingSpans,
      in: db,
      children: &children,
      observe: observe
    ) { row, values in
      guard let position = integerValue(row, "position"),
        let sourceID = stringValue(row, "source_id"),
        let startLine = integerValue(row, "start_line"),
        let endLine = integerValue(row, "end_line")
      else { return false }
      values.provenanceSpans.append(
        SSHProfileStoredSpan(
          position: position, sourceID: sourceID, startLine: startLine, endLine: endLine))
      return true
    }
    return children
  }

  private static func loadBoundedChildren(
    table: String,
    columns: String,
    limit: Int,
    malformedReason: SSHProfileFieldReasonCode,
    overflowReason: SSHProfileFieldReasonCode,
    in db: Database,
    children: inout [String: SSHProfileStoredChildren],
    observe: (SSHProfileRecoveryReadObservation) -> Void,
    materialize: (Row, inout SSHProfileStoredChildren) -> Bool
  ) throws {
    let cursor = try Row.fetchCursor(
      db,
      sql: """
        SELECT \(boundedTextProjection(
          "profile_id", maxBytes: SSHProfileLimits.maxProfileIDUTF8ByteCount)), \(columns)
        FROM \(table) ORDER BY profile_id, position
        """
    )
    var retainedByProfile: [String: Int] = [:]
    var maximumRetainedRowCount = 0
    while let row = try cursor.next() {
      guard let profileID = stringValue(row, "profile_id") else { continue }
      let retained = retainedByProfile[profileID, default: 0]
      guard retained < limit else {
        children[profileID, default: SSHProfileStoredChildren()].invalidReason =
          children[profileID]?.invalidReason ?? overflowReason
        continue
      }
      retainedByProfile[profileID] = retained + 1
      maximumRetainedRowCount = max(maximumRetainedRowCount, retained + 1)
      if !materialize(row, &children[profileID, default: SSHProfileStoredChildren()]) {
        children[profileID, default: SSHProfileStoredChildren()].invalidReason =
          children[profileID]?.invalidReason ?? malformedReason
      }
    }
    observe(
      .listChildMetadata(
        table: table,
        maximumRetainedRowCount: maximumRetainedRowCount,
        limit: limit
      ))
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
}

private enum StoredValueKind: Equatable {
  case null
  case int64
  case double
  case string
  case blob

  init(_ storage: DatabaseValue.Storage) {
    switch storage {
    case .null: self = .null
    case .int64: self = .int64
    case .double: self = .double
    case .string: self = .string
    case .blob: self = .blob
    }
  }
}

struct SSHProfileRowValidationError: Error {
  let reasonCode: SSHProfileFieldReasonCode
}
