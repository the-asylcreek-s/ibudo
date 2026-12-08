package storage

// The SQLite DDL emitted by the Swift v12 migration chain.
const hostSchemaV12 = `
CREATE TABLE schema_migrations (
  version INTEGER PRIMARY KEY,
  identifier TEXT NOT NULL,
  applied_at TEXT NOT NULL
);

CREATE TABLE storage_recovery_events (
  id TEXT PRIMARY KEY,
  original_path TEXT NOT NULL,
  moved_path TEXT NOT NULL,
  reason TEXT NOT NULL,
  metadata_path TEXT NOT NULL,
  created_at TEXT NOT NULL
);

CREATE TABLE session_windows (
  id TEXT PRIMARY KEY,
  payload TEXT NOT NULL,
  updated_at TEXT NOT NULL
, selected_workspace_id TEXT NOT NULL DEFAULT 'base');

CREATE TABLE session_workspace_tabs (
  id TEXT PRIMARY KEY,
  window_id TEXT NOT NULL,
  position INTEGER NOT NULL,
  payload TEXT NOT NULL,
  updated_at TEXT NOT NULL
, workspace_id TEXT NOT NULL DEFAULT 'base');

CREATE TABLE session_pane_tabs (
  id TEXT PRIMARY KEY,
  workspace_tab_id TEXT NOT NULL,
  position INTEGER NOT NULL,
  kind TEXT NOT NULL,
  payload TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE TABLE session_layout_snapshots (
  workspace_tab_id TEXT PRIMARY KEY,
  layout_version INTEGER NOT NULL,
  payload TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE TABLE snippets (
  id TEXT PRIMARY KEY,
  title TEXT NOT NULL,
  body TEXT NOT NULL,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE TABLE notification_records (
  id TEXT PRIMARY KEY,
  kind TEXT NOT NULL,
  payload TEXT NOT NULL,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE TABLE recent_locations (
  id TEXT PRIMARY KEY,
  kind TEXT NOT NULL,
  path TEXT NOT NULL,
  payload TEXT NOT NULL,
  last_used_at TEXT NOT NULL
);

CREATE TABLE git_repo_cache (
  repo_root TEXT PRIMARY KEY,
  payload TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE TABLE github_cache (
  cache_key TEXT PRIMARY KEY,
  payload TEXT NOT NULL,
  expires_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE INDEX idx_session_workspace_tabs_window_position ON session_workspace_tabs (window_id, position);

CREATE INDEX idx_session_pane_tabs_workspace_position ON session_pane_tabs (workspace_tab_id, position);

CREATE INDEX idx_recent_locations_kind_used ON recent_locations (kind, last_used_at);

CREATE TABLE command_usage (
  action_id TEXT PRIMARY KEY,
  use_count INTEGER NOT NULL,
  last_used_at TEXT NOT NULL
);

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
);

CREATE INDEX idx_activity_events_occurred_at ON activity_events (occurred_at);

CREATE INDEX idx_activity_events_category_occurred_at ON activity_events (category, occurred_at);

CREATE INDEX idx_activity_events_action_occurred_at ON activity_events (action_id, occurred_at);

CREATE INDEX idx_activity_events_pane_occurred_at ON activity_events (pane_id, occurred_at);

CREATE INDEX idx_activity_events_repo_occurred_at ON activity_events (repo_path, occurred_at);

CREATE TABLE session_workspaces (
  id TEXT PRIMARY KEY,
  window_id TEXT NOT NULL,
  position INTEGER NOT NULL,
  payload TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

CREATE INDEX idx_session_workspaces_window_position ON session_workspaces (window_id, position);

CREATE INDEX idx_session_workspace_tabs_workspace_position ON session_workspace_tabs (workspace_id, position);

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
);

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
);

CREATE INDEX idx_file_tree_index_root_path ON file_tree_index (workspace_id, workspace_tab_id, root_path);

CREATE INDEX idx_file_tree_index_status ON file_tree_index (status);

CREATE INDEX idx_file_tree_index_generation ON file_tree_index (workspace_id, workspace_tab_id, root_path, source_pane_content_id, root_generation, index_generation, content_revision);

CREATE INDEX idx_file_tree_index_updated_at ON file_tree_index (updated_at);

CREATE INDEX idx_search_records_root_path ON search_records (workspace_id, workspace_tab_id, root_path);

CREATE INDEX idx_search_records_root_query ON search_records (workspace_id, workspace_tab_id, root_path, source_pane_content_id, root_generation, index_generation, content_revision, normalized_name, normalized_relative_path);

CREATE INDEX idx_search_records_root_generation ON search_records (workspace_id, workspace_tab_id, root_path, source_pane_content_id, root_generation, index_generation, content_revision);

CREATE INDEX idx_search_records_root_hidden_noise ON search_records (workspace_id, workspace_tab_id, root_path, source_pane_content_id, root_generation, index_generation, content_revision, is_hidden, is_static_noise);

CREATE INDEX idx_search_records_updated_at ON search_records (updated_at);

CREATE TABLE ssh_profiles (
  id TEXT PRIMARY KEY NOT NULL,
  profile_revision INTEGER NOT NULL,
  display_name TEXT NOT NULL,
  address TEXT NOT NULL,
  username TEXT,
  port INTEGER,
  authentication_mode TEXT NOT NULL,
  identities_only TEXT,
  add_keys_to_agent TEXT,
  permit_local_command TEXT,
  local_command TEXT,
  is_favorite INTEGER NOT NULL,
  source_id TEXT,
  source_host_selector TEXT,
  source_declaration_start_line INTEGER,
  source_declaration_end_line INTEGER,
  source_kind TEXT,
  source_importer_version INTEGER,
  created_at REAL NOT NULL,
  updated_at REAL NOT NULL,
  last_successful_connection_at REAL
, last_launch_attempt_at REAL, proxy_command TEXT, connect_timeout INTEGER, strict_host_key_checking TEXT, user_known_hosts_file TEXT, log_level TEXT);

CREATE TABLE ssh_profile_identity_files (
  profile_id TEXT NOT NULL REFERENCES ssh_profiles(id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  path TEXT NOT NULL,
  PRIMARY KEY (profile_id, position)
);

CREATE TABLE ssh_profile_tags (
  profile_id TEXT NOT NULL REFERENCES ssh_profiles(id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  tag TEXT NOT NULL,
  PRIMARY KEY (profile_id, position)
);

CREATE TABLE "ssh_profile_credential_links_legacy_invalid" (
  profile_id TEXT NOT NULL REFERENCES ssh_profiles(id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  credential_id TEXT NOT NULL,
  PRIMARY KEY (profile_id, position)
);

CREATE TABLE ssh_profile_set_env (
  profile_id TEXT NOT NULL REFERENCES ssh_profiles(id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  name TEXT NOT NULL,
  value TEXT NOT NULL,
  PRIMARY KEY (profile_id, position)
);

CREATE TABLE ssh_profile_provenance_spans (
  profile_id TEXT NOT NULL REFERENCES ssh_profiles(id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  source_id TEXT NOT NULL,
  start_line INTEGER NOT NULL,
  end_line INTEGER NOT NULL,
  PRIMARY KEY (profile_id, position)
);

CREATE TABLE ssh_credentials (
  id TEXT PRIMARY KEY NOT NULL CHECK (
    length(id) = 36 AND substr(id, 9, 1) = '-' AND substr(id, 14, 1) = '-'
    AND substr(id, 19, 1) = '-' AND substr(id, 24, 1) = '-'
    AND length(replace(id, '-', '')) = 32
    AND lower(replace(id, '-', '')) NOT GLOB '*[^0-9a-f]*'
  ),
  created_at REAL NOT NULL CHECK (
    typeof(created_at) IN ('real', 'integer')
    AND created_at > -1.7976931348623157e308
    AND created_at < 1.7976931348623157e308
  ),
  updated_at REAL NOT NULL CHECK (
    typeof(updated_at) IN ('real', 'integer')
    AND updated_at > -1.7976931348623157e308
    AND updated_at < 1.7976931348623157e308
    AND updated_at >= created_at
  )
);

CREATE TABLE ssh_profile_credential_links (
  profile_id TEXT NOT NULL REFERENCES ssh_profiles(id) ON DELETE CASCADE,
  purpose TEXT NOT NULL CHECK (
    purpose IN ('login_password', 'private_key_passphrase', 'administrator_password')
  ),
  credential_id TEXT NOT NULL REFERENCES ssh_credentials(id) ON DELETE RESTRICT,
  PRIMARY KEY (profile_id, purpose)
);

CREATE TABLE ssh_credential_pending_deletions (
  credential_id TEXT PRIMARY KEY NOT NULL CHECK (
    length(credential_id) = 36
    AND substr(credential_id, 9, 1) = '-' AND substr(credential_id, 14, 1) = '-'
    AND substr(credential_id, 19, 1) = '-' AND substr(credential_id, 24, 1) = '-'
    AND length(replace(credential_id, '-', '')) = 32
    AND lower(replace(credential_id, '-', '')) NOT GLOB '*[^0-9a-f]*'
  ),
  created_at REAL NOT NULL CHECK (
    typeof(created_at) IN ('real', 'integer')
    AND created_at > -1.7976931348623157e308
    AND created_at < 1.7976931348623157e308
  )
);

CREATE TABLE session_reset_terminals (id TEXT PRIMARY KEY NOT NULL);
`

var hostV12MigrationIDs = [...]string{
	"001_initial_schema",
	"002_command_usage_schema",
	"003_activity_events_schema",
	"004_workspace_session_schema",
	"005_file_search_index_schema",
	"006_file_search_index_membership_invalidation",
	"007_ssh_profiles",
	"008_ssh_profile_launch_attempt",
	"009_ssh_credentials",
	"010_ssh_credential_fixed_policy_cleanup",
	"011_ssh_profile_transport_options",
	"session_reset_cleanup",
}
