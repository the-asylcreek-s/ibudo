# Ibudo Files Panel Stale-While-Revalidate Design

Date: 2026-07-10

Status: Approved

Scope: Files panel only

## Context

The Files panel currently treats loading as content. When its followed cwd
changes, the tree runtime clears directory state, the search runtime retargets
and clears its snapshot, and the panel replaces useful content with loading or
indexing messages. The header, tree, and search therefore appear to refresh as
separate surfaces.

The desired behavior is stale-while-revalidate after a root has loaded once in
the current app session. Returning to a visited cwd should present its cached
Files state immediately while the filesystem and search data revalidate. A cwd
that has not loaded in the current session may still show an initial loading
state.

## Decision

Add root-scoped session snapshots and a single Files-panel transition model over
the existing tree and file-search runtimes.

```text
followed cwd changes
  -> select target root identity
  -> read the target root's session snapshot
  -> present cached target content, or initial body loading
  -> revalidate tree and search data
  -> publish only generation-matching target results
```

Tree listing, search indexing, storage, and file watching keep their current
ownership. The coordination layer controls presentation; it does not merge
those subsystems or allow data from different roots to be composed together.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Root-scoped session snapshots with coordinated presentation | Selected | Preserves existing ownership while making cwd changes coherent and preventing mixed-root UI. |
| Retain the last rendered rows in the SwiftUI view | Rejected | Can pair the new cwd header with old-root content and hides runtime lifecycle problems in presentation code. |
| Independent tree and search caches composed by the view | Rejected | Allows the tree and search surfaces to transition at different times and preserves the current visual churn. |

## Stable Panel Shell

The Files panel header, search field, filter controls, and refresh button remain
mounted during cwd changes and background refreshes. Only target-root content
changes.

The refresh icon animates while any required tree or search revalidation for the
active root is running. It stops after all active-root work succeeds or fails.
Work for an obsolete root or generation must not keep the active indicator
running.

## Session Snapshot Model

Snapshots are keyed by workspace tab and normalized local root path. A snapshot
contains:

- root identity and accepted generation;
- root and expanded-directory listings;
- expansion, selection, and filter presentation state;
- the bounded visible results for the current panel query when available;
- tree and search refresh activity;
- the last refresh failure, if any.

The current search text is panel state, not root state. It survives cwd changes
and is applied to the target root.

The cache retains at most eight roots per workspace tab using least-recently-used
eviction. The active root is never evicted. Closing a workspace tab drops its
snapshots; quitting the app drops all snapshots.

The cache does not duplicate the full file-search index and adds no persistence.
The existing derived SQLite index remains the search source of truth. Cached
search presentation is bounded by the existing result limit.

## Cwd Transition

When the followed cwd changes:

1. Resolve and validate the new root through the existing Files-root path.
2. Set that root as the sole presentation target.
3. Update the header to the target root.
4. If a session snapshot exists, publish it immediately and mark the required
   tree and search work as revalidating.
5. If no snapshot exists, keep the panel shell mounted and show initial loading
   only in the body.
6. Revalidate the target tree and file-search state.
7. Accept results only when workspace tab, root, source pane, and generation
   match the current target.

A cached root is never assumed fresh after being inactive. Inactive roots do not
gain new watcher subscriptions; returning to one always revalidates it.

## Tree Refresh

Loading activity is separate from displayed directory content.

- A loaded root listing remains visible while the root refreshes.
- A loaded expanded directory keeps its children while that directory refreshes.
- A successful directory refresh replaces only that directory's listing.
- Unrelated expanded directories, filters, selection, search state, and rows do
  not reset.
- A directory without accepted content may use its existing loading state.
- Existing request identities and generation checks continue to reject late
  results.

Manual refresh, watcher-driven refresh, and cwd-return revalidation share these
presentation semantics. Their scheduling and coalescing rules remain owned by
their current runtime paths.

## Search Behavior

The search field and its text remain stable across cwd transitions. If the query
is non-empty, the same query searches the target cwd.

- If bounded results for the target root and current query are cached, show them
  immediately while revalidating.
- Otherwise, retain the active search UI and show target-root search preparation
  in the body until results are available.
- Search may query the existing stored index while a stale index rebuild runs.
- Fresh target-root results replace cached results when accepted.
- Results from the previous root or query generation are discarded.
- Search selection is reconciled against the target results using the existing
  selection rules.

Tree content and search content may finish work independently, but both publish
through the same target-root transition. The panel must never display old-root
search results under a new-root header.

## Failure Behavior

When revalidation fails and the active root has cached content:

- keep the cached tree or search results visible;
- stop the refresh animation after all active-root work settles;
- show a compact failure affordance beside the refresh control;
- expose the failure reason and allow retry through the existing refresh action.

When an uncached root's initial load fails, show the existing full-body error
because no usable content exists. A successful retry clears the compact failure.
Late failures from obsolete roots or generations are ignored for active
presentation.

## Ownership

| Area | Responsibility |
| --- | --- |
| `IbudoCore` | Pure snapshot, refresh-phase, and transition contracts if shared outside the runtime target. |
| `Ibudo` file-tree runtime | Root-scoped tree snapshot retention, directory refresh state, and stale-result acceptance. |
| `Ibudo` file-search runtime | Target-root query reissue, bounded result retention, and index/search refresh state. |
| Files-panel coordination | Select one target root and aggregate tree/search activity and failure for presentation. |
| `IbudoAppShell` | Keep panel chrome mounted and render content, animation, and compact failure state. |

The coordination boundary must expose coherent state rather than make the view
infer a transition by comparing unrelated runtime values.

## Boundaries

This work does not change:

- other right-sidebar modes or panels;
- file preview panes;
- file-search ranking, indexing limits, records, migrations, or persistence;
- watcher scope or inactive-root watching;
- Files actions, keyboard behavior, or context menus;
- remote file roots, Git integration, or file mutations.

## Verification

Pure and component coverage should prove:

- returning to a cached cwd renders immediately and begins revalidation;
- an unseen cwd shows loading only in the body while panel chrome remains;
- the current search term carries to the target cwd;
- cached target-root results remain visible until fresh results arrive;
- a directory refresh replaces only that directory's children;
- selection, expansion, filters, and search UI remain stable where valid;
- previous-root and previous-generation results and failures are rejected;
- the refresh icon reflects all active-root tree and search work;
- cached revalidation failure keeps content and exposes retry;
- uncached initial failure uses the full-body error;
- LRU eviction retains no more than eight roots and never evicts the active root;
- existing tree and search keyboard interactions remain unchanged.

Manual acceptance should exercise cwd changes between unseen and previously
visited roots with search both empty and active, including one failed refresh.
