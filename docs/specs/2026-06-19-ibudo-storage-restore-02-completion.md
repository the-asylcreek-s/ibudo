# storage-restore.02 Completion Evidence

Date: 2026-06-20
Task: `storage-restore.02` Structural Session Persistence

## Completed Scope

- Persisted structural session snapshots into the existing SQLite `session_*` tables for windows, workspace tabs, pane tabs, and layout snapshots.
- Added typed V1 payloads for workspace tabs, pane tabs, layouts, focus state, sidebar state, and terminal structural context.
- Added restore planning that decodes saved rows, validates relationships, prunes invalid records, emits diagnostics, and recovers a safe default when needed.
- Preserved saved startup rows while restore planning is active so launch-time initialization does not rewrite or erase durable session state.
- Added explicit session reset behavior that clears only session persistence rows.
- Added durable writes for action-mediated structural changes, terminal close/exit paths, layout changes, focus changes, and sidebar snapshot state.
- Kept terminal restore structural only: runtime handles, process state, scrollback, commands, composer drafts, maximize state, terminal/SSH launch, and environment override replay are out of scope.
- Aligned reserved pane payload context slots with the documented optional `*Context` schema and covered omitted/null decoding.

## SQLite Inspection Evidence

Command:

```sh
just session-restore-sqlite-inspection-test
```

Result:

- Passed: 1 test, 0 failures.
- The harness asserted `DatabaseSummaryStore.summary(...)` row counts for persisted session tables:

```text
session_windows|1
session_workspace_tabs|2
session_pane_tabs|3
session_layout_snapshots|2
```

- The bounded layout preview showed persisted layout payloads for both workspace tabs, including stable slot IDs and pane membership:

```text
tab-1|1|{"layoutState":{"lastGeometrySnapshot":{"capturedAt":"2026-06-20T15:05:39Z","frames":[{"height":0,"slotID":"slot-1","width":0,"x":0,"y":0},{"height":0,"slotID":"slot-2","width":0,"x":0,"y":0}]},"root"
tab-2|1|{"layoutState":{"root":{"kind":"leaf","slotID":"slot-3"},"selectedSlotID":"slot-3","slotRecords":[{"contentIDs":["pane-3"],"createdAt":"2026-06-20T15:05:39Z","id":"slot-3","selectedContentID":"pane-3"
```

## Verification Commands

```sh
git diff --check
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionRestorePlannerTests/testPlannerDecodesPanePayloadsWithOmittedOrNullReservedContextSlots'
just session-restore-sqlite-inspection-test
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionRestorePlannerTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'
just build-debug-app
just build
just swiftpm-test
```

Results:

- `git diff --check`: passed.
- Reserved pane context schema focused test: passed, 1 test, 0 failures.
- SQLite inspection harness: passed, 1 test, 0 failures.
- `SessionRestorePlannerTests`: passed, 23 tests, 0 failures.
- `SessionPersistenceCoordinatorTests`: passed, 26 tests, 0 failures, 1 skipped because the inspection environment variable was absent; the dedicated SQLite inspection harness covered that path.
- `just build-debug-app`: passed.
- `just build`: passed.
- `just swiftpm-test`: passed.

Notes:

- Xcode emitted non-fatal `com.apple.linkd.autoShortcut` warnings during component tests.
- SwiftPM emitted non-fatal Ghostty configuration diagnostics during the test run.

## Evidence Map

- `storage.session.write` trace evidence: covered by persistence coordinator tests for successful writes, skipped writes, failed writes, startup preservation, and reset events.
- Restore-planning evidence: covered by restore planner tests and app restore tests for valid plans, pruned invalid rows, recovered defaults, diagnostics, and startup row preservation.
- Action-mediated write evidence: covered by persistence and command-path tests for structural pane/workspace mutations and reset dispatch.
- Terminal-exit durable write evidence: covered by terminal runtime close-policy tests and persistence coordinator coverage around close/focus/write paths.
- Sidebar-state evidence: covered as part of the typed payload and restore-planner round-trip surface for saved session state.
- Reset evidence: covered by persistence coordinator reset tests and trace assertions for `session_restore_reset`.
- Reset discoverability evidence: covered by SwiftPM command tests for command/template visibility boundaries and absence from keymap/menu/root-search surfaces.

## Deferred Scope

- Applying restored app/runtime state on launch is deferred to `storage-restore.03`.
- Restoring live terminal processes, SSH sessions, scrollback, command replay, composer drafts, maximize state, and runtime handles remains out of scope.
- User-facing UI verification is intentionally not claimed here.
