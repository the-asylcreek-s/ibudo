# Ibudo Activity Diagnostics 01 Design

Date: 2026-06-05

## Purpose

This document defines the design for `activity-diagnostics.01: Activity Event Store`.

The task adds durable, deliberate activity events in SQLite. Activity events are for user/debug-visible history and diagnostic queries. They are not verbose runtime traces, terminal byte streams, render logs, or a normal pane/sidebar UI.

No open product questions remain after reviewing the task catalog, storage contract, storage implementation evidence, activity/diagnostics ADRs, startup/recovery ADRs, command-system specs, and local reference projects.

## Reference Contracts

This design cites:

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for the task purpose, dependencies, and exit criteria.
- `docs/specs/2026-06-02-ibudo-storage-and-restore-contract-design.md` for SQLite ownership, retention, redaction, and diagnostics separation.
- `docs/specs/2026-06-02-ibudo-storage-restore-01-design.md` and its completion evidence for the existing `IbudoStorage` target and placeholder `activity_events` table.
- `docs/architecture-decisions/13-activity-log-and-diagnostics-architecture.md` for activity, diagnostics, and notifications separation.
- `docs/architecture-decisions/19-notifications-activity-log-and-attention-states.md` for the later decision that Activity Log is diagnostics/settings/export only, not a normal pane or right-sidebar mode.
- `docs/architecture-decisions/20-data-model-and-storage-architecture.md` for `ActivityStore` as the SQLite data boundary.
- `docs/architecture-decisions/21-startup-and-app-bootstrap-flow.md` and `22-error-handling-and-recovery-model.md` for startup warnings, recovery events, and scope metadata.
- `docs/specs/2026-06-03-ibudo-command-system-01-design.md` for structured action dispatch diagnostics that this store can persist.
- Local references under `Documents/{t3code,muxy,cmux,warp,macterm,zed}` for typed events, durable activity/read models, event protocols, diagnostics menus, redaction, and keeping high-volume runtime logs out of user-visible history.

## Decision

Implement `ActivityEventStore` inside `IbudoStorage`.

The durable store belongs in `IbudoStorage` because SQLite access, migrations, transactions, retention pruning, and typed store boundaries already live there. Do not create an `IbudoDiagnostics` target in this task. That future module remains appropriate for runtime trace/log policy, diagnostic export, and deeper diagnostics orchestration after this SQLite store exists.

Activity event value types should live where their dependency pressure is lowest:

| Type | Home | Reason |
| --- | --- | --- |
| Shared activity enums and context value structs | `IbudoCore` | Command, storage, pane, terminal, Git, and SSH code will need stable event vocabulary without importing storage. |
| SQLite persistence, migration, query, retention | `IbudoStorage` | Stores own SQL and transactions. |
| App launch bridging | `Ibudo` | Launch code already assembles configuration, storage, runtime, and command routing. |

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Store-only in `IbudoStorage` with shared core event contracts | Selected | Satisfies the task with the smallest boundary change and matches existing storage patterns. |
| New `IbudoDiagnostics` target now | Rejected | The task is a SQLite store; a diagnostics target would either duplicate storage or require a cross-domain dependency before trace/export work exists. |
| Keep the existing placeholder table unchanged | Rejected | It cannot support scoped queries, action IDs, status, retention, or diagnostic metadata cleanly. |

## Event Boundary

Activity events are deliberate records of meaningful product and recovery activity.

Initial included events:

| Source | Events |
| --- | --- |
| Action dispatch | Failed dispatch, unavailable dispatch, and confirmation-blocked dispatch when user-triggered. |
| Config/keymap | TOML and JSONC load/reload failures, shortcut conflicts, and later successful recovery. |
| Storage | Database recovery, migration/recovery warnings, and database summary failures when available. |
| Surface/runtime | Pane or embedded surface creation failure records supplied by future pane/terminal/browser tasks. |
| Git/GitHub | Operation success/failure records supplied by future Git service tasks. |
| SSH/remote helper | Connection/helper failure records supplied by future SSH tasks. |

Excluded from this store:

- terminal byte streams
- full terminal output
- every cwd/title update
- render/layout timing events
- every Git poll or file watcher tick
- high-volume async spans
- raw stderr beyond a trusted, truncated diagnostic summary
- secrets, tokens, credentials, auth headers, private keys, or full environment dumps

Runtime traces and detailed logs remain deferred to `activity-diagnostics.02`.

## Event Model

Add small typed contracts around an append draft and a persisted record.

