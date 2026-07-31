# Ibudo Git Changes 08 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Add safe local branch workflows through an anchored Git-panel picker and typed command-palette Branch rows, with exact captured repository/ref identity, queued mutations, targeted refresh, and user-owned visual acceptance.

**Architecture:** Extend the existing repository snapshot with an independently refreshed branch-list slice while retaining porcelain-v2 status as current-branch authority. The Git panel and Root Search project cached typed branch rows into the same action registry; native runtime coordination owns captured context, repository-wide pending state, modal presentation, delete confirmation, final queued preflight, refresh, diagnostics, and failure recovery.

**Tech Stack:** Swift 6, SwiftPM, SwiftUI, AppKit, XCTest, Swift Testing, Git CLI, existing `GitRepositoryStore`, `GitOperationQueue`, `GitRefreshCoordinator`, `ActionDispatcher`, `RootSearchEngine`, `RuntimeTraceRecorder`, and `ActivityEventStore`

**Source Spec:** `docs/specs/2026-07-29-ibudo-git-changes-08-design.md`

**Approved Spec SHA-256:** `7d4bc02898bd9efa949dbda73bfb8a182d50ce9e11b90e2b620a7cd2f1fe0958`

---

## Repo Reconciliation

- Verified: the catalog prerequisites `git-changes.03` and `command-system.03` are complete. The completion tracker also records `git-changes.07` complete, so `.08` may reuse its repository-wide pending, target-bound confirmation, refresh, and failure-recovery patterns without making `.07` a new prerequisite.
- Verified: `GitBranchSnapshot` currently carries only the current branch, upstream, ahead/behind counts, detached state, and detached object ID from porcelain-v2 status.
- Verified: `GitRepositoryRefreshSlice` currently contains Working Tree, History, and Stash. `GitRepositoryStore` owns separate generation, last-known-good, failure, invalidation, and merge behavior for those slices; branch summary currently arrives with Working Tree.
- Verified: `GitRepositoryRefreshService` has no branch-list acquisition. `GitParsers.swift` parses status, history, and stash output but has no `for-each-ref` parser.
- Verified: `GitOperationFamily.branch` and `GitOperationRefreshDomain.branch` already exist. `GitRepositoryMutationService` currently owns stage, unstage, and commit argv, while `GitOperationQueue` serializes per canonical repository and allows different repositories to progress independently.
- Verified: `GitRefreshRoutingPolicy` currently maps branch-domain mutations back to Working Tree and active working-tree diff invalidation. It must gain an independent Branch slice while preserving the existing status, History, Stash, and Changes-pane routing.
- Verified: `GitFocusedRepoRuntimeModel` and `GitFocusedRepoRuntimeStore` already reject stale workspace/tab/source-pane/context/provider/repository results and retain same-repository snapshots during revalidation. Both files are close to the SwiftLint `file_length` error threshold, so `.08` ownership should live in cohesive branch-specific files with only narrow hooks in those types.
- Verified: `.07` already provides native presentation identity, one-use dynamic confirmation, repository-wide pending ownership, immediate coordinator refresh, inline notifications, Activity Events, and bounded traces. Those implementations are stash-specific; `.08` should follow their invariants without converting branch work into stash targets or introducing a broad generic workflow framework.
- Verified: `GitPanelView` renders the current branch as passive header text. `GitPanelTransientState` has no branch-picker query, captured repository, selection, pending delete, or branch-modal state.
- Verified: `RootSearchResultKind.gitBranch` already exists. `RootSearchRow` already supports one primary action and secondary actions, and `CommandPaletteController` already owns the secondary-action list.
- Verified: the command-palette composition currently combines Action, tmux, Snippet, SSH Profile, and File sources. It has no Git Branch source and no branch-store observation.
- Verified: the existing Rename Pane flow in `Ibudo/IbudoAppCommands.swift` is a synchronous menu-specific `NSAlert`. It is a visual/focus convention only; it cannot own `.08` modal pending state, retained validation feedback, paired presentation/mutation actions, or palette/popover dismissal ordering.
- Verified: production Swift and SwiftPM test targets use recursive source membership. New component or integration tests under `IbudoTests` require explicit `project.yml` membership and exclusion from `IbudoUnitTests`, followed by `just generate`.
- Reconciled persistence: branch rows, object IDs, picker state, modal drafts, pending operations, confirmation authority, and watcher generations remain runtime-only. Existing session and Changes-pane persistence require no new branch payload.
- Reconciled UI acceptance: focused automated evidence and a rebuilt `IbudoDebug.app` are agent-owned. Picker placement/density, keyboard and search feel, focus restoration, long-name readability, feedback clarity, and confirmation wording remain user-owned.

No catalog, completion-tracker, architecture, or current-repo contradiction requires changing the approved specification.

## Local Command Policy

- Do not commit unless the user explicitly requests it.
- Work on the current branch unless the user explicitly requests a branch.
- Run every Swift, SwiftPM, SwiftLint, XcodeGen, Xcode, and wrapping `just` command outside the sandbox.
- Use `just swiftpm-test` or focused `swift test --filter ...` selectors for pure contracts, parsers, policies, Root Search sources, Git services, and real temporary-repository behavior.
- Use `just focused-test <scheme> <selector>` for component and integration evidence so shared DerivedData, serial execution, and `-enableCodeCoverage NO` remain intact.
- Treat a selector that executes zero tests as failed evidence.
- Use test-owned disposable local Git repositories for branch behavior. Use bounded waits/timeouts, remove worktrees and repositories after each test, and leave no large artifacts in `/private/tmp`.
- Add new Xcode test files to `project.yml`, exclude component/integration files from `IbudoUnitTests`, then run `just generate`.
- Format only changed Swift files with `swift-format format --in-place <files>` unless the user separately asks for every repository formatter. Do not allow formatting to rewrite unrelated files.
- After every Swift change, run `swiftlint lint --no-cache --only-rule file_length` across the repository. It must exit successfully with no error-level findings; split only along cohesive ownership or test-suite boundaries.
- Build the debug app with `just build-debug-app` after action, runtime, AppShell, and project-generation wiring are complete.
- Manual visual and interaction acceptance remains user-owned.

## File / Ownership Map

- Modify: `IbudoCore/Git/GitContracts.swift`
  Keeps `GitRepositorySnapshot` as repository-state authority while adding the branch-list value.
- Create: `IbudoCore/Git/GitBranchContracts.swift`
  Owns full-ref branch identity, local/remote-tracking kind, upstream/worktree metadata, explicit-name validation results, action-specific target values, and pure row-action policy.
- Modify: `IbudoCore/Git/GitRepositoryWatchContracts.swift`
  Adds the independent Branch refresh slice without changing current watch-source identity.
