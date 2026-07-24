# Ibudo Git Changes 06 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Add repository-keyed local Git watch and refresh coordination so the visible Git sidebar and visible captured Changes panes stay current after filesystem changes, manual refreshes, and successful mutations without polling, retargeting, or stale publication.

**Architecture:** Git-owned watch contracts resolve each canonical worktree and its Git administrative paths through Git, then feed one runtime-only coordinator entry per demanded repository. The coordinator unions refresh domains, shares authoritative `GitRepositoryRefreshService` acquisition, and publishes accepted status only to current sidebar and captured-pane receipts while the existing store and surface generations remain final stale-result guards. Repository-keyed per-slice invalidation lives with the canonical store cache so lazy History/Stash obligations survive coordinator-demand removal.

**Tech Stack:** Swift 6, SwiftPM, SwiftUI, AppKit, CoreServices/FSEvents, XCTest, Swift Testing, Git CLI, existing `RuntimeTraceRecorder` and `ActivityEventStore`

**Source Spec:** `docs/specs/2026-07-23-ibudo-git-changes-06-design.md`

---

## Repo Reconciliation

- Verified: catalog prerequisites `git-changes.03`, `file-preview.04`, and `activity-diagnostics.02` are complete. Completed `.04` and `.05` Git work also provides the reusable renderer and captured Changes-pane runtime required by the approved specification.
- Verified: `GitRepositoryStore` is the canonical repository-root cache and final per-slice generation guard. `GitRepositoryRefreshService` is the only current status/history/stash acquisition path.
- Verified: current History invalidation is private to `GitFocusedRepoRuntimeModel`; `GitRepositoryStore` has no per-slice invalidation marker, so coordinator-demand teardown cannot safely own lazy History/Stash obligations.
- Verified: `GitRepositoryRefreshService.refresh` starts one store generation per requested slice. Direct calls from the sidebar and Changes panes can still compete, so coordinated callers must enter one repository-keyed acquisition path rather than adding another store.
- Verified: `GitOperationCompletion.refreshDomains` already distinguishes branch, status, history, stash, and cache effects. Current sidebar and Changes-pane mutation call sites discard the returned completion and derive their own refresh behavior.
- Verified: `GitFocusedRepoRuntimeModel` already retains same-repository snapshots, tracks resolved context generation, source pane, provider generation, workspace, and tab, and rejects mismatched refresh results. These remain the sidebar publication guard.
- Verified: `ChangesPaneRuntimeModel` already owns immutable captured repository identity, pane generation, current source mode, last-safe document, cancellation, and pane-specific diff acquisition. It currently acquires status directly before each diff refresh.
- Verified: `BonsplitWorkspaceTabSurface.isVisiblePaneContentID` exposes actual selected tab-in-pane visibility. `ActionContextSnapshot.activePanelMode` is `nil` when the right sidebar is hidden, so existing context projection can bound Git-sidebar demand.
- Verified: `LocalFileWatchService` and `FileWatchCoalescer` provide useful production and deterministic-test patterns, including explicit `stop()`. Existing `LocalFileWatchScope` cannot represent Git administrative paths outside the worktree, and its FSEvents mapping collapses dropped and root-changed flags into a generic rescan. Git therefore needs Git-owned watch contracts and event detail; do not force Git paths into file-preview scopes.
- Verified: production Swift sources under current module directories are included automatically by `Package.swift` and `project.yml`. New component test files under `IbudoTests` require explicit `IbudoComponentTests` membership and exclusion from `IbudoUnitTests`, followed by `just generate`.
- Verified: runtime teardown currently stops file watchers and diff runtimes through `SessionLifecycleRuntimeCoordinator`; Git watch and refresh teardown must join that lifecycle.
- Reconciled freshness: `GitRepositoryStore` still defaults `staleAfter` to 10 seconds, but expiry is metadata only. This plan adds no expiry timer, interval polling, idle polling, or automatic network work.

## Local Command Policy

- Do not commit unless the user explicitly requests it.
- Work on the current branch unless the user explicitly requests a branch.
- Run every Swift, SwiftPM, XcodeGen, Xcode, SwiftLint, and wrapping `just` command outside the sandbox.
- Use `just swiftpm-test` or focused `swift test --filter` selectors for pure contracts and services.
- Use `just focused-test <scheme> <selector>` for app runtime/component coverage so shared DerivedData, serial execution, and `-enableCodeCoverage NO` remain intact.
- Treat a focused selector that executes zero tests as failed evidence.
- Use real temporary Git repositories for Git behavior. Serialize and timeout real watcher tests, use `mktemp -d` or test-owned temporary directories, call `stop()` explicitly, and remove every disposable path.
- Do not place reusable build state or retained artifacts in `/private/tmp`.
- Add new component tests to `project.yml`, exclude them from `IbudoUnitTests`, then run `just generate`.
- After every Swift change, run repository-wide `swiftlint lint --no-cache --only-rule file_length`. It must exit successfully with no error-level findings; split only along cohesive ownership or test-suite boundaries.
- Build the debug app with `just build-debug-app` after runtime composition and watcher lifecycle are wired.
- Manual visual, interaction, focus, and scrolling acceptance remains user-owned.

## File / Ownership Map

- Create: `IbudoCore/Git/GitRepositoryWatchContracts.swift`
  Owns validated watch layouts, watch-source identity, detailed event signals, refresh triggers, repository demand IDs, and consumer receipts.
