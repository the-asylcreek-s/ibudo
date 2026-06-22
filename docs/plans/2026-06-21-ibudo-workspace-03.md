# Ibudo Workspace 03 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Persist user-managed workspaces as resettable session state, migrate legacy `"default"` session data into `base`, and return a workspace-shaped restore plan without applying restored runtime state on production launch.

**Architecture:** `IbudoStorage` owns the workspace-aware `session_*` schema and raw row transport. The app target owns versioned payloads, snapshot projection from `WorkspaceStore`, restore planning, write coordination, trace/activity evidence, and startup planning. Runtime workspaces remain owned by `WorkspaceStore`; this plan only prepares and proves the persisted hierarchy.

**Tech Stack:** Swift 6, GRDB, Swift Testing, XCTest, SwiftUI/AppKit runtime bootstrap seams, `IbudoStorage`, `IbudoPaneRuntime`, `IbudoCommands`, `IbudoDiagnostics`, XcodeGen, `just`.

**Source Spec:** `docs/specs/2026-06-21-ibudo-workspace-03-design.md`

---

## Constraints

- Do not commit unless explicitly requested.
- Keep this task inside `workspace.03: Workspace Session Persistence`.
- Do not add or redesign workspace UI, workspace shortcuts, native workspace menus, command-palette workspace rows, rename/delete prompts, workspace drag reorder, workspace-specific cwd/env/repo defaults, multi-window behavior, or last-tab-close policy.
- Do not add new workspace actions. Use the completed `workspace.create`, `workspace.select`, `workspace.rename`, `workspace.delete`, `workspace.next`, and `workspace.previous` action surface only for durable write policy.
- Do not apply restored workspace/tab/pane state to production app startup.
- Do not launch restored terminal or SSH panes, restore live processes, replay commands, restore scrollback, or rerun pane startup commands.
- Do not make workspaces durable outside resettable session state.
- Do not store user-authored title data outside existing reset boundaries.
- Do not persist composer drafts after normal app restart.
- Preserve existing terminal environment sanitization from structural session persistence.
- Preserve startup row protection: no empty or half-restored snapshot may overwrite saved rows before the first real durable replacement write.
- UI verification is user-owned. Use tests, traces, source scans, and SQLite inspection as agent evidence; do not claim visual signoff.
- Reset must clear only resettable session rows and must preserve snippets, activity events, notifications, command usage, recent locations, Git/GitHub cache, file/search indexes, config, keymaps, secrets, and storage recovery events.
- Project instructions require elevated permissions for direct `swift`, `swift-format`, `swiftlint`, `xcodebuild`, `xcodegen`, and `just` commands when the executor environment supports explicit escalation.
- Run Xcode tests with `-enableCodeCoverage NO`; the `just focused-test` recipe already applies the shared DerivedData path and serial test flags.
- After adding, moving, or deleting source/resource/test files that Xcode must compile, update `project.yml` and run `just generate`.
- Leave unrelated dirty or untracked files untouched.

## Repo Reconciliation

- Verified source spec: `docs/specs/2026-06-21-ibudo-workspace-03-design.md`.
- Verified catalog entry: `docs/specs/2026-06-02-ibudo-task-catalog.md` defines `workspace.03` as storage/restore work for workspace list, order, names, default flag, selected workspace, per-workspace selected tab, legacy `"default"` migration, workspace restore records, invalid/missing `base` recovery, and reset clearing workspace rows.
- Verified completion tracker: `workspace.01`, `workspace.02`, and `storage-restore.02` are complete; `workspace.03` is not started.
- Verified workspace runtime model exists: `IbudoPaneRuntime/Workspaces/WorkspaceStore.swift` owns `workspaces`, `selectedWorkspaceID`, `defaultWorkspaceID = "base"`, per-workspace `WorkspaceTabStore`s, create/select/rename/delete/next/previous, compact indexes, and deletion planning/commit.
- Verified workspace action surface exists: `Ibudo/WorkspaceActionRuntimeHandlers.swift` routes the six `workspace.*` actions through app runtime; SwiftPM command tests already cover action IDs and payload validation.
- Verified current storage schema is flat: `IbudoStorage/InitialSchemaMigration.swift` creates `session_windows`, `session_workspace_tabs`, `session_pane_tabs`, and `session_layout_snapshots`; there is no `session_workspaces` table, no `selected_workspace_id` column, and no `workspace_id` row column.
- Verified migration registry: `IbudoStorage/DatabaseBootstrapper.swift` registers `.initialSchema`, `.commandUsageSchema`, and `.activityEventsSchema` only.
- Verified row transport: `IbudoStorage/Session/SessionRecords.swift` has no workspace row type; `SessionWindowRow` has no selected workspace column; `SessionWorkspaceTabRow` has no owning workspace column.
- Verified `SessionStore` currently reads, replaces, and resets only the four flat session tables.
- Verified summary surface: `DatabaseSummaryStore.defaultKnownTables` does not include `session_workspaces`.
- Verified app payloads are V1 and tab-centric: `SessionWindowPayloadV1` carries `workspaceID` and `selectedWorkspaceTabID`; `SessionWorkspaceTabPayloadV1` carries payload-only `workspaceID`.
- Verified current projection source is selected-tab-store based: `SessionSnapshotProjection.snapshot(from: WorkspaceTabStore, ...)` writes `workspaceID = "default"`.
- Verified current restore plan is flat: `SessionRestorePlan` exposes `selectedTabID` and `tabs`.
- Verified current planner decodes windows, workspace-tab rows, panes, and layouts into flat restored tabs and warnings.
- Verified current persistence coordinator writes from `SessionPersistenceWriteSnapshot(workspaceTabStore:isBaseCompatible:)` and skips non-base selected stores through `non_base_workspace_legacy_session_write`.
- Verified durable write policy includes workspace-tab and pane actions, not the existing workspace actions.
- Verified startup restore planning is read-only: `AppSessionRestoreBootstrap.plan(...)` builds a plan and trace/activity evidence; `RuntimeLaunchBootstrapSessionRestoreTests` prove saved rows are preserved before a durable action.
- Verified test membership: `SessionRestorePlannerTests`, `SessionSnapshotProjectionTests`, `SessionPersistenceCoordinatorTests`, `IbudoAppDispatchSupportSessionPersistenceTests`, `RuntimeLaunchBootstrapSessionRestoreTests`, and `RuntimeLaunchBootstrapTests` are already in `IbudoComponentTests`; SwiftPM storage and pane-runtime tests are directory-backed through `Package.swift`.
- Verified command recipes: `just focused-test` and Xcode test recipes use `-enableCodeCoverage NO`, serial testing, and `~/Library/Developer/Xcode/DerivedData/ibudo-dev`; `just session-restore-sqlite-inspection-test` currently inspects only the flat session tables.

