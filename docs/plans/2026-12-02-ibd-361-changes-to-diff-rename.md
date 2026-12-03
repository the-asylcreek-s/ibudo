# IBD-361: rename the git "Changes" pane to "Diff"

Base: integration `b7b25f47`. Plan only; no code yet.

Scope: the Changes **pane** feature (pane kind, its runtime, actions, keymap context, persistence, wire) becomes the **Diff pane**. Generic English "changes" ("Revert unstaged changes…", "No staged changes", `hasUnstagedChanges`, `SELECT changes()`, `changes.wait`) is out of scope.

## Facts gathered (verified against b7b25f47)

- Pane rows live in the **server DB** (`session_pane_tabs.kind` + JSON `payload` with `kind` and `changesContext`), written by whole-snapshot replace (`TerminalServer/host_session_replace.go`). Forwarded viewers decode the owner's rows through the same `SessionRestorePlanner`/`SessionRestoreRowDecoder` (`ForwardedWorkspaceGraph.swift:244`).
- An unknown `kind` is **pruned** with `unknown_pane_kind` (`SessionRestoreRowDecoder.swift:239`). Without migration every saved Changes pane is lost.
- Per-pane view state (selected file, display mode, rail, renderer restore) lives in an **app-side JSON file** `session-view-state/<server-hex>.json`, top-level key `changes` (`SessionViewStateRows.swift:42–57`), and is overlaid into `payload.changesContext` (`:316–325`).
- Activity rows store `pane_kind` in the server DB `activity_events`. Go rejects unknown kinds on append (`host_activity_owner.go:92`). Swift reads them with `PaneKind(rawValue:)` → unknown becomes `nil` (`ActivityEventStore.swift:408`, `ServerActivityService+Record.swift:73`).
- Composer comments are **in-memory on the server** (not in SQLite). Go re-marshals them through a typed struct (`composerDiffProvenance`, `host_composer.go:87–94`), so a server that doesn't know a field drops it.
- Keymap loader: an unknown **context** fails the whole file → defaults plus an error diagnostic (`IbudoKeymapLoader.swift:61–65, 260`). An unknown **action ID** is a per-binding `unknownActionID` diagnostic and the binding is skipped (`ShortcutResolution.swift:619`). The user's keymap uses no `ChangesPane` context, only `git.open_changes`.
- Outdated server: release/debug builds stamp `main.buildID` (`scripts/build-terminal-server.sh:96–98`). The app shows the `LocalServerStartupScreen` `.outdated` phase when the build differs, and the user **may keep** the old server (`TerminalServer/service.go:18–24, 127`).
- `RemoteHelpers/ibudo-remote` has no reference to the Changes pane (only English "changes" in comments/tests). Not affected.
- `justfile`: no references. `project.yml`: lists 23 IbudoTests files explicitly (lines 499–517, 552–555, 643, 661, 717, 848–851, 984–1017, 1052, 1288).

## 1. Rename map

### Naming rules