- Create: `IbudoCore/Git/GitRefreshRoutingPolicy.swift`
  Owns pure event-to-slice/diff-invalidation routing, broad-rescan fallback, lazy History/Stash decisions, and mutation-domain mapping.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/GitRepositoryWatchContractSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/GitRefreshRoutingPolicySwiftPMTests.swift`
- Create: `IbudoServices/Git/GitRepositoryWatchLayoutResolver.swift`
  Owns Git-plumbing resolution and validation of worktree, worktree Git directory, common Git directory, index, HEAD, refs, and packed-refs paths.
- Create: `IbudoServices/Git/GitRepositoryWatchService.swift`
  Owns Git repository watch subscriptions, FSEvents/dispatch-source adaptation, delete/recreate recovery, detailed root/dropped signals, path deduplication, and idempotent stop.
- Create: `IbudoServices/Git/GitRefreshCoalescer.swift`
  Owns repository-keyed scheduled/running/pending state, domain union, immediate promotion, one trailing run, drain hooks, and cancellation.
- Modify: `IbudoServices/Git/GitRepositoryStore.swift`
  Owns repository-keyed per-slice invalidation alongside cached slice state, independent of coordinator-demand lifetime.
- Create: `IbudoServices/Git/GitRefreshDiagnostics.swift`
  Owns bounded redacted trace and Activity Event metadata for watch and refresh coordination.
- Test: focused `IbudoServicesSwiftPMTests` files for layout resolution, watch service, coalescing, and diagnostics.
- Create: `Ibudo/Git/GitRefreshCoordinator.swift`
  Owns runtime repository demand, one shared watch set per canonical repo, shared snapshot acquisition, current-consumer publication, failure deduplication, retry-on-reconcile behavior, and teardown.
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`, `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`, and `Ibudo/Git/GitFocusedRepoMutationCoordinator.swift`
  Route sidebar context/manual/mutation/History-tab refresh through the coordinator, replace private invalidation tracking with canonical store state, and preserve existing sidebar receipt guards and presentation.
- Modify: `Ibudo/Runtime/ChangesPaneRuntimeDependencies.swift`, `Ibudo/Runtime/ChangesPaneRuntimeModel.swift`, its cohesive extensions, and `Ibudo/Runtime/DiffRuntimeCoordinator.swift`
  Route status requests through shared acquisition, expose visible captured-pane receipts, and reacquire pane-specific diffs after accepted status.
- Modify: `Ibudo/Runtime/GitRuntimeCoordinator.swift`
  Reconciles visible sidebar and captured-pane demand from current workspace/tab/surface state.
- Modify: `Ibudo/RuntimeComposition/GitRuntimeComposition.swift`, `Ibudo/RuntimeComposition/RuntimeLaunchInputs.swift`, `Ibudo/RuntimeComposition/RuntimeLaunchComposition.swift`, `Ibudo/Runtime/IbudoRuntime.swift`, `Ibudo/Runtime/SessionLifecycleRuntimeCoordinator.swift`, and `Ibudo/RuntimeLaunchBootstrap.swift` as required by the final injectable composition.
- Test: create `IbudoTests/GitRefreshCoordinatorTests.swift` and cohesive extensions; extend current Git-context, Changes-pane, composition, SSH privacy, session lifecycle, and restore suites only where their existing ownership applies.
- Test: create `IbudoTests/GitRepositoryWatchProductionSmokeTests.swift` for opt-in real repository and watcher evidence.
- Modify: `project.yml`; generated `Ibudo.xcodeproj/project.pbxproj` only through `just generate`.
- Create after all verification passes: `docs/specs/2026-07-23-ibudo-git-changes-06-completion.md`.
- Modify after all verification passes: `docs/specs/2026-06-02-ibudo-task-completion.md`.

Preferred file names may adapt to existing module naming if ownership and target boundaries remain equivalent. Do not add source files to `project.yml` merely because they are new; current production source directories are recursive.

## Explicit Non-Goals

- Do not add History or stash mutations, branch workflows, GitHub/`gh` workflows, pull-request state, or downstream `.07`-`.09` UI.
- Do not run fetch, pull, push, publish, or any automatic network operation.
- Do not add remote Git, remote file watching, SFTP, remote helper Git reads, or local interpretation of remote path strings.
- Do not add cache-expiry timers, fixed-interval polling, idle polling, automatic fetch, or a timer tied to `staleAfter`.
- Do not persist watcher layouts, subscriptions, events, pending domains, refresh tasks, consumer receipts, failure-dedup keys, repository snapshots, or diff payloads.
- Do not add new Git-sidebar or Changes-pane controls, diff modes, renderer behavior, staging granularity, destructive actions, or visual redesign.
- Do not replace Git CLI truth with libgit2 or filesystem-derived status.
- Do not create a generic refresh framework for unrelated services or rewrite the completed file-preview watcher.
- Do not add large-repository profiling, adaptive debounce, dynamic watcher budgets, speculative incremental status parsing, or broad Git-internal noise filtering.

## Resource And Failure Safety

