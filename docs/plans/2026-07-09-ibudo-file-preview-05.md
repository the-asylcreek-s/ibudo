# Ibudo File Preview 05 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Implement `file-preview.05` as rebuildable local file search/index records for the selected workspace tab's current local Files root, with indexed Files filtering, Root Search file rows, watcher-driven staleness, and scoped diagnostics reset/rebuild.

**Architecture:** Add pure file-search contracts on top of the completed file-tree path policy, add queryable rebuildable GRDB storage for `file_tree_index` and `search_records`, then wire a selected-root runtime store that scans local path metadata off the main actor. Files panel search and Root Search consume cached current-root snapshots and dispatch existing preview/file-tree actions; the filesystem remains the source of truth.

**Tech Stack:** Swift 6, Swift Concurrency, SwiftUI, Foundation file APIs, GRDB, `IbudoCore`, `IbudoStorage`, `IbudoServices`, `IbudoCommands`, `IbudoAppShell`, `Ibudo`, SwiftPM tests, XCTest component tests, XcodeGen `project.yml`, `just`.

**Source Spec:** `docs/specs/2026-07-09-ibudo-file-preview-05-design.md`

---

## Repo Reconciliation

- Verified: `docs/specs/2026-06-02-ibudo-task-catalog.md` defines `file-preview.05` as local search and file index work, depends on `file-preview.04` and `storage-restore.01`, and requires rebuildable records, off-main large-root indexing, diagnostics reset/rebuild, and stale-result discard.
- Verified: `docs/specs/2026-06-02-ibudo-task-completion.md` marks `file-preview.03` and `file-preview.04` complete, and `file-preview.05` not started.
- Verified: `file_tree_index` and `search_records` exist in the initial schema as placeholder derived tables with opaque payload columns, and `DatabaseSummaryStore.defaultKnownTables` already reports both.
- Verified: migrations are versioned through `DatabaseMigration.defaultMigrations`; do not rewrite the shipped initial migration. Add a new migration version for queryable file-search/index storage.
- Verified: `FileTreePolicy` already owns local absolute path validation, lexical containment, relative path derivation, hidden dotfile classification, static-noise classification, directory-first sorting, and the 2,000-row tree listing cap.
- Verified: `LocalFileTreeService.list(_:)` runs directory listing work in a detached utility task and records whether it executed on the main thread.
- Verified: `FileTreeRuntimeModel` owns selected-root state, request generation, expanded/selected paths, loaded directory states, stale request discard, `refresh(path:)`, and `refreshForFileWatch(path:)`.
- Verified: `FileTreeRuntimeStore.reconcileSelectedTab(context:liveTabIDs:)` resolves the selected tab's current local Files root from action context and `lastTerminalLikePane`.
- Verified: `FileWatchRefreshCoordinator` owns active selected-tab tree/preview watcher lifetimes and routes tree events through `FileWatchRoutingPolicy`; `.05` must consume active-root watch events through this completed coordinator, not start a second watcher system.
- Verified: `RootSearchResultKind.file` already exists, `RootSearchRow` supports `kind: .file`, primary/secondary actions, match ranges, searchable text, and scoring through `RootSearchEngine`.
- Verified: current command palette rows are assembled in `RuntimeLaunchBootstrap.commandPaletteController(...)` from action, tmux, and snippet sources; file rows need to be added there from a runtime-supplied current-root snapshot.
- Verified: `IbudoCommands` depends only on `IbudoCore`; command/root-search file sources must not import storage, runtime, services, or AppKit.
- Verified: `FileTreePanelModel` and `FileTreePanelView` currently render toolbar filters and lazy tree rows only; there is no query field or indexed result mode.
- Verified: `BuiltInActions` currently registers `file_tree.*`, `file_preview.*`, and `diagnostics.reset_session_restore`; `.05` needs new diagnostics descriptors and handlers.
- Verified: SwiftPM test targets are path-based. New SwiftPM tests under existing `SwiftPMTests/<TargetName>SwiftPMTests/` folders do not require `Package.swift` changes unless dependencies change.
- Verified: `IbudoComponentTests` has explicit test file membership in `project.yml`. New component test files under `IbudoTests` must be added to `IbudoComponentTests`, excluded from `IbudoUnitTests` if app-host behavior is required, and followed by `just generate`.

## Local Command Policy

- Do not commit unless explicitly requested.
- Prefer SwiftPM tests for pure contracts, ranking, storage, scanner, command descriptors, and root-search row construction.
- Use repo `just` recipes for Xcode checks so shared DerivedData, serial execution, and `-enableCodeCoverage NO` are preserved.
- Use `just focused-test <scheme> <test-selector>` for runtime bootstrap, app-shell, and component checks.
- Run `just generate` only after `project.yml` changes.
- Run `just build-debug-app` before completion because this task wires storage migrations, background services, runtime lifecycle, command palette, and SwiftUI.
- Run `git diff --check` before completion.
- For new untracked docs, pair `git diff --check` with `git diff --no-index --check /dev/null <file>` if the doc is still untracked.
- Tests can take at least two minutes; keep focused selectors while iterating.
- Do not put reusable build state under `/private/tmp`. Remove disposable `/private/tmp/ibudo-*` paths created by scanner tests unless the user explicitly asks to preserve them.

## File / Ownership Map

- Create: `IbudoCore/FileSearch/FileSearchContracts.swift`
  Owns root identity, index/query generation, content revision, status, records, queries, results, summaries, and explicit unavailable/failure reasons.
- Create: `IbudoCore/FileSearch/FileSearchPolicy.swift`
  Owns local-only record validation, root containment, record ID derivation, normalization, hidden/static-noise filtering decisions, query caps, scanner budgets, stale-result identity, and ranking inputs.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/FileSearchContractSwiftPMTests.swift`
  Proves Codable/equality/hash defaults, generation increments, status values, and local-only contracts.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/FileSearchPolicySwiftPMTests.swift`
  Proves path validation, relative path identity, hidden/static-noise filtering, query normalization, 200-result query cap, 50,000-record root cap, depth budget, elapsed-time budget, and stale-result discard rules.