| Old | New | Notes |
|---|---|---|
| `ChangesPane*` | `DiffPane*` | No existing `DiffPane*` type. E.g. `ChangesPaneContext` → `DiffPaneContext`, `ChangesPaneRuntimeModel` → `DiffPaneRuntimeModel`, `ChangesPaneAction` → `DiffPaneAction` |
| `NativeChangesPane*` | `NativeDiffPane*` | |
| `NativeChanges*` (other) | `NativeDiff*` | `NativeDiffMutation`, `NativeDiffSelection`, `NativeDiffFileView`, `NativeDiffHostingView`, `NativeDiffMutationActivity` |
| `GitChangesDiff*` | `GitWorkingTreeDiff*` | Avoids `GitDiffDiffService`. The service diffs a `GitWorkingTreeSnapshot` and pairs naturally with `GitCapturedDiffService` |
| `GitChangesStatusIdentity`, `GitChangesPendingFileOperation`, `GitChangesFileAction(Operation)` | `GitWorkingTree…` | Same file and same owner as the service |
| `GitChangesPaneRefreshReceipt` | `GitDiffPaneRefreshReceipt` | Also enum cases `.changesPane(receipt)` → `.diffPane(receipt)` in `GitRepositoryWatchContracts.swift:221,235` |
| `GitOpenChangesTarget` | `GitOpenDiffTarget` | |
| `CapturedChanges*` (runtime) | `CapturedDiff*` | `CapturedDiffActivationReceipt`, `CapturedDiffUserReadIntent/Outcome/Result`, `CapturedDiffWaitError`. No collision with `CapturedDiffSource*` |
| `ChangesRuntimePaneBridge` | `DiffPaneRuntimeBridge` | **Collision**: private `DiffRuntimePaneBridge` already exists in the same file (`DiffRuntimeCoordinator.swift:772`) for the legacy model |
| `PaneKind.changes` | `PaneKind.diff` | raw value `"diff"` |
| `KeymapContext.changesPane = "ChangesPane"` | `.diffPane = "DiffPane"` | |
| `GitFocusedRepoPanelTab.changes` / `GitPanelTab.changes = "Changes"` | `.diff` / `.diff = "Diff"` | D1: the sidebar tab is renamed too. The `panel.tab` trace value becomes `"diff"` (`GitFocusedRepoRuntimeStore.swift:657`); `ForwardedGitRuntime.swift:193` follows |
| `GitPanelChangesList`, `GitPanelNativeChangesList`, `GitSidebarCapturedChangesList` | `GitPanelDiffList`, `GitPanelNativeDiffList`, `GitSidebarCapturedDiffList` | D1 |
| lowercase members | `changesContext` → `diffContext`, `changesPane*` → `diffPane*`, `openChanges*` → `openDiff*`, `createOrFocusChangesPane` → `createOrFocusDiffPane`, `changesModels` → `diffPaneModels`, `changesRuntimeDependencies` → `diffPaneRuntimeDependencies` | Mechanical via Xcode-free `sed` over Changes-pane identifiers only. `GitPanelView.diffContext` (a `GitFocusedRepoContext`) already exists; it's a separate struct, so there's no clash, but the writer must not touch it |
| `DiffDocument.changesPane` | `DiffDocument.diffPane` | In-process only |
| `DiffRendererRuntimeHandle.updateChangesPane` | `updateDiffPane` | Also the diagnostics allow-list string at `DiffRendererDiagnostics.swift:165` |

**Kept as is** (renaming would be wrong or confusing):
- Generic state: `hasStagedChanges`, `hasUnstagedChanges`, `metadataChanges`, `canDiscardChanges`, `waitForChanges`, `changes.wait`, `missing_staged_changes`, `no_eligible_changes`, `GitPanelHistoryStashModels` "Tracked changes", every "Revert … changes" string, etc.
- `IbudoDiffRuntime`, `DiffRuntimeCoordinator`, `DiffRenderer*`, `GitCapturedDiffService`: already "Diff".
- `ChangesPaneDisplayMode`, `ChangesPaneFileRailState`, `ChangesPaneRendererRestoreState` get renamed (`DiffPane…`), but their **Codable keys and raw values do not change**. None contains "changes".

### File renames (69 files: app, IbudoTests, SwiftPMTests, sidebar)

Test support types inside test files: `ChangesPaneRuntimeHarness` → `DiffPaneRuntimeHarness`, `ChangesTemporaryGitRepository` → `DiffPaneTemporaryGitRepository`, `ChangesGitFailure` → `WorkingTreeDiffGitFailure`, `CapturedChangesTemporaryGitRepository` → `CapturedDiffPaneTemporaryGitRepository` (**collision**: `CapturedDiffTemporaryGitRepository` already exists, private, in `GitCapturedDiffServiceSwiftPMTests.swift:224`). Then `Changes*Recorder` / `HostedChanges*` → `DiffPane*` / `HostedDiffPane*`, and test methods `test…ChangesPane…` → `test…DiffPane…`.