## File And Ownership Map

- Modify: `IbudoStorage/DatabaseMigration.swift`
  - Owns migration representation if the workspace migration needs a Swift backfill operation in addition to SQL statements.
- Modify: `IbudoStorage/MigrationRunner.swift`
  - Owns transactional execution of statement-only and operation-backed migrations.
- Modify: `IbudoStorage/InitialSchemaMigration.swift`
  - Owns the new workspace session schema migration.
- Modify: `IbudoStorage/DatabaseBootstrapper.swift`
  - Owns registering the new migration after existing migrations.
- Modify: `IbudoStorage/DatabaseSummaryStore.swift`
  - Owns row-count visibility for `session_workspaces`.
- Modify: `IbudoStorage/Session/SessionRecords.swift`
  - Owns `SessionWorkspaceRow`, selected workspace on window rows, owning workspace on workspace-tab rows, and `SessionRowSnapshot.workspaces`.
- Modify: `IbudoStorage/Session/SessionStore.swift`
  - Owns read/replace/reset transport for workspace-aware session rows.
- Modify: `SwiftPMTests/IbudoStorageSwiftPMTests/SessionStoreSwiftPMTests.swift`
  - Proves migration, row transport, rollback, row counts, reset, and legacy readability.
- Modify: `Ibudo/SessionPayloads.swift`
  - Owns `SessionWorkspacePayloadV1`, `SessionWindowPayloadV2`, `SessionWorkspaceTabPayloadV2`, and legacy V1 decode compatibility.
- Modify: `Ibudo/SessionRestorePlan.swift`
  - Owns workspace-shaped restore records and selected-workspace plan state.
- Modify: `Ibudo/SessionRestorePlanner.swift`
  - Owns workspace-aware decode, validation, pruning, recovery, warnings, and legacy `"default"` mapping.
- Modify: `IbudoTests/TestSupport/SessionRestoreFixture.swift`
  - Owns reusable legacy and workspace-aware session row fixtures.
- Modify: `IbudoTests/SessionRestorePlannerTests.swift`
  - Proves workspace-aware planning, legacy mapping, selection fallback, pruning, and recovery.
- Modify: `IbudoPaneRuntime/Workspaces/WorkspaceModels.swift`
  - Owns any restored-workspace input model required by `WorkspaceStore` construction.
- Modify: `IbudoPaneRuntime/Workspaces/WorkspaceStore.swift`
  - Owns restored `WorkspaceStore` construction or equivalent production-ready factory.
