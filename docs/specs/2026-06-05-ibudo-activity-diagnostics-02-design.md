# Ibudo Activity Diagnostics 02 Design

Date: 2026-06-05

## Purpose

This document defines the design for `activity-diagnostics.02: Runtime Trace And Log Policy`.

The task adds local runtime traces and logs for startup, pane lifecycle hooks, action dispatch, async services, and failures. These diagnostics are outside SQLite, bounded, redacted, and correlated with Activity Log records through trace and span IDs.

No open product questions remain after reviewing the task catalog, storage contract, activity diagnostics 01 design/completion evidence, command system specs, startup/recovery ADRs, data model ADRs, and local references.

## Reference Contracts

This design cites:

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for the task purpose, dependencies, and exit criteria.
- `docs/specs/2026-06-05-ibudo-activity-diagnostics-01-design.md` and completion evidence for the SQLite Activity Event Store and existing `traceID`/`spanID` fields.
- `docs/specs/2026-06-02-ibudo-storage-and-restore-contract-design.md` for the rule that runtime logs live in OSLog/files, not SQLite.
- `docs/architecture-decisions/13-activity-log-and-diagnostics-architecture.md` for activity, diagnostics, and notification separation.
- `docs/architecture-decisions/20-data-model-and-storage-architecture.md` for SQLite vs runtime-log ownership.
- `docs/architecture-decisions/21-startup-and-app-bootstrap-flow.md` for startup phases and phase timing.
- `docs/architecture-decisions/22-error-handling-and-recovery-model.md` for recovery events, trace IDs, span IDs, and diagnostic export inputs.
- `docs/specs/2026-06-03-ibudo-command-system-01-design.md` and `2026-06-04-ibudo-command-system-03-design.md` for action dispatch and command palette runtime wiring.
- Local references under `Documents/{t3code,cmux,muxy,warp,zed,macterm}` for local NDJSON traces, bounded file writers, OSLog use, diagnostics menus, and keeping high-volume streams out of durable user history.

## Decision

Introduce an `IbudoDiagnostics` target that owns runtime trace contracts, a bounded NDJSON trace writer, OSLog category routing, redaction/truncation, and small recorder APIs.

`IbudoDiagnostics` should import `IbudoCore` and `Foundation`. It should not import SwiftUI, AppKit, GRDB, SQLite, WebKit, libghostty, `IbudoStorage`, `IbudoCommands`, or external process APIs.

The app target wires diagnostics at launch because it already assembles configuration, storage, command routing, and shell controllers. Domain modules receive narrow recorder closures or typed recorder protocols rather than importing app-level state.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| `IbudoDiagnostics` target with local NDJSON spans plus OSLog | Selected | Matches the planned module boundary, keeps SQLite separate, and creates a reusable trace contract for terminal, Git, and SSH tasks. |
| Extend `AppLifecycleLogger` only | Rejected | String OSLog messages cannot provide inspectable spans, correlation IDs, redaction tests, or bounded trace-file evidence. |
| Store runtime traces in SQLite | Rejected | Conflicts with the storage contract and would mix high-volume troubleshooting data with deliberate Activity Log records. |
| Add full OpenTelemetry export now | Rejected | Ibudo is local-first; export backends are not required for the first trace policy. |

## Diagnostic Layers

Keep three diagnostic layers distinct:

| Layer | Storage | Purpose |
| --- | --- | --- |
| Activity events | SQLite | Deliberate user/debug-visible history and recovery records. |
| Runtime traces | Bounded NDJSON files | Inspectable spans, timings, attributes, span events, and failure context. |
| OSLog | macOS unified logging | Human/system log stream and fallback visibility when file writes fail. |

Runtime traces are the primary persisted troubleshooting artifact for this task. OSLog remains useful for lifecycle messages and writer failures, but OSLog alone does not satisfy the trace exit criteria.

## File Policy

Default trace file:

```text
~/Library/Logs/Ibudo/runtime.trace.ndjson
```

Rules:

- Write one completed span per NDJSON line.
- Rotate by size, not by app restart.
- Keep rotated files bounded by configured retention days.
- Use `storage.runtime_log_retention_days` from the existing TOML config; default is 7 days.
- Create the logs directory on first write.
- File writer failures write an OSLog warning and do not crash the app.
- Disk/backpressure drops are counted and logged through OSLog.

Suggested initial limits:

| Limit | Value |
| --- | --- |
| Active file max size | 8 MB |
| Rotated file count | Derived from 7-day retention with a hard cap of 16 files |
| Pending line buffer | 1,024 lines |
| Span attribute JSON | 16 KB after redaction/truncation |
| Span event count | 64 events per span |
| Span event attribute JSON | 8 KB after redaction/truncation |

