# Ibudo Files Panel Stale-While-Revalidate Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Keep the Files panel stable across cwd changes and refreshes by restoring session-cached root content immediately, preserving the active search term, and revalidating tree and search state without blanking usable content.

**Architecture:** Add bounded root-scoped presentation snapshots to the existing per-workspace-tab Files runtimes. `RuntimeLaunchBootstrap` continues reconciling tree before search, but exposes one active-root presentation contract so `IbudoAppShell` renders only coherent tree/search state and aggregates refresh activity and failure. Existing filesystem listing, SQLite search index, watcher, request-generation, and action ownership remain unchanged.

**Tech Stack:** Swift 6, Swift Concurrency, Observation, SwiftUI, AppKit, Swift Testing, XCTest, XcodeGen, existing `just` Xcode workflows.

**Source Spec:** `docs/specs/2026-07-10-ibudo-files-panel-stale-while-revalidate-design.md`

---

## Constraints

- Scope is the Files panel only. Do not change other sidebar modes, Git,
  snippets, preview panes, remote files, or file mutations.
- Keep the current panel-level search term across cwd changes and reissue it
  against the target root.
- Cache presentation state for the current app session only. Do not add a
  schema, migration, user default, session-store record, or other persistence.
- Keep at most eight recent root snapshots per workspace tab and never evict
  the active root.
- Do not duplicate the full file-search index in memory. The existing derived
  SQLite index remains authoritative.
- Keep stale-result rejection keyed by workspace, tab, root, source pane, and
  generation.
- Preserve existing Files actions, keyboard behavior, context menus, filters,
  watcher scope, index policy, and ranking.
- Do not add comments to explain code; keep types and methods self-documenting.
- Run Swift/Xcode commands through the repo's established workflows with
  `-enableCodeCoverage NO`, serial Xcode tests, and shared DerivedData.
- Tests take at least two minutes; iterate with focused selectors.
- Do not commit unless the user explicitly requests it.

## Repo Reconciliation

- Verified: `FileTreeRuntimeStore.reconcileSelectedTab` retargets one
  `FileTreeRuntimeModel` per workspace tab and then awaits `loadRoot()`.
- Verified: `FileTreeRuntimeModel.retarget` currently clears directory states
  when the root path changes, and `loadResult` replaces accepted loaded content
  with `.loading` before every refresh.
- Verified: `FileTreePanelState` owns root context, root and child directory
  states, expansion, selection, filters, and request generation.
- Verified: `FileSearchRuntimeStore.reconcileSelectedTab` receives the accepted
  tree root, awaits the stored snapshot, retargets one model per tab, and
  rebuilds only when the stored status requires it.
- Verified: `FileSearchRuntimeModel.retarget` currently clears the query,
  results, records, and candidate cache.
- Verified: the search index already preserves stale records during watcher
  rebuild failure and reissues an active query after rebuild completion.
- Verified: `RuntimeLaunchBootstrap.reconcileFileTreeRuntimes` reconciles tree
  before search, and `IbudoApp` projects tree state and search snapshot into the
  Files panel through separate closures.
- Verified: `FileTreePanelViewState.searchQuery` is the current panel-owned query
  and `FileTreePanelSearchReissueToken` already reacts to root and index-status
  changes.
- Verified: watcher routing refreshes affected loaded directories and sends the
  same consumed tree event to file-search stale/rebuild intake.
- Verified: tab removal closes the corresponding tree and search runtime models,
  providing the lifecycle seam for cache disposal.
- Verified: existing files are included recursively by current SwiftPM/Xcode
  target configuration. The preferred plan modifies existing source and test
  files, so `project.yml` and `just generate` should not be needed.

## File And Ownership Map

- Modify: `IbudoCore/FileTree/FileTreeContracts.swift`
  Owns the cross-target Files refresh presentation contract if AppShell must
  consume it. Keep directory request identity and listing contracts unchanged.