- Modify: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceStoreSwiftPMTests.swift`
  - Proves restored workspace hierarchy construction and allocator safety.
- Modify: `Ibudo/SessionSnapshotProjection.swift`
  - Owns projection from `WorkspaceStore` into workspace-aware `SessionRowSnapshot`.
- Modify: `Ibudo/SessionPersistenceCoordinator.swift`
  - Owns snapshot capture, durable write policy, startup/reset suppression, trace counts, and failed-write behavior.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  - Owns wiring the workspace-aware snapshot provider while keeping runtime launch fresh/default.
- Modify: `Ibudo/IbudoAppDispatchSupport.swift`
  - Owns post-dispatch and workspace-tab mutation observers that trigger persistence.
- Modify: `IbudoTests/SessionSnapshotProjectionTests.swift`
  - Proves full workspace snapshot projection and preservation of existing projection invariants.
- Modify: `IbudoTests/SessionPersistenceCoordinatorTests.swift`
  - Proves write policy, debounce capture, startup/reset suppression, failure safety, and removal of the normal non-base flat-write skip path.
- Modify: `IbudoTests/IbudoAppDispatchSupportSessionPersistenceTests.swift`
  - Proves successful runtime dispatch writes workspace-aware snapshots exactly once.
- Modify: `Ibudo/AppSessionRestoreBootstrap.swift`
  - Owns restore-plan trace/activity attributes for workspace-shaped plans.
- Modify: `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift`
  - Proves startup planning remains read-only and does not seed production runtime.
- Modify: `IbudoTests/RuntimeLaunchBootstrapTests.swift` and `IbudoTests/RuntimeLaunchBootstrapTests+WorkspaceTabs.swift`
  - Prove runtime persistence wiring around existing workspace operations when needed.
- Modify: `justfile`
  - Owns SQLite inspection output for workspace-aware session rows.
- Generated/config: `project.yml`
  - Modify only if new Xcode test files are created or target membership changes.

## Contract Shapes

The workspace-aware session schema is contractual:

```text
session_windows
  id
  selected_workspace_id
  payload
  updated_at

session_workspaces
  id
  window_id
  position
  payload
  updated_at

session_workspace_tabs
  id
  window_id
  workspace_id
  position
  payload
  updated_at

session_pane_tabs
  id
  workspace_tab_id
  position
  kind
  payload
  updated_at

session_layout_snapshots
  workspace_tab_id
  layout_version
  payload
  updated_at
```

The workspace payload fields are contractual:

```text
SessionWorkspacePayloadV1
  version = 1
  workspaceID
  name
  isDefault
  selectedWorkspaceTabID
  createdAt
  updatedAt
```

The normal post-implementation write formats are:

```text
SessionWindowPayloadV2
  version = 2
  selectedWorkspaceID
  windowFrame
  isMiniaturized
  isFullscreen
  updatedAt

SessionWorkspaceTabPayloadV2
  version = 2
  workspaceID
  workspaceTabID
  generatedTitle
  lastProgramTitle
  focusedPaneContentID
  lastFocusedTerminalLikePaneContentID
  focusHistory
  sidebarState
  createdAt
  updatedAt
```

The restore plan shape is contractual:

```text
SessionRestorePlan
  mode
  window
  selectedWorkspaceID
  workspaces: [WorkspaceRestoreRecord]
  restoredTerminalPaneIDs
  warnings
  preservesExistingRowsOnFreshStartup

WorkspaceRestoreRecord
  id
  index
  name
  isDefault
  selectedWorkspaceTabID
  tabs: [WorkspaceTabRecord]
  warnings
