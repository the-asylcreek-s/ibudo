import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("SSHProfileStore recovery")
struct SSHProfileRecoveryStoreSwiftPMTests {
  @Test
  func recoveryRetainsCoderOptionsAndFingerprintChangesWithProxyCommand() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = SSHProfileStore(database: database)
    let profile = try SSHProfile(
      displayName: "Coder", address: "workspace.coder",
      supportedOptions: SSHProfileOptions(
        proxyCommand: "coder ssh --stdio %h", connectTimeout: 0,
        strictHostKeyChecking: .no, userKnownHostsFile: "/dev/null", logLevel: .error),
      createdAt: .distantPast, updatedAt: .distantPast)
    try store.insert(profile: profile)
    try database.queue.write { db in
      try db.execute(sql: "UPDATE ssh_profiles SET address = '' WHERE id = ?", arguments: [profile.id.uuidString])
    }
    guard case .available(let first) = try store.recoveryIntent(id: profile.id) else {
      Issue.record("Invalid profile was not recoverable")
      return
    }
    #expect(first.values.proxyCommand == "coder ssh --stdio %h")
    #expect(first.values.connectTimeout == 0)
    #expect(first.values.strictHostKeyChecking == .no)
    #expect(first.values.userKnownHostsFile == "/dev/null")
    #expect(first.values.logLevel == .error)
    try database.queue.write { db in
      try db.execute(sql: "UPDATE ssh_profiles SET proxy_command = 'coder ssh --stdio --disable-autostart=true %h' WHERE id = ?", arguments: [profile.id.uuidString])
    }
    guard case .available(let second) = try store.recoveryIntent(id: profile.id) else {
      Issue.record("Changed profile was not recoverable")
      return
    }
    #expect(first.token != second.token)
    #expect(second.values.proxyCommand == "coder ssh --stdio --disable-autostart=true %h")
  }

  @Test
  func recoveryBoundsAreEnforcedBeforeOversizedValuesOrCollectionsAreFetched() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profileID = UUID()
    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO ssh_profiles
          (id, profile_revision, display_name, address, authentication_mode, is_favorite,
           created_at, updated_at)
          VALUES (?, 1, CAST(zeroblob(1048576) AS TEXT), 'bounded.example',
                  'agent_or_default', 0, 1, 1)
          """,
        arguments: [profileID.uuidString])
      try db.execute(
        sql: """
          WITH RECURSIVE positions(value) AS (
            SELECT 0 UNION ALL SELECT value + 1 FROM positions WHERE value < 256
          )
          INSERT INTO ssh_profile_tags (profile_id, position, tag)
          SELECT ?, value, 'tag-' || value FROM positions
          """,
        arguments: [profileID.uuidString])
    }
    let observations = RecoveryObservationLog()
    let store = SSHProfileStore(
      database: database,
      recoveryObservation: observations.record)

    guard case .available(let intent) = try store.recoveryIntent(id: profileID) else {
      throw RecoveryTestError.unexpectedOutcome
    }

    #expect(intent.values.displayName == nil)
    #expect(intent.values.tags == nil)
    #expect(
      observations.values.contains {
        if case .fingerprintChunk(let byteCount) = $0 { return byteCount == 4_096 }
        return false
      })
    #expect(
      observations.values.allSatisfy {
        if case .fingerprintChunk(let byteCount) = $0 { return byteCount <= 4_096 }
        return true
      })
    #expect(
      !observations.values.contains {
        if case .recoveryScalar(let column, _) = $0 { return column == "display_name" }
        return false
      })
    #expect(
      !observations.values.contains {
        if case .recoveryChild(let table, _) = $0 { return table == "ssh_profile_tags" }
        return false
      })
  }

  @Test
  func recoveryReadLeavesValidProfilesOnTheExistingCurrentRowPath() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profile = try validProfile()
    let store = SSHProfileStore(database: database)
    try store.insert(profile: profile)

    #expect(try store.profile(id: profile.id) == .valid(profile))
    #expect(try store.recoveryIntent(id: profile.id) == .unavailable)
  }

  @Test
  func recoveryRetainsSafeInvalidValuesAndMarksUnavailableValues() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profileID = UUID()
    try insertRawProfile(
      id: profileID,
      displayName: "",
      port: 70_000,
      in: database)
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO ssh_profile_set_env VALUES (?, 0, 'BAD=NAME', 'safe-invalid-value')",
        arguments: [profileID.uuidString])
    }

    let outcome = try SSHProfileStore(database: database).recoveryIntent(id: profileID)

    guard case .available(let intent) = outcome else { throw RecoveryTestError.unexpectedOutcome }
    #expect(intent.profileID == profileID)
    #expect(intent.values.displayName == "")
    #expect(intent.values.port == nil)
    #expect(intent.values.setEnv == [
      try SSHProfileRecoveryEnvironmentValue(name: "BAD=NAME", value: "safe-invalid-value")
    ])
    #expect(
      intent.values.fieldMarkers.contains(
        try SSHProfileRecoveryFieldMarker(
          field: .displayName,
          disposition: .invalidValueAvailable,
          reasonCodes: [.emptyDisplayName])))
    #expect(
      intent.values.fieldMarkers.contains(
        try SSHProfileRecoveryFieldMarker(
          field: .port,
          disposition: .unavailable,
          reasonCodes: [.invalidPort])))
    #expect(
      intent.values.fieldMarkers.contains(
        try SSHProfileRecoveryFieldMarker(
          field: .setEnv,
          disposition: .invalidValueAvailable,
          reasonCodes: [.invalidEnvironmentAssignment])))
    #expect(intent.token.encodedValue.utf8.count <= SSHProfileEditingLimits.maxEncodedOpaqueTokenByteCount)
    #expect(!intent.token.encodedValue.contains("safe-invalid-value"))
  }

  @Test
  func recoveryAppliesHardBoundsBeforePublishingEditorValues() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profileID = UUID()
    let overbound = String(repeating: "OVERBOUND_EDITOR_SENTINEL", count: 20)
    try insertRawProfile(id: profileID, displayName: overbound, in: database)
    try database.queue.write { db in
      for position in 1...SSHProfileLimits.maxTags {
        try db.execute(
          sql: "INSERT INTO ssh_profile_tags VALUES (?, ?, ?)",
          arguments: [profileID.uuidString, position, "tag-\(position)"])
      }
    }

    let outcome = try SSHProfileStore(database: database).recoveryIntent(id: profileID)

    guard case .available(let intent) = outcome else { throw RecoveryTestError.unexpectedOutcome }
    #expect(intent.values.displayName == nil)
    #expect(intent.values.tags == nil)
    #expect(
      marker(for: .displayName, in: intent.values)?.disposition == .unavailable)
    #expect(marker(for: .tags, in: intent.values)?.disposition == .unavailable)
    #expect(!intent.token.encodedValue.contains("OVERBOUND_EDITOR_SENTINEL"))
  }

  @Test
  func wrongClassEditableTextIsRedactedAndRecoverableWithoutBlockingOnAuthentication() throws {
    let cases: [(column: String, field: SSHProfileEditableField, reason: SSHProfileFieldReasonCode)] = [
      ("display_name", .displayName, .emptyDisplayName),
      ("address", .address, .emptyAddress),
      ("username", .username, .invalidUsername),
      ("local_command", .localCommand, .invalidLocalCommandPolicy),
      ("authentication_mode", .identityFilePaths, .invalidAuthenticationMode),
    ]

    for value in cases {
      let database = try StorageTestFixture.migratedDatabase()
      let profileID = UUID()
      let sentinel = "WRONG_CLASS_\(value.column.uppercased())_SENTINEL"
      try insertRawProfile(id: profileID, displayName: "recoverable", in: database)
      try database.queue.write { db in
        try db.execute(
          sql: "UPDATE ssh_profiles SET \(value.column) = ? WHERE id = ?",
          arguments: [Data(sentinel.utf8), profileID.uuidString])
      }
      let observations = RecoveryObservationLog()
      let store = SSHProfileStore(
        database: database,
        recoveryObservation: observations.record)

      let intent = try recoveryIntent(try store.recoveryIntent(id: profileID))
      let fieldMarker = try #require(marker(for: value.field, in: intent.values))
      #expect(fieldMarker.reasonCodes.contains(value.reason), Comment(rawValue: value.column))
      if value.column == "authentication_mode" {
        #expect(fieldMarker.disposition == .invalidValueAvailable)
      } else {
        #expect(fieldMarker.disposition == .unavailable)
      }
      #expect(!publishedStrings(intent.values).contains(where: { $0.contains(sentinel) }))
      #expect(!intent.token.encodedValue.contains(sentinel))
      #expect(
        !observations.values.contains {
          if case .recoveryScalar(let column, _) = $0 { return column == value.column }
          return false
        })

      let recovered = try succeeded(
        try store.recoverProfile(
          id: profileID,
          token: intent.token,
          draft: correctedDraft()))
      #expect(recovered.displayName == "corrected-sensitive-name")
      guard case .valid(let stored) = try store.profile(id: profileID) else {
        throw RecoveryTestError.unexpectedOutcome
      }
      #expect(stored.id == recovered.id)
      #expect(stored.displayName == recovered.displayName)
    }

    let unsafeMetadataDatabase = try StorageTestFixture.migratedDatabase()
    let unsafeMetadataID = UUID()
    try insertRawProfile(id: unsafeMetadataID, displayName: "", in: unsafeMetadataDatabase)
    try unsafeMetadataDatabase.queue.write { db in
      try db.execute(
        sql: "UPDATE ssh_profiles SET source_id = ? WHERE id = ?",
        arguments: [Data("PRESERVED_METADATA_SENTINEL".utf8), unsafeMetadataID.uuidString])
    }
    #expect(
      try SSHProfileStore(database: unsafeMetadataDatabase).recoveryIntent(id: unsafeMetadataID)
        == .unavailable)
  }

  @Test
  func recoveryChildMetadataReadsUseOneLimitedQueryWithoutCountPrescans() throws {
    let childCases: [(
      table: String, columns: String, values: String, preserved: Bool
    )] = [
      ("ssh_profile_identity_files", "path", "'/key-' || value", false),
      ("ssh_profile_tags", "tag", "'tag-' || value", false),
      ("ssh_profile_set_env", "name, value", "'NAME_' || value, 'safe-value'", false),
      (
        "ssh_profile_credential_links_legacy_invalid", "credential_id",
        "'00000000-0000-0000-0000-000000000001'", true
      ),
      (
        "ssh_profile_provenance_spans", "source_id, start_line, end_line",
        "'/source', 1, 2", true
      ),
    ]

    for child in childCases {
      let database = try StorageTestFixture.migratedDatabase()
      let profileID = UUID()
      try insertRawProfile(id: profileID, displayName: "", in: database)
      try database.queue.write { db in
        try db.execute(
          sql: "DELETE FROM \(child.table) WHERE profile_id = ?",
          arguments: [profileID.uuidString])
        try db.execute(
          sql: """
            WITH RECURSIVE positions(value) AS (
              SELECT 0 UNION ALL SELECT value + 1 FROM positions WHERE value < 256
            )
            INSERT INTO \(child.table) (profile_id, position, \(child.columns))
            SELECT ?, value, \(child.values) FROM positions
            """,
          arguments: [profileID.uuidString])
      }
      let statements = RecoverySQLLog()
      database.queue.writeWithoutTransaction { db in
        db.trace(options: .statement) { event in
          if case .statement(let statement) = event,
            statement.sql.uppercased().hasPrefix("SELECT")
          {
            statements.record(statement.sql)
          }
        }
      }
      let observations = RecoveryObservationLog()
      let store = SSHProfileStore(
        database: database,
        recoveryObservation: observations.record)

      let outcome = try store.recoveryIntent(id: profileID)

      if child.preserved {
        #expect(outcome == .unavailable, Comment(rawValue: child.table))
      } else {
        guard case .available = outcome else { throw RecoveryTestError.unexpectedOutcome }
      }
      #expect(
        !statements.values.contains {
          $0.contains(child.table) && $0.uppercased().contains("COUNT(")
        },
        Comment(rawValue: child.table))
      #expect(
        observations.values.contains {
          if case .recoveryChildMetadata(let table, let rowCount, let limit) = $0 {
            return table == child.table && rowCount == 257 && limit == 257
          }
          return false
        },
        Comment(rawValue: child.table))
    }
  }

  @Test
  func invalidRevisionAndUnsafePreservedMetadataRefuseRecoveryButRemainDeletable() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let invalidRevisionID = UUID()
    let invalidCredentialID = UUID()
    try insertRawProfile(id: invalidRevisionID, revision: 0, displayName: "", in: database)
    try insertRawProfile(id: invalidCredentialID, displayName: "", in: database)
    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO ssh_profile_credential_links_legacy_invalid
          VALUES (?, 0, 'UNSAFE_CREDENTIAL_SENTINEL')
          """,
        arguments: [invalidCredentialID.uuidString])
    }
    let store = SSHProfileStore(database: database)

    #expect(try store.recoveryIntent(id: invalidRevisionID) == .unavailable)
    #expect(try store.recoveryIntent(id: invalidCredentialID) == .unavailable)
    #expect(
      try deletionToken(try store.invalidDeletionToken(id: invalidRevisionID)).encodedValue
        .contains("UNSAFE_CREDENTIAL_SENTINEL") == false)
    #expect(
      try deletionToken(try store.invalidDeletionToken(id: invalidCredentialID)).encodedValue
        .contains("UNSAFE_CREDENTIAL_SENTINEL") == false)
  }

  @Test(
    arguments: [
      "profile_revision", "created_at", "updated_at", "last_successful_connection_at",
      "last_launch_attempt_at", "source_id",
    ])
  func wrongParentStorageClassesAreBoundedInvalidAndRecoveryUnavailable(column: String) throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profileID = UUID()
    try insertRawProfile(id: profileID, displayName: "", in: database)
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE ssh_profiles SET \(column) = ? WHERE id = ?",
        arguments: [Data("WRONG_CLASS_SENTINEL".utf8), profileID.uuidString])
    }
    let store = SSHProfileStore(database: database)

    guard case .invalid = try store.profile(id: profileID) else {
      throw RecoveryTestError.unexpectedOutcome
    }
    guard case .invalid = try store.listProfiles().first else {
      throw RecoveryTestError.unexpectedOutcome
    }
    #expect(try store.recoveryIntent(id: profileID) == .unavailable)
    _ = try deletionToken(try store.invalidDeletionToken(id: profileID))
  }

  @Test
  func wrongChildMetadataStorageClassesRefuseRecoveryWithoutTrapping() throws {
    for tableAndColumn in [
      ("ssh_profile_credential_links_legacy_invalid", "credential_id"),
      ("ssh_profile_provenance_spans", "source_id"),
    ] {
      let database = try StorageTestFixture.migratedDatabase()
      let profile = try validProfile()
      let store = SSHProfileStore(database: database)
      try store.insert(profile: profile)
      try database.queue.write { db in
        try db.execute(
          sql: "UPDATE ssh_profiles SET display_name = '' WHERE id = ?",
          arguments: [profile.id.uuidString])
        if tableAndColumn.0 == "ssh_profile_credential_links_legacy_invalid" {
          try db.execute(
            sql: """
              INSERT INTO ssh_profile_credential_links_legacy_invalid
              (profile_id, position, credential_id) VALUES (?, 0, ?)
              """,
            arguments: [profile.id.uuidString, Data("WRONG_CHILD_CLASS_SENTINEL".utf8)])
        } else {
          try db.execute(
            sql: "UPDATE \(tableAndColumn.0) SET \(tableAndColumn.1) = ? WHERE profile_id = ?",
            arguments: [Data("WRONG_CHILD_CLASS_SENTINEL".utf8), profile.id.uuidString])
        }
      }

      guard case .invalid = try store.profile(id: profile.id) else {
        throw RecoveryTestError.unexpectedOutcome
      }
      guard case .invalid = try store.listProfiles().first else {
        throw RecoveryTestError.unexpectedOutcome
      }
      #expect(try store.recoveryIntent(id: profile.id) == .unavailable)
      _ = try deletionToken(try store.invalidDeletionToken(id: profile.id))
    }
  }

  @Test
  func noncanonicalFavoriteUsesOnlyInvalidProfileRecoveryAndTokenDeletionRoutes() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profileID = UUID()
    try insertRawProfile(id: profileID, displayName: "noncanonical-favorite", in: database)
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE ssh_profiles SET is_favorite = 2 WHERE id = ?",
        arguments: [profileID.uuidString])
    }
    let store = SSHProfileStore(database: database)

    guard case .invalid(let profileResult) = try store.profile(id: profileID) else {
      throw RecoveryTestError.unexpectedOutcome
    }
    #expect(profileResult.reasonCodes == [.invalidSupportedOption])
    guard case .invalid(let listResult) = try store.listProfiles().first else {
      throw RecoveryTestError.unexpectedOutcome
    }
    #expect(listResult == profileResult)
    guard case .available = try store.recoveryIntent(id: profileID) else {
      throw RecoveryTestError.unexpectedOutcome
    }
    let token = try deletionToken(try store.invalidDeletionToken(id: profileID))

    #expect(
      try store.deleteProfile(
        id: profileID,
        expectedRevision: SSHProfileRevision(1)) == .unavailable)
    #expect(
      try store.deleteInvalidProfile(id: profileID, token: token)
        == .succeeded(SSHProfileMutationAcknowledgement()))
    #expect(try store.profile(id: profileID) == nil)
  }

  @Test
  func nonfinitePreservedTimestampsRefuseRecoveryButRemainDeletable() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profileID = UUID()
    try insertRawProfile(id: profileID, displayName: "", in: database)
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE ssh_profiles SET updated_at = 1e999 WHERE id = ?",
        arguments: [profileID.uuidString])
    }
    let store = SSHProfileStore(database: database)

    guard case .invalid = try store.profile(id: profileID) else {
      throw RecoveryTestError.unexpectedOutcome
    }
    #expect(try store.recoveryIntent(id: profileID) == .unavailable)
    _ = try deletionToken(try store.invalidDeletionToken(id: profileID))
  }

  @Test
  func malformedCredentialMetadataRefusesRecovery() throws {
    let corruptions: [(String, DatabaseValueConvertible)] = [
      ("created_at", Data("wrong-type".utf8)),
      ("updated_at", Double.infinity),
      ("created_at", 2.0),
    ]
    for (column, value) in corruptions {
      let database = try StorageTestFixture.migratedDatabase()
      let profileID = UUID()
      let credentialID = UUID()
      try insertRawProfile(id: profileID, displayName: "", in: database)
      try database.queue.writeWithoutTransaction { db in
        try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
        try db.execute(
          sql: "INSERT INTO ssh_credentials VALUES (?, 1, 1)",
          arguments: [credentialID.uuidString])
        try db.execute(
          sql: "INSERT INTO ssh_profile_credential_links VALUES (?, 'login_password', ?)",
          arguments: [profileID.uuidString, credentialID.uuidString])
        try db.execute(
          sql: "UPDATE ssh_credentials SET \(column) = ? WHERE id = ?",
          arguments: [value, credentialID.uuidString])
        try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
      }

      #expect(
        try SSHProfileStore(database: database).recoveryIntent(id: profileID) == .unavailable,
        Comment(rawValue: column))
    }
  }

  @Test
  func recoveryTokenConflictReturnsStaleWithoutMutation() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profileID = UUID()
    try insertRawProfile(id: profileID, displayName: "", in: database)
    let store = SSHProfileStore(database: database)
    let intent = try recoveryIntent(try store.recoveryIntent(id: profileID))
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE ssh_profiles SET address = 'concurrent-sensitive-change' WHERE id = ?",
        arguments: [profileID.uuidString])
    }

    #expect(
      try store.recoverProfile(
        id: profileID,
        token: intent.token,
        draft: correctedDraft()) == .stale)
    let rawAddress = try database.queue.read { db in
      try String.fetchOne(db, sql: "SELECT address FROM ssh_profiles WHERE id = ?", arguments: [profileID.uuidString])
    }
    #expect(rawAddress == "concurrent-sensitive-change")
  }

  @Test
  func everyScalarChildAndPositionChangeInvalidatesRecoveryAndDeletionTokens() throws {
    let mutations: [(String, String)] = [
      ("scalar", "UPDATE ssh_profiles SET address = 'changed.example' WHERE id = ?"),
      (
        "identity",
        "UPDATE ssh_profile_identity_files SET path = '/changed/key' WHERE profile_id = ?"),
      ("tag", "UPDATE ssh_profile_tags SET tag = 'changed-tag' WHERE profile_id = ?"),
      (
        "credential",
        "UPDATE ssh_profile_credential_links_legacy_invalid SET credential_id = '00000000-0000-0000-0000-000000000001' WHERE profile_id = ?"
      ),
      (
        "environment",
        "UPDATE ssh_profile_set_env SET value = 'changed-value' WHERE profile_id = ?"),
      (
        "provenance",
        "UPDATE ssh_profile_provenance_spans SET source_id = '/changed/source' WHERE profile_id = ?"
      ),
      ("position", "UPDATE ssh_profile_tags SET position = 7 WHERE profile_id = ?"),
    ]

    for (name, sql) in mutations {
      let database = try StorageTestFixture.migratedDatabase()
      let profile = try validProfile()
      let store = SSHProfileStore(database: database)
      try store.insert(profile: profile)
      try database.queue.write { db in
        try db.execute(
          sql: "UPDATE ssh_profiles SET display_name = '' WHERE id = ?",
          arguments: [profile.id.uuidString])
        if name == "credential" {
          try db.execute(
            sql: """
              INSERT INTO ssh_profile_credential_links_legacy_invalid
              VALUES (?, 0, '00000000-0000-0000-0000-000000000000')
              """,
            arguments: [profile.id.uuidString])
        }
      }
      let recovery = name == "credential"
        ? nil
        : try recoveryIntent(try store.recoveryIntent(id: profile.id))
      let deletion = try deletionToken(try store.invalidDeletionToken(id: profile.id))

      try database.queue.write { db in
        try db.execute(sql: sql, arguments: [profile.id.uuidString])
      }

      if let recovery {
        #expect(
          try store.recoverProfile(
            id: profile.id,
            token: recovery.token,
            draft: correctedDraft()) == .stale,
          Comment(rawValue: name))
      }
      #expect(
        try store.deleteInvalidProfile(id: profile.id, token: deletion) == .stale,
        Comment(rawValue: name))
      #expect(try store.profile(id: profile.id) != nil, Comment(rawValue: name))
    }
  }

  @Test
  func concurrentDeleteMakesRecoverySaveMissingWithoutRecreatingTheRow() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profileID = UUID()
    try insertRawProfile(id: profileID, displayName: "", in: database)
    let store = SSHProfileStore(database: database)
    let intent = try recoveryIntent(try store.recoveryIntent(id: profileID))
    try database.queue.write { db in
      try db.execute(sql: "DELETE FROM ssh_profiles WHERE id = ?", arguments: [profileID.uuidString])
    }

    #expect(
      try store.recoverProfile(
        id: profileID,
        token: intent.token,
        draft: correctedDraft()) == .missing)
    #expect(try store.profile(id: profileID) == nil)
  }

  @Test
  func recoveryPreservesMetadataAndRecencyAndIncrementsRevisionOnce() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let source = try validProfile(revision: 7)
    let store = SSHProfileStore(database: database)
    try store.insert(profile: source)
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE ssh_profiles SET display_name = '' WHERE id = ?",
        arguments: [source.id.uuidString])
    }
    let intent = try recoveryIntent(try store.recoveryIntent(id: source.id))
    #expect(intent.sourceProvenance == source.sourceProvenance)
    let commitTimestamp = Date(timeIntervalSince1970: 20_000)
    let mutationStore = SSHProfileStore(
      database: database,
      commitTimestamp: { _ in commitTimestamp },
      profileID: { _ in UUID() })

    let recovered = try succeeded(
      try mutationStore.recoverProfile(
        id: source.id,
        token: intent.token,
        draft: correctedDraft()))

    #expect(recovered.id == source.id)
    #expect(recovered.profileRevision == 8)
    #expect(recovered.createdAt == source.createdAt)
    #expect(recovered.updatedAt == commitTimestamp)
    #expect(recovered.sourceProvenance == source.sourceProvenance)
    #expect(recovered.credentialLinks == source.credentialLinks)
    #expect(recovered.lastSuccessfulConnectionAt == source.lastSuccessfulConnectionAt)
    #expect(recovered.lastLaunchAttemptAt == source.lastLaunchAttemptAt)
    #expect(recovered.displayName == "corrected-sensitive-name")
    #expect(try store.profile(id: source.id) == .valid(recovered))
  }

  @Test
  func recoveryChildFailureRollsBackScalarRevisionAndChildren() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profileID = UUID()
    try insertRawProfile(id: profileID, displayName: "", in: database)
    let store = SSHProfileStore(database: database)
    let intent = try recoveryIntent(try store.recoveryIntent(id: profileID))
    try database.queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER reject_recovery_tag BEFORE INSERT ON ssh_profile_tags
          WHEN NEW.tag = 'RECOVERY_ROLLBACK_SENTINEL'
          BEGIN SELECT RAISE(ABORT, 'injected recovery child failure'); END
          """)
    }
    let before = try rawSnapshot(id: profileID, in: database)

    #expect(
      try store.recoverProfile(
        id: profileID,
        token: intent.token,
        draft: correctedDraft(tags: ["RECOVERY_ROLLBACK_SENTINEL"]))
        == .failed(.transactionFailed))
    #expect(try rawSnapshot(id: profileID, in: database) == before)
  }

  @Test
  func everyEditableChildDeleteAndInsertStageRollsBackRecovery() throws {
    for table in ["ssh_profile_identity_files", "ssh_profile_tags", "ssh_profile_set_env"] {
      for operation in ["DELETE", "INSERT"] {
        let database = try StorageTestFixture.migratedDatabase()
        let profile = try validProfile()
        let store = SSHProfileStore(database: database)
        try store.insert(profile: profile)
        try database.queue.write { db in
          try db.execute(
            sql: "UPDATE ssh_profiles SET display_name = '' WHERE id = ?",
            arguments: [profile.id.uuidString])
        }
        let intent = try recoveryIntent(try store.recoveryIntent(id: profile.id))
        let before = try fullRawSnapshot(id: profile.id, in: database)
        try database.queue.write { db in
          try db.execute(
            sql: """
              CREATE TRIGGER reject_recovery_\(operation.lowercased())_\(table)
              BEFORE \(operation) ON \(table)
              BEGIN SELECT RAISE(ABORT, 'injected recovery child failure'); END
              """)
        }

        #expect(
          try store.recoverProfile(
            id: profile.id,
            token: intent.token,
            draft: correctedDraft()) == .failed(.transactionFailed),
          Comment(rawValue: "\(operation) \(table)"))
        #expect(
          try fullRawSnapshot(id: profile.id, in: database) == before,
          Comment(rawValue: "\(operation) \(table)"))
      }
    }
  }

  @Test
  func invalidDeleteRequiresExactTokenAndCascadesOnlyTargetChildren() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let targetID = UUID()
    let survivor = try validProfile(id: UUID(), name: "survivor")
    try insertRawProfile(id: targetID, displayName: "", in: database)
    let store = SSHProfileStore(database: database)
    try store.insert(profile: survivor)
    let token = try deletionToken(try store.invalidDeletionToken(id: targetID))
    let wrongToken = try SSHInvalidProfileDeletionToken(encodedValue: Data("wrong".utf8).base64EncodedString())

    #expect(try store.deleteInvalidProfile(id: targetID, token: wrongToken) == .stale)
    #expect(try store.profile(id: targetID) != nil)
    try database.queue.write { db in
      try db.execute(
        sql: "UPDATE ssh_profiles SET address = 'changed-invalid-address' WHERE id = ?",
        arguments: [targetID.uuidString])
    }
    #expect(try store.deleteInvalidProfile(id: targetID, token: token) == .stale)
    let currentToken = try deletionToken(try store.invalidDeletionToken(id: targetID))
    #expect(
      try store.deleteInvalidProfile(id: targetID, token: currentToken)
        == .succeeded(SSHProfileMutationAcknowledgement()))
    #expect(try store.profile(id: targetID) == nil)
    #expect(try store.profile(id: survivor.id) == .valid(survivor))
    #expect(try store.deleteInvalidProfile(id: targetID, token: currentToken) == .missing)
  }

  @Test
  func recoveryAndDeletionOutcomesDoNotWriteSensitiveDiagnostics() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profileID = UUID()
    try insertRawProfile(id: profileID, displayName: "DIAGNOSTIC_INVALID_SENTINEL\0", in: database)
    let store = SSHProfileStore(database: database)
    _ = try store.recoveryIntent(id: profileID)
    _ = try store.invalidDeletionToken(id: profileID)

    let activityRows = try database.queue.read { db in
      try Row.fetchAll(db, sql: "SELECT * FROM activity_events")
    }
    #expect(activityRows.isEmpty)
  }

  private func insertRawProfile(
    id: UUID,
    revision: Int64 = 1,
    displayName: String,
    port: Int64? = nil,
    in database: AppDatabase
  ) throws {
    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO ssh_profiles
          (id, profile_revision, display_name, address, username, port, authentication_mode,
           identities_only, add_keys_to_agent, permit_local_command, local_command, is_favorite,
           created_at, updated_at, last_successful_connection_at, last_launch_attempt_at)
          VALUES (?, ?, ?, 'recovery-sensitive.example', 'recovery-user', ?, 'agent_or_default',
                  'yes', 'ask', 'yes', 'echo recovery-sensitive-command', 0,
                  1000, 1100, 1200, 1300)
          """,
        arguments: [id.uuidString, revision, displayName, port])
      try db.execute(
        sql: "INSERT INTO ssh_profile_tags VALUES (?, 0, 'recovery-sensitive-tag')",
        arguments: [id.uuidString])
    }
  }

  private func correctedDraft(
    tags: [String] = ["corrected-second", "corrected-first"]
  ) throws -> SSHProfileEditableDraft {
    try SSHProfileEditableDraft(
      displayName: "corrected-sensitive-name",
      address: "corrected-sensitive.example",
      username: "corrected-user",
      port: 2222,
      identityFilePaths: ["/corrected/second", "/corrected/first"],
      tags: tags,
      isFavorite: true,
      identitiesOnly: .yes,
      addKeysToAgent: .confirm,
      setEnv: [SSHEnvironmentAssignment(name: "CORRECTED", value: "corrected-value")],
      permitLocalCommand: .yes,
      localCommand: "echo corrected-command")
  }

  private func validProfile(
    id: UUID = UUID(),
    revision: UInt64 = 3,
    name: String = "valid-sensitive-name"
  ) throws -> SSHProfile {
    let sourceID = "/valid/sensitive/source"
    return try SSHProfile(
      id: id,
      profileRevision: revision,
      displayName: name,
      address: "valid-sensitive.example",
      username: "valid-user",
      port: 2222,
      authenticationMode: .identityFile,
      identityFileReferences: [SSHIdentityFileReference(path: "/valid/sensitive-key")],
      supportedOptions: SSHProfileOptions(
        identitiesOnly: .yes,
        addKeysToAgent: .ask,
        setEnv: [SSHEnvironmentAssignment(name: "VALID_SECRET", value: "valid-value")],
        permitLocalCommand: .yes,
        localCommand: "echo valid-command"),
      credentialLinks: [],
      tags: ["valid-sensitive-tag"],
      isFavorite: true,
      sourceProvenance: SSHProfileSourceProvenance(
        sourceID: sourceID,
        hostSelector: "valid-alias",
        declaration: SSHSourceSpan(sourceID: sourceID, startLine: 3, endLine: 5),
        contributingSpans: [SSHSourceSpan(sourceID: sourceID, startLine: 1, endLine: 2)],
        importerVersion: 1),
      createdAt: Date(timeIntervalSince1970: 1_000),
      updatedAt: Date(timeIntervalSince1970: 1_100),
      lastSuccessfulConnectionAt: Date(timeIntervalSince1970: 1_200),
      lastLaunchAttemptAt: Date(timeIntervalSince1970: 1_300))
  }

  private func marker(
    for field: SSHProfileEditableField,
    in values: SSHProfileRecoveryEditorValues
  ) -> SSHProfileRecoveryFieldMarker? {
    values.fieldMarkers.first { $0.field == field }
  }

  private func publishedStrings(_ values: SSHProfileRecoveryEditorValues) -> [String] {
    [values.displayName, values.address, values.username, values.localCommand]
      .compactMap { $0 }
      + (values.identityFilePaths ?? [])
      + (values.tags ?? [])
      + (values.setEnv ?? []).flatMap { [$0.name, $0.value] }
  }

  private func recoveryIntent(_ outcome: SSHProfileRecoveryReadOutcome) throws
    -> SSHProfileRecoveryEditorIntent
  {
    guard case .available(let intent) = outcome else { throw RecoveryTestError.unexpectedOutcome }
    return intent
  }

  private func deletionToken(
    _ outcome: SSHProfileMutationOutcome<SSHInvalidProfileDeletionToken>
  ) throws -> SSHInvalidProfileDeletionToken {
    guard case .succeeded(let token) = outcome else { throw RecoveryTestError.unexpectedOutcome }
    return token
  }

  private func succeeded<T: Sendable & Equatable>(
    _ outcome: SSHProfileMutationOutcome<T>
  ) throws -> T {
    guard case .succeeded(let value) = outcome else { throw RecoveryTestError.unexpectedOutcome }
    return value
  }

  private func rawSnapshot(id: UUID, in database: AppDatabase) throws -> [String] {
    try database.queue.read { db in
      let row = try #require(
        try Row.fetchOne(
          db,
          sql: "SELECT profile_revision, display_name, address, updated_at FROM ssh_profiles WHERE id = ?",
          arguments: [id.uuidString]))
      let tags = try String.fetchAll(
        db,
        sql: "SELECT tag FROM ssh_profile_tags WHERE profile_id = ? ORDER BY position",
        arguments: [id.uuidString])
      return [
        String(row["profile_revision"] as Int64),
        row["display_name"] as String,
        row["address"] as String,
        String(row["updated_at"] as Double),
      ] + tags
    }
  }

  private func fullRawSnapshot(id: UUID, in database: AppDatabase) throws -> [Row] {
    try database.queue.read { db in
      var rows = [try #require(
        try Row.fetchOne(
          db,
          sql: "SELECT * FROM ssh_profiles WHERE id = ?",
          arguments: [id.uuidString]))]
      for (table, ordering) in [
        ("ssh_profile_identity_files", "position"),
        ("ssh_profile_tags", "position"),
        ("ssh_profile_credential_links", "purpose"),
        ("ssh_profile_credential_links_legacy_invalid", "position"),
        ("ssh_profile_set_env", "position"),
        ("ssh_profile_provenance_spans", "position"),
      ] {
        rows.append(
          contentsOf: try Row.fetchAll(
            db,
            sql: "SELECT * FROM \(table) WHERE profile_id = ? ORDER BY \(ordering)",
            arguments: [id.uuidString]))
      }
      return rows
    }
  }
}

private enum RecoveryTestError: Error {
  case unexpectedOutcome
}

private final class RecoveryObservationLog: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [SSHProfileRecoveryReadObservation] = []

  var values: [SSHProfileRecoveryReadObservation] {
    lock.withLock { storage }
  }

  func record(_ observation: SSHProfileRecoveryReadObservation) {
    lock.withLock { storage.append(observation) }
  }
}

private final class RecoverySQLLog: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []

  var values: [String] {
    lock.withLock { storage }
  }

  func record(_ statement: String) {
    lock.withLock { storage.append(statement) }
  }
}
