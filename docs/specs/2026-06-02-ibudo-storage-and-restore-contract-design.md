# Ibudo Storage And Restore Contract Design

Date: 2026-06-02

## Purpose

This document defines Ibudo's storage and restore contract for `architecture-contracts.03`.

It locks the ownership boundary between SQLite, TOML, JSONC, Keychain, runtime logs, session restore, derived caches, and external state. It also resolves older planning-note conflicts in favor of the detailed storage, config, keymap, diagnostics, startup, and recovery ADRs.

## Contract Summary

Ibudo stores app-owned state locally and keeps user-authored configuration inspectable and editable.

SQLite owns app-managed state, session restore, activity records, notifications, snippets, usage history, recent locations, caches, and indexes. TOML owns app configuration. JSONC owns keymaps. Keychain owns secrets. OSLog and bounded files own verbose runtime diagnostics.

Session restore preserves layout and intent, not live runtime state. Resetting session restore must not delete user-authored data, preferences, keymaps, secrets, activity history, notifications, snippets, or caches unless the invoked action explicitly targets those categories.

## Storage Ownership

| Store | Path or owner | Owns |
| --- | --- | --- |
| Server SQLite | `~/Library/Application Support/Ibudo/server.sqlite` | Host state, session restore, snippets, activity events, notifications, recent locations, and Git caches. |
| Client SQLite | `~/Library/Application Support/Ibudo/client.sqlite` | Command usage, GitHub cache, and file search indexes. |
| TOML | `~/.config/ibudo/config.toml` | User-editable app preferences, pane defaults, appearance settings, session restore settings, activity/notification limits, Ghostty config path, and Ibudo-owned terminal defaults. |
| JSONC | `~/.config/ibudo/keymap.jsonc` | User-editable keymaps, shortcut overrides, disabled defaults, parameterized action bindings. |
| Keychain | macOS Keychain | Secrets, credentials, tokens, and auth material owned by Ibudo. |
| OSLog/files | System and app log locations | Verbose runtime logs, traces, startup breadcrumbs, crash-adjacent diagnostics, timing records, and exportable diagnostic artifacts. |
| Browser profile storage | WKWebView/WebKit profile locations | Browser cookies, local storage, cache, and profile internals for generic browser panes. |
| External tools | Git repos, `~/.ssh/config`, `gh` auth, Ghostty config | External source-of-truth data that Ibudo reads or adapts but does not own. |

UI surfaces and embedded renderers never write SQLite, TOML, JSONC, Keychain, or diagnostic files directly. Actions and domain services route writes through typed store/config/keychain/logging boundaries.

## Data Categories

| Category | Examples | Recovery rule |
| --- | --- | --- |
| User-authored data | Snippets, future custom workspace titles, custom pane titles | Preserve carefully; never silently drop. |
| Preferences | TOML config, JSONC keymaps | Preserve carefully; invalid files stay untouched. |
| Secrets | Tokens, credentials, relay/session auth material | Keychain only; never export by default. |
| User history | Activity events, notifications, recent locations, command usage | Preserve when readable; retention may prune bounded history. |
| Session state | Window, workspace tabs, split layouts, pane records, focus, sidebar state | Resettable without deleting user-authored data. |
| Runtime-only state | Terminal processes, SSH processes, helper processes, async tasks, transient focus effects | Not persisted as restore state. |
| Composer session state | Drafts, image attachments, comment chips, recall history | Session-only initially; cleared on normal app quit. |
| Derived caches | Git/GitHub cache, file tree index, search records, shortcut-resolution cache | Rebuildable and clearable. |
| Diagnostics | Runtime logs, traces, startup breadcrumbs, crash artifacts | Bounded, redacted, exportable separately from Activity Log. |

## SQLite Boundary

SQLite is the app-owned local database. It should contain the first implementation's app-managed records because session restore, snippets, activity, notifications, command usage, recent locations, caches, and indexes all need queryable local state.

Expected SQLite domains:

| Domain | Role |
| --- | --- |
| `schema_migrations` | Applied migration tracking. |
| `session_*` | Current resettable restore snapshot. |
| `snippets` | User-authored reusable text blocks. |
| `activity_events` | User-visible activity and recovery events. |
| `notification_records` | Explicit attention notifications and stale target history. |
| `command_usage` | Command palette ranking and recent use. |
| `recent_locations` | Recent local directories, remote locations, and repos. |
| `git_repo_cache` | Rebuildable per-repo Git metadata. |
| `github_cache` | TTL-based `gh` metadata cache. |
| `file_tree_index` | Rebuildable file tree filter/search index. |
| `search_records` | Rebuildable merged search records. |

