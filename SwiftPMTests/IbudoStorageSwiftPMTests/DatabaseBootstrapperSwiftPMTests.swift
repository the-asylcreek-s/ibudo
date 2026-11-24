import Foundation
import GRDB
import Testing

@testable import IbudoStorage

@Suite("DatabaseBootstrapper")
struct DatabaseBootstrapperSwiftPMTests {
  @Test
  func automaticVacuumCapsLiveBytes() {
    let pageSize = 4096
    let livePageLimit = 1024 * 1024 * 1024 / pageSize
    #expect(DatabaseBootstrapper.shouldVacuum(
      pageCount: 3 * livePageLimit, freePages: 2 * livePageLimit, pageSize: pageSize))
    #expect(!DatabaseBootstrapper.shouldVacuum(
      pageCount: 3 * livePageLimit + 1, freePages: 2 * livePageLimit, pageSize: pageSize))
    #expect(!DatabaseBootstrapper.shouldVacuum(
      pageCount: 2 * livePageLimit, freePages: livePageLimit, pageSize: pageSize))
  }

  @Test
  func bootstrapCreatesDatabaseAndRunsMigrations() throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let bootstrapper = DatabaseBootstrapper(
      pathResolver: .testing(databaseURL: databaseURL),
      migrationRunner: MigrationRunner(migrations: [.initialSchema])
    )

    let result = try bootstrapper.bootstrap()

    #expect(FileManager.default.fileExists(atPath: databaseURL.path))
    #expect(result.databaseURL == databaseURL)
    #expect(result.schemaVersion == 1)
    #expect(result.recoveryState == .opened)
  }

  @Test
  func defaultBootstrapAppliesCommandUsageMigration() throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let bootstrapper = DatabaseBootstrapper(pathResolver: .testing(databaseURL: databaseURL))

    let result = try bootstrapper.bootstrap()

    #expect(result.schemaVersion == 12)
    #expect(result.appliedMigrations.map(\.version) == Array(1...12))
    #expect(try result.database.tableExists("command_usage"))
    #expect(try result.database.tableExists("session_workspaces"))
  }

  @Test
  func defaultBootstrapMigratesExistingInitialSchemaDatabaseToLatestSchema() throws {
    let databaseURL = StorageTestFixture.temporaryDatabaseURL()
    let v1Database: AppDatabase = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: [.initialSchema]).migrate(v1Database)
    #expect(try v1Database.tableExists("activity_events"))
    #expect(try !v1Database.tableExists("command_usage"))

    let bootstrapper = DatabaseBootstrapper(pathResolver: .testing(databaseURL: databaseURL))
    let result = try bootstrapper.bootstrap()

    #expect(result.schemaVersion == 12)
    #expect(result.appliedMigrations.map(\.version) == Array(2...12))
    #expect(try result.database.tableExists("command_usage"))
    #expect(try result.database.tableExists("session_workspaces"))
  }

  @Test
  func bootstrapRejectsNewerDatabaseWithoutChangingIt() throws {
    let directory = StorageTestFixture.temporaryDirectoryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let databaseURL = directory.appendingPathComponent("fixture.sqlite")
    let bootstrapper = DatabaseBootstrapper(pathResolver: .testing(databaseURL: databaseURL))
    let initial = try bootstrapper.bootstrap()
    let newerVersion = initial.schemaVersion + 1
    try initial.database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO schema_migrations VALUES (?, 'future', 'fixture')",
        arguments: [newerVersion])
      try db.execute(sql: "CREATE TABLE future_data (value TEXT)")
      try db.execute(sql: "INSERT INTO future_data VALUES ('preserve me')")
    }
    try initial.database.close()
    let original = try Data(contentsOf: databaseURL)

    do {
      _ = try bootstrapper.bootstrap()
      Issue.record("Opened a database from a newer Ibudo")
    } catch {
      #expect(error is NewerDatabaseSchemaError)
      #expect(
        error.localizedDescription
          == "This database is from a newer version of Ibudo. Update Ibudo to open it.")
    }

    #expect(try Data(contentsOf: databaseURL) == original)
    #expect(
      !FileManager.default.fileExists(atPath: directory.appendingPathComponent("Recovered").path))
  }

  @Test
  func bootstrapReopensCurrentDatabase() throws {
    let directory = StorageTestFixture.temporaryDirectoryURL()
    defer { try? FileManager.default.removeItem(at: directory) }
    let databaseURL = directory.appendingPathComponent("fixture.sqlite")
    let bootstrapper = DatabaseBootstrapper(pathResolver: .testing(databaseURL: databaseURL))
    let initial = try bootstrapper.bootstrap()
    try initial.database.close()

    let reopened = try bootstrapper.bootstrap()

    #expect(reopened.schemaVersion == initial.schemaVersion)
    #expect(reopened.appliedMigrations.isEmpty)
    #expect(reopened.recoveryState == .opened)
  }

  @Test
  func bootstrapRecoversHotRollbackJournal() throws {
    let directory = StorageTestFixture.temporaryDirectoryURL()
    let fileManager = FileManager.default
    defer { try? fileManager.removeItem(at: directory) }
    let sourceURL = directory.appendingPathComponent("source.sqlite")
    let crashURL = directory.appendingPathComponent("crash.sqlite")
    let source = try DatabaseBootstrapper(pathResolver: .testing(databaseURL: sourceURL))
      .bootstrap()
    try source.database.queue.write { db in
      try db.execute(
        sql: """
          CREATE TABLE recovery_fixture (value TEXT);
          INSERT INTO recovery_fixture VALUES ('committed');
          WITH RECURSIVE pages(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM pages WHERE n < 64)
          INSERT INTO recovery_fixture SELECT printf('%03000d', n) FROM pages;
          """)
    }
    let committed = try Data(contentsOf: sourceURL)
    let journalURL = URL(fileURLWithPath: crashURL.path + "-journal")

    try source.database.queue.writeWithoutTransaction { db in
      try db.execute(sql: "PRAGMA cache_size = 4; PRAGMA cache_spill = 4")
      try db.inTransaction {
        // Force dirty pages to spill before taking the on-disk snapshot of the interrupted write.
        try db.execute(
          sql: """
            UPDATE recovery_fixture SET value = 'uncommitted' WHERE rowid = 1;
            UPDATE recovery_fixture SET value = replace(value, '0', 'x') WHERE rowid > 1;
            """)
        try fileManager.copyItem(at: sourceURL, to: crashURL)
        try fileManager.copyItem(
          at: URL(fileURLWithPath: sourceURL.path + "-journal"), to: journalURL)
        return .rollback
      }
    }

    let interrupted = try Data(contentsOf: crashURL)
    try #require(interrupted != committed)
    let result = try DatabaseBootstrapper(pathResolver: .testing(databaseURL: crashURL)).bootstrap()

    #expect(result.recoveryState == .opened)
    #expect(result.schemaVersion == source.schemaVersion)
    let value = try result.database.queue.read { db in
      try String.fetchOne(db, sql: "SELECT value FROM recovery_fixture WHERE rowid = 1")
    }
    #expect(value == "committed")
    #expect(!fileManager.fileExists(atPath: journalURL.path))
  }
}
