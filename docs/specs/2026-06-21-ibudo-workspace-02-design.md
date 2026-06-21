# Ibudo Workspace 02 Design

Date: 2026-06-21
Task: `workspace.02: Workspace Actions And Header Switcher`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The docs define the task boundary tightly: `workspace.02` exposes the completed runtime
workspace model through stable actions and a compact titlebar switcher. It must route
through the completed action registry, command palette foundation, app-managed titlebar
tab chrome, and `workspace.01` runtime model. It must not add workspace session
persistence, default workspace shortcuts, `workspace.goto`, a full breadcrumb header, a
left workspace sidebar, workspace reorder, or multi-window behavior.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `workspace.01`, `workspace.02`,
  and `workspace.03` scope and exit criteria.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed app-shell,
  command-system, pane-layout, workspace-runtime, terminal, diagnostics, and
  structural-persistence foundations.
- `docs/specs/2026-06-20-ibudo-workspace-01-design.md`,
  `docs/plans/2026-06-20-ibudo-workspace-01.md`, and
  `docs/specs/2026-06-20-ibudo-workspace-01-completion.md` for the runtime model,
  selected-workspace routing, deletion lifecycle, and deferred `.02` and `.03` scope.
- `docs/architecture-decisions/26-user-managed-workspaces.md` for the workspace
  hierarchy, `base` invariants, action set, switcher placement, and persistence
  boundary.
- `docs/architecture-decisions/14-app-shell-and-navigation-architecture.md` and
  `15-workspace-tab-and-pane-operations-architecture.md` for current titlebar-tab
  chrome, deferred full header/sidebar, and selected-workspace runtime behavior.
- `docs/specs/2026-06-03-ibudo-command-system-01-design.md` and
  `docs/specs/2026-06-04-ibudo-command-system-03-design.md` for descriptor,
  dispatcher, payload, availability, Root Search, and captured-context behavior.
- `docs/specs/2026-06-09-native-titlebar-tab-chrome-design.md` and
  `docs/plans/2026-06-16-restore-app-managed-titlebar-tabs.md` for the app-managed
  titlebar tab path and traffic-light/titlebar constraints.
- `docs/specs/2026-06-19-ibudo-storage-restore-02-design.md` for the current
  single-workspace structural persistence boundary.
- Current code for `WorkspaceStore`, `WorkspaceRecord`, `ActionContextSnapshot`,
  `BuiltInActions`, `ActionRootSearchSource`, `WorkspaceTabActionContextProjection`,
  `RuntimeLaunchBootstrap`, `WorkspaceTabStripView`,
  `AppManagedTitlebarAccessoryTabChromeCoordinator`, `AppChromeStyle`, and
  `SessionPersistenceCoordinator`.

## Decision

Implement `workspace.02` as a runtime-only workspace action and titlebar-switcher
layer.

`IbudoCommands` registers stable descriptors for:

```text
workspace.create
workspace.select
workspace.rename
workspace.delete
workspace.next
workspace.previous
```

`Ibudo` binds those descriptors to `RuntimeLaunchBootstrap` and `WorkspaceStore`.
The app shell renders a compact workspace switcher in the app-managed titlebar band,
immediately before the workspace tab strip. The switcher dispatches `ActionRequest`
values and never mutates `WorkspaceStore` directly.

This task makes workspaces visible and operable during the running app session. It does
not make user-managed workspaces durable across restart. `workspace.03` owns
`session_workspaces`, selected-workspace persistence, legacy `"default"` migration,
and restore planning/application for multiple workspaces.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Stable workspace actions plus compact titlebar switcher | Selected | Satisfies `workspace.02` exit criteria and reuses the completed runtime/action/titlebar seams. |
| Add workspace persistence with the switcher | Rejected | Crosses into `workspace.03` and risks writing incomplete flat snapshots. |
| Reintroduce a full header or left workspace sidebar | Rejected | The catalog asks for a compact title/header switcher only. |
| Add `workspace.goto` and default workspace shortcuts | Rejected | ADR 26 and the catalog defer both. |

## Scope

Included:

- Register `workspace.create`, `workspace.select`, `workspace.rename`,
  `workspace.delete`, `workspace.next`, and `workspace.previous` in `ActionRegistry`.
- Add workspace handler injection beside the existing shell, workspace-tab, pane,
  terminal-config, and session-restore handler injection.
- Add `ActionContextSnapshot.workspace` with workspace ID, index, and name.
- Populate workspace context from the selected workspace in current action-context
  projection.