| Old path | New name |
|---|---|
| `Ibudo/Runtime/ChangesPaneProjectionBuilder.swift` | `DiffPaneProjectionBuilder.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeDependencies+Execution.swift` | `DiffPaneRuntimeDependencies+Execution.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeDependencies.swift` | `DiffPaneRuntimeDependencies.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeDiagnostics.swift` | `DiffPaneRuntimeDiagnostics.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeMappings.swift` | `DiffPaneRuntimeMappings.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeModel+AutomaticRefresh.swift` | `DiffPaneRuntimeModel+AutomaticRefresh.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeModel+BranchScope.swift` | `DiffPaneRuntimeModel+BranchScope.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeModel+CapturedRefresh.swift` | `DiffPaneRuntimeModel+CapturedRefresh.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeModel+Comments.swift` | `DiffPaneRuntimeModel+Comments.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeModel+FileActions.swift` | `DiffPaneRuntimeModel+FileActions.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeModel+FileDiffLoading.swift` | `DiffPaneRuntimeModel+FileDiffLoading.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeModel+NativeSupport.swift` | `DiffPaneRuntimeModel+NativeSupport.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeModel+NativeSupportComments.swift` | `DiffPaneRuntimeModel+NativeSupportComments.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeModel+NativeSupportConflicts.swift` | `DiffPaneRuntimeModel+NativeSupportConflicts.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeModel+NativeSupportMutations.swift` | `DiffPaneRuntimeModel+NativeSupportMutations.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeModel+ScopeHistory.swift` | `DiffPaneRuntimeModel+ScopeHistory.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeModel+Selection.swift` | `DiffPaneRuntimeModel+Selection.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeModel+SharedRefresh.swift` | `DiffPaneRuntimeModel+SharedRefresh.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeModel+StateSynchronization.swift` | `DiffPaneRuntimeModel+StateSynchronization.swift` |
| `Ibudo/Runtime/ChangesPaneRuntimeModel.swift` | `DiffPaneRuntimeModel.swift` |
| `Ibudo/Runtime/NativeChangesMutationActivity.swift` | `NativeDiffMutationActivity.swift` |
| `IbudoAppShell/Git/NativeChangesFileView.swift` | `NativeDiffFileView.swift` |
| `IbudoAppShell/Git/NativeChangesPaneConflicts.swift` | `NativeDiffPaneConflicts.swift` |
| `IbudoAppShell/Git/NativeChangesPanePresentation.swift` | `NativeDiffPanePresentation.swift` |
| `IbudoAppShell/Git/NativeChangesPaneReview.swift` | `NativeDiffPaneReview.swift` |
| `IbudoAppShell/Git/NativeChangesPaneSession.swift` | `NativeDiffPaneSession.swift` |
| `IbudoAppShell/Git/NativeChangesPaneStatistics.swift` | `NativeDiffPaneStatistics.swift` |
| `IbudoAppShell/Git/NativeChangesPaneSupport.swift` | `NativeDiffPaneSupport.swift` |
| `IbudoAppShell/Git/NativeChangesPaneView.swift` | `NativeDiffPaneView.swift` |
| `IbudoCommands/BuiltInChangesPaneActionDescriptors.swift` | `BuiltInDiffPaneActionDescriptors.swift` |
| `IbudoCommands/Git/ChangesPaneActionHandlers.swift` | `DiffPaneActionHandlers.swift` |
| `IbudoCore/Git/ChangesPaneContracts.swift` | `DiffPaneContracts.swift` |
| `IbudoCore/Git/ChangesPaneProjectionContracts.swift` | `DiffPaneProjectionContracts.swift` |
| `IbudoServices/Git/GitChangesDiffContracts.swift` | `GitWorkingTreeDiffContracts.swift` |
| `IbudoServices/Git/GitChangesDiffService.swift` | `GitWorkingTreeDiffService.swift` |
| `IbudoTests/CapturedChangesPaneRevalidationTests.swift` | `CapturedDiffPaneRevalidationTests.swift` |
| `IbudoTests/ChangesPaneDiffCommentRuntimeTests.swift` | `DiffPaneDiffCommentRuntimeTests.swift` |
| `IbudoTests/ChangesPaneHostedAppTests.swift` | `DiffPaneHostedAppTests.swift` |
| `IbudoTests/NativeChangesMutationActivityTests.swift` | `NativeDiffMutationActivityTests.swift` |
| `IbudoTests/NativeChangesPaneInteractionTests.swift` | `NativeDiffPaneInteractionTests.swift` |
| `IbudoTests/NativeChangesPaneSessionTests.swift` | `NativeDiffPaneSessionTests.swift` |
| `IbudoTests/NativeChangesPaneSupportTests.swift` | `NativeDiffPaneSupportTests.swift` |
| `IbudoTests/RuntimeLaunchBootstrapCapturedChangesPaneTests.swift` | `RuntimeLaunchBootstrapCapturedDiffPaneTests.swift` |
| `IbudoTests/RuntimeLaunchBootstrapChangesPaneCompositionTests.swift` | `RuntimeLaunchBootstrapDiffPaneCompositionTests.swift` |
| `IbudoTests/RuntimeLaunchBootstrapChangesPaneTestSupport.swift` | `RuntimeLaunchBootstrapDiffPaneTestSupport.swift` |
| `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests+Diagnostics.swift` | `RuntimeLaunchBootstrapDiffPaneTests+Diagnostics.swift` |
| `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests+ExecutionStartup.swift` | `RuntimeLaunchBootstrapDiffPaneTests+ExecutionStartup.swift` |
| `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests+InteractionRecovery.swift` | `RuntimeLaunchBootstrapDiffPaneTests+InteractionRecovery.swift` |
| `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests+Loading.swift` | `RuntimeLaunchBootstrapDiffPaneTests+Loading.swift` |
| `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests+ManualRevalidation.swift` | `RuntimeLaunchBootstrapDiffPaneTests+ManualRevalidation.swift` |
| `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests+Polling.swift` | `RuntimeLaunchBootstrapDiffPaneTests+Polling.swift` |
| `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests+Recovery.swift` | `RuntimeLaunchBootstrapDiffPaneTests+Recovery.swift` |
| `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests+SharedRefresh.swift` | `RuntimeLaunchBootstrapDiffPaneTests+SharedRefresh.swift` |
| `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests+StateSynchronization.swift` | `RuntimeLaunchBootstrapDiffPaneTests+StateSynchronization.swift` |
| `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests.swift` | `RuntimeLaunchBootstrapDiffPaneTests.swift` |
| `IbudoTests/RuntimeLaunchBootstrapGitChangesIdentityTests.swift` | `RuntimeLaunchBootstrapDiffPaneIdentityTests.swift` |
| `IbudoTests/RuntimeLaunchBootstrapGitContextTests+CapturedChanges.swift` | `RuntimeLaunchBootstrapGitContextTests+CapturedDiff.swift` |
| `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests+Changes.swift` | `RuntimeLaunchBootstrapSessionRestoreTests+DiffPane.swift` |
| `SwiftPMTests/IbudoCommandsSwiftPMTests/ChangesPaneActionSwiftPMTests.swift` | `DiffPaneActionSwiftPMTests.swift` |
| `SwiftPMTests/IbudoCoreSwiftPMTests/ChangesPaneContractSwiftPMTests.swift` | `DiffPaneContractSwiftPMTests.swift` |
| `SwiftPMTests/IbudoCoreSwiftPMTests/ChangesPaneProjectionSwiftPMTests.swift` | `DiffPaneProjectionSwiftPMTests.swift` |
| `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+ChangesPane.swift` | `WorkspaceTabStoreSwiftPMTests+DiffPane.swift` |
| `SwiftPMTests/IbudoServicesSwiftPMTests/GitChangesDiffServiceRegressionSwiftPMTests.swift` | `GitWorkingTreeDiffServiceRegressionSwiftPMTests.swift` |
| `SwiftPMTests/IbudoServicesSwiftPMTests/GitChangesDiffServiceSwiftPMTests.swift` | `GitWorkingTreeDiffServiceSwiftPMTests.swift` |
| `SwiftPMTests/IbudoServicesSwiftPMTests/GitChangesDiffServiceUncommittedSwiftPMTests.swift` | `GitWorkingTreeDiffServiceUncommittedSwiftPMTests.swift` |

