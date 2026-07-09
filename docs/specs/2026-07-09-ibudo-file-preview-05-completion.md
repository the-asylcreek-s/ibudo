# Ibudo file-preview.05 Completion

Date: 2026-07-09

Task: `file-preview.05` Local Search And File Index

## Scope Completed

- Added pure file-search contracts and policy for root identities, request
  identities, index generations, file-search records, snapshots, query
  normalization, limits, status values, and result ranking inputs.
- Added rebuildable GRDB storage for derived file-search index state and search
  records without changing non-derived user/session tables.
- Added local metadata scanning with record-count, depth, and elapsed-time
  limits, hidden/static-noise filtering, symlink containment checks, and
  diagnostics.
- Added selected-tab file-search runtime state for current local Files roots,
  stored snapshot loading, background rebuilds, query execution, stale-result
  discard, tab/root cleanup, watcher stale marks, and reset/rebuild storage
  gating.
- Wired `.04` watcher intake into file-search stale marking and rebuild
  enqueueing without adding another watcher subscription.
- Added diagnostics actions for rebuilding and resetting the selected current
  local file-search index.
- Added Files panel query UI backed by runtime-only query state. Empty queries
  keep the existing lazy tree path; non-empty queries render indexed flat rows.
- Added search state rendering for indexing, stale, limited, failed,
  unavailable, mismatch/searching, and empty-result cases.
- Added Root Search file rows for the selected current local root from a
  precomputed, bounded, file-only runtime candidate cache.
- Ensured file-result activation dispatches `file_preview.open` with `path`
  and `root_path`, and Root Search file row activation does not persist
  `command_usage`.

## Boundary Held

- Local-only scope: no SSH/SFTP/remote file indexing or remote file search.
- No content search, symbol search, Git-aware file results, Git status filters,
  recent-file ranking, full-workspace index, or global multi-root search.
- No file creation, rename, delete, move, copy, paste, trash, terminal
  path-linkification, or "open terminal here" behavior.
- File-search rows, cached snapshots, query state, scanner diagnostics, and
  runtime UI state remain derived/runtime data.
- Command palette file rows consume cached runtime candidates only. Palette
  keystrokes do not run recursive scans or SQLite file-search queries.
- Manual UI verification remained user-owned during implementation. User
  visual and interaction signoff was completed and correlated with runtime
  traces on 2026-07-09.

## Additional Accepted Fixes

Post-review shipping blockers fixed on 2026-07-09:

- Active Files searches are reissued when the current Files root or index status
  changes, and active runtime queries are rerun after rebuild completion.
- Diagnostics reset/rebuild actions no longer require the Files panel to be
  active when a valid selected local root is available from the current tab
  context.
- Newer queued/indexing/failed index generations are treated as current on
  startup while retaining older usable records for the same root scope.
- Failed search/index states keep retained rows visible when rows exist.
- Active tree watcher events now feed file-search stale/rebuild intake after a
  current tree refresh failure.
- Root Search file candidates are ranked against the palette query before the
  final row cap, so exact matches outside the previous first-200 prefix can
  appear.

## Evidence Map

- Design: `docs/specs/2026-07-09-ibudo-file-preview-05-design.md`.
- Plan: `docs/plans/2026-07-09-ibudo-file-preview-05.md`.
- Core contracts and policy: `IbudoCore/FileSearch/`.
- Storage and migrations: `IbudoStorage/FileSearch/`,
  `IbudoStorage/AppDatabase.swift`, and `IbudoStorage/DatabaseMigration.swift`.
- Local scanner and diagnostics: `IbudoServices/FileSearch/`.
- Runtime model/store and lifecycle wiring: `Ibudo/FileSearch/`,
  `Ibudo/RuntimeLaunchBootstrap.swift`, and
  `Ibudo/FileWatch/FileWatchRefreshCoordinator.swift`.
- Diagnostic action descriptors and handlers: `IbudoCommands/FileSearch/` and
  `IbudoCommands/BuiltInActions.swift`.