Exact table definitions, migration SQL, GRDB record types, and store APIs belong to `storage-restore.01`.

## Config And Keymap Boundary

TOML is the source of truth for Ibudo app config. The settings GUI edits the same TOML-backed model.

JSONC is the source of truth for keymaps. Keymaps do not live in TOML. Runtime shortcut-resolution caches may be derived from JSONC, but JSONC remains the editable source.

Invalid TOML or JSONC must not be auto-rewritten. Startup falls back to built-in defaults or the last valid live state, leaves the invalid file untouched, surfaces diagnostics, and records activity when possible.

Valid GUI saves and valid external edits update the same live config/keymap model.

## Secret Boundary

Secrets live in Keychain, not SQLite, TOML, JSONC, activity records, diagnostics, or runtime trace payloads.

Diagnostic exports redact secrets by default. A missing or unavailable secret degrades only the feature or action that needs it.

## Session Restore Contract

Ibudo restores product intent:

| Restored | Behavior |
| --- | --- |
| Window geometry | Restore best effort. |
| Workspace tabs | Restore order, active tab, titles, and metadata. |
| Split layout | Restore versioned Bonsplit layout snapshot when valid. |
| Pane records | Restore open pane identities and context. |
| Terminal pane | Start a fresh local shell from saved effective cwd. |
| SSH pane | Start a fresh SSH reconnect candidate from saved host/context. |
| Browser pane | Restore URL/profile intent. |
| File preview pane | Reopen captured path or show missing state. |
| Changes pane | Reopen captured repo and refresh Git state. |
| Sidebar state | Restore mode, width, collapsed state, and follow/captured context. |
| Focus state | Restore best effort to a valid pane, preferring terminal-like context. |

Ibudo does not restore live runtime state initially:

| Not restored | Rule |
| --- | --- |
| Terminal process | Never restored initially. |
| SSH process | Never restored initially. |
| Terminal scrollback | Not restored initially. |
| Previous command | Never replayed. |
| Startup command on restored pane | Never rerun. |
| Helper process | Recreated or probed as needed. |
| WKWebView runtime object | Recreated from pane intent. |
| Stale async task | Discarded. |

Pane startup commands are allowed for newly created or config-authored panes only. Restored panes start fresh from saved context.

## Composer Restore Boundary

Composer drafts, image attachments, comment chips, and composer recall history are session-only initially.

They survive tab switching and composer hide/show within the running app session. They are cleared on normal app quit. Comment chips are cleared on send or discard.

Crash recovery for unsent drafts is allowed as a later explicit design, but normal restart restore must not persist composer drafts or recall history.

## Reset And Rebuild Boundaries

| Action | Allowed effect |
| --- | --- |
| Reset session restore | Clear only resettable `session_*` state and restore to the predefined usable workspace. |
| Clear caches | Clear rebuildable Git/GitHub/file/search caches. |
| Rebuild indexes | Recompute derived file/search indexes from source data. |
| Clear activity log | Clear activity history only after explicit confirmation. |
| Clear notifications | Clear notification records or attention state according to notification rules. |
| Reset config | Requires explicit user action and must not silently rewrite malformed files. |
| Reset keymap | Requires explicit user action and writes the JSONC keymap source. |

No reset action may delete snippets, user-authored titles, config, keymaps, or secrets unless its name, confirmation, and implementation explicitly target that data category.

## Recovery Contract

Startup proceeds in phases:

```text
resolve paths/logging
load TOML and JSONC
load Ghostty metadata
open SQLite and run migrations
recover database if needed
build restore plan
create app shell
apply restore plan
create terminal/SSH/browser/render surfaces lazily
refresh caches and indexes asynchronously
```

Recovery rules:

| Failure | Behavior |
| --- | --- |
| Invalid TOML | Launch with defaults or last valid state, leave file untouched, surface warning. |
| Invalid JSONC | Launch with default or last valid keymap, leave file untouched, surface warning. |
| Ghostty config failure | Keep terminals usable with Ibudo defaults or last valid resolved terminal defaults. |
| SQLite corruption or unsafe migration | Move bad DB aside with timestamped recovery metadata, create fresh DB, run migrations, launch without restore. |
| Fresh DB migration failure | App-level launch failure because no usable app-owned store exists. |
| Invalid restore records | Drop only invalid records, keep valid records, record warnings. |
| Invalid layout snapshot | Recover valid pane records into default layout and record warning. |
| Cache/index corruption | Clear and rebuild when possible. |