- Modify: `Ibudo/FileTree/FileTreeRuntimeModel.swift`
  Owns session-cached tree snapshots, per-directory refresh activity, cached
  failure retention, cache restore, and tree LRU behavior.
- Modify: `Ibudo/FileTree/FileTreeRuntimeStore.swift`
  Owns cached-root transition orchestration, root plus expanded-directory
  revalidation, and model cleanup.
- Modify: `Ibudo/FileSearch/FileSearchRuntimeModel.swift`
  Owns bounded visible-result snapshots by root and query, query preservation,
  search refresh activity, and search-side LRU eviction without retaining full
  inactive-root records.
- Modify: `Ibudo/FileSearch/FileSearchRuntimeStore.swift`
  Owns early target-root activation, cache-hit revalidation, stored-index load,
  active query reissue, failure retention, and stale-work cancellation.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Owns ordered tree/search reconciliation and the coherent active-root Files
  presentation projection.
- Modify if the projection boundary requires it: `Ibudo/IbudoApp.swift`,
  `IbudoAppShell/AppChrome/AppShellView.swift`,
  `IbudoAppShell/Windowing/MainWindowView.swift`, and
  `IbudoAppShell/AppChrome/AppShellRegions.swift`
  Carry one Files presentation snapshot rather than asking the view to infer a
  transition from unrelated tree and search values.
- Modify: `IbudoAppShell/FileTree/FileTreePanelModels.swift`
  Owns display decisions for cached content, initial loading, active refresh,
  compact failure, and root/query compatibility.
- Modify: `IbudoAppShell/FileTree/FileTreePanelView.swift`
  Keeps Files chrome mounted, animates refresh, and renders retry/failure without
  replacing cached content.
- Test: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`
  Proves tree cache, cwd transition, directory refresh, cleanup, and stale-result
  behavior through the runtime boundary.
- Test: `IbudoTests/FileSearchRuntimeTests.swift`
  Proves query carry-over, bounded cached results, cache-hit rebuild, failure
  retention, cancellation, and eviction.
- Test: `IbudoTests/FileTreePanelViewTests.swift`
  Proves coherent presentation, refresh aggregation, compact failure, stable
  search state, and preserved keyboard behavior.
- Test when watcher integration changes: `IbudoTests/FileWatchRefreshCoordinatorTests.swift`
  Proves watcher-driven tree/search refresh keeps accepted content visible and
  settles the active-root refresh state.

## Explicit Non-Goals

- No persistence for tree snapshots, search results, query text, expansion,
  selection, refresh state, or cache recency.
- No full in-memory copy of inactive roots' search records.
- No watcher subscriptions for inactive cached roots.
- No changes to file-search schema, ranking, scan limits, pruning, migrations,
  reset/rebuild actions, or Root Search candidates.
- No redesign of the Files toolbar, search field, tree rows, or result rows.
- No new global loading framework or reusable stale-while-revalidate abstraction
  for unrelated panels.
- No changes to file actions, nvim routing, focus ownership, preview behavior,
  Git integration, remote roots, or file operations.
- No completion-document or canonical task-tracker update; this is an approved
  Files-panel follow-up, not a new catalog task closeout.

## Task 1: Separate Tree Refresh Activity From Accepted Content

**Goal:** Same-root refreshes retain accepted root or child listings while work
is in flight, and failures preserve that content with explicit refresh state.

**Files / Ownership:**

- Modify: `IbudoCore/FileTree/FileTreeContracts.swift` only for the smallest
  cross-target refresh/failure presentation values required by AppShell.
- Modify: `Ibudo/FileTree/FileTreeRuntimeModel.swift`.
- Test: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`.
- Test when directly useful: `IbudoTests/FileWatchRefreshCoordinatorTests.swift`.

**Contract Delta:**

- Track active refresh identities separately from `FileTreeDirectoryState`.
- When a directory already has an accepted listing, starting a refresh keeps
  `.loaded` presentation and marks only that path as refreshing.
- A successful result atomically replaces that directory's listing and clears
  its refresh/failure state.
