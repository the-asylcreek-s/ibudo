import Foundation

@testable import IbudoStorage

enum StorageTestFixture {
  static func migratedDatabase() throws -> AppDatabase {
    let databaseURL = temporaryDatabaseURL()
    let database = try AppDatabase.open(at: databaseURL)
    _ = try MigrationRunner(migrations: [
      .initialSchema, .commandUsageSchema, .activityEventsSchema,
    ]).migrate(database)
    return database
  }

  static func temporaryDatabaseURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
  }

  static func temporaryDirectoryURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
  }
}
