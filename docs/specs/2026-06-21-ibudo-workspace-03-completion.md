# workspace.03 Completion Evidence

Date: 2026-06-22

Task: `workspace.03` Workspace Session Persistence

## Completed Scope

- Added the workspace-aware resettable session schema: `session_workspaces`,
  `session_windows.selected_workspace_id`, and `session_workspace_tabs.workspace_id`.
- Backfilled legacy flat session rows into canonical `base` workspace ownership without
  destructively rewriting legacy payloads.
- Added workspace, window, and workspace-tab payload versions for workspace-shaped
  session persistence.
- Updated `SessionStore` row transport so current, replace, reset, rollback, malformed
  timestamp recovery, and summary counts include workspace rows.
- Replaced flat restore planning with a workspace-shaped plan carrying
  `selectedWorkspaceID` and restored workspace records.
- Preserved legacy `"default"` compatibility by planning legacy flat rows as `base`.
- Recovered invalid, duplicate, or missing `base` cases into a usable base workspace
  with warnings instead of crashing or losing saved rows.
- Added restored `WorkspaceStore` construction coverage while keeping production launch
  on a fresh default runtime.
- Projected full `WorkspaceStore` snapshots into workspace-aware session rows, including
  workspace order, names, default flag, selected workspace, and per-workspace selected tabs.
- Updated durable write coordination so workspace actions and non-base selected workspaces
  write the full workspace-aware snapshot instead of hitting the legacy flat-write guard.
- Preserved startup row protection: launch-time metadata/layout observations do not
  overwrite saved session rows before a real durable replacement write.
- Updated restore traces, activity diagnostics, and SQLite inspection output with
  workspace-aware counts and selected workspace fields.
- Kept production restart restore, terminal/SSH process restore, scrollback restore,
  command replay, startup-command application, workspace UI redesign, workspace shortcuts,
  native workspace menus, diagnostics UI, and visible reset UI out of scope.

## Verification Commands

```sh
just format
git diff --check
swift test --filter IbudoStorageSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests
just build-for-testing IbudoComponentTests
xcodebuild test-without-building -project Ibudo.xcodeproj -scheme IbudoComponentTests -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath ~/Library/Developer/Xcode/DerivedData/ibudo-dev -jobs 1 -only-testing:IbudoComponentTests/SessionRestorePlannerTests -only-testing:IbudoComponentTests/SessionSnapshotProjectionTests -only-testing:IbudoComponentTests/SessionPersistenceCoordinatorTests -only-testing:IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests -only-testing:IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests -only-testing:IbudoComponentTests/RuntimeLaunchBootstrapTests -only-testing:IbudoComponentTests/IbudoAppSessionRestoreTests
just session-restore-sqlite-inspection-test
just build-debug-app
```

Results:

- `just format`: passed.
- `git diff --check`: passed.
- `swift test --filter IbudoStorageSwiftPMTests`: passed, 51 tests.
- `swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests`:
  passed, 32 tests.
- `just build-for-testing IbudoComponentTests`: passed.
- Focused `xcodebuild test-without-building` component pass: passed, 196 tests, one
  expected inspection-harness skip because
  `IBUDO_SESSION_RESTORE_SQLITE_INSPECTION_DATABASE_URL` is unset.
- `just session-restore-sqlite-inspection-test`: passed, one test, 0 failures.
- `just build-debug-app`: passed.

The focused Xcode command used `-enableCodeCoverage NO`, serial execution, and the
shared DerivedData path.

## SQLite Inspection Evidence

Command:

```sh
just session-restore-sqlite-inspection-test
```

Result:

- Passed: one test, 0 failures.
- Printed workspace-aware session counts and row fields:

```text
1
1
2
3
2
main-window|base
base|1|{"createdAt":"2026-06-22T08:36:16Z","isDefault":true,"name":"base","selectedWorkspaceTabID":"tab-2","updatedAt":"2026-06-22T08:36:16Z","version":1,"workspaceID":"base"}
tab-1|base|0
tab-2|base|1
```

This proves the inspection harness can query `session_workspaces`,
`selected_workspace_id`, and `workspace_id`.

## IbudoDebug Runtime Smoke Evidence

The runtime smoke test used `IbudoDebug`, not release `Ibudo`.

- Launched
  `/Users/asyl/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app`.
