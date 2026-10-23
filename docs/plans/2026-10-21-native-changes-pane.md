# Native changes pane implementation plan

This document records the implementation and verification history. The temporary isolated app target, recipes and IPC customization were removed before opening the PR. Use the standard `just build-debug-app` workflow for the final implementation.

**Goal:** Render the Changes pane with native macOS controls while preserving local and managed SSH repository behavior.

**Architecture:** Keep `ChangesPaneRuntimeModel` as the owner of acquisition, captured sources, mutation authority and comments. Replace its production `DiffRendererRuntimeSession` with an AppShell session that reuses the sidebar's native diff text view. Preserve the handle's lifecycle and focus boundary.

**Tech Stack:** Swift, AppKit, SwiftUI, XCTest, Git, managed OpenSSH.

**Source Spec:** Existing Changes pane contracts in `IbudoCore/Git`, renderer contracts in `IbudoCore/Diff`, and the requested native migration.

## Ownership and sequence

1. Add an isolated debug app target and just recipes. Give the app a separate product, bundle ID, storage namespace, local-control endpoint and stable DerivedData directory. Existing apps and configuration must remain undisturbed. Verify built metadata and running process paths.
2. Add `NativeChangesPaneSessionFactory` and cohesive native session/view/comment files under `IbudoAppShell/Git`. Reuse `GitSidebarDiffText`; preserve lazy file loading, opaque file actions, source modes, file rail filtering, selection/navigation, restore hints, pending/failure presentation and bounded fallback content. Comment success must follow the model's acknowledgement. Test native view presence, activation/replacement, restoration and teardown.
3. Switch `DiffRuntimeComposition` production construction to the native factory. Preserve injected factories. Update architecture statements and add focused composition coverage.
4. Verify with disposable local and remote repositories. Open remote repositories through the saved managed SSH profile `mini`; check refresh, staged/unstaged views, file navigation, comments and mutations against Git readback. Use only task-owned fixture files for mutations. Inspect the actual isolated debug UI.
5. Have a quality reviewer inspect the completed implementation; resolve correctness findings and repeat affected checks.

## Verification

- Generate the Xcode project after new source membership or targets change.
- Build the isolated debug app using its just recipe.
- Run focused native session and existing changes runtime/component tests with code coverage disabled and serial execution, using the isolated stable DerivedData path.
- Run `swiftlint lint --no-cache --only-rule file_length` across the repository. Warning findings are accepted; error findings block completion.
- Record actual local and managed SSH UI observations and any unverified behavior. A successful shell SSH connection alone does not prove managed connection behavior.
- Review the final diff. Do not commit without an explicit request.

## Replan conditions

If reusing sidebar views requires reconstructing captured source identities, bypassing native mutation authority or eagerly laying out unbounded diff data, adapt the renderer boundary instead. Do not duplicate repository services or broaden the task to unrelated sidebar behavior. The later approved web renderer removal retires transport-specific tests and migrates meaningful lifecycle and workflow coverage to native sessions.

## Initial implementation evidence — 2026-10-21

Implemented on `feat/native-changes-pane` in the dedicated worktree, based on `main` at `338ac52`. No project commit was made.

The production renderer now uses SwiftUI and AppKit text views. Repository acquisition, captured source ownership, mutation validation and comment acknowledgement remain in the existing runtime model. The renderer supports staged/unstaged sources, lazy file loading, file filtering, text selection, comments, restoration, syntax highlighting and bounded fallback content. Documents with more than 20 files use single-file navigation.

Verification used a separate `IbudoNativeChangesDebug` target with its own bundle ID, storage namespace, local-control endpoint and stable DerivedData directory. This temporary setup was removed before opening the PR. The normal app and other debug products were not restarted.

### Automated checks

- `just native-changes-build`: passed.
- Focused component tests, serial and with coverage disabled: 223 passed, zero failures.
  - NativeChangesPaneSessionTests: 11.
  - GitSidebarDiffTextViewTests: 14.
  - RuntimeLaunchBootstrapSessionRestoreTests: 29.
  - LocalControlEndpointTests: 106.
  - RuntimeLaunchBootstrapChangesPaneTests: 46.
  - ChangesPaneDiffCommentRuntimeTests: 17.
- Repository `swiftlint lint --no-cache --only-rule file_length`: passed with 67 warnings and zero errors across 1,484 files.
- `git diff --check`: passed.
- The quality reviewer reported no remaining confirmed shipping blockers after the navigation, hydration and selection fixes.

Fresh isolated component builds exposed two existing unconditional app-module imports in SSH test files. These imports now use the same component-target guard as neighboring tests; runtime code in those areas was unchanged.

### Runtime checks

Used task-owned repositories at `~/Documents/ibudo-native-changes-fixture` on the local Mac and on `mini`. The remote repository was opened through the isolated app's managed SSH connection named `mini`.

