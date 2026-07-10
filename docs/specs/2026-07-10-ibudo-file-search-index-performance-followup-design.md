# Ibudo File Search Index Performance Follow-up Design

Date: 2026-07-10
Parent task: `file-preview.05: Local Search And File Index`

## Problem

The shipped file-search path does not meet its latency or filtering contract:

- A Files-panel query reads and materializes the full stored root snapshot on
  every keystroke before filtering and ranking it in Swift.
- Runtime traces for the Ibudo root show 16,812 rows taking approximately
  1.06–1.08 seconds to read and materialize per query.
- Starting a query clears the presented rows while leaving the index status
  `ready`, so the panel renders `No results` before the query completes.
- Hidden paths are stored and Root Search explicitly includes them.
- `.build` and `.swiftpm` are not classified as static noise, allowing Swift
  build artifacts into the index and command palette.

Cleanup or configuration correction is insufficient. A rebuild with the
current implementation reproduces the same records and query behavior.

## Decision

Make the selected-root in-memory snapshot the interactive query source, prune
hidden and static-noise subtrees before records are created, and represent an
active query explicitly in Files-panel presentation.

Files-panel and command-palette text changes search immediately. Query work is
cancellable, and existing generation checks ensure that only the latest query
may update presentation. A debounce is not part of this design because it would
add latency to an in-memory lookup. It should be introduced only if runtime
profiling later demonstrates material CPU churn on supported index sizes.

## Index Membership

The file-search index contains searchable user-project paths only.

- Skip any file or directory whose relative path contains a hidden component.
- Skip static-noise entries and their descendants.
- Add `.build` and `.swiftpm` to the shared static-noise classification.
- Continue rejecting paths outside the selected root and symlink escapes.
- Do not add a user-facing switch to include hidden or noise records in search.
- Existing Files-tree dotfile/noise visibility controls continue to affect the
  direct lazy tree. They do not expand file-search index membership.

The scanner performs these checks before metadata materialization and before
descending into a directory. Hidden/noise records therefore do not enter
SQLite, the runtime snapshot, Files search, or Root Search.

## Existing Derived Data

Add a one-time storage migration that clears `file_tree_index` and
`search_records`. These tables contain rebuildable derived data, so no
user-authored state is migrated or discarded.

After migration, selected-root reconciliation rebuilds the index using the new
membership rules. The direct Files tree remains usable while rebuilding.

## Interactive Query Path

```text
Files search text change
  -> begin query generation
  -> cancel prior query task
  -> detached utility task filters/ranks cached current-root records
  -> main actor accepts only the latest matching generation
  -> publish results
```

The query path must not call SQLite. SQLite remains responsible for durable,
rebuildable snapshots used during root reconciliation and app startup.

Query work stays off the main actor. Existing root identity, query generation,
content revision, and cancellation checks continue to discard late results.

Root Search continues to rank the cached file candidates synchronously. It
must use the same hidden/noise-free snapshot as Files search.

## Presentation State

Add an explicit current-query-in-flight signal to the Files-panel search
presentation.

- A non-empty query with no accepted result for its current generation shows
  `Searching files`.
- `No results` is shown only after the current query completes successfully
  with zero visible file results.
- Index construction continues to show `Indexing files`.
- A rebuild may retain already accepted results under the existing stale-result
  rules.
- Results from a different text query are not presented as matches for the new
  query.
- Failure and unavailable states retain their existing explicit messages.

## Boundaries

Included:

- Scanner pruning for hidden paths, `.build`, `.swiftpm`, and existing noise.
- One-time invalidation of existing derived file-search rows.
- Cached off-main Files-panel query execution.
- Immediate cancellable search on every query change.
- Explicit search-in-flight presentation.
- Regression tests and focused runtime verification.

Excluded:

- Content search, symbol search, Git-ignore integration, or Git-aware ranking.
- Configurable debounce timing.
- Proactive search debouncing without runtime evidence that it is needed.
- User controls for indexing hidden/noise paths.
- A new search database, full-text-search extension, or schema redesign.
- Changes to direct Files-tree visibility controls.
- Unrelated command-palette or Files-panel visual redesign.

## Verification

Regression coverage must prove:

- Hidden files and hidden-directory descendants are absent from scanner output.
- `.build`, `.swiftpm`, and existing noise subtrees are absent from scanner
  output and persisted records.
- The migration clears only rebuildable file-search tables.
- Repeated Files queries do not invoke the storage search closure.
- Query ranking runs against the current cached root snapshot and still
  discards stale generations.
- Every query change starts immediately, cancels obsolete work, and only the
  latest generation may publish results.
- A pending current query presents `Searching files`, never `No results`.
- A completed empty current query presents `No results`.
- Root Search cannot return hidden or noise records.

Focused verification should include the FileSearch SwiftPM suites,
`FileSearchRuntimeTests`, `FileTreePanelViewTests`, command-palette file-search
tests, `git diff --check`, and a debug app build. Runtime validation should
confirm that query spans no longer contain `file.search.snapshot.records_read`
between query start and completion.
