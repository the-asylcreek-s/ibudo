import Foundation
import GRDB
import Testing

@testable import IbudoStorage

@Suite("SSHProfileMigration")
struct SSHProfileMigrationSwiftPMTests {
  @Test
  func defaultMigrationsRetainLaunchAttemptRecencyBeforeCredentials() throws {
    let database = try StorageTestFixture.migratedDatabase()

    #expect(DatabaseMigration.defaultMigrations.map(\.version) == Array(1...12))
    #expect(Set(DatabaseMigration.defaultMigrations.map(\.version)).count == 12)
    #expect(Set(DatabaseMigration.defaultMigrations.map(\.identifier)).count == 12)
    for table in [
      "ssh_profiles", "ssh_profile_identity_files", "ssh_profile_tags",
      "ssh_profile_credential_links", "ssh_profile_credential_links_legacy_invalid",
      "ssh_profile_set_env", "ssh_profile_provenance_spans",
    ] {
      #expect(try database.tableExists(table))
    }
    try database.queue.read { db in
      let columns = try Row.fetchAll(db, sql: "PRAGMA table_info(ssh_profiles)")
      let launchAttempt = try #require(
        columns.first { ($0["name"] as String) == "last_launch_attempt_at" })
      #expect(launchAttempt["type"] as String == "REAL")
      #expect(launchAttempt["notnull"] as Int == 0)
    }
  }

  @Test
  func transportOptionMigrationLeavesExistingProfilesAtDefaultValues() throws {
    let database = try AppDatabase.open(at: StorageTestFixture.temporaryDatabaseURL())
    _ = try MigrationRunner(migrations: Array(DatabaseMigration.defaultMigrations.prefix(10)))
      .migrate(database)
    let id = UUID()
    try database.queue.write { db in
      try db.execute(sql: """
        INSERT INTO ssh_profiles
          (id, profile_revision, display_name, address, authentication_mode, is_favorite,
           created_at, updated_at)
        VALUES (?, 1, 'Legacy', 'legacy.example', 'agent_or_default', 0, 1, 1)
        """, arguments: [id.uuidString])
    }
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let row = try #require(
      try database.queue.read { db in
        try Row.fetchOne(
          db,
          sql: """
            SELECT identities_only, add_keys_to_agent, permit_local_command, local_command,
              proxy_command, connect_timeout, strict_host_key_checking, user_known_hosts_file,
              log_level
            FROM ssh_profiles WHERE id = ?
            """,
          arguments: [id.uuidString])
      })
    let allNull = row.databaseValues.allSatisfy { $0.isNull }
    #expect(allNull)
  }

  @Test
  func versionEightUpgradePreservesVersionSevenProfilesAndDoesNotBackfillRecency() throws {
    let database = try AppDatabase.open(at: StorageTestFixture.temporaryDatabaseURL())
    _ = try MigrationRunner(migrations: Array(DatabaseMigration.defaultMigrations.prefix(7)))
      .migrate(database)
    let profileID = UUID().uuidString
    let credentialID = UUID().uuidString
    try database.queue.write { db in
      let columns = try Row.fetchAll(db, sql: "PRAGMA table_info(ssh_profiles)")
      #expect(!columns.contains { ($0["name"] as String) == "last_launch_attempt_at" })
      try db.execute(
        sql: """
          INSERT INTO ssh_profiles
          (id, profile_revision, display_name, address, authentication_mode, is_favorite,
           source_id, source_host_selector, source_declaration_start_line,
           source_declaration_end_line, source_kind, source_importer_version,
           created_at, updated_at, last_successful_connection_at)
          VALUES (?, 4, 'Preserved', 'preserved.example', 'agent_or_default', 1,
                  '/preserved/source', 'preserved-alias', 3, 8, 'openssh_config', 2,
                  10, 20, 30)
          """,
        arguments: [profileID])
      try db.execute(
        sql: "INSERT INTO ssh_profile_identity_files VALUES (?, 0, '/preserved/key')",
        arguments: [profileID])
      try db.execute(
        sql: "INSERT INTO ssh_profile_tags VALUES (?, 0, 'preserved-tag')",
        arguments: [profileID])
      try db.execute(
        sql: "INSERT INTO ssh_profile_set_env VALUES (?, 0, 'PRESERVED', 'value')",
        arguments: [profileID])
      try db.execute(
        sql: "INSERT INTO ssh_profile_credential_links VALUES (?, 0, ?)",
        arguments: [profileID, credentialID])
      try db.execute(
        sql: "INSERT INTO ssh_profile_provenance_spans VALUES (?, 0, '/preserved/source', 1, 2)",
        arguments: [profileID])
    }

    let result = try MigrationRunner(migrations: [.sshProfileLaunchAttemptSchema]).migrate(database)

    #expect(result.schemaVersion == 8)
    try database.queue.read { db in
      let row = try #require(
        try Row.fetchOne(db, sql: "SELECT * FROM ssh_profiles WHERE id = ?", arguments: [profileID]))
      #expect(row["profile_revision"] as Int == 4)
      #expect(row["last_successful_connection_at"] as Double? == 30)
      #expect(row["last_launch_attempt_at"] as Double? == nil)
      #expect(row["source_id"] as String? == "/preserved/source")
      #expect(row["source_host_selector"] as String? == "preserved-alias")
      #expect(row["source_declaration_start_line"] as Int? == 3)
      #expect(row["source_declaration_end_line"] as Int? == 8)
      #expect(row["source_kind"] as String? == "openssh_config")
      #expect(row["source_importer_version"] as Int? == 2)
      #expect(
        try String.fetchAll(
          db,
          sql: "SELECT path FROM ssh_profile_identity_files WHERE profile_id = ? ORDER BY position",
          arguments: [profileID]) == ["/preserved/key"])
      #expect(
        try String.fetchAll(
          db,
          sql: "SELECT tag FROM ssh_profile_tags WHERE profile_id = ? ORDER BY position",
          arguments: [profileID]) == ["preserved-tag"])
      #expect(
        try String.fetchAll(
          db,
          sql: "SELECT value FROM ssh_profile_set_env WHERE profile_id = ? ORDER BY position",
          arguments: [profileID]) == ["value"])
      #expect(
        try String.fetchAll(
          db,
          sql: "SELECT credential_id FROM ssh_profile_credential_links WHERE profile_id = ? ORDER BY position",
          arguments: [profileID]) == [credentialID])
      #expect(
        try Row.fetchAll(
          db,
          sql: "SELECT source_id, start_line, end_line FROM ssh_profile_provenance_spans WHERE profile_id = ? ORDER BY position",
          arguments: [profileID]).map { row in
            [row["source_id"] as String, String(row["start_line"] as Int), String(row["end_line"] as Int)]
          } == [["/preserved/source", "1", "2"]])
    }
  }

  @Test
  func orderedChildTablesEnforceCompositeKeysAndCascadeForeignKeys() throws {
    let database = try StorageTestFixture.migratedDatabase()
    for table in [
      "ssh_profile_identity_files", "ssh_profile_tags", "ssh_profile_set_env",
      "ssh_profile_provenance_spans",
    ] {
      try database.queue.read { db in
        let columns = try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))")
        #expect(columns.first { ($0["name"] as String) == "profile_id" }?["pk"] as Int? == 1)
        #expect(columns.first { ($0["name"] as String) == "position" }?["pk"] as Int? == 2)
        let foreignKeys = try Row.fetchAll(db, sql: "PRAGMA foreign_key_list(\(table))")
        #expect(foreignKeys.count == 1)
        #expect(foreignKeys[0]["table"] as String == "ssh_profiles")
        #expect(foreignKeys[0]["on_delete"] as String == "CASCADE")
      }
    }
  }

  @Test
  func versionSevenUpgradePreservesPopulatedVersionSixRows() throws {
    let database = try AppDatabase.open(at: StorageTestFixture.temporaryDatabaseURL())
    _ = try MigrationRunner(migrations: Array(DatabaseMigration.defaultMigrations.prefix(6)))
      .migrate(database)
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO command_usage VALUES ('sentinel.action', 7, '2026-07-11T00:00:00Z')")
    }

    let result = try MigrationRunner(migrations: [.sshProfileSchema]).migrate(database)

    #expect(result.schemaVersion == 7)
    let sentinel = try database.queue.read { db in
      try Row.fetchOne(db, sql: "SELECT * FROM command_usage WHERE action_id = 'sentinel.action'")
    }
    #expect(sentinel?["use_count"] as Int? == 7)
    #expect(sentinel?["last_used_at"] as String? == "2026-07-11T00:00:00Z")
  }
}
