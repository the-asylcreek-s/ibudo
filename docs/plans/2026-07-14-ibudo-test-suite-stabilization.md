# Ibudo Test Suite Stabilization Implementation Plan

> For agentic workers: execute each task in order and stop to re-plan when a stated boundary is crossed.

**Goal:** Restore a deterministic green run across every automated test suite without weakening current product contracts.

**Architecture:** Keep the accepted focus, file-search, and Git-sidebar behavior unchanged. Correct stale assertions, serialize the resource-sensitive SwiftPM suite, and replace untracked startup/tmux tasks with owned, coalesced work that tests can await.

**Tech Stack:** Swift 6, Swift Testing, XCTest, SwiftPM, Xcode, AppKit, Just

**Source specifications:**

- `docs/specs/2026-07-14-ibudo-native-focus-realization-design.md`
- `docs/specs/2026-07-10-ibudo-file-search-index-performance-followup-design.md`

## Baseline

| Suite | Full-run result | Focused evidence |
| --- | --- | --- |
| SwiftPM | 1,428 tests; 12-14 issues across two runs | Every failing group passes alone; `swift test --no-parallel` passes all 1,428 tests |
| Unit | 411 tests; 1 failure | Git status-bar expectation fails deterministically |
| Component | 1,087 tests; 4 skipped; 25 failing methods | Stale contract assertions plus restored-startup and tmux task-lifecycle races |
| Integration | 145 tests; all pass | No work required |

Logs are under `~/Library/Logs/IbudoDebug/test-sweeps/2026-07-14-*.log`.

## Scope boundaries

- Do not revert or weaken the accepted native-focus realization contract.
- Do not make hidden files searchable through the indexed file-search path.
- Do not restore Git as the active status-bar mode while its sidebar is hidden.
- Do not relax date decoding to conceal a missed file-preview persistence write.
- Do not increase polling timeouts or add sleeps to hide late async work.
- Do not redesign unrelated test infrastructure or change integration behavior.

## Task 1: Make the SwiftPM suite deterministic

**Files:**

- Modify: `justfile`

**Contract:**

- `just swiftpm-test` must invoke `swift test --no-parallel`.
- Focused `swift test --filter ...` iteration remains available.
- Individual tests keep their existing timing assertions; the suite recipe prevents unrelated real-process, filesystem, and socket tests from competing concurrently.

**Evidence:** Two parallel full runs failed in timing- and machine-resource-sensitive groups. Each group passed alone, and an explicit serial run passed all 1,428 tests in 132 suites.

**Verification:**

```sh
just swiftpm-test
```

Re-plan if the serial run still fails; do not loosen the affected performance budgets before identifying a new cause.

## Task 2: Align stale tests with accepted behavior

**Files:**

- Modify: `IbudoTests/AppChromeDescriptorTests.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`

**Contract:**

- A hidden Git sidebar resolves no presented status-bar mode; add or retain a separate assertion that visible Git resolves `.git`.
- `includeHidden` cannot reintroduce records pruned before file-search index creation.
- Production code remains unchanged for both behaviors.

**Evidence:** The Git presentation behavior changed in `a7dea37` while its older assertion remained. The accepted file-search design explicitly prunes hidden/static-noise entries before indexing.

**Verification:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/AppChromeDescriptorTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests/testFileTreePanelSearchQueryUpdatesSelectedRootSnapshot
```

Re-plan if an updated expectation conflicts with a newer product specification.

## Task 3: Update legacy focus tests to assert realization, not intent

**Files:**

- Modify: `IbudoTests/RuntimeLaunchBootstrapTests+WorkspaceTabs.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapTests+PaneActions.swift`
- Modify: `IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift`
- Reuse support from: `IbudoTests/TerminalRuntime/TerminalRuntimeFocusAttachmentTests.swift`

**Contract:**

- A focus request may remain pending until its view is attached to the intended window.
- Keyboard ownership and presentation publish only after AppKit accepts the first responder.
- Tests assert one adapter focus attempt rather than the removed blind next-run-loop replay.
- No production focus behavior changes unless an updated, correctly hosted test exposes a real defect.

**Verification:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testCoordinatorKeyboardOwnerStaysPendingWhenBonsplitSurfaceIsCreatedLater
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testCoordinatorPaneFocusAttemptsTerminalFocusOnce
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testPaneFocusKeepsKeyboardOwnershipPendingWithoutAttachedTerminalHost
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testPaneSplitRightKeepsKeyboardOwnershipPendingWithoutAttachedTerminalHost
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeClosePolicyTests/testShellExitDoesNotBlindlyReplaySelectedTerminalFocusAfterCloseSettles
just focused-test IbudoIntegrationTests IbudoIntegrationTests/TerminalRuntimeFocusAttachmentTests
```

