# Ibudo Storage Restore 01 Design

Date: 2026-06-02

## Purpose

This document defines the design for `storage-restore.01: SQLite Store And Migration Runner`.

The task adds Ibudo's first concrete storage subsystem: app-owned SQLite setup, migration tracking, corruption recovery, and typed store boundaries.

## Reference Contracts

This design cites:

- `2026-06-02-ibudo-storage-and-restore-contract-design.md` for SQLite ownership, Application Support path, recovery boundaries, reset boundaries, and the rule that UI never writes SQLite directly.
- `docs/architecture-decisions/20-data-model-and-storage-architecture.md` for GRDB, numbered embedded SQL migrations, table domains, store boundaries, and migration behavior.
- `docs/architecture-decisions/21-startup-and-app-bootstrap-flow.md` for startup ordering and database recovery behavior.
- `docs/architecture-decisions/22-error-handling-and-recovery-model.md` for storage recovery severity and preservation rules.
- `2026-06-02-ibudo-app-shell-03-design.md` for the future `IbudoStorage` module boundary.

## Decision

The original design used a new `IbudoStorage` target backed by GRDB and wired database bootstrap into app launch. The terminal server now owns that database at:

```text
~/Library/Application Support/Ibudo/server.sqlite
```

This task should not implement structural session restore, activity logging, snippets, cache rebuilders, diagnostics UI, config loading, or keymap loading. It may create initial tables for those domains because they are already contractually owned by SQLite.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Storage module only | Rejected | Temp-path tests would be clean, but runtime evidence for the agreed Application Support path would be weak. |
| Storage module plus narrow app bootstrap | Selected | It satisfies the catalog evidence while avoiding full startup coordinator scope. |
| Full startup storage/recovery coordinator | Rejected | It overlaps `activity-diagnostics.*`, `storage-restore.02`, and `hardening.01`. |

## Module Boundary

`IbudoStorage` becomes a real target because this task adds real storage code and dependency pressure.

| Target | Responsibility | May depend on | Must not depend on |
| --- | --- | --- | --- |
| `IbudoStorage` | GRDB connection, database path resolution, migrations, recovery, typed database summaries, store boundaries. | `IbudoCore`, Foundation, GRDB. | `IbudoAppShell`, SwiftUI, AppKit, WebKit, libghostty, shell/process execution. |

The executable `Ibudo` target may call the storage bootstrapper during launch. App views and shell chrome must not write SQLite directly.

## Components

| Component | Responsibility |
| --- | --- |
| `DatabasePathResolver` | Resolve the production Application Support database path and support injected temp paths for tests. |
| `DatabaseBootstrapper` | Create the containing folder, open SQLite, run migrations, recover when allowed, and return a typed bootstrap result. |
| `MigrationRunner` | Own numbered embedded migrations and record applied versions in `schema_migrations`. |
| `DatabaseRecovery` | Move unusable DB files aside with timestamped metadata and retry fresh DB creation. |
| `DatabaseSummaryStore` | Report DB path, schema version, migration status, row counts, and recovery state. |

The initial app launch bridge should log storage bootstrap results through the existing lifecycle logger. Later startup diagnostics can replace that bridge.

## Bootstrap Result

Storage bootstrap returns a typed result rather than leaking GRDB details into callers.

```text
DatabaseBootstrapResult
  databasePath
  schemaVersion
  appliedMigrations
  recoveryState
  summary
```

Recovery states:

| State | Meaning |
| --- | --- |
| `opened` | Existing or fresh DB opened and migrated without recovery. |
| `recovered` | Existing DB was moved aside, a fresh DB was created, and migrations completed. |
| `failed` | No usable app-owned store exists. App launch storage bootstrap cannot continue safely. |

## Migration Strategy

Migrations are embedded, numbered, deterministic Swift/SQL definitions. The runner applies each migration once in version order and records it in `schema_migrations`.

The first migration creates infrastructure tables plus empty domain tables already agreed by the storage contract. Domain behavior and richer schemas can arrive through later migrations.

