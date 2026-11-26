import Foundation
import GRDB

/// The GUI app's own database, beside the server-owned `server.sqlite`.
public enum ClientDatabase {
  public static let fileName = "client.sqlite"

  public static func url(beside hostDatabaseURL: URL) -> URL {
    hostDatabaseURL.deletingLastPathComponent().appendingPathComponent(fileName)
  }

  public static func open(
    beside hostDatabaseURL: URL, hostGeneration: String? = nil, importLegacy: Bool = true,
    onRecovery: (URL) -> Void = { _ in }
  ) throws -> AppDatabase {
    let clientURL = url(beside: hostDatabaseURL)
    try FileManager.default.createDirectory(
      at: clientURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let (database, backupURL) = try openWithRecovery(at: clientURL)
    if let backupURL { onRecovery(backupURL) }
    do {
      if importLegacy { try importLegacyRows(from: hostDatabaseURL, into: database) }
      if let hostGeneration,
        FileSearchSnapshotCleanup.isComplete(
          databaseURL: clientURL, databaseGeneration: hostGeneration)
      {
        DatabaseBootstrapper.compactFileSearchStorage(database)
      }
      return database
    } catch {
      try? database.close()
      throw error
    }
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
    let database = try AppDatabase.open(at: url)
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
        + ["CREATE TABLE viewer_legacy_import (id INTEGER PRIMARY KEY CHECK (id = 1))"])
  ]

  private static func importLegacyRows(from hostURL: URL, into clientDatabase: AppDatabase) throws {
    try clientDatabase.queue.inTransaction(.immediate) { destination in
      if try Bool.fetchOne(destination, sql: "SELECT EXISTS (SELECT 1 FROM viewer_legacy_import)")
        == true
      {
        return .commit
      }

      var configuration = Configuration()
      configuration.readonly = true
      configuration.busyMode = .timeout(5)
      let host = try DatabaseQueue(path: hostURL.path, configuration: configuration)
      try host.read { source in
        guard try source.tableExists("command_usage"), try source.tableExists("github_cache") else {
          throw CocoaError(.fileReadCorruptFile)
        }
        try copyRows(
          in: "command_usage", columns: "action_id, use_count, last_used_at",
          from: source, into: destination)
        try copyRows(
          in: "github_cache", columns: "cache_key, payload, expires_at, updated_at",
          from: source, into: destination)
      }
      try destination.execute(sql: "INSERT INTO viewer_legacy_import (id) VALUES (1)")
      return .commit
    }
  }

  private static func copyRows(
    in table: String, columns: String, from source: Database, into destination: Database
  ) throws {
    let rows = try Row.fetchCursor(source, sql: "SELECT \(columns) FROM \(table)")
    let placeholders = columns.split(separator: ",").map { _ in "?" }.joined(separator: ", ")
    let insert = try destination.makeStatement(
      sql: "INSERT INTO \(table) (\(columns)) VALUES (\(placeholders))")
    while let row = try rows.next() {
      try insert.execute(
        arguments: StatementArguments((0..<row.count).map { row[$0] as DatabaseValue }))
    }
  }
}
