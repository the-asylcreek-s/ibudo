# Ibudo File Search Index Performance Follow-up Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Make Files and Root Search use a hidden/noise-free index with immediate cancellable in-memory queries and truthful in-flight presentation.

**Architecture:** The filesystem scanner will enforce index membership before creating records, while a versioned derived-data migration invalidates incompatible stored snapshots once. Selected-root reconciliation will still load SQLite snapshots, but interactive queries will rank an immutable copy of the current runtime snapshot off the main actor and never read SQLite. The runtime model will own current-query progress so Files-panel presentation can distinguish `Searching files` from a completed empty result.

**Tech Stack:** Swift 6, Swift Concurrency, SwiftUI, Foundation file APIs, GRDB, `IbudoCore`, `IbudoStorage`, `IbudoServices`, `Ibudo`, `IbudoAppShell`, SwiftPM Testing, XCTest component tests, XcodeGen, `just`.

**Source Spec:** `docs/specs/2026-07-10-ibudo-file-search-index-performance-followup-design.md`

---

## Repo Reconciliation

- Verified: `FileTreePolicy.staticNoiseNames` currently includes `.git`, `.cache`, `.next`, `.svelte-kit`, `build`, `dist`, `node_modules`, `target`, and `vendor`, but not `.build` or `.swiftpm`.
- Verified: `LocalFileSearchIndexService.scanDirectory` prunes static-noise basenames but currently creates hidden records and descends into hidden directories.
- Verified: `FileSearchIndexStore.search` reads up to `FileSearchPolicy.defaultScannerRecordLimit` rows through `recordSnapshotForRoot`, then filters, ranks, sorts, and caps them in Swift.
- Verified: `FileSearchRuntimeModel` already owns the complete current-root record snapshot and a Root Search candidate cache.
- Verified: `FileSearchRuntimeStore.searchCurrentRoot` cancels the prior task and uses root/query generation checks, but its production search closure calls `FileSearchIndexStore.search`.
- Verified: `FileSearchRuntimeModel.beginSearch` clears results for a changed query while leaving index status ready, and `FileTreePanelModel.searchContent` maps ready plus empty rows to `No results` without an in-flight query signal.
- Verified: command-palette file rows are assembled synchronously from `currentRootSearchCandidates`; palette input does not need a debounce or asynchronous query path.
- Verified: schema migrations currently end at version 5, and `file_tree_index` plus `search_records` are classified as rebuildable derived tables.
- Verified: new SwiftPM sources and tests under existing target folders are path-discovered; modifying the existing component test files requires no `project.yml` membership change.

## Local Command Policy

- Do not commit, create a branch, push, or open a PR unless explicitly requested.
- Run Swift, SwiftPM, Xcode, XcodeGen, and `just` commands outside sandbox restrictions.
- Use `-enableCodeCoverage NO` for tests; the repository `just focused-test` recipe already supplies it and keeps Xcode tests serial.
- Use the shared DerivedData path from `justfile`; do not create reusable build state under `/private/tmp`.
- Prefer SwiftPM tests for policy, scanner, query-service, and storage-migration behavior.
- Use `just focused-test IbudoComponentTests ...` for runtime/app-shell behavior.
- If source membership or target dependencies unexpectedly require `project.yml` changes, stop and replan before running `just generate`; the intended implementation adds files only under existing SwiftPM-discovered paths.
- Run `git diff --check`; also run `git diff --no-index --check /dev/null <path>` for each untracked spec/plan artifact.

## File / Ownership Map

- Modify: `IbudoCore/FileTree/FileTreePolicy.swift`
  Owns the shared static-noise names, including `.build` and `.swiftpm`.
- Modify: `SwiftPMTests/IbudoCoreSwiftPMTests/FileSearchPolicySwiftPMTests.swift`
  Proves hidden-component and expanded noise classification.
- Modify: `IbudoServices/FileSearch/LocalFileSearchIndexService.swift`
  Prunes hidden and noise entries before record creation or descent.
