import Foundation
import GRDB
import OSLog

/// The GUI app's own database, beside the server-owned `server.sqlite`.
public enum ClientDatabase {
  public static let fileName = "client.sqlite"

  public static func url(beside hostDatabaseURL: URL) -> URL {
    hostDatabaseURL.deletingLastPathComponent().appendingPathComponent(fileName)
  }

  public static func open(
    beside hostDatabaseURL: URL,
    onRecovery: (URL) -> Void = { _ in }
  ) throws -> AppDatabase {
    let clientURL = url(beside: hostDatabaseURL)
    try FileManager.default.createDirectory(
      at: clientURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let (database, backupURL) = try openWithRecovery(at: clientURL)
    if let backupURL { onRecovery(backupURL) }
    // Obsolete marker from the removed file search cleanup; best-effort.
    try? FileManager.default.removeItem(atPath: clientURL.path + ".file-search-backlog-v1")
    compactStorageInBackground(database)
    return database
  }

  /// VACUUM rewrites the whole file, so it must not hold up launch. The returned task is for tests.
  @discardableResult
  static func compactStorageInBackground(_ database: AppDatabase) -> Task<Void, Never> {
    Task.detached(priority: .background) {
      compactStorage(database)
    }
  }

  static func compactStorage(_ database: AppDatabase) {
    do {
      try database.queue.writeWithoutTransaction { db in
        let freePages = try Int.fetchOne(db, sql: "PRAGMA freelist_count") ?? 0
        let pageCount = try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0
        let pageSize = try Int.fetchOne(db, sql: "PRAGMA page_size") ?? 0
        if shouldVacuum(pageCount: pageCount, freePages: freePages, pageSize: pageSize) {
          try db.execute(sql: "VACUUM")
        }
      }
    } catch {
      Logger(subsystem: "Ibudo", category: "Storage")
        .warning("Database compaction deferred: \(String(describing: error), privacy: .private)")
    }
  }

  static func shouldVacuum(pageCount: Int, freePages: Int, pageSize: Int) -> Bool {
    // A one-off VACUUM took about 7 seconds at 1 GB live. Cap how long it holds the writer.
    let maximumLiveBytes = 1024 * 1024 * 1024
    return freePages > pageCount / 2 && pageSize > 0
      && pageCount - freePages <= maximumLiveBytes / pageSize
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
    DatabaseMigration(
      version: 3, identifier: "file_search_persistence_removal",
      statements: ["DROP TABLE IF EXISTS search_records", "DROP TABLE IF EXISTS file_tree_index"]),
  ]
}
