# Ibudo Workspace 01 Design

Date: 2026-06-20
Task: `workspace.01: Workspace Runtime Model`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The remaining choices are technical and are constrained by the task catalog, completion
tracker, ADR 26, the completed pane/action/storage work, and current code. `workspace.01`
should add a real runtime workspace layer above `WorkspaceTabStore`, route existing
workspace-tab, pane, and terminal operations through the selected workspace, and defer
workspace actions, header UI, and durable multi-workspace session persistence to their
own tasks.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `workspace.01`, `workspace.02`,
  and `workspace.03` scope and exit criteria.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed workspace-tab,
  pane-operation, command-system, terminal, diagnostics, and structural persistence work.
- `docs/architecture-decisions/26-user-managed-workspaces.md` for the approved
  workspace hierarchy, `base` invariants, switcher boundary, and persistence target.
- `docs/architecture-decisions/01-app-state-and-pane-model.md`,
  `14-app-shell-and-navigation-architecture.md`, and
  `15-workspace-tab-and-pane-operations-architecture.md` for the existing
  workspace -> workspace tab -> pane hierarchy.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md` for pane,
  composer, sidebar, focus, terminal-like context, and panel retargeting ownership.
- `docs/specs/2026-06-05-ibudo-panes-layout-01-design.md` and completion evidence
  for the current `WorkspaceTabStore` model.
- `docs/specs/2026-06-11-ibudo-panes-layout-04-design.md` and completion evidence
  for command-backed pane and workspace-tab operations.
- `docs/specs/2026-06-03-ibudo-command-system-01-design.md` for action registry,
  dispatch, availability, payload validation, and context snapshot boundaries.
- `docs/specs/2026-06-19-ibudo-storage-restore-02-design.md` and
  `docs/specs/2026-06-19-ibudo-storage-restore-02-completion.md` for the completed
  tab-centric structural session persistence boundary.
- Current code for `WorkspaceID`, `WorkspaceTabStore`, `ActionContextSnapshot`,
  `WorkspaceTabActionContextProjection`, `RuntimeLaunchBootstrap`,
  `SessionSnapshotProjection`, `SessionPayloads`, and `SessionRestorePlan`.

## Decision

Implement `workspace.01` as a runtime-only `WorkspaceStore` in `IbudoPaneRuntime`.

`WorkspaceStore` owns the ordered workspace list, the selected workspace ID, compact
display indexes, default workspace invariants, and the selected workspace's
`WorkspaceTabStore`. Each workspace owns exactly one `WorkspaceTabStore`; workspace
tabs continue to own split layout, pane contents, composer state, right-sidebar state,
focus state, terminal structural context, and transient maximized-pane state.

Existing `workspace_tab.*`, `pane.*`, and terminal runtime paths should resolve their
target through the selected workspace's tab store. They should not learn a second
parallel tab model, and views should not mutate workspace-tab stores directly.

This task does not expose user-facing workspace actions or header UI. It provides the
runtime model and selected-workspace routing needed by `workspace.02`.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Add `WorkspaceStore` above per-workspace `WorkspaceTabStore` instances | Selected | Matches ADR 26, satisfies `workspace.01`, and preserves completed tab/pane ownership. |
| Fold workspace fields into `WorkspaceTabStore` | Rejected | Makes the tab store the whole app model and conflicts with the documented hierarchy. |
| Add workspace session tables and restore application now | Rejected | Crosses into `workspace.03` and the restore tasks. |
| Add `workspace.*` actions and titlebar switcher now | Rejected | Crosses into `workspace.02`. |

## Scope

Included:

- Add `WorkspaceRecord` and `WorkspaceStore` runtime models.
- Reuse existing `WorkspaceID` from `IbudoCore`.
- Create `base` automatically on store initialization.
- Enforce `base` display index `1`.
- Reject rename and delete for `base`.
- Keep workspace display indexes compact and derived from list order.
- Give each workspace an owned `WorkspaceTabStore`.
- Keep identifiers that leave selected-workspace context unambiguous across the whole
  `WorkspaceStore`. `PaneContentID` must not collide because terminal metadata, terminal
  registry, and process-exit callbacks are keyed by pane content ID. `WorkspaceTabID`
  must not collide while app-wide tab, surface, native-window, or session helpers still
  key by workspace tab ID without a workspace ID. `PaneSlotID` may remain scoped to its
  owning tab/layout unless implementation discovers a cross-workspace runtime lookup keyed
  by slot ID.
- Route existing user-facing workspace-tab, pane, terminal, sidebar, and selected-context
  projection through the selected workspace's `WorkspaceTabStore`.
- Route runtime-originated pane and terminal callbacks through an owner lookup across all
  workspace tab stores.
- Add an internal workspace deletion path that closes owned tab, pane, and terminal
  runtime state through existing lifecycle paths before removing the workspace.
- Preserve existing tab-owned composer and sidebar model fields without adding new
  composer drawer or visible sidebar binding work.
- Preserve existing behavior for the initial one-workspace runtime.

Excluded:

- Header switcher UI.
- `workspace.create`, `workspace.rename`, `workspace.select`, `workspace.delete`,
  `workspace.next`, or `workspace.previous` action descriptors.
- Command palette rows for workspaces.
- Default workspace shortcuts.
- `workspace.goto`.
- Workspace drag reorder.
- User-visible workspace create/rename/delete controls.
- New composer UI/state wiring.
- New visible sidebar inspector wiring beyond existing selected-context projection.
- `session_workspaces` table migration.
- Runtime application of restored multi-workspace plans.
- Last-workspace-tab close policy such as deleting a non-default workspace when its
  final tab closes.
- Durable workspaces independent of resettable session state.
- Multiple windows.

## Runtime Model

```text
WorkspaceStore
  workspaces: [WorkspaceRecord]
  selectedWorkspaceID
  id generators shared by all owned tab stores

