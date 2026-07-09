# Ibudo Git Changes 02 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Build focused local Git repo resolution for the selected workspace tab, expose truthful lightweight Git context, and create captured Changes panes without implementing the rich Git sidebar or Git mutations.

**Architecture:** Add pure focused-Git and Changes-pane contracts in `IbudoCore`, then wire an app-level per-tab runtime store that follows `ActionContextSnapshot.lastTerminalLikePane` through `GitRepositoryResolver` and `GitRepositoryRefreshService`. The app shell renders only narrow `.02` Git states, while Changes panes persist a captured repo context and never follow later sidebar retargeting.

**Tech Stack:** Swift 6, SwiftUI, Foundation, Git CLI through `IbudoServices`, SwiftPM tests, Xcode component/unit tests, XcodeGen `project.yml`, Ibudo `just` recipes.

**Source Spec:** `docs/specs/2026-07-08-ibudo-git-changes-02-design.md`

---

## Repo Reconciliation

- Verified: `docs/specs/2026-06-02-ibudo-task-catalog.md` defines `git-changes.02: Focused Repo Resolution` as resolving a nearest Git repo from focused local terminal cwd, handling non-local and non-repo contexts, and capturing `repoRoot` when creating a Changes pane.
- Verified: `docs/specs/2026-06-02-ibudo-task-completion.md` marks `git-changes.01` complete and marks `git-changes.02`, `.03`, `.04`, and `.05` not started.
- Verified: the older Git/Changes contract table assigns broad sidebar and Changes-pane work differently; this plan follows the accepted `.02` source spec and the current catalog/tracker boundary.
- Verified: `IbudoCore/Git/GitContracts.swift` already owns `GitRepositoryID`, `GitRequestID`, `GitRepositorySnapshot`, `GitRepositoryAvailability`, `GitAvailabilityReason`, `GitContractError`, and pure working-tree helpers that runtime or command code can consume.
- Verified: `IbudoServices/Git/GitRepositoryResolver.swift` exposes `resolve(path:requestID:)` and returns `GitRepositoryResolution` with canonical `repoRoot`, `repositoryID`, `pathKind`, availability, and structured errors.
- Verified: `IbudoServices/Git/GitRepositoryRefreshService.swift` exposes `refresh(repoRoot:operationID:workspaceID:workspaceTabID:paneContentID:panelMode:diffSource:)` and routes refreshes through `GitRepositoryStore`.
- Verified: `IbudoCommands/ActionContextSnapshot.swift` already has `lastTerminalLikePane` and `repo`; `RepoActionContext` has `root`, `branch`, staged/unstaged booleans, and `selectedTarget`.
- Verified: `Ibudo/WorkspaceTabActionContextProjection.swift` already derives `lastTerminalLikePane` from the selected tab's `focusState.lastFocusedTerminalLikePaneContentID` and `TerminalContextResolver`.
- Verified: `PaneKind.changes` and `PanelModeID.git` exist in `IbudoCore/PaneContext/PaneContracts.swift`, and `PaneKind.changes.isTerminalLike` is false.
- Verified: `IbudoPaneRuntime/WorkspaceTabs/PaneContentRecord` currently stores terminal, SSH terminal, file preview, and browser contexts, but no typed Changes pane context.
- Verified: `Ibudo/SessionPayloads.swift` currently persists `changesContext` as `EmptySessionPaneContextPayloadV1?`.
- Verified: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift` already lists Git as a right-sidebar mode, but `RightSidebarView` renders only Files and Snippets explicitly; other modes fall through to unavailable descriptor text.
- Verified: `FileTreeRuntimeStore` and `FileTreeRuntimeModel` provide the nearest local follow-mode pattern: per-tab model, retarget identity, explicit unavailable state, stale result rejection, bounded traces, and action-context validation.
- Verified: `Package.swift` has directory-based SwiftPM membership for `IbudoCore`, `IbudoCommands`, and `IbudoServices` tests.
- Verified: `project.yml` explicitly lists many `IbudoTests` files for the Xcode component target; new component test files must be added there.

## Local Command Policy

- Do not commit unless the user explicitly requests it.
- Put pure unit tests under `SwiftPMTests/<TargetName>SwiftPMTests/`; run focused SwiftPM checks with `swift test --filter <TargetName>SwiftPMTests` or a narrower test filter.
- Run Xcode tests through `just focused-test <scheme> <test-selector>` so the shared DerivedData path, serial flags, and `-enableCodeCoverage NO` are used.
- Use `just build-debug-app` for the app build check.
- After adding Xcode target membership in `project.yml`, run `just generate` or a `just` recipe that runs it.
- Use unique test-owned temporary directories for real Git repositories; remove them in teardown.
- Do not put reusable build state or lasting test artifacts in `/private/tmp`.

## File / Ownership Map

- Create: `IbudoCore/Git/GitFocusedRepoContracts.swift`
  Owns focused Git target, unavailable reasons, runtime state shape, context identity, panel state, diagnostics payloads, and `ChangesPaneContext`.
- Modify: `IbudoCore/Git/GitContracts.swift`
  Owns pure Git snapshot or working-tree helpers only if needed; `RepoActionContext` construction and enrichment stay in `Ibudo` runtime or `IbudoCommands`.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
  Adds typed `changesContext` to `PaneContentRecord` and a create/focus result for captured Changes panes.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
  Owns create-or-focus behavior for `PaneKind.changes` with typed repo capture.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/GitFocusedRepoContractSwiftPMTests.swift`
  Proves state raw values, Codable behavior, pure Git helper behavior if added, and Changes pane context defaults.
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+ChangesPane.swift`
  Proves captured Changes pane creation/focus and non-terminal focus semantics at the store layer.
- Create: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
  Owns per-tab focused repo state, retarget identity, generation handling, stale result rejection, snapshot preservation, and trace emission.
- Create: `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`
  Owns selected-tab reconciliation, live-tab cleanup, resolver and optional internal snapshot-loading dependency injection, and panel state lookup.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Owns runtime instantiation, selected-tab Git reconciliation scheduling, `ActionContextSnapshot.repo` enrichment, optional internal snapshot loading after repo resolution, and Changes pane creation dispatch.
- Modify: `Ibudo/IbudoApp.swift`
  Provides the selected tab's `GitPanelState` to `MainWindowView`.
- Modify: `IbudoCommands/ActionContextSnapshot.swift`
  Only if a source-compatible helper is needed; the stored `repo` property must remain source-compatible.
- Create: `IbudoCommands/Git/GitActionHandlers.swift`
  Owns the `.02` action-handler seam for opening a captured Changes pane.
- Modify: `IbudoCommands/BuiltInActions.swift`
  Registers the narrow Git context actions and keeps existing Git mutation actions unavailable.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/GitActionSwiftPMTests.swift`
  Proves Git action descriptors, payload rules, availability, and unavailable reasons.
