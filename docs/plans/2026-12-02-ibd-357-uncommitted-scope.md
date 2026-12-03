# IBD-357: replace Unstaged/Staged with Uncommitted

Status: plan, awaiting approval. Base: `feat/ibd-298-git-scopes` @ b659f157.

## Shape

- `ChangesPaneDiffMode` is deleted (IbudoCore). `GitChangesDiffSourceMode` is deleted (IbudoServices).
- `CapturedDiffSource { uncommitted, commit(objectID:), stash(ref:objectID:) }`;
  `CapturedDiffSourceIdentity { uncommitted, commit, stash }`. Branch slots in later.
- `DiffLaneIdentity { unstaged, staged }` stays, only as the lane of a `DiffFile`, hunk or comment.
- One shared lane rule in IbudoCore, used by the service, the sidebar state and the native pane:
  `extension GitChangedFile { var uncommittedLanes: [DiffLaneIdentity] }` →
  ignored: `[]`; conflicted: `[.unstaged]` (one entry, conflict view replaces it);
  otherwise `[.staged]` if `stagedState != .none`, then `[.unstaged]` if `unstagedState != .none`
  (untracked counts as unstaged). Staged first = render order.
- A path is in Uncommitted when `uncommittedLanes` is non-empty.

## Migration (decode forward, no downgrade writes)

| Persisted value | Change |
|---|---|
| `ChangesPaneContext.diffMode` | field removed; decoder ignores the key (`working_tree`/`staged`). |
| `CapturedDiffSource` kind `working_tree` (+ `mode`) | decodes to `.uncommitted`; encodes kind `uncommitted`. Kind `uncommitted` also decodes. |
| `ComposerDiffProvenance.sourceKey` `git-changes:working_tree` / `git-changes:staged` | custom decoder normalises both to `git-changes:uncommitted` (the new document sourceKey), so `ComposerDiffCommentProjection` still matches. `lane` is kept, so staged-lane comments land on the staged `DiffFile`. Stable file IDs (`<lane>:<digest>`) are unchanged, so anchors survive. |
| `provenance.changesContext` | decodes through `ChangesPaneContext`, above. |
| Renderer intent `selectChangesPaneSourceMode` | not persisted (in-process native → runtime). Removed; see open question 1. |
| `GitChangesPaneRefreshReceipt.activeSourceMode` | not Codable; field removed. |
| `ChangesPaneProjection.sourceMode` / `capabilities.availableSourceModes` | not persisted, web renderer never reads them (nothing under `IbudoWebAssets` references them). Replaced by `capturedSource: CapturedDiffSource` on the projection (native pane needs "is this working tree"; Branch will need the label). |

## Files and why

### IbudoCore
- `Git/ChangesPaneContracts.swift`: delete `ChangesPaneDiffMode`; drop `diffMode` from `ChangesPaneContext` (init, `replacing*`, `replacingDiffMode`, decoder); default source `.uncommitted`.
- `Git/GitHistoryStashContracts.swift`: `.uncommitted` case, identity, legacy decode, drop `replacingWorkingTreeMode`.
- `Git/GitContracts.swift` (or `GitDiscardContracts.swift`): `uncommittedLanes`.
- `Git/ChangesPaneProjectionContracts.swift`: `sourceMode` → `capturedSource`; drop `availableSourceModes`.
- `Git/GitRepositoryWatchContracts.swift`: drop `activeSourceMode` from the receipt (identity already carries `capturedSourceIdentity`).
- `Diff/DiffRendererIntentContracts.swift`: remove `selectChangesPaneSourceMode` + `ChangesPaneSourceModeIntent`.
- `Composer/ComposerSourceCommentContracts.swift`: provenance decoder normalises legacy sourceKeys.
- `Diff/DiffDocumentContracts.swift`, `Diff/DiffFileRailContracts.swift`: no shape change (lane stays; rail is already one row per path with `stagedState` staged/partial/unstaged).