```

Preferred model/API names above may be adapted to local naming conventions, but the row columns, payload fields, restore-plan concepts, and observable behavior must stay equivalent.

## Task 1: Add Workspace Session Schema And Row Transport

**Goal:** SQLite schema, row models, summary counts, and `SessionStore` can read/write/reset workspace-aware session rows while preserving legacy rows safely.

**Files / Ownership:**

- Modify: `IbudoStorage/DatabaseMigration.swift`
- Modify: `IbudoStorage/MigrationRunner.swift`
- Modify: `IbudoStorage/InitialSchemaMigration.swift`
- Modify: `IbudoStorage/DatabaseBootstrapper.swift`
- Modify: `IbudoStorage/DatabaseSummaryStore.swift`
- Modify: `IbudoStorage/Session/SessionRecords.swift`
- Modify: `IbudoStorage/Session/SessionStore.swift`
- Modify: `SwiftPMTests/IbudoStorageSwiftPMTests/SessionStoreSwiftPMTests.swift`

**Contract Delta:**

- Add a new migration after the existing three migrations.
- Add `session_windows.selected_workspace_id`.
- Add `session_workspace_tabs.workspace_id`.
- Add `session_workspaces` with `id`, `window_id`, `position`, `payload`, and `updated_at`.
- Backfill existing flat session data into one canonical `base` workspace row when legacy session rows exist.
- Backfilled legacy `session_windows.selected_workspace_id` is `base`.
- Backfilled legacy `session_workspace_tabs.workspace_id` is `base`.
- The canonical `base` workspace payload uses `workspaceID = "base"`, `name = "base"`, `isDefault = true`, and a selected tab derived from the valid legacy selected tab when possible, otherwise the first valid legacy workspace-tab row.
- Existing legacy window, workspace-tab, pane, and layout payloads are not destructively rewritten during migration.
- `SessionWorkspaceRow` is added to `SessionRowSnapshot`.
- `SessionWindowRow` carries `selectedWorkspaceID`.
- `SessionWorkspaceTabRow` carries `workspaceID`.
- `SessionStore.currentSessionRows()` returns windows, workspaces, workspace tabs, panes, and layouts in deterministic order.
- `SessionStore.replaceCurrentSession(...)` replaces all resettable session rows in one transaction.
- Replacement failure preserves the complete previous saved session.
- `SessionStore.resetSessionRestore()` deletes `session_workspaces` plus the existing resettable session tables only.
- `DatabaseSummaryStore.defaultKnownTables` includes `session_workspaces`.

**Required Evidence:**

- Red first:
  - Add storage tests for migration columns/table, base backfill from legacy rows, row transport, rollback, row count, reset, and malformed timestamp handling for workspace rows.
  - `swift test --filter IbudoStorageSwiftPMTests`
- Green after implementation:
  - `swift test --filter IbudoStorageSwiftPMTests`
- Expected passing evidence:
  - Migrated fresh databases expose `session_workspaces`, `selected_workspace_id`, and `workspace_id`.
  - Legacy flat rows migrate to `base` without rewriting payload JSON.
  - Row count summary reports `session_workspaces`.
  - Reset clears workspace rows and preserves every non-session table already covered by storage tests.
  - Duplicate or invalid replacement rows roll back the whole replacement.

**Implementation Guidance:**

- Prefer a narrow operation-backed migration only if SQL-only statements cannot safely parse the legacy selected tab for backfill. Keep existing statement-only migrations unchanged.
- Keep migration execution transactional through `MigrationRunner`.
- Add indexes that match read order and ownership, such as `session_workspaces(window_id, position)` and `session_workspace_tabs(workspace_id, position)`.
- Keep timestamp parsing behavior consistent with existing fractional, non-fractional, and epoch-fallback handling.

**Allowed Freedom:**

- The migration may use SQL JSON extraction or a Swift backfill operation if tests prove the same backfill behavior.
- Exact index names may follow existing naming style.

**Do Not Change:**

- Do not rewrite legacy payloads during migration.
- Do not clear non-session tables during reset.
- Do not change storage recovery behavior for corrupt databases.

**Replan If:**

- The installed SQLite/GRDB build cannot support the chosen backfill mechanism.
- Existing production databases can contain multiple window rows with incompatible selected-tab state that cannot be deterministically mapped to one canonical `base` row.

## Task 2: Add Workspace Payloads And Restore Plan Shape

**Goal:** App payload models and restore plan types can represent workspace-aware rows while continuing to decode legacy V1 flat payloads.

**Files / Ownership:**

- Modify: `Ibudo/SessionPayloads.swift`
- Modify: `Ibudo/SessionRestorePlan.swift`
- Modify: `IbudoTests/TestSupport/SessionRestoreFixture.swift`
- Modify: `IbudoTests/SessionRestorePlannerTests.swift`
- Modify: `IbudoTests/SessionSnapshotProjectionTests.swift`
- Modify as needed: tests that currently assert `selectedTabID` or `tabs` directly.

**Contract Delta:**

- Add `SessionWorkspacePayloadV1`.
- Add `SessionWindowPayloadV2`.
- Add `SessionWorkspaceTabPayloadV2`.
- Continue decoding `SessionWindowPayloadV1` and `SessionWorkspaceTabPayloadV1`.
- Legacy V1 `workspaceID = "default"` maps to `WorkspaceStore.defaultWorkspaceID`.
- New writes use actual workspace IDs, including `base`, not `"default"`.
- Replace plan completion shape from flat `selectedTabID` and `tabs` to `selectedWorkspaceID` and workspace records.
- Preserve `mode`, `window`, `restoredTerminalPaneIDs`, `warnings`, and `preservesExistingRowsOnFreshStartup`.
- `RestoredSessionWindow` no longer owns selected tab state as the primary restore selection; selected workspace is plan-level and selected tab is per workspace.
- Test fixtures can build both legacy flat row snapshots and workspace-aware row snapshots.

**Required Evidence:**

- Red first:
  - Update focused planner/projection tests so references to flat plan selection fail until the plan shape exists.
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/SessionRestorePlannerTests'`
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/SessionSnapshotProjectionTests'`
- Green after implementation:
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/SessionRestorePlannerTests'`
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/SessionSnapshotProjectionTests'`
- Expected passing evidence:
  - Fixture rows can encode a window selected workspace, workspace rows, owning workspace-tab rows, panes, and layouts.
  - Legacy fixture rows still decode as legacy inputs.
  - Tests no longer rely on flat `plan.selectedTabID` and `plan.tabs` as the public completion shape.

**Implementation Guidance:**

- Preferred shape: use small decoded wrapper enums internally so planner code can normalize V1/V2 payloads without spreading version checks across validation.
- Keep payload models app-owned because they reference `IbudoPaneRuntime` concepts.
- Keep `SessionPanePayloadV1` and `SessionLayoutPayloadV1` unless implementation proves a workspace row ownership field is required there.

**Allowed Freedom:**

- Internal decoded wrapper names are adaptable.
- The restore plan may keep computed compatibility helpers for temporary test migration only if production behavior and final tests assert the workspace-shaped fields.

**Do Not Change:**

- Do not add title overrides or user-authored durable fields.
- Do not add composer draft restore.
- Do not change pane or layout payload semantics unless needed for workspace ownership validation.

**Replan If:**

- Existing app code requires a flat `SessionRestorePlan` API in production paths that cannot be adapted without applying runtime restore.