- Create: `IbudoAppShell/Git/GitPanelModels.swift`
  Owns presentation mapping for the narrow `.02` Git panel states.
- Create: `IbudoAppShell/Git/GitPanelView.swift`
  Owns the lightweight Git sidebar surface for resolved, resolving, no-repo, no-terminal, no-local-cwd, remote-unavailable, and safe internal snapshot-metadata-unavailable states.
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
  Passes `GitPanelState` into the right sidebar.
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
  Renders the Git panel only when `PanelModeID.git` is active and visible.
- Test: `IbudoTests/GitPanelViewTests.swift`
  Proves the narrow panel states render and `.03` controls are absent.
- Modify: `Ibudo/SessionPayloads.swift`
  Replaces empty Changes context persistence with typed `ChangesPaneContext` while preserving decode safety for missing legacy fields.
- Modify: `Ibudo/SessionRestorePlanner.swift`
  Restores typed captured Changes panes without inventing repo context for legacy empty payloads.
- Test: `IbudoTests/SessionSnapshotProjectionTests.swift`
  Proves typed Changes pane context is encoded in session snapshots.
- Test: `IbudoTests/SessionRestorePlannerTests.swift`
  Proves typed Changes pane context restores as captured intent and missing/legacy context does not invent a repo.
- Create: `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift`
  Proves runtime resolution, non-terminal focus preservation, tab isolation, stale result rejection, action-context enrichment, internal snapshot-loading behavior if implemented, and Changes pane capture with component-level runtime evidence.
