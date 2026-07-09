import Foundation

extension DatabaseMigration {
  public static let fileSearchIndexSchema = DatabaseMigration(
    version: 5,
    identifier: "005_file_search_index_schema",
    statements: [
      "DROP TABLE IF EXISTS file_tree_index",
      "DROP TABLE IF EXISTS search_records",
      """
      CREATE TABLE file_tree_index (
        root_path TEXT NOT NULL,
        workspace_id TEXT NOT NULL,
        workspace_tab_id TEXT NOT NULL,
        source_pane_content_id TEXT NOT NULL,
        root_generation INTEGER NOT NULL,
        index_generation INTEGER NOT NULL,
        content_revision INTEGER NOT NULL,
        status TEXT NOT NULL,
        failure_reason TEXT,
        unavailable_reason TEXT,
        summary_present INTEGER NOT NULL,
        indexed_count INTEGER NOT NULL,
        skipped_count INTEGER NOT NULL,
        limited_count INTEGER NOT NULL,
        max_depth_visited INTEGER NOT NULL,
        elapsed_milliseconds INTEGER NOT NULL,
        limit_reasons TEXT NOT NULL,
        stale_reason TEXT,
        updated_at TEXT NOT NULL,
        PRIMARY KEY (
          workspace_id,
          workspace_tab_id,
          root_path,
          source_pane_content_id,
          root_generation,
          index_generation,
          content_revision
        )
      )
      """,
      """
      CREATE TABLE search_records (
        id TEXT NOT NULL,
        root_path TEXT NOT NULL,
        workspace_id TEXT NOT NULL,
        workspace_tab_id TEXT NOT NULL,
        source_pane_content_id TEXT NOT NULL,
        root_generation INTEGER NOT NULL,
        index_generation INTEGER NOT NULL,
        content_revision INTEGER NOT NULL,
        absolute_path TEXT NOT NULL,
        relative_path TEXT NOT NULL,
        basename TEXT NOT NULL,
        kind TEXT NOT NULL,
        byte_size INTEGER,
        modification_date TEXT,
        is_hidden INTEGER NOT NULL,
        is_static_noise INTEGER NOT NULL,
        normalized_name TEXT NOT NULL,
        normalized_relative_path TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        PRIMARY KEY (
          workspace_id,
          workspace_tab_id,
          root_path,
          source_pane_content_id,
          root_generation,
          index_generation,
          content_revision,
          id
        )
      )
      """,
      "CREATE INDEX idx_file_tree_index_root_path ON file_tree_index (workspace_id, workspace_tab_id, root_path)",
      "CREATE INDEX idx_file_tree_index_status ON file_tree_index (status)",
      "CREATE INDEX idx_file_tree_index_generation ON file_tree_index (workspace_id, workspace_tab_id, root_path, source_pane_content_id, root_generation, index_generation, content_revision)",
      "CREATE INDEX idx_file_tree_index_updated_at ON file_tree_index (updated_at)",
      "CREATE INDEX idx_search_records_root_path ON search_records (workspace_id, workspace_tab_id, root_path)",
      "CREATE INDEX idx_search_records_root_query ON search_records (workspace_id, workspace_tab_id, root_path, source_pane_content_id, root_generation, index_generation, content_revision, normalized_name, normalized_relative_path)",
      "CREATE INDEX idx_search_records_root_generation ON search_records (workspace_id, workspace_tab_id, root_path, source_pane_content_id, root_generation, index_generation, content_revision)",
      "CREATE INDEX idx_search_records_root_hidden_noise ON search_records (workspace_id, workspace_tab_id, root_path, source_pane_content_id, root_generation, index_generation, content_revision, is_hidden, is_static_noise)",
      "CREATE INDEX idx_search_records_updated_at ON search_records (updated_at)",
    ]
  )
}