## Task 3: Plan Workspace-Aware Restore And Recovery

**Goal:** `SessionRestorePlanner` validates workspace-aware rows, maps legacy `"default"` data into `base`, prunes invalid records, recovers usable workspaces, and emits inspectable warnings without crashing.

**Files / Ownership:**

- Modify: `Ibudo/SessionRestorePlanner.swift`
- Modify: `Ibudo/SessionRestorePlan.swift`
- Modify: `IbudoTests/TestSupport/SessionRestoreFixture.swift`
- Modify: `IbudoTests/SessionRestorePlannerTests.swift`

**Contract Delta:**

- Restore planning prefers workspace-aware rows when `session_workspaces` is present.
- Legacy flat rows with no workspace rows synthesize only one `base` workspace as recovery compatibility.
- Normal migrated legacy databases with session data contain a real `base` workspace row.
- Exactly one final `base` workspace exists.
- Final `base` has index `1`, name `base`, and `isDefault = true`.
- Workspace indexes compact from restored workspace row order.
- Workspace-tab indexes compact within each workspace.
- Pane indexes compact within each workspace tab.
- Selected workspace resolves from `session_windows.selected_workspace_id` when valid, otherwise window payload when valid, otherwise `base` with a warning.
- Each workspace selected tab resolves from its workspace payload when valid, otherwise the first valid tab in that workspace.
- Row keys and mirrored payload fields must match before records are accepted.
- Workspace row `id` must match payload `workspaceID`; mismatch warns and prunes that workspace row plus owned tab/pane/layout rows, except invalid `base` still triggers `base` recovery.
- Workspace-tab row `id` must match payload `workspaceTabID`; mismatch warns and prunes that tab plus owned pane/layout rows, with per-workspace tab recovery if needed.
- Workspace-tab row `workspace_id` must match payload `workspaceID`; mismatch warns and prunes that tab plus owned pane/layout rows, with per-workspace tab recovery if needed.
- When `session_windows.selected_workspace_id` and decoded window payload selected workspace disagree, warn and recover only selection: use the valid row selected workspace if possible, otherwise the valid payload selected workspace, otherwise `base`.
- Duplicate `base` rows keep the valid canonical `base` workspace data, prune duplicate `base` rows and their owned rows, and warn.
- Default `base` workspace recovery runs only when no valid canonical `base` can be kept.
- A kept `base` with no valid tabs preserves its workspace data and recovers only its tab/pane contents to one default workspace tab and one local terminal pane.
- Invalid non-default workspace rows are dropped with warnings.
- Valid non-default workspaces with no valid tabs recover with one default workspace tab and one local terminal pane.
- Workspace tabs whose `workspace_id` references no valid workspace are pruned with warnings.
- Existing layout, pane, focus, sidebar, terminal context, environment sanitization, and unsupported pane-kind pruning rules continue to apply inside each workspace.
- Recovered/default terminal panes are not included in `restoredTerminalPaneIDs`.
- `restore_on_startup = "empty"` returns disabled/default planning without deleting saved rows and preserves existing rows.

**Required Evidence:**

- Red first:
  - Add or update planner tests for legacy mapping, multi-workspace planning, selected workspace, selected tabs, invalid selected workspace, invalid selected tab, missing/invalid `base` recovery, duplicate `base` canonical-data preservation and duplicate pruning warnings, empty kept-`base` tab recovery, invalid non-default workspace pruning, missing workspace references, workspace row ID/payload mismatch, workspace-tab row ID/payload mismatch, workspace-tab row workspace ownership/payload mismatch, window selected-workspace row/payload mismatch, and disabled restore row preservation.
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/SessionRestorePlannerTests'`
- Green after implementation:
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/SessionRestorePlannerTests'`
- Expected passing evidence:
  - Legacy `"default"` rows plan as `base`.
  - Workspace-aware rows plan multiple workspaces in persisted order.
  - Duplicate `base` rows preserve the valid canonical `base` workspace data and warn while pruning duplicates.
  - Missing/invalid `base` triggers default workspace recovery; a valid but empty kept `base` preserves workspace data while recovering tab/pane contents.
  - Row-key/payload mismatches emit warnings and prune or recover only the smallest invalid scope.
  - Invalid data produces warnings and local recovery, not a crash or whole-session discard when valid workspaces remain.
  - Existing pane/layout/focus/terminal context pruning tests still pass against the workspace-shaped plan.

**Implementation Guidance:**

- Normalize rows into planned workspace, tab, pane, and layout records before building runtime records.
- Keep warning codes distinct enough for tests and trace/activity filtering.
- Prefer pruning the smallest invalid scope: workspace row, tab row, pane row, or layout row.
- Reuse current `buildTab`, `validLayout`, `recoveredLayout`, `recoveredPane`, `focusState`, and generated-title compaction logic where possible.

**Allowed Freedom:**

- Warning message text may change, but warning codes must be stable enough for tests and diagnostics.
- Internal helper decomposition is adaptable.

**Do Not Change:**

