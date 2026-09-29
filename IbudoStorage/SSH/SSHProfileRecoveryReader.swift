import Foundation
import GRDB
import IbudoCore

enum SSHProfileRecoveryCandidate {
  case valid
  case recoverable(SSHProfileRecoveryEditorValues, SSHProfilePreservedValues)
  case unavailableInvalid
}

enum SSHProfileRecoveryReader {
  static func candidate(
    id: UUID,
    in db: Database,
    observe: @escaping (SSHProfileRecoveryReadObservation) -> Void
  ) throws -> SSHProfileRecoveryCandidate? {
    guard
      try Bool.fetchOne(
        db,
        sql: "SELECT EXISTS(SELECT 1 FROM ssh_profiles WHERE id = ?)",
        arguments: [id.uuidString]) == true
    else { return nil }
    do {
      var reader = Reader(id: id, database: db, observe: observe)
      return try reader.read()
    } catch is UnsafeStoredValue {
      return .unavailableInvalid
    } catch is SSHProfileValidationError {
      return .unavailableInvalid
    }
  }

  private struct Reader {
    let id: UUID
    let database: Database
    let observe: (SSHProfileRecoveryReadObservation) -> Void
    var markers: [SSHProfileRecoveryFieldMarker] = []

    mutating func read() throws -> SSHProfileRecoveryCandidate {
      let revisionValue = try integer("profile_revision")
      guard let revisionValue, revisionValue > 0, let revision = UInt64(exactly: revisionValue)
      else { throw UnsafeStoredValue() }

      let createdAt = try timestamp("created_at", required: true)
      let updatedAt = try timestamp("updated_at", required: true)
      guard let createdAt, let updatedAt, updatedAt >= createdAt else {
        throw UnsafeStoredValue()
      }
      let lastSuccessfulConnectionAt = try timestamp(
        "last_successful_connection_at", required: false)
      let lastLaunchAttemptAt = try timestamp("last_launch_attempt_at", required: false)

      let credentialLinks = try credentials()
      let provenance = try provenance()

      let displayName = try editorText(
        "display_name", maxBytes: SSHProfileLimits.maxDisplayNameUTF8ByteCount,
        field: .displayName, invalidReason: .emptyDisplayName, required: true)
      let address = try editorText(
        "address", maxBytes: SSHProfileLimits.maxAddressUTF8ByteCount,
        field: .address, invalidReason: .emptyAddress, required: true)
      let username = try editorText(
        "username", maxBytes: SSHProfileLimits.maxUsernameUTF8ByteCount,
        field: .username, invalidReason: .invalidUsername, required: false)
      let port = try editorPort()
      let identityPaths = try editorStrings(
        table: "ssh_profile_identity_files", column: "path",
        maxCount: SSHProfileLimits.maxIdentityReferences,
        maxBytes: SSHProfileLimits.maxIdentityPathUTF8ByteCount,
        field: .identityFilePaths, invalidReason: .invalidIdentityFilePath)
      let tags = try editorStrings(
        table: "ssh_profile_tags", column: "tag",
        maxCount: SSHProfileLimits.maxTags,
        maxBytes: SSHProfileLimits.maxTagUTF8ByteCount,
        field: .tags, invalidReason: .valueTooLong)
      let favorite = try editorBoolean("is_favorite", field: .isFavorite)
      let identitiesOnly = try editorEnum(
        "identities_only", as: SSHYesNo.self, field: .identitiesOnly)
      let addKeysToAgent = try editorEnum(
        "add_keys_to_agent", as: SSHAddKeysToAgentValue.self, field: .addKeysToAgent)
      let environment = try editorEnvironment()
      let permitLocalCommand = try editorEnum(
        "permit_local_command", as: SSHYesNo.self, field: .permitLocalCommand)
      let localCommand = try editorText(
        "local_command", maxBytes: SSHProfileLimits.maxLocalCommandUTF8ByteCount,
        field: .localCommand, invalidReason: .invalidLocalCommandPolicy, required: false)
      let proxyCommand = try editorText("proxy_command", maxBytes: SSHProfileLimits.maxProxyCommandUTF8ByteCount, field: .proxyCommand, invalidReason: .invalidSupportedOption, required: false)
      let connectTimeout = try editorConnectTimeout()
      let strictHostKeyChecking = try editorEnum("strict_host_key_checking", as: SSHStrictHostKeyChecking.self, field: .strictHostKeyChecking)
      let userKnownHostsFile = try editorText("user_known_hosts_file", maxBytes: SSHProfileLimits.maxKnownHostsPathUTF8ByteCount, field: .userKnownHostsFile, invalidReason: .invalidSupportedOption, required: false)
      let logLevel = try editorEnum("log_level", as: SSHLogLevel.self, field: .logLevel)
      let authenticationMode = try editorAuthenticationMode()

      let preserved = SSHProfilePreservedValues(
        revision: revision,
        credentialLinks: credentialLinks,
        provenance: provenance,
        createdAt: createdAt,
        updatedAt: updatedAt,
        lastSuccessfulConnectionAt: lastSuccessfulConnectionAt,
        lastLaunchAttemptAt: lastLaunchAttemptAt)
      let raw = SSHProfileRecoveryRawEditor(
        displayName: displayName,
        address: address,
        username: username,
        port: port,
        identityFilePaths: identityPaths,
        tags: tags,
        isFavorite: favorite,
        identitiesOnly: identitiesOnly,
        addKeysToAgent: addKeysToAgent,
        setEnv: environment,
        permitLocalCommand: permitLocalCommand,
        localCommand: localCommand,
        proxyCommand: proxyCommand, connectTimeout: connectTimeout, strictHostKeyChecking: strictHostKeyChecking,
        userKnownHostsFile: userKnownHostsFile, logLevel: logLevel,
        markers: markers)

      if markers.isEmpty,
        let displayName,
        let address,
        let favorite,
        let authenticationMode,
        let identityPaths,
        let tags,
        let environment,
        let current = try? currentProfile(
          displayName: displayName,
          address: address,
          username: username,
          port: port,
          authenticationMode: authenticationMode,
          identityPaths: identityPaths,
          tags: tags,
          favorite: favorite,
          identitiesOnly: identitiesOnly,
          addKeysToAgent: addKeysToAgent,
          environment: environment,
          permitLocalCommand: permitLocalCommand,
          localCommand: localCommand,
          proxyCommand: proxyCommand, connectTimeout: connectTimeout, strictHostKeyChecking: strictHostKeyChecking,
          userKnownHostsFile: userKnownHostsFile, logLevel: logLevel,
          preserved: preserved)
      {
        _ = current
        return .valid
      }
      return .recoverable(try SSHProfileRecoveryCodec.values(from: raw), preserved)
    }

