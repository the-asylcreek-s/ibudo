import GRDB
import Testing

@testable import IbudoStorage

@Suite("FileSearchIndexMigration")
struct FileSearchIndexMigrationSwiftPMTests {
  @Test
  func defaultMigrationsAppendVersionFiveAfterWorkspaceSessionSchema() {
    #expect(DatabaseMigration.defaultMigrations.map(\.version) == [1, 2, 3, 4, 5])
    #expect(DatabaseMigration.defaultMigrations.map(\.identifier).last == "005_file_search_index_schema")
  }

  @Test
  func migrationReplacesOnlyFileSearchDerivedTables() throws {
    let database = try AppDatabase.open(at: StorageTestFixture.temporaryDatabaseURL())
    _ = try MigrationRunner(migrations: [
      .initialSchema,
      .commandUsageSchema,
      .activityEventsSchema,
      .workspaceSessionSchema,
    ]).migrate(database)
    try seedLegacyRows(database)

    let before = try rowCounts(in: database)
    _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
    let after = try rowCounts(in: database)

    for tableName in [
      "session_windows",
      "session_workspaces",
      "session_workspace_tabs",
      "snippets",
      "activity_events",
      "command_usage",
      "recent_locations",
      "git_repo_cache",
      "github_cache",
    ] {
      #expect(after[tableName] == before[tableName])
    }

    #expect(after["file_tree_index"] == 0)
    #expect(after["search_records"] == 0)
    #expect(try columns(in: database, tableName: "file_tree_index").contains("status"))
    #expect(try columns(in: database, tableName: "file_tree_index").contains("summary_present"))
    #expect(try columns(in: database, tableName: "search_records").contains("normalized_relative_path"))
    #expect(try primaryKeyColumns(in: database, tableName: "file_tree_index") == [
      "workspace_id",
      "workspace_tab_id",
      "root_path",
      "source_pane_content_id",
      "root_generation",
      "index_generation",
      "content_revision",
    ])
    #expect(try primaryKeyColumns(in: database, tableName: "search_records") == [
      "workspace_id",
      "workspace_tab_id",
      "root_path",
      "source_pane_content_id",
      "root_generation",
      "index_generation",
      "content_revision",
      "id",
    ])
    #expect(try indexes(in: database, tableName: "file_tree_index").contains("idx_file_tree_index_root_path"))
    #expect(try indexes(in: database, tableName: "search_records").contains("idx_search_records_root_query"))
  }

  private func seedLegacyRows(_ database: AppDatabase) throws {
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO session_windows (id, payload, updated_at) VALUES (?, ?, ?)",
        arguments: ["window-1", "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: """
          INSERT INTO session_workspaces (id, window_id, position, payload, updated_at)
          VALUES (?, ?, ?, ?, ?)
          """,
        arguments: ["workspace-1", "window-1", 0, "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: """
          INSERT INTO session_workspace_tabs (id, window_id, workspace_id, position, payload, updated_at)
          VALUES (?, ?, ?, ?, ?, ?)
          """,
        arguments: ["tab-1", "window-1", "workspace-1", 0, "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO snippets (id, title, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        arguments: ["snippet-1", "Snippet", "Body", "2026-01-01T00:00:00Z", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: """
          INSERT INTO activity_events (
            id, occurred_at, category, event_type, severity, status, summary, metadata, attention_state
          ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          "event-1", "2026-01-01T00:00:00Z", "system", "system.test", "info",
          "succeeded", "Preserved", "{}", "none",
        ]
      )
      try db.execute(
        sql: "INSERT INTO command_usage (action_id, use_count, last_used_at) VALUES (?, ?, ?)",
        arguments: ["diagnostics.copy_action_context", 1, "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO recent_locations (id, kind, path, payload, last_used_at) VALUES (?, ?, ?, ?, ?)",
        arguments: ["recent-1", "directory", "/repo", "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO git_repo_cache (repo_root, payload, updated_at) VALUES (?, ?, ?)",
        arguments: ["/repo", "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO github_cache (cache_key, payload, expires_at, updated_at) VALUES (?, ?, ?, ?)",
        arguments: ["gh-1", "{}", "2026-01-02T00:00:00Z", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO file_tree_index (id, root_path, payload, updated_at) VALUES (?, ?, ?, ?)",
        arguments: ["tree-1", "/repo", "{}", "2026-01-01T00:00:00Z"]
      )
      try db.execute(
        sql: "INSERT INTO search_records (id, scope, payload, updated_at) VALUES (?, ?, ?, ?)",
        arguments: ["search-1", "repo", "{}", "2026-01-01T00:00:00Z"]
      )
    }
  }

  private func rowCounts(in database: AppDatabase) throws -> [String: Int] {
    try database.queue.read { db in
      var counts: [String: Int] = [:]
      for tableName in DatabaseSummaryStore.defaultKnownTables {
        guard try db.tableExists(tableName) else {
          continue
        }
        counts[tableName] = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(tableName)") ?? 0
      }
      return counts
    }
  }

  private func columns(in database: AppDatabase, tableName: String) throws -> [String] {
    try database.queue.read { db in
      try Row.fetchAll(db, sql: "PRAGMA table_info(\(tableName))").compactMap {
        $0["name"] as String?
      }
    }
  }

  private func indexes(in database: AppDatabase, tableName: String) throws -> [String] {
    try database.queue.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT name FROM sqlite_master
          WHERE type = 'index' AND tbl_name = ?
          ORDER BY name
          """,
        arguments: [tableName]
      )
    }
  }

  private func primaryKeyColumns(in database: AppDatabase, tableName: String) throws -> [String] {
    try database.queue.read { db in
      try Row.fetchAll(db, sql: "PRAGMA table_info(\(tableName))")
        .filter { ($0["pk"] as Int? ?? 0) > 0 }
        .sorted {
          let left: Int = $0["pk"]
          let right: Int = $1["pk"]
          return left < right
        }
        .compactMap { $0["name"] as String? }
    }
  }
}