- Modify: `project.yml`
  Adds new Xcode component test files to `IbudoComponentTests` and excludes them from `IbudoUnitTests` if they require component target app sources.

Preferred file names above are ownership boundaries. Split files if the implementation becomes clearer, but preserve the module direction: `IbudoCore` stays pure, `IbudoServices` stays service-only, app runtime wiring stays in `Ibudo`, and SwiftUI rendering stays in `IbudoAppShell`.

## Explicit Non-Goals

- Do not implement rich Git sidebar layout, changed-file buckets, staged/unstaged/untracked sections, changed counts, dirty badges, commit box, branch picker, sync controls, history preview, stash list, PR entry points, mini diffs, or file action menus.
- Do not make `git.commit`, `git.discard_selected`, stage, unstage, discard, amend, stash, branch, fetch, pull, push, or PR actions operational.
- Do not implement GitHub or `gh` integration.
- Do not implement diff parser payloads, reusable diff renderer host, hunk staging, line staging, or full Changes pane rendering.
- Do not add file watching, automatic polling, coalesced Git refresh, large-repo hardening, or durable Git/GitHub cache schema.
- Do not resolve remote Git over SSH, infer Git state from terminal text, or call local Git with remote paths.
- Do not add visible refresh controls, `git.refresh` availability or handlers, manual repo selector, pin/follow toggle, public CLI behavior, or helper integration changes.
- Do not record raw Git output, patches, secrets, full environment dumps, or unbounded path text in traces or activity events.

## Task 1: Focused Git And Changes Pane Contracts

**Goal:** Pure contracts exist for focused Git follow state, unavailable reasons, values consumed by action-context projection, narrow panel state, and captured Changes pane context.

**Files / Ownership:**

- Create: `IbudoCore/Git/GitFocusedRepoContracts.swift`
- Modify: `IbudoCore/Git/GitContracts.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/GitFocusedRepoContractSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+ChangesPane.swift`

**Contract Delta:**

- Add focused Git contracts for target identity, current state, resolved context, unavailable reasons, panel state, and trace payloads.
- Add typed `ChangesPaneContext` with `repoRoot`, `repositoryID`, `sourceWorkspaceID`, `sourceWorkspaceTabID`, `sourcePaneContentID`, `openedFromPanelMode`, `selectedFile`, `diffMode`, `displayMode`, and `rendererRestoreState`.
- Add `changesContext` to `PaneContentRecord` for `PaneKind.changes`.
- Add store-level create-or-focus behavior for captured Changes panes. It may focus an existing Changes pane for the same repo only when that does not change the existing pane's selected mode or captured context.
- Keep `PaneKind.changes.isTerminalLike == false`.
- Keep existing `ActionContextSnapshot.repo` source-compatible; derive and enrich it from focused Git context later in `Ibudo` runtime or `IbudoCommands`, not in `IbudoCore`.
- Stable focused-unavailable raw values are part of the contract:

```text
no_terminal_context
no_local_cwd
remote_git_unavailable
path_missing
path_not_absolute
not_a_repository
git_unavailable
repo_unavailable
refresh_failed
stale_result
```

**Required Evidence:**

- Before implementation, `swift test --filter IbudoCoreSwiftPMTests/GitFocusedRepoContractSwiftPMTests` should fail because the contracts do not exist.
- After implementation:

```sh
swift test --filter IbudoCoreSwiftPMTests/GitFocusedRepoContractSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests
```

- Tests must assert raw values, Codable round trips, default `.02` Changes context values, canonical repo root handling, and store-level refusal when Changes pane creation receives no resolved repo context.

**Implementation Guidance:**

