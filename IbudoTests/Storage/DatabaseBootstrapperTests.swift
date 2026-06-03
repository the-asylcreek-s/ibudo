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

  private func temporaryDatabaseURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
  }
}