- Create: `IbudoStorage/FileSearch/FileSearchIndexMigration.swift`
  Preferred location for a version 5 migration that converts `file_tree_index` and `search_records` from placeholder derived rows into queryable derived tables/indexes.
- Modify: `IbudoStorage/DatabaseMigration.swift`
  Adds the new file-search migration to `DatabaseMigration.defaultMigrations`.
- Create: `IbudoStorage/FileSearch/FileSearchIndexStore.swift`
  Owns GRDB access, transactions, root status rows, search records, replace-by-root/generation, search queries, snapshots, clear/reset, and summaries.
- Test: `SwiftPMTests/IbudoStorageSwiftPMTests/FileSearchIndexMigrationSwiftPMTests.swift`
  Proves the migration applies after existing migrations and leaves unrelated tables intact.
- Test: `SwiftPMTests/IbudoStorageSwiftPMTests/FileSearchIndexStoreSwiftPMTests.swift`
  Proves transactional replacement, capped deterministic search, stale/failed statuses, root/all clear behavior, corrupt derived-row recovery, and row-count summaries.
- Create: `IbudoServices/FileSearch/LocalFileSearchIndexService.swift`
  Owns recursive local metadata scanning, symlink containment checks, static-noise subtree pruning, unreadable-child diagnostics, record/depth/elapsed-time limits, partial scan summaries, and off-main execution.
- Create: `IbudoServices/FileSearch/FileSearchDiagnostics.swift`
  Owns redacted bounded trace/activity metadata for scans, queries, limit reasons, stale discards, reset, rebuild, and failures.
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/LocalFileSearchIndexServiceSwiftPMTests.swift`
  Proves off-main scans, record/depth/elapsed-time limits, skipped unreadable children, symlink escape rejection, hidden-file indexing, static-noise pruning, and root-unreadable failure.
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/FileSearchDiagnosticsSwiftPMTests.swift`
  Proves path redaction, query text omission, count fields, duration fields, and message truncation.
- Create: `Ibudo/FileSearch/FileSearchRuntimeModel.swift`
  Owns per-tab current-root search state, query state, cached snapshots, root/index/content generations, stale-result discard, and view-facing status.
- Create: `Ibudo/FileSearch/FileSearchRuntimeStore.swift`
  Owns selected-tab reconciliation, background scan tasks, store/service coordination, cached current-root Root Search snapshots, reset/rebuild entrypoints, watcher-event intake, and cleanup for removed tabs.
- Modify: `Ibudo/FileWatch/FileWatchRefreshCoordinator.swift`
  Adds a narrow active tree-watch event callback or equivalent hook so file-search runtime can mark the matching active root stale and enqueue index refresh/rebuild work without owning watcher subscriptions.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Instantiates `FileSearchRuntimeStore`, wires storage/service dependencies, reconciles after file-tree root reconciliation, injects diagnostics handlers, supplies file rows to command palette assembly, exposes Files panel query bindings, records Activity Events, and stops background work during lifecycle cleanup.
- Test: `IbudoTests/FileSearchRuntimeTests.swift`
  Preferred component coverage for selected-root reconciliation, background scan task lifetimes, stale scan/search discard, watcher-driven stale/rebuild behavior, reset/rebuild actions, and cached snapshot publication.
- Test: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`
  Extend only for runtime integration that belongs with existing Files root/bootstrap behavior.
- Test: `IbudoTests/RuntimeLaunchBootstrapTests+CommandPalette.swift`
  Extend only for command palette inclusion/activation of current-root file rows.
- Create: `IbudoCommands/FileSearch/FileSearchDiagnosticActionHandlers.swift`
  Owns `diagnostics.rebuild_indexes` and `diagnostics.reset_file_search_index` availability, dispatch result mapping, and local-root payload-free action contracts through injected closures.
- Modify: `IbudoCommands/BuiltInActions.swift`
  Registers diagnostics descriptors for `diagnostics.rebuild_indexes` and `diagnostics.reset_file_search_index`.
- Modify only if needed: `IbudoCommands/ActionRegistry.swift`
  Adds an injection point for file-search diagnostics handlers if the existing built-in construction cannot accept them.
- Create: `IbudoCommands/RootSearch/FileSearchRootSearchSource.swift`
  Converts supplied current-root file-search snapshots into `RootSearchRow(kind: .file)` rows without importing storage/runtime.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/FileSearchDiagnosticActionSwiftPMTests.swift`
  Proves descriptor shape, availability, action IDs, no all-roots payload, explicit unavailable results, and activity-recording side-effect intent.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/FileSearchRootSearchSourceSwiftPMTests.swift`
  Proves file row construction, primary preview action payload, safe secondary actions, context, search text, and no command-usage persistence contract.
- Modify: `IbudoAppShell/FileTree/FileTreePanelModels.swift`
  Adds view-facing query/result/indexing models while preserving existing tree model behavior for empty queries.
- Modify: `IbudoAppShell/FileTree/FileTreePanelView.swift`
  Adds the Files panel query control and flat indexed result rendering for non-empty queries.
- Test: `IbudoTests/FileTreePanelViewTests.swift`
  Extend for query field model output, index loading/failed/limited states, flat result rows, activation payloads, and clearing query returning to lazy tree rows.
- Modify: `project.yml`
  Required only if new component test files such as `IbudoTests/FileSearchRuntimeTests.swift` are added.
- Generated: `Ibudo.xcodeproj/project.pbxproj`
  May change after `just generate` if `project.yml` changes.
- Create: `docs/specs/2026-07-09-ibudo-file-preview-05-completion.md`
  Owns final implementation and verification evidence after the work lands.
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`
  Mark `file-preview.05` complete only after final verification passes and the completion document exists.

## Explicit Non-Goals