- Native accessibility hosts and selectable text views appeared for both local and managed remote Changes panes.
- Staged and unstaged diffs rendered modifications, deletion, staged rename metadata, binary fallback and long Unicode text. Visual inspection confirmed syntax colors, line numbers and wrapping.
- Staging and unstaging the fixture's Unicode file worked through both local and remote panes. Independent Git readback confirmed the remote action affected only the remote fixture. Both fixture repositories were returned to their original staged/unstaged state.
- Refresh after mutation reloaded visible content without leaving loading placeholders.
- File-list visibility, filtering and file selection worked locally.
- Selecting native diff text, opening the inline comment editor and saving produced a saved comment; focus and text selection returned to the diff.
- Relaunching only the isolated build restored the Changes panes. The remote pane retained its captured repository root even when its restored terminal was at the remote home directory.
- Captured local stash and commit sources opened as native diffs without stage/unstage controls.

The full test suite was not run. Cross-hunk restoration and documents over 20 files have focused automated coverage; they were not exhaustively exercised by manual interaction. The isolated app and fixture repositories remain available for inspection. Build and test logs are in the ignored `.build/native-changes-evidence/` directory.

## Corrected scope: sidebar Changes parity

The user clarified that the pane must copy the Git sidebar's **Changes view and toolbars**, feature for feature. History/Stash/PR navigation, branch/network controls and the commit box are excluded. The initial native renderer did not meet this contract despite passing its focused checks.

Reuse the existing sidebar presentation components. Keep captured pane ownership and remote execution binding in `ChangesPaneRuntimeModel`; the focused sidebar provider cannot safely operate a pane after focus moves elsewhere.

Required parity:

- Left mode menu with staged and unstaged counts.
- Right toolbar with refresh, stage/unstage all, revert all, expand/collapse all, viewed/unviewed all and file-tree visibility.
- File headers with checkbox, status badge, stats, viewed marker, revert action, file menu and context menu.
- Hierarchical file tree, folder expansion, filter, selection, stats and viewed markers.
- Context expansion, complete-source syntax, hunk stage/unstage, gutter/text selection and comment editing.
- File-scoped pinned headers and identical large-diff navigation.
- Preview/copy actions for local and managed remote files. Finder and external application actions remain local-only, as in the sidebar.
- Captured commit/stash comparisons remain read-only because they do not represent mutable working-tree/index changes.

Verification must compare the two actual views and exercise mutations against task-owned local and `mini` fixtures. Passing renderer tests alone is insufficient evidence of parity.

## Changes parity verification — 2026-10-21

The pane now shares `GitSidebarDiffToolbar`, file headers/sections, hierarchical navigator, large-diff navigation and expandable native diff/comment presentation with the sidebar. A captured-provider adapter keeps reads and mutations bound to the pane's repository. Displayed collapsed files prepare through existing load intents so their viewed controls behave like the sidebar; preparation is bounded to 20 files or the selected file.

The quality reviewer found two authority issues, both fixed and covered: stale revert confirmations cannot act after refresh, and remote Preview uses the accepted replacement SSH source while preserving captured repository provenance. Controlled regression coverage also confirms bulk viewed marking survives lazy hydration and empty panes do not report statistics failures.

### Automated evidence

- Isolated `just native-changes-build`: passed after the final source changes.
- 180 distinct focused component tests passed across the parity run and affected-suite reruns: native session 15, native support 4, changes comments 20, remote comments 4, sidebar comments 7, sidebar state 20, sidebar text 14, sidebar syntax 6, captured changes 15, changes bootstrap 46, session restore 29.
- The bulk-viewed hydration test was observed failing before its fix, then passing.
- Repository file-length lint: exit 0, 67 warnings, zero errors across 1,493 files.
- Final source review: no remaining confirmed blockers. Full suite was not run.

### Local and managed SSH evidence

Task-owned parity repositories on this Mac and `mini` use the same path, `~/Documents/ibudo-native-changes-parity-fixture`, with separate staged/unstaged hunks, a rename, a revert fixture and nested Unicode file.

- Visually compared the native pane and sidebar together: matching left source menu, right action toolbar, file headers, stats and status markers.
- Both local and managed remote panes expanded context, staged only the selected hunk, marked all files viewed, and saved comments using the shared popover. Local comment editing retained Command-A ownership.
- Stage all and Unstage all worked locally and remotely. Git readback confirmed the expected index and worktree states; remote operations did not alter the local fixture.
- Local file revert and remote Revert all worked. Remote Revert all retained staged changes, removed only the fixture's untracked file and cleared unstaged changes.
- Remote Open Preview displayed the Unicode file through `SSH mini`; its file menu correctly omitted Finder/external-app actions.
- File-tree hierarchy and context expansion were observed in the actual app. Recovery after replacing the source SSH pane and large-file-list bounds have automated coverage; those paths were not exhaustively exercised manually.
- Final relaunch confirmed clean panes have no statistics error, collapsed remote files can be marked viewed without expansion, and tree filtering works. The restored SSH pane initially needed Retry while its connection became ready; retry recovered the captured repository even though its terminal restored at the home directory.
- Both parity fixtures were returned to their original staged/unstaged states after verification.

The isolated app and fixtures remain available for inspection. No project commit was made. Evidence logs are under the ignored `.build/native-changes-evidence/` directory.

## Counts failure and gate audit — 2026-10-22