    private func currentProfile(
      displayName: String,
      address: String,
      username: String?,
      port: UInt16?,
      authenticationMode: SSHAuthenticationMode,
      identityPaths: [String],
      tags: [String],
      favorite: Bool,
      identitiesOnly: SSHYesNo?,
      addKeysToAgent: SSHAddKeysToAgentValue?,
      environment: [SSHProfileRecoveryEnvironmentValue],
      permitLocalCommand: SSHYesNo?,
      localCommand: String?,
      proxyCommand: String?, connectTimeout: UInt32?, strictHostKeyChecking: SSHStrictHostKeyChecking?,
      userKnownHostsFile: String?, logLevel: SSHLogLevel?,
      preserved: SSHProfilePreservedValues
    ) throws -> SSHProfile {
      try SSHProfile(
        id: id,
        profileRevision: preserved.revision,
        displayName: displayName,
        address: address,
        username: username,
        port: port,
        authenticationMode: authenticationMode,
        identityFileReferences: identityPaths.map(SSHIdentityFileReference.init(path:)),
        supportedOptions: SSHProfileOptions(
          identitiesOnly: identitiesOnly,
          addKeysToAgent: addKeysToAgent,
          setEnv: try environment.map {
            try SSHEnvironmentAssignment(name: $0.name, value: $0.value)
          },
          permitLocalCommand: permitLocalCommand,
          localCommand: localCommand,
          proxyCommand: proxyCommand, connectTimeout: connectTimeout, strictHostKeyChecking: strictHostKeyChecking,
          userKnownHostsFile: userKnownHostsFile, logLevel: logLevel),
        credentialLinks: preserved.credentialLinks,
        tags: tags,
        isFavorite: favorite,
        sourceProvenance: preserved.provenance,
        createdAt: preserved.createdAt,
        updatedAt: preserved.updatedAt,
        lastSuccessfulConnectionAt: preserved.lastSuccessfulConnectionAt,
        lastLaunchAttemptAt: preserved.lastLaunchAttemptAt)
    }

