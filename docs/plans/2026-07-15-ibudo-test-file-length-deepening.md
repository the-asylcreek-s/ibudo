# Ibudo Test File-Length Deepening Implementation Plan

> Execute task-by-task. Use a fresh implementer, fresh specification reviewer,
> and fresh quality reviewer for every task. Do not reuse agents across tasks.

**Goal:** Eliminate the 23 error-level `file_length` findings in `IbudoTests`
under the 1,000-line maximum while preserving test selectors and behavior.

**Source Spec:**
`docs/specs/2026-07-15-ibudo-test-file-length-deepening-design.md`

## Execution Rules

- Stay on `fix/test-suite-stabilization`.
- Do not create a worktree or another branch.
- Do not stage, commit, amend, push, or create a pull request unless explicitly
  requested.
- Do not modify production Swift sources, `.swiftlint.yml`, or `Package.swift`.
- Modify `project.yml` only for component-test peer membership and matching
  unit-target exclusions.
- Do not change XCTestCase identities, test method names, assertions, fixtures,
  expected values, setup/teardown order, actor isolation, or task lifetimes.
- Leave the 21 warning-only test files unchanged.
- Treat lint as red-green: each task begins with oversized files and ends with
  every original/new owned file at or below 1,000 lines.
- After each task, run specification review and then code-quality review. Fix
  confirmed findings inside that task before advancing.

## Baseline

Current implementation baseline: commit `5b8a208`.

Structured lint under `file_length.error: 1000`:

- 23 error-level `IbudoTests` files;
- 21 warning-only `IbudoTests` files;
- 190 total test findings, 80 serious findings.

Final pre-refactor suite baseline:

- unit: 334;
- component: 1,082;
- integration: 177;
- SwiftPM: 1,393;
- both SQLite inspections: 1 each.

## Task 1: Split Unit-Owned Presentation and Restore Tests

**Goal:** Split the five oversized unit-owned files without project membership
changes.

**Files / Ownership:**

- Modify `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`.
  - Preferred peers: `+LocalDrops`, `+LayoutReconciliation`,
    `+PaneOperations`, `+Support`.
- Modify `IbudoTests/CommandPaletteControllerTests.swift`.
  - Preferred peers: `+LifecycleAndSelection`, `+ActionList`, `+Confirmation`,
    `+Support`.
- Modify `IbudoTests/CommandPaletteOverlayTests.swift`.
  - Preferred peers: `+Rendering`, `+KeyboardInput`, `+Focus`, `+Support`.
- Modify `IbudoTests/FocusTransitionCoordinatorTests.swift`.
  - Preferred peers: `+CaptureAndResponderRestore`, `+ClaimsAndComposer`,
    `+PaneRealization`, `+Support`.
- Modify `IbudoTests/SessionRestorePlannerTests.swift`.
  - Preferred peers: `+WorkspaceRecovery`, `+PanePayloads`,
    `+LayoutAndMetadata`, `+Support`.