- Keep contracts renderer-neutral and process-free.
- Prefer `GitFocusedRepoUnavailableReason` as the panel/runtime reason type instead of widening `GitAvailabilityReason` for UI-only no-terminal states.
- Map existing `GitContractError` and `GitAvailabilityReason` into focused unavailable reasons at runtime boundaries.
- Model `selectedFile` as nil by default; `.02` has no file-level action surface.
- Model `diffMode`, `displayMode`, and `rendererRestoreState` as durable intent values, not renderer implementation.

**Allowed Freedom:**

- Names may adapt to existing conventions if tests prove the same raw values and behavior.
- `ChangesPaneContext` may live in a separate `IbudoCore/Git/ChangesPaneContext.swift` file if that keeps contracts clearer.

**Do Not Change:**

- Do not add Git process execution, app runtime state, SwiftUI, storage access, or command dispatch to `IbudoCore` or `IbudoPaneRuntime`.
- Do not alter terminal-like focus rules for browser, file preview, Changes, or captured panel panes.

**Replan If:**

- Adding `changesContext` to `PaneContentRecord` forces broad pane-model rewrites outside create/focus, snapshot, and restore paths.
- Existing pane restore behavior requires supporting legacy empty Changes panes as a first-class runtime state; the source spec requires typed repo capture for new `.02` panes.

## Task 2: Per-Tab Focused Git Runtime

**Goal:** The app runtime maintains one focused Git state per workspace tab and resolves only local terminal cwd values through the existing Git service foundation.

**Files / Ownership:**

- Create: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
- Create: `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift`
- Modify: `project.yml`

**Contract Delta:**

- Runtime target selection uses the selected workspace tab's `lastTerminalLikePane`, not arbitrary keyboard focus or selected pane focus.
- Local terminal contexts with valid `resolvedTerminalContext.localCWD` call `GitRepositoryResolver.resolve(path:requestID:)`.
- SSH terminal contexts, `remoteCWD`, and missing local cwd produce explicit unavailable state and do not call local Git.
- No last terminal-like context produces `no_terminal_context`.
- Non-repo cwd produces `not_a_repository`, not a thrown programming error.
- Missing or inaccessible local cwd produces `path_missing`.
- Resolved subdirectories and files canonicalize to repo root.
- Per-tab state is isolated; switching tabs shows each tab's own focused Git state.
- Same retarget identity preserves current state and avoids duplicate resolution.
- Changed retarget identity increments context generation, clears pending request identity for the previous target, and resolves the new target.
- Stale resolver results are discarded and traced; stale snapshot-load results are also discarded if snapshot loading is implemented.
- If internal snapshot loading is implemented, a snapshot-load failure preserves the resolved repo context when safe and uses last-known-good snapshot metadata when available.
- `.02` may internally load a snapshot only when a new repo root is resolved. Broader refresh coordination belongs to `git-changes.06`; `.02` must not add visible refresh controls, `git.refresh` availability or handlers, manual refresh, watchers, polling, or coalescing.

**Required Evidence:**