    mutating func editorText(
      _ column: String,
      maxBytes: Int,
      field: SSHProfileEditableField,
      invalidReason: SSHProfileFieldReasonCode,
      required: Bool
    ) throws -> String? {
      let metadata = try scalarMetadata(column)
      if metadata.storageClass == "null" {
        if required { try markUnavailable(field, reason: invalidReason) }
        return nil
      }
      guard metadata.storageClass == "text" else {
        try markUnavailable(field, reason: invalidReason)
        return nil
      }
      guard let byteCount = metadata.byteCount, byteCount <= maxBytes else {
        try markUnavailable(field, reason: .valueTooLong)
        return nil
      }
      guard try !containsNul(column) else {
        try markUnavailable(field, reason: invalidReason)
        return nil
      }
      guard
        let bytes = try Data.fetchOne(
          database,
          sql: "SELECT CAST(\(column) AS BLOB) FROM ssh_profiles WHERE id = ?",
          arguments: [id.uuidString]),
        let value = String(data: bytes, encoding: .utf8)
      else {
        try markUnavailable(field, reason: invalidReason)
        return nil
      }
      observe(.recoveryScalar(column: column, byteCount: Int(byteCount)))
      return value
    }

    mutating func editorAuthenticationMode() throws -> SSHAuthenticationMode? {
      let column = "authentication_mode"
      let metadata = try scalarMetadata(column)
      guard metadata.storageClass == "text", let byteCount = metadata.byteCount,
        byteCount <= SSHProfileLimits.maxAuthenticationModeRawUTF8ByteCount,
        try !containsNul(column)
      else {
        try markAuthenticationModeInvalid()
        return nil
      }
      let raw = try fetchText(column, byteCount: byteCount)
      guard let value = SSHAuthenticationMode(rawValue: raw) else {
        try markAuthenticationModeInvalid()
        return nil
      }
      return value
    }

    mutating func editorConnectTimeout() throws -> UInt32? {
      let metadata = try scalarMetadata("connect_timeout")
      guard metadata.storageClass != "null" else { return nil }
      guard metadata.storageClass == "integer",
        let raw = try Int64.fetchOne(database, sql: "SELECT connect_timeout FROM ssh_profiles WHERE id = ?", arguments: [id.uuidString]),
        let value = UInt32(exactly: raw), value <= SSHProfileLimits.maxConnectTimeout
      else {
        try markUnavailable(.connectTimeout, reason: .invalidSupportedOption)
        return nil
      }
      observe(.recoveryScalar(column: "connect_timeout", byteCount: Int(metadata.byteCount ?? 0)))
      return value
    }

    mutating func editorPort() throws -> UInt16? {
      let metadata = try scalarMetadata("port")
      guard metadata.storageClass != "null" else { return nil }
      guard metadata.storageClass == "integer",
        let value = try Int64.fetchOne(
          database,
          sql: "SELECT port FROM ssh_profiles WHERE id = ?",
          arguments: [id.uuidString]),
        let port = UInt16(exactly: value), port > 0
      else {
        try markUnavailable(.port, reason: .invalidPort)
        return nil
      }
      observe(.recoveryScalar(column: "port", byteCount: Int(metadata.byteCount ?? 0)))
      return port
    }

