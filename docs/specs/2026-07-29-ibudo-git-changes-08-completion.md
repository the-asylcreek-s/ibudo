# Ibudo `git-changes.08` Completion

Date: 2026-07-30

Task: `git-changes.08` — Branch Workflows

Design: `docs/specs/2026-07-29-ibudo-git-changes-08-design.md`

Plan: `docs/plans/2026-07-29-ibudo-git-changes-08.md`

## Scope Completed

`git-changes.08` is complete.

The implemented local workflow provides:

- an independent last-known-good branch-list refresh slice with porcelain-v2
  status retained as current-branch authority
- one anchored Git-panel branch picker with captured repository, tab, pane,
  context-generation, and focus identity
- cached typed Branch rows in Root Search with the same action policy as the
  panel picker
- queued local switch, create-and-switch, direct-tracking remote checkout,
  current-branch rename, and non-force local delete operations
- native asynchronous Rename and Checkout As input modals
- exact full-ref and object-ID preflight, one-use delete confirmation, and
  repository-wide pending ownership
- targeted Branch, status, materialized History, and active working-tree diff
  refresh after command-started outcomes
- retained inline feedback plus bounded Activity and runtime-trace evidence
- lifecycle teardown and pending-state reprojection across repository, tab, and
  window retargeting, including removal-backed model replacement and
  application-termination detachment
- remote and SSH exclusion from local branch reads, mutation, watching, picker,
  and modal presentation

## Catalog Exit Criteria

The task catalog exit criteria are satisfied:

1. **Branch switch refuses unsafe dirty-tree cases according to policy.**
   Real-repository tests cover compatible dirt, overwrite-risk refusal, exact
   local refs, and the absence of force, merge, discard, reset, or stash flags.
2. **Create and rename require explicit names.**
   Git-backed validation, exact payload, execution-time `HEAD`, attached and
   detached create, current-only rename, collision, and retained modal-input
   tests cover the accepted behavior.
3. **Delete confirms and disallows deleting the current branch.**
   Target-bound confirmation, cancel, replay, mismatch, final object-ID,
   current, other-worktree, stale-tip, and unmerged refusal tests cover the
   non-force delete path.
4. **Remote branch checkout creates a local tracking branch.**
   Parser, action, duplicate-remote, direct-upstream, derived-name collision,
   and no-fetch tests cover exact cached remote-ref checkout.

## Boundary Held

The implementation remains within the accepted `.08` boundary:

- no fetch, pull, push, publish, or other implicit network behavior
- no force operations, arbitrary-base creation, or detached commit checkout
- no worktree management, branch or range diff, or stash-to-branch behavior
- no GitHub, pull-request, remote Git, persistence, polling, or scale tuning
- no create modal, generic branch modal command, nested picker, renderer
  change, CSS change, or surrounding command-palette layout change

The required scope scan matched only approved exclusions and legitimate
existing test or diagnostic copy. In `.08` branch-family files, `publish`
matches are local model publication methods, and `remote.<name>.fetch` appears
only in test-owned Git fixture configuration. No unauthorized implementation
was found.

## Evidence Map

### Contracts and services

- `IbudoCore/Git/GitBranchContracts.swift`
- `IbudoCore/Git/GitRefreshRoutingPolicy.swift`
- `IbudoServices/Git/GitParsers.swift`
- `IbudoServices/Git/GitRepositoryRefreshService.swift`
- `IbudoServices/Git/GitRepositoryStore.swift`
- `IbudoServices/Git/GitBranchPreflight.swift`
- `IbudoServices/Git/GitRepositoryMutationService.swift`

### Runtime and presentation

- `Ibudo/Git/GitBranchWorkflowCoordinator.swift`
- `Ibudo/Git/GitBranchInputModalCoordinator.swift`
- `Ibudo/Git/GitFocusedRepoRuntimeModel+Branches.swift`
- `Ibudo/Git/GitFocusedRepoRuntimeStore+Branches.swift`
- `Ibudo/RuntimeComposition/GitRuntimeComposition.swift`
- `IbudoCommands/Git/GitBranchActionHandlers.swift`
- `IbudoCommands/RootSearch/GitBranchRootSearchSource.swift`
- `IbudoAppShell/Git/GitBranchPicker.swift`
- `IbudoAppShell/Git/GitPanelView.swift`

### Automated evidence

- branch contract, parser, refresh, store, mutation, queue, action, and Root
  Search SwiftPM suites
- `IbudoTests/GitPanelViewTests.swift`
- `IbudoTests/GitPanelBranchPickerTests.swift`
- `IbudoTests/RuntimeLaunchBootstrapGitContextTests+BranchRuntime.swift`
- `IbudoTests/GitRefreshCoordinatorTests+QueuedBranch.swift`
- `IbudoTests/RuntimeLaunchBootstrapGitSSHPrivacyTests.swift`
- `IbudoTests/RuntimeLaunchBootstrapTraceTests.swift`
- `IbudoTests/GitBranchInputHostedAppTests.swift`
- `IbudoTests/GitBranchModalSessionHostedAppTests.swift`
- `IbudoTests/GitBranchInputShutdownHostedAppTests.swift`
- `IbudoTests/GitBranchPickerDeferredPresentationHostedAppTests.swift`

## Recorded Verification

The final automated matrix produced this evidence:

- `just swiftpm-test`: the XCTest portion executed 23 tests, and Swift Testing
  executed 2,386 tests in 224 suites; all passed
