import Foundation
import GRDB

public struct DatabaseSummary: Equatable, Sendable {
  public let databaseURL: URL
  public let schemaVersion: Int
  public let appliedMigrationVersions: [Int]
  public let pendingMigrationVersions: [Int]
  public let rowCounts: [String: Int]
  public let recoveryState: DatabaseRecoveryState
}

public struct DatabaseSummaryStore {
  public static let defaultKnownTables = [
    "schema_migrations",
    "storage_recovery_events",
    "session_windows",
    "session_workspaces",
    "session_workspace_tabs",
    "session_pane_tabs",
    "session_layout_snapshots",
    "snippets",
    "activity_events",
    "notification_records",
    "command_usage",
    "recent_locations",
    "git_repo_cache",
    "github_cache",
    "file_tree_index",
    "search_records",
  ]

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