The reported warning was reproduced in the isolated app after restoring a local Changes pane before sidebar discovery. The repository and file data existed. Temporary runtime probes showed a current identity, accepted snapshot, ready phase and `resolveNativeExecution == nil`. The local binding path required an already-discovered service bundle and returned the original dependencies when none existed. Legacy file loading still worked, but native statistics threw `CancellationError`; the renderer displayed that cancellation as a statistics failure and retained the failed request identity. Restarting reproduced the same condition, so clearing state was not a fix.

The captured execution runtime now creates a local bundle directly from the captured repository identity, using the existing shared store and operation queue. Remote resolution retains its connection and repository checks.

The audit also corrected related lifecycle gates:

- Native providers become available only after the matching snapshot is accepted. Automatic refresh clears its applying flag before publishing accepted support, so controls do not retain a transient disabled state.
- File preparation, restored selection, context and syntax reads wait for readable support. Requests rejected before readiness are not permanently coalesced.
- Cancellation clears the statistics request identity without displaying a failure. Actual failures expose a Retry action; available file statistics prevent a misleading missing-count warning.
- Failed review-validation reads preserve viewed marks until content can be compared successfully.
- Identity, repository, execution-currentness and stale-confirmation mutation guards remain enforced.

### Verification

- Observed the restored-local regression fail before the binding fix; observed statistics cancellation, premature reads and review-mark regressions fail before their fixes.
- 158 distinct affected component tests passed across the combined run and focused remote-comment rerun: native session 18, native support 7, execution runtime 20, execution recovery 8, changes comments 20, remote comments 4, syntax 6, changes bootstrap 46, restore 29. Two test fixtures were updated to model accepted snapshots and production operation binding correctly.
- Isolated `just native-changes-build` passed. Final file-length lint and diff whitespace checks passed. Temporary probes were removed. The quality reviewer found no remaining correctness blockers; the full suite was not run.
- Relaunched only `IbudoNativeChangesDebug.app` with the local Changes pane selected and the sidebar closed. Counts and mutation controls were immediately available without sidebar discovery or manual refresh.
- Staged and unstaged the Unicode fixture through local and managed `mini` panes. Independent Git readback confirmed each action affected only its intended repository.
- In each repository, replaced the untracked Unicode file with a different path and changed a tracked line without changing its length. Automatic refresh displayed the new files and content with correct counts (local replacement +2/−0, remote +3/−0), syntax, enabled controls and no counts warning. Additional context loaded in both panes. Remote staging after automatic refresh was confirmed by index readback.
- Both fixture repositories were restored to their original staged/unstaged state. The isolated app remains open for inspection. No project commit was made.

Evidence logs: `.build/native-changes-evidence/counts-runtime-trace.log`, `counts-local-red.log`, `counts-ui-red.log`, `counts-model-red.log`, `counts-green.log`, `counts-remote-comments-green.log`, `counts-debug-build.log`, and `counts-file-length.log`.

## Reopen startup state — 2026-10-22

The screenshot at 17:47:37 Lagos matches a restored managed-SSH pane requesting changes before its source connection finished startup. At 16:47:37.358Z the shared refresh returned `git_execution_unavailable`; the pane published failure. SSH became ready at 16:47:38.067Z, but the pane did not recover until the five-second watcher at 16:47:42.648Z. Repository data existed; execution readiness was being classified as an actual read failure. Session persistence stores repository identity and view settings, not the previous diff contents, so reopening still needs a fresh read. Restarting reproduced this normal lifecycle; state cleanup would not correct it.

Working-tree Changes panes now recognize unavailable execution only while their exact captured SSH source is starting. They retain Loading (or existing content with Refreshing) without an error banner. The existing SSH startup progress callback requests a fresh acquisition as soon as startup settles, including failed startup so actual errors still become visible. Request generations reject late pre-readiness results. Mutations, unrelated Git failures, closed panes and mismatched endpoints are not hidden. Direct-model visibility and hidden-to-visible recovery are covered. Captured commit/stash behavior is unchanged.

### Verification

- Observed the direct unavailable regression fail before the fix. Six new regressions cover loading, retained content, actual errors, stopped startup, late results, duplicate settlement and visibility recovery.
- Final focused component run passed all 118 tests, with coverage disabled and serial execution. Isolated debug build passed. Repository file-length lint passed with 67 warnings and zero serious violations across 1,494 files; diff whitespace check passed. Quality review found no remaining blockers. Full suite was not run.
- Restarted only `IbudoNativeChangesDebug.app` three times with the managed `mini` Changes pane selected and once with the local pane selected, sidebar closed throughout. UI observations showed preparation followed by loaded files, counts and enabled controls, without a Retry banner. The brief Loading interval was confirmed by the runtime waiting diagnostic and model regression; UI snapshots mostly landed after readiness.
- All three remote runs recorded `git_changes_execution_starting`, then requested refresh 1 ms after SSH Ready. Completed refresh followed Ready by 197 ms, 155 ms and 283 ms respectively. Across all four restarts, zero Changes-pane failure events were recorded. Local restored acquisition also succeeded without sidebar discovery.
- No fixture contents changed in this verification. The isolated app remains open. No project commit was made.

Evidence: `.build/native-changes-evidence/startup-before.json`, `startup-after.json`, `startup-red.log`, `startup-green.log`, `startup-debug-build.log`, and `startup-file-length.log`.

## Translucency and retained refresh content — 2026-10-22

