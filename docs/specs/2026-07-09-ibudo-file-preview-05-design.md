# Ibudo File Preview 05 Design

Date: 2026-07-09
Task: `file-preview.05: Local Search And File Index`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The catalog, completion tracker, completed file-preview work, storage docs,
current runtime/storage/source seams, and local reference pass answer the
remaining product questions. `file-preview.05` should add rebuildable local file
index/search records for the selected workspace tab's current local file root.
It should not add content search, background indexing for every known root,
remote file search, Git-aware results, file mutations, editor behavior, or a new
search pane.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `file-preview.05`.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed
  `storage-restore.01`, `command-system.03`, `file-preview.03`, and
  `file-preview.04`.
- `docs/specs/2026-06-02-ibudo-storage-and-restore-contract-design.md`.
- `docs/architecture-decisions/09-file-tree-and-file-preview-architecture.md`,
  `20-data-model-and-storage-architecture.md`,
  `22-error-handling-and-recovery-model.md`, and `23-testing-strategy.md`.
- `docs/specs/2026-07-08-ibudo-file-preview-03-design.md` and completion
  evidence.
- `docs/specs/2026-07-08-ibudo-file-preview-04-design.md` and completion
  evidence.
- Current code around `FileTreeRuntimeModel`, `FileWatchRefreshCoordinator`,
  `LocalFileTreeService`, `InitialSchemaMigration`, `DatabaseSummaryStore`,
  `CommandUsageStore`, `RootSearchEngine`, and command-palette source assembly.
- Local references under
  `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`.

## Decision

Add a local file search/index subsystem routed through the completed Files root
and storage boundaries:

```text
selected workspace tab
  -> last terminal-like local cwd / Files root
  -> FileSearchRuntimeStore reconciles root identity
  -> background local file index service scans bounded path metadata
  -> IbudoStorage stores rebuildable index/search records
  -> Files panel query and Root Search file rows read a cached snapshot
  -> file result primary action dispatches file_preview.open
```

The index is derived data. The filesystem remains the source of truth. Clearing
or corrupting the index must never break direct file tree listing, direct preview
open, watcher refresh, session restore, snippets, activity events, command
usage, or user-authored config.

`.05` indexes local path metadata only: basename, relative path, kind, size,
modification date, hidden/static-noise flags, and search-normalized path text.
It does not read file contents, build symbols, compute Git status, index ignored
Git truth, or persist preview contents.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Root-scoped derived index for the selected local Files root | Selected | Satisfies the catalog, keeps storage records rebuildable, supports Files filtering and quick lookup, and reuses `.03/.04` root identity and stale-result rules. |
| Live recursive search on every query with no durable records | Rejected | Avoids migrations, but fails the catalog's search/index record and rebuild/reset criteria and risks UI stalls on large roots. |
| Full workspace/codebase index across all known roots | Rejected for `.05` | Broader than the selected-tab file-preview track; it crosses into hardening, merged search, Git, and future workspace management behavior. |
| Content search through `rg` or native full-text indexing | Rejected for `.05` | The task asks for file lookup/filter/index records, not file-content search. |

## Scope

Included:

- Add local-only file search/index contracts for root identity, scan generation,
  content revision, index status, search query, result identity, and diagnostics.
- Add a typed storage store for the existing `file_tree_index` and
  `search_records` domains.
- Add a migration if queryable columns or indexes are required. Do not silently
  rewrite already-shipped migration definitions.
- Add a background local file index service that recursively scans local path
  metadata off the main actor.
- Keep large roots bounded with row, depth, and elapsed-time limits, with
  explicit partial/limited state.
- Reconcile indexing from the selected workspace tab's current local Files root.
- Use completed watcher events to mark an active root stale and enqueue
  coalesced index refresh or rebuild work.
- Add Files panel query/filter behavior backed by the root index.
- Add Root Search file rows for quick file lookup in the current selected local
  root.
- Dispatch selected file results through `file_preview.open`; do not add a new
  open path.