Whole-DB recovery must preserve the moved-aside file for inspection. Protected user-authored data migration failure is fatal unless there is a safe backup or recovery path.

## Retention Contract

Initial bounded retention:

| Data | Retention |
| --- | --- |
| Activity events | Keep at most 10,000 entries and delete entries older than 30 days by default. |
| Notification records | Keep latest 200 by default. |
| Recent locations | Keep last 100 per kind by default. |
| GitHub cache | TTL-based, 10 minutes by default. |
| Runtime logs | Bounded rotating files, 7 days by default. |
| Session restore | Keep current restore snapshot only. |
| Composer history | Session-only, not persisted after normal app restart. |

TOML owns configurable limits where a setting exists. SQLite stores the records subject to those limits.

## Diagnostics Boundary

Activity Log is a user-visible SQLite-backed record of meaningful operations, failures, and recovery events. It is not high-volume tracing.

Runtime diagnostics live outside SQLite in OSLog and bounded files. Diagnostic exports may include recent activity, logs, traces, config summaries, DB summaries, Git state, SSH/helper state, startup phase timing, and recovery metadata.

Activity events and diagnostic payloads must redact secrets and truncate large payloads. Terminal byte streams and full command output are not stored by default.

Required diagnostic actions for downstream work:

| Action ID | Behavior |
| --- | --- |
| `diagnostics.copy_database_summary` | Copy DB path, schema version, migration status, row counts, and recovery state. |
| `diagnostics.open_database_folder` | Reveal the Application Support database folder. |
| `diagnostics.reset_session_restore` | Clear only session restore tables after confirmation. |
| `diagnostics.clear_caches` | Clear rebuildable caches after confirmation. |
| `diagnostics.rebuild_indexes` | Rebuild file/search indexes. |
| `diagnostics.export_activity_log` | Export filtered activity events with redaction. |

## Conflict Resolution

This contract follows the detailed ADRs over older brainstorming notes where they conflict.

Resolved points:

| Topic | Contract decision |
| --- | --- |
| Keymap storage | JSONC is the source of truth, not TOML. |
| Composer drafts | Session-only; normal app restart does not restore them. |
| Composer history | Session-only; normal app restart does not persist it. |
| Activity retention | Bounded by default at 10,000 entries and 30 days. |
| Activity Log surface | App-wide event history and secondary diagnostics in the existing Activity sidebar, not a captured pane or cwd-following panel. |
| Session restore | SQLite-backed, resettable, and limited to layout/context intent. |

## Downstream Citation Rules

`storage-restore.01` should cite this contract for SQLite ownership, migration tracking, corruption handling, recovery boundaries, reset actions, and the rule that UI never writes SQLite directly.

`settings-keymaps.01` should cite this contract for TOML/JSONC ownership, invalid-file fallback behavior, and the rule that malformed user-authored config is not auto-rewritten.

`activity-diagnostics.01` should cite this contract for Activity Log storage, retention, redaction, and diagnostics separation.

`storage-restore.02` should cite this contract for structural session persistence, resettable session tables, snapshot write policy, and inspection requirements.

`storage-restore.03` should cite this contract for restore limitations, fresh terminal/SSH sessions, and the exclusion of process, scrollback, command replay, and restored startup-command execution.

`hardening.01` should cite this contract for startup recovery, corrupt DB behavior, invalid restore record handling, and user-authored data protection.

## Exclusions

This contract excludes:

- exact SQLite schema definitions
- exact GRDB store type names
- exact migration SQL
- exact diagnostic export file format
- process restore
- terminal scrollback restore
- normal-restart composer draft restore
- cloud sync
- telemetry
- cross-device backup
- hidden UserDefaults-backed settings source of truth

## Completion Evidence

`architecture-contracts.03` is complete when:

- storage ownership table exists
- resettable session state is separated from user-authored data
- derived caches are identified as rebuildable
- restore limitations are documented
- config, keymap, secret, diagnostics, recovery, and retention boundaries are explicit
- downstream storage, settings, diagnostics, restore, and hardening tasks can cite this contract