- Watchers are read-only resource holders. They must not write, delete, rename, chmod, stage, reset, commit, or otherwise mutate repository contents.
- Git watch-layout resolution and automatic refresh use non-mutating Git reads only.
- Watcher startup validates the exact canonical local repository and every resolved absolute local path before opening subscriptions.
- `stop()` is idempotent and closes streams, file descriptors, dispatch sources, consumer tasks, scheduled work, in-flight refresh tasks, and pane-specific follow-up tasks owned by the removed demand.
- Removing the final demand invalidates ownership synchronously before asynchronous cleanup, so late watcher or Git results cannot publish.
- Startup, stream, layout-recovery, and automatic-refresh failure preserve the last-known-good store snapshot and last-safe Changes document.
- A failed watcher registration creates no partial durable state and does not retry in a tight loop. A later lifecycle reconcile may retry after the relevant scope changes or restarts.
- Mutations remain serialized by `GitOperationQueue`, are not automatically retried, and trigger refresh only after returning a successful `GitOperationCompletion`.
- Real watcher tests operate only on test-owned temporary repositories and must clean up after explicit watcher stop.

## Task 1: Git Watch, Demand, Receipt, And Routing Contracts

**Goal:** Pure contracts describe Git-resolved watch layouts, repository demand, refresh receipts, detailed watcher events, refresh-domain union, and local-only routing without starting watchers or Git commands.

**Files / Ownership:**

- Create: `IbudoCore/Git/GitRepositoryWatchContracts.swift`
- Create: `IbudoCore/Git/GitRefreshRoutingPolicy.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/GitRepositoryWatchContractSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/GitRefreshRoutingPolicySwiftPMTests.swift`
- Modify: `IbudoCore/Git/GitContracts.swift` only if a small existing shared type must gain a cohesive conformance; do not place the new contract family into this already-large file.

**Contract Delta:**

- Add a canonical repository watch layout that distinguishes worktree root, worktree-specific Git directory, common Git directory, index, HEAD, refs directory, and packed-refs.
- Add typed watch-source roles so overlapping physical paths can be deduplicated without losing index, HEAD, refs, packed-refs, stash-ref, or worktree implications.
- Add detailed event signals for worktree content, index replacement, HEAD replacement, refs, packed refs, stash ref, root changed, dropped detail, unknown, stream finish, and failure.
- Add `context`, `watcher`, `manual`, and `mutation` refresh triggers.
- Add a refresh effect that unions repository slices, active-diff invalidation, materialized-slice policy, operation IDs, and event/request counts.
- Relocate the existing `GitRepositoryRefreshSlice` and `GitOperationRefreshDomain` declarations into the new core contract file without changing their type names, cases, or raw values, so pure routing can use the shipped domains without reversing module dependencies.
- Add sidebar receipts carrying workspace, tab, source pane, resolved context generation, provider generation, and canonical repo.
- Add Changes-pane receipts carrying pane content ID, captured repository identity, pane acquisition generation, and active source mode.
- Keep acquisition identity separate from publication receipts so one stale consumer does not cancel useful work for another current consumer.
- Map worktree/index to working tree plus active diffs; HEAD/refs to working tree, active diffs, and History invalidation; packed refs to working tree, active diffs, History/Stash invalidation; stash ref to Stash invalidation.
- Map root-changed, dropped, unknown, and unclassifiable signals to broad refresh of currently materialized slices plus active diffs.
- Map `GitOperationCompletion.refreshDomains` to repository slices and active-diff invalidation without view-owned mutation policy.
- Reject empty, relative, NUL-bearing, remote-like, malformed, and repository-mismatched paths before they can become watch contracts.

**Required Evidence:**

```sh
swift test --filter IbudoCoreSwiftPMTests.GitRepositoryWatchContractSwiftPMTests
swift test --filter IbudoCoreSwiftPMTests.GitRefreshRoutingPolicySwiftPMTests
```

- Before implementation, selectors are expected to fail because the contracts do not exist.
- After implementation, both selectors execute nonzero tests and pass.
- Tests prove every event-routing row from the source specification, domain union, lazy versus materialized History/Stash behavior, mutation-domain mapping, receipt identity, and local-only path rejection.

**Implementation Guidance:**

- Keep these types in `IbudoCore`; they must not import AppKit, CoreServices, `IbudoServices`, or runtime models.
- Use existing `GitRepositoryID`, `GitOperationID`, workspace/tab/pane IDs, `GitRepositoryRefreshSlice`, and `GitOperationRefreshDomain` rather than string duplicates where module direction allows.
- Prefer immutable value types that are `Sendable`, `Equatable`, and `Hashable`; add `Codable` only where diagnostics or test fixtures need it.

**Allowed Freedom:**

- Split layout, receipt, and routing values into additional cohesive files if `file_length` requires it.
- Internal enum case names may adapt while preserving serialized values only where serialization is actually required.

**Do Not Change:**

- Existing file-preview watch scopes or routing policy.
- Existing Git snapshot, mutation, pane persistence, renderer, or action contracts.
- `staleAfter` semantics.

**Replan If:**

- The contracts require filesystem reads or a dependency outside `IbudoCore`.
- A required receipt field cannot be obtained from the current sidebar or Changes-pane runtime without changing the approved identity contract.

## Task 2: Git-Resolved Watch Layout And Production Watch Service

**Goal:** Resolve and watch ordinary repositories, linked worktrees, `.git` files, and shared refs through a Git-owned, local-only, explicitly stoppable service.

**Files / Ownership:**