- Add diagnostics reset/rebuild actions for file/search index records.
- Emit runtime traces and `.fileTree` Activity Events for failed rebuilds and
  user-invoked diagnostics actions.

Excluded:

- File-content search, symbol search, semantic/codebase indexing, AI retrieval,
  or merged search beyond file-path records.
- Background indexing for hidden workspace tabs, all recent roots, every open
  preview path, or arbitrary folders outside the selected tab's resolved local
  root.
- Remote file search, SFTP/helper-backed search, SSH remote indexing, or remote
  watcher integration.
- Git status badges, changed-only filtering, ignored-file truth from Git, diff
  search, branch/stash search, or Git operation coordination.
- File creation, rename, delete, move, copy, paste, drag/drop, trash, or open
  terminal here.
- Composer chips, terminal path linkification, OSC hyperlinks, Cmd-click path
  parsing, or nvim buffer search.
- Editing, saving, formatting, LSP, diagnostics, symbols, or code intelligence.
- Persisting search UI state, active queries, result selections, watcher
  subscriptions, async tasks, or file contents.

## Route Through Completed Work

Use completed foundations directly:

- Resolve the current local root from the same selected workspace tab and
  terminal-like context that `file-preview.03` uses for the Files panel.
- Reuse `FileTreePolicy` and `LocalFileLocation` for local path validation and
  lexical containment.
- Reuse `FileTreeRootContext.contextGeneration` style and request identity rules
  for stale index/search result discard.
- Keep file tree listing in `LocalFileTreeService`; the index does not replace
  the direct tree loader.
- Keep watcher ownership in `FileWatchRefreshCoordinator`; index refresh is an
  additional consumer of active-root file-watch events, not a second watcher
  system.
- Keep preview creation/focus in `file_preview.open` and `file_tree.open_preview`.
- Keep command palette blending in `RootSearchEngine`; `.05` adds a file source,
  not a second palette.
- Keep SQLite access in `IbudoStorage`; views and `IbudoAppShell` do not write
  storage directly.
- Keep verbose trace data outside SQLite. Activity Events are deliberate,
  user/debug-visible events only.

## Model

Add narrow contracts under the file tree/preview ownership area:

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

Rules:

- `rootPath` and `absolutePath` are local absolute paths only.
- Every record must be lexically contained in its root and must reject NUL,
  malformed, relative, and remote-like paths.
- A record ID is stable within a root and derives from normalized relative path.
- Search results carry root identity and query generation.
- Late scan/search results are discarded when root path, source pane, workspace
  tab, root generation, query generation, or content revision no longer matches.
- Records store only metadata needed for path lookup/filtering. They never store
  file contents, selected preview text, terminal output, Git status, or external
  command output.

## Storage

`storage-restore.01` created placeholder `file_tree_index` and `search_records`
tables. `.05` should add typed store APIs and, if needed, a next migration that
turns those derived tables into queryable records. Because these rows are
rebuildable derived data, migration may clear existing `file_tree_index` and
`search_records` rows rather than preserving opaque payload fixtures.

Preferred ownership:

| Target | Responsibility |
| --- | --- |
| `IbudoCore` | Pure file search/index contracts, status values, validation policy, result ranking inputs. |
| `IbudoStorage` | GRDB store for root metadata, search records, clear/reset, rebuild bookkeeping, and row-count summary. |
| `IbudoServices` | Local filesystem index scanner and query preparation off the main actor. |
| `IbudoCommands` | Root Search file source shape and diagnostics action descriptors/handlers without importing storage. |
| `Ibudo` | Runtime assembly, root reconciliation, cached snapshot ownership, watcher coordination, and action handlers. |
| `IbudoAppShell` | Files panel search field/result rendering and command palette row rendering only. |

Store API shape:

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

The store should expose typed Swift models and own all SQL. Runtime code should
not build ad hoc SQL. `DatabaseSummaryStore.defaultKnownTables` should continue
to report `file_tree_index` and `search_records`.

## Index Lifecycle

Root reconciliation:

- The runtime indexes only the selected workspace tab's current local root.
- The root comes from the same resolved local cwd that drives the Files panel.
- If no local root exists, mark the file search runtime unavailable.
- If the selected tab or resolved root changes, increment root generation and
  discard in-flight scan/search results for the old root.
- Do not start background scans for hidden workspace tabs or historical roots.

Startup and demand behavior:

- When a selected local root becomes available, load any existing stored summary
  and recent snapshot for that root.
- If no usable index exists, enqueue a background scan.
- If an index exists for the same root but is marked stale, use it for quick
  lookup with stale status while a rebuild runs.
- Opening the command palette may request file rows from the selected root's
  cached snapshot. It must not block on a recursive scan or synchronous SQLite
  full-table search.

Scan behavior:

- Perform recursive filesystem scans in a detached utility/background task or
  service queue, never on the main actor.
- Use native filesystem APIs behind a narrow protocol. Do not add a required
  external `rg` dependency in `.05`.
- Validate containment for every returned path and prevent symlink escape from
  adding out-of-root records.
- Skip static-noise subtrees by default:
  `.git`, `node_modules`, `vendor`, `dist`, `build`, `target`, `.next`,
  `.svelte-kit`, `.cache`, and `.DS_Store`.
- Index hidden dotfile records with `isHidden = true` unless they are under a
  skipped static-noise subtree. Result visibility follows query/filter flags.
- Cap the initial implementation at 50,000 records per root and 200 returned
  rows per query. Hitting a cap produces `limited` status with counts.
- Treat unreadable directories as skipped diagnostics, not a root-wide failure,
  unless the root itself is unreadable.

Watcher behavior:

- Active-root watcher events from `.04` increment content revision and mark the
  matching root stale.
- Changed/created/removed path events enqueue a coalesced partial refresh for
  the affected path or nearest loaded/indexed parent where practical.
- Broad `rescan` or unknown events enqueue a root rebuild.
- If the Files root watcher is inactive because the Files panel is hidden, the
  last index may remain stale-but-usable. Reconciliation marks it stale and
  rebuilds when the selected root becomes active again.
- Watcher-driven index refreshes are internal runtime work. User-invoked rebuild
  actions still dispatch through the action system.

## Search And Filtering

Files panel:

- Empty query keeps the existing lazy tree view.
- Non-empty query switches the panel body to index-backed file results for the
  current root.
- Results are flat, capped, and grouped only as needed to stay scannable.
- A result row shows basename, home/root-relative path, kind icon, and limited
  metadata.
- Selecting or activating a file result dispatches `file_preview.open` with
  `path` and `root_path`.
- Selecting a directory result may reveal/select the directory in the tree when
  it is already loaded; expanding/loading ancestors remains lazy and bounded.
- If no index exists yet, show indexing/loading state and keep the existing tree
  available when the query is cleared.

Command palette / Root Search:

- Add a file source that returns `RootSearchRow(kind: .file)` for the selected
  workspace tab's current local root.
- File rows use `file_preview.open` as the primary action.
- Secondary actions are limited to existing safe actions: reveal in Files panel
  where available, copy path, and reveal in Finder. Do not add file mutations.
- The file source consumes a cached/snapshot result set supplied by runtime. It
  does not run recursive filesystem scans or slow SQLite queries on every
  keystroke.
- Exact local path open remains separate through the existing preview action and
  chooser. Fuzzy lookup must not become the only way to open a path.

Ranking:

- Prefer exact basename and relative-path prefix matches.
- Then rank word-prefix and fuzzy path matches.
- Apply modest current-root/context boost through existing Root Search scoring.
- Do not persist file-result usage in `command_usage` unless a future task adds
  explicit recent-file behavior.

## Diagnostics Actions

Add diagnostics-scoped actions for index reset/rebuild:

| Action ID | Behavior |
| --- | --- |
| `diagnostics.rebuild_indexes` | Rebuild the selected workspace tab's current local file/search index. Future tasks may extend this to merged search records. |
| `diagnostics.reset_file_search_index` | Clear rebuildable file/search records for the current local root; an all-roots variant requires confirmation if added. |