```text
ActivityEventDraft
  id
  occurredAt
  category
  eventType
  severity
  status
  summary
  message
  actionID
  diagnosticCode
  recovery
  durationMS
  attentionState
  context
  metadata
  traceID
  spanID

ActivityEventRecord
  same fields after persistence
```

Categories should reuse the existing diagnostic domain vocabulary where possible:

```text
config
keymap
storage
ssh
remote_helper
git
github
terminal
file_tree
browser
system
```

Severity:

```text
debug
info
success
warning
error
fatal
```

Status:

```text
started
succeeded
failed
blocked
recovered
```

Attention state:

```text
none
unread
stale
cleared
```

`debug` severity is allowed for imported/debug-only records but should not be emitted by normal high-volume tracing. `success` is useful for deliberate Git/SSH/config operations where later diagnostics need a complete operation timeline.

## Context Model

Context is optional and snapshot-based. It preserves historical display and diagnostic filtering even if the live pane, repo, or host later disappears.

Fields:

```text
workspaceID
workspaceTabID
paneID
paneIndexAtCreation
paneKind
paneTitle
cwd
repoPath
hostAlias
remoteContext
scopeType
scopeID
```

Rules:

- Store stable IDs when available.
- Store pane index at creation only as historical display fallback.
- Store current pane index dynamically in future UI, not by mutating old records.
- Store cwd/repo/host context only when it is useful and already trusted by the producing subsystem.
- Do not require pane runtime to exist for this task; tests can append synthetic scoped records.

## SQLite Schema

Add migration `003_activity_events_schema`.

The existing placeholder table has:

```text
id
domain
severity
message
payload
created_at
```

The migration should replace it with a richer table while preserving any existing rows:

```text
activity_events
  id TEXT PRIMARY KEY
  occurred_at TEXT NOT NULL
  category TEXT NOT NULL
  event_type TEXT NOT NULL
  severity TEXT NOT NULL
  status TEXT NOT NULL
  summary TEXT NOT NULL
  message TEXT
  action_id TEXT
  diagnostic_code TEXT
  recovery TEXT
  duration_ms INTEGER
  attention_state TEXT NOT NULL
  workspace_id TEXT
  workspace_tab_id TEXT
  pane_id TEXT
  pane_index_at_creation INTEGER
  pane_kind TEXT
  pane_title TEXT
  cwd TEXT
  repo_path TEXT
  host_alias TEXT
  remote_context TEXT
  scope_type TEXT
  scope_id TEXT
  metadata TEXT NOT NULL
  trace_id TEXT
  span_id TEXT
```

Copy legacy rows as:

| Legacy column | New column |
| --- | --- |
| `created_at` | `occurred_at` |
| `domain` | `category` |
| `severity` | `severity` |
| `message` | `summary` |
| `payload` | `metadata` |
| missing status | `failed` for warning/error/fatal, otherwise `succeeded` |
| missing event type | `legacy.activity_event` |
| missing attention state | `none` |

Indexes:

```text
idx_activity_events_occurred_at
idx_activity_events_category_occurred_at
idx_activity_events_action_occurred_at
idx_activity_events_pane_occurred_at
idx_activity_events_repo_occurred_at
```

`DatabaseSummaryStore.defaultKnownTables` already includes `activity_events`; it should continue to report row counts after migration.

## Store API

`ActivityEventStore` should expose:

```text
append(_ draft: ActivityEventDraft) throws -> ActivityEventRecord
append(_ drafts: [ActivityEventDraft]) throws -> [ActivityEventRecord]
recent(limit: Int, filter: ActivityEventFilter) throws -> [ActivityEventRecord]
count(filter: ActivityEventFilter) throws -> Int
prune(now: Date, policy: ActivityRetentionPolicy) throws -> ActivityRetentionResult
```

Filters:

```text
category
severity
status
actionID
paneID
repoPath
hostAlias
since
until
```

Default query ordering is newest first. Limit defaults should be bounded; callers must not request unbounded result sets by accident.

The store should be synchronous like the existing storage stores. Async producers can call it from detached/background work later through an app-level service.

## Producer Helpers

Add conversion helpers, not broad service wiring:

| Helper | Input | Output |
| --- | --- | --- |
| `ActivityEventDraft.dispatchFailure(...)` | `ActionDispatchFailure` plus context snapshot | System/action failure draft. |
| `ActivityEventDraft.dispatchUnavailable(...)` | unavailable result plus request/context | System/action blocked draft. |
| `ActivityEventDraft.configurationDiagnostic(...)` | `ConfigurationDiagnostic` | Config/keymap failure draft. |
| `ActivityEventDraft.storageRecovery(...)` | `DatabaseRecoveryRecord` | Storage recovery draft. |
| `ActivityEventDraft.surfaceFailure(...)` | category, pane context, summary | Future pane/terminal/browser failure draft. |
| `ActivityEventDraft.externalOperation(...)` | category, status, scope, summary | Future Git/GitHub/SSH operation draft. |