    mutating func editorBoolean(
      _ column: String,
      field: SSHProfileEditableField
    ) throws -> Bool? {
      let metadata = try scalarMetadata(column)
      guard metadata.storageClass == "integer",
        let value = try Int64.fetchOne(
          database,
          sql: "SELECT \(column) FROM ssh_profiles WHERE id = ?",
          arguments: [id.uuidString]),
        value == 0 || value == 1
      else {
        try markUnavailable(field, reason: .invalidSupportedOption)
        return nil
      }
      observe(.recoveryScalar(column: column, byteCount: Int(metadata.byteCount ?? 0)))
      return value == 1
    }

    mutating func editorEnum<T: RawRepresentable>(
      _ column: String,
      as type: T.Type,
      field: SSHProfileEditableField
    ) throws -> T? where T.RawValue == String {
      let metadata = try scalarMetadata(column)
      guard metadata.storageClass != "null" else { return nil }
      let maxRawByteCount =
        switch field {
        case .addKeysToAgent: SSHProfileLimits.maxAddKeysToAgentRawUTF8ByteCount
        default: SSHProfileLimits.maxYesNoOptionRawUTF8ByteCount
        }
      guard metadata.storageClass == "text",
        let byteCount = metadata.byteCount,
        byteCount <= maxRawByteCount
      else {
        try markUnavailable(field, reason: .invalidSupportedOption)
        return nil
      }
      let raw = try fetchText(column, byteCount: byteCount)
      guard let value = T(rawValue: raw) else {
        try markUnavailable(field, reason: .invalidSupportedOption)
        return nil
      }
      return value
    }

    mutating func editorStrings(
      table: String,
      column: String,
      maxCount: Int,
      maxBytes: Int,
      field: SSHProfileEditableField,
      invalidReason: SSHProfileFieldReasonCode
    ) throws -> [String]? {
      let rows = try Row.fetchAll(
        database,
        sql: """
          SELECT rowid, typeof(position) AS position_type,
                 typeof(\(column)) AS value_type,
                 length(CAST(\(column) AS BLOB)) AS byte_count,
                 instr(\(column), char(0)) AS has_nul
          FROM \(table) WHERE profile_id = ? ORDER BY position, rowid
          LIMIT ?
          """,
        arguments: [id.uuidString, maxCount + 1])
      observe(.recoveryChildMetadata(table: table, rowCount: rows.count, limit: maxCount + 1))
      guard rows.count <= maxCount else {
        try markUnavailable(field, reason: .tooManyValues)
        return nil
      }
      guard rows.allSatisfy({ ($0["position_type"] as String) == "integer" }) else {
        throw UnsafeStoredValue()
      }
      guard
        rows.allSatisfy({
          ($0["value_type"] as String) == "text"
            && ($0["byte_count"] as Int64?) != nil
            && ($0["byte_count"] as Int64?) ?? Int64.max <= maxBytes
            && ($0["has_nul"] as Int64?) == 0
        })
      else {
        try markUnavailable(field, reason: invalidReason)
        return nil
      }
      return try rows.map { row in
        let rowID = row["rowid"] as Int64
        let byteCount = row["byte_count"] as Int64
        let value =
          try String.fetchOne(
            database,
            sql: "SELECT \(column) FROM \(table) WHERE rowid = ?",
            arguments: [rowID]) ?? ""
        observe(.recoveryChild(table: table, byteCount: Int(byteCount)))
        return value
      }
    }

