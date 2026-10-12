# Activity diagnostics panel implementation plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Complete activity-diagnostics.03 in the existing Activity right sidebar with readable app-wide activity history first and safe diagnostics available as a secondary view.

**Architecture:** Reuse the action context resolver, activity store, database summary, runtime stores, and typed bridge events. Pure report projections exclude sensitive input; an app-owned reader supplies an observable sidebar controller. Reads inspect current state without probing tools or retargeting the sidebar.

**Tech stack:** Swift 6, SwiftUI/AppKit, GRDB 7.11.0, existing NDJSON tracing and SQLite activity storage.

**Source spec:** docs/specs/2026-06-02-ibudo-task-catalog.md, activity-diagnostics.03.

## October 9 correction, current execution contract

The initial report-first UI failed product acceptance. The tasks below record the original infrastructure work; this correction supersedes their report-first presentation and failure-only activity projection.

One implementation worker owns the cohesive data-to-sidebar change, followed by independent spec and quality reviews. The orchestrator owns documentation and live IbudoDebug acceptance.

1. Add bounded asynchronous all-status history and older-page reads using existing storage. Observe persisted changes only while history is visible. Keep prior rows with error/retry feedback if a read fails.
2. Preserve sanitized human summary/message, outcome, category, time, legitimate diagnostic codes and recovery in a dedicated presentation model. Omit raw metadata, identities and remote payloads. Keep the strict diagnostics copy boundary.
3. Render compact expandable event rows by default. Provide secondary diagnostics in the same sidebar with collapsed report sections, existing refresh/copy, and passive context reads. Keep native-tab routing and actual sidebar visibility fixes.
4. Add bounded traces for history reads, navigation and paging. Deduplicate activity evidence for failures; successful refreshes must not create activity rows recursively.
5. Verify data ordering, all outcomes, bounds, live observation/cancellation, stale reads, redaction, navigation and existing diagnostic copy. Build and inspect the actual sidebar with representative persisted Debug events, live updates, details, older history and native tabs. Re-run file-length lint and diff check.

No new schema, filters, notification system, export, external stream API, branch, worktree or commit. Retain existing infrastructure and limit changes to this correction.

## Original infrastructure decisions

- Replace the existing Activity placeholder in RightSidebarView. Use appGlobal context strategy. No new window, pane, target selector, pinned inspection session, or per-pane/tab/workspace diagnostics store.
- The Activity panel combines action/terminal context, database summary, recent failures, service health, and bounded global lifecycle evidence. Capture time distinguishes a snapshot from current state.
- Copy Action Context preserves the invoking action context. Panel refresh uses a passive current snapshot and never starts tmux/nvim/SSH work. Opening diagnostics must not change the terminal selection or command delivery target.
- Use explicit safe projections for both visible and copied data. Remote fields are provider/state/reason enums, freshness, bounded counts and generation presence. Never display/copy raw remote paths, hosts, IDs, tokens, registrations, payloads, stdout/stderr or arbitrary error/request strings. Local context should remain useful through provider, cwd presence/equality, capability and focus-role relationships without copying arbitrary titles or strings.
- Retain app-wide invalidation evidence because current bridge snapshots are discarded. Record observed reasons and generation-presence transitions, without inventing trust/authentication states.
- Refresh success is a trace, not a new activity row on every refresh. Record low-volume explicit copy outcomes and failures as appropriate. Observability contains safe codes/counts/timing, not report payloads, and must not cause recursive activity growth.
- No schema migration, event-stream/CLI work, notification work, archive export, maintenance actions, or unrelated refactors.
- The user's explicit sidebar direction supersedes contradictory prose excluding Activity from the sidebar; reconcile those docs.

## Task 1: Safe report and storage readers

Ownership: create focused pure report/projection types in IbudoCore/Diagnostics and IbudoCommands as needed; modify the existing context formatter; add a narrow asynchronous diagnostics reader in IbudoStorage; tests in corresponding SwiftPMTests targets.

Contract:
- Bounded typed report data and deterministic copying. Resolve provider selection, local/remote cwd presence and relationships, focus-role relationships, capabilities, stale/unavailable states, generation presence.
- Read remote status from resolved providerStatuses, not local-only tmux/nvim snapshots. SSH capability state comes from the owning SSH context when available. Distinguish fresh-but-unselectable tools from selected tools.
- Async database reads return safe schema/applied-migration/table-count/recovery summaries and a bounded newest-first failed-activity list. Report storage read failure distinctly from an empty list. Reuse query logic, not a duplicate persistence system.
- Omit database/recovery paths and raw event context/messages/metadata. Only allowlisted failure fields enter presentation. Treat diagnostic codes/action IDs as untrusted strings unless validated against a safe representation.
- Correct summary coverage for owned SSH tables if exposed. Do not claim pending migrations are zero based on the existing hardcoded empty array; use authoritative bootstrap metadata or omit that claim.
- Preserve existing command ID diagnostics.copy_action_context and captured-context behavior.