These helpers keep call sites consistent without forcing every future subsystem to share one large diagnostics service.

## App Integration

Wire only existing producers:

1. After storage bootstrap succeeds, create `ActivityEventStore`.
2. If configuration bootstrap returned diagnostics, append config/keymap activity events.
3. If storage bootstrap recovered a database, append a storage recovery activity event to the fresh database.
4. When command routing dispatch returns failed, unavailable, or requires-confirmation for a user-triggered shortcut/menu/palette command, append an activity event in addition to the existing lifecycle log.
5. Keep existing lifecycle logging intact; Activity Log does not replace startup/runtime logs.

If Activity Log append fails, log a lifecycle warning and continue. An activity persistence failure must not crash the app unless SQLite itself is already fatal during storage bootstrap.

## Redaction And Truncation

Add a small redaction boundary before JSON metadata is persisted.

Rules:

- Redact metadata keys matching secret-like names: `token`, `secret`, `password`, `authorization`, `api_key`, `private_key`, `credential`.
- Redact bearer/basic authorization-looking substrings in metadata strings.
- Truncate `summary` to a short single-line value.
- Truncate `message` to a bounded detail value.
- Truncate metadata string values and total metadata JSON size.
- Reject or replace invalid JSON metadata with `{}` plus a diagnostic code.
- Never persist terminal byte streams or full command output.

Initial suggested caps:

| Field | Cap |
| --- | --- |
| `summary` | 200 characters |
| `message` | 2,000 characters |
| single metadata string | 2,000 characters |
| serialized metadata JSON | 16 KB |

Exact caps can become TOML-backed later; this task hard-codes safe defaults.

## Retention

Default policy:

```text
maxEvents = 10,000
maxAgeDays = 30
```

Pruning should run after append and be directly callable in tests. Keep newest records first when count pruning. Apply age pruning using `occurred_at`.

This task does not add TOML settings for retention. Existing contracts allow TOML-owned limits later.

## Diagnostic Query Evidence

The diagnostic query requirement is satisfied by `ActivityEventStore.recent(...)` and focused tests.

No Activity Log pane, sidebar mode, menu command, export file, or settings UI is implemented in this task. Those belong to later diagnostics/export work.

Useful diagnostic query examples for tests:

```text
recent 5 events
recent failed config/keymap events
recent events for pane ID
recent Git events for repo path
recent action dispatch failures
```

## Testing

Unit tests should cover:

- migration 003 creates the enriched schema
- legacy placeholder rows are preserved and mapped
- append inserts a typed event
- batch append is transactional
- recent query returns newest first
- filters work by category, status, action ID, pane ID, repo path, and time range
- action dispatch failure conversion preserves action ID, diagnostic code, severity, and summary
- configuration diagnostic conversion preserves source path in redacted metadata
- synthetic surface, Git, SSH, and storage recovery drafts can be persisted
- terminal byte streams/full output are not accepted by helper APIs
- redaction removes secret-like metadata values
- truncation bounds message and metadata size
- retention prunes by age and count
- database summary still reports `activity_events`
- boundary tests confirm app shell views do not write SQLite directly

Focused verification should run storage and command-routing tests first, then the full scheme.

## Completion Evidence

`activity-diagnostics.01` is complete when:

```text
Activity event contracts exist as typed Swift values.
Migration 003 upgrades the existing activity_events table and preserves legacy rows.
ActivityEventStore appends single and batched events to SQLite.
Events include action dispatch failures, config/keymap failures, storage recovery, and synthetic surface/Git/SSH failures.
Terminal byte streams and high-volume events are excluded by API shape and tests.
Metadata is redacted and truncated before persistence.
Retention keeps at most 10,000 events and drops events older than 30 days by default.
Diagnostic query API lists recent events with filters.
App launch records existing config/keymap diagnostics and storage recovery when available.
Command dispatch failure/unavailable/confirmation-blocked results can be recorded.
xcodebuild test passes.
```

## Exclusions

Excluded from `activity-diagnostics.01`:

- runtime trace files
- OSLog/file log policy
- diagnostics export archive
- Activity Log pane/sidebar UI
- Notifications UI or notification records
- toasts
- status bar warning indicator
- Git/SSH/terminal runtime implementation
- command-line diagnostics commands
- TOML retention settings
- cloud telemetry
- crash reporter integration
