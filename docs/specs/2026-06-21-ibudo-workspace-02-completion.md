# workspace.02 Completion Evidence

Date: 2026-06-21

Task: `workspace.02` Workspace Actions And Header Switcher

## Completed Scope

- Added runtime-backed `workspace.create`, `workspace.select`, `workspace.rename`,
  `workspace.delete`, `workspace.next`, and `workspace.previous` actions.
- Routed workspace actions through `ActionRegistry`, `ActionDispatcher`, and app runtime
  handlers instead of direct switcher mutation.
- Added selected workspace ID, index, and name to action context snapshots.
- Added a compact app-managed titlebar workspace switcher before the workspace tab strip.
- Kept `base` as the protected default workspace: selectable, not renameable or deletable.
- Kept `Create Workspace` at the bottom of the switcher list.
- Preserved selected-workspace tab-strip switching after create, select, rename, next,
  previous, and delete.
- Preserved terminal close confirmation and cleanup behavior for workspace delete.
- Kept workspace persistence, restore planning, default shortcuts, native workspace menus,
  full header/sidebar UI, reorder, and multi-window behavior out of scope.

## Verification Commands

```sh
git diff --check
rg -n 'workspace\.goto' Ibudo IbudoPaneRuntime IbudoCommands IbudoAppShell IbudoStorage SwiftPMTests IbudoTests project.yml Package.swift
rg -n 'workspace\.(create|select|rename|delete|next|previous|goto)' IbudoStorage/Configuration/IbudoKeymap.swift
rg -n 'session_workspaces|selected_workspace_id' Ibudo IbudoPaneRuntime IbudoStorage SwiftPMTests IbudoTests project.yml Package.swift
rg -n 'WorkspaceSidebar|workspace sidebar|left workspace sidebar|ContextHeader|breadcrumb header|workspace reorder|workspace drag|multi-window|multiwindow' Ibudo IbudoPaneRuntime IbudoAppShell SwiftPMTests IbudoTests project.yml Package.swift
swift test --filter IbudoCommandsSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/AppShellWorkspaceTabIntegrationTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests'
just focused-test IbudoIntegrationTests 'IbudoIntegrationTests/CommandRoutingLaunchBootstrapTests'
just focused-test IbudoIntegrationTests 'IbudoIntegrationTests/WindowAppearancePlanTests'
just focused-test IbudoUnitTests 'IbudoUnitTests/WindowGlassBackgroundTests'
just build-debug-app
```

Results:

- `git diff --check`: passed.
- `workspace.goto` source scan: returned no matches.
- Workspace keymap scan: returned no matches.
- Workspace persistence schema scan: returned no matches.
- Sidebar/header/reorder/multi-window scan: returned no matches.
- Existing native menu path scans over `AppShellViewMenuDescriptor` and `IbudoApp.commands`
  found no `workspace.*` actions.
- `swift test --filter IbudoCommandsSwiftPMTests`: passed, 140 tests.
- `swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests`: passed,
  22 tests.
- `just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapTests'`:
  passed, 86 tests.
- `just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests'`:
  passed, 12 tests.
- `just focused-test IbudoComponentTests 'IbudoComponentTests/AppShellWorkspaceTabIntegrationTests'`:
  passed, 33 tests.
- `just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'`:
  passed, 35 tests with one env-gated SQLite inspection test skipped because
  `IBUDO_SESSION_RESTORE_SQLITE_INSPECTION_DATABASE_URL` is unset.
- `just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests'`:
  passed, 11 tests.
- `just focused-test IbudoIntegrationTests 'IbudoIntegrationTests/CommandRoutingLaunchBootstrapTests'`:
  passed, 33 tests.
- `just focused-test IbudoIntegrationTests 'IbudoIntegrationTests/WindowAppearancePlanTests'`:
  passed, 25 tests.
- `just focused-test IbudoUnitTests 'IbudoUnitTests/WindowGlassBackgroundTests'`:
  passed, 5 tests.
- `just build-debug-app`: passed.

## Review Evidence

- Five blind reviewer subagents reviewed the complete implementation against the plan and
  spec after the final fix pass.
- All five final reviewers reported no blocking issues.
- Earlier review findings were fixed before the final pass:
  - non-base debounced metadata could supersede a pending base-origin persistence write,
  - `workspace.*` dispatches outside the switcher skipped View menu availability refresh.

## User Visual Acceptance

The user completed manual UI acceptance on 2026-06-21 and reported success for:

- launching the debug app,
- titlebar order: traffic lights, workspace switcher, workspace tabs,
- switcher popover ordering and controls,
- `base` exposing only select,
- non-default workspaces exposing select, rename, and delete,
- `Create Workspace` appearing at the bottom,
- workspace create selecting the new workspace,
- workspace rename updating the titlebar and popover,
- workspace delete moving selection to the nearest remaining workspace,
- terminal close-confirmation cancel leaving state unchanged,
- terminal close-confirmation confirm completing deletion,
- long workspace names and narrow windows avoiding titlebar overlap.

## Evidence Map

- Design: `docs/specs/2026-06-21-ibudo-workspace-02-design.md`.
- Plan: `docs/plans/2026-06-21-ibudo-workspace-02.md`.
- Completion evidence: `docs/specs/2026-06-21-ibudo-workspace-02-completion.md`.
- SwiftPM command tests cover action descriptors, payload validation, root search, and
  command boundary behavior.
- SwiftPM workspace-store tests cover workspace order, next/previous wrapping, protected
  `base`, rename, delete planning, and selection behavior.
- Component tests cover runtime dispatch, projection refresh, switcher model dispatch,
  delete confirmation handling, workspace tab switching, and persistence boundaries.
- Integration and unit tests cover native menu/view-menu refresh, hosted titlebar sizing,
  app-managed titlebar accessory composition, and titlebar refresh behavior.

## Deferred Scope

- Workspace persistence schema and selected-workspace restore remain deferred to
  `workspace.03`.
- Legacy `"default"` payload migration remains deferred to `workspace.03`.
- Default workspace shortcuts and native workspace menus remain out of scope.
- Full header, left workspace sidebar, workspace reorder, and multi-window behavior remain
  out of scope.