- Modify: `IbudoCore/Git/GitRefreshRoutingPolicy.swift`
  Routes HEAD/ref/packed-ref/unknown watcher signals and branch mutation completion through the Branch slice, Working Tree, materialized History, and active working-tree diff invalidation as required.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/GitContractSwiftPMTests.swift`, `GitRefreshRoutingPolicySwiftPMTests.swift`, and a new focused branch-contract suite.
- Modify: `IbudoServices/Git/GitParsers.swift`
  Parses bounded machine-readable local and remote-tracking ref records without parsing display-formatted `git branch` output.
- Modify: `IbudoServices/Git/GitRepositoryRefreshService.swift`
  Acquires Branch independently from Working Tree and performs no fetch.
- Modify: `IbudoServices/Git/GitRepositoryStore.swift`
  Owns Branch generation, last-known-good retention, invalidation, failure, and partial-snapshot merge behavior.
- Modify: `IbudoServices/Git/GitRepositoryMutationService.swift`
  Owns explicit-name validation, exact ref/worktree preflight, local switch, create-and-switch, direct-tracking remote checkout, current-branch rename, and non-force local delete.
- Modify: `IbudoServices/Git/GitOperationQueue.swift` only if the existing queued closure cannot run the final live preflight immediately before argv invocation. Do not replace or generalize the queue beyond repository operations.
- Test: focused parser, refresh-service, store, mutation-service, queue, diagnostics, and real temporary-repository suites under `SwiftPMTests/IbudoServicesSwiftPMTests/`.
- Create: `Ibudo/Git/GitBranchWorkflowCoordinator.swift`
  Owns captured branch workflows, repository-wide pending mutation identity, transient delete authorization, direct/action result handling, and post-operation refresh requests.
- Create: `Ibudo/Git/GitFocusedRepoRuntimeModel+Branches.swift` and `Ibudo/Git/GitFocusedRepoRuntimeStore+Branches.swift`
  Project current branch state into panel/palette consumers and attach branch-specific runtime ownership without overgrowing the existing near-limit files.
- Modify narrowly: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift` and `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`
  Add only stored-state or lifecycle hooks that cannot live in an extension.
- Modify: `Ibudo/Git/GitRefreshCoordinator.swift`
  Includes Branch in sidebar-presented demand and accepted mutation/watch refresh fan-out.
- Modify: `Ibudo/RuntimeComposition/GitRuntimeComposition.swift` and `CommandRoutingLaunchBootstrap+Registry.swift`
  Compose branch acquisition, mutation, actions, pending ownership, confirmation, refresh, diagnostics, and presentation.
- Modify narrowly: `Ibudo/Git/GitHistoryStashTracePrivacy.swift`
  Excludes the seven branch presentation/mutation action IDs from dispatcher repository-path tracing without broadening diagnostics infrastructure.
- Create or modify cohesively: `IbudoCommands/Git/GitBranchActionHandlers.swift` and `IbudoCommands/BuiltInGitActionDescriptors.swift`
  Add the seven stable branch actions and exact typed payload/availability behavior without expanding unrelated Git handlers.
- Modify narrowly: `IbudoCommands/ActionContextSnapshot.swift`
  Carries the accepted focused-repository context generation through `RepoActionContext` so branch presentation and mutation requests can reject A→B→A retargeting.
- Create: `IbudoCommands/RootSearch/GitBranchRootSearchSource.swift`
  Builds typed Branch rows from the captured repository's cached branch slice and shared action policy.
- Modify: `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+CommandPalette.swift`
  Supplies captured-repository Branch rows and observes accepted branch-store changes while the palette is open.
- Modify narrowly: `IbudoAppShell/CommandPalette/CommandPaletteController.swift`
  Preserves captured context and closes the palette/action list before dispatching a branch modal-presentation action.
- Test: focused action and Root Search suites under `SwiftPMTests/IbudoCommandsSwiftPMTests/`.
- Modify: `IbudoAppShell/Git/GitPanelTransientState.swift` and `GitPanelModels.swift`
  Own transient captured picker identity, query, selection, pending state, row models, refresh/failure projection, ordering, and action availability.
- Create: `IbudoAppShell/Git/GitBranchPicker.swift`
  Owns the anchored native popover, bounded branch-list viewport, fixed search footer, integrated row list, leading state icons, direct Create Branch row, and row menus.
- Modify: `IbudoAppShell/Git/GitPanelView.swift`
  Replaces passive branch text with the branch-control anchor and preserves existing Git-panel header/chrome.