The native pane's opaque root fill hid the existing translucent window background. Removing that fill lets the pane use the same underlying glass treatment as the sidebar. File headers and diff text retain their shared sidebar styling.

Refresh no longer inserts a `Refreshing changes` status row. Initial loading, pending mutations and actual failures keep their existing feedback. Manual refresh previously rendered metadata with unloaded placeholders before replacing expanded file content. It now acquires replacements for previously loaded files in the same source mode before publishing the new document. New paths remain lazy. Failed reads preserve the old document, cancelled/superseded reads cannot publish, and comment context growth is respected during acquisition.

The delayed-read regression was observed failing before the fix. Existing comment and aggregate-statistics fixtures were updated to complete retained-file acquisition before expecting render acknowledgement; they still verify lazy loading for new files, mutation authority and current-generation request acceptance.

Live verification also exposed context-control rows disappearing during refresh: losing execution support switched the expandable diff to a bare text subtree. A sanitized presentation cache now keeps the expandable subtree mounted across same-source generations. It retains context and comments for display, but uses an unavailable provider and cannot mutate, load context or create comment sessions. Current support remains the sole action authority; source/repository/document changes and release clear the cache. The mounted-view regression confirms the text view survives refresh and acceptance without retaining callbacks.

### Verification

- 101 distinct affected component tests passed: changes bootstrap 55, native session 19, native support 7, comments 20. The final presentation change was checked by rerunning all 26 session/support tests after the 100-test model/comment run. Coverage disabled, serial Xcode execution; full suite not run.
- Final isolated debug build passed. File-length lint passed with 67 warnings, zero serious violations across 1,495 files. Diff whitespace check passed. Quality reviewer found no remaining blockers.
- Compared native pane and sidebar backgrounds side by side in the app after removing the opaque fill. Their empty backgrounds now match; shared diff/text styling remains intact.
- Final app verification with sidebar closed: expanded `nested/Parity.swift` in managed `mini` and local Changes panes, then manually refreshed. Accessibility snapshots retained the same diff text and context-control rows without a refresh banner or loading placeholders. The runtime trace confirmed both remote manual refreshes succeeded in about 203–204 ms and local refresh succeeded in 104 ms, with zero pane failure events in the final verification interval.
- The earlier in-flight UI capture showed context-control rows disappearing; the final mounted-view regression and final app snapshots verify their retention. Window screenshot capture became blank near the end; final interaction checks used the actual app's accessibility tree, while background appearance had already been visually compared.
- No fixture files changed. The isolated app remains open. No project commit was made.

Evidence: `.build/native-changes-evidence/swr-red.log`, `swr-green.log`, `swr-presentation-green.log`, `swr-debug-build.log`, `swr-file-length.log`, and `swr-runtime.json`.

## Interactive stale-while-revalidate audit — 2026-10-22

The retained presentation still lost its accepted runtime authority when manual or visibility refresh started. That made existing toolbar, context and comment controls unavailable even though their content remained mounted. This was normal application refresh behavior; restarting or clearing state could not correct it.

Healthy same-source working-tree refresh now retains the accepted snapshot, generation and action authority while replacement data is acquired. Manual, shared-status and visibility paths use that behavior. A mutation cancels background acquisition and foreground file reads before changing the repository, and request tokens reject late results. Actual source changes, pending mutations and execution unavailability retain their necessary guards. Initial loading remains distinct from background refresh.

The wider audit corrected related cases:

- Captured commit/stash refresh separates acquisition identity from accepted presentation identity, preserving unchanged document state and controls.
- Wider comment-context reads retain loaded text. Pending comment reveals wait until the requested context is available.
- Cancelled initial file reads can retry, including after tab suspension or a failed mutation. Foreground hydration completed while rendering is not overwritten by a second stale acceptance.
- Sidebar failed/cancelled review validation preserves viewed marks; successful changed content still clears them. Complete cached diffs remain reviewable after a refresh failure.
- Sidebar statistics cancellation does not become a failure. Cached complete-file counts fill missing aggregate counts, and the warning appears only when a real failure leaves counts missing.

### Verification

- 149 distinct affected component tests passed: changes bootstrap 60, native support 8, native session 20, comments 20, sidebar state 23, captured bootstrap 15 and captured revalidation 3. After moving the coherent runtime harness into its existing support file to satisfy file-length limits, all 98 harness-dependent tests passed again. Delayed-read regressions verify controls remain callable during acquisition and late results cannot overwrite mutations or foreground hydration.
- Final isolated debug build passed. Repository file-length lint passed with 66 warnings and zero serious violations across 1,496 files. Diff whitespace check passed. Quality review found no remaining blockers. Full suite was not run.
- In the rebuilt app, local and managed `mini` panes retained enabled toolbar controls, loaded text and explicitly expanded context through manual refresh. Switching away and back returned usable Changes content without a refresh loader or degraded banner.
- In each pane, staging the Unicode fixture immediately after Refresh succeeded. Independent Git readback confirmed only the intended local or remote repository changed. Both fixtures were restored to their original staged/unstaged states.
- The final trace interval contained 169 Changes events across both panes, all with successful span status, including successful local and remote stage completion. No Changes failure event was recorded.
- The isolated app remains open for inspection. Nothing was committed.