Sidebar files (D1):

| Old path | New name |
|---|---|
| `IbudoAppShell/Git/GitPanelChangesList.swift` | `GitPanelDiffList.swift` |
| `IbudoAppShell/Git/GitPanelNativeChangesList.swift` | `GitPanelNativeDiffList.swift` |
| `IbudoAppShell/Git/GitSidebarCapturedChangesList.swift` | `GitSidebarCapturedDiffList.swift` |
| `IbudoAppShell/Git/GitChangesPresentation.swift` | `GitSidebarFilePresentation.swift` (contains only `GitSidebar*` types) |

### UI strings

| Where | Old | New |
|---|---|---|
| `NativeChangesPaneSession.swift:46`, `DiffRuntimeComposition.swift:17`, `ChangesPaneRuntimeModel+NativeSupport.swift:20`, `WorkspaceTabModels.swift:109` | "Changes" (pane title / no-repo folder) | "Diff" |
| `WorkspaceTabStore+PaneCreation.swift:435` | "Changes \(n)" | "Diff \(n)" |
| `DiffRuntimeCoordinator.swift:466,477,530,783,789,842,846,876` | "The Changes action…", "Preparing Changes…", "Changes renderer is unavailable.", "Changes Unavailable" | "The Diff action…", "Preparing Diff…", "Diff renderer is unavailable.", "Diff Unavailable" |
| `DiffRuntimeComposition.swift:14,158,159` | "…Git Changes workflow…", "Changes renderer entered/recovered…" | "…Git Diff workflow…", "Diff renderer…" |
| `GitRuntimeCoordinator.swift:306,312,449,455,739`, `RuntimeLaunchComposition.swift:156`, `ForwardedGitRuntime.swift:106` | "Changes pane could not be opened.", "The Changes pane is no longer available." | "Diff pane…" |
| `GitRuntimeComposition.swift:98,408,420` | "Remote Changes connection recovered.", "A Changes pane file action/refresh failed." | "Remote Diff connection…", "A Diff pane…" |
| `ChangesPaneRuntimeModel*.swift` (`:118,231,270,558`), `NativeChangesPaneSession.swift:341` | "Changes could not be refreshed.", "Changes are refreshing." | "The diff could not be refreshed.", "The diff is refreshing." |
| `…+NativeSupport.swift:120,223`, `…+NativeSupportMutations.swift:23` | "The changes pane is unavailable." etc. | "The Diff pane…" |
| `NativeChangesPaneView.swift:58,190–194` | "Could not update changes", "Loading changes…", "Changes are unavailable", "Could not load changes", "Changes could not be displayed" | "…diff" equivalents ("Loading diff…", "Diff is unavailable", …) |
| `ChangesPaneActionHandlers.swift:85,94,100,123,144` | "Changes actions must…", "No focused Changes pane…" | "Diff pane actions…", "No focused Diff pane…" |
| `BuiltInChangesPaneActionDescriptors.swift:10` | "Refresh Changes" | "Refresh Diff" |
| `BuiltInGitActionDescriptors.swift:12` | "Open Changes Pane" | "Open Diff Pane" |
| `GitPanelModels.swift:231,286` | "Open Changes" | "Open Diff" |
| `GitPanelLatestCommit.swift:27` | "Open commit diff in a Changes pane" | "Open commit in a Diff pane" |
| `SessionRestoreRowDecoder.swift:324` | "Changes pane payload is missing…" | "Diff pane payload is missing…" |

