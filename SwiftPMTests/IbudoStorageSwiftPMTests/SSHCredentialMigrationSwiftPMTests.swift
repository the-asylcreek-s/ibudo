import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("SSH credential migration")
struct SSHCredentialMigrationSwiftPMTests {
  @Test
  func versionNineCreatesExactTypedSchemaAfterPreservingLegacyLinks() throws {
    let database = try AppDatabase.open(at: StorageTestFixture.temporaryDatabaseURL())
    _ = try MigrationRunner(migrations: Array(DatabaseMigration.defaultMigrations.prefix(8)))
      .migrate(database)
    let firstProfileID = UUID().uuidString
    let secondProfileID = UUID().uuidString
    let firstCredentialID = UUID().uuidString
    let secondCredentialID = UUID().uuidString
    let thirdCredentialID = "legacy-raw-credential"
    try database.queue.write { db in
      try insertProfile(id: firstProfileID, in: db)
      try insertProfile(id: secondProfileID, in: db)
      try db.execute(
        sql: "INSERT INTO ssh_profile_credential_links VALUES (?, 7, ?), (?, 2, ?), (?, 9, ?)",
        arguments: [
          firstProfileID, firstCredentialID,
          firstProfileID, secondCredentialID,
          secondProfileID, thirdCredentialID,
        ])
    }

    let result = try MigrationRunner(migrations: [.sshCredentialSchema]).migrate(database)

    #expect(result.schemaVersion == 9)
    #expect(DatabaseMigration.defaultMigrations.map(\.version) == Array(1...11))
    try database.queue.read { db in
      #expect(
        try Row.fetchAll(
          db, sql: "SELECT * FROM ssh_profile_credential_links_legacy_invalid")
          .map { [$0["profile_id"] as String, String($0["position"] as Int), $0["credential_id"] as String] }
          == [
            [firstProfileID, "7", firstCredentialID],
            [firstProfileID, "2", secondCredentialID],
            [secondProfileID, "9", thirdCredentialID],
          ])
      #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ssh_profile_credential_links") == 0)
      #expect(try primaryKey(in: "ssh_credentials", db: db) == ["id"])
      #expect(try primaryKey(in: "ssh_profile_credential_links", db: db) == ["profile_id", "purpose"])
      #expect(try primaryKey(in: "ssh_credential_pending_deletions", db: db) == ["credential_id"])
      let expectedColumns = [
        "ssh_credentials": ["id", "created_at", "updated_at"],
        "ssh_profile_credential_links": ["profile_id", "purpose", "credential_id"],
        "ssh_credential_pending_deletions": ["credential_id", "created_at"],
      ]
      for (table, expected) in expectedColumns {
        let columns = try columnNames(in: table, db: db)
        #expect(columns == expected)
        #expect(columns.allSatisfy { !["secret", "value", "hash", "length", "hint", "query"].contains($0) })
      }
      let linkForeignKeys = try Row.fetchAll(
        db, sql: "PRAGMA foreign_key_list(ssh_profile_credential_links)")
      #expect(linkForeignKeys.count == 2)
      #expect(
        linkForeignKeys.contains {
          ($0["table"] as String) == "ssh_profiles" && ($0["on_delete"] as String) == "CASCADE"
        })
      #expect(
        linkForeignKeys.contains {
          ($0["table"] as String) == "ssh_credentials" && ($0["on_delete"] as String) == "RESTRICT"
        })
    }

    let second = try MigrationRunner(migrations: [.sshCredentialSchema]).migrate(database)
    #expect(second.schemaVersion == 9)
    #expect(second.appliedMigrations.isEmpty)
    #expect(
      try database.queue.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ssh_profile_credential_links_legacy_invalid")
      } == 3)
  }

  @Test
  func constraintsRejectUnknownValuesMalformedIDsAndInvalidTimestamps() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let profileID = UUID().uuidString
    let credentialID = UUID().uuidString
    try database.queue.write { db in
      try insertProfile(id: profileID, in: db)
      #expect(throws: DatabaseError.self) {
        try db.execute(
          sql: "INSERT INTO ssh_credentials VALUES ('not-a-uuid', 1, 1)")
      }
      #expect(throws: DatabaseError.self) {
        try db.execute(
          sql: "INSERT INTO ssh_credentials VALUES (?, 2, 1)",
          arguments: [credentialID])
      }
      try db.execute(
        sql: "INSERT INTO ssh_credentials VALUES (?, 1, 1)",
        arguments: [credentialID])
      #expect(throws: DatabaseError.self) {
        try db.execute(
          sql: "INSERT INTO ssh_profile_credential_links VALUES (?, 'unknown', ?)",
          arguments: [profileID, credentialID])
      }
      #expect(throws: DatabaseError.self) {
        try db.execute(
          sql: "INSERT INTO ssh_profile_credential_links VALUES (?, ?, ?)",
          arguments: [profileID, "login_password", UUID().uuidString])
      }
      let secondCredentialID = UUID().uuidString
      try db.execute(
        sql: "INSERT INTO ssh_credentials VALUES (?, 1, 1)",
        arguments: [secondCredentialID])
      try db.execute(
        sql: "INSERT INTO ssh_profile_credential_links VALUES (?, 'login_password', ?)",
        arguments: [profileID, credentialID])
      #expect(throws: DatabaseError.self) {
        try db.execute(
          sql: "INSERT INTO ssh_profile_credential_links VALUES (?, 'login_password', ?)",
          arguments: [profileID, secondCredentialID])
      }
      try db.execute(
        sql: "INSERT INTO ssh_profile_credential_links VALUES (?, 'administrator_password', ?)",
        arguments: [profileID, credentialID])
      #expect(throws: DatabaseError.self) {
        try db.execute(sql: "DELETE FROM ssh_credentials WHERE id = ?", arguments: [credentialID])
      }
      try db.execute(sql: "DELETE FROM ssh_profiles WHERE id = ?", arguments: [profileID])
      #expect(
        try Int.fetchOne(
          db,
          sql: "SELECT COUNT(*) FROM ssh_profile_credential_links WHERE profile_id = ?",
          arguments: [profileID]) == 0)
      try db.execute(sql: "DELETE FROM ssh_credentials WHERE id = ?", arguments: [credentialID])

      for table in ["ssh_credential_pending_deletions"] {
        #expect(throws: DatabaseError.self) {
          try db.execute(
            sql: "INSERT INTO \(table) VALUES ('not-a-uuid', 1)")
        }
        #expect(throws: DatabaseError.self) {
          try db.execute(
            sql: "INSERT INTO \(table) VALUES (?, 'timestamp')",
            arguments: [UUID().uuidString])
        }
        #expect(throws: DatabaseError.self) {
          try db.execute(
            sql: "INSERT INTO \(table) VALUES (?, ?)",
            arguments: [UUID().uuidString, Double.infinity])
        }
      }
    }
  }

  @Test
  func migrationIsIdempotentForEmptyLegacySource() throws {
    let database = try AppDatabase.open(at: StorageTestFixture.temporaryDatabaseURL())
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)

    let second = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)

    #expect(second.schemaVersion == 11)
    #expect(second.appliedMigrations.isEmpty)
    #expect(try database.tableExists("ssh_profile_credential_links_legacy_invalid"))
  }

  @Test(arguments: ObsoleteSchemaFixture.allCases)
  func versionTenHandlesEveryObsoleteDevelopmentSchemaCombination(
    fixture: ObsoleteSchemaFixture
  ) throws {
    let database = try AppDatabase.open(at: StorageTestFixture.temporaryDatabaseURL())
    _ = try MigrationRunner(migrations: Array(DatabaseMigration.defaultMigrations.prefix(9)))
      .migrate(database)
    try fixture.install(in: database)
    let profileID = UUID().uuidString
    let credentialID = UUID().uuidString
    let pendingDeletionID = UUID().uuidString
    try database.queue.write { db in
      try insertProfile(id: profileID, in: db)
      try db.execute(
        sql: "INSERT INTO ssh_credentials (id, created_at, updated_at) VALUES (?, 1, 2)",
        arguments: [credentialID])
      try db.execute(
        sql: "INSERT INTO ssh_profile_credential_links VALUES (?, 'login_password', ?)",
        arguments: [profileID, credentialID])
      try db.execute(
        sql: "INSERT INTO ssh_credential_pending_deletions VALUES (?, 3)",
        arguments: [pendingDeletionID])
      if fixture.includesReconciliationTable {
        try db.execute(
          sql: "INSERT INTO ssh_credential_pending_policy_reconciliations VALUES (?, 4)",
          arguments: [credentialID])
      }
    }

    let result = try MigrationRunner(migrations: [.sshCredentialFixedPolicyCleanup]).migrate(database)

    #expect(result.schemaVersion == 10)
    #expect(result.appliedMigrations.map(\.version) == [10])
    try database.queue.read { db in
      #expect(try columnNames(in: "ssh_credentials", db: db) == ["id", "created_at", "updated_at"])
      #expect(try !db.tableExists("ssh_credential_pending_policy_reconciliations"))
      let metadata = try Row.fetchOne(db, sql: "SELECT * FROM ssh_credentials")
      #expect(metadata?["id"] as String? == credentialID)
      #expect(metadata?["created_at"] as Double? == 1)
      #expect(metadata?["updated_at"] as Double? == 2)
      #expect(
        try Row.fetchOne(db, sql: "SELECT * FROM ssh_profile_credential_links")
          .map { [$0["profile_id"] as String, $0["purpose"] as String, $0["credential_id"] as String] }
          == [profileID, "login_password", credentialID])
      #expect(
        try Row.fetchOne(db, sql: "SELECT * FROM ssh_credential_pending_deletions")
          .map { [$0["credential_id"] as String, String($0["created_at"] as Double)] }
          == [pendingDeletionID, "3.0"])
      #expect(try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty)
    }

    let second = try MigrationRunner(migrations: [.sshCredentialFixedPolicyCleanup]).migrate(database)
    #expect(second.schemaVersion == 10)
    #expect(second.appliedMigrations.isEmpty)
  }

  @Test
  func oversizedLegacySourceIsFullyPreservedAndProjectsInvalidWithoutPurposeInference() throws {
    let database = try AppDatabase.open(at: StorageTestFixture.temporaryDatabaseURL())
    _ = try MigrationRunner(migrations: Array(DatabaseMigration.defaultMigrations.prefix(8)))
      .migrate(database)
    let profileID = UUID()
    try database.queue.write { db in
      try insertProfile(id: profileID.uuidString, in: db)
      for position in 0...SSHProfileLimits.maxCredentialLinks {
        try db.execute(
          sql: "INSERT INTO ssh_profile_credential_links VALUES (?, ?, ?)",
          arguments: [profileID.uuidString, position, "legacy-\(position)"])
      }
    }

    _ = try MigrationRunner(migrations: [.sshCredentialSchema]).migrate(database)

    #expect(
      try database.queue.read { db in
        try Int.fetchOne(
          db,
          sql: "SELECT COUNT(*) FROM ssh_profile_credential_links_legacy_invalid")
      } == SSHProfileLimits.maxCredentialLinks + 1)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    guard case .invalid = try #require(try SSHProfileStore(database: database).profile(id: profileID))
    else {
      Issue.record("Expected preserved positional links to keep the profile invalid")
      return
    }
    #expect(
      try database.queue.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ssh_profile_credential_links")
      } == 0)
  }

  private func insertProfile(id: String, in db: Database) throws {
    try db.execute(
      sql: """
        INSERT INTO ssh_profiles
        (id, profile_revision, display_name, address, authentication_mode, is_favorite,
         created_at, updated_at)
        VALUES (?, 1, 'Profile', 'host.example', 'agent_or_default', 0, 1, 1)
        """,
      arguments: [id])
  }

  private func primaryKey(in table: String, db: Database) throws -> [String] {
    try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))")
      .filter { ($0["pk"] as Int) > 0 }
      .sorted { ($0["pk"] as Int) < ($1["pk"] as Int) }
      .map { $0["name"] as String }
  }

  private func columnNames(in table: String, db: Database) throws -> [String] {
    try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))")
      .map { $0["name"] as String }
  }
}