### IbudoServices
- `Git/GitChangesDiffContracts.swift`: remove `sourceMode` from `GitChangesDiffRequest` and `GitChangesDiffSnapshot`.
- `Git/GitChangesDiffService.swift`:
  - `acquire`: staged lane (with `resolveStagedBase`) + unstaged lane + untracked, always. This is the pre-`01e44bd8` Combined path; `addStatusFallbacks`/`matches` use `uncommittedLanes`, so a conflicted path yields one fallback file, not two.
  - `projectMetadata`: one unloaded `DiffFile` per (path, lane).
  - `acquireMetadataStats` / `acquireSidebarStatistics`: run both numstats (`diff --numstat`, `diff --cached --numstat <base>`), sum per path, add untracked. Row stats = staged + unstaged counts.
  - `acquireFile(request, path:, lane:)` and `acquireSidebarFile(request, path:, lane:, contextLines:)`: lane is an argument instead of being derived from the mode.
  - New `acquireFiles(request, path:) -> [DiffFile]`: loops `uncommittedLanes` (staged first). Used by the pane's path-keyed file read so local and forwarded share it.
  - `buildFileRail`: include rule = `!uncommittedLanes.isEmpty`; row additions/deletions summed over the path's lane files (today's `reduce` already sums `filesByPath`).
  - sourceKey `git-changes:uncommitted`.
  - Expect ~+40 lines; file is 843 (warning 900, error 1000). If it crosses 1000, split the stats/numstat helpers into `GitChangesDiffService+Statistics.swift` (cohesive: statistics acquisition).
- `Git/GitImagePreviewReader.swift`: `source(for:lane:)` and `read(request, path:, lane:)`.
- `Git/GitUnifiedPatchParser.swift`: only touches `DiffLaneIdentity`; no change expected.

Git commands used: the same `diff`, `diff --cached`, `rev-parse`, `show`/`cat-file` reads as today. No new commands, so the forwarded RPC allow-list is unaffected.

### Ibudo runtime
- `Runtime/ChangesPaneRuntimeMappings.swift`: delete the mode mapping.
- `Runtime/ChangesPaneRuntimeModel+ModeSelection.swift`: delete (lane switching via metadata projection). `selectMode`, `latestSourceModeRevision`, `applyPersistedIntent` mode branch (`ChangesPaneRuntimeModel.swift:144`) go too.
- `Runtime/ChangesPaneRuntimeDependencies*.swift`: `FileDiffAcquisition` → `(request, path) async throws -> [DiffFile]` via `acquireFiles`.
- `Runtime/ChangesPaneRuntimeModel+FileDiffLoading.swift`: `requestFileDiff`, `hydrateRetainedFiles`, `replaceFile`/`updatedFileRail` work on all lane files of a path (match by `displayPath` + `lane`); rail row stats summed across lanes.
- `Runtime/ChangesPaneRuntimeModel+NativeSupport.swift`: provider `statistics(context)` (no lane); `file`/`contextFile`/`imageData` keep a lane argument; `reviewFile(path)` returns `[DiffFile]`; `revert` guard becomes `isWorkingTreeSource`; `stageOrUnstageAll()` picks `.all(.unstaged)` when the snapshot has unstaged/untracked changes, otherwise `.all(.staged)`.
- `Runtime/ChangesPaneRuntimeModel+NativeSupportMutations.swift`: `.all(lane)` unchanged apart from the caller.
- `Runtime/ChangesPaneRuntimeModel+FileActions.swift`: `freshQueuedFileAction` drops `sourceMode` (one metadata projection carries both stage and unstage actions).
- `Runtime/ChangesPaneRuntimeModel{,+AutomaticRefresh,+CapturedRefresh,+SharedRefresh,+NativeSupportComments}.swift`, `ChangesPaneRuntimeDiagnostics.swift`: drop `sourceMode`/`diffMode` plumbing and the `snapshot.sourceMode == …` guards (always equal now); diagnostics field removed.
- `Runtime/ChangesPaneProjectionBuilder.swift`: emit `capturedSource`.
- `Runtime/DiffRuntimeCoordinator.swift`: delete `selectChangesPaneMode`; `activateChangesFile(path, for:)` loses `mode`; `.selectMode` action → `.showUncommitted`.
- `Runtime/GitRuntimeCoordinator.swift`: `openChangesPaneFromFocusedContext` loses `diffMode`; rail initial count = Uncommitted row count; `mergedChangesContext` drops `diffMode`.
- `Runtime/IbudoRuntime.swift`, `RuntimeComposition/ForwardedGitRuntime.swift`: drop the `mode` from `git.open_changes`.
- `Git/GitFocusedRepoRuntimeStore+SidebarDiff.swift`: `sidebarRequest(context)` (no mode); per-lane calls pass `lane:`; statistics are combined.

