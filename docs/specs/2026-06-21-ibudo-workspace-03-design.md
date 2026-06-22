# Ibudo Workspace 03 Design

Date: 2026-06-21
Task: `workspace.03: Workspace Session Persistence`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The docs define the task boundary tightly: `workspace.03` extends the completed
`storage-restore.02` structural session persistence from the legacy single-workspace
shape to the completed `workspace.01` user-managed workspace runtime model.
It must persist workspace rows, selected workspace, and each workspace's selected tab;
it must migrate legacy `"default"` session data into `base`; and it must return a
workspace-shaped restore plan. It must not start restored terminals, apply full app
restart restore, add workspace UI, add shortcuts, change workspace actions, or make
workspaces durable outside resettable session state.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `workspace.01`, `workspace.02`,
  `storage-restore.02`, `workspace.03`, and `storage-restore.03` scope.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed workspace runtime,
  workspace actions/header switcher, and structural session persistence evidence.
- `docs/specs/2026-06-20-ibudo-workspace-01-design.md`,
  `docs/plans/2026-06-20-ibudo-workspace-01.md`, and completion evidence for
  `WorkspaceStore`, `base`, per-workspace `WorkspaceTabStore`s, and deletion lifecycle.
- `docs/specs/2026-06-21-ibudo-workspace-02-design.md`,
  `docs/plans/2026-06-21-ibudo-workspace-02.md`, and completion evidence for
  `workspace.*` actions, titlebar switcher, selected-workspace action context, and the
  non-base legacy session-write guard. This is completed upstream work to route through,
  not a new catalog dependency for `workspace.03`.
- `docs/specs/2026-06-19-ibudo-storage-restore-02-design.md`,
  `docs/plans/2026-06-19-ibudo-storage-restore-02.md`, and completion evidence for the
  current `session_*` tables, payloads, restore planner, reset action, write
  suppression, and SQLite inspection harness.
- `docs/architecture-decisions/03-persistence-and-restore-model.md`,
  `15-workspace-tab-and-pane-operations-architecture.md`,
  `20-data-model-and-storage-architecture.md`,
  `21-startup-and-app-bootstrap-flow.md`,
  `22-error-handling-and-recovery-model.md`, and `26-user-managed-workspaces.md`.
- Current code for `WorkspaceStore`, `SessionStore`, `SessionRowSnapshot`,
  `SessionPayloads`, `SessionSnapshotProjection`, `SessionRestorePlan`,
  `SessionRestorePlanner`, `SessionPersistenceCoordinator`, `RuntimeLaunchBootstrap`,
  and `ActionContextSnapshot`.

## Decision

Implement `workspace.03` as a workspace-aware structural session persistence upgrade.

Add a resettable `session_workspaces` table and workspace ownership columns for the
existing session rows. Replace the flat snapshot projection with a `WorkspaceStore`
projection that writes the selected workspace, ordered workspace records, every
workspace's selected tab, and all workspace tabs/panes/layouts grouped by workspace.

Change restore planning from:

```text
selectedTabID
tabs: [WorkspaceTabRecord]
```

to:

```text
selectedWorkspaceID
workspaces: [WorkspaceRestoreRecord]
```

Each `WorkspaceRestoreRecord` carries workspace identity, compact index, name,
default flag, selected workspace tab ID, restored workspace tab records, and warnings
that affect that workspace. The planner must read both the new workspace-aware rows and
legacy `storage-restore.02` rows. Legacy `workspaceID = "default"` rows become the
`base` workspace in the plan.

Production app-entrypoint restore application remains deferred to `storage-restore.03`.
`workspace.03` may prove the workspace-shaped plan can build valid structural runtime
records in tests, but it must not launch restored terminal or SSH processes, replay
commands, restore scrollback, or claim full restart restore.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Add workspace rows and workspace-aware snapshots/plans | Selected | Satisfies the catalog, ADR 26, and completed runtime/action boundaries without expanding restore semantics. |
| Keep flat `session_workspace_tabs` rows and encode workspace lists only in payload JSON | Rejected | Keeps workspace identity payload-only, which the catalog explicitly rejects. |
| Loosen the `.02` non-base legacy write guard without changing schema | Rejected | Would serialize non-base workspaces into the old single-workspace shape. |
| Enable full restart restore and terminal launch now | Rejected | Belongs to `storage-restore.03`. |

