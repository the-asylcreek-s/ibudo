# Ibudo `git-changes.06` Completion

Date: 2026-07-24

Task: `git-changes.06` — Git Refresh And File Watch Coordination

Design: `docs/specs/2026-07-23-ibudo-git-changes-06-design.md`

Plan: `docs/plans/2026-07-23-ibudo-git-changes-06.md`

## Scope Completed

`git-changes.06` is complete.

The shipped coordination layer now provides:

- one repository-keyed local Git watch set shared by current consumers
- bounded repository-keyed coalescing with immediate promotion and one trailing run
- domain-aware sidebar refresh and captured Changes-pane diff reacquisition
- targeted post-mutation fan-out through the shared coordinator
- visible-only demand with revalidated local repository identity
- stale receipt rejection across repository, context generation, source pane, and request identity
- ordinary repository and linked-worktree watch-layout support
- broad refresh recovery for dropped, replaced, deleted, and recreated watch sources
- teardown of subscriptions, scheduled work, in-flight work, and late publication
- bounded redacted watch, refresh, timing, cancellation, and failure diagnostics
- request-derived diagnostics that report the exact lazily materialized slices
- one Changes acquisition-failure Activity for mutation-triggered shared refresh
  failures without duplicating command mutation failures

## Catalog Exit Criteria

The task catalog exit criteria are satisfied:

1. **Rapid filesystem changes are coalesced.**
   Repository-keyed scheduling unions refresh domains, promotes immediate work,
   bounds a running cycle to one trailing run, and drains or cancels owned work.
2. **Mutations refresh only affected data.**
   Mutation completion maps operation families to refresh domains and invalidates
   only the relevant repository slices and pane diff authority.
3. **Stale results do not update current consumers.**
   Sidebar and Changes-pane publication validates the full receipt identity,
   including repository identity, context generation, source pane, request, and
   current demand.
4. **Remote contexts do not create local watchers.**
   Demand begins only after current local repository identity and visibility are
   revalidated; restored intent alone creates no watcher authority.
5. **Timing and cancellation are traceable.**
   Redacted bounded diagnostics cover watch lifecycle, coalescing, acquisition,
   publication, cancellation, retry, failure deduplication, and teardown.

## Boundary Held

The implementation remains within the accepted `.06` boundary:

- no polling loop
- no network or remote Git watcher
- no durable watcher authority or persisted live receipt
- no Changes-pane UI redesign
- no History, stash, branch, commit, push, or pull-request workflow
- no completion claim for downstream `.07`, `.08`, `.09`, or `hardening.02`

## Evidence Map

### Contracts, routing, and services

- `IbudoCore/Git/GitRepositoryWatchContracts.swift`
- `IbudoCore/Git/GitRefreshRoutingPolicy.swift`
- `IbudoServices/Git/GitRepositoryWatchLayoutResolver.swift`
- `IbudoServices/Git/GitRepositoryWatchService.swift`
- `IbudoServices/Git/GitRefreshCoalescer.swift`
- `IbudoServices/Git/GitRefreshDiagnostics.swift`
- `IbudoServices/Git/GitRepositoryStore.swift`

### Runtime coordination

- `Ibudo/Git/GitRefreshCoordinator.swift`
- `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
- `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`
- `Ibudo/Git/GitFocusedRepoMutationCoordinator.swift`
- `Ibudo/Runtime/GitRuntimeCoordinator.swift`
- `Ibudo/Runtime/ChangesPaneRuntimeModel+SharedRefresh.swift`
- `Ibudo/Runtime/ChangesPaneRuntimeModel+StateSynchronization.swift`
- `Ibudo/Runtime/ChangesPaneRuntimeDependencies.swift`
- `Ibudo/Runtime/DiffRuntimeCoordinator.swift`

### Automated evidence

- `IbudoTests/GitRefreshCoordinatorTests.swift`
- `IbudoTests/GitRefreshCoordinatorTests+WatchLifecycle.swift`
- `IbudoTests/GitRepositoryWatchProductionSmokeTests.swift`
- `IbudoTests/RuntimeLaunchBootstrapGitRefreshRuntimeTests.swift`
- `IbudoTests/RuntimeLaunchBootstrapGitRefreshRuntimeTests+Diagnostics.swift`
- `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests+SharedRefresh.swift`
- `IbudoTests/RuntimeLaunchBootstrapGitMutationLifetimeTests.swift`
- focused SwiftPM watch, routing, coalescing, diagnostics, refresh-service, and
  repository-store suites

## Recorded Verification

The required final verification matrix passed:

- `just generate`: generated `Ibudo.xcodeproj` from `project.yml`
- `just swiftpm-test`: 2,251 tests in 214 suites passed
- `just focused-test IbudoComponentTests IbudoComponentTests/GitRefreshCoordinatorTests`:
  25 tests passed
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests`:
  64 tests passed
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapChangesPaneTests`:
  37 tests passed
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests`:
  29 tests passed
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests`:
  139 tests passed
- `IBUDO_REAL_FILE_WATCHER_SMOKE=1 just focused-test IbudoComponentTests IbudoComponentTests/GitRepositoryWatchProductionSmokeTests`:
  3 tests passed
- `just build-debug-app`: `** BUILD SUCCEEDED **`
- `swiftlint lint --no-cache --only-rule file_length`: 44 warning-level
  findings, 0 errors
- `git diff --check`: passed with no output
- `test -z "$(git diff --no-index --check /dev/null docs/specs/2026-07-23-ibudo-git-changes-06-design.md 2>&1)"`:
  passed with no output
- `test -z "$(git diff --no-index --check /dev/null docs/plans/2026-07-23-ibudo-git-changes-06.md 2>&1)"`:
  passed with no output
- `test -z "$(git diff --no-index --check /dev/null docs/specs/2026-07-23-ibudo-git-changes-06-completion.md 2>&1)"`:
  passed with no output

Every focused selector executed a nonzero test count. The opt-in production
smoke directly covered:

- ordinary worktree content changes and `git add`
- commit, checkout, hard reset, and loose-ref changes
- index and HEAD replacement
- packed stash-ref removal through packed-refs replacement
- linked-worktree `.git` file layout, worktree administration, and shared refs
- root-changed recovery, watch reinstallation, and a subsequent observed event
- dropped-event broad refresh through the production watch-service and
  coordinator path

The focused coordinator suite additionally covers two gated removal races:
same-repository remove/re-add preserves the replacement demand and catch-up,
while a superseding unrelated-repository reconcile still drains the removed
repository. Runtime suites cover remote exclusion, receipt identity, visible
demand, teardown, safe-content retention, exact Working Tree and History commit
trace metadata, mutation refresh-failure Activity cardinality, and bounded
diagnostics. SwiftPM trace evidence covers exact History and Stash metadata
after lazy slice materialization.

No task-created temporary build directory or watcher fixture remains. Xcode
verification used the shared DerivedData path from the repository recipes.

## Manual UI Acceptance

Manual acceptance passed in the rebuilt and relaunched `IbudoDebug.app`.
The Git sidebar and Changes pane reflected live create, stage, unstage, and
delete transitions; manual refresh, History revisit, and independent staged
and unstaged modes also remained usable. One existing pane entered an
unavailable renderer state during the first stage attempt. Closing it and
opening a new Changes pane recovered, and that pane completed the full mutation
cycle with successful renderer completions and no further renderer failure.

## Tracker Scope

Only `git-changes.06` is marked complete by this record. Downstream Git work
remains independently tracked.
