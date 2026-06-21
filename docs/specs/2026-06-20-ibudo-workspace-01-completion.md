# workspace.01 Completion Evidence

Date: 2026-06-21

Task: `workspace.01` Workspace Runtime Model

## Completed Scope

- Added the runtime-only workspace model for app execution without adding workspace UI, workspace actions, or workspace persistence schema.
- Preserved the `base` workspace invariant as the durable default workspace identity.
- Moved per-workspace pane/tab ownership behind per-workspace `WorkspaceTabStore` instances.
- Routed selected-workspace operations through the selected workspace store.
- Added owner lookup so hidden workspace terminal metadata and exit callbacks still resolve to the owning workspace store.
- Kept session persistence scoped to the selected workspace store for `.01`.
- Added lifecycle-safe two-phase workspace deletion so owned terminals are closed and destroyed before workspace commit.
- Reloaded app-wide terminal config across all workspace stores.
- Kept workspace create, rename, select, delete, next, previous, and goto actions out of `.01`.
- Kept workspace header switcher UI out of `.01`.
- Kept `session_workspaces` and selected workspace restore schema out of `.01`.

## Verification Commands

```sh
git diff --check
rg -n '"workspace\.(create|rename|select|delete|next|previous|goto)"' Ibudo IbudoCommands IbudoStorage IbudoAppShell SwiftPMTests IbudoTests
rg -n 'session_workspaces|selected_workspace_id' Ibudo IbudoStorage SwiftPMTests IbudoTests project.yml Package.swift
rg -n 'WorkspaceSwitcher|workspace switcher|header switcher' Ibudo IbudoAppShell SwiftPMTests IbudoTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceTabStoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.PaneActionSwiftPMTests
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/AppShellWorkspaceTabIntegrationTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalMetadataCoordinatorTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalRuntimeClosePolicyTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalConfigReloadCoordinatorTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionSnapshotProjectionTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests'
just build-debug-app
```

Results:

- `git diff --check`: passed.
- Workspace action exclusion scan: returned no matches.
- Workspace persistence schema exclusion scan: returned no matches.
- Workspace switcher UI exclusion scan: returned no matches.
- `swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceTabStoreSwiftPMTests`: passed, 48 tests.
- `swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests`: passed, 20 tests.
- `swift test --filter IbudoPaneRuntimeSwiftPMTests`: passed, 105 tests.
- `swift test --filter IbudoCommandsSwiftPMTests.PaneActionSwiftPMTests`: passed.
- `just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapTests'`: passed.
- `just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests'`: passed.
- `just focused-test IbudoComponentTests 'IbudoComponentTests/AppShellWorkspaceTabIntegrationTests'`: passed.
- `just focused-test IbudoComponentTests 'IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests'`: passed.
- `just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalMetadataCoordinatorTests'`: passed.
- `just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalRuntimeClosePolicyTests'`: passed.
- `just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalConfigReloadCoordinatorTests'`: passed.
- `just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'`: passed with one env-gated SQLite inspection test skipped because `IBUDO_SESSION_RESTORE_SQLITE_INSPECTION_DATABASE_URL` is unset.
- `just focused-test IbudoComponentTests 'IbudoComponentTests/SessionSnapshotProjectionTests'`: passed.
- `just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests'`: passed.
- `just build-debug-app`: passed.

Additional Focused Deletion Evidence:

- `testWorkspaceDeletionCleansUpNonTerminalPaneLifecycleAndDestroysTerminals`: passed.
- `testWorkspaceDeletionClosesDestroysOwnedTerminalsBeforeCommit`: passed.

## Evidence Map

- Design: `docs/specs/2026-06-20-ibudo-workspace-01-design.md`.
- Plan: `docs/plans/2026-06-20-ibudo-workspace-01.md`.
- Completion evidence: `docs/specs/2026-06-20-ibudo-workspace-01-completion.md`.
- `WorkspaceTabStoreSwiftPMTests` covers per-workspace tab store behavior.
- `WorkspaceStoreSwiftPMTests` covers runtime workspace model behavior, selection, deletion lifecycle, and terminal ownership boundaries.
- `IbudoPaneRuntimeSwiftPMTests` covers the full pane runtime package surface.
- Focused component tests cover runtime launch bootstrap, projection, app shell integration, session persistence boundaries, terminal metadata, terminal close policy, terminal config reload, session snapshots, and restore-adjacent launch behavior.

## Deferred Scope

- Workspace actions and the header switcher are deferred to `workspace.02`.
- Workspace persistence schema and restore replay are out of scope for `.01`.
- UI verification remains user-owned and is not claimed here.