These caps are implementation defaults, not user-facing settings in this task.

## Trace Model

Add typed contracts in `IbudoDiagnostics`:

```text
RuntimeTraceContext
  traceID
  spanID
  parentSpanID

RuntimeTraceSpanDraft
  name
  category
  startedAt
  traceContext
  attributes

RuntimeTraceSpanRecord
  name
  category
  traceID
  spanID
  parentSpanID
  startedAt
  endedAt
  durationMS
  status
  attributes
  events
  error

RuntimeTraceEvent
  name
  occurredAt
  attributes

RuntimeTraceStatus
  succeeded
  failed
  cancelled
```

Trace IDs and span IDs should be generated locally. They only need to be stable, unique, and compact enough for copying into Activity Log records and diagnostic exports. They do not need to be OpenTelemetry-compatible in this task, but the field names should stay conventional: `traceId`, `spanId`, `parentSpanId`.

Attribute values should stay primitive:

```text
string
number
bool
null
```

Do not store arrays, nested objects, terminal byte streams, raw environment dumps, full command output, or large renderer payloads.

## Span Boundaries

Use spans at product/runtime boundaries, not every helper.

Initial real producers:

| Area | Span names |
| --- | --- |
| Startup | `startup.configuration`, `startup.storage`, `startup.runtime`, `startup.command_routing` |
| Action dispatch | `action.dispatch`, with action ID, source, route, result status, diagnostic code, and captured context IDs |
| Command palette | `palette.open`, `palette.search`, `palette.dispatch_selected` where already reachable from current runtime code |
| Storage writes used by current runtime | `storage.activity_event.append`, `storage.command_usage.record_use` when invoked from app runtime boundaries |
| Configuration/template load | `configuration.bootstrap` when invoked during startup |

Initial synthetic/future-ready producers:

| Area | Requirement |
| --- | --- |
| Pane lifecycle | Provide typed recorder APIs and tests for `pane.lifecycle.create`, `pane.lifecycle.mount`, `pane.lifecycle.focus`, `pane.lifecycle.close`, and `pane.lifecycle.surface_failed`. |
| Async services | Provide typed recorder APIs and tests for cancellable service spans with task IDs, stale-result discards, and failure status. |
| External operations | Provide helper APIs for future Git, SSH, `gh`, file tree, and browser spans without implementing those services. |

This task should not invent terminal, Git, SSH, pane, or browser runtime behavior just to produce traces. It should create the instrumentation boundary they will use.

## Correlation With Activity Events

Activity Log records already support `traceID` and `spanID`.

Rules:

- When a traced action dispatch produces an activity event, copy the current trace ID and span ID into `ActivityEventDraft`.
- When startup/config/storage recovery produces both trace and activity records, use the same trace ID for the related records.
- If Activity Event persistence fails, the trace still records the failure.
- If trace-file persistence fails, the activity event still records the user/debug-visible failure when applicable.
- Do not duplicate full activity metadata into trace spans; keep enough IDs to join records during diagnostics.

## Redaction And Truncation

`IbudoDiagnostics` owns a runtime trace redactor that follows the Activity Event redaction policy. The redactor should remain a separate wrapper because runtime traces use `RuntimeTraceSpanRecord` and `RuntimeTraceAttributeValue`, while Activity Events use `ActivityEventDraft` and `ActivityMetadataValue`.

The shared sensitive-data policy belongs in `IbudoCore`, where both `IbudoStorage` and `IbudoDiagnostics` can depend on it without crossing module boundaries. The shared helper should be generic: it must not reference Activity Event or Runtime Trace record types.

- Redact secret-like keys: `token`, `secret`, `password`, `authorization`, `api_key`, `private_key`, `credential`.
- Normalize case and separators so equivalent keys such as `apiKey`, `api_key`, `api-key`, and `api.key` use the same policy.
- Redact bearer/basic authorization-looking substrings in string values.
- Truncate long attribute values.
- Truncate total serialized attributes and event payloads.
- Replace invalid or oversized attribute maps with a diagnostic marker.
- Treat paths, repo roots, host aliases, action IDs, pane IDs, and diagnostic codes as allowed diagnostic context.

Runtime traces may include stderr snippets, hook output snippets, paths, and host aliases when useful. They must not include secrets, full terminal output, full command output, full terminal buffers, browser cookies, auth headers, private keys, or environment dumps.

