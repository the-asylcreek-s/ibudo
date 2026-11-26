import Foundation

extension DatabaseMigration {
  public static let initialSchema = DatabaseMigration(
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
      githubCacheTableSQL,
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
      "CREATE INDEX IF NOT EXISTS idx_activity_events_created ON activity_events (created_at)",
    ]
  )

  static let githubCacheTableSQL = """
      CREATE TABLE IF NOT EXISTS github_cache (
        cache_key TEXT PRIMARY KEY,
        payload TEXT NOT NULL,
        expires_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """

  public static let commandUsageSchema = DatabaseMigration(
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

  public static let activityEventsSchema = DatabaseMigration(
    version: 3,
    identifier: "003_activity_events_schema",
    statements: [
      "ALTER TABLE activity_events RENAME TO activity_events_legacy",
      """
      CREATE TABLE activity_events (
        id TEXT PRIMARY KEY,
        occurred_at TEXT NOT NULL,
        category TEXT NOT NULL,
        event_type TEXT NOT NULL,
        severity TEXT NOT NULL,
        status TEXT NOT NULL,
        summary TEXT NOT NULL,
        message TEXT,
        action_id TEXT,
        diagnostic_code TEXT,
        recovery TEXT,
        duration_ms INTEGER,
        attention_state TEXT NOT NULL,
        workspace_id TEXT,
        workspace_tab_id TEXT,
        pane_id TEXT,
        pane_index_at_creation INTEGER,
        pane_kind TEXT,
        pane_title TEXT,
        cwd TEXT,
        repo_path TEXT,
        host_alias TEXT,
        remote_context TEXT,
        scope_type TEXT,
        scope_id TEXT,
        metadata TEXT NOT NULL,
        trace_id TEXT,
        span_id TEXT
      )
      """,
      """
      INSERT INTO activity_events (
        id,
        occurred_at,
        category,
        event_type,
        severity,
        status,
        summary,
        diagnostic_code,
        metadata,
        attention_state
      )
      SELECT
        id,
        created_at,
        domain,
        'legacy.activity_event',
        severity,
        CASE
          WHEN severity IN ('warning', 'error', 'fatal') THEN 'failed'
          ELSE 'succeeded'
        END,
        message,
        'legacy_metadata_replaced',
        '{}',
        'none'
      FROM activity_events_legacy
      """,
      "DROP TABLE activity_events_legacy",
      "CREATE INDEX idx_activity_events_occurred_at ON activity_events (occurred_at)",
      "CREATE INDEX idx_activity_events_category_occurred_at ON activity_events (category, occurred_at)",
      "CREATE INDEX idx_activity_events_action_occurred_at ON activity_events (action_id, occurred_at)",
      "CREATE INDEX idx_activity_events_pane_occurred_at ON activity_events (pane_id, occurred_at)",
      "CREATE INDEX idx_activity_events_repo_occurred_at ON activity_events (repo_path, occurred_at)",
    ]
  )

  public static let workspaceSessionSchema = DatabaseMigration(
    version: 4,
    identifier: "004_workspace_session_schema",
    statements: [
      "ALTER TABLE session_windows ADD COLUMN selected_workspace_id TEXT NOT NULL DEFAULT 'base'",
      "ALTER TABLE session_workspace_tabs ADD COLUMN workspace_id TEXT NOT NULL DEFAULT 'base'",
      """
      CREATE TABLE IF NOT EXISTS session_workspaces (
        id TEXT PRIMARY KEY,
        window_id TEXT NOT NULL,
        position INTEGER NOT NULL,
        payload TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
      """,
      """
      INSERT INTO session_workspaces (id, window_id, position, payload, updated_at)
      SELECT
        'base',
        legacy.window_id,
        0,
        json_object(
          'version', 1,
          'workspaceID', 'base',
          'name', 'base',
          'isDefault', json('true'),
          'selectedWorkspaceTabID', legacy.selected_tab_id,
          'createdAt', legacy.updated_at,
          'updatedAt', legacy.updated_at
        ),
        legacy.updated_at
      FROM (
        SELECT
          session_windows.id AS window_id,
          (
            COALESCE(
            (
              SELECT session_workspace_tabs.id
              FROM session_workspace_tabs
              WHERE session_workspace_tabs.window_id = session_windows.id
                AND session_workspace_tabs.id = CASE
                  WHEN json_valid(session_windows.payload) THEN json_extract(
                    session_windows.payload,
                    '$.selectedWorkspaceTabID'
                  )
                  ELSE NULL
                END
              ORDER BY session_workspace_tabs.position ASC, session_workspace_tabs.id ASC
              LIMIT 1
            ),
            (
              SELECT session_workspace_tabs.id
              FROM session_workspace_tabs
              WHERE session_workspace_tabs.window_id = session_windows.id
              ORDER BY session_workspace_tabs.position ASC, session_workspace_tabs.id ASC
              LIMIT 1
            )
          )) AS selected_tab_id,
          MAX(
            session_windows.updated_at,
            COALESCE(
              (
                SELECT MAX(session_workspace_tabs.updated_at)
                FROM session_workspace_tabs
                WHERE session_workspace_tabs.window_id = session_windows.id
              ),
              session_windows.updated_at
            )
          ) AS updated_at
        FROM session_windows
        ORDER BY session_windows.id ASC
        LIMIT 1
      ) AS legacy
      """,
      "CREATE INDEX IF NOT EXISTS idx_session_workspaces_window_position ON session_workspaces (window_id, position)",
      "CREATE INDEX IF NOT EXISTS idx_session_workspace_tabs_workspace_position ON session_workspace_tabs (workspace_id, position)",
    ]
  )
}