    mutating func editorEnvironment() throws -> [SSHProfileRecoveryEnvironmentValue]? {
      let table = "ssh_profile_set_env"
      let rows = try Row.fetchAll(
        database,
        sql: """
          SELECT rowid, typeof(position) AS position_type,
                 typeof(name) AS name_type,
                 length(CAST(name AS BLOB)) AS name_bytes,
                 typeof(value) AS value_type,
                 length(CAST(value AS BLOB)) AS value_bytes,
                 instr(name, char(0)) AS name_nul, instr(value, char(0)) AS value_nul
          FROM \(table) WHERE profile_id = ? ORDER BY position, rowid LIMIT ?
          """,
        arguments: [id.uuidString, SSHProfileLimits.maxSetEnvEntries + 1])
      let limit = SSHProfileLimits.maxSetEnvEntries + 1
      observe(.recoveryChildMetadata(table: table, rowCount: rows.count, limit: limit))
      guard rows.count <= SSHProfileLimits.maxSetEnvEntries else {
        try markUnavailable(.setEnv, reason: .tooManyValues)
        return nil
      }
      guard rows.allSatisfy({ ($0["position_type"] as String) == "integer" })
      else { throw UnsafeStoredValue() }
      guard
        rows.allSatisfy({ row in
          (row["name_type"] as String) == "text" && (row["value_type"] as String) == "text"
            && (row["name_bytes"] as Int64?) ?? Int64.max
              <= SSHProfileLimits.maxEnvironmentNameUTF8ByteCount
            && (row["value_bytes"] as Int64?) ?? Int64.max
              <= SSHProfileLimits.maxEnvironmentValueUTF8ByteCount
            && (row["name_nul"] as Int64?) == 0 && (row["value_nul"] as Int64?) == 0
        })
      else {
        try markUnavailable(.setEnv, reason: .invalidEnvironmentAssignment)
        return nil
      }
      return try rows.map { row in
        let rowID = row["rowid"] as Int64
        guard
          let valueRow = try Row.fetchOne(
            database,
            sql: "SELECT name, value FROM \(table) WHERE rowid = ?",
            arguments: [rowID])
        else { throw UnsafeStoredValue() }
        let name = valueRow["name"] as String
        let value = valueRow["value"] as String
        observe(
          .recoveryChild(
            table: table,
            byteCount: Int(row["name_bytes"] as Int64) + Int(row["value_bytes"] as Int64)))
        return try SSHProfileRecoveryEnvironmentValue(name: name, value: value)
      }
    }

    func credentials() throws -> [SSHProfileCredentialLink] {
      let table = "ssh_profile_credential_links"
      let legacyTable = "ssh_profile_credential_links_legacy_invalid"
      let legacyRows = try Row.fetchAll(
        database,
        sql: """
          SELECT typeof(position) AS position_type,
                 typeof(credential_id) AS credential_type,
                 length(CAST(credential_id AS BLOB)) AS credential_bytes
          FROM \(legacyTable) WHERE profile_id = ? ORDER BY position, rowid LIMIT ?
          """,
        arguments: [id.uuidString, SSHProfileLimits.maxCredentialLinks + 1])
      observe(
        .recoveryChildMetadata(
          table: legacyTable,
          rowCount: legacyRows.count,
          limit: SSHProfileLimits.maxCredentialLinks + 1))
      guard legacyRows.isEmpty else { throw UnsafeStoredValue() }
      let rows = try Row.fetchAll(
        database,
        sql: """
            SELECT rowid, typeof(purpose) AS purpose_type,
                   length(CAST(purpose AS BLOB)) AS purpose_byte_count,
                   typeof(credential_id) AS value_type,
                   length(CAST(credential_id AS BLOB)) AS byte_count,
                   EXISTS(
                     SELECT 1 FROM ssh_credentials c
                     WHERE c.id = l.credential_id AND \(validCredentialMetadataSQL(alias: "c"))
                   )
                     AS owns_metadata
            FROM \(table) l WHERE profile_id = ? ORDER BY CASE purpose
              WHEN 'login_password' THEN 0
              WHEN 'private_key_passphrase' THEN 1
              WHEN 'administrator_password' THEN 2
              ELSE 3 END, rowid LIMIT ?
          """,
        arguments: [id.uuidString, SSHProfileLimits.maxCredentialLinks + 1])
      let limit = SSHProfileLimits.maxCredentialLinks + 1
      observe(.recoveryChildMetadata(table: table, rowCount: rows.count, limit: limit))
      guard rows.count <= SSHProfileLimits.maxCredentialLinks,
        rows.allSatisfy({
          ($0["purpose_type"] as String) == "text"
            && (($0["purpose_byte_count"] as Int64?) ?? Int64.max) <= 64
            && ($0["value_type"] as String) == "text"
            && (($0["byte_count"] as Int64?) ?? Int64.max)
              <= SSHProfileLimits.maxCredentialIDUTF8ByteCount
            && ($0["owns_metadata"] as Int64) == 1
        })
      else { throw UnsafeStoredValue() }
      let links = try rows.map { row in
        guard
          let value = try Row.fetchOne(
            database,
            sql: "SELECT purpose, credential_id FROM \(table) WHERE rowid = ?",
            arguments: [row["rowid"] as Int64]),
          let purpose = SSHCredentialPurpose(rawValue: value["purpose"]),
          let id = UUID(uuidString: value["credential_id"])
        else { throw UnsafeStoredValue() }
        observe(
          .recoveryChild(
            table: table,
            byteCount: Int(row["purpose_byte_count"] as Int64)
              + Int(row["byte_count"] as Int64)))
        return SSHProfileCredentialLink(purpose: purpose, credentialID: SSHCredentialID(id))
      }
      guard SSHProfileCredentialLink.hasValidSharing(links) else { throw UnsafeStoredValue() }
      return links
    }

