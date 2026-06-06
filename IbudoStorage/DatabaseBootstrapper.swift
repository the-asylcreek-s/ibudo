import Foundation
import GRDB

public struct DatabaseBootstrapper {
  private let pathResolver: DatabasePathResolver
  private let migrationRunner: MigrationRunner
  private let recovery: DatabaseRecovery

  public init(
    pathResolver: DatabasePathResolver = .production(),
    migrationRunner: MigrationRunner = MigrationRunner(migrations: [
      .initialSchema, .commandUsageSchema, .activityEventsSchema,
    ]),
    recovery: DatabaseRecovery = DatabaseRecovery()
  ) {
    self.pathResolver = pathResolver
    self.migrationRunner = migrationRunner
    self.recovery = recovery
  }

  public func bootstrap() throws -> DatabaseBootstrapResult {
    try pathResolver.createDatabaseDirectoryIfNeeded()
    let databaseURL = try pathResolver.databaseURL()

    do {
      return try openAndMigrate(databaseURL: databaseURL, recoveryState: .opened)
    } catch {
      guard recovery.canRecover(error) else {
        throw error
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
    let migrationResult = try migrationRunner.migrate(database)

    return DatabaseBootstrapResult(
      database: database,
      databaseURL: databaseURL,
      schemaVersion: migrationResult.schemaVersion,
      appliedMigrations: migrationResult.appliedMigrations,
      pendingMigrations: migrationResult.pendingMigrations,
      recoveryState: recoveryState
    )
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