- Modify: `SwiftPMTests/IbudoServicesSwiftPMTests/LocalFileSearchIndexServiceSwiftPMTests.swift`
  Proves forbidden paths never become scan records.
- Create: `IbudoStorage/FileSearch/FileSearchIndexMembershipMigration.swift`
  Owns the version 6 one-time clearing of rebuildable file-search tables.
- Modify: `IbudoStorage/DatabaseMigration.swift`
  Appends the version 6 migration without rewriting version 5.
- Modify: `SwiftPMTests/IbudoStorageSwiftPMTests/FileSearchIndexMigrationSwiftPMTests.swift`
  Proves migration ordering, scoped clearing, idempotency, and preservation of non-derived data.
- Modify: `SwiftPMTests/IbudoStorageSwiftPMTests/DatabaseBootstrapperSwiftPMTests.swift`
  Tracks the latest schema version and applied migration sequence.
- Create: `IbudoServices/FileSearch/FileSearchQueryService.swift`
  Owns off-main filtering, fuzzy ranking, deterministic ordering, capping, and cancellation over immutable cached records.
- Create: `SwiftPMTests/IbudoServicesSwiftPMTests/FileSearchQueryServiceSwiftPMTests.swift`
  Proves cached query behavior and off-main execution.
- Modify: `Ibudo/FileSearch/FileSearchRuntimeModel.swift`
  Owns current-query progress and hidden/noise-free Root Search candidates.
- Modify: `Ibudo/FileSearch/FileSearchRuntimeStore.swift`
  Passes cached records to the query service and preserves latest-generation cancellation semantics without querying storage.
- Modify: `IbudoTests/FileSearchRuntimeTests.swift`
  Proves immediate query start, no storage search dependency, cancellation, and latest-result acceptance.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Projects current-query progress into Files-panel presentation while preserving existing root compatibility checks.
- Modify: `IbudoAppShell/FileTree/FileTreePanelModels.swift`
  Represents current-query progress and maps it to truthful search content.
- Modify: `IbudoTests/FileTreePanelViewTests.swift`
  Proves pending versus completed-empty presentation.
- Modify: `IbudoTests/RuntimeLaunchBootstrapTests+CommandPalette.swift`
  Proves Root Search cannot surface hidden/noise records from a defensive runtime snapshot.

## Task 1: Enforce Searchable Index Membership at Scan Time

**Goal:** Scanner output contains no hidden paths or static-noise paths, including Swift build artifacts.

**Files / Ownership:**

- Modify: `IbudoCore/FileTree/FileTreePolicy.swift`
- Modify: `IbudoServices/FileSearch/LocalFileSearchIndexService.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/FileSearchPolicySwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/LocalFileSearchIndexServiceSwiftPMTests.swift`

**Contract Delta:**

- Add `.build` and `.swiftpm` to shared static-noise classification.
- Before stat/materialization, skip a child when its basename is hidden or static noise.
- Do not descend into skipped directories.
- Increment skipped diagnostics consistently without treating pruning as a scan limit or failure.
- Preserve symlink containment, unreadable-child handling, record/depth/elapsed budgets, cancellation, and visible-file ordering.
- Change the existing tests that assert hidden records are indexed; hidden membership is intentionally no longer supported.

**Required Evidence:**

1. Add regression expectations for `.env`, `.config/settings.json`, `.build/**`, `.swiftpm/**`, and the existing noise set.
2. Run `swift test --filter FileSearchPolicySwiftPMTests` and `swift test --filter LocalFileSearchIndexServiceSwiftPMTests` before production edits; confirm failures specifically show `.build`/`.swiftpm` or hidden records remain included.
3. Apply the minimum production change.
4. Rerun both commands and confirm all selected tests pass.

**Implementation Guidance:**

- Keep membership logic in the existing shared policy rather than duplicating name lists in the scanner.
- Prune by child basename because every recursive descent evaluates each path component at its parent boundary.
- Do not create hidden/noise records merely to mark them with flags.

