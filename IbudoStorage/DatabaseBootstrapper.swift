import Foundation
import GRDB
import OSLog

public struct DatabaseBootstrapper {
  private let pathResolver: DatabasePathResolver
  private let migrationRunner: MigrationRunner
  private let recovery: DatabaseRecovery

  public init(
    pathResolver: DatabasePathResolver = .production(),
    migrationRunner: MigrationRunner = MigrationRunner(
      migrations: DatabaseMigration.defaultMigrations),
    recovery: DatabaseRecovery = DatabaseRecovery()
  ) {
    self.pathResolver = pathResolver
    self.migrationRunner = migrationRunner
    self.recovery = recovery
  }

  public func bootstrap() throws -> DatabaseBootstrapResult {
    try pathResolver.createDatabaseDirectoryIfNeeded()
    let databaseURL = try pathResolver.databaseURL().standardizedFileURL.resolvingSymlinksInPath()
    let lease = try DatabaseAccessLease(databaseURL: databaseURL)
    defer { withExtendedLifetime(lease) {} }

    if !FileManager.default.fileExists(atPath: databaseURL.path) {
      for suffix in [".generation", ".readiness.json"] {
        let sidecar = URL(fileURLWithPath: databaseURL.path + suffix)
        if FileManager.default.fileExists(atPath: sidecar.path) {
          try FileManager.default.removeItem(at: sidecar)
        }
      }
    }

    do {
      return try openAndMigrate(databaseURL: databaseURL, recoveryState: .opened)
    } catch {
      guard recovery.canRecover(error) else {
        throw error
      }

      let readinessURL = URL(fileURLWithPath: databaseURL.path + ".readiness.json")
      if FileManager.default.fileExists(atPath: readinessURL.path) {
        try FileManager.default.removeItem(at: readinessURL)
      }
      let record = try recovery.moveAside(
        databaseURL: databaseURL,
        reason: String(describing: error)
      )
      let result = try openAndMigrate(databaseURL: databaseURL, recoveryState: .recovered(record))
      try recordRecovery(record, in: result.database)

      return result
    }
  }

  private func openAndMigrate(
    databaseURL: URL,
    recoveryState: DatabaseRecoveryState
  ) throws -> DatabaseBootstrapResult {
    let database = try AppDatabase.open(at: databaseURL)
    let migrationResult: MigrationResult
    do {
      migrationResult = try migrationRunner.migrate(database)
    } catch {
      try? database.close()
      throw error
    }

    let generationURL = URL(fileURLWithPath: databaseURL.path + ".generation")
    let existingGeneration = try? String(contentsOf: generationURL, encoding: .utf8)
    let generation: String
    if case .opened = recoveryState,
      let existingGeneration, UUID(uuidString: existingGeneration) != nil
    {
      generation = existingGeneration
    } else {
      generation = UUID().uuidString
      try Data(generation.utf8).write(to: generationURL, options: .atomic)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: generationURL.path)
    }

    if FileSearchSnapshotCleanup.isComplete(databaseURL: databaseURL, databaseGeneration: generation) {
      Self.compactFileSearchStorageInBackground(database)
    }

    return DatabaseBootstrapResult(
      database: database,
      databaseURL: databaseURL,
      databaseGeneration: generation,
      schemaVersion: migrationResult.schemaVersion,
      appliedMigrations: migrationResult.appliedMigrations,
      pendingMigrations: migrationResult.pendingMigrations,
      recoveryState: recoveryState
    )
  }

  /// VACUUM rewrites the whole file, so it must not hold up launch. The returned task is for tests.
  @discardableResult
  static func compactFileSearchStorageInBackground(_ database: AppDatabase) -> Task<Void, Never> {
    Task.detached(priority: .background) {
      compactFileSearchStorage(database)
    }
  }

  static func compactFileSearchStorage(_ database: AppDatabase) {
    do {
      try database.queue.writeWithoutTransaction { db in
        let freePages = try Int.fetchOne(db, sql: "PRAGMA freelist_count") ?? 0
        let pageCount = try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0
        let pageSize = try Int.fetchOne(db, sql: "PRAGMA page_size") ?? 0
        // A successful rebuild clears the freelist. If it fails, the next launch can retry.
        if Self.shouldVacuum(pageCount: pageCount, freePages: freePages, pageSize: pageSize) {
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

  private func recordRecovery(_ record: DatabaseRecoveryRecord, in database: AppDatabase) throws {
    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO storage_recovery_events (
            id,
            original_path,
            moved_path,
            reason,
            metadata_path,
            created_at
          )
          VALUES (?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          record.movedDatabaseURL.deletingPathExtension().lastPathComponent,
          record.originalDatabaseURL.path,
          record.movedDatabaseURL.path,
          record.reason,
          record.metadataURL.path,
          Self.timestamp(record.createdAt),
        ]
      )
    }
  }

  private static func timestamp(_ date: Date) -> String {
    ISO8601DateFormatter().string(from: date)
  }
}
