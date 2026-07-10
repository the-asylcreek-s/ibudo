# Ibudo Git Panel UI Redesign Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Redesign the operational Git right sidebar around a compact repository header, stable Tracked/Untracked/Conflicts file trees, checkbox staging, bulk staging, tabbed history, and a sticky commit area.

**Architecture:** Preserve the existing `feat/git-changes-03` dependency direction: Git mutations remain in `IbudoServices`, actions in `IbudoCommands`, per-tab coordination in the Git runtime, presentation mapping in `GitPanelModels`, and native rendering in `GitPanelView`. Reproject the existing snapshot into stable visual buckets without changing Git's authoritative status model, then add Stage All and Unstage All through the existing per-repository operation queue.

**Tech Stack:** Swift 6, SwiftUI, XCTest, SwiftPM, Xcode component tests, XcodeGen, Ibudo Gruvbox theme tokens.

**Source Spec:** `docs/specs/2026-07-09-ibudo-git-panel-ui-redesign-design.md`

---

## Repo Reconciliation

- Target branch `feat/git-changes-03` contains the current operational panel and is the implementation base. The current checkout is clean apart from the approved untracked design/plan artifacts and visual-companion files.
- `IbudoAppShell/Git/GitPanelModels.swift` currently projects snapshot rows into Staged, Unstaged, Untracked, Conflicted, Renamed, Deleted, and Partially Staged sections. The redesign changes presentation grouping only; `GitChangedFile` and `GitStatusBucket` remain authoritative service contracts.
- `IbudoAppShell/Git/GitPanelView.swift` currently owns the scrollable metadata, changes, commit, history, stash, and passive PR presentation. It already dispatches Open Changes, Refresh, Stage File, Unstage File, and Commit.
- `IbudoServices/Git/GitRepositoryMutationService.swift` already validates paths and implements file stage, file unstage, and commit through `GitOperationQueue`.
- `IbudoCommands/Git/GitActionHandlers.swift` and `IbudoCommands/BuiltInActions.swift` already own action availability and descriptors for the current five operations.
- `Ibudo/Git/GitFocusedRepoRuntimeModel.swift` already owns pending mutation state, stale-result rejection, refresh, action failure, activity, and trace behavior. Bulk actions must reuse these rules.
- `IbudoTests/GitPanelViewTests.swift` is already included in `IbudoUnitTests` and `IbudoComponentTests` through `project.yml`. No project membership change is expected.
- The right sidebar's ideal width is 400 points in `AppChromeStyle`. The redesign must remain readable at that width.

## Local Command Policy

- Do not commit unless the user explicitly requests it.
- Follow test-driven development for behavior changes.
- Run Swift and Xcode commands outside restricted execution, with `-enableCodeCoverage NO` for tests.
- Prefer focused SwiftPM suites for pure service and command behavior.
- Run Xcode checks through `just focused-test` so the shared DerivedData path and serial settings remain intact.
- Run `just generate` only if project membership changes.
- Rebuild the debug app with `just build-debug-app` before handoff.
- Visual acceptance remains user-owned; agent evidence covers models, actions, runtime behavior, tests, and build output.

## File / Ownership Map