Evidence: focused SwiftPM suites for projections/formatter/storage including sentinel exclusion, bounds, local/remote provider cases, failed-event ordering and empty/error states. No SwiftPM code coverage. Run repository file_length check before reporting completion.

## Task 2: Runtime diagnostics and observability

Ownership: IbudoDiagnostics narrow writer health/lifecycle data; terminal registry typed event integration; app diagnostics reader/composition under Ibudo/Diagnostics; focused SwiftPM and component tests. Task 1 types are the shared contract.

Contract:
- Assemble a passive app-wide diagnostics snapshot from existing runtime state and async storage reader. Include actual states for storage, trace writer, terminal/SSH capability/bridge, and available file-search/Git/ports stores. Unknown/unavailable is explicit; a historical error is not current health.
- Provide a bounded app-wide typed lifecycle buffer at real bridge/invalidation boundaries. Preserve existing trace recording and subscribers. Report heartbeat expiry, transport loss, generation end/replacement, and restore clearing evidence without raw ownership IDs.
- Preserve startup storage recovery metadata and restore outcome needed for the panel. Show no-live-registration restore state without persisting live tool identities.
- Expose a safe trace writer health snapshot with queue/drop/failure state using existing synchronization. Do not expose test APIs or scan unbounded log files.
- Trace diagnostics open/refresh/copy outcomes through existing recorder; persist low-volume copy/failure activity events through the established recorder/store. No report contents in logs.
- No network probes or helper restarts caused by reading diagnostics.

Evidence: tests for history bounds and invalidation retention, writer health, passive projection, unavailable storage/runtime, and observability privacy. Component tests must use just focused-test with shared DerivedData and serial execution. Run file_length check.

## Task 3: Activity sidebar integration and acceptance

Ownership: new cohesive controller/view under IbudoAppShell/Diagnostics; RightSidebarView/MainWindowView and app/native-tab composition; necessary command wiring; project.yml/generated project; related tests and task/architecture documentation.

Contract:
- Replace Diagnostics store pending with usable diagnostics in the existing Activity slot. App-wide data; no scope selectors or window. Integrate all native workspace-tab windows.
- Present readable sections, bounded failure/lifecycle rows, refresh/loading/empty/error states, captured time and copy feedback. Fit existing sidebar style and widths; use native accessibility labels and keyboard behavior.
- Load on opening and explicit refresh; do not poll while hidden. Cancel/discard stale async responses after close or superseding refresh. Do not alter workspace/pane selection, delivery target, or create diagnostic-only focus machinery.
- Wire Task 2 observability at actual UI actions, including failed copy/read outcomes, without duplication.
- Update contradictory product/ADR placement guidance and .03 design/completion/ledger evidence truthfully. Historical documents may carry a short supersession note rather than rewritten history.

Evidence: focused controller/composition tests, generated-project build, full repository file_length, diff check, and runtime inspection in IbudoDebug only. Verify Activity opening, populated sections, refresh, copied privacy-safe text, switching native tabs with global data, close/reopen, and traces/activity rows. Real remote reconnect/restore if a safe Debug scenario exists; otherwise automated lifecycle coverage plus an explicit runtime verification limitation.

## Execution and verification rules

- Use named implementation_worker, spec_reviewer, quality_reviewer agents. One implementation worker at a time. Spec compliance precedes quality review for each task; fix and re-review blocking findings. Final quality review covers integration.
- Work in /Users/asyl/Documents/ibudo on main, as explicitly requested. Do not create worktrees or branches. No commits, pushes or PRs without explicit user instruction.
- Use existing justfile Xcode workflows, shared ~/Library/Developer/Xcode/DerivedData/ibudo-dev, -enableCodeCoverage NO, -parallel-testing-enabled NO. Do not run simultaneous builds/tests against shared build state.
- Pure tests stay in SwiftPM; app runtime tests use the existing component/hosted split. New Xcode source files require just generate, plus project.yml changes when membership needs them.
- swiftlint lint --no-cache --only-rule file_length must exit successfully. Do not suppress or alter limits; keep new ownership cohesive and avoid growing near-limit files unnecessarily.
- Never operate the user's working Ibudo app. IbudoDebug is authorized for testing. Do not delete/reset existing Debug user data without necessity; prefer non-destructive checks.
- No large temporary build directories. Verification logs belong in a stable ignored project-local directory.
- Replan only if existing runtime ownership cannot provide required facts without changing unrelated behavior or if a requirement conflicts with the explicit app-wide sidebar scope.

## Completion evidence

All six catalog criteria must be covered by tests or observed Debug behavior. Record actual commands/results, privacy checks, traces/activity outcomes, known limitations, and review approvals. Do not mark .03 complete based on source inspection alone.
