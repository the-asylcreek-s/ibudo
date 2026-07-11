import GRDB
import Testing

@testable import IbudoStorage

@Suite("SSHProfileMigration")
struct SSHProfileMigrationSwiftPMTests {
  @Test
  func defaultMigrationsCreateNormalizedSSHProfileSchemaAtVersionSeven() throws {
    let database = try StorageTestFixture.migratedDatabase()

    #expect(DatabaseMigration.defaultMigrations.map(\.version) == [1, 2, 3, 4, 5, 6, 7])
    #expect(DatabaseMigration.defaultMigrations.map(\.identifier).last == "007_ssh_profiles")
    for table in [
      "ssh_profiles", "ssh_profile_identity_files", "ssh_profile_tags",
      "ssh_profile_credential_links", "ssh_profile_set_env", "ssh_profile_provenance_spans",
    ] {
      #expect(try database.tableExists(table))
    }
  }

  @Test
  func orderedChildTablesEnforceCompositeKeysAndCascadeForeignKeys() throws {
    let database = try StorageTestFixture.migratedDatabase()
    for table in [
      "ssh_profile_identity_files", "ssh_profile_tags", "ssh_profile_credential_links",
      "ssh_profile_set_env", "ssh_profile_provenance_spans",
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