    func provenance() throws -> SSHProfileSourceProvenance? {
      let sourceID = try safeText(
        "source_id", maxBytes: SSHSourceProvenanceLimits.maxSourceIDUTF8ByteCount,
        required: false)
      let selector = try safeText(
        "source_host_selector",
        maxBytes: SSHSourceProvenanceLimits.maxHostSelectorUTF8ByteCount,
        required: false)
      let start = try integer("source_declaration_start_line")
      let end = try integer("source_declaration_end_line")
      let kindRaw = try safeText(
        "source_kind", maxBytes: SSHSourceProvenanceLimits.maxSourceKindRawUTF8ByteCount,
        required: false)
      let importer = try integer("source_importer_version")
      let spans = try provenanceSpans()
      let absent =
        sourceID == nil && selector == nil && start == nil && end == nil
        && kindRaw == nil && importer == nil && spans.isEmpty
      guard !absent else { return nil }
      guard let sourceID, let selector, let start, let end, let kindRaw, let importer,
        let startLine = UInt(exactly: start), let endLine = UInt(exactly: end),
        let importerVersion = UInt(exactly: importer),
        let kind = SSHProfileSourceKind(rawValue: kindRaw)
      else { throw UnsafeStoredValue() }
      return try SSHProfileSourceProvenance(
        sourceID: sourceID,
        hostSelector: selector,
        declaration: SSHSourceSpan(
          sourceID: sourceID, startLine: startLine, endLine: endLine),
        contributingSpans: spans,
        sourceKind: kind,
        importerVersion: importerVersion)
    }

    func provenanceSpans() throws -> [SSHSourceSpan] {
      let table = "ssh_profile_provenance_spans"
      let rows = try Row.fetchAll(
        database,
        sql: """
            SELECT rowid, typeof(position) AS position_type,
                   typeof(source_id) AS source_type,
                   length(CAST(source_id AS BLOB)) AS source_bytes,
                   typeof(start_line) AS start_type, typeof(end_line) AS end_type
            FROM \(table) WHERE profile_id = ? ORDER BY position, rowid LIMIT ?
          """,
        arguments: [id.uuidString, SSHSourceProvenanceLimits.maxContributingSpans + 1])
      let limit = SSHSourceProvenanceLimits.maxContributingSpans + 1
      observe(.recoveryChildMetadata(table: table, rowCount: rows.count, limit: limit))
      guard rows.count <= SSHSourceProvenanceLimits.maxContributingSpans,
        rows.allSatisfy({ row in
          (row["position_type"] as String) == "integer"
            && (row["source_type"] as String) == "text"
            && ((row["source_bytes"] as Int64?) ?? Int64.max)
              <= SSHSourceProvenanceLimits.maxSourceIDUTF8ByteCount
            && (row["start_type"] as String) == "integer"
            && (row["end_type"] as String) == "integer"
        })
      else { throw UnsafeStoredValue() }
      return try rows.map { row in
        guard
          let value = try Row.fetchOne(
            database,
            sql: "SELECT source_id, start_line, end_line FROM \(table) WHERE rowid = ?",
            arguments: [row["rowid"] as Int64])
        else { throw UnsafeStoredValue() }
        guard let start = UInt(exactly: value["start_line"] as Int64),
          let end = UInt(exactly: value["end_line"] as Int64)
        else { throw UnsafeStoredValue() }
        observe(.recoveryChild(table: table, byteCount: Int(row["source_bytes"] as Int64)))
        return try SSHSourceSpan(sourceID: value["source_id"], startLine: start, endLine: end)
      }
    }

