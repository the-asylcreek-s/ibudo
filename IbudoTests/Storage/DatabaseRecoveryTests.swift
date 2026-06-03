import XCTest
import GRDB

@testable import IbudoStorage

final class DatabaseRecoveryTests: XCTestCase {
  func testBootstrapMovesCorruptDatabaseAsideAndCreatesFreshDatabase() throws {
    let directoryURL = temporaryDirectoryURL()
    let databaseURL = directoryURL.appendingPathComponent("ibudo.sqlite")
    try FileManager.default.createDirectory(
      at: directoryURL,
      withIntermediateDirectories: true
    )
    try Data("not a sqlite database".utf8).write(to: databaseURL)

    let createdAt = Date(timeIntervalSince1970: 1_780_000_000)
    let bootstrapper = DatabaseBootstrapper(
      pathResolver: .testing(databaseURL: databaseURL),
      migrationRunner: MigrationRunner(migrations: [.initialSchema]),
      recovery: DatabaseRecovery(clock: { createdAt })
    )

    let result = try bootstrapper.bootstrap()

    guard case .recovered(let record) = result.recoveryState else {
      return XCTFail("Expected recovered bootstrap state")
    }

    XCTAssertEqual(record.originalDatabaseURL, databaseURL)
    XCTAssertEqual(record.createdAt, createdAt)
    XCTAssertTrue(FileManager.default.fileExists(atPath: record.movedDatabaseURL.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: record.metadataURL.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: databaseURL.path))
    XCTAssertTrue(try result.database.tableExists("schema_migrations"))
    XCTAssertEqual(try recoveryEventCount(in: result.database), 1)

    let metadataData = try Data(contentsOf: record.metadataURL)
    let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: metadataData) as? [String: Any])
    XCTAssertEqual(metadata["originalDatabasePath"] as? String, databaseURL.path)
    XCTAssertEqual(metadata["movedDatabasePath"] as? String, record.movedDatabaseURL.path)
  }

  private func temporaryDirectoryURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
  }

  private func recoveryEventCount(in database: AppDatabase) throws -> Int {
    try database.queue.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM storage_recovery_events") ?? 0
    }
  }
}
