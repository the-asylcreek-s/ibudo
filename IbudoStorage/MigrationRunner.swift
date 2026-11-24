import Foundation
import GRDB

public struct NewerDatabaseSchemaError: LocalizedError {
  public var errorDescription: String? {
    "This database is from a newer version of Ibudo. Update Ibudo to open it."
  }
}

public struct MigrationRunner {
  private let migrations: [DatabaseMigration]

  public init(migrations: [DatabaseMigration]) {
    self.migrations = migrations.sorted { $0.version < $1.version }
  }

  func checkCompatibility(at databaseURL: URL) throws {
    var configuration = Configuration()
    configuration.readonly = true
    configuration.busyMode = .timeout(5)
    let queue = try DatabaseQueue(path: databaseURL.path, configuration: configuration)
    try queue.read { db in
      guard try db.tableExists("schema_migrations") else { return }
      let version = try Int.fetchOne(db, sql: "SELECT MAX(version) FROM schema_migrations") ?? 0
      try checkCompatibility(appliedVersion: version)
    }
  }

  public func migrate(_ database: AppDatabase) throws -> MigrationResult {
    var result: MigrationResult?
    try database.queue.inTransaction { db in
      let appliedVersions: Set<Int>
      if try db.tableExists("schema_migrations") {
        appliedVersions = Set(try Int.fetchAll(db, sql: "SELECT version FROM schema_migrations"))
        try checkCompatibility(appliedVersion: appliedVersions.max() ?? 0)
      } else {
        try db.execute(sql: Self.schemaMigrationsSQL)
        appliedVersions = []
      }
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

  private func checkCompatibility(appliedVersion: Int) throws {
    guard appliedVersion <= (migrations.last?.version ?? 0) else {
      throw NewerDatabaseSchemaError()
    }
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