- Create: `IbudoServices/Git/GitRepositoryWatchLayoutResolver.swift`
- Create: `IbudoServices/Git/GitRepositoryWatchService.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryWatchLayoutResolverSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryWatchServiceSwiftPMTests.swift`
- Create/Test: `IbudoTests/GitRepositoryWatchProductionSmokeTests.swift`
- Modify: `project.yml` for the component smoke test only.
- Modify: `Package.swift` only if the existing `IbudoServices` CoreServices linkage is insufficient; current linkage is expected to be sufficient.

**Contract Delta:**

- Resolve layout through Git plumbing equivalent to `rev-parse --absolute-git-dir`, `--git-common-dir`, and `--git-path` for index, HEAD, refs, packed-refs, and stash refs.
- Normalize relative Git output against the explicit canonical repository root and accept only absolute local paths.
- Confirm the resolved worktree identity still matches the requested canonical repository before creating watchers.
- Treat admin paths outside the worktree, `.git` files, linked-worktree directories, shared refs, missing packed refs, unborn HEAD, and delete/recreate flows as valid layouts.
- Trust administrative paths returned by the validated Git resolver even when they are not lexically contained by the worktree; do not weaken canonical repository identity checks.
- Recursively watch worktree content with FSEvents file-event detail and the required root-change signal.
- Watch index, HEAD, refs, packed-refs, and stash-ref locations with delete/recreate recovery; use the common Git directory for shared refs.
- Deduplicate overlapping physical sources while retaining their logical roles for routing.
- Preserve dropped, root-changed, unknown, and detailed file flags rather than collapsing them before Git routing.
- Expose a narrow async subscription returning typed Git watch events/failures and an idempotent synchronous `stop()`.
- Watch callbacks do no Git reads, status parsing, directory enumeration, store mutation, Activity Event writes, or UI work.

**Required Evidence:**

```sh
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryWatchLayoutResolverSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryWatchServiceSwiftPMTests
IBUDO_REAL_FILE_WATCHER_SMOKE=1 just focused-test IbudoComponentTests IbudoComponentTests/GitRepositoryWatchProductionSmokeTests
```

- Resolver tests use real temporary repositories for ordinary, linked-worktree, `.git` file, missing packed-refs, unborn HEAD, and repository-mismatch cases.
- Fake-source service tests prove detailed flag preservation, delete/recreate recovery contracts, deduplication, stream failure, finish, cancellation, and idempotent stop.
- The opt-in smoke suite is serialized and timeout-bounded. It proves tracked/untracked worktree events, external index changes, HEAD/ref changes, linked-worktree/common-ref observation, and cleanup after stop.
- Test teardown proves no temporary repository or active watcher remains.

**Implementation Guidance:**

- Reuse `GitCommandRunning` and its cancellation behavior for layout resolution.
- Reuse proven local file-watch implementation patterns where their semantics match, but keep Git-specific scope and event contracts. Do not widen `LocalFileWatchScope` to accept Git admin paths.
- Use bounded Git command output and structured `GitContractError` or a task-specific typed resolver error.
- Keep root-change and dropped-event classification observable to the coordinator.

**Allowed Freedom:**

- Use one FSEvents stream for deduplicated directory roots plus narrow dispatch sources where required for file replacement recovery, or multiple subscriptions if cleanup and event semantics remain deterministic.
- A missing optional path may be watched through its nearest valid administrative ancestor if tests prove delete/recreate recovery and routing remains precise.

**Do Not Change:**

- File-tree or preview watcher behavior and scopes.
- Repository contents, refs, index, config, hooks, or user Git settings.
- Network state.

**Replan If:**

- Git plumbing cannot reliably resolve one required path for linked worktrees or submodules.
- The selected watcher primitive cannot preserve root-changed/dropped signals or recover delete/recreate without polling.
- A production watcher requires a new target/framework dependency not covered by current `IbudoServices` ownership.

## Task 3: Repository-Keyed Coalescing, Promotion, And Shared Acquisition

**Goal:** One deterministic state machine per canonical repository unions refresh effects, promotes manual/mutation work, runs one shared acquisition, and schedules at most one immediate trailing pass.

**Files / Ownership:**

- Create: `IbudoServices/Git/GitRefreshCoalescer.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRefreshCoalescerSwiftPMTests.swift`
- Modify: `IbudoServices/Git/GitRepositoryRefreshService.swift` only for the minimum cancellable/shared-call seam required by the coordinator.
- Modify: `IbudoServices/Git/GitRepositoryStore.swift` for repository-keyed per-slice invalidation that survives removal of the final coordinator demand.
- Modify/Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryRefreshServiceSwiftPMTests.swift`
- Modify/Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryStoreSwiftPMTests.swift` only for invalidation lifetime, final generation, and late-result evidence.

**Contract Delta:**