- Modify: `IbudoServices/Git/GitRepositoryMutationService.swift`
  Owns whole-working-tree stage and index-only unstage operations.
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryMutationServiceSwiftPMTests.swift`
  Proves bulk Git behavior against temporary repositories.
- Modify: `IbudoCommands/Git/GitActionHandlers.swift`
  Owns Stage All and Unstage All availability and dispatch.
- Modify: `IbudoCommands/BuiltInActions.swift`
  Owns stable bulk-action descriptors.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/GitActionSwiftPMTests.swift`
  Proves descriptor, availability, and dispatch behavior.
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
  Owns bulk pending state, mutation execution, refresh, stale-result rejection, traces, and failures.
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`
  Modify only if dependency injection or per-tab state wiring requires a new bulk closure.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Owns bulk handler wiring and activity integration.
- Test: `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift`
  Proves runtime routing, pending-state safety, stale results, and failure evidence.
- Modify: `IbudoAppShell/Git/GitPanelModels.swift`
  Owns compact header data, aggregate statistics, stable visual buckets, tree nodes, checkbox state, metadata overflow, tabs, bulk controls, and existing action mapping.
- Modify: `IbudoAppShell/Git/GitPanelView.swift`
  Owns the approved SwiftUI layout and interaction presentation.
- Test: `IbudoTests/GitPanelViewTests.swift`
  Proves the presentation model, action exposure, conflict behavior, theme-bound structure, and preservation of current capabilities.

## Explicit Non-Goals

- No diff rendering, hunk staging, line staging, or conflict-resolution editor.
- No fetch, pull, push, branch mutation, stash mutation, PR workflow, amend, or alternative commit mode.
- No file watching, automatic refresh coordination, polling, or remote Git.
- No change to focused-repository resolution or captured Changes-pane retargeting.
- No persistence for the selected Changes/History tab.
- No independent color system or hardcoded replacement theme.

## Task 1: Stable Visual Buckets And Tree Projection

**Goal:** The panel model represents the working tree as Tracked, Untracked, and Conflicts trees with correct checkbox and aggregate-stat state.

**Files / Ownership:**

- Modify: `IbudoAppShell/Git/GitPanelModels.swift`
- Test: `IbudoTests/GitPanelViewTests.swift`

**Contract Delta:**

- Replace staged-state section projection with three visual buckets while leaving service status contracts unchanged.
- Tracked contains tracked modified, staged, partially staged, renamed, and deleted paths.
- Untracked contains only untracked paths.
- Conflicts contains unresolved conflicts and exposes no checkbox action.
- Each changed path appears once. Partially staged paths use a mixed state instead of duplicate rows.
- Project repository-relative paths into folder and file nodes. Folder state is empty, filled, or mixed based on eligible descendants.
- Preserve old/new rename information and file status badges in leaf presentation.
- Compute aggregate additions and deletions from the latest safe snapshot; do not show a file count in the header.
- Preserve pending file operations by disabling affected leaf and ancestor checkboxes until refresh settles.
- Preserve file-targeted Open Changes requests.

**Required Evidence:**

- Add failing tests for stable bucket membership, no duplicate partial rows, nested folder projection, aggregate stats, folder checkbox derivation, conflict rows without stage actions, and resolved tracked files represented in Tracked.
- Run after implementation:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
```

Expected: every Git panel model test passes and the test process reports a non-zero executed test count.

**Implementation Guidance:**

- Preferred adaptable shapes are `GitPanelTreeNode` and `GitPanelCheckboxState`; keep them internal to `IbudoAppShell` unless runtime behavior genuinely requires a shared contract.
- Build a deterministic tree by path components and sort folders before files, then case-insensitively by display name.
- Treat a conflict as unresolved whenever the existing snapshot reports conflict status or conflict metadata.

**Allowed Freedom:**

- The tree may be built eagerly because current `.03` large-repo hardening remains out of scope.
- Folder identity may use its repository-relative path.

**Do Not Change:**

- Do not change porcelain parsing, `GitChangedFile`, or `GitStatusBucket` to match the visual buckets.
- Do not make conflicts stageable from this panel.

**Replan If:**

- The snapshot cannot distinguish unresolved conflicts from ordinary tracked changes. Stop and extend the narrowest existing Git contract with parser evidence before changing UI heuristics.

## Task 2: Whole-Repository Stage And Unstage Services

**Goal:** The service layer supports safe Stage All and Unstage All mutations through the existing queue.

**Files / Ownership:**

- Modify: `IbudoServices/Git/GitRepositoryMutationService.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryMutationServiceSwiftPMTests.swift`

**Contract Delta:**

