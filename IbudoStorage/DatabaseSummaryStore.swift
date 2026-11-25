import GRDB
import IbudoCore

public struct DatabaseSummary: Equatable, Sendable {
  public let schemaVersion: Int
  public let appliedMigrationVersions: [Int]
  public let pendingMigrationVersions: [Int]
  public let tableCount: Int
}

public struct DatabaseSummaryStore: Sendable {
  public static let defaultKnownTables = DatabaseDiagnosticsReport.knownTables

  private let database: AppDatabase

  public init(database: AppDatabase) {
    self.database = database
  }

  public func launchSummary() throws -> DatabaseSummary {
    try database.queue.read { db in
      let appliedMigrationVersions = try Int.fetchAll(
        db,
        sql: "SELECT version FROM schema_migrations ORDER BY version"
      )
      let tableCount = try Self.defaultKnownTables.filter { try db.tableExists($0) }.count

      return DatabaseSummary(
        schemaVersion: appliedMigrationVersions.max() ?? 0,
        appliedMigrationVersions: appliedMigrationVersions,
        pendingMigrationVersions: [],
        tableCount: tableCount
      )
    }
  }

  public func diagnostics(
    recoveryState: DatabaseRecoveryState,
    pendingMigrationVersions: [Int]? = nil
  ) async throws -> DatabaseDiagnosticsReport {
    try await database.queue.read { db in
      let versions = try Int.fetchAll(db, sql: "SELECT version FROM schema_migrations ORDER BY version")
      let recovery: DiagnosticDatabaseRecoveryState
      switch recoveryState {
      case .opened: recovery = .opened
      case .recovered: recovery = .recovered
      }
      return DatabaseDiagnosticsReport(
        schemaVersion: versions.max() ?? 0,
        appliedMigrationVersions: versions,
        pendingMigrationVersions: pendingMigrationVersions,
        rowCounts: try rowCounts(in: db),
        recoveryState: recovery)
    }
  }

  private func rowCounts(in db: Database) throws -> [String: Int] {
    var counts: [String: Int] = [:]

    for tableName in Self.defaultKnownTables {
      guard try db.tableExists(tableName) else {
        continue
      }

      counts[tableName] =
        try Int.fetchOne(
          db,
          sql: "SELECT COUNT(*) FROM \(tableName)"
        ) ?? 0
    }

    return counts
  }
}