- Implement per-repository `idle -> scheduled -> running -> idle/trailing` state.
- Use the existing 275 ms duration as the initial watcher coalescing default; keep it injectable and not an acceptance timing threshold.
- Union slices, active-diff invalidation, triggers, operation IDs, receipts, and event/request counts across scheduled and running work.
- Allow at most one shared repository acquisition per canonical repository.
- Events arriving while acquisition runs produce one trailing run with the union of pending effects.
- Manual and successful mutation requests promote scheduled watcher work immediately and never start a fresh debounce delay.
- A same-repository manual or mutation request received during acquisition gets one immediate trailing point-in-time run.
- Different repositories may acquire concurrently.
- Removing final demand, replacing repository identity, or superseding work with an incompatible generation cancels scheduled and active work; cooperative cancellation still requires store generation checks before acceptance.
- Record routed History/Stash invalidation against the canonical repository store even when those slices are unmaterialized; removing final demand clears coordinator/coalescer state but not these cache-owned invalidation markers.
- An accepted slice refresh clears only the refreshed slice's invalidation. Failed, cancelled, or stale refreshes clear none, and accepting one slice does not clear another slice's marker.
- Provide deterministic manual scheduling and drain hooks for tests without wall-clock sleeps.
- Keep `GitRepositoryRefreshService` as the only reader of working tree, History, and Stash snapshots.

**Required Evidence:**

```sh
swift test --filter IbudoServicesSwiftPMTests.GitRefreshCoalescerSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryRefreshServiceSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryStoreSwiftPMTests
```

- Tests prove burst union, no lost index/HEAD implications, one active acquisition per repo, one trailing pass, immediate promotion, different-repo concurrency, cancellation, drain behavior, and late-result rejection.
- Tests prove History/Stash are refreshed immediately only when materialized and otherwise remain cached but invalidated.
- Tests prove repository-keyed History/Stash invalidation survives final-demand removal and that accepted refresh clears only its accepted slice.
- Tests prove cache freshness expiry alone never submits work.

**Implementation Guidance:**

- Prefer an actor for the repository state machine and an injectable scheduler patterned after `FileWatchCoalescer`.
- Store pending refresh effects, not only the latest event.
- Return accepted `GitRepositoryRefreshOutcome` plus the effective routed request to the runtime coordinator; do not publish to UI models in `IbudoServices`.
- Preserve store slice generations as the final acquisition acceptance gate.

**Allowed Freedom:**

- Keep scheduling and acquisition in one cohesive type or split them if actor isolation and tests are clearer.
- Adapt internal task-token and waiter shapes to Swift concurrency conventions.

**Do Not Change:**

- Git parsers, mutation queue serialization, cache persistence, or user-visible state.
- Do not add a second snapshot cache or a polling loop.

**Replan If:**

- `GitRepositoryRefreshService` cannot be made cancellable without bypassing `GitRepositoryStore`.
- Per-slice service behavior makes one-repo mutual exclusion lose last-known-good values or store generation safety.

## Task 4: Runtime Demand, Watch Lifecycle, And Sidebar Publication

**Goal:** The visible Git sidebar and visible captured Changes panes register shared repository demand; hidden/background/remote surfaces release it; context, watcher, and manual sidebar requests publish only through current receipts.

**Files / Ownership:**

- Create: `Ibudo/Git/GitRefreshCoordinator.swift`
- Create: `IbudoServices/Git/GitRefreshDiagnostics.swift`
- Modify: `Ibudo/Runtime/GitRuntimeCoordinator.swift`
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
- Modify: `Ibudo/RuntimeComposition/GitRuntimeComposition.swift`
- Modify: `Ibudo/RuntimeComposition/RuntimeLaunchInputs.swift`
- Modify: `Ibudo/RuntimeComposition/RuntimeLaunchComposition.swift`
- Modify: `Ibudo/Runtime/IbudoRuntime.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift` for test injection if the existing input assembly requires it.
- Create/Test: `IbudoTests/GitRefreshCoordinatorTests.swift` and cohesive lifecycle/routing extensions.
- Extend/Test: `IbudoTests/RuntimeLaunchBootstrapGitContextTests+RefreshAndPanel.swift`
- Extend/Test: `IbudoTests/RuntimeLaunchBootstrapGitContextTests+StaleResultsAndFailures.swift`
- Extend/Test: `IbudoTests/RuntimeLaunchBootstrapGitSSHPrivacyTests.swift`
- Modify: `project.yml`.

**Contract Delta:**