- Create: `Ibudo/Git/GitBranchInputModalCoordinator.swift`
  Owns the native Rename/Checkout As alert lifecycle, captured request/context, focus, pending controls, retained feedback, cancellation, and success dismissal.
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift` and narrow app/runtime composition seams required to pass branch interactions and modal presentation.
- Test: extend `IbudoTests/GitPanelViewTests.swift`, command-palette tests, Git-context tests, refresh-coordinator tests, `IbudoTests/RuntimeLaunchBootstrapTraceTests.swift`, and remote-privacy tests; create branch-specific component or hosted files where current suite ownership is insufficient.
- Modify: `project.yml`; update generated `Ibudo.xcodeproj/project.pbxproj` only through `just generate` when Xcode test membership changes.
- Create after all implementation verification passes: `docs/specs/2026-07-29-ibudo-git-changes-08-completion.md`.
- Modify after all implementation verification passes: `docs/specs/2026-06-02-ibudo-task-completion.md`.

Preferred new file and test-suite names may adapt to current module naming if ownership, target membership, and verification remain equivalent. Do not add recursive production source files individually to `project.yml`.

## Explicit Non-Goals

- Do not fetch automatically or add any implicit network request.
- Do not add fetch, pull, push, publish, upstream editing, remote configuration, server-side remote deletion, or remote-tracking-ref deletion.
- Do not add force switch/create/rename/delete, discard/merge switch modes, automatic stash, reset, or force-delete escalation.
- Do not create from an arbitrary commit, tag, selected branch, or custom base. Creation starts from execution-time `HEAD`.
- Do not add detached commit checkout, arbitrary commit checkout, non-current rename, batch deletion, branch descriptions, copy branch/ref/SHA, or previous-branch shortcuts.
- Do not add worktree create/open/move/lock/prune/repair/remove or bypass Git's linked-worktree protections.
- Do not add branch/range diffs, stash-to-branch, GitHub/PR/`gh` behavior, or any `.09` surface.
- Do not add remote Git execution or run local `git -C` against SSH paths.
- Do not persist branch rows, picker state, modal drafts, pending operations, confirmation authority, or watcher generations.
- Do not add pagination, recency ranking, speculative large-ref optimization, polling, profiling infrastructure, or a second repository cache.
- Do not add a generic Switch Branch/Open Branch Picker command, a Root Search Create Branch row, generic modal commands, nested branch pickers, or a command-palette redirect to the Git-panel popover.
- Do not redesign surrounding AppShell chrome, the command palette, the existing secondary-action list, Changes panes, or the WebKit renderer.

## Mutation, Confirmation, And Failure Safety

- All branch presentation and mutation requests carry canonical repository identity and captured `ActionContextSnapshot`, including the accepted `GitFocusedRepoContext.contextGeneration`; ref-targeted requests also carry the exact full ref. No handler reconstructs the target from later focus.
- Opening Rename or Checkout As starts no Git command, claims no operation queue slot, and records no branch-mutation Activity Event.
- Canceling a picker, modal, or delete prompt starts no Git command, issues no mutation refresh, and leaves repository/store state unchanged.
- Every branch mutation claims repository-wide branch ownership and enters the existing per-repository operation queue. Conflicting branch mutations are unavailable across tabs, windows, the Git panel, and command-palette flows while the claim is active.
- The queued closure performs the final canonical-repository, captured-context, full-ref kind/existence, current-HEAD, linked-worktree, destination-name, collision, and action-specific checks immediately before command invocation.
- Local switch and create/remote-checkout use normal Git working-tree safety. Ibudo never retries with force, discard, merge, reset, stash, another ref, or a generated name.
- Delete prompts name the exact local branch and bind one-use authority to repository ID, full local ref, confirmed object ID, action ID, and single dispatch. Cancel, mismatch, replay, current-branch change, worktree occupancy, or tip change starts no delete command.
- Delete uses non-force merged-branch protection. An unmerged refusal is final for that dispatch and does not offer force escalation.
- Final queued preflight protects against stale Ibudo state but cannot lock out external Git. If an external process changes refs after preflight, Git's result is authoritative; do not retry, and refresh repository truth.
- A command-started success, timeout, cancellation, lock failure, safety refusal, or other failure creates the required branch/status/materialized-History/active-working-tree-diff refresh obligation. A preflight refusal refreshes only the stale slice needed to recover.
- No branch row is optimistically switched, renamed, inserted, or removed before accepted refresh.
- Branch-list read failure retains the last-known-good Branch slice. Local-switch or direct remote-checkout selection closes the picker immediately after dispatch acceptance, with later failure shown in the Git panel. Other recoverable direct-row failures keep the picker open; recoverable modal validation/preflight/mutation failure keeps the modal open with the submitted name.
- Traces contain bounded action/result codes, ref kind, counts, operation IDs, and refresh domains only. Do not record full command output, repository content, paths, or unbounded branch names.

## Task 1: Typed Branch Contracts, Refresh Slice, And Action Policy

**Goal:** Pure contracts represent exact local/remote-tracking branch identity, independent branch refresh state, explicit-name outcomes, action targets, and the row-action matrix without Git execution or UI dependencies.

**Files / Ownership:**

- Modify: `IbudoCore/Git/GitContracts.swift`
- Create: `IbudoCore/Git/GitBranchContracts.swift`
- Modify: `IbudoCore/Git/GitRepositoryWatchContracts.swift`
- Modify: `IbudoCore/Git/GitRefreshRoutingPolicy.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/GitContractSwiftPMTests.swift`
- Create/Test: `SwiftPMTests/IbudoCoreSwiftPMTests/GitBranchContractSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/GitRefreshRoutingPolicySwiftPMTests.swift`

**Contract Delta:**

- Add `GitBranchEntry` with full ref name, display name, local/remote-tracking kind, typed object ID, optional remote, optional upstream full/display names including a reported gone upstream, current flag, and optional linked-worktree path.
- Treat `refs/heads/<name>` and `refs/remotes/<remote>/<name>` as stable logical row identities. Treat object ID as current metadata except where delete confirmation explicitly binds it.
- Keep `GitBranchSnapshot` as porcelain-v2 current-branch/upstream/ahead-behind authority; add a separate branch-list value to `GitRepositorySnapshot`.
- Add `.branch` to `GitRepositoryRefreshSlice`.
- Define pure derivation for local name, remote-qualified display/search text, direct upstream match, derived-name free/same-upstream/conflicting state, current/other-worktree availability, and the exact primary/secondary action matrix from the specification.
- Represent explicit-name validation without silently trimming or rewriting. Empty, leading/trailing whitespace, shorthand, invalid Git name, and collision remain distinct failures.
- Add typed targets for create, local switch, remote checkout, current rename, and local delete. Repository identity and full ref identity are mandatory where applicable.
- Keep branch entries and workflow targets runtime/cache values; do not make picker, modal, pending, or confirmation state durable.
- Extend watcher/mutation routing contracts so HEAD, refs, packed refs, unknown/dropped detail, manual full refresh, and branch completion can request the Branch slice with the required dependent refresh effects.

**Required Evidence:**

```sh
swift test --filter IbudoCoreSwiftPMTests.GitBranchContractSwiftPMTests
swift test --filter IbudoCoreSwiftPMTests.GitRefreshRoutingPolicySwiftPMTests
swift test --filter IbudoCoreSwiftPMTests.GitContractSwiftPMTests
```

- Before implementation, the new suite is expected to fail because Branch slice and branch contracts do not exist.
- After implementation, selectors execute nonzero tests and prove full-ref identity, duplicate remote leaf-name distinction, direct-upstream collision policy, detached/current/other-worktree availability, exact action matrices, explicit-name failures, and refresh-effect unions.

**Implementation Guidance:**

- Keep contracts `Sendable` and `Equatable`; use `Hashable` only for cache, lookup, or confirmation keys.
- Prefer one pure action-policy function consumed by both panel and Root Search projection so the two surfaces cannot drift.
- Preserve existing `GitBranchSnapshot` decode and call sites. New branch-list decode may default to an empty rebuildable cache value if snapshot `Codable` compatibility requires it.

**Allowed Freedom:**

- Split name-validation inputs or row-action policy into a second cohesive Core file if it prevents one branch-contract file from becoming a grab bag.
- Exact type names are adaptable; identity fields, action outcomes, and persistence exclusions are contractual.

**Do Not Change:**

- Do not replace porcelain-v2 status parsing with branch-list output.
- Do not add UI, Git commands, network state, worktree management, PR metadata, or durable picker/modal state.

**Replan If:**

- Adding Branch to the snapshot would require a session migration rather than backward-compatible rebuildable cache decoding.
- Current action payload types cannot preserve canonical repository and full-ref identity without changing unrelated action families.

## Task 2: Machine-Readable Branch Acquisition, Store Retention, And Watch Routing

**Goal:** The repository service acquires local and locally cached remote-tracking branches into an independent last-known-good slice, and existing watch/coalescing paths keep that slice current without fetching.

**Files / Ownership:**

- Modify: `IbudoServices/Git/GitParsers.swift`
- Modify: `IbudoServices/Git/GitRepositoryRefreshService.swift`
- Modify: `IbudoServices/Git/GitRepositoryStore.swift`
- Modify: `IbudoCore/Git/GitRefreshRoutingPolicy.swift`
- Modify: `Ibudo/Git/GitRefreshCoordinator.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryRefreshServiceSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryStoreSwiftPMTests.swift`
- Create/Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitBranchParserSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/GitRefreshRoutingPolicySwiftPMTests.swift`
- Test: `IbudoTests/GitRefreshCoordinatorTests.swift` or a cohesive branch extension.