**Allowed Freedom:**

- Adapt helper names and skipped-count assertions if the existing scanner accounting makes a clearer exact count available.

**Do Not Change:**

- Direct Files-tree dotfile/noise toggles.
- Git-ignore behavior, content search, scanner budgets, or remote paths.

**Replan If:**

- Direct Files-tree loading and file-search scanning share a helper whose change would remove hidden entries from the direct tree rather than only the index.

## Task 2: Invalidate Incompatible Derived Snapshots Once

**Goal:** Existing databases discard only old file-search derived rows and rebuild under the new membership contract.

**Files / Ownership:**

- Create: `IbudoStorage/FileSearch/FileSearchIndexMembershipMigration.swift`
- Modify: `IbudoStorage/DatabaseMigration.swift`
- Test: `SwiftPMTests/IbudoStorageSwiftPMTests/FileSearchIndexMigrationSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoStorageSwiftPMTests/DatabaseBootstrapperSwiftPMTests.swift`

**Contract Delta:**

- Append migration version 6; do not edit the shipped version 5 migration.
- Delete rows from `search_records` and `file_tree_index`, in foreign-key-safe order if constraints are introduced.
- Preserve table definitions, indexes, schema ownership, session state, snippets, activity events, command usage, recent locations, and Git/GitHub caches.
- Migration reruns are idempotent through the existing migration runner.
- A failed migration leaves the transaction uncommitted under existing migration-runner semantics.

**Required Evidence:**

1. Add a migrated-version-5 fixture containing rows in both derived tables and representative non-derived tables.
2. Assert the new migration clears both derived tables, preserves non-derived row counts, leaves schema/indexes intact, and is not reapplied after success.
3. Update bootstrapper expectations from schema version 5 to 6 and the applied version arrays accordingly.
4. Run `swift test --filter FileSearchIndexMigrationSwiftPMTests` and `swift test --filter DatabaseBootstrapperSwiftPMTests` before production edits; confirm failures are the missing version-6 behavior.
5. Apply the migration and registration, then rerun both commands to green.

**Implementation Guidance:**

- Use explicit `DELETE` statements; the schema does not need to be recreated.
- Name the migration to describe membership invalidation rather than a schema redesign.

**Allowed Freedom:**

- Choose the version-6 identifier wording while preserving numeric ordering and a clear derived-data purpose.

**Do Not Change:**

- Version 1–5 migration definitions.
- Backup/recovery behavior for user-authored data.

**Replan If:**

- Inspection shows version 5 is not yet shipped in the target distribution and migration-history compatibility no longer applies.
- Clearing either table cascades into non-derived user data.

## Task 3: Query the Cached Snapshot Off Main Without SQLite

**Goal:** Each Files-panel query starts immediately and ranks the already-loaded current-root records without storage reads.

**Files / Ownership:**

- Create: `IbudoServices/FileSearch/FileSearchQueryService.swift`
- Create: `SwiftPMTests/IbudoServicesSwiftPMTests/FileSearchQueryServiceSwiftPMTests.swift`
- Modify: `Ibudo/FileSearch/FileSearchRuntimeStore.swift`
- Modify: `Ibudo/FileSearch/FileSearchRuntimeModel.swift`
- Test: `IbudoTests/FileSearchRuntimeTests.swift`

**Contract Delta:**

- Query input is an immutable record snapshot, root identity, `FileSearchQuery`, and requested limit.
- Query execution runs off the main actor, checks cancellation during candidate processing, filters hidden/noise defensively, applies existing `FileSearchPolicy.score`, uses existing deterministic tie-breakers, and caps through `FileSearchPolicy.clampedQueryLimit`.
- `searchCurrentRoot` captures the current model records before launching query work.
- Starting a new query immediately cancels the previous task and advances query generation; only the current root/query generation may publish.
- Production interactive search no longer calls `FileSearchIndexStore.search`. Keep the storage API intact unless later evidence shows it has no remaining callers; removing it is outside scope.
- Empty query remains governed by existing Files-panel inactive-search behavior and must not trigger a visible result mode.