Names may adapt to actual cohesive families. Keep the original XCTestCase type
in its anchor file. Unit peers are auto-included by the existing source glob.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests 'IbudoUnitTests/AppShellBonsplitLayoutAdapterTests'
just focused-test IbudoUnitTests 'IbudoUnitTests/CommandPaletteControllerTests'
just focused-test IbudoUnitTests 'IbudoUnitTests/CommandPaletteOverlayTests'
just focused-test IbudoUnitTests 'IbudoUnitTests/FocusTransitionCoordinatorTests'
just focused-test IbudoUnitTests 'IbudoUnitTests/SessionRestorePlannerTests'
swiftlint lint --no-cache --only-rule file_length <all Task 1 files>
```

**Replan If:** A peer requires a new XCTestCase type, selector change, or shared
mutable fixture duplication.

## Task 2: Split Component Presentation, Persistence, and Terminal Policy Tests

**Goal:** Split seven medium component files and establish the component-peer
membership pattern.

**Files / Ownership:**

- `AppShellWorkspaceTabIntegrationTests`: workspace switcher, tab projection,
  support.
- `FileTreePanelViewTests`: presentation, tree interaction, search, support.
- `FileWatchRefreshCoordinatorTests`: tree watching, preview watching,
  lifecycle/staleness, diagnostics, support.
- `RuntimeLaunchBootstrapTraceTests`: dispatch/context, tmux, nvim, support.
- `SessionPersistenceCoordinatorTests`: writes/debouncing, policies, reset,
  support.
- `TerminalRuntimeBootstrapTests`: launch/configuration, focus/workspace,
  restore diagnostics, host repair, support.
- `TerminalRuntime/TerminalRuntimeClosePolicyTests`: requested close, process
  exit, workspace/persistence, support.
- Modify `project.yml` for every new peer: component source entry plus matching
  unit exclusion.

**Required Evidence:**

```sh
just generate
just focused-test IbudoComponentTests 'IbudoComponentTests/AppShellWorkspaceTabIntegrationTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/FileTreePanelViewTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/FileWatchRefreshCoordinatorTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapTraceTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/SessionPersistenceCoordinatorTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalRuntimeBootstrapTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/TerminalRuntimeClosePolicyTests'
swiftlint lint --no-cache --only-rule file_length <all Task 2 files>
```

**Replan If:** XcodeGen assigns a peer to multiple test targets or a support
declaration needs broader access than the test module.

## Task 3: Split Existing Keyboard and Workspace Extension Families

**Goal:** Continue the established peer-extension convention for two already
split test suites.

**Files / Ownership:**

- Replace oversized
  `CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift` with topical peers
  for keyboard deduplication, leader dispatch, leader ownership, and route
  context.
- Replace oversized `RuntimeLaunchBootstrapTests+WorkspaceTabs.swift` with peers
  for workspace CRUD, workspace actions, workspace navigation, workspace
  tracing, and support.
- Update component membership and unit exclusions in `project.yml`.

**Required Evidence:**

```sh
just generate
just focused-test IbudoComponentTests 'IbudoComponentTests/CommandRoutingLaunchBootstrapTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapTests'
swiftlint lint --no-cache --only-rule file_length <all Task 3 files>
```

**Replan If:** Any method moves off the existing base XCTestCase extension or
the base suite selector changes.

## Task 4: Split Preview, Restore, Nvim, and Navigation Runtime Tests

**Goal:** Separate four runtime-bootstrap suites by adapter and lifecycle
behavior.

**Files / Ownership:**

- `RuntimeLaunchBootstrapFilePreviewTests`: chooser, load/lifecycle, watchers,
  support.
- `RuntimeLaunchBootstrapNavigationTests`: Nvim/tmux routing, failures,
  support.
- `RuntimeLaunchBootstrapNvimTests`: open-file RPC, navigation, open-in-Ibudo,
  support.
- `RuntimeLaunchBootstrapSessionRestoreTests`: restore/launch, persistence,
  support.
- Update component membership and unit exclusions.

**Required Evidence:**

```sh
just generate
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapNvimTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests'
swiftlint lint --no-cache --only-rule file_length <all Task 4 files>
```

**Replan If:** RPC fakes, suspended tmux continuations, restore stores, or async
cleanup would be duplicated across peers.

## Task 5: Split File-Search Runtime Tests

**Goal:** Give the 3,773-line file-search suite cohesive ownership while keeping
one shared concurrency harness.

**Files / Ownership:**

- Modify `IbudoTests/FileSearchRuntimeTests.swift`.
- Preferred peers: `+SnapshotReconciliation`, `+CacheAndPendingState`,
  `+IndexLifecycle`, `+WatcherRebuild`, `+ResetAndActions`, `+Support`.
- Update component membership and unit exclusions.

**Required Evidence:**

```sh
just generate
just focused-test IbudoComponentTests 'IbudoComponentTests/FileSearchRuntimeTests'
swiftlint lint --no-cache --only-rule file_length IbudoTests/FileSearchRuntimeTests*.swift
```

**Replan If:** Gates, signals, counters, storage fakes, or the runtime harness
would gain duplicated mutable state or changed continuation timing.

## Task 6: Split File-Tree Runtime Tests

**Goal:** Split the 4,745-line file-tree suite by runtime responsibility.

**Files / Ownership:**

- Modify `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`.
- Preferred peers: `+PresentationAndRoot`, `+FailureAndRetarget`,
  `+RefreshAndWorkspaceCache`, `+RestorationAndRevalidation`,
  `+ActionsAndFilters`, `+DirectoryWatchAndSearch`, `+Support`.
- Update component membership and unit exclusions.

**Required Evidence:**

```sh
just generate
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests'
swiftlint lint --no-cache --only-rule file_length IbudoTests/RuntimeLaunchBootstrapFileTreeTests*.swift
```

**Replan If:** Tree loaders, watcher state, restored fixtures, or selection
fixtures cannot stay shared without changed lifecycle behavior.

## Task 7: Split Git and Tmux Runtime Tests

**Goal:** Separate two broad runtime suites while retaining one fixture owner per
suite.

**Files / Ownership:**

- `RuntimeLaunchBootstrapGitContextTests`: focused context, refresh/stage,
  commit, failure/staleness, support.
- `RuntimeLaunchBootstrapTmuxTests`: provider navigation, cwd context, identity
  proof, dispatch/palette, cleanup, support.
- Update component membership and unit exclusions.

**Required Evidence:**

```sh
just generate
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests'
just focused-test IbudoComponentTests 'IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests'
swiftlint lint --no-cache --only-rule file_length <all Task 7 files>
```

Known tmux timing failures require focused rerun followed by a final full
component rerun on an unchanged tree; do not patch behavior for an intermittent
failure.

**Replan If:** Pending-operation fakes, trace sinks, provider identity state, or
suspended command continuations would be duplicated or reordered.

## Task 8: Split Local-Control Endpoint Tests

**Goal:** Split the 4,408-line endpoint suite last, after the component support
pattern is established.

**Files / Ownership:**

- Modify `IbudoTests/LocalControlEndpointTests.swift`.
- Preferred peers: `+SocketLifecycle`, `+ContextAndDispatch`,
  `+NvimLifecycle`, `+TmuxLifecycle`, `+NvimActionsAndSelectors`,
  `+FreshnessValidation`, `+DirectionalActions`, `+Support`.
- Keep one shared endpoint fixture and helper extension; do not duplicate socket
  ownership, clocks, identity registries, or action recorders.
- Update component membership and unit exclusions.

**Required Evidence:**

```sh
just generate
just focused-test IbudoComponentTests 'IbudoComponentTests/LocalControlEndpointTests'
swiftlint lint --no-cache --only-rule file_length IbudoTests/LocalControlEndpointTests*.swift
```

**Replan If:** Socket lifecycle, clock/freshness state, context generations, or
authorization fixtures would be duplicated or their ordering changed.

## Task 9: Final Formatting and Regression Proof

**Goal:** Prove the exact final test split meets the design.

Run serially:

```sh
just format
just generate
just unit-test
just component-test
just integration-test
just swiftpm-test
just session-restore-sqlite-inspection-test
just session-persistence-sqlite-inspection-test
just build-debug-app
just lint
```

Then prove:

- zero error-level test `file_length` findings;
- every original/new in-scope test file is at or below 1,000 lines;
- all 21 warning-only test files are byte-for-byte unchanged from `5b8a208`;
- no production Swift source differs from `5b8a208`;
- XCTestCase and test-method name multisets match the baseline;
- assertion-bearing test bodies and fixture values were moved, not rewritten;
- no non-`file_length` lint rule count increased;
- `project.yml` contains only required component membership/exclusion changes;
- all suite counts match the baseline;
- `git diff --check` and no-index checks are clean;
- no staged files or implementation commit exists.

`just lint` may remain nonzero only for deferred warning-level and non-file-
length debt.

**Replan If:** Final proof reveals a selector/count change, warning-only file
change, production-source diff, deterministic failure, or new lint-rule debt.