Evidence: `.build/native-changes-evidence/interactive-swr-final-tests.log`, `interactive-swr-harness-check.log`, `interactive-swr-debug-build.log`, `interactive-swr-file-length.log`, and `interactive-swr-runtime.json`.

## Staged/unstaged switch parity — 2026-10-22

The sidebar filters the accepted status snapshot immediately when its mode changes. The native pane instead submitted a shared repository refresh, invalidated action support, waited for status and metadata, then rendered the selected lane. The reproduced local switch took 350 ms from refresh request to completion, with file delivery continuing through 449 ms. Mini baseline switches took 225 ms and 182 ms before file delivery. These are application trace intervals, not display-frame measurements.

The pane now projects the chosen lane synchronously from accepted status using the existing metadata builder, with no Git read in that projection. Counts and file contents load through the existing native providers afterward. The new lane is accepted before rendering so the matching toolbar and actions are usable immediately. Cancelled render tasks check ownership before starting, and superseded file reads cannot publish into another lane. Missing/unusable accepted state still uses the existing acquisition path.

Switching also registers the new watcher receipt without requesting status or catch-up acquisition. Both directions collapse expanded files for lists of up to 20, matching the sidebar; initial restoration and the selected-file behavior for larger lists remain intact. Explicit mode changes do not replay persisted focus from a previously visited lane.

### Verification

- The immediate-switch regression failed against the old refresh branch. The selected-file expansion regression also failed before its fix.
- Final combined component run: 92 tests passed, comprising changes bootstrap 63, native session 21 and native support 8. Coverage disabled and serial execution. Full suite not run.
- Isolated debug build passed. Repository file-length lint passed across 1,498 files with 66 warnings and zero serious violations. Diff whitespace check passed. Quality review found and resolved the watcher-registration and cancelled-render gaps; no remaining runtime blockers were reported.
- In the rebuilt app with the Git sidebar closed, switched both ways in local and managed `mini` fixtures. Correct lane rows and staged/unstaged text appeared, toolbar actions remained available, and selected/expanded files collapsed on switching.
- Recorded mode projection start-to-accept intervals were 69/82 ms locally and 87/82 ms on mini. No mode switch submitted a shared status acquisition; such acquisitions in this interval were initial loading and subsequent mutations.
- Created a disposable file after switching in each fixture. Both panes automatically displayed it and increased Unstaged from 3 to 4, proving watcher delivery remained current. Staging Unicode after switching succeeded in each pane, with independent Git readback confirming repository scope.
- Removed the disposable probes and restored Unicode to its original untracked state in both fixtures. Final Git states match the original baseline. No Changes failure event occurred in the verification interval.
- The rebuilt isolated app remains open. No commit was made.

Evidence: `.build/native-changes-evidence/mode-switch-diagnosis.json`, `mode-switch-mini-before.json`, `mode-selection-red.log`, `mode-selection-expansion-red.log`, `mode-selection-final-green.log`, `mode-selection-debug-build.log`, `mode-selection-file-length.log`, and `mode-selection-runtime.json`.

## Remaining Changes-view parity audit — 2026-10-22

Audited selection, expansion/restoration, ordering/filtering, counts, comments, retries, mutation authority/outcomes, and both toolbars against the Git sidebar Changes view. Captured comparison restrictions and remote Finder/external-open restrictions remain intentional.

The running baseline reproduced two regressions in a 25-file mini fixture: a watcher refresh reopened a manually collapsed file, and a two-step `my ` + `file` filter became `myfile`. Native presentation also retained status acquisition order instead of the sidebar's sorted path order.

Fixes update header selection without triggering reveal; retain one selected large-list file independently of restoration focus; preserve individual/toolbar collapse through full renderer delivery; preserve raw filter whitespace; sort presentation paths; match bulk conflict eligibility and empty-lane labels; and dismiss transient dialogs when hidden. Failed file acquisitions can explicitly retry or retry on reopening without retrying legitimate binary/metadata fallbacks or creating automatic retry loops. Aggregate counts take precedence over loaded fallback counts.

Existing comment projections and gutter markers remain visible while editing authority is unavailable. Retained providers contain source data and rejecting callbacks. Mutation authority remains locked until its shared submission finishes, cancellation removes pending state, and stale failures cannot overwrite a newer acquisition. Shared mutation preparation returns receipts captured before its internal await. Native hunk/revert/bulk terminal outcomes now use Activity recording consistent with sidebar policy and captured pane ownership.

### Verification

