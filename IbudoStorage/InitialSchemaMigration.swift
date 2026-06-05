import Foundation

public extension DatabaseMigration {
  static let initialSchema = DatabaseMigration(
    version: 1,
    identifier: "001_initial_schema",
    statements: [
      """
      CREATE TABLE IF NOT EXISTS storage_recovery_events (
        id TEXT PRIMARY KEY,
        original_path TEXT NOT NULL,
        moved_path TEXT NOT NULL,
        reason TEXT NOT NULL,
        metadata_path TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS session_windows (
        id TEXT PRIMARY KEY,
        payload TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS session_workspace_tabs (
        id TEXT PRIMARY KEY,
        window_id TEXT NOT NULL,
        position INTEGER NOT NULL,
        payload TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS session_pane_tabs (
        id TEXT PRIMARY KEY,
        workspace_tab_id TEXT NOT NULL,
        position INTEGER NOT NULL,
        kind TEXT NOT NULL,
        payload TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS session_layout_snapshots (
        workspace_tab_id TEXT PRIMARY KEY,
        layout_version INTEGER NOT NULL,
        payload TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS snippets (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        body TEXT NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS activity_events (
        id TEXT PRIMARY KEY,
        domain TEXT NOT NULL,
        severity TEXT NOT NULL,
        message TEXT NOT NULL,
        payload TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS notification_records (
        id TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        payload TEXT NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS recent_locations (
        id TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        path TEXT NOT NULL,
        payload TEXT NOT NULL,
        last_used_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS git_repo_cache (
        repo_root TEXT PRIMARY KEY,
        payload TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS github_cache (
        cache_key TEXT PRIMARY KEY,
        payload TEXT NOT NULL,
        expires_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS file_tree_index (
        id TEXT PRIMARY KEY,
        root_path TEXT NOT NULL,
        payload TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS search_records (
        id TEXT PRIMARY KEY,
        scope TEXT NOT NULL,
        payload TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      "CREATE INDEX IF NOT EXISTS idx_session_workspace_tabs_window_position ON session_workspace_tabs (window_id, position)",
      "CREATE INDEX IF NOT EXISTS idx_session_pane_tabs_workspace_position ON session_pane_tabs (workspace_tab_id, position)",
      "CREATE INDEX IF NOT EXISTS idx_recent_locations_kind_used ON recent_locations (kind, last_used_at)",
      "CREATE INDEX IF NOT EXISTS idx_activity_events_created ON activity_events (created_at)"
    ]
  )

  static let commandUsageSchema = DatabaseMigration(
    version: 2,
    identifier: "002_command_usage_schema",
    statements: [
      """
      CREATE TABLE IF NOT EXISTS command_usage (
        action_id TEXT PRIMARY KEY,
        use_count INTEGER NOT NULL,
        last_used_at TEXT NOT NULL
      )
      """
    ]
  )
}
