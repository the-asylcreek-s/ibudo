# IBD-358: Commits submenu in the diff scope menu

Base: `feat/ibd-298-git-scopes` @ f3879420 (IBD-357 landed).

## Shape

Scope menu (sidebar toolbar and changes pane header, both `GitSidebarDiffToolbar`):

```
● Uncommitted (n)
  Commits ▸  ✓ subject …            3h ago   (time right-aligned; ✓ on the selected commit)
             …
             Showing latest 50 commits      (disabled; only when truncated)
             Loading commits… / No commits  (disabled state rows)
```

Button label: `Uncommitted (n)` (count kept from IBD-357), the 7-char SHA when a commit is selected,
the stash ref on stash panes (menu disabled there, as today).

## Data

- Commits: `GitRepositorySnapshot.recentHistory`, already read by `GitRepositoryRefreshService.readHistory`
  (`git log -z --max-count=50` on HEAD). No new git command; forwarded workspaces get it through the
  same focused-repo store. The limit moves to `GitRepositorySnapshot.recentHistoryLimit` so the menu
  knows when the list is truncated (`count >= limit`).

## State model

- IbudoCore `Git/GitDiffScopeContracts.swift` (pure, SwiftPM-tested):
  - `GitDiffScopeCommit` (objectID, subject shortened to 60 characters, relativeTime "3h ago").
  - `GitDiffScopeCommits { loading, loaded([GitDiffScopeCommit], isTruncated) }` built from
    `[GitHistoryEntry]?`; `statusTitle` gives the disabled row.
  - `GitDiffScope.buttonTitle(for: CapturedDiffSource, uncommittedCount:)`.
- Selection is the pane's existing `ChangesPaneContext.capturedSource` (`.uncommitted` or
  `.commit(objectID:)`); it persists the way captured sources already do. No new persisted field.

## Selection behaviour

- **Changes pane**: choosing a scope switches the pane's source in place.
  `DiffRuntimeCoordinator.selectChangesScope(_:for:)` cancels the pane's `ChangesPaneRuntimeModel`,
  creates a fresh one for the new context (same pane, same renderer handle), persists the context.
  Commit sources go through the existing captured path (`GitCapturedDiffService`), which is already
  read-only (no stage/hunk/revert/conflict actions). `git.changes.scope_uncommitted`
  (`ChangesPaneAction.showUncommitted`) now switches a commit pane back; available on uncommitted and
  commit panes.
- **Sidebar**: the sidebar list renders working-tree diffs only. Choosing a commit dispatches the
  existing `git.open_commit_diff` (focuses/creates the commit changes pane); the sidebar stays on
  Uncommitted. Inline commit diffs in the sidebar would need a second, captured-document list
  renderer; out of scope for this slice (see report).

## Files

- IbudoCore: `Git/GitDiffScopeContracts.swift` (new), `Git/GitContracts.swift` (limit constant).
- IbudoServices: `Git/GitRepositoryRefreshService.swift` (default limit from the constant).
- IbudoAppShell:
  - `AppChrome/IbudoAppKitMenus.swift`: `IbudoMenuItem.action(trailingDetail:)` renders the time in
    the native item's `attributedTitle` at one right-aligned `NSTextTab` shared by the menu's items.
  - `Git/GitChangesPresentation.swift`: toolbar takes a `GitSidebarDiffScope` (selection, count,
    commits, select, canSelect) and builds `[Uncommitted radio, Commits submenu]`; Branch appends one
    radio item.
  - `Git/GitPanelNativeChangesList.swift`, `GitPanelTransientState.swift`, `GitPanelModels.swift`:
    sidebar scope + `repositoryWebURL`.
  - `Git/NativeChangesPaneSession.swift`, `NativeChangesPaneView.swift`: `scopeProvider(paneID)`.
- Ibudo: `DiffRuntimeCoordinator.swift` (+ scope provider, switch), `ChangesPaneRuntimeModel.swift`
  (availability), `NativeWorkspaceTabWindowFactory.swift` (web URL), `DiffRuntimeComposition.swift`,
  `ForwardedGitRuntime.swift` (wire provider).

## Tests

- SwiftPM `IbudoCoreSwiftPMTests/GitDiffScopeSwiftPMTests.swift`: loading/empty/truncated rows,
  relative time buckets, button titles, commit URL.
- Xcode component: one runtime test that a pane switches uncommitted → commit → uncommitted and the
  persisted context follows (in the existing changes-pane composition suite).
- Update any Xcode tests touched by the toolbar signature.

## Round 1 changes