- A failed result keeps the accepted listing, clears refresh activity, records a
  bounded failure for presentation, and still reports failure to watcher
  diagnostics.
- A directory with no accepted listing continues to use existing
  loading/failed/unavailable body states.
- Concurrent root and child refreshes remain independently tracked. Completion
  or cancellation of one path cannot stop another path's activity.
- Current request identities remain the sole result-acceptance authority.

**Required Evidence:**

1. Add failing component cases proving root refresh, child refresh, and watcher
   refresh keep accepted rows visible while their loaders are suspended.
2. Add failure cases proving cached rows remain visible, initial failures still
   replace empty content, and refresh return values remain false for watcher
   failure handling.
3. Run:

   ```sh
   just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
   just focused-test IbudoComponentTests IbudoComponentTests/FileWatchRefreshCoordinatorTests
   ```

4. Confirm existing selection fallback and same-root expansion tests still pass.

**Implementation Guidance:**

- Preferred shape; adapt to existing conventions if a smaller equivalent is
  clearer: keep a path-keyed active refresh map plus a path-keyed retained
  failure map in `FileTreeRuntimeModel` rather than adding another loading case
  to `FileTreeDirectoryState`.
- Preserve the current `.loaded` listing until `apply(_:)` accepts a successful
  replacement.
- Ensure canceled or stale identities remove only their own transient activity.

**Allowed Freedom:**

- Refresh activity may be represented as a set when only activity matters, or a
  request-identity map when cancellation and stale cleanup require identity.
- Failure presentation may expose a typed reason or an existing diagnostic code
  as long as AppShell receives bounded, non-sensitive text.

**Do Not Change:**

- `LocalFileTreeService`, listing limits, sorting, filtering policy, action
  dispatch, watcher coalescing, or Activity Event policy.

**Replan If:**

- Preserving a loaded `FileTreeDirectoryState` makes current request acceptance
  ambiguous, or watcher routing relies on loading states rather than accepted
  listings in a way that cannot be separated locally.

## Task 2: Add Root-Scoped Tree Session Snapshots

**Goal:** Returning to a cwd visited in the current app session restores its
tree immediately, then revalidates its root and still-expanded directories.

**Files / Ownership:**