## Scope

Included:

- Add a schema migration for `session_workspaces`.
- Add `selected_workspace_id` to `session_windows`.
- Add `workspace_id` to `session_workspace_tabs`.
- Extend storage row models and `SessionRowSnapshot` to include workspace rows.
- Extend `SessionStore.replaceCurrentSession(...)`, `currentSessionRows()`, row-count
  summaries, and `resetSessionRestore()` for the workspace table.
- Add versioned workspace session payloads.
- Add workspace-aware window and workspace-tab payload versions while continuing to
  decode legacy V1 flat payloads.
- Project a full `WorkspaceStore` snapshot instead of one selected `WorkspaceTabStore`.
- Persist workspace list, order, names, default flag, selected workspace, and each
  workspace's selected tab.
- Persist all workspace tabs, panes, and layout snapshots under their owning workspace.
- Make successful `workspace.create`, `workspace.select`, `workspace.rename`,
  `workspace.delete`, `workspace.next`, and `workspace.previous` durable session writes.
- Preserve existing durable writes for workspace-tab, pane, layout, focus, sidebar,
  terminal metadata, window metadata, and terminal close/exit structural changes.
- Replace the `.02` non-base legacy write guard with workspace-aware writes; do not
  preserve the unsafe flat write path.
- Migrate legacy `"default"` session rows into `base` during restore planning.
- Return a workspace-shaped restore plan with `selectedWorkspaceID` and workspace
  restore records.
- Recover invalid or missing `base` to one usable planned `base` workspace with one
  workspace tab and one local terminal pane.
- Keep session reset limited to resettable session rows, now including workspace rows.

Excluded:

- Applying restored workspace/tab/pane state to production app launch.
- Launching restored terminal or SSH panes.
- Restoring terminal processes, SSH processes, scrollback, command replay, startup
  commands, helper processes, WKWebView runtime objects, or async task state.
- `workspace.goto`.
- Default workspace shortcuts.
- Native workspace menus.
- Workspace command-palette dynamic rows, rename prompts, or delete confirmation UI.
- Header switcher redesign, left workspace sidebar, breadcrumb header, drag reorder,
  workspace-specific cwd/env/repo defaults, last-tab-close policy, or multi-window
  behavior.
- Durable workspaces outside resettable session state.
- User-authored title storage outside session reset boundaries.
- Composer draft restore after normal app restart.
- Diagnostics panel UI or visible reset UI changes.

## Storage Shape

The workspace-aware session tables are:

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

Migration rules:

- Existing `session_windows` rows get `selected_workspace_id = "base"`.
- Existing `session_workspace_tabs` rows get `workspace_id = "base"`.
- Existing legacy session data gets one canonical `session_workspaces` row for `base`.
  Its `selectedWorkspaceTabID` comes from the legacy selected tab when valid, otherwise
  the first valid legacy workspace-tab row.
- Existing payloads are not destructively rewritten during migration.
- If restore planning sees legacy rows but no `session_workspaces` row, it treats that
  as recovery compatibility for pre-migration fixtures or partially migrated state,
  synthesizes `base`, and records a warning. Normal migrated databases with legacy
  session data must contain a real `base` workspace row.
- The next real workspace-aware session write replaces the old flat snapshot with the
  new workspace-aware snapshot in one transaction.

Reset rules:

- `diagnostics.reset_session_restore` deletes rows from `session_workspaces` plus the
  existing session tables.
- Reset must preserve snippets, activity events, notifications, command usage, recent
  locations, Git/GitHub cache, file/search indexes, config, keymaps, secrets, and
  storage recovery events.
- Reset must not be followed by generic autosave that repopulates just-cleared session
  rows.

## Payload Models

Add:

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

Add a workspace-aware window payload:

```text
SessionWindowPayloadV2
  version = 2
  selectedWorkspaceID
  windowFrame
  isMiniaturized
  isFullscreen
  updatedAt
```

Add a workspace-aware tab payload:

```text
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

Keep `SessionPanePayloadV1` and `SessionLayoutPayloadV1` unless implementation finds a
specific versioned field change required by the workspace row ownership. Do not add
title overrides or user-authored data to resettable payloads.

Decode rules:

- V2 window and tab payloads are the normal write format after `workspace.03`.
- V1 window and tab payloads remain legacy decode inputs.
- Legacy V1 `workspaceID = "default"` maps to `WorkspaceStore.defaultWorkspaceID`.
- Row keys and mirrored payload fields must match. Mismatches are restore warnings and
  the invalid row is pruned or recovered according to the recovery rules below.
- New writes must use actual workspace IDs, including `base`, not legacy `"default"`.

## Snapshot Projection

Replace the selected-tab-store snapshot source with a workspace-store snapshot source:

```text
WorkspaceSessionSnapshot
  window
  workspaces
  workspaceTabs
  paneTabs
  layoutSnapshots
```

Projection rules:

- Use `WorkspaceStore.workspaces` order for `session_workspaces.position`.
- Use each workspace record's `tabStore.tabs` order for tab positions within that
  workspace.
- Store one workspace row for every workspace, including `base`.
- Store one selected workspace ID on the window row.
- Store one selected workspace-tab ID on each workspace row.
- Store only pane records referenced by the owning tab's projected layout snapshot.
- Keep pane ordering derived from layout leaf-slot order and per-slot content order.
- Preserve terminal environment sanitization exactly as completed in `storage-restore.02`.
- Write all session rows in one replacement transaction.
- Do not write an empty or half-restored snapshot while startup restore planning is
  preserving saved rows.

## Write Policy

The completed `workspace.02` action surface routes through this persistence upgrade.
`workspace.03` must not add or redesign workspace actions; it only makes successful
existing workspace actions durable because they mutate resettable session state:

```text
workspace.create
workspace.select
workspace.rename
workspace.delete
workspace.next
workspace.previous
```

Rules:

- Persist only after dispatch succeeds.
- If an implementation branch did not yet contain `workspace.02`, this task would not
  create these actions to satisfy persistence. In this repo they already exist and are
  included in the durable write policy.
- Do not write after unavailable, failed, blocked, confirmation-required, or cancelled
  dispatch results.
- `workspace.delete` writes only after lifecycle cleanup succeeds and the workspace is
  committed removed.
- Terminal close confirmation prompts during workspace deletion keep existing behavior;
  partial confirmation must not write a partial workspace snapshot.
- Existing durable workspace-tab, pane, focus, layout, sidebar, terminal metadata,
  window metadata, and terminal close/exit writes continue to write one full
  workspace-aware snapshot.
- Debounced writes must capture the workspace-aware snapshot source safely; they must not
  serialize whichever workspace happens to be selected later.
- The `.02` diagnostic `non_base_workspace_legacy_session_write` must disappear from
  normal successful workspace-aware writes. It may remain only for dead defensive guards
  around legacy call sites until those call sites are removed.

## Restore Planning

Replace `SessionRestorePlan.selectedTabID` and `tabs` with workspace-shaped fields:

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

Planning rules:

- `session.restore_on_startup = "empty"` returns disabled/default planning without
  deleting saved rows.
- New workspace-aware rows are preferred when present.
- Legacy flat rows with no workspace rows synthesize one `base` workspace only as
  recovery compatibility; normal migrated legacy data must already have a real `base`
  workspace row.
- Legacy `"default"` payload workspace IDs map to `base`.
- Exactly one `base` workspace must exist in the final plan.
- `base` has index `1`, name `base`, and `isDefault = true`.
- Workspace indexes are compacted from restored workspace row order.
- Workspace-tab indexes are compacted within each workspace.
- Pane indexes are compacted within each workspace tab.
- Selected workspace comes from `session_windows.selected_workspace_id` when valid,
  otherwise from the window payload when valid, otherwise `base`.
- Each workspace's selected tab comes from its workspace row payload when valid,
  otherwise the first valid tab in that workspace.
- If selected workspace is missing or invalid, select `base` and warn.
- If `base` is missing, invalid, duplicated, or has no valid tabs, recover `base` with
  one default workspace tab and one default local terminal pane.
- Invalid non-default workspace rows are dropped with warnings.
- A valid non-default workspace with no valid tabs recovers with one default workspace
  tab and one default local terminal pane.
- Workspace tabs whose row `workspace_id` references no valid workspace are pruned with
  warnings.
- Layout, pane, focus, sidebar, terminal context, environment sanitization, and
  unsupported pane-kind pruning rules remain those from `storage-restore.02`.
- Recovered/default terminal panes are not classified as restored terminal panes.
- Planner diagnostics remain inspectable through restore warnings, traces, and Activity
  Events for visible recovery.

## Runtime Assembly Boundary

`workspace.03` prepares the shape that later launch restore will consume. It does not
make production app startup apply the plan.

Allowed evidence:

- Component tests may build a `WorkspaceStore` from a workspace-shaped plan to prove the
  plan is structurally usable.
- Component tests may prove selected workspace, selected tabs, layout records, focus, and
  terminal structural contexts survive planning.

Not allowed:

- Seeding the production `RuntimeLaunchBootstrap` store from the plan on normal launch.
- Creating terminal runtime entries for restored pane IDs.
- Calling terminal prepare for restored pane IDs.
- Applying saved window frame/fullscreen state to live windows.
- Rewriting saved rows during fresh startup before the first real durable action.

## Route Through Completed Work

- `WorkspaceStore` remains the runtime source of truth for workspace list, selection,
  `base`, per-workspace tab stores, and deletion lifecycle.
- `workspace.*` actions remain the only user-facing workspace mutation path.
- `ActionContextSnapshot.workspace` remains selected-workspace context; this task only
  changes persistence and restore planning around it.
- `SessionStore` remains the raw GRDB/session-table boundary.
- `SessionSnapshotProjection` remains app-owned because payloads reference
  `IbudoPaneRuntime` types.
- `SessionRestorePlanner` remains the validator/pruner/recovery planner.
- `SessionPersistenceCoordinator` remains the write coordinator, debounce owner, reset
  suppressor, startup row preservation owner, and trace source.
- `diagnostics.reset_session_restore` remains the reset action; this task only extends
  the tables it clears.

## Error Handling

Use restore warnings and recovery events, not crashes, for invalid session rows.

| Case | Required behavior |
| --- | --- |
| Missing selected workspace | Select `base`; warn. |
| Missing or invalid `base` | Recover `base` with one tab and one terminal pane; warn. |
| Duplicate `base` rows | Keep the canonical `base`; prune duplicates; warn. |
| Workspace row ID/payload mismatch | Prune row; warn. |
| Tab row workspace missing | Prune tab and owned pane/layout rows; warn. |
| Workspace selected tab missing | Select first valid tab or recover one; warn. |
| All workspaces invalid | Recover only `base`; warn. |
| Workspace-aware write fails | Preserve previous saved rows; trace `storage.session.write_failed`. |
| Reset fails | Preserve existing rows; trace and record reset failure. |

Do not trap or silently discard the whole saved session when valid workspace records can
still be recovered.

## Observability

Keep the existing trace names:

```text
storage.session.write
storage.session.write_skipped
storage.session.write_failed
storage.session.restore_plan
storage.session.restore_pruned
storage.session.restore_recovered_default
storage.session.reset
```

Extend trace attributes where useful with workspace row count, selected workspace ID,
workspace count, workspace tab count, pane count, layout count, and warning count.

Activity Events are only required for meaningful user-visible recovery or reset
failure/success paths already covered by `storage-restore.02`. Do not add diagnostics
UI or high-volume event recording.

## Testing

SwiftPM storage tests:

- Migration creates `session_workspaces`.
- Migration adds `selected_workspace_id` to `session_windows`.
- Migration adds `workspace_id` to `session_workspace_tabs`.
- Migration/backfill inserts a canonical `base` `session_workspaces` row when legacy
  session rows exist.
- `SessionStore.replaceCurrentSession(...)` writes window, workspace, workspace-tab,
  pane, and layout rows in one transaction.
- Transaction failure preserves the previous snapshot.
- Database summary reports `session_workspaces` row counts.
- Reset clears `session_workspaces` and the existing session tables only.
- Legacy migrated rows remain readable.

SwiftPM/runtime tests:

- A planned workspace record can build a `WorkspaceStore` with `base`, selected
  workspace, compact indexes, per-workspace tab stores, and selected tabs.
- `base` recovery creates one default workspace tab and one local terminal pane.
- Non-default workspace recovery with no valid tabs creates one default tab and pane.

Component planner tests:

- Legacy `workspaceID = "default"` rows plan as `base`.
- Migrated legacy rows include a real `base` workspace row; planner synthesis without a
  workspace row is covered only as recovery compatibility.
- Workspace-aware rows plan multiple workspaces in order.
- Selected workspace restores when valid.
- Invalid selected workspace falls back to `base`.
- Each workspace restores its selected tab.
- Invalid selected tab falls back to the first valid tab.
- Missing/invalid/duplicate `base` recovers to usable `base`.
- Invalid non-default workspaces are pruned.
- Tabs referencing missing workspaces are pruned.
- Existing layout, pane, focus, terminal context, and unsupported kind pruning tests
  still pass against the workspace-shaped plan.
- `preservesExistingRowsOnFreshStartup` continues to prevent startup rewrites before the
  first real durable action.

Projection and persistence tests:

- Two-workspace `WorkspaceStore` snapshots write one window, two workspaces, each
  workspace's tabs, panes, and layouts.
- Window rows store selected workspace.
- Workspace rows store name, order, default flag, and selected tab.
- Workspace-tab rows store owning workspace ID.
- `workspace.create/select/rename/delete/next/previous` successful dispatches trigger
  workspace-aware durable writes.
- Workspace delete confirmation-required and cancelled paths do not write.
- Non-base selected workspace tab/pane/terminal metadata writes persist via the new
  workspace-aware snapshot instead of being skipped by the legacy guard.
- Pending debounced writes serialize the captured workspace-aware snapshot, not a later
  live selected-only flat snapshot.
- Reset suppresses autosave repopulation.

Inspection evidence:

```sh
just session-restore-sqlite-inspection-test
sqlite3 "$inspection_db" \
  'select count(*) from session_windows;
   select count(*) from session_workspaces;
   select count(*) from session_workspace_tabs;
   select count(*) from session_pane_tabs;
   select count(*) from session_layout_snapshots;
   select id, selected_workspace_id from session_windows order by id;
   select id, position, substr(payload, 1, 200) from session_workspaces order by position;
   select id, workspace_id, position from session_workspace_tabs order by workspace_id, position;'