**Contract Delta:**

- Acquire `refs/heads` and `refs/remotes` with a machine-readable `git for-each-ref` format carrying explicit separators, full ref, object ID, upstream, HEAD marker, symbolic-ref metadata, and worktree path.
- Reject malformed/partial records and invalid object IDs with a Branch-scoped parse failure.
- Exclude symbolic remote `HEAD` aliases from selectable entries.
- Preserve distinct remote-qualified rows when multiple remotes contain the same leaf name.
- Preserve current-branch truth from porcelain-v2 status; branch-list acquisition may annotate entries but must not replace status parsing.
- Read Branch independently from Working Tree so a Branch failure retains prior branch rows without failing a successful status read, and a status failure does not fabricate current state from branch-list output.
- Give Branch its own store refresh state, generation, invalidation, partial merge, empty-success materialization, and last-known-good retention.
- Include Branch in followed Git-panel demand. Root Search consumes only already cached accepted rows and never starts acquisition.
- Route HEAD/ref/packed-ref/unknown/dropped/manual/mutation signals through existing coalescing and stale-receipt checks; do not add polling or fetch.

**Required Evidence:**

```sh
swift test --filter IbudoServicesSwiftPMTests.GitBranchParserSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryRefreshServiceSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryStoreSwiftPMTests
swift test --filter IbudoCoreSwiftPMTests.GitRefreshRoutingPolicySwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/GitRefreshCoordinatorTests
```

- Before implementation, parser/slice tests fail because the branch read and store phase do not exist.
- After implementation, tests prove local/remote parsing, symbolic remote HEAD exclusion, nested and unusual valid names, duplicate remote leaf names, current/upstream/gone-upstream/detached/worktree metadata, malformed output refusal, empty success, independent slice failure retention, accepted-generation publication, and watcher/coalescer routing.
- The focused Xcode selector must execute nonzero tests.

**Implementation Guidance:**

- Follow existing delimiter-safe History/Stash parser error shaping and output bounds, but do not add speculative pagination or adaptive limits.
- Use the current Git command runner timeout/cancellation/diagnostics path. The command must contain no fetch or network operation.
- Add Branch to every store copy/merge/unavailable path deliberately; do not rely on `allCases` alone where explicit switch statements preserve slices.

**Allowed Freedom:**

- Keep the parser in `GitParsers.swift` or move it to `GitBranchParser.swift` if that is the cohesive boundary required by `file_length`.
- Choose a fixed defensive output byte/count bound consistent with existing command-runner limits; do not expose pagination or tune for hypothetical repositories.

**Do Not Change:**

- Do not sort away current-first presentation requirements in the acquisition layer; presentation ordering belongs to the panel/Root Search projection.
- Do not fetch, resolve GitHub state, persist branch rows, or make command-palette opening trigger a read.

**Replan If:**

- The installed Git version cannot provide one of the required machine-readable worktree/symbolic-ref fields; gather versioned command evidence and adapt acquisition without parsing colorized/column output.
- Independent slice failure cannot be represented without clearing another accepted slice.

## Task 3: Queued Branch Mutation Service And Final Live Preflight

**Goal:** One native service performs all five branch mutations with explicit names, exact refs, normal Git safety, final queued preflight, structured outcomes, and no automatic retry.

**Files / Ownership:**