- Add Stage All using whole-working-tree semantics, including untracked paths.
- Add Unstage All as an index-only mutation that preserves working-tree content.
- Both operations require a canonical absolute repo root and run through `GitOperationQueue`.
- Both return status refresh intent and share existing structured failure diagnostics.
- Stage All must refuse while unresolved conflicts make the operation unsafe according to current Git behavior; surface Git's bounded failure without adding conflict resolution.
- Unstage All must preserve tracked edits, untracked files, deletions, and resolved working-tree content.

**Required Evidence:**

- Write failing real-repository tests before service changes.
- Tests must prove Stage All stages tracked changes, deletions, and untracked paths; Unstage All clears the index while preserving working-tree content; pending queue state clears on success and failure; invalid roots fail before command execution.
- Run:

```sh
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryMutationServiceSwiftPMTests
```

Expected: the focused suite passes with the new bulk cases executed.

**Implementation Guidance:**

- Preferred commands are `git add --all` for Stage All and an index-only reset to `HEAD` for Unstage All. Adapt only if real-repository tests prove a repository state where these commands violate the contract.
- Reuse `runMutation`; do not add a second queue or command runner.

**Allowed Freedom:**

- Bulk operations may use the existing `.stage` and `.unstage` families rather than new operation-family cases.

**Do Not Change:**

- Do not discard files, clean untracked paths, or implicitly commit.

**Replan If:**

- Unstage All cannot preserve working-tree content for a tested state. Stop rather than substituting a destructive reset mode.

## Task 3: Bulk Action Registry And Runtime Routing

**Goal:** Stage All and Unstage All are first-class actions with the same safety, pending, stale-result, trace, and failure behavior as file mutations.

**Files / Ownership:**

- Modify: `IbudoCommands/Git/GitActionHandlers.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/GitActionSwiftPMTests.swift`
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeStore.swift` only if required by current injection shape
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift`

**Contract Delta:**

- Add `git.stage_all` and `git.unstage_all` descriptors and handlers.
- Both require a resolved local repository and use `.mutatesExternalState`.
- Stage All is available when any eligible unstaged or untracked content exists and no Git mutation is pending.
- Unstage All is available when staged content exists and no Git mutation is pending.
- Dispatch revalidates the latest safe snapshot before enqueueing.
- While either operation is pending, bulk buttons and affected checkboxes are disabled.
- Success refreshes status. Stale completion cannot overwrite a newer repo context.
- Failure preserves the last safe snapshot, produces inline recovery, records a bounded `.git` activity event, and emits the established trace family.

**Required Evidence:**

- Add command tests for descriptors, availability, missing runtime, and dispatch.
- Add runtime tests for success, pending state, unavailable state, failure activity, and stale completion after retargeting.
- Run:

```sh
swift test --filter IbudoCommandsSwiftPMTests.GitActionSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
```

Expected: focused suites pass with bulk-action tests executed.

**Implementation Guidance:**

- Mirror existing file stage/unstage runtime paths and diagnostic conventions.
- Prefer one bulk pending flag derived from the repo operation state over per-row synthetic entries.

**Allowed Freedom:**

- Trace event names may follow existing naming conventions as long as requested, succeeded, failed, and stale-result outcomes remain distinguishable.

**Do Not Change:**

- Do not broaden action availability to remote or unresolved repository contexts.
- Do not activate PR, stash, branch, fetch, pull, or push actions.

**Replan If:**

- Existing action-context flags cannot distinguish staged from unstaged eligibility safely. Extend the smallest runtime snapshot seam; do not infer from rendered rows.

## Task 4: Approved Native Sidebar Layout

**Goal:** `GitPanelView` renders the approved two-row header, tabbed content, file tree, bottom action row, and sticky commit box at the 400-point sidebar width.

**Files / Ownership:**

- Modify: `IbudoAppShell/Git/GitPanelModels.swift`
- Modify: `IbudoAppShell/Git/GitPanelView.swift`
- Test: `IbudoTests/GitPanelViewTests.swift`