- Do not add file-content search, symbol search, semantic/codebase indexing, AI retrieval, or LSP/code-intelligence records.
- Do not index every known root, hidden workspace tabs, all recent roots, arbitrary folders, or every preview pane path. Only the selected workspace tab's resolved local Files root is active.
- Do not add remote file search, SFTP/helper-backed search, SSH remote indexing, remote watchers, or remote file preview behavior.
- Do not add Git status badges, ignored-file truth from Git, changed-only filtering, diff search, branch/stash search, staging, or Git operation coordination.
- Do not add file creation, rename, delete, move, copy, paste, drag/drop, trash, destructive confirmations, or "open terminal here".
- Do not add composer chips, terminal path linkification, OSC hyperlinks, Cmd-click path parsing, nvim buffer search, or attachment behavior.
- Do not add editing, saving, formatting, external editor preference UI, diagnostics, symbols, or richer preview rendering.
- Do not persist file contents, preview contents, query text, active search selections, watcher subscriptions, async tasks, terminal output, Git status, or external command output.
- Do not replace `LocalFileTreeService` as the source of live tree listings. Empty Files queries must keep using the existing lazy tree runtime.
- Do not persist file-result usage in `command_usage`; recent-file behavior belongs to a future explicit task.
- Do not implement broad `diagnostics.clear_caches`, all-root file index reset, or `diagnostics.rebuild_search_index` unless a compatibility test proves the older alias is already user-configured.

## Contract Values

Preferred model shape; adapt names to existing repo conventions if necessary while preserving the behavior:

```text
FileSearchRootIdentity
  workspaceID
  workspaceTabID
  rootPath
  sourcePaneContentID
  rootGeneration
  indexGeneration
  contentRevision

FileSearchIndexStatus
  idle
  queued
  indexing(progress)
  ready(summary)
  stale(summary)
  limited(summary)
  failed(reason, summary?)
  unavailable(reason)

FileSearchLimitReason
  recordCount
  depth
  elapsedTime

FileSearchIndexSummary
  indexedCount
  skippedCount
  limitedCount
  maxDepthVisited
  elapsedMilliseconds
  limitReasons

FileSearchRecord
  id
  rootPath
  absolutePath
  relativePath
  basename
  kind
  byteSize
  modificationDate
  isHidden
  isStaticNoise
  normalizedName
  normalizedRelativePath
  generation

FileSearchQuery
  rawText
  includeHidden
  includeStaticNoise
  limit

FileSearchResult
  record
  score
  matchedRanges
```

Index invariants:

- `rootPath` and `absolutePath` are local absolute paths only.
- Records reject NUL, malformed, relative, remote-like, and outside-root paths.
- Every accepted record is lexically contained in the active root and resolved symlink targets must not escape the active root.
- Record IDs are stable within a root and derive from normalized relative path, not scan order.
- Records store path metadata only: basename, relative path, kind, size, modification date, hidden/static-noise flags, and normalized path text.
- Records never store file contents, selected preview text, terminal output, Git status, ignored-file truth, or external command output.
- Hidden dotfile records are indexed with `isHidden = true` unless they are under a skipped static-noise subtree.
- Static-noise subtrees are skipped by default: `.git`, `node_modules`, `vendor`, `dist`, `build`, `target`, `.next`, `.svelte-kit`, `.cache`, and `.DS_Store`.
- Initial scanner budgets are 50,000 records per root, 32 directory levels below the root, and 5 seconds of elapsed scan time per root rebuild. Initial query cap is 200 returned rows. Hitting the record, depth, or elapsed-time budget produces `limited` status with partial records plus bounded counts and limit reasons.

Root and generation invariants:

- The runtime indexes only the selected workspace tab's current local Files root.
- The root comes from the same selected-tab and terminal-like context used by `FileTreeRuntimeStore`.
- No selected local root means the file-search runtime is unavailable.
- Selected tab, resolved root, source pane, root generation, query generation, or content revision changes invalidate late scan/search results.
- Stored stale results may remain visible for quick lookup while a rebuild runs, but every result row must still carry matching root identity.
- Hidden sidebars and inactive Files panels do not start new watcher subscriptions or background scans by themselves.

Search behavior:

- Empty Files query keeps the existing lazy tree view.
- Non-empty Files query switches only the panel body to index-backed flat results for the current root.
- Result activation for files dispatches `file_preview.open` with `path` and `root_path`.
- Directory result activation may select/reveal an already-loaded directory in the existing tree; do not add ancestor-loading or a new reveal command just for `.05`.
- Root Search file rows use `file_preview.open` as the primary action.
- Root Search secondary actions are limited to existing safe actions: copy path and reveal in Finder. Add "reveal in Files" only if it can use an existing non-mutating selected-row path without adding a new command surface.
- Exact local path open remains available through the existing preview action and chooser.

## Dangerous Operations

- The schema migration may clear, drop, or recreate only rebuildable `file_tree_index` and `search_records` rows/tables. It must not alter or delete session, snippets, activity, notifications, command usage, recent locations, Git/GitHub caches, config, keymaps, secrets, runtime logs, or preview state.
- Before migration SQL clears derived rows, the migration must target explicit table names and must be covered by storage tests that seed unrelated tables and prove their row counts remain unchanged.
- `replaceRecords(root:generation:records:)` must be transactional. A failed replacement leaves the previous successful records/status for that root intact.
- `clearRoot(root)` clears only records/status for the validated current local root.
- `clearAllFileSearchRecords()` may exist for tests and future diagnostics, but it must not be wired to a user-facing all-roots action in `.05`.
- `diagnostics.reset_file_search_index` requires a selected local root and storage availability. Remote context, missing root, invalid path, and unavailable storage return explicit unavailable/failed results and leave stored rows unchanged.
- Scanner code is read-only. It must not write, delete, rename, move, copy, chmod, invoke Git, invoke `rg`, or execute external commands.
- Scanner failures for unreadable child directories become skipped diagnostics. Root-unreadable failure marks the root failed without clearing the last successful snapshot.
- Background scan/search tasks must be cancellable or stale-discarded on tab switch, root retarget, pane-source change, app teardown, and content-revision changes.