- Focused component coverage: 155 tests across Changes runtime, native session/support, mutation Activity, comments and text rendering. Initial run had two test-contract/fixture failures (three assertions); both corrected tests passed on focused rerun. Production behavior did not change for those corrections. All 155 covered tests passed across the runs.
- New rendering regression compares actual gutter pixels with editable, read-only and absent comment markers. Full renderer delivery regression verifies individual/toolbar collapse survives refresh while explicit line reveal still opens. Mutation regressions suspend both preparation and submission to reject stale failures.
- Repository file-length lint passed across 1,501 files with 66 warnings and zero serious violations. Diff whitespace check passed. Quality reviewer reported no remaining shipping blocker in this audit delta.
- Isolated debug app build passed. In local and managed mini fixtures with 25 unstaged files, multiword filters remained `my file`, next/previous used sorted paths, and a manually collapsed selection stayed collapsed through an externally triggered content refresh and manual refresh. Traces confirmed changed-content revalidation for both panes. Toolbar controls remained available.
- Temporary conflicts disabled Stage All and Revert All in both endpoints while ordinary per-file stage/revert remained enabled. Reverted `Revert.txt` through each pane, verified the row/count updates, and saw distinct successful Activity entries for the local and remote operations.
- Removed the 22-file audit folders, temporary conflict entries and unreadable-file probes; restored `Revert.txt`. Independent Git readback confirmed both fixtures exactly match their original four-entry status. The unreadable probe produced the shared metadata fallback, not an acquisition error; explicit acquisition retry behavior is covered by deterministic runtime/session tests.
- Verification trace contained 238 Changes events, all successful spans, including both mutation completions. Full suite and Instruments were not run. The rebuilt isolated app remains open. Nothing was committed.

Evidence: `.build/native-changes-evidence/parity-audit-tests-rerun.log`, `parity-audit-corrected-tests.log`, `parity-audit-debug-build.log`, `parity-audit-file-length.log`, `parity-audit-runtime.json`, and `parity-audit-observations.md`.

## Native-only renderer and captured SSH identity — 2026-10-22

Removed the web Changes source/build bundle, asset catalog and manifest, custom scheme, WebKit session/view, bridge delivery/fragmentation, web envelopes/acknowledgements, obsolete launch injection and packaging recipes. Shared native identity, intents, selection/restore contracts, runtime lifecycle and native syntax resources remain. The native syntax copy phase also removes the old renderer resource directory from incremental app builds.

Changes tabs now use the repository basename (custom titles still win), `plus.forwardslash.minus`, and a separate bounded SSH connection badge before the truncating title. The native toolbar repeats the badge beside its mode selector. Both use the pane's captured endpoint; the saved profile display name falls back to the captured address. Tooltip text includes the connection and full captured repository path. The toolbar can resolve this metadata before diff/support acquisition and while disconnected.

Preserved native runtime regression suites and migrated the hosted repository workflow and wrapped-text geometry tests to native sessions. Added tab metadata/custom-title/local-replacement and pre-support/offline badge regressions. Quality review found no shipping blockers.

### Verification for renderer removal and badges

- 170 focused SwiftPM tests passed: native syntax (5), workspace pane/title suites (102), diff runtime lifecycle/restore suites (51), and shared intent/projection/selection suites (12).
- 154 component tests and 66 tab/rendering unit tests passed. The first component build caught an incorrect local variable name in profile resolver wiring; corrected before the passing run.
- Migrated hosted tests passed build-for-testing after correcting one test to call the actual mode-selection API. They were compile-checked only, because their default host is the shared IbudoDebug app; runtime acceptance used the isolated app.
- Isolated app build passed. Its resource directory contains NativeSyntax engine.js/onig.wasm and no DiffRenderer directory. Source/config/recipe audit found no active web renderer packaging or launch references; obsolete recipes and active testing guidance were cleaned up.
- In the rebuilt debug app, local and managed mini panes restored with basename-only titles and diff icons. Only mini shows SSH badges in its tab and toolbar; the full badge remains visible beside a truncated repository title. Toolbar accessibility help confirms the saved connection name and captured repository path.
- Both endpoints refreshed with existing rows/controls present, switched between unstaged (3) and staged (2), and expanded native Swift diffs with the expected staged value10 and unstaged value70/value110 changes. Mini Unicode diff rendered café and emoji. Both panes were returned to unstaged. Offline and pre-support badge provenance is covered by the focused session test rather than disconnecting the live managed session.
- Repository-wide file-length lint passed across 1,473 files with 64 warnings and zero serious violations; diff whitespace and just recipe parsing passed. Full suite was not run. No commits were made.

Evidence: `.build/native-changes-evidence/web-removal-swiftpm.log`, `web-removal-component-rerun.log`, `web-removal-tab-tests.log`, `web-removal-debug-build.log`, `web-removal-hosted-compile-rerun.log`, and `web-removal-file-length.log`.

## Integration with origin/main — 2026-10-22

Fetched origin/main and fast-forwarded the isolated feature worktree from 338ac52 to 79f871c. Preserved all uncommitted native work in a recovery stash before applying it on the updated base. Resolved five overlapping files: shared Changes list, native list, diff state, text view, and project membership. Retained upstream native syntax drawing/file-preview highlighting, GitHub environment/transport changes, and remote helper updates alongside the removed web renderer.

Aligned pane and sidebar with the shared 35-file threshold. Integrated the sidebar conflict sections, action queue, header controls, retry and reviewed fingerprints into the native pane. Conflict operations share repository/path undo history, notices and uncertain-outcome blocks with the sidebar, while using the pane's captured execution bundle and current authority. Native-only mutation completion explicitly refreshes the captured repository; background revalidation is cancelled before writing.

## Full Changes action and behavior audit — 2026-10-23

The parity contract is the sidebar's Changes tab presented at pane width. History/Stash/PR, branch/network controls and the commit box remain outside the user-approved scope.