Initial tables:

| Table | Initial role |
| --- | --- |
| `schema_migrations` | Applied migration tracking. |
| `storage_recovery_events` | Recovery metadata available before Activity Log exists. |
| `session_windows` | Resettable window/session restore state. |
| `session_workspace_tabs` | Resettable workspace tab restore state. |
| `session_pane_tabs` | Resettable pane restore state. |
| `session_layout_snapshots` | Resettable versioned Bonsplit layout blobs. |
| `snippets` | User-authored snippet records. |
| `activity_events` | Future user-visible activity records. |
| `notification_records` | Future notification and attention records. |
| `command_usage` | Future command ranking and recent-use records. |
| `recent_locations` | Recent directories, repos, and remote locations. |
| `git_repo_cache` | Rebuildable Git metadata cache. |
| `github_cache` | TTL-based GitHub metadata cache. |
| `file_tree_index` | Rebuildable file tree index. |
| `search_records` | Rebuildable search records. |

Initial columns should stay conservative: stable IDs, kind/type fields, JSON payload columns where detailed domain models are not ready, timestamps, and minimal indexes for lookup and row-count evidence.

## Recovery

If open and migration succeed, bootstrap returns `opened`.

If SQLite is corrupt, unreadable, or has an unsafe migration state, storage recovery should:

1. Move the bad DB aside in the same Application Support folder with a timestamped name.
2. Write small recovery metadata beside it, including original path, moved path, reason, and timestamp.
3. Create a fresh DB.
4. Rerun migrations.
5. Return `recovered`.

If fresh DB migration fails, bootstrap returns or throws a fatal storage error. Durable Activity Log recording waits for `activity-diagnostics.01`; this task keeps recovery state available through the bootstrap result and database summary.

Whole-DB recovery must preserve the moved-aside DB for inspection. Future protected user-authored data migrations must not silently drop data.

## Diagnostics Boundary

This task implements the storage data required by `diagnostics.copy_database_summary`, but not the command registry or diagnostics panel.

The summary API should report:

```text
database path
schema version
applied migration identifiers
pending migration identifiers
row counts for known tables
latest recovery state
```

`diagnostics.open_database_folder` is not implemented here because command dispatch and UI/menu routing belong to later tasks.

## Testing

Tests should prove behavior with runtime evidence where possible:

| Area | Evidence |
| --- | --- |
| Path resolution | Production path resolves to `~/Library/Application Support/Ibudo/server.sqlite`; tests can inject temp paths. |
| Fresh DB | Temp-path bootstrap creates the DB and all initial tables. |
| Migration idempotence | Reopening an already migrated DB does not reapply migrations and keeps schema version stable. |
| Summary | Summary reports schema version and row counts for known tables. |
| Recovery | A corrupt temp DB is moved aside and replaced with a fresh migrated DB. |
| App integration | App launch creates the real Application Support database and logs bootstrap status. |
| Boundary | `IbudoStorage` compiles without SwiftUI/AppKit and app shell views do not write SQLite directly. |

Final verification should run:

```text
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Runtime evidence should confirm the real database exists at the agreed path after app launch.

## Completion Evidence

`storage-restore.01` is complete when:

```text
IbudoStorage exists as a real storage target.
GRDB is wired into the project for IbudoStorage.
Database is created at the agreed Application Support path.
Migrations run once and record schema version.
A typed summary API reports schema version, migration status, row counts, DB path, and recovery state.
Corrupt database recovery moves bad state aside and records recovery metadata.
App launch performs narrow storage bootstrap without adding full restore planning.
xcodebuild test passes.
Runtime launch evidence confirms database creation.
```

## Exclusions

Excluded from `storage-restore.01`:

- structural session restore writes
- restore plan construction
- terminal, SSH, browser, file preview, or Changes pane restore
- snippets feature behavior
- Activity Log feature implementation
- diagnostics panel or command dispatch
- cache rebuilders
- TOML config loading
- JSONC keymap loading
- Keychain integration
- cloud sync or backup