- Before implementation, `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests` should fail because the test file or runtime does not exist.
- After implementation:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
```

- Component tests must use real temporary Git repositories for local repo behavior, injected resolver seams for stale-result timing, and snapshot-loading seams only if internal snapshot loading is implemented.
- Required cases:
  - local terminal cwd inside repo resolves canonical repo root;
  - local terminal cwd outside repo produces no-repo state;
  - missing cwd produces structured unavailable state;
  - SSH terminal context produces remote-unavailable and records no local resolver call;
  - focusing browser, file preview, Changes, snippets, composer, or sidebar does not retarget away from the last terminal-like repo;
  - workspace-tab switching preserves separate Git context state;
  - stale resolution result is discarded, and stale snapshot-load result is discarded if internal snapshot loading is implemented.

**Implementation Guidance:**

- Mirror `FileTreeRuntimeStore` and `FileTreeRuntimeModel`: per-tab model map, retarget identity, request generation, `closeRemovedModels`, explicit unavailable states, and bounded trace calls.
- Build retarget identity from `workspaceID`, `workspaceTabID`, `sourcePaneContentID`, `localCWD`, `cwdSource`, and terminal provider generation.
- If `.02` loads snapshots for resolved repos, treat `GitRepositoryRefreshService.refresh(...)` as an internal snapshot-loading implementation detail; pass `workspaceID`, `workspaceTabID`, `paneContentID`, and `panelMode = PanelModeID.git.rawValue`.
- Use a small injected resolver closure for component tests rather than shelling out for stale-result timing; add a snapshot-loading closure only if internal snapshot loading is implemented.
- Keep any automatic reconciliation tied to selected-tab/context changes already handled by runtime scheduling; do not introduce background polling.

**Allowed Freedom:**

- The runtime may load snapshots eagerly after resolution or leave snapshot as pending as long as resolved repo identity is truthful; `.02` exposes no refresh path.
- Stale result tracing can be implemented in the runtime model or through existing diagnostics helpers if attributes match the spec.

**Do Not Change:**

- Do not inspect raw shell text, tmux internals, nvim provider internals, or SSH provider internals directly.
- Do not add remote Git support or local Git calls for remote paths.
- Do not add file watchers or periodic refresh.

**Replan If:**

- `TerminalContextResolver` cannot expose the needed `cwdSource` or provider generation without changing terminal-context contracts.
- Resolving Git during `currentActionContext()` creates recursion, main-actor stalls, or repeated process execution; move resolution to explicit reconciliation instead.

## Task 3: Action Context Enrichment And Git Actions

**Goal:** `ActionContextSnapshot.repo` is non-nil only for resolved local repos, and `.02` adds captured Changes pane creation without enabling Git mutations.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Create: `IbudoCommands/Git/GitActionHandlers.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Modify: `IbudoCommands/ActionContextDeriver.swift` only if active Git context derivation needs source-compatible adjustment.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/GitActionSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift`

**Contract Delta:**

- `ActionContextSnapshot.repo` is populated only when focused Git state is resolved for the selected tab.
- `RepoActionContext.root` is the canonical repo root.
- `RepoActionContext.branch` is `snapshot.branch.currentName` when a snapshot is available.
- `RepoActionContext.hasStagedChanges` and `hasUnstagedChanges` come from `GitWorkingTreeSnapshot`.
- `RepoActionContext.selectedTarget` remains nil in `.02`.
- Existing Git mutation descriptors and handlers, including `git.commit` and `git.discard_selected`, remain unavailable and are not newly surfaced in `.02`.
- Do not add `git.refresh` action availability or handlers in `.02`; broader refresh coordination belongs to `git-changes.06`.
- Add one action to open a captured Changes pane from the current resolved repo. Preferred action id: `git.open_changes`; adapt only if an existing naming convention requires a different id.
- Opening a Changes pane from no-repo, no-terminal, no-local-cwd, remote-unavailable, resolving, or internal snapshot-load failure without safe resolved repo context returns a stable unavailable diagnostic and does not create or retarget a pane.

**Required Evidence:**

- Before implementation, `swift test --filter IbudoCommandsSwiftPMTests/GitActionSwiftPMTests` should fail because the action handlers do not exist.
- After implementation:

```sh
swift test --filter IbudoCommandsSwiftPMTests/GitActionSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
```

- Tests must prove:
  - `git.open_changes` is unavailable without resolved repo context;
  - `git.open_changes` succeeds with resolved context and creates/focuses a captured Changes pane;
  - opening Changes from repo A, then moving terminal/Git focus to repo B, leaves the existing Changes pane's typed context pointing at repo A;
  - `ActionContextSnapshot.repo` is nil for no-terminal, no-local-cwd, remote, no-repo, resolving, and stale states;
  - existing Git mutation actions remain unavailable and are not surfaced from `.02` repo availability.

**Implementation Guidance:**

- Follow existing action-handler seam patterns such as `FilePreviewActionHandlers` and `FileTreeActionHandlers`.
- Keep action payloads minimal; `.02` should not accept stage/unstage/discard/commit targets.
- Dispatch Changes pane creation on the main actor through `WorkspaceTabStore`, with preflight against the runtime's current resolved Git context.
- When same-repo focus is allowed, preserve the existing pane's captured context and selected mode.

**Allowed Freedom:**

- `git.open_changes` is the only `.02` Git action with new availability or handler behavior.
- The Changes pane action may use no payload if it always captures the current focused repo.

**Do Not Change:**

- Do not add destructive confirmations for Git mutations because no destructive Git mutations ship in `.02`.
- Do not make `selectedTarget` non-nil from panel selection; `.02` has no changed-file selection surface.
- Do not add Local Control allowlist entries for new Git actions unless the source spec is updated to include public helper behavior.

**Replan If:**

- Existing command routing requires a broader action registry change to support a non-mutating Git panel action.
- Creating a Changes pane safely requires diff renderer or file selection contracts from `.04` or `.05`.

## Task 4: Narrow Git Panel Surface

**Goal:** The Git right-sidebar mode renders truthful focused-repo state without exposing `.03` controls.

**Files / Ownership:**

- Create: `IbudoAppShell/Git/GitPanelModels.swift`
- Create: `IbudoAppShell/Git/GitPanelView.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Test: `IbudoTests/GitPanelViewTests.swift`
- Modify: `project.yml`