**Contract Delta:**

- Header row one: repository name left; Refresh and overflow right.
- Header row two: branch plus behind/ahead counts left; additions/deletions right. No file count.
- Overflow exposes root, upstream, source terminal, trust, and passive PR information without permanent metadata rows.
- Changes and History tabs sit below the header. Changes is the non-persisted default.
- Changes renders collapsible Tracked, Untracked, and Conflicts trees.
- File and folder stage state uses empty, neutral filled, and neutral mixed squares; no checkmark glyph.
- Conflict rows show recovery text and no checkbox.
- File rows retain selection and file-targeted Open Changes behavior.
- History shows existing recent history and stash previews.
- The action row sits immediately above the commit field: Open Changes left, Unstage All and Stage All right.
- Commit field and button remain sticky at the bottom and retain existing enablement rules.
- The disclosure control remains visibly reserved but exposes no unimplemented modes.
- Use `IbudoTheme` and `AppChromeStyle`: neutral button/checkbox chrome, accent only for selection/focus, semantic Git colors only for additions, deletions, conflicts, and status.

**Required Evidence:**

- Add/adjust model tests for header fields, tabs, metadata overflow, existing five actions, two bulk actions, History content, neutral checkbox representation, and absence of runnable deferred operations.
- Run:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
```

Expected: the complete Git panel test class passes.

**Implementation Guidance:**

- Keep the commit region outside the changes scroll view so it stays visible.
- Local `@State` is sufficient for the non-persisted selected tab and expanded folders.
- Use native disclosure, menu/popover, button, and accessibility semantics; do not draw interactive controls as inert glyphs.

**Allowed Freedom:**

- Exact padding may adapt to existing chrome constants while preserving the approved hierarchy and 400-point fit.
- Overflow may be a menu or popover depending on which presents read-only metadata more clearly.

**Do Not Change:**

- Do not add a mini diff, persistent tab selection, or new commit modes.
- Do not hardcode the visual-companion colors into production.

**Replan If:**

- Native SwiftUI tree expansion cannot maintain stable identity under snapshot refresh. Replace only the tree rendering mechanism while keeping the approved projection and interactions.

## Task 5: Final Verification And Handoff

**Goal:** All accepted behavior is proven without claiming user-owned visual acceptance.

**Files / Ownership:**

- Verify all modified production and test files.
- No new production behavior in this task.

**Contract Delta:**

- Confirm all current operations remain reachable: Open Changes, Refresh, Stage File, Unstage File, and Commit.
- Confirm Stage All and Unstage All are reachable and safe.
- Confirm deferred Git workflows remain non-runnable.
- Confirm resolving, clean, unavailable, remote, refresh-failed, pending, and failure states remain represented.

**Required Evidence:**

Run in order:

```sh
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryMutationServiceSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.GitActionSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
just build-debug-app
git diff --check
git diff --no-index --check /dev/null docs/specs/2026-07-09-ibudo-git-panel-ui-redesign-design.md
git diff --no-index --check /dev/null docs/plans/2026-07-09-ibudo-git-panel-ui-redesign.md
git status --short
```

Expected:

- Each focused test command executes tests and passes.
- The debug app builds successfully through the shared DerivedData path.
- Whitespace checks produce no output.
- The final dirty set contains only the approved implementation, tests, design/plan artifacts, and visual-companion artifacts; no unrelated files are staged or committed.

**Implementation Guidance:**

- If a focused Xcode test selector runs zero tests, verify the scheme-qualified selector in `project.yml` before accepting evidence.
- Report visual verification as pending user acceptance after handing off the debug app.

**Allowed Freedom:**

- Run a narrower failing suite during iteration, but final verification must include every command above.

**Do Not Change:**

- Do not commit, push, merge, or delete the feature branch.

**Replan If:**

- Verification exposes a prerequisite failure unrelated to this work. Record the exact failure, prove the focused task-owned suites separately, and stop before changing unrelated code.