- Modify: `Ibudo/FileTree/FileTreeRuntimeModel.swift`.
- Modify: `Ibudo/FileTree/FileTreeRuntimeStore.swift`.
- Test: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`.

**Contract Delta:**

- Cache accepted directory listings, expansion, selection, filters, and last
  refresh failure by normalized root path inside each tab's runtime model.
- Before a root retarget, snapshot the current root's accepted presentation.
- On a cache hit, restore the target root's presentation before filesystem work
  begins; on a miss, retain the existing initial body-loading behavior.
- Rebind restored presentation to the new root context and generation without
  registering old request identities as current in-flight work.
- Revalidate the root first. After an accepted root result, refresh cached
  expanded directories that remain expanded, contained, and loadable.
- Preserve selection when its path remains represented; otherwise reuse the
  existing nearest-visible-ancestor fallback.
- Maintain least-recently-used access order, retain at most eight roots per tab,
  and never evict the active root.
- Remove all cached roots when the tab model closes or is removed.

**Required Evidence:**

1. Add a suspended-loader cwd sequence `A -> B -> A` proving the second `A`
   presents cached rows before its loader completes.
2. Add `A -> unseen B` coverage proving B exposes initial loading only in panel
   content and does not reuse A rows.
3. Prove restored expanded children remain visible while each cached directory
   revalidates, and only the accepted directory changes when its result arrives.
4. Prove source-pane and generation retargeting rejects late A/B results.
5. Prove nine visited roots evict the least-recently-used inactive root, the
   active root survives, and tab removal clears the cache.
6. Run:

   ```sh
   just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
   ```

**Implementation Guidance:**

- Cache listing data and presentation choices, not active tasks or request
  identities.
- Use normalized local root paths already accepted by `FileTreePolicy` as the
  root component of the cache key; the model already provides tab isolation.
- Reuse `retainedDirectoryStates`, expanded-directory reload helpers, and
  selection preservation where they still express the new contract.

**Allowed Freedom:**

- The cache and LRU bookkeeping may remain private to
  `FileTreeRuntimeModel` or move into a small Ibudo-internal value type if that
  makes eviction tests more direct.

**Do Not Change:**

- Root resolution, follow-last-terminal semantics, remote-unavailable behavior,
  path validation, filter definitions, or session persistence.

**Replan If:**

- A root path alone is insufficient to prevent cache collisions inside one tab,
  or restored listings cannot be rebound without weakening request-generation
  checks.

## Task 3: Preserve Search Query And Cache Bounded Root Results

**Goal:** Cwd changes retain the active search term, immediately restore matching
target-root results when available, and revalidate through the existing stored
index and scanner.

**Files / Ownership:**

- Modify: `Ibudo/FileSearch/FileSearchRuntimeModel.swift`.
- Modify: `Ibudo/FileSearch/FileSearchRuntimeStore.swift`.
- Test: `IbudoTests/FileSearchRuntimeTests.swift`.

**Contract Delta:**

- Retargeting no longer clears the active query.
- Cache only bounded visible results, their exact query/filter identity, status,
  failure, and recency for inactive roots. Clear full records and Root Search
  candidate records when a root becomes inactive.
- Activate the target root before awaiting its stored snapshot so a cache hit
  can publish immediately and old-root results cannot remain the active model.
- Restore cached results only when root and current query/filter identity match.
  Otherwise retain the query and expose target-root search preparation with no
  old-root rows.
- Continue loading the existing stored snapshot for records and Root Search
  candidates. Do not treat bounded cached panel results as index records.
- A root returning from the session cache must rebuild/revalidate even when its
  stored status is ready, because it was not watched while inactive. Preserve
  cached or stored stale results throughout that rebuild.
- Reissue the current query when target records become searchable and after a
  successful rebuild, while avoiding duplicate query loops from status-only
  changes.
- Rebuild or query failure keeps compatible cached results and records the
  active-root failure. Uncached failure retains current full-body behavior.
- Apply the same eight-root LRU policy and clear cached results on tab close.

**Required Evidence:**

1. Add `A(query) -> B -> A` cases proving the query survives, matching cached A
   results publish before stored-snapshot/rebuild completion, and B never shows
   A rows.
2. Add a changed-query return proving incompatible cached results remain hidden
   while the new query runs.
3. Prove returning to a cached ready root enqueues one rebuild, preserves rows
   while queued/indexing, and does not duplicate active rebuilds or queries.
4. Prove rebuild and query failures retain compatible rows and expose failure;
   first-load failure with no rows remains a full search failure.
5. Prove full `records` and Root Search candidate records are not retained for
   inactive cached roots.
6. Prove stale snapshot loads, searches, rebuilds, status writes, and failures
   after retarget remain discarded through current storage gates and generation
   checks.
7. Prove LRU eviction and tab-close cleanup.
8. Run:

   ```sh
   just focused-test IbudoComponentTests IbudoComponentTests/FileSearchRuntimeTests
   ```

**Implementation Guidance:**

- Keep `FileTreePanelViewState.searchQuery` as the UI source of truth. The search
  runtime retains the last dispatched typed `FileSearchQuery` so retargeting can
  restore only an exact compatible result snapshot.
- Preferred shape; adapt if existing code yields a smaller boundary: split
  target activation from asynchronous stored-snapshot publication inside
  `reconcileSelectedTab`.
- Reuse `FileSearchReconciliationTarget`, `FileSearchRequestIdentity`, active
  rebuild tokens, and `FileSearchRuntimeStorageGate` rather than adding parallel
  stale-work rules.

**Allowed Freedom:**

- Search result LRU bookkeeping may be private to the model or share a small
  pure recency helper with the tree runtime. Do not couple tree listing storage
  to search records.

**Do Not Change:**

- SQLite records, migrations, index scanner limits, ranking, Root Search action
  composition, reset/rebuild actions, or watcher scope.

**Replan If:**

- The persisted index cannot safely serve stale rows during a return rebuild,
  or preserving the runtime query conflicts with the panel's exact current
  query/filter identity.

## Task 4: Project One Coherent Files Presentation State

**Goal:** AppShell receives one target-root projection for tree, search,
refreshing, and failure, so it never composes mismatched roots or unmounts Files
chrome during a transition.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`.
- Modify as required by the chosen projection boundary: `Ibudo/IbudoApp.swift`,
  `IbudoAppShell/AppChrome/AppShellView.swift`,
  `IbudoAppShell/Windowing/MainWindowView.swift`, and
  `IbudoAppShell/AppChrome/AppShellRegions.swift`.
