# Data Model And Storage Architecture

> **Updated 2026-12-23:** The server owns `server.sqlite`: it creates, migrates and
> writes it with Go `database/sql`. The app opens only `client.sqlite`, with GRDB.
>
> - `client.sqlite` holds command usage, action usage counts and the GitHub cache. It no
>   longer holds file search indexes.
> - Server schema v15 dropped `command_usage`, `github_cache`, `recent_locations`,
>   `git_repo_cache`, `file_tree_index` and `search_records`. `command_usage` and
>   `github_cache` remain in `client.sqlite`.
> - `composer_sent_messages` was never built.
> - The server handles snippets and activity events. Of the stores listed below, only
>   `CommandUsageStore` and `GitHubCacheStore` exist in the app.

Status: agreed.

- SQLite owns app-managed state.
- TOML owns human-editable app config.
- JSONC owns human-editable keymaps.
- Keychain owns secrets.
- Session restore lives in SQLite.
- Bonsplit layout trees are stored as versioned JSON blobs inside SQLite.
- SQLite access uses GRDB.
- Activity events live in SQLite.
- Verbose runtime logs live outside SQLite.

Storage split:

| Storage | Path | Owns |
| --- | --- | --- |
| TOML | `~/.config/ibudo/config.toml` | App preferences and settings. |
| JSONC | `~/.config/ibudo/keymap.jsonc` | Keymaps. |
| Server SQLite | `~/Library/Application Support/Ibudo/server.sqlite` | Host state, history, snippets, and session restore. |
| Client SQLite | `~/Library/Application Support/Ibudo/client.sqlite` | Command usage, GitHub cache, and file search indexes. |
| Keychain | system keychain | Secrets and tokens. |
| OSLog/files | system/app log locations | Verbose runtime logs and traces. |

SQLite tables:

| Table | Purpose |
| --- | --- |
| `schema_migrations` | Applied migration tracking. |
| `session_windows` | Window frame, active workspace tab, sidebar/drawer visibility. |
| `session_workspace_tabs` | Workspace tab id, index, custom title, active pane tab. |
| `session_pane_tabs` | Pane tab id, index, kind, cwd/context, title metadata. |
| `session_layout_snapshots` | Versioned Bonsplit layout JSON blob per workspace tab. |
| `snippets` | Reusable text blocks. |
| `composer_sent_messages` | Last sent composer messages. |
| `activity_events` | User/debug-visible app events. |
| `command_usage` | Command palette ranking and recent use. |
| `recent_locations` | Recent local dirs, remote locations, and repos. |
| `git_repo_cache` | Per-repo Git cache. |
| `github_cache` | GitHub PR/check metadata from `gh`. |
| `file_tree_index` | Rebuildable file tree filter/search index. Dropped from `client.sqlite` in migration v3; the Go owner supplies the local index. |
| `search_records` | Rebuildable merged search records. Dropped from `client.sqlite` in migration v3. |

Session restore:

| Data | Storage |
| --- | --- |
| Window metadata | SQLite rows. |
| Workspace tab metadata | SQLite rows. |
| Pane tab metadata | SQLite rows. |
| Bonsplit layout tree | Versioned JSON blob in SQLite. |

Session restore rules:

- Runtime pane/tab indexes stay stable during a session.
- Restored pane/tab indexes are compacted.
- Only open panes are restored.
- Restored terminal/SSH panes launch fresh sessions.
- Restore uses saved `effective_cwd`.
- Running processes are not restored.
- Scrollback is not restored.
- Session restore can be reset without deleting user-authored data.

Data categories:

| Category | Data | Recovery rule |
| --- | --- | --- |
| User-authored | snippets, future custom workspace titles, custom pane titles | Preserve carefully. |
| Preferences | TOML config, JSONC keymaps | Preserve carefully. |
| User history | sent composer messages, activity events, recent locations | Preserve when possible. |
| Session state | open workspace tabs, pane layout, cwd restore | Resettable if corrupted. |
| Cache/derived | Git/GitHub metadata, file tree index, search records | Rebuildable. |
| Secrets | tokens and credentials | Keychain only. |

Activity log boundary:

| Log type | Storage | Purpose |
| --- | --- | --- |
| Activity events | SQLite | Deliberate app events visible in debug/activity surfaces. |
| Runtime logs | OSLog/files | High-volume diagnostics, traces, timing, rendering logs. |
| Crash/error artifacts | OSLog/files | Developer diagnostics. |