**Contract Delta:**

- `PanelModeID.git` renders a dedicated narrow panel when the right sidebar is visible and active.
- Allowed rendered states:
  - resolving/loading current terminal repo;
  - resolved repo root, display name, current branch when available, and an action to open a captured Changes pane;
  - no repo for current local cwd;
  - missing local cwd for a local terminal context;
  - remote Git unavailable for SSH/remote context;
  - no terminal context;
  - resolved repo context with internal snapshot metadata unavailable/failure when safe.
- The panel must not render refresh buttons, refresh controls, changed-file buckets, stage/unstage/discard controls, commit controls, branch/history/stash/PR sections, dirty badges, GitHub actions, or mini diffs.
- Panel text must fit existing sidebar width bounds and use existing app shell visual conventions.

**Required Evidence:**

- Before implementation, `just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests` should fail because the panel view/tests do not exist.
- After implementation:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
```

- View tests must assert every allowed state renders the expected narrow state, that the safe internal snapshot-metadata-unavailable state exposes no refresh button/control/action, and that forbidden `.03` labels/actions are absent from the Git panel rendering.
- Run a source scan scoped to production Git panel rendering files, excluding tests where absence assertions may contain these strings; it should produce no matches for forbidden controls:

```sh
rg -n "Refresh|refresh button|refresh control|Stage|Unstage|Discard|Commit|Amend|Stash|Pull|Push|PR|GitHub|History|bucket|diff" IbudoAppShell/Git
```

The scan may match tests, this plan, or specs only if run outside production source paths; keep it scoped to Git panel rendering implementation source.

**Implementation Guidance:**

- Follow `FileTreePanelView` and `SnippetsPanelView` conventions for sidebar sizing and action dispatch.
- Use SF Symbols or existing app shell controls already used by sidebar panels.
- Keep the primary button/action to opening a captured Changes pane; do not add a refresh control.
- Prefer concise state labels rather than explanatory feature text.

**Allowed Freedom:**

- The exact visual layout can adapt to existing app shell style as long as allowed and forbidden states are proven.
- Branch display may be omitted when snapshot branch is nil; do not invent branch text.

**Do Not Change:**

- Do not alter Files, Snippets, Ports, Activity, or SSH sidebar behavior.
- Do not add a landing, onboarding, or rich Git dashboard surface.

**Replan If:**

- App shell rendering tests require broader infrastructure than the existing `FileTreePanelViewTests` pattern.
- The panel cannot dispatch actions without changing app shell dependency direction.

## Task 5: Session Persistence, Restore, And Diagnostics

**Goal:** Captured Changes pane intent survives session persistence, and focused Git runtime emits bounded diagnostics/activity evidence for accepted `.02` behavior.

**Files / Ownership:**

- Modify: `Ibudo/SessionPayloads.swift`
- Modify: `Ibudo/SessionSnapshotProjection.swift` if needed for typed Changes context projection.
- Modify: `Ibudo/SessionRestorePlanner.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/SessionSnapshotProjectionTests.swift`
- Test: `IbudoTests/SessionRestorePlannerTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift`

**Contract Delta:**

- Session snapshots encode typed `changesContext` for new `PaneKind.changes` panes.
- Session restore rehydrates typed Changes panes as captured repo intent.
- Restore does not resolve current terminal focus to fill missing Changes pane repo context.
- Missing or legacy empty `changesContext` remains decode-safe; it must not create a false resolved repo.
- Runtime traces are recorded for:
  - Git context target resolved from terminal context;
  - Git context unavailable state;
  - repo resolution start/success/failure;
  - internal Git snapshot load start/success/failure when used;
  - stale resolution or snapshot-load discard;
  - Changes pane capture success/unavailable.
- Trace attributes include workspace id, tab id, source pane id, panel mode, cwd source, provider generation, repo root when available, request id, context generation, and diagnostic code.
- Trace attributes must not include raw Git output, patches, secrets, full environments, or unbounded path text.
- Activity events are required for failed Changes pane creation only. Internal snapshot-load failures, background no-repo states, and remote-unavailable states remain bounded runtime diagnostics/traces.

**Required Evidence:**

- After implementation:

```sh
just focused-test IbudoUnitTests IbudoUnitTests/SessionSnapshotProjectionTests
just focused-test IbudoUnitTests IbudoUnitTests/SessionRestorePlannerTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
```

- Tests must assert typed `changesContext` JSON fields, restore round trip, legacy/missing context safety, captured repo A remains repo A after current Git focus moves to repo B, bounded trace attributes, stale discard traces, and activity events only for user-visible failures.

**Implementation Guidance:**

- Keep typed context optional at decode boundaries to preserve compatibility with snapshots that predate `.02`.
- Prefer bounded display paths similar to file-tree diagnostics when recording repo or cwd paths.
- Activity events should use category `.git` and panel context `PanelModeID.git.rawValue` where applicable.

**Allowed Freedom:**

- Diagnostic event names may adapt to existing trace naming conventions if tests assert the required semantic events and attributes.
- If session snapshot and restore logic are both in `SessionPayloads.swift`, no separate projection file change is required.

**Do Not Change:**

- Do not add SQLite migrations or durable Git cache rows.
- Do not make background no-repo/remote-unavailable states user-visible activity noise.

**Replan If:**

- Typed Changes context requires storage schema changes outside the existing JSON session payload path.
- Existing restore validation rejects `PaneKind.changes` before typed context can be inspected.

## Final Verification

Run these checks after all tasks are implemented:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
just focused-test IbudoUnitTests IbudoUnitTests/SessionSnapshotProjectionTests
just focused-test IbudoUnitTests IbudoUnitTests/SessionRestorePlannerTests
just build-debug-app
git diff --check
git diff --no-index --check /dev/null docs/plans/2026-07-08-ibudo-git-changes-02.md
```

Run this source scan against the new `.02` production panel/runtime/action implementation paths, not docs/specs, tests, or the existing `.01` service foundation:

```sh
rg -n "Stage|Unstage|Commit|Amend|Stash|Pull|Push|PR|GitHub|History|hunk|line stage|watcher|polling|coalesc" Ibudo/Git IbudoAppShell/Git IbudoCommands/Git
```

Expected source-scan result:

- New `.02` panel/runtime/action code must not introduce operational Git mutation handlers, rich status buckets, PR/GitHub UI, diff/hunk rendering, watcher/polling/coalescing, or remote Git support.

## Replan Triggers

- The accepted source spec changes the `.02` boundary to include rich sidebar, diff renderer, Changes pane rendering, Git mutations, remote Git, watchers, or GitHub.
- Existing terminal context does not provide enough stable local-vs-remote information to distinguish local terminal cwd from SSH/remote cwd.
- `GitRepositoryResolver` or `GitRepositoryRefreshService` cannot be used from app runtime without blocking the main actor.
- Captured Changes pane persistence requires a schema migration rather than the current JSON session payload.
- App shell dependency direction would require `IbudoAppShell` to import `IbudoServices` or app runtime types.