## Observability

Runtime traces must cover:

- `file.search.root_resolved`
- `file.search.root_unavailable`
- `file.search.index_loaded`
- `file.search.index_queued`
- `file.search.index_started`
- `file.search.index_completed`
- `file.search.index_limited`
- `file.search.index_failed`
- `file.search.index_stale_marked`
- `file.search.result_stale_discarded`
- `file.search.query_started`
- `file.search.query_completed`
- `file.search.reset_started`
- `file.search.reset_completed`
- `file.search.reset_failed`

Trace attributes may include workspace ID, workspace tab ID, source pane ID, root generation, index generation, content revision, status, result count, skipped count, limited count, limit reasons, max depth visited, query length, duration, and diagnostic code.

Trace attributes must not include file contents, raw query text, terminal output, raw provider payloads, credentials, unbounded paths, symlink-expanded secret paths, or directory listings. Paths should use a hash or home-relative/redacted display string.

Activity Events:

- Record user-invoked rebuild/reset start, success, and failure.
- Record background index rebuild failure when the selected Files or Root Search surface is affected.
- Do not record every successful watcher-driven refresh or every query.
- Use category `.fileTree` with metadata distinguishing `file_search` or `file_index` scope.
- Keep stale successful results visible when background rebuild fails.

## Task 1: Core File Search Contracts And Policy

**Goal:** Add pure file-search contracts and validation/ranking policy that can be tested without filesystem, storage, runtime, or UI dependencies.

**Files / Ownership:**

- Create: `IbudoCore/FileSearch/FileSearchContracts.swift`
- Create: `IbudoCore/FileSearch/FileSearchPolicy.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/FileSearchContractSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/FileSearchPolicySwiftPMTests.swift`

**Contract Delta:**

- Add file-search root identity, index generation, content revision, status, record, query, result, summary, and explicit unavailable/failure reason types.
- Reuse `WorkspaceID`, `WorkspaceTabID`, `PaneContentID`, `FileTreeEntryKind`, `FileTreeContextGeneration`, and `FileTreePolicy` for fields and decisions those existing types already own.
- Validate records as local-only, root-contained, metadata-only values.
- Normalize names and relative paths for path lookup without reading file contents.
- Add ranking inputs for exact basename, relative-path prefix, word-prefix, and fuzzy path matching.
- Add stale-result checks that reject mismatched root path, source pane, workspace tab, root generation, query generation, or content revision.
- Explicit non-goal: no migration, GRDB, filesystem scanning, runtime store, watcher handling, UI, Root Search rows, diagnostics actions, Git, remote support, or file mutation behavior.

**Required Evidence:**

- Before implementation, `swift test --filter FileSearchContractSwiftPMTests` is expected to fail because the contracts do not exist.
- After implementation, `swift test --filter FileSearchContractSwiftPMTests` passes.
- After implementation, `swift test --filter FileSearchPolicySwiftPMTests` passes.
- Tests prove remote paths, relative paths, NUL bytes, malformed file URLs, and outside-root records are rejected.
- Tests prove hidden and static-noise flags follow existing `FileTreePolicy` names.
- Tests prove query limit defaults to 200 and clamps invalid limits to a safe bounded value.
- Tests prove scanner budgets default to 50,000 records, 32 directory levels below root, and 5 seconds elapsed scan time.

**Implementation Guidance:**

- Keep contracts `Sendable`, `Equatable`, `Hashable`, and `Codable` where they cross storage, runtime, or diagnostics boundaries.
- Keep core policy lexical and pure. Resolved symlink containment belongs in the scanner service.
- Use exact record/status names only if they fit existing style; behavior and evidence are the contract.

**Allowed Freedom:**

- Split policy helpers across multiple files under `IbudoCore/FileSearch` if ownership remains pure.
- Use `RootSearchMatchRange` only in command-layer row construction; core search result ranges can use a separate pure type if that avoids an `IbudoCore` layering issue.

**Do Not Change:**

- Existing `FileTreePolicy`, `FileTreeEntry`, `FileTreePanelState`, or tree listing behavior except by reuse.
- File-preview read limits or preview state contracts.
- Session restore payloads.

**Replan If:**

- File-search contracts require dependencies outside `IbudoCore`.
- Ranking or stale identity cannot be expressed without importing command/runtime types.

## Task 2: Queryable Derived Storage And Store

**Goal:** Make `file_tree_index` and `search_records` queryable rebuildable derived storage, with a typed GRDB store that owns all SQL and reset/rebuild bookkeeping.

**Files / Ownership:**

- Create: `IbudoStorage/FileSearch/FileSearchIndexMigration.swift`
- Modify: `IbudoStorage/DatabaseMigration.swift`
- Create: `IbudoStorage/FileSearch/FileSearchIndexStore.swift`
- Test: `SwiftPMTests/IbudoStorageSwiftPMTests/FileSearchIndexMigrationSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoStorageSwiftPMTests/FileSearchIndexStoreSwiftPMTests.swift`
- Test/Modify: `SwiftPMTests/IbudoStorageSwiftPMTests/DatabaseSummaryStoreSwiftPMTests.swift`

**Contract Delta:**

- Add a version 5 migration after `workspaceSessionSchema`; do not edit the statements of already-shipped migration versions.
- Convert the existing derived domains into queryable records with root identity, status/generation/content revision, normalized search text, metadata columns, and indexes needed for current-root lookup.
- Because existing rows are rebuildable derived data, the migration may clear or recreate only `file_tree_index` and `search_records`.
- Add a typed store with this preferred shape; adapt method names to repo conventions if needed:

```text
FileSearchIndexStore
  upsertRootStatus(root, status, generation, contentRevision)
  replaceRecords(root, generation, records)
  search(root, query, limit) -> FileSearchStoredResult
  recordsForRoot(root, limit) -> FileSearchStoredSnapshot
  markStale(root, reason)
  clearRoot(root)
  clearAllFileSearchRecords()
  summary(root?) -> FileSearchIndexSummary
```