Kept: "Show Uncommitted Changes" (it means uncommitted changes, not the pane), "Select Changed File", "Previous/Next Changed File", "Previous/Next Change Hunk", "Toggle Changed Files", "No changes", "No uncommitted changes", "There are no changes in this view.", "Revert changes?".

Sidebar strings (D1), `GitPanelTransientState.swift`:

| Line | Old | New |
|---|---|---|
| 26 | tab "Changes" | "Diff" |
| 188 | "Loading changes…" | "Loading diff…" |
| 193 | "Changes refresh failed. Showing cached data." | "Diff refresh failed. Showing cached data." |
| 194 | "Changes unavailable." | "Diff unavailable." |

The file-list empty states ("No changes", "No uncommitted changes") and "Revert changes?" stay, because they describe changes, not the tab.

## 2. ID map

No aliases for old IDs.

| Old | New |
|---|---|
| `git.open_changes` | `git.open_diff_pane` |
| `git.open_captured_changes` (activity action ID, `GitRuntimeCoordinator.swift:451`; missed by the first inventory) | `git.open_captured_diff_pane` |
| `git.changes.refresh`, `.select_file`, `.scope_uncommitted`, `.toggle_file_rail`, `.stage_selected_file`, `.unstage_selected_file`, `.previous_file`, `.next_file`, `.previous_hunk`, `.next_hunk` | `git.diff_pane.<same suffix>` |
| keymap context `ChangesPane` | `DiffPane` |
| trace/activity events `git.changes_pane.{capture_succeeded, capture_unavailable, capture_failed, open.unavailable, open.failed, connection_recovered, file_action.*, refresh.failed}` and the dynamic `git.changes_pane.\(phase)` (`GitRuntimeComposition.swift:266,490`) | `git.diff_pane.*` |
| trace attributes `changes_pane.id`, `changes_pane.receipts`, `changes_pane.refresh`, `changes_pane.shared_status`, scope `changes_pane_runtime` | `diff_pane.*`, `diff_pane_runtime` |
| `surface: "changes_pane"` (`NativeChangesMutationActivity.swift:50`, `GitRuntimeComposition.swift:321`) | `"diff_pane"` |
| trace `pane.kind = "changes"` (`NativeChangesMutationActivity.swift:69`) | use `PaneKind.diff.rawValue` |
| diagnostic codes `git_changes_*` (28), `changes_action_off_main_thread`, `changes_action_unavailable`, `changes_context_update_{missing,duplicate}`, `changes_focus_{missing,rejected}`, `missing_changes_context`, `missing_changes_pane_runtime`, `missing_focused_changes_pane`, `invalid_changes_file_path` | `git_diff_*`, `diff_action_*`, `diff_context_update_*`, `diff_focus_*`, `missing_diff_context`, `missing_diff_pane_runtime`, `missing_focused_diff_pane`, `invalid_diff_file_path` |
| runtime IDs `changes-document:<id>`, `changes:<id>`, `changes-mutation:<id>`, `changes-pane` (projection sourceKey), `native-changes-pane` | `diff-document:`, `diff:`, `diff-mutation:`, `diff-pane`, `native-diff-pane` |
| accessibility IDs `changes.native.content`, `changes.diff`, `changes.retry`, `changes.branch.{refs,search,compare_directly}` | `diff.native.content`, `diff.document`, `diff.retry`, `diff.branch.*` |
| composer document key `git-changes:uncommitted` | `git-diff:uncommitted`; add the old key to `legacyUncommittedSourceKeys` (`ComposerSourceCommentContracts.swift:99`) |

