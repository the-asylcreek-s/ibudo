import Foundation
import GRDB
import Testing

@testable import IbudoStorage

@Suite("DatabaseRecovery")
struct DatabaseRecoverySwiftPMTests {
  @Test
  func bootstrapMovesCorruptDatabaseAsideAndCreatesFreshDatabase() throws {
    let directoryURL = StorageTestFixture.temporaryDirectoryURL()
    let databaseURL = directoryURL.appendingPathComponent("server.sqlite")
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
      Issue.record("Expected recovered bootstrap state")
      return
    }

    #expect(record.originalDatabaseURL == databaseURL)
    #expect(record.createdAt == createdAt)
    #expect(FileManager.default.fileExists(atPath: record.movedDatabaseURL.path))
    #expect(FileManager.default.fileExists(atPath: record.metadataURL.path))
    #expect(FileManager.default.fileExists(atPath: databaseURL.path))
    #expect(try result.database.tableExists("schema_migrations"))
    #expect(try recoveryEventCount(in: result.database) == 1)

    let metadataData = try Data(contentsOf: record.metadataURL)
    let metadata = try #require(JSONSerialization.jsonObject(with: metadataData) as? [String: Any])
    #expect(metadata["originalDatabasePath"] as? String == databaseURL.path)
    #expect(metadata["movedDatabasePath"] as? String == record.movedDatabaseURL.path)
  }

  private func recoveryEventCount(in database: AppDatabase) throws -> Int {
    try database.queue.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM storage_recovery_events") ?? 0
    }
  }
}