Required implementation split:

| Component | Responsibility |
| --- | --- |
| `IbudoCore` shared helper | Sensitive key detection, authorization-looking string redaction, and generic truncation helpers. |
| `ActivityEventRedactor` | Activity-event-specific wrapper, field limits, metadata value conversion, and existing Activity Event replacement style. |
| `RuntimeTraceRedactor` | Runtime-trace-specific wrapper, trace attribute/event limits, event count bounds, error text redaction, and runtime trace replacement style. |

## Recorder API

Expose a small sync-friendly API:

```text
RuntimeTraceRecorder.startSpan(name, category, attributes, parent)
RuntimeTraceSpan.addEvent(name, attributes)
RuntimeTraceSpan.finish(status, attributes)
RuntimeTraceSpan.fail(error, attributes)
RuntimeTraceRecorder.recordCompletedSpan(record)
RuntimeTraceRecorder.flush()
```

The writer may flush asynchronously on a utility queue, but tests need deterministic `flushForTesting`.

For ergonomic call sites, add scoped helpers:

```text
withSpan(name, category, attributes) throws -> Result
withAsyncSpan(name, category, attributes) async throws -> Result
```

These helpers should finish spans on success, failure, and cancellation. They should preserve parent context through explicit parameters, not hidden global mutable state.

## App Integration

Wire the first implementation narrowly:

1. Resolve diagnostics paths before configuration and storage bootstrap.
2. Create `RuntimeTraceRecorder` with retention from effective config when config is available; use default retention before config loads.
3. Replace `AppLifecycleLogger.shared` call sites with a lifecycle recorder that writes OSLog and trace spans where appropriate.
4. Wrap existing startup phases that already exist in code: configuration bootstrap, storage bootstrap, runtime bootstrap, and command routing bootstrap.
5. Wrap command palette/action dispatch so dispatch results and Activity Event records share trace IDs.
6. Keep Activity Event Store as the durable event store; do not move activity persistence into `IbudoDiagnostics`.
7. Retain the diagnostics recorder in `IbudoRuntime` so future pane, terminal, Git, SSH, and browser runtime code can receive scoped recorders.

If tracing setup fails, launch continues with OSLog-only lifecycle logging and records an activity event when the Activity Store is available.

## Tests

Unit tests should cover:

- trace ID/span ID generation is unique and copied through parent-child contexts
- span records serialize as one valid NDJSON object per line
- successful spans include duration and status
- failed spans include failure status and redacted error detail
- cancellation records `cancelled`
- attributes and events are redacted and truncated
- writer creates the logs directory
- writer rotates by size
- writer prunes by retention days
- writer drops pending lines above the bounded queue and reports the drop count
- `flushForTesting` makes file output deterministic
- startup bootstrap spans are produced for configuration, storage, runtime, and command routing
- action dispatch activity records receive matching `traceID` and `spanID`
- synthetic pane lifecycle spans can be recorded without pane runtime implementation
- synthetic async service spans can record task IDs, stale-result discard events, and failures
- module boundary tests confirm `IbudoDiagnostics` does not import storage, app shell, SwiftUI, AppKit, WebKit, SQLite, libghostty, or external process APIs

Focused verification should run diagnostics tests first, then activity/event correlation tests, then the full scheme.

## Completion Evidence

`activity-diagnostics.02` is complete when:

```text
Runtime traces/logs are written outside SQLite.
Trace files are local NDJSON under ~/Library/Logs/Ibudo.
Trace files are bounded by size, pending queue limits, and retention.
Startup spans for configuration, storage, runtime, and command routing are inspectable.
Action dispatch spans are inspectable and include stable action/context/diagnostic fields.
Failure records include trace IDs and span IDs.
Activity events produced inside traced flows include matching trace IDs and span IDs.
Pane lifecycle and async service recorder APIs exist with focused tests.
Secrets and oversized payloads are redacted/truncated before trace persistence.
OSLog remains available for lifecycle and writer-failure messages.
xcodebuild test passes.
git diff --check passes.
```

## Exclusions

Excluded from `activity-diagnostics.02`:

- diagnostics panel UI
- diagnostics export archive
- CLI diagnostics/event stream
- Activity Log pane/sidebar UI
- notification records or toasts
- crash reporter integration
- remote telemetry
- OpenTelemetry export
- metrics persistence
- terminal runtime implementation
- Git/GitHub runtime implementation
- SSH/helper runtime implementation
- browser runtime implementation
- full startup coordinator rewrite
- TOML settings beyond using existing `storage.runtime_log_retention_days`