- Reconcile demand from the selected workspace tab's visible Git sidebar and every actually visible captured Changes pane in that selected tab.
- Use canonical repository root as the shared coordinator key.
- Multiple consumers of one repository share one watch layout, subscription set, coalescer state, and snapshot acquisition.
- Register and start the watch set before submitting the surface's immediate catch-up refresh. An event received during catch-up becomes trailing work.
- Hidden sidebar, non-Git mode, background workspace/tab, hidden Changes pane, closed pane, unavailable repo, and app teardown remove their demand.
- Final-demand removal synchronously invalidates receipts, stops subscriptions, cancels scheduled/running work, and clears repository failure-dedup state.
- A visible captured local Changes pane remains valid demand when terminal focus moves to another local or remote pane.
- A followed SSH/remote context removes sidebar demand and never calls layout resolution, watcher creation, or local Git.
- A validated manual command may submit one immediate repository refresh without creating persistent watcher demand.
- Route sidebar context resolution/rebind and manual refresh through `GitRefreshCoordinator`; keep existing cache retention and `GitFocusedRepoRuntimeModel` publication guards.
- Route History-tab selection through `GitRefreshCoordinator`; on a later visit, acquire each cache-invalidated History/Stash slice through the shared repository path before clearing its marker.
- Treat canonical store invalidation as the single authority; do not retain a private runtime-model invalidation set or a competing direct History/Stash refresh path.
- Sidebar manual refresh requests working tree and, when the History tab is selected, the currently presented History/Stash slices.
- Sidebar receipt validation continues to require workspace, tab, source pane, context generation, provider generation, and canonical local repo.
- Root-changed events invalidate the old watch layout, stop old subscriptions, revalidate repository identity, reinstall while demand remains, and submit broad catch-up work.
- Stream finish/failure clears the active registration so later lifecycle reconcile can restart it.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/GitRefreshCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitSSHPrivacyTests
```

- Tests prove visible sidebar demand, sidebar hide/mode/tab/workspace release, shared same-repo demand, watch-before-catch-up ordering, event-during-catch-up trailing work, remote exclusion, root recovery, and lifecycle restart after finish/failure.
- Tests prove HEAD/ref and stash events during Changes-only demand leave their respective unmaterialized slices invalidated after the Changes pane closes and final demand is removed; reopening the sidebar and visiting History catches up through shared coordinator acquisition.
- Tests prove source-pane, provider-generation, context-generation, workspace-tab, and repo-retarget changes reject stale publication without discarding work still useful to another consumer.
- Tests prove safe cached sidebar rows remain visible during automatic/manual revalidation and scoped failure.

**Implementation Guidance:**

- Use `ActionContextSnapshot.activePanelMode` for sidebar visibility and `BonsplitWorkspaceTabSurface.isVisiblePaneContentID` for actual captured-pane visibility.
- Keep watcher events internal; do not send them through `ActionDispatcher`.
- Let the app runtime coordinator own consumer callbacks and Activity Events; keep the services layer UI-agnostic.
- Schedule demand reconciliation on the same context, sidebar, workspace/tab, pane-layout, visibility, restore, and close transitions that already schedule Git or diff runtime reconciliation.

**Allowed Freedom:**

- The runtime coordinator may accept demand snapshots from `GitRuntimeCoordinator` and `DiffRuntimeCoordinator`, or a single reconciler may derive both, provided ownership has no cyclic dependency and tests prove ordering.
- Injectable production watcher/layout/refresh closures may live in `RuntimeLaunchInputs.Git` or a cohesive assembly type.

**Do Not Change:**

- Git panel controls, tree presentation, commit draft behavior, action IDs, or panel layout.
- Captured Changes-pane identity or sidebar follow-mode semantics.
- Remote capability contracts.

**Replan If:**

- Actual pane visibility cannot be observed without treating background tabs as visible.
- Runtime construction requires a dependency cycle between Git and diff coordinators.
- A sidebar request cannot retain all currently required receipt identity through the shared coordinator.

## Task 5: Shared Status, Captured-Pane Diff Reacquisition, And Mutation Fan-Out

**Goal:** Sidebar and Changes consumers share accepted status acquisition, while each current visible captured pane independently reacquires only its own active diff and successful mutations refresh every current consumer.

**Files / Ownership:**

- Modify: `Ibudo/Runtime/ChangesPaneRuntimeDependencies.swift`
- Modify: `Ibudo/Runtime/ChangesPaneRuntimeModel.swift`
- Modify: `Ibudo/Runtime/ChangesPaneRuntimeModel+FileDiffLoading.swift`
- Modify: `Ibudo/Runtime/ChangesPaneRuntimeModel+StateSynchronization.swift`
- Modify: `Ibudo/Runtime/DiffRuntimeCoordinator.swift`
- Modify: `Ibudo/Git/GitFocusedRepoMutationCoordinator.swift`
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
- Modify: `Ibudo/RuntimeComposition/GitRuntimeComposition.swift`
- Extend/Test: `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests.swift`
- Extend/Test: `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests+Loading.swift`
- Extend/Test: `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests+Recovery.swift`
- Extend/Test: `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests+StateSynchronization.swift`
- Extend/Test: `IbudoTests/RuntimeLaunchBootstrapChangesPaneCompositionTests.swift`
- Extend/Test: `IbudoTests/RuntimeLaunchBootstrapGitContextTests+MutationsAndCommit.swift`

**Contract Delta:**

- Route Changes-pane status requests through the shared repository coordinator rather than calling `GitRepositoryRefreshService` directly.
- Changes-pane manual refresh requests working tree immediately, then reacquires only that pane's current active diff after accepted status.
- After an accepted working-tree outcome, publish the snapshot to the current followed sidebar and each current visible captured Changes pane for that repository.
- A Changes pane accepts publication only for the same pane ID, immutable repository identity, current acquisition generation/source mode, and open runtime model.
- Reacquire each accepted visible pane's active diff through its existing pane-owned diff service and generation checks.
- Different visible panes may reacquire different active source modes.
- Hidden panes do not acquire diffs and catch up when visible again.
- Watcher refreshes never retarget captured panes and never recreate the pane WebView solely for refresh.
- Keep last-safe document, selection reconciliation, file rail state, scroll/focus restore intent, and current source mode during watcher/manual/mutation revalidation.
- Preserve `GitOperationCompletion` through mutation adapters. Submit its exact refresh domains and operation ID immediately after success.
- Stage/unstage normally refresh working tree and every visible current Changes diff for the repo.
- Commit refreshes branch/status/active diffs and invalidates or refreshes History according to current materialization.
- The initiating surface does not perform a private second status refresh after mutation.
- Closing one pane cancels only its pane diff work and removes its demand; shared repository work continues for remaining consumers.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/GitRefreshCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapChangesPaneTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapChangesPaneCompositionTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
```

