# User-Managed Workspaces

Status: draft.

This ADR updates `01-app-state-and-pane-model.md`, `14-app-shell-and-navigation-architecture.md`, `15-workspace-tab-and-pane-operations-architecture.md`, and `20-data-model-and-storage-architecture.md`.

Decision:

- Ibudo will reintroduce user-managed workspaces above workspace tabs.
- Workspace is the Ibudo equivalent of a tmux session.
- Workspace tab is the Ibudo equivalent of a tmux window.
- `base` is the default workspace.
- `base` always exists.
- `base` cannot be renamed or deleted.
- `base` has workspace index `1`.
- Workspace indexes are display metadata only, not identity.
- Workspaces can be created, selected, renamed, and deleted.
- A workspace owns only its workspace tabs.
- Workspace tabs continue to own split layout, pane contents, composer state, right-sidebar state, focus state, and transient maximized-pane state.
- App/session restore owns restoring the workspace hierarchy; workspace records do not own restore behavior.
- Workspace management routes through the central `ActionRegistry`.

Runtime shape:

```text
WorkspaceStore
  workspaces: [WorkspaceRecord]
  selectedWorkspaceID

WorkspaceRecord
  id
  displayIndex
  name
  isDefault
  tabStore: WorkspaceTabStore
  createdAt
  updatedAt
```

`WorkspaceTabStore` remains the owner of tab operations inside one workspace. `WorkspaceStore` owns cross-workspace operations, selection, default workspace invariants, and routing selected-workspace tab actions.

Workspace tab operations:

- Existing `workspace_tab.*` actions operate inside the selected workspace unless the action request explicitly identifies another workspace context.
- Existing pane and terminal actions operate against the selected workspace tab in the selected workspace.
- Closing or deleting a workspace must close/destroy the terminal and pane runtimes owned by its tabs through the same runtime lifecycle paths as tab and pane close.
- Switching workspaces hides and unfocuses the previous workspace's live surfaces, then shows and focuses the selected workspace's selected tab and focused pane.

Actions:

```text
workspace.create
workspace.rename
workspace.select
workspace.delete
workspace.next
workspace.previous
```

Rules:

- Workspace actions use the `Workspace` action context.
- `ActionContextSnapshot` should include workspace ID, index, and name.
- `workspace.select` uses stable workspace ID payloads.
- No `workspace.goto` action is added for now.
- No default workspace shortcuts are added for now.
- Workspace actions are available from the workspace switcher and command palette.
- `workspace.delete` is unavailable for `base`.
- `workspace.rename` is unavailable for `base`.
- `base` supports only selection in the workspace switcher.

Header switcher:

```text
traffic lights | workspace switcher | workspace tabs
```

- The workspace switcher sits in the title/header area beside the traffic lights and before the workspace tabs.
- The switcher is a compact SwiftUI control that opens a SwiftUI popover.
- The implementation should follow the local Thelm macOS branch/workspace switcher pattern: SwiftUI `Button`, `Text`, `Image`, `HStack`, `VStack`, `Divider`, `TextField`, `.popover`, and `.sheet` where needed.
- The current workspace row shows workspace index and name.
- The popover lists workspaces in display order.
- `base` appears as index `1` and exposes only Select.
- Non-default workspace rows expose Select, Rename, and Delete.
- Create Workspace appears at the bottom of the list.
- The switcher dispatches workspace actions and never mutates workspace state directly.
- Selecting a workspace swaps the visible workspace-tab strip to that workspace's tab store.

Last workspace-tab close policy:

Ibudo will add a workspace-level setting:

```toml
[workspace]
when_last_tab_closes = "delete_workspace"
```

Initial behavior:

| Case | Result |
| --- | --- |
| Workspace has more than one tab | Close the workspace tab normally. |
| Last tab in `base` closes | Reject. |
| Last tab in a non-default workspace closes | Delete that workspace. |

Rules:

- Deleting the selected workspace selects the nearest remaining workspace, preferring the previous workspace in display order.
- If only `base` remains, select `base`.
- Deleting a workspace confirms only when risky content exists.
- Workspace deletion must not bypass terminal, pane, composer, or other risky-content close confirmation.
- The policy setting is TOML app config, not session restore state.

Persistence baseline:

`storage-restore.02` is approved and provides structural session persistence for the current single-workspace runtime shape.

Current approved session tables:

```text
session_windows
session_workspace_tabs
session_pane_tabs
session_layout_snapshots
```

Current limits:

- There is no `session_workspaces` table.
- `workspaceID` exists only inside window and workspace-tab JSON payloads.
- Current snapshots use `workspaceID = "default"`.
- Selected state is tab-centric through `selectedWorkspaceTabID`.
- Runtime restore still creates a fresh `WorkspaceTabStore`; restored tab plans are not applied to production runtime yet.

Target persistence shape:

```text
session_windows
  selected_workspace_id
  window metadata

session_workspaces
  window_id
  position
  payload: id, name, is_default, selected_workspace_tab_id

session_workspace_tabs
  workspace_id
  position
  payload: existing workspace tab metadata

session_pane_tabs
  workspace_tab_id
  position
  payload: existing pane metadata

session_layout_snapshots
  workspace_tab_id
  payload: existing layout metadata
```

Restore plan shape should move from:

```text
selectedTabID
tabs: [WorkspaceTabRecord]
```

to:

```text
selectedWorkspaceID
workspaces: [WorkspaceRestoreRecord]
```

Each restored workspace carries its own selected workspace tab.

Migration and recovery rules:

- Existing `workspaceID = "default"` data becomes the `base` workspace.
- Existing `selectedWorkspaceTabID` becomes `base.selectedWorkspaceTabID`.
- If the selected workspace is missing or invalid, select `base`.
- If `base` is missing or invalid, recreate `base` with one default workspace tab and one default local terminal pane.
- A valid non-default workspace with no valid tabs recovers with one default workspace tab.
- Invalid non-default workspace records are dropped with restore warnings.
- Session restore reset clears workspace session rows along with the other resettable `session_*` rows.
- User-managed workspaces are resettable session state for now.

Testing:

| Layer | Coverage |
| --- | --- |
| SwiftPM model tests | `WorkspaceStore` invariants: `base` always exists, cannot rename/delete, indexes compact, selected workspace fallback works. |
| Action tests | `workspace.*` payload validation, availability, delete/rename blocked for `base`, next/previous selection. |
| Component tests | Existing `workspace_tab.*`, pane, and terminal actions operate inside the selected workspace. |
| Persistence tests | Current `default` payloads migrate into `base`, selected workspace restores, each workspace restores its selected tab, invalid/missing `base` recovers. |
| App shell tests | Workspace switcher descriptor/model and selected-workspace tab-strip projection. |

Consequences:

- `WorkspaceTabStore` stays focused and does not become the whole app state model.
- Workspace management becomes a new runtime layer above the current tab store.
- The title/header area regains a workspace surface without reviving the old left workspace sidebar.
- Session persistence needs a workspace row/list before user-managed workspace restore can be correct.
- Workspace selection and workspace-tab selection become separate concepts.
- Existing tab indexes remain per workspace.
- Workspace indexes are compacted from workspace display order.
- Direct index navigation for workspaces remains deferred.

Deferred:

- `workspace.goto`.
- Default workspace keyboard shortcuts.
- Workspace drag reorder.
- Workspace-specific cwd/env defaults.
- Durable workspaces independent of session restore.
- Multiple windows.
- Left workspace sidebar.
- Full runtime application of restored workspace plans before the restore task that owns it.