| Surface | Audited actions and behavior |
| --- | --- |
| Left toolbar | Staged/unstaged switching, accepted status counts, empty lanes and cached mode presentation |
| Right toolbar | Refresh, stage/unstage all, Revert All, expand/collapse all, viewed/unviewed all, show/hide tree and pending eligibility |
| File rows and menus | Mixed staging checkbox, expansion, status/path/counts, viewed state, revert, preview, copy paths, local Finder/external open and conflict Undo |
| Diff and hunks | Shared native rendering, wrapping/syntax, lazy reads, binary/metadata fallbacks, retry, stage/unstage hunk and unchanged-context expansion |
| Selection and comments | Copy, range/gutter selection, add/edit/delete, existing markers, editor focus, retained drafts and source invalidation |
| Conflicts | Current/incoming/both, queued choices, Undo, resolved staging, pending-path policy, notices, retry and uncertain outcomes |
| Review and navigation | Lane-specific viewed fingerprints, fresh review bytes, path/folder order, filtering, selected highlight, reveal/scroll and the shared 35-file threshold |
| Lifecycle and failures | Initial loading, retained-content revalidation, hide/show, close/reopen, source changes, accepted authority publication, operation errors and Activity reporting |

### Corrections

Post-action status/diff acquisition now follows the retained-content path. Publishing a replacement accepts its snapshot before installing its renderer identity, and silent acceptance no longer schedules an intermediate old-handle update. These were two separate sources of the transient global checkbox lock. Ordinary file and hunk writes lock their affected paths; revert/bulk writes retain the sidebar's broader lock; conflict operations retain their separate path/region policy. Refresh adds no extra interaction lock or loading banner.

The native action queue now includes complete status, acquisition and publication work. Accepted actions survive lane switches, unrelated intents can queue behind conflict/file operations, and execution-invalid errors block later writes until a successful fresh read. Transient read failures retain accepted data/actions. Operation errors survive pending cleanup, and mutation-refresh Activity reporting retains its local/remote deduplication policy.

Unchanged refresh retains revealed context, selection and comment drafts with current callbacks. Revert confirmation accepts unchanged selected content after refresh and rejects changed content. Expand All reveals the first file after lazy loading. Mark All Viewed publishes freshly read content before accepting its fingerprint. Literal Git filenames now use literal pathspecs. Native tab visibility avoids redundant layout invalidation. Local conflict replacement accepts the system-added MACL attribute while preserving the existing metadata contract.

Connection badges show only the connection name, after the tab title and toolbar mode label. Pane-specific differences remain captured repository/SSH identity, workspace lifecycle and persisted restoration/filter state (including the existing 256-character/control-character filter validation). The full pane has no recursive Open Full Diff action; remote files omit local-only Finder/external opening.

### Verification

- 189 focused component tests passed across support (24), session (37), interaction (5), comments (22), sidebar diff state (23), sidebar conflicts (10) and launch/bootstrap (68). The support suite observes every support/install/update delivery across real file and conflict mutations, direct and shared refresh, to detect transient sibling-checkbox loss.
- 66 tab/rendering unit tests and 16 real-Git diff-service regressions passed. Bootstrap expectations were updated for retained accepted content; its mutation-refresh Activity regression exposed and verified the final reporting fix.
- Quality review found no remaining source blocker, including a final separate review of Activity propagation. The isolated app build passed. Repository file-length lint passed across 1,532 files with 65 warnings and no serious violations; whitespace checks passed.
- Launched the final app normally through LaunchServices. Local and managed mini fixtures passed conflict Incoming, Undo, Current and resolved staging; unrelated file staging, unstaging, hunk staging, per-file Revert and Stage All; immediate lane switching; retained context on Refresh; and viewed/unviewed toggling. Ordinary staging visibly disabled only its own checkbox; mini hunk staging used the sidebar's bulk lock and restored controls on completion. No refresh loader appeared. The final mini build also displayed the literal-filename diff correctly; local literal rendering was checked earlier in this audit.
- Confirmed both SSH badges visually and through accessibility: name-only `mini`, after the title/mode label. Repeated local/mini switching restored the appropriate content without a crash. Git readback verified conflict choices, Undo, stage/unstage, the selected hunk and Revert results independently of UI state.
- Restored both fixtures to their original four-entry Git status, removing only test-owned conflict/literal paths and restoring the original staged Parity blob. The restored mini pane displayed three unstaged files with correct counts. The final live trace interval contains 383 Changes spans, all successful, including 20 file-action spans.

Coverage combines source audit, deterministic component/service tests and representative live workflows; every failure permutation was not manually induced. Full suite and Instruments were not run. No commits were made. The isolated debug app remains open.

Evidence: `.build/native-changes-evidence/parity-transition-support-final.log`, `parity-transitions-component-rerun.log`, `parity-bootstrap-activity-final.log`, `parity-badge-unit.log`, `literal-path-regressions.log`, `parity-final-debug-build.log`, `parity-final-file-length.log`, and `parity-final-live-trace.json`.

### Follow-up: hunk and resolved-conflict eligibility