- Modify: `IbudoServices/Git/GitRepositoryMutationService.swift`
- Modify: `IbudoServices/Git/GitOperationQueue.swift` only for a narrow in-queue preflight seam if required.
- Create if cohesive: `IbudoServices/Git/GitBranchPreflight.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryMutationServiceSwiftPMTests.swift`
- Create/Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitBranchMutationServiceSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitOperationQueueSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitDiagnosticsSwiftPMTests.swift`

**Contract Delta:**

- Validate explicit names with `git check-ref-format --branch`, require emitted/validated identity to equal the submitted string, and reject empty, leading/trailing whitespace, shorthand, invalid, or colliding names without mutation.
- Switch only an exact existing non-current local full ref that is not checked out in another linked worktree. Use normal Git switch safety with no force/discard/merge/reset/stash flags and no confirmation.
- Create and switch to an explicit free local name from execution-time `HEAD` in one Git operation. Detached `HEAD` remains allowed when Git permits it.
- Checkout an exact selected remote-tracking full ref without fetching. When creating, use the explicit local name and direct upstream tracking; never rely on remote guessing.
- If the derived-name local branch already tracks the exact remote ref, route through exact local switch. If it conflicts or the user chooses Checkout As, validate the submitted local name and never rewrite another branch's upstream.
- Rename only the exact current attached local branch to an explicit free name using non-force semantics.
- Delete only an exact non-current, non-worktree local ref using non-force merged protection. Require the final live object ID to equal the confirmed object ID.
- Perform canonical repo, captured authorization, full-ref kind/existence, current branch, linked-worktree, destination collision, and delete-confirmation checks inside the queue immediately before argv invocation.
- Return refresh domains that produce Branch, Working Tree/status, materialized History, and active working-tree diff reconciliation after every command-started outcome.
- Classify unsafe dirty switch, collision, invalid name, stale/missing/wrong-kind ref, current delete, other-worktree occupancy, unmerged delete, lock, timeout, cancellation, and repository disappearance into actionable bounded failures.

**Required Evidence:**

```sh
swift test --filter IbudoServicesSwiftPMTests.GitBranchMutationServiceSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryMutationServiceSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitOperationQueueSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitDiagnosticsSwiftPMTests
```

- Real temporary repositories prove clean switch, compatible dirty switch, overwrite-risk refusal with unchanged local data, create from attached/detached `HEAD`, invalid/collision refusal, current rename/collision refusal, merged delete success, current/unmerged/other-worktree delete refusal, direct-tracking remote checkout, duplicate remotes, same-upstream derived local switch, differently named tracking branch non-redirection, conflicting derived name, missing/changed refs, queue ordering, and cross-repository independence.
- Tests inspect resulting `HEAD`, refs, upstream configuration, worktree content, and absence of unintended commands rather than trusting exit code alone.
- Command-spy tests prove preflight refusal invokes no mutation argv and delete mismatch/replay cannot delete.

**Implementation Guidance:**

- Build argv as argument arrays. Resolve exact full refs and derive validated local names inside native service code.
- Prefer a queue closure that performs live read-only preflight and then invokes one mutation command. Do not move the whole action dispatcher or UI confirmation into the service.
- Record whether command execution started so runtime refresh behavior can distinguish preflight refusal from a possible partial mutation failure.

**Allowed Freedom:**

- Exact private helper and result type names are adaptable.
- Share narrow repo/ref/name validation helpers among branch methods if they preserve action-specific error codes and do not become a generic Git command builder.

**Do Not Change:**

- Do not add force, automatic stash/reset, arbitrary start points, detached checkout, upstream editing, server-side deletion, remote-tracking deletion, network access, or automatic retries.

**Replan If:**

- The queue cannot guarantee final preflight and command invocation remain one serialized Ibudo operation without a narrow queue API change.
- A proposed Git argv cannot prove direct tracking to the exact selected remote ref in a real repository.

## Task 4: Stable Branch Actions, Captured Runtime Authority, Refresh, And Diagnostics

**Goal:** Every panel and palette branch intent dispatches the same stable action with exact captured identity, repository-wide pending ownership, safe delete confirmation, coordinated refresh, inline feedback, Activity Events, and bounded traces.

**Files / Ownership:**

- Create/Modify: `IbudoCommands/Git/GitBranchActionHandlers.swift`
- Modify: `IbudoCommands/BuiltInGitActionDescriptors.swift`
- Modify narrowly: `IbudoCommands/ActionContextSnapshot.swift`
- Create: `Ibudo/Git/GitBranchWorkflowCoordinator.swift`
- Create: `Ibudo/Git/GitFocusedRepoRuntimeModel+Branches.swift`
- Create: `Ibudo/Git/GitFocusedRepoRuntimeStore+Branches.swift`
- Modify narrowly: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
- Modify narrowly: `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`
- Modify: `Ibudo/Git/GitRefreshCoordinator.swift`
- Modify narrowly: `Ibudo/Git/GitHistoryStashTracePrivacy.swift`
- Modify: `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+Registry.swift`
- Modify: `Ibudo/RuntimeComposition/GitRuntimeComposition.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/GitActionSwiftPMTests.swift`
- Create/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/GitBranchActionSwiftPMTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTraceTests.swift`
- Test: current Git-context, refresh, mutation-lifetime, and diagnostics component suites.

**Contract Delta:**

- Register exactly:
  - `git.create_branch`
  - `git.open_rename_current_branch_modal`
  - `git.rename_current_branch`
  - `git.open_checkout_remote_branch_modal`
  - `git.checkout_remote_branch`
  - `git.switch_branch`
  - `git.delete_branch`
- Keep all seven descriptors out of generic Root Search Command rows. Branch actions are discoverable only through typed Branch row primary/secondary slots or the Git-panel controls accepted by the specification.
- Give the two `git.open_*_modal` actions only transient UI-presentation side effects. They start no Git command and record no branch-mutation Activity Event.
- Give the five mutation actions external-state side effects, async handlers where required, structured availability, and Activity recording.
- Require canonical repository identity in every payload; require exact full local/remote ref and explicit names/object IDs only for the actions that need them.
- Extend `RepoActionContext` narrowly so the captured `ActionContextSnapshot` records the `contextGeneration` from the accepted `GitFocusedRepoContext`; do not introduce a generic generation framework or change unrelated action families.
- Preserve the dispatcher-provided captured `ActionContextSnapshot`, including its Git context generation, separately from payload repository identity through panel/palette presentation and mutation requests.
- Initial presentation/mutation preflight and final in-queue preflight both require exact equality of canonical repository identity and captured Git context generation with the current accepted focused-repository context. A repository/ref identity that repeats after A→B→A does not reauthorize a stale row or request.
- Make unavailable reasons distinguish no resolved local repo, remote Git, detached HEAD, current row, wrong ref kind, pending branch mutation, other-worktree occupancy, invalid/missing name, stale context, and missing target.
- Claim canonical repository mutation ownership independently of any runtime-model projection before entering the queue. Repository retarget, tab/window close, and context invalidation cancel picker/modal/presentation state and detach projections only; queued or running ownership survives, reprojects into any newly matching tab/window, and releases exactly once at terminal operation outcome or confirmed cancellation.
- For Delete, issue an exact target-bound destructive prompt after live initial preflight. Bind its one-use ID to repository/full ref/object/action, consume cancel/mismatch/replay, and final-preflight the same binding in the queue.
- Route all command-started outcomes through `GitRefreshCoordinator` for Branch, Working Tree/status, materialized History, and active working-tree Changes diffs. Preflight rejection refreshes only the stale Branch or Working Tree slice required to recover.
- Publish operation-scoped inline feedback to the originating picker/modal/Git panel without overwriting unrelated repository feedback.
- Record every started mutation success/failure as an Activity Event and bounded action/operation/refresh traces; presentation actions are traced as UI actions but not branch mutations.
- Add all seven branch action IDs to the existing Git trace-privacy seam so panel- and palette-originated `action.dispatch` spans omit `context.repo_path`; do not refactor generic diagnostics.
- Keep captured commit/stash diff panes immutable across branch changes while invalidating visible working-tree diffs.

**Required Evidence:**

```sh
swift test --filter IbudoCommandsSwiftPMTests.GitBranchActionSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.GitActionSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
just focused-test IbudoComponentTests IbudoComponentTests/GitRefreshCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
```

- Descriptor tests prove payload schemas, side effects, availability, and Activity policy for all seven actions.
- Runtime tests under `RuntimeLaunchBootstrapGitContextTests` prove repository/context/ref preservation after focus movement, context-generation rejection including A→B→A retargeting with repeated repository/ref identity, repository-wide pending across tabs and detached windows, ownership survival after repository retarget or tab/window close, reprojection into a newly matching tab/window, exactly-once release only after terminal outcome or confirmed cancellation, exact confirmation/cancel/replay/mismatch behavior, no command after refusal, command-started failure refresh, success refresh fan-out, branch header update only after accepted state, and remote/SSH unavailability.
- Trace tests prove all seven branch presentation/mutation actions omit `context.repo_path` from panel- and palette-originated `action.dispatch` spans.
- Focused Xcode selectors execute nonzero tests.

**Implementation Guidance:**