- Add a compact titlebar workspace switcher before the app-managed workspace tab strip.
- List workspaces in display order.
- Keep `base` at index `1` and expose only selection for `base` in the switcher.
- Put `Create Workspace` at the bottom of the switcher list.
- Dispatch switcher create, select, rename, and delete through `ActionDispatcher`.
- Selecting a workspace refreshes the visible workspace-tab strip to the selected
  workspace's tabs.
- Mirror existing workspace-tab next/previous behavior by wrapping at list ends when
  more than one workspace exists.
- Preserve existing selected-workspace tab, pane, terminal, sidebar, and composer routing.

Excluded:

- `workspace.goto`.
- Default workspace shortcuts.
- Workspace drag reorder.
- Full workspace command-palette row source with per-workspace select rows.
- Rename/delete text-input flows inside the command palette.
- Native menus for workspace actions.
- Full breadcrumb/context header.
- Left workspace sidebar.
- Last-workspace-tab-close policy.
- Workspace-specific cwd, env, or repo defaults.
- `session_workspaces`, selected-workspace persistence, workspace restore planning, or
  runtime restore application.
- Durable workspaces independent of resettable session state.
- Multiple windows.

## Route Through Completed Work

- `WorkspaceStore` remains the source of truth for workspace list, selected workspace,
  display indexes, `base` invariants, and per-workspace `WorkspaceTabStore` ownership.
- `RuntimeLaunchBootstrap.createWorkspace`, `selectWorkspace`, and `deleteWorkspace`
  remain the app-side runtime entrypoints. Add a matching `renameWorkspace` runtime
  entrypoint instead of mutating `WorkspaceStore` from the shell.
- `WorkspaceTabActionContextProjection` remains the selected-workspace projection seam
  for workspace tabs, focused pane context, last terminal-like context, and tab-strip
  models.
- `ActionDispatcher` remains the only production dispatch path for switcher actions.
- `ActionRootSearchSource` surfaces available payload-free workspace actions such as
  create, next, and previous. Required-payload actions remain hidden by the existing
  generic source. No dedicated dynamic workspace search source is added in `.02`.
- Workspace action descriptors report session side effects for command metadata, but
  `.02` does not change storage schema, restore planning, or durable-session write
  policy. `workspace.03` owns workspace-aware persistence.

## Action Context

Add a workspace context value to `IbudoCommands`:

```text
WorkspaceActionContext
  id: WorkspaceID
  index: Int
  name: String
```

`ActionContextSnapshot` gains:

```text
workspace: WorkspaceActionContext?
```

Projection rules:

- Current action context includes the selected workspace's ID, display index, and name.
- The workspace context updates immediately after create, select, rename, next,
  previous, and delete.
- Captured command-palette context remains captured. If workspace selection changes while
  the palette is open, dispatch uses the captured context unless the request payload
  explicitly identifies a workspace.
- `ActionContextDeriver` continues to include `.workspace` as the app-level context.
  No new keymap context is added.

## Action Contracts

All workspace actions use the existing `.workspace` action/keymap context.

| Action | Payload | Availability | Dispatch |
| --- | --- | --- | --- |
| `workspace.create` | optional `name` string | Available when workspace runtime is installed. | Creates and selects a non-default workspace. Empty or whitespace-only names are ignored so the store uses its generated name. |
| `workspace.select` | required `workspace_id` string | Available when the workspace exists. | Selects the workspace. Dispatch succeeds without extra mutation when already selected. |
| `workspace.rename` | required `workspace_id` string, required `name` string | Available only for an existing non-default workspace and a non-empty trimmed name. | Renames the workspace. `base` is unavailable. |
| `workspace.delete` | required `workspace_id` string | Available only for an existing non-default workspace. | Deletes through the existing workspace deletion lifecycle. `base` is unavailable. |
| `workspace.next` | none | Available when there is more than one workspace. | Selects the next workspace in display order, wrapping after the last workspace. |
| `workspace.previous` | none | Available when there is more than one workspace. | Selects the previous workspace in display order, wrapping before the first workspace. |

Failure rules:

- Missing workspace IDs return a stable unavailable or failed dispatch result without
  mutation.
- `base` rename/delete attempts return unavailable with protected-default diagnostics.
- Empty rename text returns unavailable before mutation.
- Delete confirmation or terminal-close refusal leaves the workspace list unchanged.
- If deletion succeeds for the selected workspace, selection follows `workspace.01`:
  nearest remaining workspace, preferring the previous display-order neighbor.

Descriptor side effects:

