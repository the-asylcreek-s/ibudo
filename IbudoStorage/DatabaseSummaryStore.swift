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
  private let knownTables: [String]

  public static let viewerTables = ["command_usage", "github_cache", "file_tree_index", "search_records"]

  public init(database: AppDatabase) {
    self.database = database
    knownTables = Self.defaultKnownTables
  }

  public init(clientDatabase: AppDatabase) {
    database = clientDatabase
    knownTables = Self.viewerTables
  }

  public func launchSummary() throws -> DatabaseSummary {
    try database.queue.read { db in
      let appliedMigrationVersions = try Int.fetchAll(
        db,
        sql: "SELECT version FROM schema_migrations ORDER BY version"
      )
      let tableCount = try knownTables.filter { try db.tableExists($0) }.count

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

  public func rowCounts() async throws -> [String: Int] {
    try await database.queue.read { db in try rowCounts(in: db) }
  }

  private func rowCounts(in db: Database) throws -> [String: Int] {
    var counts: [String: Int] = [:]

    for tableName in knownTables {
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
