import XCTest

@testable import Ibudo
@testable import IbudoStorage

final class StorageLaunchBootstrapTests: XCTestCase {
  func testSummaryDetailDoesNotExposeDatabasePath() {
    let summary = DatabaseSummary(
      databaseURL: URL(
        fileURLWithPath: "/Users/example/Library/Application Support/Ibudo/ibudo.sqlite"),
      schemaVersion: 1,
      appliedMigrationVersions: [1],
      pendingMigrationVersions: [],
      rowCounts: ["schema_migrations": 1, "session_windows": 0],
      recoveryState: .opened
    )

    let detail = StorageLaunchBootstrap.summaryDetail(summary)

    XCTAssertEqual(
      detail,
      "schema_version=1 applied_migrations=1 pending_migrations=0 tables=2"
    )
    XCTAssertFalse(detail.contains("/Users/example"))
    XCTAssertFalse(detail.contains("Application Support"))
  }

  func testFailureDetailDoesNotExposeDatabasePath() {
    let error = NSError(
      domain: "GRDB.DatabaseError",
      code: 14,
      userInfo: [
        NSLocalizedDescriptionKey:
          "unable to open /Users/example/Library/Application Support/Ibudo/ibudo.sqlite"
      ]
    )

    let detail = StorageLaunchBootstrap.failureDetail(error)

    XCTAssertEqual(detail, "error_domain=GRDB.DatabaseError error_code=14")
    XCTAssertFalse(detail.contains("/Users/example"))
    XCTAssertFalse(detail.contains("Application Support"))
  }
}