```

Focused verification includes:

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
just build-debug-app
```

If new Xcode test files are added, update `project.yml` and run `just generate` before
focused Xcode tests.

UI verification remains user-owned. Agent completion evidence for this task is limited
to tests, traces, source scans, and SQLite inspection output; do not claim visual
signoff for workspace.03.

## Exit Criteria Map

| Catalog criterion | Design response |
| --- | --- |
| Session persistence stores workspace list, order, names, default flag, selected workspace, and each workspace's selected tab. | Add `session_workspaces`, `selected_workspace_id`, `workspace_id`, workspace payloads, and full `WorkspaceStore` snapshot projection. |
| Existing `workspaceID = "default"` session data migrates into base. | Legacy V1 flat rows are planned as `base`; migration/backfill maps new row ownership to `base`; next durable write emits workspace-aware `base` rows. |
| Restore planning returns selectedWorkspaceID and workspace restore records instead of a flat selectedTabID/tabs shape. | Replace `SessionRestorePlan.selectedTabID/tabs` with `selectedWorkspaceID/workspaces`. |
| Invalid or missing base recovers to a usable base workspace with one tab and one local terminal pane. | Planner recovers canonical `base` and records warnings without crashing. |
| Session restore reset clears workspace session rows with other resettable session state. | Reset deletes `session_workspaces` plus existing session rows and preserves non-session tables. |

## Completion Evidence

`workspace.03` is complete when:

```text
Workspace-aware session schema exists and migrates legacy rows safely.
Workspace-aware snapshots write all resettable workspace/session rows in one transaction.
Legacy "default" rows plan as base.
Restore planning exposes selectedWorkspaceID and workspace restore records.
Missing or invalid base recovers to one usable base workspace with one tab and one terminal pane.
Session restore reset clears workspace rows and preserves non-session data.
Non-base workspace writes persist through the new schema instead of the legacy flat guard.
No production app restart restore or terminal/SSH launch is added.
```