Re-plan if an attached intended-window host still cannot realize focus or publish ownership.

## Task 4: Own and coalesce restored-startup reconciliation

**Files:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify if ownership belongs at the store boundary: `Ibudo/FilePreview/FilePreviewRuntimeStore.swift`
- Modify if ownership belongs at the store boundary: `Ibudo/FileTree/FileTreeRuntimeStore.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift`
- Modify as needed: `IbudoTests/RuntimeLaunchBootstrapFilePreviewTests.swift`
- Modify as needed: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`

**Contract:**

- Restored startup must not launch both pre-publication and post-publication reconciliation for the same state.
- File-preview and file-tree reconciliation each have at most one active operation per runtime; a request arriving during work coalesces into one required rerun.
- Tests and callers that need completion can await the owned operation rather than guessing when an unstructured task finishes.
- Successful preview loading schedules and completes the durable metadata projection before completion is observed.
- Missing file-tree roots settle to their terminal failure/empty state instead of remaining `.loading`.

Prefer the existing `isReconciling...` plus `needs...` pattern used by file-watch reconciliation. Keep runtime publication ordering explicit so work never depends on a runtime that has not yet been installed.

**Evidence:** The focused session-restore class fails five methods, including duplicate loader calls, unresolved preview state, and a sidebar stuck loading. Bootstrap currently schedules reconciliation before runtime publication, schedules it again afterward, and tests can start a third reconciliation directly. The numeric `createdAt` decode error is the untouched fixture payload, showing that the expected persistence projection did not win the race.

**Verification:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
```

Re-plan if duplicate work remains after all reconciliation entry points share the same owner; trace the remaining caller before adding another guard.

## Task 5: Give tmux refresh and dispatch work an awaitable lifecycle

**Files:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapTmuxTests.swift`
- Modify as needed: `IbudoTests/RuntimeLaunchBootstrapNavigationTests.swift`

**Contract:**

- Preserve production fire-and-forget action responsiveness where explicitly tested.
- Track scheduled refresh work by pane, coalesce redundant refreshes, and clear ownership only after completion or cancellation.
- Expose a narrow completion/drain seam to tests so command-runner resets and assertions happen after relevant work settles.
- `currentActionContext()` must not leave invisible work that can mutate the next assertion without an observable lifecycle.
- Tests await completion signals; they do not sleep or increase one-second polling gates.

**Evidence:** A representative async tmux test passes alone, while the 64-test class fails 17 methods and records late command sequences after `runner.resetCommands()`. `scheduleTmuxContextRefreshIfNeeded` launches unstructured main-actor tasks and retains only a pane-ID set, not a task handle or completion boundary.

**Verification:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests
```

Re-plan if unexpected commands remain; instrument their originating task rather than broadening the drain seam.

## Task 6: Resolve residual failures and run the complete gate

First rerun the formerly failing non-tmux component cases:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests/testFileTreeRefreshActionRetriesFailedActiveRootSearch
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests/testPaletteProducerSpansAreRecorded
```

If either still fails, diagnose it independently from fresh evidence. Do not fold an unrelated cause into the reconciliation or tmux changes.

Then run the full gate:

```sh
just swiftpm-test
just unit-test
just component-test
just integration-test
just build-debug-app
git diff --check
git status --short
```

Expected result: all four suites pass, the debug app builds from the shared DerivedData path, and the worktree contains only intentional changes. Preserve the recipes' existing serial Xcode execution and disabled code coverage.