Old activity rows keep their old event types and codes (history). Nothing matches on them except the activity display, which only formats them.

`Ibudo/schemas/keymap.schema.json` is regenerated with `just keymap-schema-generate` (`Tools/IbudoKeymapSchemaTool`), never hand-edited.

## 3. Migration

Approach: **decode-alias in the app, no SQL migration.** Every store that holds the old values is rewritten on the next normal save, so the alias only has to bridge one launch. A Go v16 storage migration would also need a JSON rewrite inside SQLite, would cover only the server DB (not the app-side view-state file), and would force a server restart. Not worth it.

| Persisted value | Store | Migration | Proof test |
|---|---|---|---|
| `session_pane_tabs.kind = "changes"` and `payload.kind = "changes"` | server DB | `SessionRestoreRowDecoder.decodePanes` maps legacy `"changes"` → `"diff"` on both sides before the `pane_kind_mismatch` / `PaneKind(rawValue:)` checks, through one `PaneKind(persistedRawValue:)` helper in `PaneContracts.swift`. The next session capture writes `"diff"` (whole-snapshot replace) | `SessionRestorePlannerTests+PaneContexts`: new `testPlannerRestoresLegacyChangesPaneRowAsDiffPane`. A row with `kind:"changes"` and a payload with `changesContext` restores as `.diff` with an equal `DiffPaneContext` and no warnings |
| `payload.changesContext` | server DB | `SessionPanePayloadV1` decodes `diffContext`, falling back to `changesContext`, through the existing empty-object guard. It encodes only `diffContext` | same test, plus an encode assertion that the re-encoded payload has `diffContext` and no `changesContext` |
| view-state JSON key `changes` (and the `"changesContext"` overlay key) | app file `session-view-state/<hex>.json` | custom `SessionViewState.init(from:)`: `diff` ?? `changes`. The overlay reads and writes `diffContext` in the payload JSON. The `version` stays at 1 (a bump would discard the file) | `IbudoUnitTests` (where `SessionViewStateRows.swift` is compiled, `project.yml:791`): decoding a v1 file with `changes` restores the selected file, display mode and rail on a legacy `"changes"` row |
| `activity_events.pane_kind = "changes"` | server DB | Read through the same `PaneKind(persistedRawValue:)` at `ActivityEventStore.swift:408` and `ServerActivityService+Record.swift:73`. Old rows stay as they are | SwiftPM `IbudoStorageSwiftPMTests`: a legacy activity row reads back with `paneKind == .diff` |
| composer `diffProvenance.changesContext` | server **memory** (survives an app relaunch while the server keeps running) | `ComposerDiffProvenance.init(from:)` falls back to `changesContext`, like the existing legacy sourceKey alias | `ComposerDiffSelectionSwiftPMTests`: a legacy key decodes into `diffContext` |
| composer sourceKey `git-changes:uncommitted` | server memory | add it to `legacyUncommittedSourceKeys` | extend the existing parameterised test at `ComposerDiffSelectionSwiftPMTests.swift:148` |
| `GitFocusedRepoPanelTab` / `GitPanelTab` | not persisted (only the trace attribute `panel.tab`, now `"diff"`) | none | — |
| pane `generatedTitle` "Changes N" | server DB payload | Not migrated. It shows only for a pane that has no context, because `diffDefaultTitle` (repo basename) wins otherwise | — |