- Create, select, rename, delete, next, and previous use `.mutatesSession` as descriptor
  metadata because workspace selection and workspace list changes are session state.
- The `.mutatesSession` descriptor flag must not be treated as permission to add
  workspace session rows, selected-workspace rows, or workspace-aware restore behavior
  in `.02`.
- No workspace action uses `.mutatesExternalState`.

## Header Switcher

The titlebar band layout is:

```text
traffic lights | workspace switcher | workspace tabs
```

The switcher is a compact SwiftUI control hosted in the app-managed titlebar accessory
path. It uses the local Thelm macOS SwiftUI popover pattern: a SwiftUI `Button` opens a
`.popover` containing `HStack`, `VStack`, `Divider`, `Text`, `Image`, and `TextField`
composition, with `.sheet` only where that local pattern already uses a sheet for a
focused edit or confirmation flow. It composes with the existing `WorkspaceTabStripView`
rather than restoring the old content header or left sidebar.

Switcher model:

```text
WorkspaceSwitcherModel
  selectedWorkspaceID
  workspaces: [WorkspaceSwitcherItem]

WorkspaceSwitcherItem
  id
  index
  name
  isSelected
  isDefault
```

Behavior:

- The closed button shows the selected workspace index and name.
- The popover lists workspaces in display order.
- Selecting any row dispatches `workspace.select` with `workspace_id`.
- The `base` row exposes only selection. It must not render rename or delete controls.
- Non-default rows expose select, rename, and delete controls.
- Rename opens a local SwiftUI text entry flow and submits `workspace.rename`.
- Delete dispatches `workspace.delete`.
- `Create Workspace` appears below the workspace list and dispatches `workspace.create`.
- The switcher stays read-only with respect to runtime state; all mutations go through
  action requests.
- The switcher implementation must be testable with a dispatcher spy that proves create,
  select, rename, and delete controls emit `ActionRequest` values instead of mutating
  `WorkspaceStore` directly.
- Dispatch failures stay local to the switcher and do not corrupt selection or the tab
  strip.

Titlebar constraints:

- Keep the app-managed titlebar accessory path as the default.
- Keep native AppKit tabbing disabled in app-managed mode.
- Keep traffic-light clearance as a requirement.
- The switcher has a stable compact width; workspace tabs keep their title-driven width
  contract.
- The combined titlebar accessory width includes the switcher, workspace tabs, and tab
  create button, capped to the same window-width ratio used by the current app-managed
  tab accessory.
- Long workspace names truncate inside the switcher button/popover row without resizing
  the titlebar band.

## Command Palette Boundary

`workspace.02` registers the actions so command-system surfaces can discover them.
It does not build a full workspace command-palette source.

Allowed in `.02`:

- Generic Root Search rows for available payload-free actions.
- Dispatch of explicit `workspace.*` `ActionRequest` values from tests, the switcher,
  or user-configured shortcuts.

Not included in `.02`:

- Per-workspace command-palette rows.
- Palette rename prompts.
- Palette delete confirmation UI.
- Default keymap bindings for workspace navigation.

## Storage And Restore Boundary

Workspaces created, renamed, selected, or deleted in `.02` are runtime session state only.

Rules:

- Do not add `session_workspaces`.
- Do not add `selected_workspace_id`.
- Do not migrate `"default"` session payloads to `base`.
- Do not apply restored multi-workspace plans at startup.
- Do not add workspace rows to reset APIs.
- Do not add workspace list, workspace order, workspace name, selected-workspace, or
  per-workspace selected-tab writes.
- Do not make `workspace.*` actions a new durable-session write trigger.
- Existing base-compatible workspace-tab and pane persistence stays in its current
  boundary; `.02` must not turn it into multi-workspace persistence.
- If implementation evidence shows an existing autosave path would corrupt legacy
  `session_*` rows after selecting a non-default workspace, add only the smallest safety
  guard that prevents that corruption. That guard is not workspace persistence and must
  not define restore semantics.

`workspace.03` owns all restart durability and restore semantics for user-managed
workspaces.

## Observability

Use the workspace lifecycle recorder added in `workspace.01` only as supporting evidence
for action routing. Do not add tracing solely to satisfy `.02`.

Existing action dispatch diagnostics must remain stable for missing workspace, protected
default workspace, invalid name, delete blocked, and runtime unavailable cases.

Do not add new diagnostics UI, new Activity panel behavior, or new persistent diagnostic
state in `.02`.

## Testing

SwiftPM tests must cover:

- Built-in registry includes all six workspace action descriptors.
- Payload schemas reject missing required payload keys for select, rename, and delete.
- `workspace.create`, `workspace.next`, and `workspace.previous` can appear through the
  generic action source when available.
- Required-payload workspace actions remain hidden from generic action search.
- `ActionContextSnapshot` equality and formatting include workspace ID, index, and name.
- `ActionContextDeriver` keeps `.workspace` behavior unchanged.
- `WorkspaceStore` or runtime helper coverage proves next/previous wrap and are
  unavailable with only `base`.

Component tests must cover:

- Runtime dispatch of `workspace.create`, `workspace.select`, `workspace.rename`,
  `workspace.delete`, `workspace.next`, and `workspace.previous` goes through
  `ActionDispatcher` backed by `ActionRegistry`.
- `workspace.create` creates and selects a non-default workspace.
- `workspace.select` selects an existing workspace and refreshes the visible tab-strip
  projection.
- `workspace.rename` renames a non-default workspace and updates action context.
- `workspace.next` and `workspace.previous` select through the registered action
  pipeline and wrap in display order.
- Runtime action-context projection contains the selected workspace ID, index, and name
  after create, select, rename, next, previous, and delete dispatches.
- Runtime dispatch rejects rename/delete for `base`.
- Runtime dispatch deletes a non-default workspace through lifecycle cleanup.
- Delete blocked by confirmation or cleanup failure leaves workspaces and selection
  unchanged.
- Selecting a workspace swaps the visible workspace-tab strip to that workspace's tabs.
- The titlebar switcher renders before workspace tabs and keeps `Create Workspace` at
  the bottom of the popover model.
- Switcher create, select, rename, and delete controls emit dispatcher-spy
  `ActionRequest` values and do not call `WorkspaceStore` directly.
- The `base` switcher row exposes only select.
- Non-default rows expose select, rename, and delete.
- App-managed titlebar accessory sizing includes the switcher without overlapping
  traffic lights.
- Runtime AppKit, Accessibility, or screenshot evidence proves the switcher is beside
  the traffic lights and before workspace tabs in the actual titlebar accessory.
- Scope-guard evidence proves `workspace.*` dispatches are not wired to durable-session
  persistence callbacks and do not write workspace list, workspace order, workspace name,
  selected-workspace, or per-workspace selected-tab state.
- If the implementation keeps any existing autosave path active after selecting a
  non-default workspace, component evidence must prove that a subsequent workspace-tab,
  pane, or terminal-metadata mutation does not durably serialize the non-base workspace
  into legacy flat `session_*` rows. If a safety guard is required, evidence must prove
  the guard blocks only that unsafe legacy write and does not create workspace-aware
  restore behavior.

Focused verification includes:

```sh
git diff --check
! rg -n 'workspace\.goto' Ibudo IbudoCommands IbudoStorage IbudoAppShell SwiftPMTests IbudoTests
! rg -n 'session_workspaces|selected_workspace_id' Ibudo IbudoStorage SwiftPMTests IbudoTests project.yml Package.swift
! rg -n 'workspace\.(create|select|rename|delete|next|previous|goto)' IbudoStorage/Configuration/IbudoKeymap.swift
! rg -n 'WorkspaceSidebar|workspace sidebar|left workspace sidebar|ContextHeader|breadcrumb header|workspace reorder|workspace drag|multi-window|multiwindow' Ibudo IbudoAppShell SwiftPMTests IbudoTests project.yml Package.swift
swift test --filter IbudoCommandsSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/AppShellWorkspaceTabIntegrationTests'
just focused-test IbudoUnitTests 'IbudoUnitTests/WindowAppearancePlanTests'
just build-debug-app
```

If new Xcode test files are added, update `project.yml` and run `just generate` before
the focused Xcode tests.

## Completion Evidence

`workspace.02` is complete when:

```text
workspace.create, workspace.rename, workspace.select, workspace.delete, workspace.next, and workspace.previous route through ActionRegistry.
ActionContextSnapshot includes workspace ID, index, and name.
base supports only selection in the switcher and rejects rename/delete availability.
The header switcher appears beside the traffic lights and before workspace tabs.
Create Workspace appears at the bottom of the switcher list.
Selecting a workspace swaps the visible workspace-tab strip to that workspace's tabs.
```

Completion evidence must also prove the excluded scope stayed excluded:

```text
No workspace.goto action exists.
No default workspace shortcuts were added.
No session_workspaces or selected_workspace_id persistence was added.
No full header, left workspace sidebar, workspace reorder, or multi-window behavior was added.
```