- Store methods return typed Swift models and own every SQL query.
- Runtime and UI code must not build ad hoc SQL.
- Preserve `DatabaseSummaryStore.defaultKnownTables` row-count reporting for `file_tree_index` and `search_records`.
- Explicit non-goal: no user-authored data migration, no broad cache clear, no command-usage writes, no session restore changes, no search UI.

**Required Evidence:**

- Before implementation, `swift test --filter FileSearchIndexMigrationSwiftPMTests` is expected to fail because version 5 does not exist.
- After implementation, `swift test --filter FileSearchIndexMigrationSwiftPMTests` passes.
- After implementation, `swift test --filter FileSearchIndexStoreSwiftPMTests` passes.
- Migration tests seed `session_windows`, `session_workspaces`, `session_workspace_tabs`, `snippets`, `activity_events`, `command_usage`, `recent_locations`, `git_repo_cache`, and `github_cache`, then prove only derived file-search rows are cleared/replaced.
- Store tests prove `replaceRecords` is transactional by simulating a failing write and checking previous root rows/status remain intact.
- Store tests prove `clearRoot` removes only that root and `clearAllFileSearchRecords` removes only file-search derived rows.
- Store tests prove search results are deterministic, capped, scoped to the current root, and do not return hidden/static-noise rows unless the query flags allow them.

**Implementation Guidance:**

- Prefer GRDB transactions through existing `AppDatabase.queue`.
- Keep migration SQL explicit and small. If dropping/recreating tables is simpler than many `ALTER TABLE` statements, that is acceptable only for `file_tree_index` and `search_records`.
- Add indexes for root path, normalized basename/path, generation, status, and updated time as needed by the store tests.

**Allowed Freedom:**

- Use a normalized root key/hash in addition to root path if it simplifies indexes and redaction.
- Store compact JSON payloads for non-query fields, but query-critical columns must be real columns.

**Do Not Change:**

- `DatabaseSummaryStore.defaultKnownTables` table names.
- User-authored or resettable session table semantics.
- `CommandUsageStore` behavior.

**Replan If:**

- Existing migrated databases cannot safely convert the placeholder tables without changing non-derived tables.
- Queryable storage requires a broad storage architecture change outside `file_tree_index` and `search_records`.

## Task 3: Local File Metadata Scanner And Diagnostics

**Goal:** Add a local-only scanner service that builds file-search records from path metadata off the main actor, with bounded output and redacted diagnostics.

**Files / Ownership:**

- Create: `IbudoServices/FileSearch/LocalFileSearchIndexService.swift`
- Create: `IbudoServices/FileSearch/FileSearchDiagnostics.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/LocalFileSearchIndexServiceSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/FileSearchDiagnosticsSwiftPMTests.swift`

**Contract Delta:**

- Scan only local path metadata under the validated root.
- Run recursive scans in a detached utility/background task or service queue, never on the main actor.
- Use native filesystem APIs behind a narrow protocol seam for tests; do not add a required external `rg` dependency.
- Enforce lexical and resolved symlink containment for every returned path.
- Skip static-noise subtrees by default.
- Index hidden dotfile records with `isHidden = true` unless under skipped static-noise.
- Enforce policy-owned scanner budgets: 50,000 records per root, 32 directory levels below the root, and 5 seconds elapsed scan time per root rebuild.
- Report `limited` with partial records, bounded counts, and `recordCount`, `depth`, or `elapsedTime` limit reasons when any scanner budget is hit.
- Stop descending into children beyond the depth budget and stop accepting additional records after the elapsed-time budget is reached.
- Treat unreadable child directories as skipped diagnostics, not a root-wide failure.
- Treat missing, invalid, remote, not-directory, or unreadable root as explicit unavailable/failed scan results.
- Explicit non-goal: no file content reads, no symbol extraction, no Git ignored checks, no external commands, no writes, no watchers, no storage writes in the service.

**Required Evidence:**

- Before implementation, `swift test --filter LocalFileSearchIndexServiceSwiftPMTests` is expected to fail because the service does not exist.
- After implementation, `swift test --filter LocalFileSearchIndexServiceSwiftPMTests` passes.
- After implementation, `swift test --filter FileSearchDiagnosticsSwiftPMTests` passes.
- Tests prove the scanner reports `executedOnMainThread == false` or equivalent evidence for scanner work.
- Tests prove the record-count budget returns partial records, `limited` status, bounded counts, and a `recordCount` limit reason without marking the root failed.
- Tests prove the depth budget with an injectable fake enumerator over a deeper-than-budget directory chain: descendants beyond depth 32 are not visited, returned records remain bounded, status is `limited`, and diagnostics include a `depth` limit reason plus max-depth/count fields.
- Tests prove the elapsed-time budget with an injectable monotonic clock or fake enumerator that advances time without sleeping: records accepted before the 5-second budget are retained, later traversal stops, status is `limited`, and diagnostics include an `elapsedTime` limit reason plus duration/count fields.
- Tests prove a symlink pointing outside root does not add records.
- Tests prove `.git`, `node_modules`, `vendor`, `dist`, `build`, `target`, `.next`, `.svelte-kit`, `.cache`, and `.DS_Store` subtrees are skipped.
- Tests prove hidden dotfiles outside skipped subtrees are indexed and controlled by query/filter flags later.
- Tests use disposable temporary directories and clean them up.

**Implementation Guidance:**

- Reuse `FileTreePolicy` for path validation, relative path, hidden/static-noise names, and any kind mapping already represented by existing file-tree contracts.
- Prefer an injectable directory enumerator or file manager adapter over hard-to-control global filesystem behavior.
- Prefer an injectable monotonic clock for elapsed-budget tests; do not rely on real sleeps or slow fixtures.
- Keep diagnostics as counts and redacted display paths; no raw directory listings.

**Allowed Freedom:**

