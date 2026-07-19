import Foundation
import GRDB

public struct MigrationRunner {
  private let migrations: [DatabaseMigration]

  public init(migrations: [DatabaseMigration]) {
    self.migrations = migrations.sorted { $0.version < $1.version }
  }

  public func migrate(_ database: AppDatabase) throws -> MigrationResult {
    var result: MigrationResult?
    try database.queue.inTransaction { db in
      try db.execute(sql: Self.schemaMigrationsSQL)

      let appliedVersions = Set(
        try Int.fetchAll(
          db,
          sql: "SELECT version FROM schema_migrations"
        ))
      let pendingMigrations = migrations.filter { !appliedVersions.contains($0.version) }

      for migration in pendingMigrations {
        for statement in migration.statements {
          try db.execute(sql: statement)
        }
        for conditional in migration.conditionalStatements {
          guard
            try db.columns(in: conditional.table).contains(where: {
              $0.name == conditional.column
            })
          else { continue }
          try db.execute(sql: conditional.statement)
        }

        try db.execute(
          sql: """
            INSERT INTO schema_migrations (version, identifier, applied_at)
            VALUES (?, ?, ?)
            """,
          arguments: [migration.version, migration.identifier, Self.timestamp()]
        )
      }

      let schemaVersion =
        try Int.fetchOne(
          db,
          sql: "SELECT COALESCE(MAX(version), 0) FROM schema_migrations"
        ) ?? 0

      result = MigrationResult(
        schemaVersion: schemaVersion,
        appliedMigrations: pendingMigrations,
        pendingMigrations: []
      )
      return .commit
    }
    return result ?? MigrationResult(schemaVersion: 0, appliedMigrations: [], pendingMigrations: [])
  }

  private static let schemaMigrationsSQL = """
    CREATE TABLE IF NOT EXISTS schema_migrations (
      version INTEGER PRIMARY KEY,
      identifier TEXT NOT NULL,
      applied_at TEXT NOT NULL
    )
    """

  private static func timestamp() -> String {
    ISO8601DateFormatter().string(from: Date())
  }
}