WorkspaceRecord
  id: WorkspaceID
  displayIndex
  name
  isDefault
  tabStore: WorkspaceTabStore
  createdAt
  updatedAt
```

Default runtime state:

```text
WorkspaceStore
  workspaces:
    1. base
       WorkspaceTabStore
         one selected workspace tab
         one default local terminal pane record
  selectedWorkspaceID = base
```

`base` is the user-facing name and invariant-bearing default workspace. The runtime
should expose a stable default workspace ID for it. Existing `storage-restore.02`
payloads that still use `"default"` remain a legacy session-persistence concern until
`workspace.03`.

## Store Rules

| Operation | Rule |
| --- | --- |
| Initialize | Creates `base` with index `1`, selects it, and creates its default `WorkspaceTabStore`. |
| Create workspace | Appends a non-default workspace, creates one default tab store, compacts indexes, and selects the new workspace. |
| Select workspace | Selects an existing workspace without mutating any tab store. |
| Rename workspace | Allows non-empty names only for non-default workspaces. |
| Plan workspace deletion | Rejects `base`; for non-default workspaces, returns the tabs and panes that require lifecycle cleanup without mutating workspace order or selection. |
| Commit workspace deletion | Removes only a previously planned non-default workspace after lifecycle cleanup succeeds. |
| Delete selected workspace | Selects the nearest remaining workspace, preferring the previous workspace in display order. |
| Reindex | Recomputes display indexes from list order; `base` remains index `1`. |

Workspace names are display metadata, not identity. Workspace indexes are display
metadata, not identity.

## Selected Workspace Routing

Current runtime code passes a single `WorkspaceTabStore` into command handlers,
projection, terminal metadata, terminal runtime bootstrap, native tab-window
coordination, and session persistence. `workspace.01` should introduce a selected
workspace-tab-store provider instead of duplicating those paths.

Routing rules:

- `workspace_tab.*` actions operate inside `WorkspaceStore.selectedWorkspace.tabStore`.
- `pane.*` and user-facing terminal actions resolve focused and payload-targeted panes
  inside the selected workspace's selected tab unless a future action explicitly carries
  workspace context.
- Sidebar-derived action context, including active panel mode, comes from the selected
  workspace's selected tab and must change when selected workspace changes.
- Composer state is currently a tab-owned model field, not a live composer drawer binding.
  `workspace.01` must preserve that ownership but should not add composer UI routing.
- Terminal metadata, process-exit callbacks, lifecycle traces, and close cleanup triggered
  by an existing runtime resolve pane IDs through an owner lookup across all workspace tab
  stores.
- Visible pane sync applies only when the owning workspace is selected; hidden workspaces
  still update their runtime records.
- Switching workspace hides and unfocuses previous visible surfaces, then refreshes the
  tab-strip projection for the selected workspace's tab store.
- Existing workspace-tab navigation remains per workspace. It must not jump between
  workspaces.

This preserves the completed command and pane-operation contracts while giving
`workspace.02` one runtime owner to target.

## Deletion Lifecycle

Workspace deletion must not be a raw array removal.

Use a two-phase internal flow:

```text
request delete workspace
  -> validate target exists and is not base
  -> build deletion plan for all owned workspace tabs and pane contents
  -> close/destroy panes and runtimes through existing lifecycle paths
  -> commit workspace removal only after cleanup succeeds
  -> select nearest remaining workspace
  -> refresh selected workspace projection
