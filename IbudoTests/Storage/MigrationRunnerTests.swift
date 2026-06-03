import XCTest

@testable import IbudoStorage

final class MigrationRunnerTests: XCTestCase {
  func testInitialMigrationCreatesExpectedTables() throws {
    let databaseURL = temporaryDatabaseURL()
    let appDatabase = try AppDatabase.open(at: databaseURL)
    let runner = MigrationRunner(migrations: [.initialSchema])

    let result = try runner.migrate(appDatabase)

    XCTAssertEqual(result.schemaVersion, 1)
    XCTAssertEqual(result.appliedMigrations.map(\.version), [1])
    XCTAssertTrue(try appDatabase.tableExists("schema_migrations"))
    XCTAssertTrue(try appDatabase.tableExists("session_windows"))
    XCTAssertTrue(try appDatabase.tableExists("snippets"))
    XCTAssertTrue(try appDatabase.tableExists("activity_events"))
    XCTAssertTrue(try appDatabase.tableExists("github_cache"))
  }

  func testMigrationRunsOnlyOnce() throws {
    let databaseURL = temporaryDatabaseURL()
    let appDatabase = try AppDatabase.open(at: databaseURL)
    let runner = MigrationRunner(migrations: [.initialSchema])

    _ = try runner.migrate(appDatabase)
    let secondResult = try runner.migrate(appDatabase)

    XCTAssertEqual(secondResult.schemaVersion, 1)
    XCTAssertEqual(secondResult.appliedMigrations, [])
  }

  private func temporaryDatabaseURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
  }
}