- Follow `.07` repository-wide pending and dynamic-confirmation invariants, but keep branch authorization and feedback in branch-owned types.
- Prefer branch-specific extensions/coordinators over adding large blocks to near-limit runtime files.
- Ensure lifecycle teardown cancels picker/modal/presentation state and detaches model projections without releasing canonical repository mutation ownership while work remains queued or running.

**Allowed Freedom:**

- The coordinator may own delete authorization directly or delegate to one branch-specific authorization value, provided one-use target binding remains testable.
- Exact inline-feedback model names may follow existing Git panel conventions.

**Do Not Change:**

- Do not create private view-only mutation paths, generic Root Search commands, broad confirmation infrastructure, a second operation queue, or direct view/renderer refresh calls.

**Replan If:**

- Repository-wide ownership cannot cover both panel and palette entry points with one canonical key.
- Existing Activity post-dispatch behavior would incorrectly record modal-presentation actions as external mutations.

## Task 5: Typed Root Search Branch Source And Palette Routing

**Goal:** The command palette exposes cached local and remote-tracking branches for its captured local repository as typed Branch rows with the exact shared primary/secondary action matrix and no Git-panel redirect.

**Files / Ownership:**

- Create: `IbudoCommands/RootSearch/GitBranchRootSearchSource.swift`
- Modify only if required: `IbudoCommands/RootSearch/RootSearchModels.swift`
- Modify: `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+CommandPalette.swift`
- Modify narrowly: `IbudoAppShell/CommandPalette/CommandPaletteController.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/RootSearchEngineSwiftPMTests.swift`
- Create/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/GitBranchRootSearchSourceSwiftPMTests.swift`
- Test: `IbudoTests/CommandPaletteControllerTests.swift`, `CommandPaletteOverlayTests.swift`, and `RuntimeLaunchBootstrapTests+CommandPalette.swift`.

**Contract Delta:**

- Build `RootSearchResultKind.gitBranch` rows only from the branch slice cached for the palette's captured canonical local repository.
- Capture the accepted focused-repository context generation with each palette Branch row/request and invalidate it when the palette retargets or that generation changes, even if repository and ref identity later repeat after A→B→A.
- Search local display name, remote-qualified name, and upstream name while preserving full ref identity in action payloads.
- Use direct primary actions:
  - current local: unavailable;
  - other local: exact local switch;
  - other-worktree local: unavailable;
  - remote/free derived name: exact direct-tracking checkout;
  - remote/same-upstream derived local: exact local switch;
  - remote/conflicting derived local: unavailable.
- Use existing secondary-action list entries:
  - current local: Open Rename Current Branch Modal;
  - other available local: Delete Branch;
  - remote rows: Open Checkout Remote Branch Modal;
  - other-worktree local: none.
- Keep unavailable primary rows visible as Branch results but non-dispatching.
- Dismiss the palette/action list before a branch modal presentation and preserve the originally captured action context and focus-restoration target.
- Refresh open palette results when accepted cached Branch state or repository-wide pending availability changes.
- If Branch state is absent/failed with no last-known-good value, emit no branch rows. Never trigger a read, open the Git panel, open its popover, or reuse rows from another repository.
- Add no Create Branch row, generic branch command, Switch Branch command, or Open Branch Picker command.

**Required Evidence:**

```sh
swift test --filter IbudoCommandsSwiftPMTests.GitBranchRootSearchSourceSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.RootSearchEngineSwiftPMTests
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteControllerTests
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteOverlayTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
```

- Tests prove exact row kind/category/search text/payloads, duplicate remote identity, row-action matrix, captured-repository isolation, A→B→A stale-row/request rejection by context generation, pending availability, direct primary dispatch, existing secondary-action-list use, modal dismissal ordering, and absence of generic/Create Branch rows.
- Focused selectors execute nonzero tests.

**Implementation Guidance:**

- Model the source after File and SSH Profile sources, not `ActionRootSearchSource`.
- Reuse the pure branch action policy from Task 1 so panel and palette availability cannot diverge.
- Preserve existing result limiting, recent usage, fuzzy ranking, and action-list keyboard behavior.

**Allowed Freedom:**

- Branch rows may use one or more existing Root Search categories as long as `kind == .gitBranch`, the type label is Branch, and empty-query/search ordering remains consistent with the engine.

**Do Not Change:**

- Do not make Root Search own Git reads, refresh, confirmation, mutation, modal UI, or panel visibility.
- Do not redesign the command palette or its secondary-action list.

**Replan If:**

- The palette cannot observe cached Branch changes without retaining a stale repository after close/reopen.
- Modal presentation dispatch cannot preserve the palette's captured context through dismissal.

## Task 6: Anchored Git-Panel Picker And Pending-Capable Branch Input Modals

**Goal:** The Git-panel branch control opens the specified searchable native popover, and Rename/Checkout As use native modals that preserve captured identity, focus, pending state, submitted input, and actionable recovery.

**Files / Ownership:**

- Modify: `IbudoAppShell/Git/GitPanelTransientState.swift`
- Modify: `IbudoAppShell/Git/GitPanelModels.swift`
- Create: `IbudoAppShell/Git/GitBranchPicker.swift`
- Modify: `IbudoAppShell/Git/GitPanelView.swift`
- Create: `Ibudo/Git/GitBranchInputModalCoordinator.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
- Modify: narrow runtime/app composition seams needed to pass interactions and presentation actions.
- Test: `IbudoTests/GitPanelViewTests.swift`
- Create/Test if cohesive: `IbudoTests/GitPanelBranchPickerTests.swift`
- Test: command-palette component tests for palette-to-modal ordering.
- Create/Test: `IbudoTests/GitBranchInputHostedAppTests.swift`
- Modify: `project.yml` for new component/hosted test membership.

**Contract Delta:**

- Turn the existing branch summary into the only Git-panel picker control. Anchor one native popover to it; do not use a centered modal, sheet, palette replacement, or window overlay.
- Capture canonical repository, workspace/tab/source pane, context generation, and focus target when the picker opens. Later focus or panel retargeting cannot redirect it.
- Render:
  - current branch first;
  - remaining local and remote-tracking rows together by display name;
  - no Local/Remote section headers;
  - exactly one leading icon: `checkmark`, `arrow.trianglehead.branch`, `suitcase.fill`, or `cloud.fill`;
  - no trailing Current/Local/Remote/Worktree labels.
