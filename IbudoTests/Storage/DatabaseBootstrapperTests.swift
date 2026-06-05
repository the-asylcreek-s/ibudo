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

    XCTAssertEqual(result.schemaVersion, 3)
    XCTAssertEqual(result.appliedMigrations.map(\.version), [1, 2, 3])
    XCTAssertTrue(try result.database.tableExists("command_usage"))
  }

  func testDefaultBootstrapMigratesExistingInitialSchemaDatabaseToCommandUsage() throws {
    let databaseURL = temporaryDatabaseURL()
    let v1Database: AppDatabase = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: [.initialSchema]).migrate(v1Database)
    XCTAssertTrue(try v1Database.tableExists("activity_events"))
    XCTAssertFalse(try v1Database.tableExists("command_usage"))

    let bootstrapper = DatabaseBootstrapper(pathResolver: .testing(databaseURL: databaseURL))
    let result = try bootstrapper.bootstrap()

    XCTAssertEqual(result.schemaVersion, 3)
    XCTAssertEqual(result.appliedMigrations.map(\.version), [2, 3])
    XCTAssertTrue(try result.database.tableExists("command_usage"))
  }

  private func temporaryDatabaseURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
  }
}
