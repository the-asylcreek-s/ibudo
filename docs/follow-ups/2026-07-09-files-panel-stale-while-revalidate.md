# Files Panel Stale-While-Revalidate Refresh

Status: Implemented
Created: 2026-07-09
Completed: 2026-07-10
Source task: file-preview.04
Design: `docs/specs/2026-07-10-ibudo-files-panel-stale-while-revalidate-design.md`
Plan: `docs/plans/2026-07-10-ibudo-files-panel-stale-while-revalidate.md`
Merge commit: `6b9d55a8`

## Problem

The Files panel can show a loading state when a previously loaded directory is
refreshed by the local file watcher. That is acceptable for `file-preview.04`,
but it makes routine auto-refresh feel more disruptive than necessary after the
initial load.

## Goal

Keep the last loaded Files panel rows visible while an already loaded directory
is being refreshed, then replace them with the refreshed listing when the
request completes.

## Implemented Scope

- Already loaded root and expanded-directory rows remain visible during watcher,
  manual, and cwd-return refreshes.
- Unseen roots retain the initial loading presentation.
- Each workspace tab keeps at most eight session-only root presentation
  snapshots. Inactive roots retain bounded visible presentation state, not the
  full search index.
- The panel-level search query survives root and tab transitions. Compatible
  cached results return immediately, while incompatible old-root results remain
  hidden.
- Tree and search presentation use exact workspace, tab, root, source-pane, and
  generation identity checks. Late loads, searches, rebuilds, writes, and
  watcher events cannot overwrite the active root.
- Refresh failures retain accepted rows and expose the compact Files failure and
  retry affordance.
- Search snapshot reconciliation coalesces concurrent requests and reuses the
  successfully published active snapshot. Returning from an inactive root still
  performs one authoritative load and rebuild because that root was unwatched.

The approved implementation expanded the original tree-only follow-up to cover
Files-panel search. Tree and search needed one coherent active-root contract to
avoid blanking, mismatched rows, and stale cross-tab query dispatch.

## Non-Goals

- File mutations, editing, Git status, or remote file trees.
- New watcher scopes or watcher lifecycle behavior.
- New persistent settings or user-facing toggles.
- Persistent tree/search presentation caches or a generic stale-while-revalidate
  framework for other panels.

## Acceptance

- Confirmed: watcher and manual refreshes retain already accepted rows.
- Confirmed: unseen roots still use the initial loading presentation.
- Confirmed: failed refreshes retain accepted content and surface failure state.
- Confirmed: retargeted and stale work cannot overwrite the active root.
- Confirmed: `A -> B -> A` restores cached rows while revalidation is active,
  then settles to refreshed results.
- Confirmed: an active search query crosses tabs without editing, old-tab rows
  remain hidden, and the destination query starts only for its exact identity.

## Verification Evidence

Automated verification after merging the file-search startup fix:

- `FileSearchRuntimeTests`: 59 passed.
- `RuntimeLaunchBootstrapFileTreeTests`: 81 passed.
- `FileTreePanelViewTests`: 35 passed.
- `FileWatchRefreshCoordinatorTests`: 35 passed.
- `FileSearchIndexStoreSwiftPMTests`: 18 passed.
- `IbudoDebug.app` build succeeded.
- Formatting and both staged and unstaged diff checks passed.

Live startup verification against the existing 2.14 GB debug database recorded
12 reconciliation requests: one loaded snapshot, six coalesced requests, and
five reused requests. The single 16,768-record snapshot read spent 111 ms in SQL,
1,056 ms materializing, and 1,167 ms total. This preserves the startup-stall fix
and improves on its prior approximately 1.324-second post-fix materialization
baseline.

Computer Use interaction evidence confirmed that an `AGENTS` query remained
visible across a workspace-tab switch, produced destination results without an
edit, and restored cached rows on `A -> B -> A` while the panel still reported
indexing. The rows remained visible until revalidation settled. Runtime traces
showed snapshot load, query, rebuild, and post-rebuild query completion. SQLite
independently showed the active root move from 16,768 to 16,812 ready records and
retain the expected `AGENTS.md` record.

UI acceptance remains user-owned; the evidence above records automated,
runtime, trace, database, and Computer Use behavior only.