Rules:

- Both actions require a selected local root unless a future payload explicitly
  targets all roots.
- Both actions return explicit unavailable results for remote context, missing
  root, invalid path, or unavailable storage.
- `diagnostics.rebuild_indexes` starts background rebuild work and records
  Activity Events for user-invoked start/success/failure.
- `diagnostics.reset_file_search_index` clears only `file_tree_index` and
  `search_records` rows in scope. It must not clear session, snippets,
  activity, notifications, command usage, recent locations, Git/GitHub caches,
  config, keymaps, secrets, runtime logs, or preview state.
- The storage docs also mention `diagnostics.clear_caches`; `.05` does not
  implement broad Git/GitHub/file cache clearing.

Use `diagnostics.rebuild_indexes` as the canonical rebuild action name. ADR 20
also mentions `diagnostics.rebuild_search_index`; treat that singular name as an
older alias only if keymap/config compatibility requires it.

## Diagnostics And Activity

Runtime traces should include:

- root path hash or redacted/home-relative root, not raw full paths in high-cardinality fields
- root generation, index generation, and content revision
- scan status, result count, skipped count, limit count, and duration
- query length and result count, not raw query text by default
- stale discard reason
- failure diagnostic code

Activity Events:

- Record user-invoked rebuild/reset success and failure.
- Record background index rebuild failure when the selected Files/Root Search
  surface is affected.
- Do not record every successful watcher-driven index refresh.
- Category remains `.fileTree` for this task, with metadata distinguishing
  `file_search` or `file_index` scope.

User-facing failures:

- Focused Files panel failures appear inline.
- Command palette failures appear as palette feedback when a selected result or
  diagnostics action fails.
- Background failures keep stale successful results visible when available.

## Testing

Use the cheapest reliable layer:

SwiftPM / pure tests:

- path validation and containment for index records
- root identity and generation stale-result decisions
- query normalization and ranking inputs
- result filtering for hidden/static-noise flags
- diagnostics payload redaction/truncation
- action descriptors and availability for rebuild/reset
- Root Search file row construction from supplied snapshots

SwiftPM storage/service tests:

- migration creates/updates queryable derived tables and indexes
- store replaces records transactionally per root/generation
- clear root/all file-search records preserves unrelated tables
- search returns deterministic capped results
- corrupted or invalid derived rows can be cleared and rebuilt
- scanner runs off the main thread and enforces record limits
- scanner rejects symlink/out-of-root records and degrades unreadable children

Component tests:

- selected local root starts or loads index runtime state
- root retarget discards stale scan/search results
- watcher events mark the matching active root stale and enqueue refresh/rebuild
- command palette includes file rows only for current local root snapshots
- file row activation dispatches `file_preview.open`
- Files panel query switches to indexed results and returns to tree on empty query
- diagnostics rebuild/reset route through action dispatcher and storage

Verification should include:

```sh
swift test --filter FileSearch
swift test --filter FileSearchIndexStore
just focused-test IbudoComponentTests IbudoComponentTests/FileSearchRuntimeTests
just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
just build-debug-app
```

Adjust selectors to the final test names. Xcode/component tests that need new
files must be added to `project.yml` and regenerated.

## Completion Evidence

`file-preview.05` is complete when:

- Search/index records are rebuildable derived data in `IbudoStorage`.
- Clearing index records does not break file tree listing or preview open.
- Large local roots index off the UI thread with bounded partial state.
- Files panel query uses indexed path records for current-root filtering.
- Command palette quick file lookup uses current-root snapshots and dispatches
  existing preview actions.
- Diagnostics can reset and rebuild file/search index records.
- Watcher/root changes mark stale records and stale async results are discarded
  by root/generation/content-revision identity.
- Runtime traces and Activity Events cover rebuild/reset/failure evidence without
  recording file contents.
- `docs/specs/2026-06-02-ibudo-task-completion.md` is updated only after
  implementation and verification.
