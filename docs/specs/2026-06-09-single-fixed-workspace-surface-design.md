# Single Fixed Workspace Surface Design

## Summary

Ibudo will present one predefined workspace for now. Users will manage tabs, not workspaces.

The internal workspace-tab model stays intact so multiple workspaces can return later without renaming the runtime, action IDs, storage schema, traces, or tests that protect those contracts.

## Product Contract

- The app has exactly one predefined workspace.
- The user cannot create, switch, reorder, rename, or delete workspaces.
- Workspace navigation is not visible.
- Workspace hierarchy is not visible in the header.
- Tabs remain visible and user-managed.
- A tab owns pane layout, composer state, sidebar state, and focus state as it does today.
- Future multi-workspace support can reintroduce a workspace surface above the existing tab model.

## UI Changes

### Main Shell

Remove the left workspace sidebar from the main window.

This includes:

- `WorkspaceSidebarView`
- the titlebar/sidebar blank region
- the vertical resize handle beside the former sidebar
- layout width reservations for the sidebar

The shell should start with the tab strip at the top of the main content area.

### Header

Remove the context header hierarchy row.

This includes the current workspace/tab breadcrumb presentation. The active tab remains represented by the selected tab in the tab strip.

### Tabs

Keep the existing tab strip behavior:

- create tab
- select tab
- rename tab
- close tab

The plus button remains a tab creation affordance.

### Command Copy

User-visible command names should use tab language:

| Action ID | Current visible title | New visible title |
| --- | --- | --- |
| `workspace_tab.create` | New Workspace Tab | New Tab |
| `workspace_tab.select` | Select Workspace Tab | Select Tab |
| `workspace_tab.rename` | Rename Workspace Tab | Rename Tab |
| `workspace_tab.close` | Close Workspace Tab | Close Tab |

The visible category can become `Tab` if changing the enum label is low-risk. The action IDs stay unchanged.

## Internal Boundaries

Do not rename these as part of this update:

- `WorkspaceTabStore`
- `WorkspaceTabRecord`
- `WorkspaceTabStripModel`
- `WorkspaceTabID`
- `workspace_tab.*` action IDs
- `session_workspace_tabs`
- `workspace_tab_id` storage columns
- `workspace_tab.*` trace names

These names preserve the future hierarchy: workspace -> tabs -> panes.

## Documentation Updates

Update product and architecture docs where they imply current user-facing multi-workspace management.

The docs should distinguish:

- current product: one predefined workspace, multiple tabs
- future product: multiple user-managed workspaces

Existing historical specs do not need to be rewritten unless they are used as current product guidance.

## Tests

Update tests that assert visible UI or command copy.

Expected test areas:

- app shell layout tests
- command descriptor tests
- command palette/root-search tests
- app chrome descriptor tests if region labels change

Core runtime tests for workspace-tab creation, selection, rename, close, traces, and action dispatch should remain valid unless they assert visible labels.

## Out Of Scope

- Removing tabs.
- Renaming internal workspace-tab types.
- Renaming database tables or columns.
- Changing trace event names.
- Adding real workspace records.
- Adding workspace creation, switching, ordering, rename, or deletion.
- Implementing persistence changes.

## Acceptance Criteria

- The app no longer renders a left workspace sidebar.
- The app no longer renders a workspace/tab breadcrumb header.
- The main window still exposes the tab strip, pane canvas, composer, right inspector, and status bar.
- Commands shown to users use tab language.
- Existing workspace-tab runtime behavior still works.
- Multiple-workspace support remains feasible through existing internal workspace-tab naming and deferred workspace surfaces.
