import Testing

@testable import IbudoStorage

@Suite("MigrationRunner")
struct MigrationRunnerSwiftPMTests {
  @Test
  func clientMigrationsCreateExpectedTables() throws {
    let appDatabase = try AppDatabase.open(at: StorageTestFixture.temporaryDatabaseURL())
    let runner = MigrationRunner(migrations: ClientDatabase.migrations)

    let result = try runner.migrate(appDatabase)

    #expect(result.schemaVersion == 3)
    #expect(result.appliedMigrations.map(\.version) == [1, 2, 3])
    #expect(try appDatabase.tableExists("schema_migrations"))
    #expect(try appDatabase.tableExists("command_usage"))
    #expect(try appDatabase.tableExists("github_cache"))
    #expect(try appDatabase.tableExists("action_usage_daily"))
    #expect(try !appDatabase.tableExists("file_tree_index"))
  }

  @Test
  func migrationRunsOnlyOnce() throws {
    let appDatabase = try AppDatabase.open(at: StorageTestFixture.temporaryDatabaseURL())
    let runner = MigrationRunner(migrations: ClientDatabase.migrations)

    _ = try runner.migrate(appDatabase)
    let secondResult = try runner.migrate(appDatabase)

    #expect(secondResult.schemaVersion == 3)
    #expect(secondResult.appliedMigrations == [])
  }
}