- Implement partial path refresh as root-subtree rescan or full-root rebuild initially if tests prove it is bounded, coalesced, and non-blocking. Do not claim precise incremental indexing unless implemented.
- Use `FileTreeEntryKind.unknown` for uncommon filesystem types if current tree code has no richer mapping.

**Do Not Change:**

- `LocalFileTreeService` lazy listing behavior.
- File-watch service primitives.
- File-preview loading behavior.

**Replan If:**

- Native recursive enumeration cannot enforce symlink containment without broad filesystem redesign.
- Record, depth, or elapsed-time budgets cannot be enforced before traversal or memory use grows unbounded.

## Task 4: Runtime Root Reconciliation, Index Lifecycle, And Watcher Intake

**Goal:** Wire selected-root file-search runtime state so indexes load, rebuild, mark stale, and discard late results according to the current Files root identity.

**Files / Ownership:**

- Create: `Ibudo/FileSearch/FileSearchRuntimeModel.swift`
- Create: `Ibudo/FileSearch/FileSearchRuntimeStore.swift`
- Modify: `Ibudo/FileWatch/FileWatchRefreshCoordinator.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/FileSearchRuntimeTests.swift`
- Test/Modify: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`
- Modify: `project.yml` if `IbudoTests/FileSearchRuntimeTests.swift` is added.
- Generated: `Ibudo.xcodeproj/project.pbxproj` if `project.yml` changes.

**Contract Delta:**

- Reconcile from the selected workspace tab's current local Files root after `FileTreeRuntimeStore` reconciliation.
- If the selected root has a usable stored summary/snapshot, publish it immediately and mark stale/ready based on stored status.
- If no usable index exists, enqueue a background scan.
- If a stored stale index exists, keep it usable for quick lookup while a rebuild runs.
- On selected tab, root path, source pane, root generation, or app teardown changes, discard or cancel in-flight scan/query work.
- Consume completed active tree watcher events through `FileWatchRefreshCoordinator` callback or equivalent hook.
- Watcher changed/created/removed events mark the matching active root stale, increment content revision, and enqueue coalesced index work: partial path/subtree refresh when Task 3 exposes that scan contract, otherwise a bounded full-root rebuild.
- Watcher broad `rescan` or unknown events enqueue a root rebuild.
- If the Files root watcher is inactive because the Files panel is hidden, do not start a second watcher. Reconciliation may mark the last index stale and rebuild when the selected root becomes active again.
- Provide a cached current-root snapshot for Root Search. Opening the command palette must not run a recursive scan or slow SQLite query on every keystroke.
- Explicit non-goal: no hidden-tab indexing, no all-roots background service, no new watcher implementation, no UI query field, no diagnostics action descriptors in this task.

**Required Evidence:**

- Before implementation, `just focused-test IbudoComponentTests IbudoComponentTests/FileSearchRuntimeTests` is expected to fail because the test file/runtime does not exist.
- After implementation and `project.yml` update, `just generate` succeeds.
- After implementation, `just focused-test IbudoComponentTests IbudoComponentTests/FileSearchRuntimeTests` passes.
- After implementation, `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests` passes for added selected-root integration coverage.
- Tests prove selected local root enqueues scan, remote/no-root marks unavailable, root retarget discards stale scan/search results, and removed tabs clean up runtime models.
- Tests prove watcher events for the active matching tree root mark stale and enqueue rebuild/refresh work, while watcher events for old root/source/tab are stale-discarded.
- Tests prove stale successful results remain visible if a background rebuild fails.

**Implementation Guidance:**

- Keep the runtime model `@MainActor` if it owns view-facing state.
- Keep scanner/store calls async and off the main actor where they may block.
- Prefer a small callback from `FileWatchRefreshCoordinator` for tree events over exposing watcher subscriptions or duplicating routing.
- Use existing `RuntimeTraceRecorder` and `ActivityEventStore` injection style in `RuntimeLaunchBootstrap`.

**Allowed Freedom:**

- Coalesce index rebuilds with a dedicated file-search coalescer or reuse a narrow scheduler if it does not couple index refresh to tree refresh keys.
- Persist status before or after record replacement as long as tests prove stale/failed states are coherent after crashes/failures.

**Do Not Change:**

- Existing tree refresh behavior from `.04`.
- Preview watcher behavior.
- `file_tree.refresh` and `file_preview.refresh` action semantics.
- Session persistence payloads.

**Replan If:**

- Watcher event intake requires changing `LocalFileWatchService` or adding a second watcher.
- Selected root identity cannot be derived without changing file-tree root ownership.

## Task 5: Diagnostics Reset And Rebuild Actions

**Goal:** Add scoped diagnostics actions that rebuild or reset the selected current local file/search index without touching unrelated app data.

**Files / Ownership:**

- Create: `IbudoCommands/FileSearch/FileSearchDiagnosticActionHandlers.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Modify only if needed: `IbudoCommands/ActionRegistry.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/FileSearchDiagnosticActionSwiftPMTests.swift`
- Test/Modify: `IbudoTests/FileSearchRuntimeTests.swift`

**Contract Delta:**

- Register `diagnostics.rebuild_indexes`.
- Register `diagnostics.reset_file_search_index`.
- Both actions require the selected workspace tab's current local root.
- Both actions return explicit unavailable results for remote context, missing root, invalid path, or unavailable storage.
- `diagnostics.rebuild_indexes` starts background rebuild work and records user-invoked Activity Events for start/success/failure.
- `diagnostics.reset_file_search_index` clears only `file_tree_index` and `search_records` rows for the current local root, then leaves direct file tree listing and direct preview open usable.
- Do not implement broad `diagnostics.clear_caches`.
- Treat `diagnostics.rebuild_search_index` as an older ADR name only if a compatibility test discovers existing keymap/config references that require an alias.
- Explicit non-goal: no all-roots reset, no confirmation flow unless an all-roots variant is introduced later, no Git/GitHub cache clearing, no session reset.

**Required Evidence:**