- Root Search file source: `IbudoCommands/RootSearch/FileSearchRootSearchSource.swift`.
- Files panel query UI: `IbudoAppShell/FileTree/` plus app-shell sidebar/window
  wiring.
- Command palette usage guard:
  `IbudoAppShell/CommandPalette/CommandPaletteController.swift`.
- SwiftPM coverage:
  `SwiftPMTests/IbudoCoreSwiftPMTests/*FileSearch*`,
  `SwiftPMTests/IbudoStorageSwiftPMTests/*FileSearch*`,
  `SwiftPMTests/IbudoServicesSwiftPMTests/*FileSearch*`, and
  `SwiftPMTests/IbudoCommandsSwiftPMTests/*FileSearch*`.
- Component/unit coverage:
  `IbudoTests/FileSearchRuntimeTests.swift`,
  `IbudoTests/FileTreePanelViewTests.swift`,
  `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`,
  `IbudoTests/RuntimeLaunchBootstrapTests+CommandPalette.swift`, and
  `IbudoTests/CommandPaletteControllerTests.swift`.

## Recorded Verification

Final implementation-thread evidence:

```sh
swift test --filter FileSearch
```

Result: passed 58 Swift Testing tests. This covered the core contracts,
policy, migration/store behavior, local scanner budgets and diagnostics,
diagnostic actions, and Root Search file source.

```sh
swift test --filter FileSearchIndexStore
```

Result: passed 13 Swift Testing tests.

```sh
swift test --filter FileSearchIndexMigrationSwiftPMTests
```

Result: passed 2 Swift Testing tests.

```sh
swift test --filter LocalFileSearchIndexServiceSwiftPMTests
```

Result: passed 13 Swift Testing tests. These covered off-main rebuild work,
record-count limiting, depth-budget limiting, elapsed-time limiting, unreadable
children, static-noise pruning, hidden file indexing, symlink containment,
remote/invalid/unavailable roots, and cancellation.

```sh
swift test --filter FileSearchDiagnosticActionSwiftPMTests
```

Result: passed 5 Swift Testing tests.

```sh
swift test --filter FileSearchRootSearchSourceSwiftPMTests
```

Result: passed 7 Swift Testing tests. This covered file-only rows, scoped
payloads, nil row action IDs, root scoping, searchable basename/relative-path
text, omitted unsafe secondary actions, and pre-ranking bounds.

```sh
swift test --filter RootSearchEngineSwiftPMTests
```

Result: passed 14 Swift Testing tests. This included nil-action-ID rows not
becoming recent command rows.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/FileSearchRuntimeTests
```

Result: passed 25 XCTest tests. This covered selected-root reconciliation,
tab/root retarget cancellation, stale-result discard, watcher stale/rebuild
intake, reset/rebuild races, Activity Event recording for user reset/rebuild
and terminal failure, storage-gate behavior, direct tree/preview behavior after
reset, and precomputed bounded Root Search candidates.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests
```

Result: passed 19 XCTest tests. This covered empty-query tree preservation,
indexed search rows and `file_preview.open` payloads, filter flags, limited and
failed states, stale-empty rendering, query/filter/root mismatch hiding of old
rows, and existing tree keyboard behavior.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
```

Result: passed 50 XCTest tests. This covered Files root runtime behavior,
file-search reconciliation after selected tree root, search query updates,
watcher tree refresh behavior, and existing file-tree action routing.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testCommandPaletteIncludesCurrentRootFileRows
```

Result: passed 1 XCTest test. This covered cached current-root Root Search file
rows, `file_preview.open` activation, skipped `file_preview.open`
command-usage persistence, and preserved normal command usage recording.

The plan's broad `RuntimeLaunchBootstrapTests+CommandPalette` selector maps to
target-qualified tests on `RuntimeLaunchBootstrapTests`; the focused selector
above covers the added file-row contract.

```sh
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteControllerTests
```

