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
}
