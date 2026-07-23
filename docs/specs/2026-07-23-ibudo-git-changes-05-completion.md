# Ibudo `git-changes.05` Completion

Date: 2026-07-23

Task: `git-changes.05` — Changes Pane

Design: `docs/specs/2026-07-20-ibudo-git-changes-05-design.md`

Plan: `docs/plans/2026-07-20-ibudo-git-changes-05.md`

## Scope Completed

`git-changes.05` is complete.

The shipped Changes pane now provides:

- immutable repository identity captured when the pane is created
- live Working Tree and Staged unified diffs for the captured repository
- a Pierre Trees file rail synchronized with the Pierre diff surface
- bounded eager rendering for 20 or fewer changed files
- focused-file rendering with lazy file loading for more than 20 changed files
- native file selection and previous/next hunk navigation
- file-level stage and unstage mutations through the repository operation queue
- post-mutation refresh, loading, empty, error, and recovery states
- persisted mode, selected-file, rail-width, and scroll restoration
- stale-context rejection without retargeting the pane
- stable native/WebKit focus ownership across attachment, projection updates,
  workspace changes, composer and palette transitions, and panel transitions
- diagnostics and action availability for the complete shipped Changes action
  family

## Accepted Scope Reconciliation

The design and plan originally described Combined, Unstaged, and Staged modes.
The accepted rendering-policy refinement superseded that detail:

- Working Tree and Staged are the shipped modes.
- Working Tree represents the repository's unstaged working-tree changes.
- Combined mode was removed.
- Unified rendering is shipped.
- Split rendering was optional in the catalog and was not included.

The current action inventory therefore contains 11 Changes-pane actions rather
than the earlier 12-action inventory that included Combined mode.

## Catalog Exit Criteria

The task catalog exit criteria are satisfied:

1. **Changes pane captures repo root at creation.**
   Pane identity stores the normalized local repository root and repository
   identity used by all reads and mutations.
2. **Focusing another terminal does not retarget the pane.**
   Runtime refresh and focus transitions continue to resolve against the
   captured pane identity. A stale or unavailable captured context produces a
   disabled or recovery state rather than adopting the focused terminal's
   repository.
3. **Unified and split modes work if included.**
   Unified mode is implemented throughout the native-to-WebKit pipeline. Split
   mode was not included.
4. **File-level stage/unstage updates status after completion.**
   Mutations run through `GitOperationQueue`, refresh the captured repository
   after completion, and update the native projection and WebKit surface.

## Boundary Held

The implementation remains within the accepted `.05` boundary:

- no split diff mode
- no Combined mode
- no hunk-level stage, unstage, or discard mutation
- no line-level mutation
- no automatic filesystem watcher coordination; that remains
  `git-changes.06`
- no history, stash, branch, pull-request, or remote-Git workflow
- no composer attachment or Git context-chip work

## Evidence Map

### Pane identity and lifecycle

- `IbudoCore/Git/ChangesPaneContracts.swift`
- `Ibudo/Runtime/ChangesPaneRuntimeModel.swift`
- `Ibudo/Runtime/ChangesPaneRuntimeModel+StateSynchronization.swift`
- `Ibudo/Runtime/ChangesPaneRuntimeModel+FileDiffLoading.swift`
- `Ibudo/Runtime/ChangesPaneRuntimeDependencies.swift`
- `IbudoTests/RuntimeLaunchBootstrapGitChangesIdentityTests.swift`
- `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests.swift`
- `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests+Recovery.swift`
- `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+ChangesPane.swift`

### Diff acquisition and projection

- `IbudoServices/Git/GitChangesDiffService.swift`
- `Ibudo/Runtime/ChangesPaneProjectionBuilder.swift`
- `IbudoCore/Git/ChangesPaneProjectionContracts.swift`
- `SwiftPMTests/IbudoServicesSwiftPMTests/GitChangesDiffServiceSwiftPMTests.swift`
- `SwiftPMTests/IbudoServicesSwiftPMTests/GitChangesDiffServiceRegressionSwiftPMTests.swift`
- `SwiftPMTests/IbudoCoreSwiftPMTests/ChangesPaneProjectionSwiftPMTests.swift`