- Before implementation, `swift test --filter FileSearchDiagnosticActionSwiftPMTests` is expected to fail because descriptors/handlers do not exist.
- After implementation, `swift test --filter FileSearchDiagnosticActionSwiftPMTests` passes.
- After implementation, `just focused-test IbudoComponentTests IbudoComponentTests/FileSearchRuntimeTests` passes for reset/rebuild dispatch coverage.
- Tests prove action descriptors have IDs `diagnostics.rebuild_indexes` and `diagnostics.reset_file_search_index`, category `.diagnostics`, context `.workspace` or `.workspaceTab` as selected by existing diagnostics conventions, and no required payload fields.
- Tests prove reset preserves seeded unrelated storage tables and only clears current-root file-search rows.
- Tests prove direct tree listing and preview open still dispatch after reset.
- Tests prove Activity Events are recorded for user-invoked reset/rebuild outcomes and not for every background watcher refresh.

**Implementation Guidance:**

- Keep `IbudoCommands` storage-free by using injected closures for availability and dispatch.
- Use existing `ActionDispatchResult` unavailable/failed patterns; file-search reset/rebuild failures stay in the file-tree diagnostic domain for this task.
- Keep handler availability aligned with `FileTreeActionHandlers.activeLocalRootAvailability` unless runtime needs stricter storage checks.

**Allowed Freedom:**

- Use a dedicated diagnostics handler bundle or extend an existing diagnostics bundle if that matches repo style better.
- Require the Files panel to be active only if runtime cannot safely resolve the selected local root otherwise; prefer selected-tab current local root consistency with the spec.

**Do Not Change:**

- `diagnostics.reset_session_restore` behavior.
- `CommandUsageStore` scoring.
- Local control allowlists unless a verified local-control test requires the new diagnostics action.

**Replan If:**

- Scoped reset cannot be implemented without broad cache-clearing semantics.
- Diagnostics action availability conflicts with the selected-root ownership model.

## Task 6: Files Panel Indexed Query UI

**Goal:** Add Files panel search/filter behavior that switches non-empty queries to indexed current-root results while preserving existing lazy tree behavior for empty queries.

**Files / Ownership:**

- Modify: `IbudoAppShell/FileTree/FileTreePanelModels.swift`
- Modify: `IbudoAppShell/FileTree/FileTreePanelView.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test/Modify: `IbudoTests/FileTreePanelViewTests.swift`
- Test/Modify: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`

**Contract Delta:**

- Add view-facing search query state for the Files panel without persisting it.
- Empty query keeps the current lazy tree model, toolbar filters, keyboard behavior, and tree actions.
- Non-empty query switches the panel body to flat file-search results for the current root.
- Show indexing/loading, stale, failed, limited, empty-results, and unavailable states using model data from file-search runtime.
- Result rows show basename, root-relative path, kind icon, and limited metadata.
- File result activation dispatches `file_preview.open` with `path` and `root_path`.
- Directory result activation may select/reveal the directory only if it is already loaded in the tree; do not recursively load ancestors for reveal in `.05`.
- Query results honor hidden/static-noise flags from the existing Files filters.
- Clearing query returns to the same lazy tree state and does not trigger a new tree load unless existing tree code would do so.
- Explicit non-goal: no new search pane, no content snippets, no matched file-content preview, no persisted query state, no all-root search UI, no Git filters.

**Required Evidence:**

- Before implementation, `just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests` is expected to fail for the new query/result cases.
- After implementation, `just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests` passes.
- After implementation, `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests` passes for Files panel query/runtime binding coverage.
- Tests prove empty query renders existing tree rows.
- Tests prove non-empty query renders indexed results and `file_preview.open` payloads.
- Tests prove hidden/static-noise filter toggles affect indexed results consistently with tree filters.
- Tests prove limited and failed index states are visible without blanking existing tree state.

**Implementation Guidance:**

- Keep UI dense and consistent with the existing right-sidebar Files panel.
- Avoid visible explanatory feature text; use standard search field affordance and concise state labels.
- Keep buttons/icon controls aligned with current `FileTreePanelToolbar` style.
- Prefer stable row heights and fixed control sizing so switching between tree/results does not cause layout jumps.

**Allowed Freedom:**

- Store query text in existing `FileTreePanelViewState` or a new sibling view state if that keeps runtime and view ownership clean.
- Render result rows with a shared row view only if it does not make tree row behavior harder to reason about.

**Do Not Change:**

- Existing tree expansion, selection, context menu, keyboard basics, and filter semantics for empty queries.
- Sidebar persistence payloads.
- Preview pane creation/focus semantics.

**Replan If:**

- Files query state cannot be kept runtime-only without changing session restore payloads.
- Non-empty query behavior requires replacing `FileTreeRuntimeModel` rather than composing with it.

## Task 7: Root Search File Rows

**Goal:** Add current-root file lookup rows to the command palette from cached file-search snapshots, without slow scans or storage queries per keystroke.

**Files / Ownership:**

- Create: `IbudoCommands/RootSearch/FileSearchRootSearchSource.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/FileSearchRootSearchSourceSwiftPMTests.swift`
- Test/Modify: `SwiftPMTests/IbudoCommandsSwiftPMTests/RootSearchEngineSwiftPMTests.swift`
- Test/Modify: `IbudoTests/RuntimeLaunchBootstrapTests+CommandPalette.swift`

**Contract Delta:**

- Convert supplied current-root file-search snapshots into `RootSearchRow(kind: .file)`.
- File rows use `file_preview.open` as the primary action with `path` and `root_path`.
- Secondary actions are limited to existing safe actions: copy path and reveal in Finder. Add reveal/select in Files only if an existing non-mutating route is available.
- File row searchable text includes basename and root-relative path only.
- Root Search consumes cached/snapshot rows supplied by runtime.
- Opening/searching the command palette must not run recursive filesystem scans or slow SQLite queries on every keystroke.
- Empty query behavior may include file rows only if existing section limits keep action/snippet/current-surface behavior usable; otherwise include file rows for non-empty queries first.
- Do not persist file-row usage in `command_usage`.
- Explicit non-goal: no content search, no merged search across Git/snippets/files beyond adding rows to existing Root Search, no recent-file ranking, no full workspace index.

