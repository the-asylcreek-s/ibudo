# IBD-360: Branch scope

Base: `feat/ibd-298-git-scopes` @ b031f514 (IBD-357, IBD-358, IBD-359 landed).

## Source model (IbudoCore, persisted)

`CapturedDiffSource.branch(GitBranchScopeRefs)`:

```swift
public struct GitBranchScopeRefs: Codable, Hashable, Sendable {
  /// Full ref (`refs/heads/x`, `refs/remotes/origin/x`); nil = the checkout (current branch, or HEAD when detached).
  public var base: String?
  /// Full ref; nil = Automatic (IBD-359 resolution).
  public var against: String?
}
```

- Codable: `{"kind":"branch","base":"refs/heads/x","against":null}`; both keys `decodeIfPresent`. The
  existing `kind` switch gains `branch`; old sessions have no such kind and decode unchanged.
- `acquisitionIdentity` / `hasSameStableIdentity`: `.branch(refs)`; `requiredRefreshSlices`: `[]`.
- `scopeCapabilities`: `mutatesWorkingTree: false, canRefresh: true`.
- `GitDiffScope.buttonTitle`: `Branch` while loading, `Branch (n)` once loaded (same count parameter as
  commits, renamed `capturedFileCount`).
- Defaults when the user picks Branch: `GitBranchScopeRefs(base: nil, against: nil)`.
- Pane: stored in `ChangesPaneContext.capturedSource`, so it survives session restore.
  Sidebar: stored in `sidebarDiffScopes[tabID]` (per tab, transient), like the commit selection.
- **"Compare snapshots directly" is not persisted.** It's a runtime flag on the pane model / sidebar
  captured state, reset on any ref change. Reason: it's an escape hatch for a state that can change
  (a fetch or rebase can create shared history). Persisting it would keep showing a non-merge-base diff
  after restore without telling the user. After restore the pane re-resolves and, if there's still no
  common history, shows the empty state again (one click).

## Diff (IbudoServices, through the pane's/tab's own execution)

`GitCapturedDiffSource` gains `.branch(GitBranchScopeRefs, direct: Bool)`, and `objectID` becomes
optional. `GitCapturedDiffService.acquire` handles it with a new `GitBranchDiffReader` (same file
group). The reader uses the service's runner, plus `GitRepositoryFiles` for untracked content.
`GitCapturedDiffService` takes `files` (the bundle passes its `files`; the local fallback uses
`GitLocalRepositoryFiles`). So local, SSH and forwarded all go through the existing
`acquireCapturedDiff` / `bundle.capturedDiff`. Nothing goes through the shared-refresh pipeline.

Steps:
1. `against` = the ref, or `GitBranchComparisonService.automaticAgainstRef` (nil means a
   "No branch to compare against" empty state).
2. `includesWorkingTree` = `base == nil` or `base == symbolic-ref --quiet HEAD`.
   The merge-base side is `base ?? "HEAD"`.
3. `direct == false`: `mb = merge-base(against, baseSide)`. `.noCommonHistory` returns an empty
   document with `resolution.mergeBase = .noCommonHistory`.
   - With working tree: `git diff <flags> <mb> --`. Untracked files come from
     `git ls-files --others --exclude-standard -z` and are loaded with `GitUntrackedDiffLoader`, the same
     loader Uncommitted uses. Their patches are appended as `added` files.
   - Otherwise: `git diff <flags> <mb> <base> --`.
4. `direct == true`: `git diff <flags> <against> <baseSide> --`. This compares committed snapshots
   only, so no working tree.

`<flags>` are the captured service's existing ones. Refs must start with `refs/` or equal `HEAD`
(otherwise `objectUnavailable`). The snapshot gains `branch: GitBranchDiffResolution?`, holding the
resolved against ref (shown as Automatic's secondary text), the merge-base result and
`includesWorkingTree`.

No new git commands: `merge-base`, `ls-files`, `for-each-ref`, `symbolic-ref`, `show-ref`, `remote`
and `diff` are already allowlisted for local, remotegit, `gitRequiresLease` and SSH. No
`remote-helper-sync` needed.

## Ref listing

- Pure model in IbudoCore, `GitBranchScopeRefList(entries: [GitBranchEntry], primaryRemote:)`. It
  builds one row per branch name: `local` and `remote` full refs, with `remoteOnly` → ✓ and both present
  → the switch. It filters by search text. The primary remote is `origin` if configured, else the
  first remote. Branches on other remotes are listed by their qualified name (`upstream/x`) as
  remote-only rows. `*/HEAD` is excluded.
- Sidebar: `snapshot.branches` / `snapshot.branch` from the focused repo store (the data
  `GitBranchPickerModel` uses). No extra read.
- Pane: a branch pane takes no shared refreshes, so it reads branches itself, like commit panes read
  history. A new `ChangesPaneRuntimeDependencies.readBranches` calls a new public
  `GitRepositoryRefreshService.branches(repoRoot:requestID:)`, a wrapper over the existing
  `readBranches` (`for-each-ref`). It runs on load, on manual refresh and when the popover opens if
  the last read failed.

## UI (IbudoAppShell)

- `GitDiffScopeMenu`: a `Branch` radio item between Uncommitted and Commits. Selecting it uses the
  default refs, or keeps the current refs if already in Branch.
- `GitBranchScopeBar` (new, SwiftUI): `[base ▾] → [against ▾]` with `+N −M` on the right. Shown under
  the toolbar only in Branch scope, in `NativeChangesPaneView` and `GitSidebarCapturedChangesList`.
- `GitBranchRefPicker` (new, SwiftUI popover): a "Search refs…" field, Branch/Remote headers, an
  Automatic row (for *against* only; *base* gets a "Current checkout" row in that slot, since
  Automatic means nothing for base), then one row per branch with a `Toggle` (origin/x vs x) or ✓.
  Picking a row sets that side and re-reads.
- Empty states in the captured list/pane: "No common history" + **Compare snapshots directly**;
  "No branch to compare against".
- Read-only behaviour comes from `scopeCapabilities` and the captured provider (IBD-358). Comments go
  through the captured comment session. Refresh recomputes everything, including Automatic and the
  merge base.
- Pane: `DiffRuntimeCoordinator.selectChangesScope` already switches source in place. Ref changes
  use the same path with the new `.branch(refs)`. Sidebar: `selectSidebarDiffScope` accepts
  `.branch`, and `sidebarCapturedDocument` returns the snapshot, so the bar gets the resolution.

## Refresh policy (v1)

Recompute on scope or ref change, on manual Refresh, and when the pane loads. No automatic refresh on
working-tree edits, even though the checkout base includes uncommitted work.

## Tests

- SwiftPM (IbudoCore): `CapturedDiffSource.branch` round-trip, decoding of old kinds and of missing
  `base`/`against`, capabilities, button titles, and `GitBranchScopeRefList` (both / local-only /
  remote-only, search, `*/HEAD` excluded, non-primary remote).
- SwiftPM (IbudoServices): `GitBranchDiffReader` with a fake runner and files: argument construction
  for checkout vs other base vs direct, untracked files appended, no merge base, Automatic resolved,
  and invalid ref rejected.
- Component: a pane switches uncommitted → branch → changes against → restores from the persisted
  context, in the existing DiffScope suite (`RuntimeLaunchBootstrapGitContextTests+DiffScope`).