struct ObsoleteSchemaFixture: CaseIterable, CustomTestStringConvertible, Sendable {
  static let columnOnly = Self(
    testDescription: "obsolete column only",
    includesColumn: true,
    includesReconciliationTable: false)
  static let reconciliationTableOnly = Self(
    testDescription: "obsolete reconciliation table only",
    includesColumn: false,
    includesReconciliationTable: true)
  static let neither = Self(
    testDescription: "clean version nine",
    includesColumn: false,
    includesReconciliationTable: false)
  static let both = Self(
    testDescription: "both obsolete objects",
    includesColumn: true,
    includesReconciliationTable: true)

  static let allCases = [columnOnly, reconciliationTableOnly, neither, both]

  let testDescription: String
  let includesColumn: Bool
  let includesReconciliationTable: Bool

  func install(in database: AppDatabase) throws {
    try database.queue.write { db in
      if includesColumn {
        try db.execute(
          sql: "ALTER TABLE ssh_credentials ADD COLUMN declared_protection_policy TEXT NOT NULL DEFAULT 'obsolete'")
      }
      if includesReconciliationTable {
        try db.execute(
          sql: """
            CREATE TABLE ssh_credential_pending_policy_reconciliations (
              credential_id TEXT PRIMARY KEY,
              created_at REAL NOT NULL
            )
            """)
      }
    }
  }
}