The end-to-end hosted check stays the existing `RuntimeLaunchBootstrapSessionRestoreTests+Changes` → `+DiffPane`, with its fixture switched to a legacy `"changes"` row so it proves a real restore.

## 4. Go / wire / remote helper

Go changes:
- `host_activity_owner.go:92`: replace `"changes"` with `"diff"` in the pane-kind allow-list. Accepting both isn't needed: only the matching app talks to a matching server.
- `host_composer.go:92`: `ChangesContext composerJSONObject \`json:"changesContext,omitempty"\`` → `DiffContext … \`json:"diffContext,omitempty"\``.
- `host_composer_test.go:18` and `testdata/composer-location-wire.json`: `"sourceKey":"changes"` is arbitrary fixture text, so rename it to `"diff"` for consistency. Add one fixture case carrying `diffContext` so the Go↔Swift wire test (`ServerComposerServiceTests.swift:43` reads the same file) pins the new field.
- Leave `changes.wait` alone.

Wire impact: yes, the app↔server wire changes (pane kind on activity appends, the composer field). `protocolVersion` stays at 3, because the change is not structural. The changed sources change `SERVER_FINGERPRINT` → `main.buildID`, so the app shows the existing `.outdated` startup screen. If the user chooses to keep the old server until restart: Diff-pane activity appends are rejected (that activity is lost), and composer comments made from a Diff pane lose `diffContext` (they still show text and lines). Nothing persisted is corrupted. **Recommendation: restart the server when prompted** (see D2). Per the memory note, a server restart kills all PTYs and SSH, so warn the user.

Remote helper (`RemoteHelpers/ibudo-remote`): untouched. It runs git for the pane but carries no pane kind or IDs. SSH hosts need no redeploy.

Forwarded peers (two Macs): a new viewer reads an old owner's `"changes"` rows through the alias (fine). An **old** viewer reading a new owner's rows prunes `"diff"` panes as unknown, but only in its view; the owner's DB is untouched. Upgrade both Macs. Single user, no downgrades: accepted.

## 5. Docs

Historical `docs/plans`, `docs/specs`, `docs/research`, `docs/spikes`, `docs/reports`, checkpoints: unchanged.