**Required Evidence:**

- Before implementation, `swift test --filter FileSearchRootSearchSourceSwiftPMTests` is expected to fail because the source does not exist.
- After implementation, `swift test --filter FileSearchRootSearchSourceSwiftPMTests` passes.
- After implementation, `swift test --filter RootSearchEngineSwiftPMTests` passes with any added file-row ranking cases.
- After implementation, `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testCommandPaletteIncludesCurrentRootFileRows` or the final equivalent selector passes.
- Tests prove rows are scoped to the selected current local root snapshot and disappear for remote/no-root snapshots.
- Tests prove selecting a file row dispatches `file_preview.open`.
- Tests prove command usage scores are not written for file rows unless the row action ID is an existing command action.

**Implementation Guidance:**

- Keep `FileSearchRootSearchSource` in `IbudoCommands` and feed it plain `IbudoCore` snapshot models.
- Let `RootSearchEngine` perform normal fuzzy matching; file-search ranking can pre-score rows only if it does not bypass context/usage rules.
- Trace palette row counts through the existing `palette.search` span.

**Allowed Freedom:**

- Build rows from a capped runtime snapshot or from already-scored current query results if the same no-blocking contract holds.
- Use a separate "Files" category/section label if the existing engine grouping supports it without special casing.

**Do Not Change:**

- Existing action, tmux, and snippet row behavior.
- Required-payload filtering in `ActionRootSearchSource`.
- Command palette dispatch/confirmation flow.

**Replan If:**

- Current command palette architecture cannot accept runtime-supplied rows without a broader controller redesign.
- File rows require synchronous storage access inside `searchRows`.

## Task 8: Completion Evidence And Tracker Closeout

**Goal:** Record completion evidence and update the canonical tracker only after implementation and verification pass.

**Files / Ownership:**

- Create: `docs/specs/2026-07-09-ibudo-file-preview-05-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

**Contract Delta:**

- Completion doc records implemented scope, final file/module list, verification commands, and evidence for every `file-preview.05` completion criterion.
- Tracker row changes `file-preview.05` from `Not started` to `Complete` only after final verification passes.
- Tracker evidence links include design, plan, and completion docs.
- Explicit non-goal: do not mark `file-preview.06`, Git search, content search, remote search, or broader hardening tasks complete.

**Required Evidence:**

- `git diff --no-index --check /dev/null docs/specs/2026-07-09-ibudo-file-preview-05-completion.md` passes if the completion doc is new and untracked.
- `git diff --check` passes.
- `rg -n "\\| `file-preview\\.05` \\|" docs/specs/2026-06-02-ibudo-task-completion.md` shows `Complete` and references the design, plan, and completion doc.
- Completion evidence includes record-count, depth-budget, and elapsed-time limited scanner states.
- Final verification commands in this plan pass before the tracker row is updated.

**Implementation Guidance:**

- Keep completion evidence factual and concise.
- Include runtime trace or Activity Event evidence for reset/rebuild/failure behavior if final verification exercises it.
- Mention explicitly deferred exclusions so future tasks do not infer they were implemented.

**Allowed Freedom:**

- If final test selectors differ from this plan, record the actual selectors and outputs in the completion doc.

**Do Not Change:**

- Unrelated task tracker rows.
- Scope or status for future file-preview, Git, remote, or hardening tasks.

**Replan If:**

- Any completion criterion cannot be verified with the implemented behavior.
- Final verification exposes scope gaps requiring code changes.

## Final Verification

Run the smallest focused checks while iterating, then complete with:

```sh
swift test --filter FileSearch
swift test --filter FileSearchIndexStore
swift test --filter FileSearchIndexMigrationSwiftPMTests
swift test --filter LocalFileSearchIndexServiceSwiftPMTests
swift test --filter FileSearchDiagnosticActionSwiftPMTests
swift test --filter FileSearchRootSearchSourceSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/FileSearchRuntimeTests
just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests+CommandPalette
just build-debug-app
git diff --check
```

If a focused Xcode selector name differs after implementation, use the final target-qualified selector that covers the same contract and record it in the completion doc.

Source scans for excluded scope must avoid docs/spec false positives:

```sh
rg -n "rg|content search|symbol search|git status|SFTP|ssh remote|rename|delete|move|trash|open terminal here|command_usage" \
  Ibudo IbudoCore IbudoServices IbudoStorage IbudoCommands IbudoAppShell SwiftPMTests IbudoTests project.yml Package.swift
```

Expected scan result: no new production implementation of content search, symbol indexing, Git-aware file results, remote file search, file mutations, terminal path linkification, or command-usage persistence for file rows. Test names/comments may mention exclusions only when asserting absence.

Completion-critical manual/runtime evidence, if automated coverage cannot prove it fully:

- Open a local Files root, wait for index ready/limited, type a Files query, and confirm flat indexed file rows activate `file_preview.open`.
- Open the command palette with a current local root and confirm file rows come from the cached current-root snapshot.
- Invoke `diagnostics.reset_file_search_index` and confirm direct tree listing and direct preview open still work.
- Trigger a matching file-watch event and confirm traces include stale mark plus rebuild/refresh enqueue without adding a second watcher subscription.

## Replan Triggers

- Queryable storage cannot be added without changing non-derived user/session tables.
- Current selected root cannot be derived from `FileTreeRuntimeStore`/action context without changing `.03` root ownership.
- Watcher event intake requires duplicating watcher subscriptions instead of consuming `.04` coordinator events.
- File rows require synchronous recursive scans or slow SQLite queries in command palette `searchRows`.
- Files query state requires persistence to meet basic behavior.
- Diagnostics reset/rebuild cannot be scoped to the selected current local root.
- Any implementation step requires content search, Git-aware records, remote filesystem support, file mutation workflows, or a new search pane.
