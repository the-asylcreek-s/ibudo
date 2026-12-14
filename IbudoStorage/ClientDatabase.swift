import Foundation

/// The GUI app's own database, beside the server-owned `server.sqlite`.
public enum ClientDatabase {
  public static let fileName = "client.sqlite"

  public static func url(beside hostDatabaseURL: URL) -> URL {
    hostDatabaseURL.deletingLastPathComponent().appendingPathComponent(fileName)
  }

  public static func open(
    beside hostDatabaseURL: URL, hostGeneration: String? = nil,
    onRecovery: (URL) -> Void = { _ in }
  ) throws -> AppDatabase {
    let clientURL = url(beside: hostDatabaseURL)
    try FileManager.default.createDirectory(
      at: clientURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let (database, backupURL) = try openWithRecovery(at: clientURL)
    if let backupURL { onRecovery(backupURL) }
    if let hostGeneration,
      FileSearchSnapshotCleanup.isComplete(
        databaseURL: clientURL, databaseGeneration: hostGeneration)
    {
      DatabaseBootstrapper.compactFileSearchStorageInBackground(database)
    }
    return database
  }

  private static func openWithRecovery(at clientURL: URL) throws -> (AppDatabase, URL?) {
    let lease = try DatabaseAccessLease(databaseURL: clientURL)
    defer { withExtendedLifetime(lease) {} }

    do {
      return (try openAndMigrate(at: clientURL), nil)
    } catch let error where DatabaseRecovery().canRecover(error) {
      let timestamp = Int(Date().timeIntervalSince1970)
      let backupPath = clientURL.path + ".recovered-\(timestamp)-\(UUID().uuidString)"
      let fileManager = FileManager.default
      // Move SQLite sidecars first so a fresh database never opens with an old journal.
      for suffix in ["-wal", "-shm", "-journal"] where fileManager.fileExists(atPath: clientURL.path + suffix) {
        try fileManager.moveItem(atPath: clientURL.path + suffix, toPath: backupPath + suffix)
      }
      try fileManager.moveItem(atPath: clientURL.path, toPath: backupPath)
      return (try openAndMigrate(at: clientURL), URL(fileURLWithPath: backupPath))
    }
  }

  private static func openAndMigrate(at url: URL) throws -> AppDatabase {
    let database = try AppDatabase.open(at: url, usesWAL: true)
    do {
      _ = try MigrationRunner(migrations: migrations).migrate(database)
      return database
    } catch {
      try? database.close()
      throw error
    }
  }

  static let migrations = [
    DatabaseMigration(
      version: 1, identifier: "viewer_initial_schema",
      statements: DatabaseMigration.commandUsageSchema.statements
        + [DatabaseMigration.githubCacheTableSQL]
        + DatabaseMigration.fileSearchIndexSchema.statements
        + ["CREATE TABLE viewer_legacy_import (id INTEGER PRIMARY KEY CHECK (id = 1))"]),
    .actionUsageDailySchema,
  ]
}