**Required Evidence:**

1. Add service tests for exact/prefix/fuzzy ranking, hidden/noise defense, deterministic ties, result cap, cancellation, and off-main execution.
2. Add runtime tests whose injected storage-search closure fails the test if invoked while cached records still return the expected result.
3. Add a suspended-query test: issue query A, issue query B before A completes, release both, and assert only B publishes.
4. Run `swift test --filter FileSearchQueryServiceSwiftPMTests` and `just focused-test IbudoComponentTests IbudoComponentTests/FileSearchRuntimeTests` before production edits; confirm failures represent missing cached-query behavior.
5. Apply the service and runtime wiring, then rerun both commands to green.

**Implementation Guidance:**

- Preferred shape: a small `IbudoServices` query service returning core search results plus execution diagnostics; adapt the exact result wrapper to existing module dependency rules.
- Preserve test injection at the runtime boundary, but change it from a storage-shaped searcher to a cached-record searcher.
- Avoid per-record actor hops; cross the actor boundary once with immutable `Sendable` values.

**Allowed Freedom:**

- The query service may return `[FileSearchResult]` or a narrow service result carrying the root/query, provided storage types do not leak into `IbudoServices`.

**Do Not Change:**

- Snapshot startup loading, persistent replacement, watcher rebuilds, Root Search scoring contracts, or query result limits.
- Add a debounce, delay, filesystem scan, or SQLite query to the input path.

**Replan If:**

- `FileSearchRecord` is not safely `Sendable`, or copying the current snapshot across the task boundary creates measured memory pressure that requires a different immutable snapshot owner.

## Task 4: Present Query Progress Truthfully

**Goal:** Files search shows `Searching files` while the current query is unresolved and reserves `No results` for a completed empty query.

**Files / Ownership:**