User testing exposed inherited sidebar restrictions that both presentations now correct. Hunk actions use per-file pending state and remain available for ordinary files while other files have conflicts. Stage All becomes available when every current conflict file has a fresh, fully resolved preview. Eligibility checks include offscreen conflict paths above the 35-file threshold without expanding the ordinary diff cache. Revert keeps its existing conflict restriction. The mutation service rechecks current unmerged paths and worktree markers inside the serialized operation queue before staging, using captured remote file access for managed SSH.

The shared hunk button now follows the hovered changed visual fragment instead of the first changed line of the hunk. Its callback still stages or unstages the complete Git hunk. A renderer regression reproduced both later-row and wrapped-fragment positioning failures before the correction.

Follow-up verification:

- 103 relevant component tests passed across the initial focused run and corrected targeted rerun. The shared renderer suite passed all 15 tests, including the two previously failing hover positions. The 36-file conflict eligibility and continuous sibling-checkbox delivery regressions passed, as did the sidebar per-path pending test. One unrelated GitHub PR error-message assertion still fails: the test expects “GitHub CLI is not installed.” while production says “GitHub CLI was not found in the repository environment.” Both strings predate this work on origin/main.
- 44 SwiftPM service tests passed, including unresolved/malformed Stage All rejection, queue-time marker changes, resolved acceptance, and transport uncertainty after preflight.
- The isolated debug build and repository file-length lint passed. Quality review found and verified the conflict-preview eviction correction; no remaining source blockers were reported.
- In the rebuilt debug app, local and managed mini native panes staged and unstaged ordinary hunks while two other files remained conflicted. The local sidebar also staged and unstaged those hunks. Git index readback confirmed the exact changes, and sibling file checkboxes remained available. Continuous command-to-refresh availability is covered by the component transition regression. Live hunk actions used their shared context-menu command; pointer geometry is covered by the AppKit renderer tests.
- Resolved both conflict files on each endpoint without staging either individually. Both pane and sidebar enabled Stage All. Executed it from the mini native pane and the local sidebar; both repositories then had all changes staged and zero unmerged entries. Both UI views displayed no unstaged changes.
- Used separate `~/Documents/ibudo-changes-regression-lab` repositories for verification. Original user lab contents were preserved, temporary regression panes closed, terminal sources restored to the user labs, and the user's mini pane left open. No commits made.

Follow-up evidence: `.build/native-changes-evidence/hunk-hover-red.log`, `hunk-conflict-component-green.log`, `hunk-conflict-component-rerun.log`, `stage-all-conflict-green.log`, `stage-all-bundle-green.log`, `hunk-conflict-debug-build.log`, `hunk-conflict-file-length.log`, `local-resolved-stage-all.ax.txt`, `mini-resolved-stage-all.ax.txt`, `local-stage-all-complete.ax.txt`, and `hunk-conflict-live-trace.json`.

### Latest-commit footer opens a captured diff

Clicking the Git sidebar's latest-commit footer opens its commit diff in the native Changes pane. Hover details remain in the footer. A separate opaque target binds the displayed branch snapshot's latest commit to the repository and context generation, so history does not need to be loaded first. Existing commit pane acquisition, root-commit handling and managed-SSH routing are reused. Replacing the latest commit invalidates its previous click target.

Four focused model/runtime tests passed, including the unloaded-history case that reproduced and corrected the old history-only source validation. Quality review reported no remaining blockers. Isolated build, repository file-length lint and whitespace checks passed. Live footer clicks from Changes opened the correct committed baseline files locally and on managed mini; expanded Value.swift showed committed values rather than worktree edits, and mini retained its trailing badge. Both commit panes remain open. Evidence: `latest-commit-runtime-green.log`, `latest-commit-debug-build.log`, `latest-commit-file-length.log`, `latest-commit-local.ax.txt`, `latest-commit-mini.ax.txt`, and `latest-commit-live-trace.json` under `.build/native-changes-evidence/`. No commits made.

### Final PR preparation — 2026-10-23

Commit tabs retain the `short_hash · folder` title and trailing managed-SSH badge. Their tooltip contains only the short hash, optional connection name, and full repository path. The local/SSH tooltip regression passed with all 55 tab-adapter tests.

Removed the temporary isolated app target and scheme, just recipes, Info.plist IPC namespace, discovery-store factory, and isolation-only tests. Regenerated the project. The standard `IbudoDebug` build passed and its bundle contains native syntax assets without the removed web renderer. The temporary app was closed; user test repositories were preserved.

Final focused verification covered 376 component tests. The first run found three obsolete assertions treating the retained pane acquisition generation as a refresh counter. Updated those assertions to require present, nondecreasing generations while preserving operation-ID, receipt, slice, repository and completion checks. The affected 137-test runtime suite then passed; the other 239 component tests passed unchanged, including the corrected GitHub error-message assertion. All 191 selected SwiftPM tests passed across diff runtime, workspace tabs and Git services. Repository file-length lint passed with 65 warnings and zero serious violations, and the staged whitespace check passed. Quality review found no remaining blockers. This was focused verification, not a full-suite run.

Evidence is under `.build/native-changes-evidence/`: `annotation-unit-tests.log`, `pr-normal-debug-build.log`, `pr-component-tests.log`, `pr-runtime-tests-rerun.log`, `pr-swiftpm-tests.log`, and `pr-file-length.log`.