- Tests prove one shared status acquisition for sidebar plus Changes pane, current multi-pane diff fan-out, hidden-pane suppression/catch-up, pane-close cancellation isolation, and no captured retargeting after focus changes.
- Tests prove stage/unstage and commit use returned completion domains, bypass watcher delay, refresh non-initiating visible consumers, and do not wait for a confirming filesystem event.
- Tests prove cancelled or late pane work cannot replace a newer document, failure, or pending mutation state.

**Implementation Guidance:**

- Keep accepted status delivery and diff acquisition as separate steps.
- Add a narrow `ChangesPaneRuntimeModel` entry point for an accepted shared status snapshot instead of duplicating its projection/diff pipeline in the Git coordinator.
- Keep `DiffRuntimeCoordinator` as the owner of visible Changes runtime models and renderer handles.
- Return `GitOperationCompletion` from Changes mutation dependencies rather than converting success to `Void`.

**Allowed Freedom:**

- Preferred method and callback names are adaptable to current model style.
- Pane visibility bookkeeping may be driven by render requests or surface-registry queries if stale hidden state is deterministically cleared.

**Do Not Change:**

- Diff renderer schema, source modes, file-action eligibility, persistence payloads, or WebKit presentation.
- Mutation command arguments, destructive action scope, hunk/line staging, or operation queue semantics.

**Replan If:**

- Shared accepted status cannot enter the current Changes projection without starting another status refresh.
- Visibility changes cannot trigger catch-up without recreating the renderer.
- Preserving mutation completion domains requires changing public command/action contracts outside Git runtime composition.

## Task 6: Diagnostics, Failure Deduplication, Cancellation, And Recovery Evidence

**Goal:** Runtime traces and bounded Activity Events prove watch/refresh timing, coalescing, cancellation, rescan recovery, stale rejection, and safe failure behavior.

**Files / Ownership:**

- Modify: `IbudoServices/Git/GitRefreshDiagnostics.swift`
- Modify: `Ibudo/Git/GitRefreshCoordinator.swift`
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift` only to reconcile existing sidebar traces with coordinator traces.
- Modify: `Ibudo/Runtime/ChangesPaneRuntimeDiagnostics.swift` only for accepted shared-status/cancellation phases not already represented.
- Create/Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRefreshDiagnosticsSwiftPMTests.swift`
- Extend/Test: `IbudoTests/GitRefreshCoordinatorTests.swift` and diagnostics-focused extensions.
- Extend/Test: `IbudoTests/RuntimeLaunchBootstrapGitContextTests+StaleResultsAndFailures.swift`
- Extend/Test: `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests+Diagnostics.swift`
- Extend/Test: `SwiftPMTests/IbudoDiagnosticsSwiftPMTests/RuntimeTraceRedactorSwiftPMTests.swift` only if new metadata exposes a redaction boundary.

**Contract Delta:**

- Emit the specification's `git.watch.*` and `git.refresh.*` trace names for subscription lifecycle, event receipt, rescan, request, coalescing, start, cancellation, completion, failure, and stale discard.
- Include bounded trigger, slices, active-diff flag, generations, current consumer IDs, operation family/ID, consumer count, coalesced count, cache state, duration, and diagnostic/rejection reason where applicable.
- Use opaque repository identity by default and bounded display paths only where existing failure presentation needs them.
- Never record raw Git output, patch/file contents, terminal output, watcher payload dumps, unbounded absolute paths, environment values, credentials, or secrets.
- Deduplicate watcher and automatic-refresh failure Activity Events by canonical repository identity plus diagnostic code.
- Clear the dedup key after successful refresh or watcher restart.
- Keep routine coalescing, cancellation, and stale rejection trace-only.
- Preserve last-known-good sidebar slices and last-safe Changes documents for watcher/layout/automatic-refresh failure.
- Keep current manual and mutation failures actionable through existing inline and Activity Event presentation; do not automatically retry mutations.
- Ensure a discarded result cannot clear a newer pending refresh, failure, mutation, or presentation state.

**Required Evidence:**

```sh
swift test --filter IbudoServicesSwiftPMTests.GitRefreshDiagnosticsSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/GitRefreshCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapChangesPaneTests
```

- Tests assert exact trace event names, terminal statuses, bounded attributes, cancellation reasons/durations, coalesced counts, rescan fallback, stale discard, and prohibited-value absence.
- Tests prove one failure Activity Event per repo/diagnostic until success or restart, then permit a later distinct occurrence.
- Tests prove watcher startup/stream/root-recovery failure leaves safe content and manual refresh available.

**Implementation Guidance:**

- Follow `FileWatchDiagnostics`, `RuntimeTraceRecorder`, and existing Git/Changes diagnostic patterns.
- Start timing at coordinator request acceptance and finish every span exactly once.
- Treat cancellation separately from failure.

**Allowed Freedom:**

- Diagnostics builders may live in services or app Git folders according to their dependency needs, but pure redaction/metadata shaping should remain SwiftPM-testable.

**Do Not Change:**

- Runtime trace retention, file location, global Activity Event schema, or diagnostics UI.
- Existing command stdout/stderr redaction policy.

**Replan If:**

- Required correlation cannot be expressed with existing trace attributes without changing the shared trace schema.
- Failure deduplication cannot distinguish watcher restart from repeated delivery of one failure.