- Modify: `Ibudo/FileSearch/FileSearchRuntimeModel.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `IbudoAppShell/FileTree/FileTreePanelModels.swift`
- Test: `IbudoTests/FileSearchRuntimeTests.swift`
- Test: `IbudoTests/FileTreePanelViewTests.swift`

**Contract Delta:**

- Runtime search snapshots expose whether the current query generation is in flight.
- Beginning an accepted query sets in-flight state before work starts.
- Applying the current result or current failure clears it.
- Cancellation, root retarget, reset, close, and unavailable transitions cannot leave progress stuck.
- For a matching non-empty query, in-flight plus no accepted current result maps to `Searching files` regardless of ready/limited index status.
- A successfully completed current query with zero file rows maps to `No results`; indexing remains `Indexing files`.
- Results belonging to another text query remain hidden.

**Required Evidence:**

1. Add model tests for pending ready-index search, completed empty search, failure, cancellation/supersession, and root retarget cleanup.
2. Run `just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests` before production edits; confirm the pending-ready case currently reports `No results`.
3. Apply the presentation-state change.
4. Run both `FileSearchRuntimeTests` and `FileTreePanelViewTests` focused selectors and confirm they pass.

**Implementation Guidance:**

- Keep query progress distinct from index lifecycle status; do not add a new `FileSearchIndexStatus` case.
- Project the runtime-owned signal into `FileTreePanelSearchSnapshot`; the SwiftUI view should continue rendering the model's semantic content rather than deriving async state itself.

**Allowed Freedom:**

- Choose `isSearching` or an equivalent narrow value name consistent with nearby presentation models.

**Do Not Change:**

- Search row layout, toolbar appearance, focus handoff, selection behavior, context menus, or preview/nvim dispatch.

**Replan If:**

- Existing presentation work identities cannot distinguish query work without changing unrelated tree/rebuild refresh indicators; add a query-specific signal rather than weakening refresh semantics.

## Task 5: Defend Root Search and Verify Runtime Latency Boundaries

**Goal:** Palette results consume the same clean cached snapshot, and runtime evidence proves interactive queries no longer read stored snapshots.

**Files / Ownership:**

- Modify: `Ibudo/FileSearch/FileSearchRuntimeModel.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests+CommandPalette.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/FileSearchRootSearchSourceSwiftPMTests.swift` only if source-level defense is needed after runtime filtering.
- Inspect: `~/Library/Logs/IbudoDebug/runtime.trace.ndjson`

**Contract Delta:**

- Root Search candidate construction defensively excludes hidden/noise records even if an injected or legacy snapshot contains them.
- Palette matching remains immediate and synchronous over the cached candidate set.
- Existing file-row actions, nvim routing, result caps, root scoping, and usage-ranking exclusions remain unchanged.
- Existing `file.search.query_started`, completed, failed, and stale-discard traces remain available.

**Required Evidence:**

1. Add a command-palette runtime test with visible, hidden, `.build`, and `.swiftpm` records; assert only the visible row appears.
2. Run `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testCommandPaletteIncludesCurrentRootFileRows` and the new focused selector before production edits; confirm the forbidden-row case fails.
3. Apply the defensive candidate filtering and rerun the focused tests.
4. After building and launching the debug app for user-owned interaction, inspect the trace interval between `file.search.query_started` and its matching completion. Confirm no `file.search.snapshot.records_read` occurs because of the query; snapshot reads may still occur during root reconciliation/startup.
5. Record actual query timing from the trace or profiling evidence. Do not add a debounce unless evidence shows material CPU churn and the design is revised first.

**Implementation Guidance:**

- Use `FileSearchPolicy.visibleRecords` with default query flags or an equivalent shared membership helper; do not repeat hidden/noise predicates in palette assembly.

**Allowed Freedom:**

- Put the defense in runtime candidate-cache creation or `FileSearchRootSearchSource`, preferring the earliest boundary that protects both ranking and capping.

**Do Not Change:**

- Command-palette layout, general action/snippet/tmux search, usage scoring, or focus behavior.

**Replan If:**

- Runtime traces cannot correlate query start/completion sufficiently to prove the storage-read boundary; add narrow duration/candidate-count query instrumentation before claiming the latency issue resolved.

## Final Verification

Run fresh checks on the completed tree:

1. `swift test --filter FileSearch`
   - Expected: all FileSearch policy, contract, storage, scanner, diagnostics, command-source, and query-service SwiftPM tests pass.
2. `just focused-test IbudoComponentTests IbudoComponentTests/FileSearchRuntimeTests`
   - Expected: runtime snapshot, cancellation, rebuild, and current-query progress tests pass serially with coverage disabled.
3. `just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests`
   - Expected: Files-panel search presentation, selection, actions, and focus tests pass.
4. `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests`
   - Expected: runtime command-palette integration remains green, including hidden/noise exclusion.
5. `just build-debug-app`
   - Expected: `IbudoDebug.app` builds from the shared DerivedData path.
6. `git diff --check`
   - Expected: no whitespace errors in tracked changes.
7. For the untracked docs, run:
   - `git diff --no-index --check /dev/null docs/specs/2026-07-10-ibudo-file-search-index-performance-followup-design.md`
   - `git diff --no-index --check /dev/null docs/plans/2026-07-10-ibudo-file-search-index-performance-followup.md`
   - Expected: no whitespace diagnostics; exit 1 without diagnostics is the normal no-index difference result.
8. Inspect `git status --short` and `git diff --name-only`.
   - Expected: only intended implementation, tests, spec, and plan changes are attributed to this work; preserve unrelated user changes.
9. Inspect `~/Library/Logs/IbudoDebug/runtime.trace.ndjson` after the user exercises Files search.
   - Expected: immediate query-start traces, latest-generation completion, no query-triggered `file.search.snapshot.records_read`, no hidden/noise results, `Searching files` only while unresolved, and `No results` only after a completed empty query.

Completion requires automated evidence plus runtime trace evidence for the original 16,812-row scenario. UI quality/signoff remains user-owned.