- Use a bounded scrolling branch-list viewport between a popover header and a fixed search footer. The footer search field becomes first responder on open and does not scroll with rows.
- Support first load, ready, no local, no remote-tracking, detached, revalidating with retained rows, pending mutation, retained-row failure, repository unavailable, and remote-Git-unavailable states.
- While one repository branch mutation is pending, keep search and read-only navigation usable while disabling every conflicting branch mutation for that repository.
- Apply the exact panel row-action matrix from Task 1. Current selection is a no-op; unavailable rows do not dispatch; secondary actions use a native ellipsis/equivalent row menu.
- Show New Branch only for a non-empty unmatched exact query. Dispatch `git.create_branch` directly with that submitted string and captured repository/context; do not open a create modal.
- Reset query, selection, and pending delete confirmation when the picker closes or repository identity changes. Escape closes it and restores Git-panel focus.
- Close the picker immediately after an exact local-switch or direct remote-checkout request is accepted for dispatch and publish later failure in the Git panel. Keep the picker or Checkout As modal open after recoverable create/Checkout As/delete failure. Close after successful create or Checkout As. Keep the picker open on refreshed rows after successful delete.
- Implement Rename Current Branch and Checkout As as separate native AppKit modal workflows triggered only by their presentation actions.
- Capture repository, context generation, exact target ref, origin surface/focus target, and proposed name before closing the picker or palette.
- Prefill Rename with current local name. Prefill Checkout As with the derived local name and show the exact remote-tracking ref.
- On submit, keep the modal presented, disable conflicting controls, dispatch only the paired mutation action, and retain the submitted input. Success closes; recoverable validation/preflight/Git failure re-enables controls and displays actionable feedback in the same modal.
- Cancel starts no mutation and restores captured originating focus without reopening a stale picker/palette. Retarget/generation invalidation requires reopening the workflow.
- Use the existing Rename Pane alert appearance and focus conventions, but do not reuse its synchronous request-building function as branch workflow authority.

**Required Evidence:**

```sh
just generate
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelBranchPickerTests
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteControllerTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/GitBranchInputHostedAppTests
```

- Component tests prove anchored popover ownership, integrated ordering/icons, bounded list and fixed footer model, immediate search focus request, filtering/keyboard selection, all state projections, exact primary/secondary actions, Create Branch exact-query dispatch, success/failure retain/close policy, accessibility labels, and focus-return requests.
- Hosted tests prove native modal key-window ownership, focused input, prefill, palette/popup dismissal order, pending control state, retained failure input, success/cancel behavior, focus restoration, and detached-window palette routing.
- Every selector executes nonzero tests.

**Implementation Guidance:**

- Keep branch-picker presentation in a cohesive SwiftUI view. Do not embed it in the already substantial `GitPanelView.swift`.
- Use an AppKit coordinator capable of keeping the alert/modal window alive during async dispatch; a one-shot synchronous `runModal()` request builder is insufficient.
- Derive maximum list height from available panel/screen geometry and then scroll. Do not add persistence or speculative virtualization.
- Keep palette and panel origins distinct; shared domain actions must not make one surface open the other.

**Allowed Freedom:**

- Exact spacing and density may evolve while preserving the fixed anchor, layout order, icon semantics, bounded scrolling, focus contract, and Ibudo visual system.
- The AppKit coordinator may use a custom alert-window delegate/target or another narrow native mechanism that keeps the NSAlert-style modal open during pending async work.

**Do Not Change:**

- Do not modify CSS, the WebKit renderer, surrounding application chrome, command-palette layout, or existing stash/history presentation.
- Do not add a create modal, generic branch modal command, nested picker, or durable UI state.

**Replan If:**

- SwiftUI's popover cannot maintain the required panel anchor or first-responder/focus restoration contract in the real app; gather runtime evidence before introducing a narrow AppKit popover bridge.
- The native modal mechanism cannot retain the window and update controls during async mutation without changing the accepted application-modal behavior.

## Task 7: Runtime Integration, Regression Evidence, And Task Closeout

**Goal:** Branch workflows are fully composed, scoped, generated, built, regression-tested, and documented without entering `.09`, network, worktree, renderer, or persistence scope.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeComposition/GitRuntimeComposition.swift`
- Modify: `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+Registry.swift`
- Modify: `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+CommandPalette.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
- Modify: `project.yml` and generated `Ibudo.xcodeproj/project.pbxproj` only as required by test membership.
- Test: focused existing Git panel, palette, Git-context, refresh, mutation-lifetime, remote-privacy, Activity, and hosted-app suites.
- Create: `docs/specs/2026-07-29-ibudo-git-changes-08-completion.md` after all implementation evidence passes.
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md` after all implementation evidence passes.

**Contract Delta:**

- Compose one branch acquisition/store/mutation/runtime path shared by panel and palette entry points.
- Ensure followed local Git panels present Branch demand; captured palette rows read accepted cached state only.
- On repository retarget, tab/window close, runtime shutdown, or context-generation invalidation, cancel branch picker/modal/presentation state and detach model projections. Canonical repository mutation ownership survives while queued or running, reprojects into any newly matching tab/window, and releases exactly once only at terminal operation outcome or confirmed cancellation.
- Preserve existing status/stage/commit, History/Stash, Changes-pane capture, watcher, action registry, command palette, remote privacy, and session restore behavior.
- Add completion evidence only after all acceptance-critical checks pass; mark only `git-changes.08` complete.

**Required Evidence:**

Focused iteration:

```sh
swift test --filter IbudoCoreSwiftPMTests.GitBranchContractSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitBranchParserSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitBranchMutationServiceSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.GitBranchRootSearchSourceSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.GitBranchActionSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelBranchPickerTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
just focused-test IbudoComponentTests IbudoComponentTests/GitRefreshCoordinatorTests
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteControllerTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitSSHPrivacyTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/GitBranchInputHostedAppTests
```

Final automated verification:

```sh
just swiftpm-test
just unit-test
just component-test
just integration-test
just build-debug-app
swiftlint lint --no-cache --only-rule file_length
git diff --check
git status --short
```

Scope and artifact checks:

```sh
rg -n "fetch|pull|push|publish|gh |GitHub|force|discard-changes|switch --merge|worktree (add|move|remove|prune)|remote delete" \
  Ibudo IbudoAppShell IbudoCommands IbudoCore IbudoServices IbudoTests SwiftPMTests project.yml
