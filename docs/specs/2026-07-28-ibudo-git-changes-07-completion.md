# Ibudo `git-changes.07` Completion

Date: 2026-07-29

Task: `git-changes.07` — History And Stash Workflows

Design: `docs/specs/2026-07-28-ibudo-git-changes-07-design.md`

Plan: `docs/plans/2026-07-28-ibudo-git-changes-07.md`

## Scope Completed

`git-changes.07` is complete.

The implemented local workflow now provides:

- bounded operational commit and newest-first stash rows in the existing
  History tab
- exact read-only commit and stash Changes panes backed by captured full object
  identity
- deterministic first-parent commit diffs and stash diffs that include recorded
  untracked content
- one transient Create Stash picker with the five accepted targets and an
  optional message
- queued create, apply, pop, and drop operations scoped by canonical repository
- current dirty-tree confirmation for Apply and Pop and destructive
  confirmation for Drop
- one-use confirmation authority bound to repository, action, stash object, and
  preflight generation
- stale selector, object, row, repository, generation, and replay rejection
  before Git invocation
- immediate status, Stash, and visible working-tree diff refresh after every
  command-started outcome
- last-known-good history, stash, and captured diff retention through refresh,
  mutation, source-unavailable, and renderer failures
- bounded redacted Activity and trace evidence for user-triggered reads and
  mutations
- remote-context exclusion from local Git reads, mutation, watching, and pane
  capture

## Catalog Exit Criteria

The task catalog exit criteria are satisfied:

1. **Recent commits can open captured diff views.**
   Commit rows resolve opaque current presentation targets to exact full object
   identity and open or focus source-specific read-only Changes panes.
2. **The stash list shows newest first.**
   Git reflog order is preserved from delimiter-safe parsing through native
   presentation without view-side sorting.
3. **Apply and Pop confirm when the working tree is dirty.**
   Current clean state proceeds directly; current dirty state requires
   target-bound confirmation and final queued revalidation.
4. **Drop always confirms.**
   Drop always produces a destructive target-specific prompt, and stale,
   mismatched, or replayed authority starts no Git command.
5. **Status refreshes after stash operations.**
   Every command-started success or possible partial failure submits immediate
   status and Stash refresh and fans accepted status truth out to visible
   working-tree panes.

## Boundary Held

The implementation remains within the accepted `.07` boundary:

- no pagination, search, filters, graph, copy, branch, or file-history workflow
- no GitHub, pull-request, remote Git, or network behavior
- no renderer redesign, polling, or speculative cache
- no working-tree mutation controls in commit or stash panes
- no completion claim for `.08`, `.09`, `.10`, or `hardening.02`

## Evidence Map

### Contracts and services

- `IbudoCore/Git/GitHistoryStashContracts.swift`
- `IbudoCore/Git/ChangesPaneContracts.swift`
- `IbudoServices/Git/GitCapturedDiffService.swift`
- `IbudoServices/Git/GitStashMutationService.swift`
- `IbudoServices/Git/GitValidatedUnstagedStashCreator.swift`
- `IbudoServices/Git/GitRepositoryRefreshService.swift`
- `IbudoServices/Git/GitOperationQueue.swift`

### Runtime and presentation

- `Ibudo/Git/GitPanelActionDispatch.swift`
- `Ibudo/Git/GitStashMutationAuthorization.swift`
- `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
- `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`
- `Ibudo/Runtime/GitRuntimeCoordinator.swift`
- `Ibudo/Runtime/ChangesPaneRuntimeModel+CapturedRefresh.swift`
- `IbudoAppShell/Git/GitPanelHistoryView.swift`
- `IbudoAppShell/Git/GitStashCreatePicker.swift`

### Automated evidence

- real-repository history, captured-diff, parser, stash-create, stash-mutation,
  queue, refresh, diagnostics, action, and persistence SwiftPM suites
- `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift` and cohesive
  extensions
- `IbudoTests/GitRefreshCoordinatorTests.swift` and cohesive extensions
- `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests.swift` and cohesive
  extensions
- `IbudoTests/ChangesPaneHostedAppTests.swift`

## Recorded Verification

The required final verification matrix passed:

- `just swiftpm-test`: the XCTest portion executed 23 tests, and Swift Testing
  executed 2,326 tests in 218 suites; all passed
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests`:
  93 tests executed and passed
- `just focused-test IbudoComponentTests IbudoComponentTests/GitRefreshCoordinatorTests`:
  25 tests executed and passed
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapChangesPaneTests`:
  37 tests executed and passed
- `just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests`:
  28 tests executed and passed
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapCapturedChangesPaneTests`:
  15 tests executed and passed
- `just focused-test IbudoIntegrationTests IbudoIntegrationTests/ChangesPaneHostedAppTests`:
  1 app-hosted test executed and passed
- `just diff-renderer-test`: 151 tests in 14 test files passed
- `just diff-renderer-verify`: verified 380 resources and one worker; the
  committed renderer build is fresh
- `just build-debug-app`: `** BUILD SUCCEEDED **`
- `swiftlint lint --no-cache --only-rule file_length`: scanned 1,016 files,
  reported 47 warning-level findings and 0 serious violations, and exited
  successfully
- `git diff --check`: passed with no output
- `test -z "$(git diff --no-index --check /dev/null docs/specs/2026-07-28-ibudo-git-changes-07-design.md 2>&1)"`:
  passed with no output
- `test -z "$(git diff --no-index --check /dev/null docs/plans/2026-07-28-ibudo-git-changes-07.md 2>&1)"`:
  passed with no output

After final-review corrections, the affected focused suites were rerun:
Git-context (93), captured Changes (15), Changes (37), Changes composition (11),
refresh coordinator (25), hosted Changes (1), stash mutation (24), captured
diff (8), Changes contracts (12), and refresh routing (9). The final
manual-refresh correction reran Git-context, captured Changes, Changes, Changes
composition, hosted Changes, captured diff, and Changes contracts. The
file-length lint also passed again. The full SwiftPM, renderer, and debug-build
matrix above was not rerun after these focused corrections.

Every focused selector executed a nonzero test count. Xcode verification used
the repository's shared DerivedData path, serial test execution, and
`-enableCodeCoverage NO`.

The real-repository suites cover all five stash-create targets, ignored-file
exclusion, clean and dirty Apply and Pop, Pop conflict, Drop, stale renumbering,
queue ordering, exact commit parents, recorded untracked stash content, and
exact-source behavior after external mutations. Runtime suites cover retained
lists and documents, action and confirmation authority, changed-state refusal
and reinvocation, refresh fan-out, cancellation, remote exclusion, and redacted
Activity and trace evidence.

## Manual UI Acceptance

Visual placement, picker and confirmation feel, keyboard behavior, focus,
scrolling, and interaction acceptance remain user-owned and are not claimed by
this automated completion record.

## Tracker Scope

Only `git-changes.07` is marked complete by this record. Downstream Git and
hardening work remains independently tracked.