```

`WorkspaceStore` may own deletion planning and the final commit, but it must not expose
a direct non-default workspace removal path that bypasses cleanup orchestration.

If any owned terminal or pane runtime requires confirmation or refuses close, deletion
returns a blocked result and leaves the workspace list unchanged. The confirmation UI
and user-facing `workspace.delete` action belong to `workspace.02`, but the runtime
must already make bypassing lifecycle cleanup impossible.

## Module Boundary

| Target | Responsibility |
| --- | --- |
| `IbudoCore` | Existing `WorkspaceID`, `WorkspaceTabID`, `PaneSlotID`, and `PaneContentID` primitives. |
| `IbudoPaneRuntime` | `WorkspaceStore`, `WorkspaceRecord`, workspace invariants, selection, per-workspace tab store ownership, shared ID allocation, and pure result enums. |
| `IbudoCommands` | No new workspace action descriptors in `.01`; existing action contracts keep working against selected workspace state. |
| `IbudoAppShell` | Projection refresh from the selected workspace's tab store; no header switcher or workspace UI yet. |
| `Ibudo` | Runtime assembly, selected-workspace tab-store provider, deletion lifecycle orchestration, terminal/runtime handler wiring, and compatibility with existing persistence coordination. |
| `IbudoStorage` | No schema changes in `.01`. |

`IbudoPaneRuntime` should stay free of SwiftUI, AppKit, GRDB, WebKit, libghostty, and
external process APIs.

## Storage And Restore Boundary

`storage-restore.02` currently persists one tab-centric runtime shape:

```text
session_windows
session_workspace_tabs
session_pane_tabs
session_layout_snapshots
```

It also keeps `workspaceID = "default"` in V1 payloads and does not create
`session_workspaces`.

`workspace.01` must not pretend that multi-workspace restore is durable. The safe
compatibility path is:

- Keep startup creating a fresh `WorkspaceStore` with `base`.
- Keep runtime restore application deferred, matching `storage-restore.02`.
- Keep existing session writes scoped to the selected workspace's tab store until
  `workspace.03` introduces workspace rows.
- Do not erase existing saved session rows during startup or selected-workspace routing.
- Do not migrate `"default"` payloads to `base` in this task.

`workspace.03` owns:

- `session_workspaces`.
- `selected_workspace_id`.
- migration of legacy `"default"` session payloads into `base`.
- restoring each workspace with its selected workspace tab.
- invalid or missing `base` recovery.

## Diagnostics

Add trace hooks at the workspace runtime boundary when a recorder is available:

| Event | When |
| --- | --- |
| `workspace.lifecycle.create` | Non-default workspace created. |
| `workspace.lifecycle.select` | Selected workspace changes. |
| `workspace.lifecycle.rename` | Non-default workspace renamed. |
| `workspace.lifecycle.delete_requested` | Delete plan starts. |
| `workspace.lifecycle.delete_blocked` | Lifecycle cleanup blocks deletion. |
| `workspace.lifecycle.delete` | Workspace is removed after cleanup. |

Activity Events are only needed for meaningful failures or recovery-relevant results,
such as attempted deletion of `base`, deletion blocked by risky runtime state, or a
selected workspace fallback after an invalid selection.

Trace and Activity Event context should include workspace ID, workspace index,
workspace name, selected workspace-tab ID when available, and existing trace/span IDs.

## Error Handling

Runtime operations should return explicit result values.

| Case | Result |
| --- | --- |
| Select missing workspace | No mutation; return not found. |
| Rename missing workspace | No mutation; return not found. |
| Rename `base` | No mutation; return protected default. |
| Rename with empty name | No mutation; return validation failure. |
| Delete missing workspace | No mutation; return not found. |
| Delete `base` | No mutation; return protected default. |
| Delete blocked by pane/terminal lifecycle | No mutation; return blocked with reason. |
| Selected workspace is invalid after delete | Select nearest valid workspace, falling back to `base`. |

Do not trap or silently recreate non-default workspaces during normal user operations.
Recovery behavior for persisted invalid workspace rows belongs to `workspace.03`.

## Testing

SwiftPM model tests:

- default store creates `base`.
- `base` has display index `1`.
- `base` is selected by default.
- `base` cannot be renamed.
- `base` cannot be deleted.
- creating a workspace appends it, selects it, and compacts indexes.
- renaming a non-default workspace changes display metadata without changing identity or index.
- renaming with an empty name is rejected.
- renaming a missing workspace returns not found.
- each workspace owns a distinct `WorkspaceTabStore`.
- cross-workspace `PaneContentID` values are unique for runtime callback owner lookup.
- `WorkspaceTabID` values are unique where app-wide helpers still key by tab ID alone.
- `PaneSlotID` remains scoped to the owning tab/layout unless source evidence shows it is
  used for cross-workspace runtime lookup.
- existing tab-owned composer and sidebar model state stays on the owned
  `WorkspaceTabStore`; no new composer UI binding is required.
- selecting a workspace swaps the selected tab store without mutating tab state.
- deleting a non-default selected workspace selects the nearest previous workspace.
- deleting a non-selected workspace preserves the selected workspace.
- deleting a missing workspace returns not found without mutating workspace order or selection.
- workspace display indexes recompact after deletion.

Command/runtime tests:

- `workspace_tab.create` mutates only the selected workspace's tab store.
- `workspace_tab.next` and `workspace_tab.previous` navigate only inside the selected workspace.
- `workspace_tab.goto` payload resolution remains scoped to the selected workspace.
- `pane.split_*`, `pane.close`, focus, move, rename, and maximize operate inside the
  selected workspace.
- user-facing terminal actions such as `terminal.clear` resolve pane IDs in the selected workspace.
- terminal metadata callbacks update the owning workspace even when it is hidden.
- terminal config reload behavior is tested as either app-wide or selected-context,
  matching the current runtime contract.
- action context projection updates when selected workspace changes.
- active panel/sidebar context follows the selected workspace's selected tab.
- visible sidebar inspector state remains out of scope except where existing action-context
  projection already reads tab-owned sidebar state.
- tab-strip model renders the selected workspace's tabs.
- app-shell projection construction, tab-strip fallback, and pane focus callbacks use
  selected-workspace access instead of a captured legacy tab store.
- switching workspaces hides and unfocuses the previously visible surface before
  projecting the newly selected workspace.

Lifecycle tests:

- deleting a non-default workspace builds a plan containing all owned tabs and panes.
- deletion planning is non-mutating.
- deletion uses existing pane/terminal lifecycle close paths.
- blocked lifecycle cleanup leaves workspace order and selection unchanged.
- successful lifecycle cleanup is complete before workspace removal commits.
- successful deletion removes the workspace and refreshes projection.

Storage compatibility tests:

- fresh runtime still starts with one `base` workspace and one default tab.
- existing session persistence writes remain scoped to the selected workspace's tab store.
- startup planning from `storage-restore.02` does not erase saved rows.
- no `session_workspaces` table is required for `.01`.

Focused verification should start with SwiftPM runtime tests, then a focused component
test for runtime launch/projection, then the existing storage restore and command-path
checks affected by selected-workspace routing.

## Exit Criteria Map

| Catalog criterion | Design response |
| --- | --- |
| `WorkspaceStore` owns workspace list, selected workspace, indexes, and default workspace invariants. | Add `WorkspaceStore` with ordered records, selected ID, compact indexes, and default rules. |
| `base` always exists, has index `1`, and cannot be renamed or deleted. | Default initialization and protected-operation results enforce this. |
| Each workspace owns its own `WorkspaceTabStore`. | `WorkspaceRecord` owns one tab store; tab ownership stays unchanged below it. |
| Existing tab, pane, and terminal actions operate inside the selected workspace. | Runtime assembly routes existing handlers through selected workspace's tab store provider. |
| Deleting a non-default workspace closes owned tab/pane/runtime state through existing lifecycle paths. | Two-phase deletion plan requires lifecycle cleanup before removing the workspace. |

## Completion Evidence

`workspace.01` is complete when:

- the runtime model exists in `IbudoPaneRuntime`;
- initial launch behavior remains equivalent for the current one-workspace product;
- existing workspace-tab, pane, and terminal actions are selected-workspace scoped;
- `base` invariants are tested;
- non-default workspace deletion cannot bypass lifecycle cleanup;
- no header switcher, workspace action surface, or multi-workspace persistence is added;
- focused SwiftPM and component checks pass with `-enableCodeCoverage NO` for Xcode tests.