- `just unit-test`: built the unit target and executed 425 tests; all passed
- `just component-test`: built the component target and executed 1,497 tests;
  1,494 passed, 3 opt-in tests were skipped, and none failed
- `just integration-test`: built the hosted integration target and executed
  221 tests according to the generated xcresult; 219 passed, 2 opt-in tests
  were skipped, and none failed
- `just focused-test IbudoIntegrationTests IbudoIntegrationTests/GitBranchInputHostedAppTests`:
  10 branch-specific hosted tests executed and passed, including the mounted
  Git-panel intrinsic branch-button sizing regression
- `just focused-test IbudoIntegrationTests IbudoIntegrationTests/GitBranchModalSessionHostedAppTests`:
  the native-event modal test passed, proving that a background-window click
  is blocked while a real Cancel-button click is dispatched
- `just focused-test IbudoIntegrationTests IbudoIntegrationTests/GitBranchInputShutdownHostedAppTests`:
  the shutdown-specific hosted test executed and passed
- `just focused-test IbudoIntegrationTests IbudoIntegrationTests/GitBranchPickerDeferredPresentationHostedAppTests`:
  6 picker-to-modal lifecycle tests executed and passed, covering the
  production `main-window` routing identity, numeric detached-window identity,
  closed and replaced main-window cancellation, and capture release
- the production `main-window` picker-to-Rename-modal selector passed 10/10
  repeated executions
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests`:
  119 tests executed and passed, including removed-tab model replacement,
  canonical pending-ownership reprojection, and application-termination
  detachment
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests`:
  144 lifecycle and runtime-composition tests executed and passed
- `just build-debug-app`: `** BUILD SUCCEEDED **`
- `swiftlint lint --no-cache --only-rule file_length`: scanned 1,050 files,
  reported 53 warning-level findings and 0 serious violations, and exited
  successfully
- `git diff --check`: passed with no output
- at original completion, the then-approved design SHA-256 matched
  `41384aefc92222374cc3e9cf0281159ef70c53f1e9c1e591871cb1ea473d3cb2`
- the task-catalog diff was empty

Xcode verification used the repository's shared DerivedData path, serial test
execution, and `-enableCodeCoverage NO`. Every `.08` focused selector executed
a nonzero test count.

After the final layout and modal-session corrections, the affected hosted
suites, shutdown behavior, deferred presentation, signed debug build,
file-length lint, and diff check were rerun successfully. A full integration
rerun was also attempted, but it was interrupted after an unrelated existing
SSH credential privacy source-enumeration test stalled while scanning the
filesystem; the last completed full integration run remains the green
219-pass, 2-skip result recorded above.

## Post-Completion Branch-Switch Correction — 2026-07-30

The user approved an amended local-switch contract: selecting an exact local
branch dismisses the picker immediately, while command and reconciliation
failures publish in the Git panel. Mutation reconciliation now retries only
unreconciled slices once through the repository-scoped `GitRefreshCoordinator`,
preserving the operation identity and consumer fan-out.
The amended design SHA-256 is
`27ff3c4c66acdc5f606639a19d819b0fb28b111b2cbe775afe472a9dcecf6625`.

Current verification:

- `GitPanelBranchPickerTests`: 12 tests passed
- `GitPanelViewTests`: 29 tests passed
- `RuntimeLaunchBootstrapGitContextTests`: 120 tests passed
- `GitRefreshCoordinatorTests`: 30 tests passed
- `RuntimeLaunchBootstrapTraceTests`: 18 tests passed
- `GitRepositoryStoreSwiftPMTests`: 17 tests passed
- `GitBranchMutationServiceSwiftPMTests`: 24 tests passed
- `just build-debug-app`: `** BUILD SUCCEEDED **`
- `swiftlint lint --no-cache --only-rule file_length`: scanned 1,051 files,
  reported 55 warning-level findings and 0 serious violations, and exited
  successfully
- `git diff --check`: passed with no output

Manual verification of immediate dismissal and failure presentation remains
user-owned against the rebuilt signed `IbudoDebug.app`.

## Manual UI Acceptance

Computer Use verification ran against exactly one signed `IbudoDebug` process
from the repository's normal shared DerivedData path. It confirmed:

- the `Changes` and `History, Stash, PR` tabs remain directly below the compact
  `main` branch row
- clicking the former oversized empty hit region does not open the picker
- clicking the visible `main` control opens the branch picker
- current-branch Rename and remote Checkout As open their native modals
- the Rename modal blocks background interaction and both modals cancel
  cleanly

The diagnosed layout cause was the AppKit branch button accepting its
`NSViewRepresentable` row's flexible height. The mounted regression measured a
91.5-point rendered height against a 16-point intrinsic height before the
button was constrained with `fixedSize`.

Subjective picker density, keyboard and search feel, focus quality, long-name
readability, feedback clarity, and confirmation wording remain user-owned.

## Post-Completion Remote-Checkout Correction — 2026-07-31

The direct `git.checkout_remote_branch` path now dismisses the picker as soon
as dispatch begins, matching exact local switching while checkout and
reconciliation continue asynchronously. Later failure remains visible in the
Git panel. The separate Checkout As modal still waits for its operation result.

The amended design SHA-256 is
`7d4bc02898bd9efa949dbda73bfb8a182d50ce9e11b90e2b620a7cd2f1fe0958`.

Focused verification:

- `GitPanelBranchPickerTests`: 12 tests passed
- `GitPanelViewTests`: 30 tests passed

## Tracker Scope

Only `git-changes.08` is marked complete by this record. `git-changes.09` and
other downstream work remain independently tracked.
