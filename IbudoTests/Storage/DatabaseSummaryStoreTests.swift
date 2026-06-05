import XCTest

@testable import IbudoStorage

final class DatabaseSummaryStoreTests: XCTestCase {
  func testSummaryReportsSchemaVersionMigrationsAndRowCounts() throws {
    let databaseURL = temporaryDatabaseURL()
    let bootstrapper = DatabaseBootstrapper(
      pathResolver: .testing(databaseURL: databaseURL),
      migrationRunner: MigrationRunner(migrations: [.initialSchema, .commandUsageSchema])
    )
    let result = try bootstrapper.bootstrap()

    let summary = try DatabaseSummaryStore(database: result.database).summary(
      databaseURL: databaseURL,
      recoveryState: .opened,
      knownTables: DatabaseSummaryStore.defaultKnownTables
    )

    XCTAssertEqual(summary.databaseURL, databaseURL)
    XCTAssertEqual(summary.schemaVersion, 2)
    XCTAssertEqual(summary.appliedMigrationVersions, [1, 2])
    XCTAssertEqual(summary.pendingMigrationVersions, [])
    XCTAssertEqual(summary.rowCounts["schema_migrations"], 2)
    XCTAssertEqual(summary.rowCounts["session_windows"], 0)
  }

  private func temporaryDatabaseURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
  }
}