- Do not make planner launch terminal or SSH runtime.
- Do not apply window frame/fullscreen state to live windows.
- Do not delete or rewrite saved rows during planning.

**Replan If:**

- Existing legacy fixtures encode workspace identity in a way that cannot be safely distinguished from new workspace-aware row ownership.

## Task 4: Add Restored WorkspaceStore Assembly Support

**Goal:** Component and SwiftPM tests can build a structurally valid `WorkspaceStore` from a workspace-shaped plan, proving the plan is usable without applying it to production app launch.

**Files / Ownership:**

- Modify: `IbudoPaneRuntime/Workspaces/WorkspaceModels.swift`
- Modify: `IbudoPaneRuntime/Workspaces/WorkspaceStore.swift`
- Modify: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceStoreSwiftPMTests.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift` if component evidence needs app-level harness support.

**Contract Delta:**

- Add a restored-workspace construction path for `WorkspaceStore` or an equivalent production-ready factory.
- Restored construction preserves workspace IDs, names, default flag, compact display indexes, selected workspace, each workspace's selected tab, workspace-tab IDs, pane IDs, layout slot IDs, focus state, and sidebar state.
- Construction enforces one canonical `base`.
- Construction falls back to `base` selection when selected workspace is invalid.
- Fresh workspace/tab/pane ID allocation after restore does not collide with restored IDs.
- Lifecycle recorders are not spammed by restored construction.
- Production `RuntimeLaunchBootstrap` does not call this restored construction path for normal launch in this task.

**Required Evidence:**

- Red first:
  - Add SwiftPM tests for restored multi-workspace construction, selected workspace, selected tabs, missing selected workspace fallback, `base` recovery shape, non-default empty workspace recovery, and fresh ID allocation after restore.
  - `swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests`
- Green after implementation:
  - `swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests`
- Expected passing evidence:
  - A `WorkspaceRestoreRecord` list from the planner can build a `WorkspaceStore`.
  - `base` remains index `1`, selected workspace is valid, and each workspace owns its own tab store.
  - Creating a workspace or tab after restored construction produces fresh IDs.

**Implementation Guidance:**

- Prefer extending the existing restored `WorkspaceTabStore` initializer rather than duplicating tab-store assembly.
- Keep restored construction under `@MainActor`, matching `WorkspaceStore`.
- If allocator advancement for workspace IDs is needed, mirror the existing tab/pane allocator advancement pattern.

**Allowed Freedom:**

- Restored input model names are adaptable.
- Tests may prove construction through a small app-owned adapter if that keeps `IbudoPaneRuntime` free of app restore-plan types.

**Do Not Change:**

- Do not route production app startup through restored workspace construction yet.
- Do not emit workspace lifecycle create/select/rename/delete events during restored construction.
- Do not change runtime workspace action semantics.

**Replan If:**

- Building restored workspaces requires app-only payload knowledge inside `IbudoPaneRuntime`.

## Task 5: Project WorkspaceStore Snapshots And Durable Writes

**Goal:** Session persistence writes full workspace-aware snapshots after successful durable mutations, including existing workspace actions, while preserving startup/reset/failure safety.

**Files / Ownership:**

- Modify: `Ibudo/SessionSnapshotProjection.swift`
- Modify: `Ibudo/SessionPersistenceCoordinator.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/IbudoAppDispatchSupport.swift`
- Modify: `IbudoTests/SessionSnapshotProjectionTests.swift`
- Modify: `IbudoTests/SessionPersistenceCoordinatorTests.swift`
- Modify: `IbudoTests/IbudoAppDispatchSupportSessionPersistenceTests.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapTests.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapTests+WorkspaceTabs.swift`

**Contract Delta:**

- Replace selected-tab-store projection with full `WorkspaceStore` projection.
- Project one window row with selected workspace.
- Project one workspace row for every workspace, including `base`.
- Project workspace rows in `WorkspaceStore.workspaces` order.
- Project each workspace row with name, compact index/order, default flag, selected workspace tab, created time, and updated time.
- Project workspace-tab rows under their owning workspace ID.
- Project pane rows only when referenced by the owning tab's projected layout snapshot.
- Keep pane ordering derived from layout leaf-slot order and per-slot content order.
- Preserve existing environment sanitization in pane payloads.
- Write all session rows in one replacement transaction.
- Successful `workspace.create`, `workspace.select`, `workspace.rename`, `workspace.delete`, `workspace.next`, and `workspace.previous` dispatches trigger durable workspace-aware writes.
- Existing durable workspace-tab, pane, focus, layout, sidebar, terminal metadata, window metadata, and terminal close/exit writes continue to write full workspace-aware snapshots.
- Failed, unavailable, blocked, confirmation-required, and cancelled dispatch results do not write.
- `workspace.delete` writes only after lifecycle cleanup succeeds and deletion is committed.
- Pending debounced writes capture an immutable workspace-aware snapshot for the originating mutation; they must not serialize a later selected-only or later-mutated view.
- The normal successful non-base workspace write path no longer emits `non_base_workspace_legacy_session_write`.
- `storage.session.write` trace attributes include workspace row count, selected workspace ID, workspace count, workspace-tab count, pane count, layout count, and warning count.
- Write failure preserves previous saved rows and emits `storage.session.write_failed`.
- Startup preservation, restore-application suppression, and post-reset generic write suppression keep their existing behavior.

**Required Evidence:**

- Red first:
  - Add projection tests for two workspaces, selected workspace, workspace rows, owning workspace IDs on tabs, per-workspace selected tabs, layout-derived panes, existing environment sanitization, and absence of composer/maximized transient state.
  - Add coordinator tests for workspace action writes, delete confirmation/cancel no-write paths, non-base durable writes, debounced snapshot capture, startup preservation, reset suppression, write failure, and trace attributes.
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/SessionSnapshotProjectionTests'`
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'`
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests'`
- Green after implementation:
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/SessionSnapshotProjectionTests'`
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'`
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests'`
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapTests'`
- Expected passing evidence:
  - A two-workspace runtime snapshot writes one window, two workspaces, all workspace tabs, pane rows, and layout rows.
  - Workspace action dispatch writes exactly once after success.
  - Confirmation-required and cancelled delete paths leave saved rows unchanged.
  - Non-base workspace metadata/layout/focus changes persist through the new full snapshot.
  - Debounced writes use the captured snapshot for the originating mutation.
  - Previous saved rows survive projection/store failures.