test "$(shasum -a 256 docs/specs/2026-07-29-ibudo-git-changes-08-design.md | awk '{print $1}')" = "7d4bc02898bd9efa949dbda73bfb8a182d50ce9e11b90e2b620a7cd2f1fe0958"
git diff -- docs/specs/2026-06-02-ibudo-task-catalog.md
test -z "$(git diff --no-index --check /dev/null docs/plans/2026-07-29-ibudo-git-changes-08.md 2>&1)"
test -z "$(git diff --no-index --check /dev/null docs/specs/2026-07-29-ibudo-git-changes-08-completion.md 2>&1)"
```

- Classify scope-scan matches against approved exclusions and legitimate tests/diagnostic copy; remove only unauthorized implementation.
- Branch lifetime evidence under `RuntimeLaunchBootstrapGitContextTests` proves retarget/close projection teardown does not release queued/running canonical ownership, a newly matching tab/window reprojects pending state, and release occurs exactly once only after terminal outcome or confirmed cancellation.
- `git status --short` contains only accepted implementation, test, generated-project, plan, completion, and tracker files plus any pre-existing user changes.
- Every focused selector executes nonzero tests.
- `swiftlint ... file_length` exits successfully with no error-level findings.
- `just build-debug-app` ends with `** BUILD SUCCEEDED **`.
- User-owned manual acceptance remains unclaimed.

**Implementation Guidance:**

- Run focused suites after each task and the final matrix only after composition stabilizes.
- If `just unit-test`, `just component-test`, or `just integration-test` exposes an unrelated baseline failure, capture the exact failing selector and prove `.08` focused suites independently; do not edit unrelated tests to manufacture a green result.
- Generate the Xcode project only after `project.yml` membership changes and inspect the generated diff before continuing.
- Record exact SwiftPM, unit, component, and integration test counts, build result, file-length serious-violation count, manual-verification ownership, and any unrelated baseline failures in the completion document.

**Allowed Freedom:**

- Split full Xcode verification into `just build-for-testing` plus serial `just test-without-building` reruns when no source changed, while preserving the same schemes, shared DerivedData, and `-enableCodeCoverage NO`.
- Keep completion evidence concise if command output is retained elsewhere, but include enough exact evidence to distinguish built tests from executed tests.

**Do Not Change:**

- Do not update the task catalog, mark `.09` complete, claim manual UI acceptance, commit, push, create a branch, or open a PR without explicit user instruction.
- Do not fix unrelated lint/test failures or expand scope into network, worktree, PR, renderer, persistence, or large-repository work.

**Replan If:**

- Real-app evidence contradicts the accepted popover/modal/focus behavior.
- Full verification reveals a regression that cannot be fixed within `.08` ownership.
- Project generation changes unrelated target membership.

## Final Verification Checklist

- [ ] The Git-panel current branch is the only control that opens one anchored, panel-owned branch popover for its captured local repository.
- [ ] The popover has a header, bounded scrolling integrated branch list, and fixed focused search footer; closing restores Git-panel focus.
- [ ] Current, local, other-worktree, and remote-tracking rows use the specified single leading icons and no trailing state labels.
- [ ] Current appears first; remaining local and remote-tracking rows share one display-name-ordered list.
- [ ] Root Search exposes cached typed Branch rows only for its captured local repository and never opens the panel popover.
- [ ] Panel and palette rows use the same exact primary/secondary action policy.
- [ ] Create Branch exists only in the Git-panel popover, uses the exact unmatched submitted query, and opens no modal.
- [ ] Rename and Checkout As use paired presentation/mutation actions; presentation starts no Git command or branch Activity Event.
- [ ] Modal submission preserves captured repository, context, exact ref, and submitted name after focus movement; cancel starts no mutation.
- [ ] Every branch request carries canonical repository identity and exact full ref where applicable.
- [ ] Every branch presentation and mutation request preserves the captured accepted Git context generation; initial and final preflight reject a changed generation, including A→B→A with repeated repository/ref identity.
- [ ] Branch list is an independent last-known-good refresh slice and never fetches.
- [ ] Porcelain-v2 status remains authoritative for current branch, detached state, upstream, and ahead/behind.
- [ ] Local switch carries compatible dirt and refuses overwrite-risk dirt without force, merge, discard, reset, or stash.
- [ ] Create validates an explicit unchanged name and atomically creates/switches from execution-time `HEAD`.
- [ ] Remote checkout targets the exact selected cached remote ref and creates direct local tracking without guessing or fetching.
- [ ] Same-upstream derived local collision switches that exact local branch; conflicting collision requires Checkout As.
- [ ] Rename affects only the captured current attached branch and uses non-force collision protection.
- [ ] Delete always uses exact target-bound one-use confirmation, disallows current/other-worktree/wrong-kind/stale/tip-changed targets, and uses non-force merged protection.
- [ ] Every mutation final-preflights inside the repository queue and repository-wide pending blocks conflicting panel/palette actions.
- [ ] Command-started success and possible partial failure refresh Branch, status, materialized History, and active working-tree diffs through the coordinator.
- [ ] Captured commit/stash panes remain bound to immutable object identity after branch changes.
- [ ] Read and mutation failures retain last-known-good UI where safe and produce actionable inline, Activity Event, and bounded trace evidence.
- [ ] Picker/modal query, selection, draft, pending, confirmation, rows, and watcher generation do not persist or restore.
- [ ] Remote/SSH contexts start no local branch read, mutation, watcher, modal, or picker flow.
- [ ] Existing status/stage/commit, History/Stash, Changes-pane, watcher, palette, restore, and remote-privacy behavior remains passing.
- [ ] No fetch/pull/push/publish, force, arbitrary-base, worktree, branch diff, stash-to-branch, GitHub/PR, remote Git, persistence, polling, or scale work entered scope.
- [ ] Focused and full SwiftPM, unit, component, and integration commands execute and pass or any unrelated baseline failure is recorded with independent `.08` evidence.
- [ ] `IbudoDebug.app` builds and repository-wide SwiftLint `file_length` exits with no error-level findings.
- [ ] Manual picker placement/density, keyboard/search feel, focus restoration, long-name readability, feedback clarity, and confirmation wording remain user-owned.

## Completion Evidence Map

| Catalog criterion | Completion evidence |
| --- | --- |
| Branch switch refuses unsafe dirty-tree cases according to policy. | Real-repository compatible/overwrite-risk switch tests, command-flag guards, exact local-ref preflight, and panel/palette action-routing tests. |
| Create and rename require explicit names. | Git-backed name-validation tests, exact-input payload tests, attached/detached create tests, current-only rename/collision tests, and modal retained-input evidence. |
| Delete confirms and disallows deleting current branch. | Exact target-bound confirmation/cancel/replay/mismatch tests, final object-ID preflight, current/other-worktree/unmerged refusal tests, and non-force command evidence. |
| Remote branch checkout creates local tracking branch. | Exact cached remote-ref parser/action tests, duplicate-remote real-repository tests, direct-upstream assertions, derived-name collision policy tests, and no-fetch command guards. |

Completion does not include `.09` GitHub/PR workflows, network sync, force operations, arbitrary-base creation, worktree workflows, branch/range diffs, stash-to-branch, remote Git, persistence, polling, or speculative large-repository tuning.
