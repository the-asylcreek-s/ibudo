import GRDB
import XCTest

@testable import IbudoStorage

final class DatabaseBootstrapperTests: XCTestCase {
  func testBootstrapCreatesDatabaseAndRunsMigrations() throws {
    let databaseURL = temporaryDatabaseURL()
    let bootstrapper = DatabaseBootstrapper(
      pathResolver: .testing(databaseURL: databaseURL),
      migrationRunner: MigrationRunner(migrations: [.initialSchema])
    )

    let result = try bootstrapper.bootstrap()

    XCTAssertTrue(FileManager.default.fileExists(atPath: databaseURL.path))
    XCTAssertEqual(result.databaseURL, databaseURL)
    XCTAssertEqual(result.schemaVersion, 1)
    XCTAssertEqual(result.recoveryState, .opened)
  }

  func testDefaultBootstrapAppliesCommandUsageMigration() throws {
    let databaseURL = temporaryDatabaseURL()
    let bootstrapper = DatabaseBootstrapper(pathResolver: .testing(databaseURL: databaseURL))

    let result = try bootstrapper.bootstrap()

    XCTAssertEqual(result.schemaVersion, 2)
    XCTAssertEqual(result.appliedMigrations.map(\.version), [1, 2])
    XCTAssertTrue(try result.database.tableExists("command_usage"))
  }

  func testDefaultBootstrapMigratesExistingInitialSchemaDatabaseToCommandUsage() throws {
    let databaseURL = temporaryDatabaseURL()
    var database: AppDatabase? = try AppDatabase.open(at: databaseURL)
    try database?.queue.write { db in
      try db.execute(
        sql: """
          CREATE TABLE schema_migrations (
            version INTEGER PRIMARY KEY,
            identifier TEXT NOT NULL,
            applied_at TEXT NOT NULL
          )
          """)
      try db.execute(
        sql: "INSERT INTO schema_migrations (version, identifier, applied_at) VALUES (?, ?, ?)",
        arguments: [1, "001_initial_schema", "2026-06-04T00:00:00Z"]
      )
    }
    XCTAssertFalse(try XCTUnwrap(database).tableExists("command_usage"))
    database = nil

    let bootstrapper = DatabaseBootstrapper(pathResolver: .testing(databaseURL: databaseURL))
    let result = try bootstrapper.bootstrap()

    XCTAssertEqual(result.schemaVersion, 2)
    XCTAssertEqual(result.appliedMigrations.map(\.version), [2])
    XCTAssertTrue(try result.database.tableExists("command_usage"))
  }

  private func temporaryDatabaseURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
  }
}