**Implementation Guidance:**

- Preferred shape: have `SessionPersistenceCoordinator` capture an immutable projected `SessionRowSnapshot` before scheduling a debounced write.
- If projection remains inside `write(...)`, store a value-type snapshot source that cannot observe later selection or mutation.
- Keep `SessionSnapshotProjection` app-owned; it can import both storage and pane-runtime modules.
- Add existing `workspace.*` action IDs to `DurableSessionActionPolicy`; do not add new action IDs.
- Keep action-mediated observation suppression so command palette, shortcut, and confirmation retry paths still write once.

**Allowed Freedom:**

- Coordinator snapshot-capture API names are adaptable.
- Runtime wiring can pass `WorkspaceStore` or a closure that returns a captured `SessionRowSnapshot`, as long as tests prove debounce safety.

**Do Not Change:**

- Do not add new action descriptors, menus, shortcuts, or UI surfaces.
- Do not persist failed or partial workspace deletions.
- Do not remove startup row preservation or reset suppression gates.

**Replan If:**

- Capturing immutable snapshots at debounce time conflicts with required best-effort window metadata capture semantics.

## Task 6: Update Startup Planning, Reset, Observability, And Inspection

**Goal:** Bootstrap traces, reset behavior, inspection tooling, and source-level exclusions prove `workspace.03` completion without claiming production runtime restore.

**Files / Ownership:**

- Modify: `Ibudo/AppSessionRestoreBootstrap.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift`
- Modify: `IbudoTests/IbudoAppSessionRestoreTests.swift`
- Modify: `IbudoTests/SessionPersistenceCoordinatorTests.swift`
- Modify: `SwiftPMTests/IbudoStorageSwiftPMTests/SessionStoreSwiftPMTests.swift`
- Modify: `justfile`
- Modify: `project.yml` only if new Xcode files were created.

**Contract Delta:**

- Startup planning builds and returns the workspace-shaped plan.
- Startup planning records `storage.session.restore_plan` with workspace row count, selected workspace ID, workspace count, workspace-tab count, pane count, layout count, restore mode, and warning count.
- Existing `storage.session.restore_pruned` and `storage.session.restore_recovered_default` trace names remain.
- Activity Events remain limited to meaningful user-visible recovery or reset failure/success paths already covered by existing restore behavior.
- No diagnostics panel UI or visible reset UI change is added.
- `diagnostics.reset_session_restore` clears `session_workspaces` plus existing resettable session rows.
- Reset failure preserves existing rows and emits trace/activity failure evidence.
- The SQLite inspection recipe includes `session_workspaces` and selected workspace fields.
- Runtime launch tests prove planned restored workspaces do not seed production `WorkspaceStore` during normal launch.
- Runtime launch tests prove restored terminal pane IDs do not create terminal runtime entries or prepare requests.
- Source scans over production/test/config paths prove excluded workspace.03 non-goals are absent: new workspace action descriptors, new workspace shortcuts/keymaps, native workspace menus, command-palette workspace rows, rename/delete prompts, diagnostics UI, visible reset UI changes, production runtime restore, restored terminal/SSH launch, scrollback restore, command replay, and restored startup-command application.

**Required Evidence:**

- Red first:
  - Add bootstrap/inspection/reset tests and update the inspection recipe expectation so it fails before workspace-aware counts exist.
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests'`
  - `just session-restore-sqlite-inspection-test`
- Green after implementation:
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests'`
  - `just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppSessionRestoreTests'`
  - `just session-restore-sqlite-inspection-test`
- Expected passing evidence:
  - Startup restore planning sees saved rows and preserves them before durable replacement.
  - Production runtime still starts fresh/default in tests.
  - Trace records expose workspace-aware counts.
  - Inspection output can query `session_workspaces`, `selected_workspace_id`, and `workspace_id`.
  - Reset clears workspace rows and preserves non-session data.

