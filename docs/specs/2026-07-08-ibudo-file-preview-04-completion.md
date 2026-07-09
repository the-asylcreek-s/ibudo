# Ibudo file-preview.04 Completion

Date: 2026-07-09

Task: `file-preview.04` File Watching And Preview Refresh

## Scope Completed

- Added runtime-only local file watch contracts for Files roots and file-preview
  panes.
- Added pure routing policy for tree refresh keys, preview refresh keys, rescan
  fallback, and local-only path validation.
- Added `IbudoServices/FileWatch` watcher service, coalescer, and diagnostics
  helpers.
- Added production macOS local watcher coverage for selected root changes and
  preview modify/delete/recreate recovery.
- Added `FileWatchRefreshCoordinator` to own selected-surface subscriptions,
  lifecycle cleanup, stale-event discard, coalescing, and refresh dispatch.
- Wired watcher reconciliation into runtime bootstrap for Files root, preview
  focus, command target, action dispatch, pane close, restore, and teardown
  paths.
- Routed watcher-triggered tree refresh through `FileTreeRuntimeModel.refresh`
  and preview refresh through `FilePreviewRuntimeStore.refresh`.
- Added runtime traces and `.fileTree` Activity Events for watcher failures and
  watcher-triggered visible refresh failures with bounded metadata.
- Preserved existing preview loading behavior: ready content stays visible while
  refresh is pending, and deleted files resolve to the existing missing state.

## Boundary Held

- Local-only scope: no remote file watching, SFTP reads, remote previews, SSH
  helper filesystem events, or remote path support.
- No local search, fuzzy lookup, content search, SQLite file index records, Git
  badges, repository watchers, diffs, staging, or changed-only filtering.
- No file creation, rename, delete, move, copy, paste, drag/drop, trash, or
  destructive file-operation UI.
- No composer chips, terminal linkification, OSC hyperlink routing,
  path-under-cursor parsing, Cmd-click behavior, editor behavior, save flow, or
  browser-like preview behavior.
- No watcher subscriptions, event generations, refresh queues, failure-dedup
  keys, cached listings, stat results, or preview contents are persisted.
- Manual UI verification remains user-owned; this document does not claim
  manual visual or interaction signoff.

## Accepted Follow-up Fixes

- Cleared active watch scopes when streams finish or fail so a same-scope
  lifecycle reconcile can restart the watcher.
- Added restored selected file-preview watcher reconciliation after runtime
  launch.
- Wired real runtime trace and Activity Event append hooks into the coordinator,
  replacing test-only observability seams in app runtime construction.
- Added `file_preview.open` action-dispatch reconciliation so focusing an
  existing preview pane starts the watcher.
- Deduplicated watcher-triggered refresh failure Activity Events by watch scope
  and diagnostic code until success or restart clears the key.

## Evidence Map

- Design: `docs/specs/2026-07-08-ibudo-file-preview-04-design.md`.
- Plan: `docs/plans/2026-07-08-ibudo-file-preview-04.md`.
- Core contracts and routing: `IbudoCore/FileWatch/`.
- Local watcher service, coalescer, and diagnostics:
  `IbudoServices/FileWatch/`.
- Runtime coordinator: `Ibudo/FileWatch/FileWatchRefreshCoordinator.swift`.
- Runtime lifecycle wiring: `Ibudo/RuntimeLaunchBootstrap.swift`.
- SwiftPM coverage:
  `SwiftPMTests/IbudoCoreSwiftPMTests/*FileWatch*` and
  `SwiftPMTests/IbudoServicesSwiftPMTests/*FileWatch*`.
- Component coverage:
  `IbudoTests/FileWatchProductionSmokeTests.swift`,
  `IbudoTests/FileWatchRefreshCoordinatorTests.swift`,
  `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`,
  `IbudoTests/RuntimeLaunchBootstrapFilePreviewTests.swift`, and
  `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift`.

## Recorded Verification

Final implementation-thread evidence:

```sh
swift test --filter LocalFileWatchContractSwiftPMTests
```

Result: passed 12 Swift Testing tests.

```sh
swift test --filter FileWatchRoutingPolicySwiftPMTests
```

Result: passed 10 Swift Testing tests.

```sh
swift test --filter LocalFileWatchServiceSwiftPMTests
```

Result: passed 4 Swift Testing tests.

```sh
swift test --filter FileWatchCoalescerSwiftPMTests
```

Result: passed 4 Swift Testing tests.

```sh
swift test --filter FileWatchDiagnosticsSwiftPMTests
```

Result: passed 3 Swift Testing tests.

```sh
IBUDO_REAL_FILE_WATCHER_SMOKE=1 just focused-test IbudoComponentTests IbudoComponentTests/FileWatchProductionSmokeTests
```

Result: passed 2 XCTest tests. The smoke path covered local root
create/change/remove and preview modify/delete/recreate through nearest existing
ancestor recovery with explicit watcher stop and temporary-path cleanup.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/FileWatchRefreshCoordinatorTests
```

Result: passed 26 XCTest tests. This covered selected-surface watcher lifecycle,
stale-event discard, refresh coalescing, manual refresh bypass, pending-refresh
content preservation, deleted preview missing state, traces, Activity Events,
and failure deduplication.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
```

Result: passed 45 XCTest tests. This covered Files root runtime behavior plus
selected visible root watcher start/stop after root refresh.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests
```

Result: passed 26 XCTest tests. This covered preview runtime behavior plus
focused preview watcher start/stop and existing-preview `file_preview.open`
watcher reconciliation.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests/testRestoredSelectedFilePreviewPaneStartsWatcherAfterRuntimeLaunch
```

Result: passed 1 XCTest test. This covered restored selected file-preview
watcher startup after runtime launch.

```sh
just build-debug-app
```

Result: passed with `** BUILD SUCCEEDED **`.

Subagent review evidence:

- Spec-adherence review reported no blocker, P1, or P2 findings after the
  runtime reconciliation and failure-dedup fixes.
- Quality review reported no actionable findings after the same fixes and
  reran the existing-preview watcher regression successfully.

Whitespace and scoped non-goal evidence:

```sh
rg -n "LocalSearch|FileIndex|SFTP|RemoteFile|git_status|GitStatus|composer_chip|OSC hyperlink|cmd_click|file_tree\.(create|mkdir|rename|delete|move|paste|trash)" Ibudo IbudoCore IbudoServices IbudoCommands IbudoAppShell IbudoTests SwiftPMTests Package.swift project.yml
```

Result: matched only pre-existing unchanged Git status modules and tests under
`IbudoCore/Git`, `IbudoServices/Git`, and Git SwiftPM tests. No file-watch
implementation path matched the excluded scope.

## Tracker Scope

Only `file-preview.04` is complete. `file-preview.05`, Git refresh/status
features, remote file support, mutating file operations, composer file chips,
terminal linkification, and editor-style preview behavior remain out of scope.
