import Testing

@testable import IbudoStorage

@Suite("MigrationRunner")
struct MigrationRunnerSwiftPMTests {
  @Test
  func initialMigrationCreatesExpectedTables() throws {
    let appDatabase = try AppDatabase.open(at: StorageTestFixture.temporaryDatabaseURL())
    let runner = MigrationRunner(migrations: [.initialSchema])

    let result = try runner.migrate(appDatabase)

    #expect(result.schemaVersion == 1)
    #expect(result.appliedMigrations.map(\.version) == [1])
    #expect(try appDatabase.tableExists("schema_migrations"))
    #expect(try appDatabase.tableExists("session_windows"))
    #expect(try appDatabase.tableExists("snippets"))
    #expect(try appDatabase.tableExists("activity_events"))
    #expect(try appDatabase.tableExists("github_cache"))
  }

  @Test
  func migrationRunsOnlyOnce() throws {
    let appDatabase = try AppDatabase.open(at: StorageTestFixture.temporaryDatabaseURL())
    let runner = MigrationRunner(migrations: [.initialSchema])

    _ = try runner.migrate(appDatabase)
    let secondResult = try runner.migrate(appDatabase)

    #expect(secondResult.schemaVersion == 1)
    #expect(secondResult.appliedMigrations == [])
  }
}
