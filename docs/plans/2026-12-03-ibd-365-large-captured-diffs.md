# IBD-365: large captured diffs

## Problems

1. The sidebar's Commits and Branch list renders every file. Above `GitSidebarDiffState.multiFileLimit` (35)
   the Uncommitted list and the Diff pane show one file at a time with `GitSidebarLargeDiffToolbar`.
2. A commit or branch whose whole patch is over `patchLimit` (8 MiB) fails with `outputBound`.

## Design

### Listing fallback (service)

- `GitCapturedDiffService.acquire` keeps today's single read. Only when a whole-diff read (no `path`)
  hits `outputBound` does it read a listing of the same comparison, in one read:
  `git diff --no-ext-diff --no-textconv --raw --numstat -z --find-renames --find-copies-harder <base> [<target>] --`.
  Because it is one read, a working-tree comparison can't change between the statuses and the counts.
  The base/target pair is the one the patch read used, so the
  merge-base, direct-snapshot and working-tree semantics carry over unchanged.
- Listed files carry status, old path and counts, with no hunks and `loadState: .unloaded`.
- The branch scope's untracked files are read exactly as today (each is already bounded at 2 MiB).
- Stash keeps failing over the bound. It isn't a sidebar scope, and its two-read union is out of scope.
- New `GitCapturedDiffListing` (pure): builds the arguments and parses the raw and numstat
  records. Pairs must name the same paths, and truncated output is a parse failure.
- A file is loaded by the existing path-scoped read (the IBD-364 `path`/`oldPath`) and `contextFile(for:)`.
  A path whose own patch still exceeds `patchLimit` throws `outputBound`. Callers then show
  `GitCapturedDiffService.tooLargeFile(visible)`, which is `.metadataOnly(reason: "sidebar_preview_limit")`,
  the existing "too large to preview" fallback.

No allow-list change: `diff` is allowed for every argument shape on every transport, and
`ServerSSHGitTransport.isReadOnly` classifies by subcommand. Nothing filters `--raw` or `--numstat`.

### Sidebar

- `GitSidebarDiffProvider.capturedFile` (new closure), wired in
  `GitFocusedRepoRuntimeStore+SidebarDiff` to `sidebarCapturedFile`. That reuses the context read with 3 lines
  and maps `outputBound` to `tooLargeFile`.
- `GitSidebarCapturedDiffState` keeps loaded files in an overlay keyed by file ID. `files(at:)` returns
  them. `loadFile` reads one unloaded file, and a failure shows the existing unavailable fallback.
- `GitSidebarCapturedDiffList`: an unloaded file shows "Loading diff…" and loads in a `.task`. That runs
  only when the file is expanded or displayed.
- One file at a time above 35 files, as in `GitPanelNativeDiffList`:
  - the large-diff bar;
  - `displayedRows` holds only the selected row (or the first);
  - the navigator's selection drives it, and the displayed file expands alone.

### Pane

- `requestFileDiff` (the native session's `.requestFileDiff` intent) gets a captured branch. It reads
  the path through `dependencies.acquireCapturedDiff` with a path-scoped request, then uses
  `contextFile(for:)`. `outputBound` maps to the same fallback. It reuses
  `fileDiffTasks`/`replaceFile`/`publishFileUpdate`.
- Syntax highlighting is unchanged: `nativeCapturedContextFile` already reads by path.

## Files

- `IbudoServices/Git/GitCapturedDiffListing.swift` (new)
- `IbudoServices/Git/GitCapturedDiffService.swift`
- `IbudoServices/Git/GitBranchDiffReader.swift`
- `IbudoAppShell/Git/GitSidebarDiffState.swift` (provider closure)
- `IbudoAppShell/Git/GitSidebarCapturedDiffState.swift`
- `IbudoAppShell/Git/GitSidebarCapturedDiffList.swift`
- `Ibudo/Git/GitFocusedRepoRuntimeStore+SidebarDiff.swift`, `+DiffScope.swift`
- `Ibudo/Runtime/DiffPaneRuntimeModel+FileDiffLoading.swift` (captured branch)

## Tests

- SwiftPM `GitCapturedDiffServiceSwiftPMTests`:
  - over the bound, a commit lists its files with status, rename and stats, all unloaded;
  - a path-scoped read loads one file, and a file over the bound still throws `outputBound`.
  - This replaces the old "outputBound fails" test.
- SwiftPM `GitBranchDiffSwiftPMTests`: over the bound, a merge-base branch with working-tree changes
  lists the tracked files unloaded and keeps the untracked file loaded.
- `GitSidebarDiffStateTests`: the captured state loads an unloaded file through the provider and
  overlays it.
- `RuntimeLaunchBootstrapCapturedDiffPaneTests`: a captured listing's file request reads that path and
  replaces the placeholder.