- Modify: `IbudoAppShell/FileTree/FileTreePanelModels.swift`.
- Modify: `IbudoAppShell/FileTree/FileTreePanelView.swift`.
- Test: `IbudoTests/FileTreePanelViewTests.swift`.
- Test: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`.

**Contract Delta:**

- Project tree content and search content only when both are compatible with the
  active tree root. A search cache miss is valid preparation state, not a reason
  to reuse old-root results.
- Aggregate active-root tree-path refreshes and search snapshot/rebuild/query
  work into one `isRefreshing` presentation value.
- The refresh icon animates while any active-root work remains and ignores
  obsolete-root work.
- Keep the toolbar, search field, filters, and refresh button mounted for cached
  and uncached cwd transitions.
- Cached tree or search failure renders a compact affordance beside refresh,
  keeps content visible, and retries through the existing refresh action.
- Initial uncached failure continues using the existing full-body error.
- A successful active-root refresh clears its compact failure only when the
  failed component has recovered.
- Preserve existing search selection reconciliation, keyboard navigation,
  context menus, nvim primary action, and search-field focus behavior.

**Required Evidence:**

1. Add model/component cases for compatible cached tree plus results, cached
   tree plus search preparation, uncached initial loading, and mismatched-root
   result rejection.
2. Prove refresh aggregation stays active until the last active-root tree/search
   operation settles and old-root activity does not affect it.
3. Prove compact failure retains rows, exposes retry/details, and clears after
   recovery; uncached failure still produces the existing message state.
4. Prove the current query survives model projection changes and existing search
   selection/keyboard tests remain green.
5. Run:

   ```sh
   just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests
   just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
   ```

**Implementation Guidance:**

- Preferred shape; adapt to minimize initializer churn: add a typed
  Files-panel presentation snapshot at the RuntimeLaunchBootstrap/AppShell seam
  instead of expanding more parallel closures.
- Keep the animation local to the refresh icon. Do not add an overlay, skeleton,
  panel-wide opacity change, or layout transition.
- Use existing bounded display/redaction helpers for failure text; do not expose
  raw filesystem errors or full sensitive paths.

**Allowed Freedom:**

- The compact failure may be an adjacent warning button or status glyph as long
  as it has an accessibility label, details/help text, and invokes the existing
  refresh path for retry.
- Animation implementation may use a symbol effect or explicit rotation that is
  supported by the project's deployment target and remains deterministic in
  tests.

**Do Not Change:**

- Files toolbar layout beyond the refresh/error affordance, search result row
  layout, tree row layout, other panel models, or app-wide focus coordination.

**Replan If:**

- A coherent projection requires making `IbudoAppShell` depend on an Ibudo
  runtime target, or SwiftUI recreates the search field despite a stable
  `FileTreePanelView` identity.

## Task 5: Reconcile Watcher, Manual Refresh, And Runtime Evidence

**Goal:** All existing Files refresh entry points use the same stale-content
presentation semantics and produce falsifiable runtime evidence.

**Files / Ownership:**

- Modify only if required: `Ibudo/FileWatch/FileWatchRefreshCoordinator.swift`.
- Modify only if required: `Ibudo/RuntimeLaunchBootstrap.swift`.
- Test: `IbudoTests/FileWatchRefreshCoordinatorTests.swift`.
- Test: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`.