Living docs to update (IDs, context, pane name):
- `docs/keymaps.md` (check for context and action lists)
- `docs/architecture-decisions/08-git-and-changes-architecture.md`: content only. Keep the file name, since the ADR is referenced by number
- `docs/architecture-decisions/01, 03, 05, 12, 14, 15, 16, 23` (each mentions the Changes pane, `git.open_changes` or `ChangesPane`)
- `docs/ibudo-architecture.md`, `docs/ibudo-surfaces.md`, `docs/ibudo-decisions.md`

Not updated: `docs/ibudo-research-notes.md`, `docs/T_260529_131630_ocr(1).md` (research and OCR archives), `docs/architecture-decisions/06`, `32` (passing mentions only; update only if they name an ID).

## 6. Order and verification

Each commit builds and passes its suites. Prefix `refactor(git)` / `feat(git)`, body `Refs IBD-361`.

1. **`refactor(git): rename changes pane ids and persisted keys to diff`**
   - `PaneKind.diff` and `PaneKind(persistedRawValue:)`, `KeymapContext.diffPane`.
   - All action IDs, events, codes, accessibility and runtime IDs (§2).
   - Payload, view-state, activity and composer aliases with their tests (§3).
   - Go allow-list, composer field and fixture.
   - Regenerate the keymap schema.
   - Tests that assert old IDs are updated in the same commit.
2. **`refactor(git): rename changes pane types and files to diff`**
   - Purely mechanical: types, members, files (§1) via `git mv` and a scripted `sed` whose old→new pairs are listed in the commit.
   - Update `project.yml` file entries, then `just generate`.
   - No behaviour change.
3. **`feat(git): call the changes pane diff in the ui`**: the UI strings (§1).
4. **`docs(git): update living docs for the diff pane`**

Verification after each commit:
- `just swiftpm-test`
- `just unit-test`
- `just component-test`
- `just terminal-server-test` (commit 1)
- `just keymap-schema-test` (commit 1)
- `swiftlint lint --no-cache --only-rule file_length` (renames don't change line counts; `sed` may add a few characters per line but no lines)

After commit 2, also:
- `just integration-test`, because hosted Changes tests are renamed (`ChangesPaneHostedAppTests`, `RuntimeLaunchBootstrapChangesPaneTests*`)
- final grep gate: `grep -rnE 'ChangesPane|NativeChanges|GitChangesDiff|ChangesList|GitPanelTab\.changes|git\.open_changes|git\.changes\.|changes_pane|git_changes_|changesContext' --include='*.swift' --include='*.go' --include='*.json' . ':!docs'` returns only the deliberate legacy aliases

Live check on the user's install, after the user restarts the server:
- An existing saved Changes pane restores as a "Diff" pane with its selected file.
- `<leader> p c` (bound to `git.open_diff_pane`) opens it.
- The activity log shows a stage action from the pane.

## 7. User keymap

`/Users/asyl/.config/home-manager/dots/ibudo/keymap.jsonc:66` (not edited):

```jsonc
        "<leader> p c": "git.open_diff_pane",
```

Optionally rebind to `"<leader> p d"`. If the user later adds Diff-pane bindings, the context is `"DiffPane"` and the actions are `git.diff_pane.*`. Until the line is updated, the app reports one `unknownActionID` keymap warning and that binding is skipped. The rest of the file still loads.

## Decisions (approved)

- **D1. Sidebar tab: renamed.** "Changes" becomes "Diff": `GitPanelTab.diff`, `GitFocusedRepoPanelTab.diff`, `panel.tab = "diff"`, `GitPanelDiffList`, `GitPanelNativeDiffList`, `GitSidebarCapturedDiffList`, `GitSidebarFilePresentation.swift`, and the sidebar strings above. The scope menu lives in this tab. Nothing about the tab is persisted.
- **D2. Wire: renamed.** `"diff"` in the Go allow-list and `diffContext` in the composer. We rely on the outdated-server screen; no tolerance for old names on the wire.
- **D3. Titles kept.** "Show Uncommitted Changes" and the "Changed File" / "Change Hunk" titles stay.
- **ID change.** The open command is `git.open_diff_pane` and the activity ID is `git.open_captured_diff_pane`. The planned `git.diff` action family became `git.diff_pane.*` (IBD-376).