- Confirmed bundle identity `com.ibudo.app.debug` and app name `IbudoDebug`.
- Computer Use read the app as `App: Ibudo Debug`.
- Created `Workspace 2` through the debug workspace switcher.
- Debug trace under `/Users/asyl/Library/Logs/IbudoDebug/runtime.trace.ndjson`
  recorded `workspace.lifecycle.create`, `action.id = workspace.create`, and
  `storage.session.write` with `workspace_row_count = 2`.
- The debug SQLite database, now at
  `/Users/asyl/Library/Application Support/IbudoDebug/server.sqlite`, contained:
  - `session_workspaces`: `base` and `Workspace 2`,
  - `session_windows.selected_workspace_id`: the new workspace ID,
  - `session_workspace_tabs.workspace_id`: one tab scoped to `base` and one scoped to
    the new workspace.
- After restarting only `IbudoDebug`, Computer Use showed the runtime launched fresh on
  `base`, as required by this task.
- The same debug SQLite rows remained intact after restart.
- Restore-plan trace after restart showed `session.workspace_row_count = 2`,
  `session.workspace_count = 2`, the saved selected workspace ID, and
  `session.restore_mode = restored`.
- Startup write attempts after restart were skipped with
  `startup_preserving_saved_rows`.

This smoke test proves workspace.03 persistence and startup-row protection in the
debug app without claiming visual acceptance for restored workspace UI.

## Source Scan Evidence

Scoped source scans from the implementation plan were run after the final fix pass.

Results:

- No new excluded workspace action descriptors such as `workspace.goto`, copy,
  duplicate, move, reorder, or archive were found.
- Workspace shortcut/keymap hits were pre-existing workspace-context bindings and tests,
  not new workspace.03 shortcut additions.
- Workspace menu hits were pre-existing workspace-tab/native-menu surfaces, not new
  native workspace menus.
- Command-palette hits were pre-existing workspace-tab rows, not new workspace rows.
- Rename/delete prompt hits were existing action/runtime paths and tests, not new prompt
  UI.
- Diagnostics/reset UI scan returned no matches.
- Terminal restore scan returned existing config and focus symbols, not restored
  terminal/SSH launch, scrollback restore, command replay, or startup-command replay.
- `non_base_workspace_legacy_session_write` remains only as defensive skip code and
  negative assertions; normal successful write tests assert workspace-aware writes do
  not hit it.

## Review Evidence

- Five blind reviewer subagents reviewed the complete implementation against the
  workspace.03 design and plan after task 7.
- Blocking findings were fixed through implementer subagents and rerun through the full
  blind-review pass.
- The final blind review pass had all five reviewers report `NO ISSUES`.

## Evidence Map

- Schema and transport evidence: SwiftPM storage tests cover migration columns/table,
  backfill, deterministic row transport, replacement rollback, reset, row counts, and
  malformed timestamp recovery.
- Restore-planning evidence: component restore planner tests cover valid workspace
  restore, legacy default/base mapping, selected workspace fallback, workspace/tab
  pruning, duplicate/missing base recovery, and warning attribution.
- Runtime model evidence: SwiftPM workspace store tests cover restored multi-workspace
  construction, allocator safety, collision recovery, empty workspace recovery, and
  selected workspace fallback.
- Snapshot evidence: component projection tests cover full workspace-store snapshots,
  workspace-aware payloads, pane/layout pruning, composer/maximized exclusions, and
  terminal environment sanitization.
- Persistence coordination evidence: component tests cover durable workspace-aware
  writes, debounced capture, startup/reset suppression, failure safety, reset behavior,
  and removal of the normal non-base legacy skip path.
- Startup evidence: app restore and runtime launch tests cover read-only startup
  planning, trace/activity diagnostics, saved-row preservation, and the requirement that
  restored workspaces do not seed production runtime launch.
- Inspection evidence: `just session-restore-sqlite-inspection-test` prints workspace
  rows and selected workspace fields.

## Deferred Scope

- Applying restored workspace/tab/pane state to production startup remains deferred.
- Restoring live terminal processes, SSH sessions, scrollback, commands, startup
  commands, composer drafts, and runtime handles remains out of scope.
- New workspace shortcuts/keymaps, native workspace menus, command-palette workspace
  rows, workspace reorder, multi-window behavior, diagnostics UI, and visible reset UI
  remain out of scope.
- User visual acceptance remains user-owned and is not claimed by this completion
  evidence.
