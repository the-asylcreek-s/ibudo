import Foundation
import GRDB
import IbudoCore

public struct DatabaseSummary: Equatable, Sendable {
  public let databaseURL: URL
  public let schemaVersion: Int
  public let appliedMigrationVersions: [Int]
  public let pendingMigrationVersions: [Int]
  public let rowCounts: [String: Int]
  public let recoveryState: DatabaseRecoveryState
}

public struct DatabaseSummaryStore: Sendable {
  public static let defaultKnownTables = DatabaseDiagnosticsReport.knownTables

  private let database: AppDatabase

  public init(database: AppDatabase) {
    self.database = database
  }

  public func summary(
    databaseURL: URL,
    recoveryState: DatabaseRecoveryState,
    knownTables: [String] = Self.defaultKnownTables
  ) throws -> DatabaseSummary {
    try database.queue.read { db in
      let appliedMigrationVersions = try Int.fetchAll(
        db,
        sql: "SELECT version FROM schema_migrations ORDER BY version"
      )
      let rowCounts = try rowCounts(in: db, knownTables: knownTables)

      return DatabaseSummary(
        databaseURL: databaseURL,
        schemaVersion: appliedMigrationVersions.max() ?? 0,
        appliedMigrationVersions: appliedMigrationVersions,
        pendingMigrationVersions: [],
        rowCounts: rowCounts,
        recoveryState: recoveryState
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
        rowCounts: try rowCounts(in: db, knownTables: Self.defaultKnownTables),
        recoveryState: recovery)
    }
  }

  private func rowCounts(in db: Database, knownTables: [String]) throws -> [String: Int] {
    var counts: [String: Int] = [:]

    for tableName in knownTables where isKnownTableName(tableName) {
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

  private func isKnownTableName(_ tableName: String) -> Bool {
    Self.defaultKnownTables.contains(tableName)
  }
}