### WebKit presentation and synchronization

- `IbudoAppShell/Git/DiffRendererNativeHost.swift`
- `IbudoWebAssets/DiffRenderer/web/src/lib/FileRail.svelte`
- `IbudoWebAssets/DiffRenderer/web/src/lib/PierreRenderer.svelte`
- `IbudoWebAssets/DiffRenderer/web/src/lib/trees-adapter.ts`
- `IbudoWebAssets/DiffRenderer/web/src/routes/+page.svelte`
- `IbudoTests/DiffRendererTreesWebKitTests.swift`
- `IbudoTests/DiffRendererBridgeWebKitTests.swift`
- `IbudoTests/DiffRendererChangesHostedWebKitTests.swift`
- `IbudoTests/DiffRendererHostedAppTests.swift`

### Mutations, actions, and diagnostics

- `IbudoServices/Git/GitRepositoryMutationService.swift`
- `IbudoServices/Git/GitOperationQueue.swift`
- `IbudoCommands/BuiltInChangesPaneActionDescriptors.swift`
- `Ibudo/Runtime/ChangesPaneRuntimeDiagnostics.swift`
- `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryMutationServiceSwiftPMTests.swift`
- `SwiftPMTests/IbudoServicesSwiftPMTests/GitOperationQueueSwiftPMTests.swift`
- `SwiftPMTests/IbudoCommandsSwiftPMTests/ChangesPaneActionSwiftPMTests.swift`
- `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests+Diagnostics.swift`

### Hosted behavior

- `IbudoTests/ChangesPaneHostedAppTests.swift`
- `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests+Loading.swift`
- `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests+StateSynchronization.swift`
- `IbudoTests/RuntimeLaunchBootstrapChangesPaneCompositionTests.swift`

## Final Review Evidence

The initial implementation completed five blocker-focused review passes. Fifteen
confirmed blockers were corrected. The fifth pass found one final confirmed
issue, that correction was verified, and no sixth review pass was added.

Subsequent refinement covered:

- accordion state preservation
- the two-mode rendering policy and 20/21-file boundary
- lazy file loading and bounded rendering
- native-row to diff-accordion synchronization
- mutation refresh feedback and initial loading state
- Changes-pane WebKit focus realization and pane-header visual focus
- cross-pane and cross-workspace focus restoration

## Recorded Verification

The final repository verification matrix passed:

- SwiftPM: 2,106 tests passed
- Xcode unit: 408 tests passed
- Xcode component: 1,338 tests passed
- Xcode integration: 205 tests passed, with 2 documented opt-in skips
- file-watcher smoke: 2 tests passed
- SQLite persistence: 1 test passed
- SQLite restore: 1 test passed
- Diff Renderer: 148 tests passed
- Go remote helper: all 4 packages passed
- SwiftLint `file_length`: 0 errors

The environment suite command also passed. Its 30 externally gated tests were
skipped because their required environment variables were not configured.

Recorded app verification additionally confirmed:

- 20 changed files render eagerly and collapsed
- 21 changed files render only the focused file until another file is selected
- selecting a different file replaces the rendered focused diff
- native state updates preserve focused DOM controls
- the pane header shows visual focus on initial launch
- focus remains stable while interacting with the Changes WebView
- palette, composer, panel, pane, and workspace-tab focus restoration remain
  stable across the exercised interaction matrix

## Tracker Scope

Only `git-changes.05` is marked complete by this record. The following work
remains independently tracked:

- `git-changes.06` — Git Refresh And File Watch Coordination
- `git-changes.07` — History Pane
- `git-changes.08` — Inline Hunk Actions
- `git-changes.09` — Stash And Branch Management
- `git-changes.10` — Commit And Push Flow