### A. Sidebar shows a commit inline (replaces "Sidebar: opens the commit's Changes pane")
- Scope state: `GitFocusedRepoRuntimeStore.sidebarDiffScopes[tabID] = (repositoryID, source)`, set by a
  new `GitPanelInteraction.selectDiffScope`. It is per-tab transient (not persisted); it reads as
  `.uncommitted` for any other repository and is dropped when retargeting resolves a different
  repository. Projected as `GitPanelTransientState.diffScope`.
- Read path: `GitSidebarDiffProvider.capturedDocument(context, source) -> DiffDocument`, implemented by
  the focused repo's bundle `capturedDiff.acquire` (local and forwarded, same as the pane). A captured
  document already carries every file's hunks, so no per-file reads.
- `GitSidebarCapturedDiffState` (new, small): document/loading/failure for one source, expanded paths,
  viewed marks for that source only. `GitSidebarCapturedChangesList` (new) renders it with the existing
  pieces: `GitSidebarDiffToolbar`, `GitSidebarFileSection`, `GitSidebarFileHeader`,
  `GitSidebarExpandableDiff`, `GitSidebarFileNavigator`. A read-only provider copy drops
  `applyHunk`/`revert`/`conflict*`/`contextFile`/`imageData`; comments go through
  `capturedCommentSession`, anchored to the captured source.
- Branch (IBD-360) plugs in by adding a `CapturedDiffSource` case and handling it in
  `capturedDocument`; the list and state are source-agnostic.

### B. Per-scope capabilities
- `CapturedDiffSource.scopeCapabilities` (IbudoCore): `mutatesWorkingTree`, `canRefresh`.
  Uncommitted: both. Commit: neither. Stash: refresh only (unchanged). Branch opts into refresh.
- Toolbar: Stage all / Revert / Refresh are shown only when the capability allows them; otherwise
  hidden. When shown they are disabled while unavailable (clean tree: Revert stays visible, disabled).
- Rows/hunks in read-only scopes: no checkbox, no row revert, no hunk stage buttons (provider has no
  `applyHunk`), no staged tag (captured files are never staged-lane).
- Viewed marks: the pane keys them by document `sourceKey`; the sidebar keeps commit marks in the
  captured state, apart from `GitSidebarDiffState`'s uncommitted marks.

### C. History loading (IBD358-2)
- Add `.history` to the sidebar's presented slices on the Changes tab and to the Changes-pane presented
  slices. History is a *materialized candidate* in `GitRefreshRoutingPolicy`: it refreshes on
  HEAD/refs/packed-refs/root changes and manual refresh, never on worktree or index changes. Growing the
  presented set triggers one catch-up read. So `git log` does not run per working-tree change.
- One mapping for both surfaces: `GitDiffScopeHistoryPhase { loading, loaded, failed }` from the
  slice's `hasSuccessfulValue` and state; empty + failed → "Commits unavailable", empty + not loaded →
  "Loading commits…".
- The pane resolves commits lazily when the menu opens (see Round 2 for where it reads them).

## Round 2 changes

- Commit rows are plain native `NSMenuItem`s (superseding the custom link row): subject, then the
  relative time right-aligned; the selected commit has the standard checkmark. No SHA or GitHub link in
  the rows; the scope button still shows the short SHA. Keyboard, accessibility and highlight come
  from AppKit.
- The pane's Commits list and uncommitted count come from the shared refreshes the pane already
  receives: `DiffRuntimeCoordinator` keeps the latest `GitRepositoryStoreModel` per repository shown
  by an open changes pane (dropped in reconcile/releaseAll). A commit pane, which takes no shared
  refreshes, reads HEAD's recent commits itself (`GitRepositoryRefreshService.recentHistory`, the
  history slice's read) through the same execution as its captured diff, keeps the result on its
  runtime model, and retries on manual refresh or after execution startup when it failed. Its menu
  shows "Uncommitted" without a count unless another pane's refresh supplied one. Works with the sidebar
  closed or focused elsewhere.
- Remote (SSH) polls: `GitRemotePollHistoryPolicy` drops `.history` from a poll once history was read,
  until a branch read sees HEAD move. `git log` on HEAD depends only on HEAD's commit. Manual and
  context refreshes are unchanged.
- Sidebar: the commit list is gated on the Changes tab being active, its state is cleared when it
  disappears or the source changes, the file tree filters rows and scrolls to the clicked file, and the
  per-tab scope is dropped when the tab closes or loses its repository. Commit rows are built when the
  menu opens (`GitDiffScopeHistory.commits()`), so relative times are current.
