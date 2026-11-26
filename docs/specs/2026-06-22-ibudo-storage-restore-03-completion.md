# storage-restore.03 Completion Evidence

Date: 2026-06-22

Task: `storage-restore.03` Terminal And Pane Restore

## Completed Scope

- Applied the workspace-shaped restore plan during production startup for restored
  and recovered session plans.
- Restored the runtime owner hierarchy from saved workspace rows, including selected
  workspace, per-workspace selected tab, tab ownership, pane IDs, focus history,
  sidebar state, and layout slot IDs.
- Launched restored local terminal panes as fresh terminal sessions from
  planner-hydrated effective cwd.
- Reused existing terminal cwd validation so invalid restored cwd falls back safely
  and records restore-specific diagnostics.
- Rehydrated only revalidated sanitized terminal environment overrides for restored
  launch input.
- Preserved startup rows while restore application and initial restored terminal
  launch side effects were active, then allowed normal post-restore session writes.
- Kept disabled restore mode on the fresh default runtime path while preserving saved
  rows.
- Kept `recoveredDefault` as a recovered usable runtime that launches only fresh
  default terminal handles.
- Kept process identity, runtime handles, PID, scrollback, command history, command
  replay, previous command text, startup commands, composer drafts, progress state,
  notification unread state, browser/file-preview/Changes/captured-panel state,
  diagnostics UI, visible reset UI, workspace UX changes, and storage schema changes
  out of scope.
- Did not add a generic local `ssh` launch substitute. First-class SSH pane restore is
  not applicable in the current product tree because first-class SSH panes, persisted
  SSH pane context, and SSH runtime launch support do not exist yet.

## SQLite Inspection Evidence

Command:

```sh
just session-restore-sqlite-inspection-test
```

Result:

- Passed: one selected component test, 0 failures.
- Printed workspace-aware session counts and row fields:

```text
session_windows|1
session_workspaces|2
session_workspace_tabs|2
session_pane_tabs|3
session_layout_snapshots|2
window-main|workspace-main|workspace-main
base|0|base|tab-a
workspace-main|1|Feature|tab-b
tab-a|base|1|base
tab-b|workspace-main|1|workspace-main
pane-a|tab-a|1|terminal|/stale|/Users/asyl
pane-b|tab-a|2|terminal|/private/tmp|
pane-c|tab-b|1|terminal|/Users/asyl|
```

The harness asserts saved workspace-aware rows remain intact immediately after
runtime restore application, before any synthetic post-preservation write.

## IbudoDebug Runtime Evidence

The runtime smoke test used `IbudoDebug`, not release `Ibudo`.

- Backed up the existing debug database under
  `~/Library/Application Support/IbudoDebug/codex-backup-20260622-200750`.
- Seeded the debug database with the SQLite inspection fixture. Its current path
  is `~/Library/Application Support/IbudoDebug/server.sqlite`.
- Built `IbudoDebug` with `just build-debug-app`.
- Launched
  `/Users/asyl/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app`.
- Computer Use confirmed `Ibudo Debug` was frontmost and running.
- Runtime traces under `~/Library/Logs/IbudoDebug/runtime.trace.ndjson` showed:

```text
storage.session.restore_plan|succeeded|restored|workspace-main|2
storage.session.restore_apply|succeeded|restored|workspace-main|2|3
terminal.restore.launch|succeeded|pane-a
terminal.restore.launch|succeeded|pane-b
terminal.restore.launch|succeeded|pane-c
startup.runtime|succeeded
```

- Controlled relaunch without accessibility inspection preserved
  `session_windows.selected_workspace_id = workspace-main`.
- Restored the original debug database after the smoke test.

Computer Use accessibility snapshots timed out for `IbudoDebug`, so automated
evidence does not claim visual signoff. User-owned visual verification confirmed
that the restored UI works and restore returns correctly.

## Verification Commands

```sh
just format
git diff --check
swift test --filter IbudoStorageSwiftPMTests.SessionStoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests
swift test --filter IbudoTerminalRuntimeSwiftPMTests.TerminalRuntimeRegistryTests
swift test --filter IbudoTerminalRuntimeSwiftPMTests.TerminalMetadataPolicySwiftPMTests
just build-for-testing IbudoComponentTests
just build-for-testing IbudoIntegrationTests
just session-restore-sqlite-inspection-test
just build-debug-app
```

Results:

- `just format`: passed.
- `git diff --check`: passed.
- `SessionStoreSwiftPMTests`: passed, 12 tests.
- `WorkspaceStoreSwiftPMTests`: passed, 32 tests.
- `TerminalRuntimeRegistryTests`: passed, 42 tests.
- `TerminalMetadataPolicySwiftPMTests`: passed, 7 tests.
- `just build-for-testing IbudoComponentTests`: passed.
- `just build-for-testing IbudoIntegrationTests`: passed.
- `just session-restore-sqlite-inspection-test`: passed, one selected component
  test, 0 failures.
- `just build-debug-app`: passed.

Focused Xcode test execution was unstable in earlier runs after the test bundle
launched; the final SQLite inspection selector later passed successfully. Xcode
workflows used `-enableCodeCoverage NO`, serial execution, and the shared
DerivedData path from `justfile`.

## Review Evidence

- Five blind reviewers reviewed the implementation against the plan and spec.
- First pass found startup-preservation and environment-revalidation blockers.
- A second pass found an SQLite inspection harness blocker.
- After fixes, a third blind review pass returned 5/5 approvals with no findings
  and no blocking residual gaps.

## Evidence Map

- Restore application: covered by runtime bootstrap tests, `IbudoDebug` trace
  evidence, and `storage.session.restore_apply`.
- Workspace-shaped owner hierarchy: covered by runtime restore tests and SQLite
  inspection rows for window, workspace, tab, pane, and layout ownership.
- Fresh local terminal launch: covered by runtime restore tests, terminal runtime
  bootstrap tests, and `terminal.restore.launch` traces for `pane-a`, `pane-b`,
  and `pane-c`.
- Invalid cwd fallback: covered by terminal runtime bootstrap tests and
  restore-specific diagnostics.
- Startup row preservation and post-restore writes: covered by session persistence
  coordinator tests and runtime restore tests.
- Environment boundary: covered by planner/runtime tests proving denied, secret,
  raw, and arbitrary environment values are not restored or logged.
- Excluded process/scrollback/command replay behavior: covered by source scans and
  tests that restore fresh terminal sessions only.
- SSH boundary: covered by source scans proving first-class SSH pane context/runtime
  support is absent and no generic local `ssh` substitute was added.

## Deferred Scope

- First-class SSH pane restore remains future work for the task that introduces
  durable SSH pane context and runtime launch support.
- Browser, file-preview, Changes, composer restart restore, diagnostics UI, visible
  reset UI, and workspace UX changes remain outside `storage-restore.03`.