### IbudoAppShell
- `Git/GitSidebarDiffState.swift` (shared by sidebar and the pane's conflict preview):
  - drop `mode`; `reload(…)` loses `mode:`.
  - `files: [String: [DiffFile]]` (lane files, staged first). `load(path)` reads each of `uncommittedLanes` sequentially, or the conflict presentation (`[presentation.snapshot.diff]`).
  - `reviewed: [String: String]` (path → fingerprint). `reviewFingerprint(_ files: [DiffFile])` digests each lane file with its lane; nil if any lane is unfingerprintable.
  - `includes(_:)` = `!uncommittedLanes.isEmpty`; `prepareConflictEligibility` loses its `mode == .unstaged` guard.
  - `availableStatistics` sums lane files.
- `Git/GitSidebarDiagnostic.swift`: `mode` → optional `lane` (only per-file operations set it).
- `Git/GitPanelView.swift`: remove `@State diffMode`.
- `Git/GitPanelNativeChangesList.swift`: rows = paths in Uncommitted; expanded content iterates the path's lane files (`GitSidebarExpandableDiff` per lane, image preview per lane with `file.lane`); `canStageHunks` per file (`file.lane == .staged ? row.canUnstage : row.canStage`); revert shown when the row has unstaged changes; empty text "No uncommitted changes"; "Open full diff" drops the lane.
- `Git/GitChangesPresentation.swift` `GitSidebarDiffToolbar`: replace `mode`/counts with `uncommittedCount`; single menu item "Uncommitted (n)" (keeps the menu so Branch/Commits slot in); `stageAllTitle` driven by an `isStageAll: Bool`; revert icon/help "Revert unstaged changes…". `GitSidebarFileHeader` revert help likewise.
- `Git/GitSidebarExpandableDiff.swift`: hunk header shows a "staged" tag when `file.lane == .staged`; action titles already derive from `file.lane`.
- `Git/GitSidebarImagePreview.swift`: lane comes from the file.
- `Git/GitSidebarComments.swift`: context built without `diffMode`; sourceKey `git-changes:uncommitted`.
- `Git/GitPanelModels.swift`: `request(for:actionID:)` drops the `lane`/`mode` payload. Row checkbox derivation already gives checked/mixed/unchecked; conflicted rows are made `.unavailable` (today `stageable` makes them `.unchecked`).
- Native pane (`NativeChangesPane{Session,View,Presentation,Review,Conflicts,Support,Statistics}.swift`):
  - Group `document.files` by `displayPath` (lane order staged → unstaged; commit/stash files have `lane == nil`, one per path). `rows` = one per path, id = path.
  - `expanded`, `requestedFiles`, scroll targets and `displayedFiles` become path-keyed (`displayedPaths`). Restore hints keep file/hunk IDs; a focused fileID maps to its path. Sections use `.id(path)`; hunk targets keep hunk IDs.
  - `requestFile(path)` sends one `requestFileDiff(path)`; the runtime loads all lanes.
  - `NativeChangesFileView` is rendered once per lane file inside the section.
  - `mode`, `count(for:)`, `selectMode` removed; `supportsWorkingTree` = `projection.capturedSource == .uncommitted`; checkbox hidden only when not working tree (removes the `< 2 source modes` rule at `NativeChangesPanePresentation.swift:34`).
  - `canStageOrUnstageAll` / stage-all title: Stage all when any unstaged/untracked change, else Unstage all; conflicts still gate Stage all as today.
  - `canRevertFiles`: working tree + `hasUnstagedChanges` + no conflicts.
  - `reviewed: [String: String]`; `ConflictLoadKey` loses `mode`; conflict preview reload loses `mode:`.
  - `NativeChangesPaneSupport.reviewFile(path) -> [DiffFile]`, `stageOrUnstageAll: () -> String?`.
  - Empty state: "Working tree is clean" / "No changes".

### IbudoCommands
- `BuiltInChangesPaneActionDescriptors.swift`: replace `git.changes.mode_unstaged`/`mode_staged` with `git.changes.scope_uncommitted` "Show Uncommitted Changes".
- `Git/ChangesPaneActionHandlers.swift`: `ChangesPaneAction.showUncommitted`, availability `.showUncommitted`.
- `Git/GitActionHandlers.swift`: `GitOpenChangesTarget` drops `diffMode`; a stray `mode` payload is ignored (not rejected), `invalidChangesMode` removed.

### Not touched
Commit composer, `LocalControlReadPayload` staged/unstaged arrays, commit/stash captured views, `remotegit/service.go`, `host_git.go`, `ServerSSHGitTransport.swift`, the web renderer.

## Feature checklist

1. Scope model — Shape + Migration.
2. Both lanes, one row per path — service `acquire`/metadata + native/sidebar grouping. No merged diff.
3. Checkbox — rail `stagedState` / `GitPanelModel` row state; conflicted `.unavailable`; hidden only for non-working-tree sources.
4. Partly staged expansion — lane files ordered staged → unstaged; staged hunks tagged "staged" with "Unstage hunk"; image preview per lane file.
5. Conflicts — one lane via `uncommittedLanes`; conflict keys/viewed path-keyed.
6. Viewed — path-keyed, fingerprint over both lanes.
7. Toolbar — "Uncommitted (n)", Stage all/Unstage all rule, "Revert unstaged changes…" shown when any unstaged change; revert behaviour unchanged.
8. Both surfaces — sidebar + pane; rail/navigator/large-diff toolbar fed by path rows.
9. Commands — `git.changes.scope_uncommitted`; `git.open_changes` without `mode`.
10. Forwarded — same services and command set; only request shape changes.

## Tests

SwiftPM:
- `IbudoCoreSwiftPMTests`: `ChangesPaneContractSwiftPMTests` legacy context JSON (`diffMode: staged`, `capturedSource {kind: working_tree, mode: staged}`) → `.uncommitted`, round-trip encodes `uncommitted`; `GitHistoryStashContractSwiftPMTests` source decode; provenance legacy sourceKey → `git-changes:uncommitted` with lane kept; `uncommittedLanes` table (partly staged, untracked, conflicted, ignored, staged-only). Update projection/rail/composer tests for removed fields.
- `IbudoServicesSwiftPMTests`: new `GitChangesDiffServiceUncommittedSwiftPMTests.swift` (existing file is 890 lines) on a temp repo: partly staged → two lane `DiffFile`s + one rail row `.partial` with summed stats; untracked; conflicted → one file + one row; staged rename + unstaged edit. Update existing service/regression/image-reader/hunk tests for the removed mode.
- `IbudoCommandsSwiftPMTests`: catalog IDs, `git.open_changes` payload.
- `IbudoPaneRuntimeSwiftPMTests`: `WorkspaceTabStoreSwiftPMTests+ChangesPane` context identity without mode.

Xcode (`unit-test`, `component-test` with `derived_data="$PWD/.build/DerivedData"`): update `NativeChangesPaneSessionTests`, `NativeChangesMutationActivityTests`, `GitSidebarCommentTests`, `ChangesPaneDiffCommentRuntimeTests`, `RuntimeLaunchBootstrapChangesPane{Composition,TestSupport}`, `RuntimeLaunchBootstrapGit{Context,MutationLifetime}Tests`, `ChangesPaneHostedAppTests` (compile only; integration run is yours). Tests that only assert Unstaged↔Staged switching are deleted. Add one native-pane test: partly staged path → one row, two lane sections, staged first.

Then `swiftlint lint --no-cache --only-rule file_length` must exit 0.

## Open questions

1. **Scope-switch plumbing.** With one scope, `selectMode`, the source-mode intent and `ModeSelection.swift` have nothing to do; I plan to delete them, and `git.changes.scope_uncommitted` becomes a no-op on an Uncommitted pane (and stays a no-op on commit/stash panes, as the mode commands are today). The Branch slice then adds a scope intent carrying a `CapturedDiffSource`. Alternative: keep the intent now with a `CapturedDiffSource` payload. I recommend deleting; tell me if you want the intent kept.
2. **Conflict checkbox.** The contract says conflicted rows have no checkbox. Today `GitSidebarFileHeader` shows a conflict-specific checkbox that stages a fully resolved file ("Stage resolved file"); it's part of the existing conflict UI, not `checkboxState`. I plan to keep it. Say if it should go.
3. **Row statistics.** Row +/− counts become staged + unstaged sums (a line edited in both lanes counts twice). The alternative, `git diff HEAD --numstat`, needs one more command per refresh and disagrees with the hunks shown. I plan the sums.
4. **"Viewed" fingerprint** is nil (can't mark viewed) if any lane of the path is unreadable (e.g. `.unavailable`). Today that applies to the single lane; this keeps the rule.