    func safeText(_ column: String, maxBytes: Int, required: Bool) throws -> String? {
      let metadata = try scalarMetadata(column)
      if metadata.storageClass == "null" {
        guard !required else { throw UnsafeStoredValue() }
        return nil
      }
      guard metadata.storageClass == "text", let byteCount = metadata.byteCount,
        byteCount <= maxBytes
      else { throw UnsafeStoredValue() }
      return try fetchText(column, byteCount: byteCount)
    }

    func integer(_ column: String) throws -> Int64? {
      let metadata = try scalarMetadata(column)
      guard metadata.storageClass != "null" else { return nil }
      guard metadata.storageClass == "integer" else { throw UnsafeStoredValue() }
      return try Int64.fetchOne(
        database,
        sql: "SELECT \(column) FROM ssh_profiles WHERE id = ?",
        arguments: [id.uuidString])
    }

    func timestamp(_ column: String, required: Bool) throws -> Date? {
      let metadata = try scalarMetadata(column)
      if metadata.storageClass == "null" {
        guard !required else { throw UnsafeStoredValue() }
        return nil
      }
      guard metadata.storageClass == "integer" || metadata.storageClass == "real",
        let value = try Double.fetchOne(
          database,
          sql: "SELECT \(column) FROM ssh_profiles WHERE id = ?",
          arguments: [id.uuidString]),
        value.isFinite
      else { throw UnsafeStoredValue() }
      return Date(timeIntervalSince1970: value)
    }

    func scalarMetadata(_ column: String) throws -> ScalarMetadata {
      guard
        let row = try Row.fetchOne(
          database,
          sql: """
            SELECT typeof(\(column)) AS storage_class,
                   length(CAST(\(column) AS BLOB)) AS byte_count
            FROM ssh_profiles WHERE id = ?
            """,
          arguments: [id.uuidString])
      else { throw UnsafeStoredValue() }
      return ScalarMetadata(
        storageClass: row["storage_class"], byteCount: row["byte_count"])
    }

    private func validCredentialMetadataSQL(alias: String) -> String {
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

    func fetchText(_ column: String, byteCount: Int64) throws -> String {
      guard
        let value = try String.fetchOne(
          database,
          sql: "SELECT \(column) FROM ssh_profiles WHERE id = ?",
          arguments: [id.uuidString])
      else { throw UnsafeStoredValue() }
      observe(.recoveryScalar(column: column, byteCount: Int(byteCount)))
      return value
    }

    func containsNul(_ column: String) throws -> Bool {
      try Int.fetchOne(
        database,
        sql: "SELECT instr(\(column), char(0)) FROM ssh_profiles WHERE id = ?",
        arguments: [id.uuidString]) != 0
    }

    mutating func markUnavailable(
      _ field: SSHProfileEditableField,
      reason: SSHProfileFieldReasonCode
    ) throws {
      guard !markers.contains(where: { $0.field == field }) else { return }
      markers.append(
        try SSHProfileRecoveryCodec.marker(field, disposition: .unavailable, reason: reason))
    }

    mutating func markAuthenticationModeInvalid() throws {
      let field = SSHProfileEditableField.identityFilePaths
      if let index = markers.firstIndex(where: { $0.field == field }) {
        let marker = markers[index]
        guard !marker.reasonCodes.contains(.invalidAuthenticationMode) else { return }
        markers[index] = try SSHProfileRecoveryFieldMarker(
          field: field,
          disposition: marker.disposition,
          reasonCodes: marker.reasonCodes + [.invalidAuthenticationMode])
        return
      }
      markers.append(
        try SSHProfileRecoveryCodec.marker(
          field,
          disposition: .invalidValueAvailable,
          reason: .invalidAuthenticationMode))
    }
  }

  private struct ScalarMetadata {
    let storageClass: String
    let byteCount: Int64?
  }

  private struct UnsafeStoredValue: Error {}
}