**Implementation Guidance:**

- Keep `AppSessionRestoreBootstrap` trace changes mechanical and count-based.
- Update `just session-restore-sqlite-inspection-test` to query:

```sh
select count(*) from session_windows;
select count(*) from session_workspaces;
select count(*) from session_workspace_tabs;
select count(*) from session_pane_tabs;
select count(*) from session_layout_snapshots;
select id, selected_workspace_id from session_windows order by id;
select id, position, substr(payload, 1, 200) from session_workspaces order by position;
select id, workspace_id, position from session_workspace_tabs order by workspace_id, position;
```

**Allowed Freedom:**

- Exact inspection formatting can follow the existing `justfile` style if it still prints all required facts.
- Trace attribute names may follow existing `session.*` naming style, but tests must assert workspace-aware counts and selected workspace.

**Do Not Change:**

- Do not add diagnostics UI.
- Do not apply restored plan to production runtime launch.
- Do not prepare terminal runtime entries for restored pane IDs.

**Replan If:**

- Inspection harness cannot create a deterministic multi-workspace snapshot through existing runtime dispatch seams.

## Final Verification

Run the smallest focused proof after each task, then run this final verification set before declaring `workspace.03` complete:

```sh
git diff --check
swift test --filter IbudoStorageSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionRestorePlannerTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionSnapshotProjectionTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapTests'
just session-restore-sqlite-inspection-test
just build-debug-app
```

If `project.yml` changes, run `just generate` before focused Xcode tests and include the generated-project diff in review.

Run these scoped source scans as completion evidence:

```sh
rg -n 'workspace\.(goto|copy|duplicate|move|reorder|archive)|workspace_(goto|copy|duplicate|move|reorder|archive)|WorkspaceActionDescriptor' Ibudo IbudoCommands IbudoAppShell IbudoCore IbudoPaneRuntime IbudoStorage SwiftPMTests IbudoTests project.yml Package.swift
rg -n 'workspace.*(shortcut|keymap|key equivalent|keyEquivalent)|shortcut.*workspace|keymap.*workspace' Ibudo IbudoCommands IbudoConfiguration IbudoCore IbudoStorage SwiftPMTests IbudoTests project.yml Package.swift
rg -n '(Workspace.*Menu|Menu.*Workspace|workspace.*menu|native.*workspace)' Ibudo IbudoAppShell IbudoCommands SwiftPMTests IbudoTests project.yml Package.swift
rg -n '(CommandPalette|ActionRootSearchSource|RootSearch).*workspace|workspace.*(command palette|palette row|search row)' Ibudo IbudoAppShell IbudoCommands SwiftPMTests IbudoTests
rg -n 'workspace.*(rename|delete).*(prompt|confirmation|alert|sheet)|rename.*workspace.*(prompt|confirmation|alert|sheet)|delete.*workspace.*(prompt|confirmation|alert|sheet)' Ibudo IbudoAppShell IbudoPaneRuntime SwiftPMTests IbudoTests
rg -n '(Diagnostics.*(View|Panel|Screen)|reset.*(button|view|screen)|visible.*reset|reset.*visible)' Ibudo IbudoAppShell IbudoDiagnostics SwiftPMTests IbudoTests project.yml Package.swift
rg -n 'restore.*terminal|terminal.*restore|restore.*ssh|ssh.*restore|scrollback|replay.*command|startup command' Ibudo IbudoStorage IbudoPaneRuntime IbudoTerminalRuntime SwiftPMTests IbudoTests
rg -n 'non_base_workspace_legacy_session_write' Ibudo IbudoTests SwiftPMTests
```

Expected scan results:

- No new workspace action descriptors beyond the completed `workspace.create`, `workspace.select`, `workspace.rename`, `workspace.delete`, `workspace.next`, and `workspace.previous` surface.
- No new workspace shortcuts/keymaps, native workspace menus, command-palette workspace rows, rename/delete prompt UI, diagnostics UI, or visible reset UI changes.
- No production restored terminal/SSH launch, scrollback restore, command replay, or restored startup-command application.
- `non_base_workspace_legacy_session_write` is absent from normal successful write tests; if defensive legacy code remains, tests prove workspace-aware writes do not hit it.

## Completion Criteria

`workspace.03` is complete only when all are true:

- Workspace-aware session schema exists and migrates legacy rows safely.
- Workspace-aware snapshots write all resettable workspace/session rows in one transaction.
- Legacy `"default"` rows plan as `base`.
- Restore planning exposes selected workspace ID and workspace restore records.
- Missing or invalid `base` recovers to one usable `base` workspace with one tab and one local terminal pane.
- Duplicate `base` rows preserve the valid canonical `base` data while pruning duplicates with warnings.
- Session restore reset clears workspace rows and preserves non-session data.
- Non-base workspace writes persist through the new schema instead of the legacy flat guard.
- Production app launch still does not apply restored workspace/tab/pane state or launch restored terminal/SSH processes.