**Contract Delta:**

- Manual refresh, watcher directory refresh, cwd cache-hit revalidation, and
  search rebuild all enter and settle the active-root presentation state.
- Watcher coalescing and the current one-refresh-per-key behavior remain intact.
- A watcher refresh failure still records existing diagnostics/Activity Events
  while cached rows remain visible.
- Existing `file.tree.load_*`, `file.search.*`, and `file.watch.refresh_*` traces
  remain sufficient to prove work start, completion, failure, and stale discard.
- Add a bounded root-transition cache-hit/cache-miss trace only if tests or
  manual verification cannot distinguish the transition from existing events.
  Do not log raw full paths or cached row contents.

**Required Evidence:**

1. Prove a watcher-triggered affected-directory refresh retains accepted rows,
   updates only that directory on success, and settles the refresh animation.
2. Prove a watcher-triggered failure retains content and preserves existing
   failure Activity Event behavior.
3. Prove manual refresh bypasses watcher coalescing as before but uses the same
   presentation state.
4. Prove retarget during queued/in-flight watcher work cannot update the new
   root or keep its icon animating.
5. Run:

   ```sh
   just focused-test IbudoComponentTests IbudoComponentTests/FileWatchRefreshCoordinatorTests
   just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
   ```

6. During manual acceptance, inspect
   `~/Library/Logs/IbudoDebug/runtime.trace.ndjson` and confirm the visible
   transition corresponds to active-root tree/search start and completion or
   failure events without stale old-root completion being presented.

**Implementation Guidance:**

- Prefer consuming the refresh state added in Tasks 1-4. Do not add a second
  watcher-specific UI flag.
- Keep cache-hit revalidation scheduling separate from watcher subscription
  ownership; inactive roots remain unwatched.

**Allowed Freedom:**

- Existing trace events may gain bounded cache-state or refresh-component
  attributes if that provides enough runtime evidence without adding events.

**Do Not Change:**

- Watch paths, throttling duration, event routing, failure deduplication,
  preview-watcher behavior, or search-index watcher intake.

**Replan If:**

- Existing watcher completion callbacks cannot settle per-directory activity
  without weakening coalescing or stale-scope checks.

## Task 6: Final Regression And Build Verification

**Goal:** Prove the Files-panel change is coherent, scoped, buildable, and does
not regress completed tree/search/watch behavior.

**Files / Ownership:**

- Verification only unless a directly caused regression requires a scoped fix.

**Required Evidence:**

Run in order:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/FileSearchRuntimeTests
just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
just focused-test IbudoComponentTests IbudoComponentTests/FileWatchRefreshCoordinatorTests
just build-debug-app
git diff --check
```

Expected results:

- every selected test suite passes;
- the debug app reports `** BUILD SUCCEEDED **`;
- the diff check emits no diagnostics;
- no `project.yml` or generated project diff exists unless implementation
  genuinely added a target member or dependency;
- source changes remain confined to Files tree/search/runtime/AppShell seams and
  their tests.

Manual UI acceptance remains user-owned. Verify:

1. First visit to an unseen cwd may show body loading while toolbar and search
   stay stable.
2. `A -> B -> A` restores A immediately and animates refresh until tree/search
   work settles.
3. An active search term carries through cwd changes and never shows results
   from the previous root.
4. Same-root and expanded-directory refreshes do not blank unrelated rows.
5. Cached refresh failure keeps content, shows the compact error, and retry
   clears it after recovery.

**Do Not Change:**

- Do not repair unrelated failing suites, broaden to other panels, update task
  completion state, commit, push, or create a PR without explicit user direction.

**Replan If:**

- Focused suites reveal that the approved behavior requires persistence, new
  watcher scopes, index-policy changes, or changes outside the Files panel.