Activity events include:

- Git command failure.
- SSH helper failure.
- Config reload failure.
- Keymap parse failure.
- Pane surface creation failure.
- Remote file action failure.
- Failed action dispatch.

Activity events do not include:

- Terminal byte streams.
- Every cwd update.
- Every render event.
- Every Git poll.
- Verbose trace output.

Retention:

| Data | Retention |
| --- | --- |
| `composer_sent_messages` | Keep last 50 by default. |
| `activity_events` | Keep all deliberate app events initially. |
| `command_usage` | Keep indefinitely initially. |
| `recent_locations` | Keep last 100 per kind by default. |
| `git_repo_cache` | Refresh/overwrite per repo. |
| `github_cache` | TTL-based freshness. |
| `file_tree_index` | Rebuildable. |
| `search_records` | Rebuildable. |
| `session_*` | Keep current restore snapshot only. |

Configurable limits:

```toml
[storage]
github_cache_ttl_minutes = 10
runtime_log_retention_days = 7
```

There is no `activity_events_limit` initially.

Migrations:

| Area | Decision |
| --- | --- |
| Migration format | Numbered embedded SQL migrations. |
| Migration tracking | `schema_migrations` table. |
| Major/destructive migration | Back up DB first. |
| Corruption | Move bad DB aside, create fresh DB, record recovery event. |
| Derived tables | Clear and rebuild when needed. |
| User data tables | Never drop without migration and backup. |

Write timing:

| Event | Save timing |
| --- | --- |
| App launch | Open DB and run migrations before UI restore. |
| Structural session action | Immediate transaction. |
| Pane cwd/title update | Debounced write. |
| Composer send | Immediate write. |
| Snippet create/update/delete | Immediate write. |
| Activity event | Immediate append. |
| Command usage | Immediate or short debounce. |
| Git/GitHub cache refresh | Transaction per refresh batch. |
| App quit | Final best-effort flush. |

Structural session actions include:

- Create/close workspace tab.
- Create/close pane tab.
- Split/merge/move pane.
- Rename tab/pane.
- Change active workspace tab.
- Change focused pane.
- Toggle persistent UI layout state.

Data access boundaries:

| Store | Owns |
| --- | --- |
| `SessionStore` | Removed in IBD-662; the Go owner server owns session rows. |
| `SnippetStore` | Snippet reads/writes. |
| `ComposerHistoryStore` | Sent composer message history. |
| `ActivityStore` | Activity events. |
| `CommandUsageStore` | Command palette usage. |
| `RecentLocationStore` | Recent paths/repos/remote locations. |
| `GitCacheStore` | Git cache. |
| `GitHubCacheStore` | GitHub cache. |
| `SearchIndexStore` | Derived search records. |

Rules:

- UI never writes SQLite directly.
- Action handlers call domain stores.
- Stores own SQL and transactions.
- Stores return typed Swift models.
- Search records are derived, not source of truth.
- Cross-domain actions use one app-level transaction only when consistency matters.

SQLite layer:

| Option | Decision |
| --- | --- |
| Raw `SQLite3` | Not preferred. |
| GRDB | Preferred. |
| SQLite.swift | Not preferred. |
| Core Data / SwiftData | Not preferred. |

GRDB is preferred because Ibudo needs explicit migrations, transactions, typed records, queryable app state, and raw SQL escape hatches.

Debug actions:

| Action ID | Behavior |
| --- | --- |
| `diagnostics.copy_database_summary` | Copy schema version, row counts, DB path, migration status. |
| `diagnostics.open_database_folder` | Reveal the Application Support folder. |
| `diagnostics.export_activity_log` | Export filtered activity events to JSONL or CSV. |
| `diagnostics.reset_session_restore` | Clear only session restore tables after confirmation. |
| `diagnostics.rebuild_search_index` | Rebuild derived search records. |
| `diagnostics.clear_caches` | Clear rebuildable caches after confirmation. |

Reference lessons:

- cmux stores its own session restore snapshots as JSON files and uses SQLite mainly for external session indexes/search.
- muxy stores terminal session snapshots in JSON/Codable files.
- macterm stores workspace/tab/split/pane snapshots in JSON/Codable files.
- Ibudo uses SQLite anyway because snippets, activity events, command usage, caches, indexes, and session restore all benefit from one app-managed store.