## Task 7: Full Lifecycle Verification And Completion Record

**Goal:** Prove the complete catalog exit criteria, resource cleanup, local/remote boundary, build health, and user-owned UI boundary before marking `.06` complete.

**Files / Ownership:**

- Extend/Test: `IbudoTests/GitRefreshCoordinatorTests.swift`
- Extend/Test: current Git-context, Changes-pane, SSH privacy, session restore, and application termination suites.
- Modify: `project.yml`; generate `Ibudo.xcodeproj/project.pbxproj`.
- Create after passing evidence: `docs/specs/2026-07-23-ibudo-git-changes-06-completion.md`
- Modify after passing evidence: `docs/specs/2026-06-02-ibudo-task-completion.md`

**Contract Delta:**

- Restored sidebar and Changes-pane intent creates no durable watcher authority; demand starts only after current local identity and visibility are revalidated.
- App termination stops every Git watch subscription, cancels scheduled/running/trailing work, prevents late publication, and releases pane-specific work.
- Catalog criteria are evidenced for coalescing, targeted mutation refresh, stale focus/repo discard, full sidebar receipt identity, remote exclusion, and timing/cancellation traces.
- Completion documentation records commands, nonzero executed test counts, observed results, temporary-path cleanup, and the manual UI boundary.
- Mark only `git-changes.06` complete after every required command passes.

**Required Evidence:**

```sh
just swiftpm-test
just focused-test IbudoComponentTests IbudoComponentTests/GitRefreshCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapChangesPaneTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
IBUDO_REAL_FILE_WATCHER_SMOKE=1 just focused-test IbudoComponentTests IbudoComponentTests/GitRepositoryWatchProductionSmokeTests
just build-debug-app
swiftlint lint --no-cache --only-rule file_length
git diff --check
test -z "$(git diff --no-index --check /dev/null docs/specs/2026-07-23-ibudo-git-changes-06-design.md 2>&1)"
test -z "$(git diff --no-index --check /dev/null docs/plans/2026-07-23-ibudo-git-changes-06.md 2>&1)"
```

- Every test selector executes nonzero tests.
- Real watcher evidence covers ordinary worktree changes, `git add`, commit/checkout/reset/ref changes, packed stash-ref removal, index/HEAD replacement, linked worktrees, `.git` file layout, root-changed recovery with a subsequent observed event, and dropped-event broad refresh.
- Runtime evidence proves visible-only demand, shared acquisition, mutation fan-out, receipt rejection, remote exclusion, teardown, bounded diagnostics, and safe-content retention.
- `just build-debug-app` reports `** BUILD SUCCEEDED **`.
- SwiftLint exits successfully with no `file_length` errors.
- Whitespace checks produce no output.
- Manual visual and interaction signoff is not claimed by automated evidence.

**Implementation Guidance:**

- Keep real watcher tests isolated behind `IBUDO_REAL_FILE_WATCHER_SMOKE=1`.
- If full SwiftPM evidence is too broad for iteration, use focused selectors until this final task, then run `just swiftpm-test`.
- Record tests that executed separately from targets that only built.
- Write the completion document and tracker change last, then rerun `git diff --check` so those final artifacts are covered.

**Allowed Freedom:**

- Split long component test files along lifecycle, routing, mutation, failure, and production-smoke ownership.

**Do Not Change:**

- Do not mark downstream `.07`, `.08`, `.09`, or `hardening.02` complete.
- Do not claim manual UI acceptance from automated tests or build output.
- Do not add unrelated cleanup to satisfy final checks.

**Replan If:**

- Any catalog exit criterion lacks direct automated or trace evidence.
- A real watcher scenario is flaky without unbounded sleeps or retained temporary artifacts.
- Final `file_length` compliance would require editing unrelated tests or changing lint thresholds.

## Final Verification Checklist

- [ ] Worktree, index, HEAD, refs, packed-refs, stash-ref, root-changed, dropped, and unknown signals route through Git-authoritative refresh.
- [ ] Watcher bursts union domains; one acquisition runs per repo; running work produces at most one trailing pass.
- [ ] Manual refresh and successful mutation completion bypass watcher delay.
- [ ] The visible sidebar and visible captured Changes panes share one watch set and status acquisition per repo.
- [ ] Hidden/background surfaces release demand and catch up when relevant again.
- [ ] Cache-owned History/Stash invalidation survives final-demand removal and the next History-tab visit catches up through shared coordinator acquisition.
- [ ] Sidebar publication validates workspace, tab, source pane, context generation, provider generation, and canonical repo.
- [ ] Captured panes retain immutable repo identity and current pane generation/source mode.
- [ ] Remote contexts start no local watcher, layout resolver, or Git command.
- [ ] Root-change recovery reinstalls the watch layout and observes a later event.
- [ ] Safe cached sidebar slices and last-safe Changes documents survive revalidation and failure.
- [ ] Watcher and refresh traces prove timing, coalescing, cancellation, rescan, failure, and stale discard without sensitive payloads.
- [ ] App teardown stops subscriptions and cancels pending work.
- [ ] No polling, automatic network work, persistence, UI redesign, downstream workflows, or large-repo tuning entered scope.
- [ ] Focused and full verification commands execute and pass.
- [ ] Manual UI acceptance remains user-owned.