Result: passed 36 XCTest tests. This guarded command palette dispatch,
confirmation, focus restoration, action-list behavior, and normal usage
recording after the file-row usage guard.

```sh
just build-debug-app
```

Result: passed with `** BUILD SUCCEEDED **`.

```sh
git diff --check
```

Result: clean.

Post-review hardening verification on 2026-07-09:

```sh
swift test --filter FileSearchDiagnosticActionSwiftPMTests
```

Result: passed 6 Swift Testing tests.

```sh
swift test --filter FileSearchIndexStoreSwiftPMTests
```

Result: passed 13 Swift Testing tests.

```sh
swift test --filter FileSearch
```

Result: passed 59 Swift Testing tests.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests
```

Result: passed 20 XCTest tests.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/FileSearchRuntimeTests
```

Result: passed 27 XCTest tests.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/FileWatchRefreshCoordinatorTests
```

Result: passed 34 XCTest tests.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
```

Result: passed 50 XCTest tests.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testCommandPaletteIncludesCurrentRootFileRows
```

Result: passed 1 XCTest test.

```sh
git diff --no-index --check /dev/null <each untracked file>
```

Result: clean for every untracked file.

Scoped prohibited-scope scan:

```sh
(git diff --name-only; git ls-files --others --exclude-standard) \
  | rg -v '^docs/' \
  | xargs rg -n "content search|symbol search|git status|SFTP|ssh remote|open terminal here"
```

Result: no matches.

Diff-level sensitive-term scans for file-search/root-search implementation
changes also returned no matches for content/symbol/Git/remote search,
file-mutation actions, terminal path linkification, or file-row
`command_usage` persistence.

## Manual UI And Runtime Verification

User-owned manual UI verification completed on 2026-07-09. The interaction
results were correlated with
`~/Library/Logs/IbudoDebug/runtime.trace.ndjson`:

- Files panel indexed search completed against the selected local
  `~/Documents/ibudo/docs` root. Activating a flat search result dispatched
  `file_preview.open` from the Files panel at `2026-07-09T19:14:42.644Z` and
  opened and focused preview pane `pane-34` successfully.
- Root Search used the current local-root candidate cache and dispatched
  `file_preview.open` from the command palette successfully at
  `2026-07-09T19:09:40.142Z`, opening preview pane `pane-32`.
- `diagnostics.reset_file_search_index` dispatched and completed successfully
  at `2026-07-09T19:11:14Z`. Direct tree browsing and direct preview opening
  remained usable immediately afterward, including successful preview open for
  `ibudo-research-notes.md` in pane `pane-33`.
- `diagnostics.rebuild_indexes` dispatched successfully at
  `2026-07-09T19:14:27.442Z`; its queued rebuild started and completed
  successfully by `2026-07-09T19:14:27.531Z`.
- Matching file-watch events refreshed the active tree, marked the current
  search index stale, queued rebuild work, and completed the latest index
  generation successfully. A missing-directory refresh race for
  `~/Documents/ibudo/docs/house` recorded `file.watch.refresh_failed`; the
  coordinator still marked the index stale, discarded the older result, and
  completed generation 4 successfully. No duplicate panel watcher subscription
  appeared during the verification window.

The manual visual results and correlated runtime evidence leave no remaining
manual acceptance gap for `file-preview.05`.

## Review Evidence

- Task 6 spec and quality review approved after fixes for stale-empty,
  stale-query, and root-mismatch search rendering.
- Task 7 spec and quality review approved after fixes for file-only Root Search
  rows and precomputed bounded runtime candidates.
- Final quality review reported no code correctness blocker across
  file-search/storage/scanner/runtime/UI/root-search paths after completion
  closeout was added.

## Tracker Scope

Only `file-preview.05` is complete. `file-preview.06`, Git search, content
search, symbol search, remote file search, full-workspace search, recent-file
ranking, mutating file-manager operations, terminal linkification, and broader
hardening remain out of scope.
