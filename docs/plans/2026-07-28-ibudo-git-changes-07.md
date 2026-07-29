# Ibudo Git Changes 07 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Make the existing Git History tab operational with bounded recent commits, exact captured commit and stash diffs, and safe queued stash create/apply/pop/drop workflows that preserve current repository truth and last-known-good UI state.

**Architecture:** Extend the existing repo-scoped Git store, refresh service, per-repository operation queue, and captured Changes-pane runtime. Native Swift owns full Git object identity, opaque row targets, dynamic confirmation authority, mutations, refresh, persistence, diagnostics, and stale-result rejection; the existing pane-keyed WebKit renderer receives only source-neutral read-only `DiffDocument` values.

**Tech Stack:** Swift 6, SwiftPM, SwiftUI, AppKit, WebKit, XCTest, Swift Testing, Git CLI, existing `IbudoDiffRuntime`, `RuntimeTraceRecorder`, and `ActivityEventStore`

**Source Spec:** `docs/specs/2026-07-28-ibudo-git-changes-07-design.md`

---

## Repo Reconciliation

- Verified: catalog prerequisites `git-changes.05` and `git-changes.06` are complete. `.05` owns captured Changes panes and the renderer; `.06` owns repository-keyed refresh/watch coordination and mutation fan-out.
- Verified: `GitRepositoryStore` already owns repo-scoped working-tree, bounded history, and bounded stash slices with per-slice generation checks and last-successful snapshot retention.
- Verified: `GitRepositoryRefreshService` already reads at most 50 recent commits and 20 stashes. History rows already carry full commit hashes and parent hashes; stash hashes are optional and stash branch/time presentation metadata is not currently populated.
- Verified: `GitHistoryParser` and `GitStashParser` use record and field separators. The stash parser preserves command order, and no presentation sorting currently changes Git's reflog order.
- Verified: `GitFocusedRepoRuntimeModel` lazily materializes History and Stash when the History tab is visited, preserves same-repository snapshots during refresh, and validates workspace, tab, source pane, context generation, provider generation, and canonical repository before publication.
- Verified: `GitPanelModel` currently truncates history to three non-interactive rows and reduces all stashes to a count plus first subject. `GitPanelView` has no history-row activation, stash-row actions, or stash-create picker.
- Verified: `GitRepositoryMutationService` and `GitFocusedRepoMutationCoordinator` currently cover stage, unstage, and commit only. `GitOperationQueue` already serializes mutations by canonical repository and permits independent repositories to progress concurrently.
- Verified: `GitRefreshRoutingPolicy` already maps mutation refresh domains to working-tree, History, Stash, and visible working-tree diff invalidation. Stash operations must use that path, including failures after command execution starts.
- Verified: `ChangesPaneContext` persists only working-tree source mode today. Reuse is canonical repository plus source workspace/tab; `WorkspaceTabStore` and `GitRuntimeCoordinator` must extend that identity with captured source kind and full object identity without regressing working-tree selected-file updates.
- Verified: `ChangesPaneRuntimeModel` owns pane generation, request cancellation, last-safe document, selected file, rail state, renderer restore hints, and one renderer handle per pane. It currently assumes every source requires working-tree status and exposes Stage/Unstage controls.
- Verified: `GitChangesDiffService` and `GitUnifiedPatchParser` provide bounded source-neutral document and fallback behavior for working-tree diffs. Commit/stash acquisition can reuse the parser and render policy without adding a renderer, cache, or WebView.
- Verified: the action system supports async handlers and handler-issued target-specific `ActionConfirmationPrompt` values. The generic descriptor confirmation gate is insufficient because Apply/Pop depend on current dirty state and every stash confirmation must be target- and generation-bound.
- Verified: production Swift source directories and SwiftPM test directories are recursive. New component/integration test files under `IbudoTests` require explicit `project.yml` membership and exclusion from `IbudoUnitTests`, followed by `just generate`.
- Reconciled persistence: legacy `ChangesPaneContext` payloads must decode as their existing working-tree source. History/stash lists, patches, picker drafts, operation state, confirmations, and watcher/refresh receipts remain runtime-only.
- Reconciled UI acceptance: automated tests and a rebuilt `IbudoDebug.app` are agent-owned evidence. Visual placement, picker and alert feel, keyboard behavior, focus, scrolling, and interaction acceptance remain user-owned.

No catalog, completion-tracker, architecture, or current-repo contradiction requires expanding or changing the approved specification.

## Local Command Policy

- Do not commit unless the user explicitly requests it.
- Work on the current branch unless the user explicitly requests a branch.
- Run every Swift, SwiftPM, XcodeGen, Xcode, SwiftLint, and wrapping `just` command outside the sandbox.
- Use `just swiftpm-test` or focused `swift test --filter ...` selectors for pure contracts, parsers, policies, Git services, and pane-store behavior.
- Use `just focused-test <scheme> <selector>` for component and integration evidence so shared DerivedData, serial execution, and `-enableCodeCoverage NO` remain intact.
- Treat a selector that executes zero tests as failed evidence.
- Use real test-owned temporary Git repositories for Git behavior. Bound waits and command timeouts, remove every repository after each test, and leave no large artifacts under `/private/tmp`.
- Add new Xcode test files to `project.yml`, exclude component/integration files from `IbudoUnitTests`, then run `just generate`.
- Do not rebuild or modify the diff renderer bundle unless a verified source-neutral document incompatibility requires it. Normal app builds consume the committed bundle.
- After every Swift change, run repository-wide `swiftlint lint --no-cache --only-rule file_length`. It must exit successfully with no error-level findings; split only along cohesive ownership or test-suite boundaries.
- Build the debug app with `just build-debug-app` after runtime composition, action routing, and AppShell wiring are complete.
- Manual visual, picker, confirmation, keyboard, focus, scrolling, and interaction acceptance remains user-owned.

## File / Ownership Map

- Modify: `IbudoCore/Git/GitContracts.swift`
  Preserve repository snapshot ownership while making full stash object identity mandatory in successful rows where the current type can remain cohesive.
- Create or modify cohesively: `IbudoCore/Git/GitHistoryStashContracts.swift`
  Owns captured source identity, opaque history/stash presentation targets, stash-create targets, dirty-tree policy, confirmation binding values, and stable failure classifications if those additions would overgrow existing core files.
- Modify: `IbudoCore/Git/ChangesPaneContracts.swift`
  Persists exact working-tree/commit/stash source identity with backward-compatible working-tree decoding and immutable replacement helpers.
- Modify: `IbudoCore/Git/GitRepositoryWatchContracts.swift` and `IbudoCore/Git/GitRefreshRoutingPolicy.swift` only where captured-source receipts or stash mutation effects require cohesive extension of `.06`.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ChangesPaneContractSwiftPMTests.swift`, `GitContractSwiftPMTests.swift`, and a focused history/stash policy suite.
- Modify: `IbudoServices/Git/GitParsers.swift` and `GitRepositoryRefreshService.swift`
  Preserve bounded Git order while acquiring complete stash row identity and optional presentation metadata.
- Create: `IbudoServices/Git/GitCapturedDiffContracts.swift` and `GitCapturedDiffService.swift`
  Own exact commit/stash source validation and bounded read-only document acquisition through the existing unified-patch parser and render policy.
- Modify: `IbudoServices/Git/GitRepositoryMutationService.swift`
  Owns validated stash argv, selector-to-object preflight, target availability, command-started outcomes, and refresh obligations.
- Modify: `IbudoServices/Git/GitOperationQueue.swift` only if a narrow queue-owned final-preflight seam is required; do not replace or generalize the queue beyond Git repository operations.
- Test: focused parser, refresh-service, captured-diff, mutation-service, and queue suites under `SwiftPMTests/IbudoServicesSwiftPMTests/`.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore+PaneCreation.swift`
  Reuses panes only for the exact captured repository/source identity and preserves working-tree behavior.
- Modify: `Ibudo/Runtime/ChangesPaneRuntimeDependencies.swift`, `ChangesPaneRuntimeModel.swift`, its cohesive extensions, `ChangesPaneProjectionBuilder.swift`, and `DiffRuntimeCoordinator.swift`
  Acquire either working-tree or read-only captured sources, publish only current identity, preserve last-safe documents, suppress mutation controls for commit/stash sources, and release source tasks with the pane.
- Modify: `Ibudo/Runtime/GitRuntimeCoordinator.swift`
  Opens/focuses exact commit and stash sources from current native targets without repurposing working-tree panes.
- Modify: `Ibudo/SessionPayloads.swift` and restore tests only as required by the changed `ChangesPaneContext` Codable contract; the typed context remains the persistence authority.
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`, `GitFocusedRepoRuntimeStore.swift`, and `GitFocusedRepoMutationCoordinator.swift`
  Own current native row-target lookup, pending stash state, dynamic authorization, queued execution, inline feedback, and post-operation refresh dispatch.
- Create if cohesive: `Ibudo/Git/GitStashMutationAuthorization.swift`
  Owns transient one-use, target- and generation-bound confirmation state. It must not persist or contain arbitrary view-supplied repository data.
- Modify: `IbudoCommands/Git/GitActionHandlers.swift`, `IbudoCommands/BuiltInGitActionDescriptors.swift`, and current command action tests.
  Add stable typed Git action authority and async/dynamic confirmation routing.
- Modify: `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+Registry.swift`, `GitRuntimeComposition.swift`, and narrow runtime composition seams needed to inject the new reads and mutations.
- Modify: `IbudoAppShell/Git/GitPanelPresentationModels.swift`, `GitPanelTransientState.swift`, `GitPanelModels.swift`, and `GitPanelView.swift`.
  Replace previews with operational bounded rows, scoped pending/failure states, discoverable row actions, and one transient stash-create flow.
- Create if cohesive: `IbudoAppShell/Git/GitStashCreatePicker.swift`.
- Test: extend `IbudoTests/GitPanelViewTests.swift`, splitting only along cohesive History/Stash ownership if `file_length` requires it.
- Test: extend current Git-context, refresh-coordinator, Changes-pane, restore, remote-privacy, diagnostics, and hosted-app suites; create narrowly named component files only where current suite ownership is insufficient.
- Modify: `project.yml`; generated `Ibudo.xcodeproj/project.pbxproj` only through `just generate` when test membership changes.
- Create after all implementation verification passes: `docs/specs/2026-07-28-ibudo-git-changes-07-completion.md`.
- Modify after all implementation verification passes: `docs/specs/2026-06-02-ibudo-task-completion.md`.

Preferred new file and suite names may adapt to existing module naming if ownership, target membership, and verification remain equivalent. Do not add recursive production source files individually to `project.yml`.

## Explicit Non-Goals

- Do not add history pagination, continuation tokens, Load More, search, filters, a Git graph, prefetch, or adaptive list limits.
- Do not add file history, file-at-commit workflows, commit messages inside diff documents, combined-merge views, or per-parent selection.
- Do not add Copy SHA, Copy Stash Ref, Open On GitHub, Create Branch From Stash, stash clear/export/import, or stash search.
- Do not add interactive, partial, path-selected, ignored-file, or command-line-editor stash creation.
- Do not add an Apply/Pop `--index` option or include ignored files with `--all`.
- Do not add checkout, reset, revert, cherry-pick, amend, uncommit, branch workflows, GitHub/PR workflows, fetch, pull, push, publish, or any network operation.
- Do not add remote Git or run local `git -C` against SSH/remote paths.
- Do not expose working-tree file/hunk mutation controls in commit/stash panes or add hunk staging, discard, comment chips, renderer redesign, another message channel, or another WebView.
- Do not add a permanent History pane, permanent Stash pane, second repository model, second diff renderer, or durable diff cache.
- Do not persist history/stash rows, patches, picker drafts, pending operations, confirmation IDs, dirty-state snapshots, queue state, refresh tasks, watcher receipts, or diagnostics payloads.
- Do not add polling, speculative preloading, automatic network refresh, broad watcher activation for cached repositories, profiling infrastructure, or large-repository tuning from `hardening.02`.
- Do not refactor unrelated Git actions, generic confirmation infrastructure, AppShell chrome, or renderer code.

## Mutation, Confirmation, And Failure Safety

- Create, Apply, Pop, and Drop are external repository mutations. Only the native action/runtime path may authorize them; views and renderer payloads provide opaque target IDs or closed enums, never repository paths, refs, object IDs, or argv.
- Initial Apply/Pop/Drop preflight is read-only. Cancel issues no Git mutation command, creates no refresh receipt, and leaves repository/store/pane state unchanged.
- Every confirmed mutation enters the existing per-repository queue. The queue-owned closure performs the final current repository, stash selector/object, working-tree, confirmation-target, and generation checks immediately before command invocation.
- A stale, mismatched, replayed, wrong-action, wrong-repository, wrong-stash, or wrong-generation confirmation is consumed or rejected and cannot authorize another command.
- When final queued preflight observes state that no longer matches the current action or confirmation, the action ends before command invocation. The runtime publishes an operation-scoped inline notification in the current repository's Stashes section, and the user must invoke the action again to start a fresh preflight. The same dispatch never returns a second prompt.
- Drop always requires a destructive exact-target confirmation. Apply/Pop require confirmation for every current dirty state defined by the specification and no confirmation for a current clean tree.
- Stash selector equality protects the repository state observed before invocation; it is not represented as an atomic lock against an external reflog mutation during Git execution. Git's result and mandatory refresh remain authoritative.
- A command that starts creates a mandatory immediate status/Stash refresh obligation on success and on timeout, cancellation, conflict, or other failure that may have partially changed the worktree/index/reflog.
- A failure before command invocation creates no mutation refresh obligation. It refreshes the affected slice only when current identity must be reacquired for safe presentation.
- Final-preflight inline notifications are runtime-only presentation state. They are not confirmation authority, do not retry the action, and do not persist.
- Apply success retains the stash. Pop removal is accepted only from refreshed truth. A Pop conflict must not be reported as removal. Drop success is also accepted only from refreshed truth.
- Mutation service methods are not automatically retried. The user must act again after current state and feedback are published.
- Read/list failures preserve the last successful affected store slice. Commit/stash diff failures preserve the pane's last safe document and exact source identity.
- All Git argv is constructed as an argument array. The optional stash message is trimmed, passed as one argument, and omitted from diagnostics, Activity Events, command summaries, and traces.

## Task 1: Exact History, Stash, Captured-Source, And Authorization Contracts

**Goal:** Pure contracts represent exact Git object identity, operational row targets, captured read-only sources, stash targets, dirty-tree policy, and one-use confirmation authority without starting Git commands or depending on SwiftUI/AppKit.

**Files / Ownership:**

- Modify: `IbudoCore/Git/GitContracts.swift`
- Create/Modify: `IbudoCore/Git/GitHistoryStashContracts.swift`
- Modify: `IbudoCore/Git/ChangesPaneContracts.swift`
- Modify: `IbudoCore/Git/GitRepositoryWatchContracts.swift` only for source-aware captured-pane receipts.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/GitContractSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ChangesPaneContractSwiftPMTests.swift`
- Create/Test: `SwiftPMTests/IbudoCoreSwiftPMTests/GitHistoryStashContractSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+ChangesPane.swift` when exact source reuse is introduced.

**Contract Delta:**

- Require every successful history row to carry a full commit object ID and every successful stash row to carry its presented reflog selector, presented index, full stash object ID, subject, optional originating branch, and optional created time.
- Keep the presented stash selector/index as mutable presentation metadata; use the full object ID as captured identity.
- Add `CapturedDiffSource` with working-tree mode, commit object ID, and stash presented-ref plus object-ID cases. Keep exact names adaptable, but the serialized cases and identity distinctions are contractual.
- Decode legacy `ChangesPaneContext` values without a captured source as their existing working-tree source and preserve current selected file, file rail, display mode, and renderer restore hints.
- Make `ChangesPaneContext.hasSameStableIdentity` include canonical repository, source workspace, source workspace tab, source kind, and full commit/stash object identity. Preserve current working-tree pane reuse.
- Exclude mutable stash ref/index, selected file, rail state, renderer hints, current terminal focus, source pane focus history, branch, and HEAD from stable captured source identity.
- Add opaque native presentation IDs for history/stash rows. Equality or payload decoding of an opaque ID alone must not reveal or authorize a repository path/ref/object.
- Add the five closed stash-create targets: tracked, tracked keeping index, include untracked, staged, and validated unstaged.
- Add pure target-availability policy over the current accepted working-tree snapshot. Conflicted/unmerged and unsupported states are unavailable rather than silently mapped to another target.
- Define dirty state as staged, unstaged, untracked, partially staged, renamed, deleted, or conflicted changes. Ignored-only state is clean.
- Add pure confirmation binding over canonical repository identity, action kind, stash object ID, and preflight state generation, with one-use/replay semantics represented outside persistence.
- Extend captured-pane refresh receipts only enough to distinguish working-tree mode from commit/stash object identity and desired accepted slices.

**Required Evidence:**

```sh
swift test --filter IbudoCoreSwiftPMTests.GitHistoryStashContractSwiftPMTests
swift test --filter IbudoCoreSwiftPMTests.ChangesPaneContractSwiftPMTests
swift test --filter IbudoCoreSwiftPMTests.GitContractSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceTabStoreSwiftPMTests
```

- Before implementation, the new suite is expected to fail because the contracts do not exist.
- After implementation, selectors execute nonzero tests and prove full-object identity, legacy working-tree decode, source equality, exact pane reuse/non-reuse, native order retention, all dirty-state rows, ignored-only cleanliness, target availability, and confirmation mismatch/replay rejection.

**Implementation Guidance:**

- Keep pure values `Sendable` and `Equatable`; use `Hashable` where they key native lookup maps or pane identity.
- Add `Codable` only to values that are persisted with pane intent or already belong to repository snapshot serialization.
- Preserve existing public working-tree names and decode behavior where changing them would create an unnecessary migration.
- Keep prompt text, native lookup maps, queue state, and timestamps used only for runtime ownership out of the persisted context.

**Allowed Freedom:**

- Split object identity, stash policy, and confirmation binding into separate cohesive core files if `file_length` requires it.
- Keep existing `hash` property labels behind compatibility accessors if a clearer `objectID` property can be introduced without broad churn.

**Do Not Change:**

- Renderer bridge schemas, Git command execution, SwiftUI views, generic action confirmation behavior, or repository cache ownership.
- Existing working-tree stage/unstage availability or pane reuse beyond adding the required source identity.

**Replan If:**

- Exact source identity cannot remain representable without persisting raw patches or repository snapshots.
- Backward decoding of shipped working-tree pane intent requires a migration not covered by the approved specification.

## Task 2: Bounded Metadata And Exact Commit/Stash Diff Acquisition

**Goal:** Existing repository refresh returns complete bounded operational rows in Git order, while a source-specific read service produces read-only structured documents for exact commit and stash object IDs.

**Files / Ownership:**

- Modify: `IbudoServices/Git/GitParsers.swift`
- Modify: `IbudoServices/Git/GitRepositoryRefreshService.swift`
- Create: `IbudoServices/Git/GitCapturedDiffContracts.swift`
- Create: `IbudoServices/Git/GitCapturedDiffService.swift`
- Reuse/Modify only if required: `IbudoServices/Git/GitUnifiedPatchParser.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitParserSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryRefreshServiceSwiftPMTests.swift`
- Create/Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitCapturedDiffServiceSwiftPMTests.swift`
- Reuse parser regressions: `GitUnifiedPatchParserSwiftPMTests.swift` and `GitChangesDiffServiceRegressionSwiftPMTests.swift`.

**Contract Delta:**

- Preserve the existing bounded history and stash limits; `.07` adds no pagination, continuation state, adaptive sizing, or secondary cache.
- Keep delimiter-safe machine-readable history and stash queries. Reject malformed records, abbreviated/missing object identity, invalid selectors, invalid dates, reserved delimiters, and over-bounded output with stable Git-domain failures.
- Preserve `git stash list` output order exactly. Do not sort by localized time, subject, branch, selector, or index.
- Populate optional stash branch/time only from bounded recognized data; absence remains `nil` and does not invalidate an otherwise exact row.
- Validate that a requested commit object still resolves as a commit in the captured canonical repository before diff acquisition.
- Compare a normal or merge commit's first parent with the commit. Compare a root commit's empty tree with the commit. Do not request combined merge or alternate-parent output.
- Validate a stash source by full object ID and acquire its saved delta relative to its base, including recorded untracked content when present.
- Expose a bounded non-mutating read that resolves a presented stash selector to its current full object ID for the runtime's final open preflight.
- Never substitute current HEAD, a branch name, or whatever object occupies a stale stash selector for the captured full object ID.
- Feed bounded patch output through the existing `GitUnifiedPatchParser`, render policy, binary/rename/delete/mode/submodule/long-line/fallback behavior, and source-neutral `DiffDocument`.
- Build a read-only file rail and capabilities: navigation, copy, find, selection, progress, and fallback remain; file/hunk mutation capabilities are absent.
- Use bounded source keys or opaque fingerprints. Do not put raw object IDs, repository paths, subjects, authors, messages, or patch content into diagnostics.
- Classify cancellation, timeout, Git unavailable, object unavailable/wrong type, output bound, parse failure, and command failure distinctly enough for runtime feedback and Activity evidence.

**Required Evidence:**

```sh
swift test --filter IbudoServicesSwiftPMTests.GitParserSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryRefreshServiceSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitCapturedDiffServiceSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitUnifiedPatchParserSwiftPMTests
```

- Parser fixtures prove full IDs, optional metadata, malformed-record rejection, and unchanged newest-first stash order.
- Real temporary repositories prove root, ordinary, and merge first-parent commit diffs; exact behavior after branch/HEAD movement; stash diffs with tracked and recorded untracked content; and no alias after external stash creation/renumbering.
- Existing rename, delete, binary, mode-only, submodule, long-line, truncation, and fallback regression tests remain passing.

**Implementation Guidance:**

- Prefer a narrow captured-diff service over adding source branches throughout the working-tree service. Share the parser, render policy, rail builder primitives, and error classifier where ownership remains clear.
- Use explicit argv, disabled external diff/text conversion/color, bounded stderr, cancellable tasks, and full object IDs obtained from Git.
- Use real Git repositories for behavior; mocks remain appropriate only for parser and timeout/error boundaries.

**Allowed Freedom:**

- Extract shared read-only document construction from `GitChangesDiffService` if that avoids duplication without changing working-tree behavior.
- Exact internal request/snapshot type names may adapt to existing service conventions.

**Do Not Change:**

- Working-tree diff semantics, file action tables, renderer bundle, repository store generations, or refresh coalescing.
- History list limits or existing `.05` aggregate/render bounds without evidence of a correctness failure.

**Replan If:**

- Including recorded untracked stash content requires a second parser or renderer contract rather than the existing source-neutral document path.
- Exact commit/stash object validation cannot be performed with bounded non-mutating Git commands.

## Task 3: Queued Stash Mutation, Final Preflight, And Refresh Obligations

**Goal:** Create, Apply, Pop, and Drop use validated argv, one per-repository queue, current target/dirty-state preflight, exact confirmation authority, and mandatory post-command refresh even after possible partial failure.

**Files / Ownership:**

- Modify: `IbudoServices/Git/GitRepositoryMutationService.swift`
- Modify: `IbudoServices/Git/GitOperationQueue.swift` only for a narrow final-preflight or command-started outcome seam.
- Create/Modify: service contracts for stash mutation requests, preflight observations, and command-started results.
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryMutationServiceSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitOperationQueueSwiftPMTests.swift`
- Create/Test if cohesive: `SwiftPMTests/IbudoServicesSwiftPMTests/GitStashMutationServiceSwiftPMTests.swift`.

**Contract Delta:**

- Map targets to Git-native stash creation behavior:
  - tracked changes;
  - tracked changes while keeping the index applied;
  - tracked plus untracked while leaving ignored files;
  - staged changes only;
  - validated tracked unstaged changes while retaining current staged/index state.
- Trim the optional message. Omit an empty message argument and pass non-empty content as one argv value.
- Revalidate target availability against current authoritative status immediately before the create command. Unsupported/conflicted states fail without another target being selected.
- Resolve a selected presented stash ref immediately before Apply/Pop/Drop and require its full object ID to equal the native captured target.
- Apply without dropping; Pop relies on Git to remove only after successful application; Drop addresses the final-preflight-matched selector.
- Use normal Apply/Pop behavior with no `--index`. Never include ignored files.
- Serialize every stash command in the existing `GitOperationQueue`. Prove same-repository ordering and cross-repository independence.
- Carry enough final-preflight state to reject stale/wrong/replayed confirmation authority before command invocation.
- Distinguish pre-command refusal from command-started success/failure. Once a command starts, return or attach refresh domains for working-tree/branch metadata, Stash, and active working-tree diff invalidation even when Git fails, times out, cancels, or conflicts.
- Do not invalidate History solely because a stash changes. Preserve the existing `.06` policy when a Git result actually changes HEAD.
- Never auto-retry a mutation or claim a stash was retained/removed until refreshed repository truth is accepted.

**Required Evidence:**

```sh
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryMutationServiceSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitStashMutationServiceSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitOperationQueueSwiftPMTests
swift test --filter IbudoCoreSwiftPMTests.GitRefreshRoutingPolicySwiftPMTests
```

- Real repositories prove optional messages and every target's exact worktree/index/untracked/ignored result.
- Tests prove clean Apply, confirmed dirty Apply/Pop, Apply retention, Pop success removal, Pop conflict retention plus conflict truth, Drop removal, stale selector/object refusal, unsupported create refusal, and no command on cancelled/unconfirmed paths.
- Queue tests prove same-repo serialization, independent repos, final preflight after queue wait, replay rejection, and no operation ownership leak after every result.
- Failure tests prove refresh is required only after command start and includes status, Stash, and active working-tree diff invalidation.

**Implementation Guidance:**

- Keep final selector/object and dirty-state reads inside the queue-owned operation immediately before invocation. An earlier UI preflight is not mutation authority.
- If a confirmed request reaches changed state, consume the old authority, end safely before the command, and return a typed refusal. The runtime publishes the action-specific inline notification; only a new user invocation may start another preflight or prompt.
- Preserve existing stage/unstage/commit service signatures and behavior.

**Allowed Freedom:**

- A typed stash execution outcome or a narrowly enriched `GitContractError` may carry `commandStarted` and refresh obligations; prefer the smallest shape that cannot lose partial-failure refresh.
- A dedicated stash mutation service is allowed if adding this contract to `GitRepositoryMutationService` would violate cohesive ownership or `file_length`.

**Do Not Change:**

- Generic process runner shell policy, unrelated Git mutation retry behavior, watcher routing, or repository-store ownership.
- Add rollback/reset commands after a failed Apply/Pop; refreshed external Git truth is authoritative.

**Replan If:**

- The current queue cannot place the final preflight immediately before invocation without marking Cancel as an operation or holding a queue slot while a user prompt is open.
- A stash target cannot satisfy its approved worktree/index postcondition in real Git evidence.

## Task 4: Exact Captured Commit/Stash Pane Runtime And Persistence

**Goal:** Commit and stash rows open/focus exact read-only captured panes that reuse the existing renderer and persist reconstructible source intent without retargeting or mutating working-tree panes.

**Files / Ownership:**

- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore+PaneCreation.swift`
- Modify: `Ibudo/Runtime/GitRuntimeCoordinator.swift`
- Modify: `Ibudo/Runtime/ChangesPaneRuntimeDependencies.swift`
- Modify: `Ibudo/Runtime/ChangesPaneRuntimeModel.swift` and cohesive acquisition/state extensions.
- Modify: `Ibudo/Runtime/ChangesPaneProjectionBuilder.swift`
- Modify: `Ibudo/Runtime/DiffRuntimeCoordinator.swift`
- Modify: `Ibudo/SessionPayloads.swift` only if changed context coding requires it.
- Modify: `Ibudo/RuntimeComposition/GitRuntimeComposition.swift`
- Reuse: `IbudoServices/Git/GitCapturedDiffService.swift` for the Task 2 read-only presented-selector resolution contract.
- Test: current Changes-pane contract, pane-store, Git identity, runtime, restore, diagnostics, and hosted suites.

**Contract Delta:**

- Open/focus reuse requires captured repository, source workspace, source workspace tab, source kind, and full object identity. Different commits/stashes never alias; a working-tree pane is never repurposed.
- Preserve current working-tree same-source reuse and selected-file synchronization through both `WorkspaceTabStore` and Bonsplit `surface.updatePaneContent(...)`.
- Revalidate the current followed local repository and selected native target before creating or focusing a pane. For a stash open, `GitRuntimeCoordinator` uses the injected captured-diff service to resolve the row's currently presented selector in that repository and requires it to equal the captured full object ID. A missing or mismatched selector rejects the activation, requests an immediate Stash-slice refresh, and creates or focuses no pane; the user must act on a current row. Capture only the canonical repository plus exact full object identity.
- Route working-tree sources through existing shared status/diff acquisition. Route commit/stash sources directly through exact captured-diff acquisition without working-tree mode switching or file mutations.
- Publish only when live pane ID, captured repository, captured source kind/object, request ID, document ID, generation, selected source, and renderer model remain current.
- Keep one renderer handle per pane content ID and reuse the existing file rail, navigation, selection, copy, find, progress, fallback, focus, recovery, and teardown behavior.
- Hide/disable Working Tree/Staged switching and Stage/Unstage controls for commit/stash sources in both native projection and renderer capabilities.
- Keep the last safe document visible during refresh, object unavailability, parse/command failure, or renderer degradation. Never adopt current HEAD or a newly occupying stash selector.
- When accepted Stash state still contains the same object under another selector, keep the pane current. When accepted Stash state no longer contains the object, mark source unavailable while retaining the last safe document.
- Explicit Refresh retries the same exact source after current local repository validation.
- Persist canonical repository, workspace/tab provenance, source kind, full object ID, descriptive stash ref, selected file, rail state, and renderer hints. Do not persist document bytes or list state.
- Restore validates local repository and exact source before acquiring a fresh document. Remote context cannot restore or reinterpret a local captured source.
- Pane close, replacement, app termination, and renderer teardown cancel source acquisition and release runtime ownership deterministically.

**Required Evidence:**

```sh
swift test --filter IbudoCoreSwiftPMTests.ChangesPaneContractSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceTabStoreSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapChangesPaneTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/ChangesPaneHostedAppTests
```

- Tests prove exact reuse/non-reuse, working-tree non-repurposing, full-ID persistence/restore, context/branch/HEAD/ref renumber non-retargeting, last-safe retention, explicit exact refresh, read-only capabilities, WebView reuse/recovery, and close cancellation.
- Real temporary-repository/runtime tests publish a stash row, externally create or remove a stash so its selector is renumbered or missing, then activate the old row and prove selector/object rejection, requested Stash refresh, and no pane creation or focus.
- Hosted evidence confirms the existing file rail and renderer work for commit/stash documents with no mutation controls.

**Implementation Guidance:**

- Keep `ChangesPaneRuntimeModel` as the pane-scoped publication and last-safe authority; do not fall back to the legacy fixture-only `DiffRuntimePaneModel` for production history/stash panes.
- Add source-specific cohesive extensions rather than pushing the current large runtime files over `file_length` error thresholds.
- Read-only panes may consume accepted Stash refreshes, but must not request working-tree status or active working-tree diff invalidation.

**Allowed Freedom:**

- The read-only projection may use the existing Changes shell with source-aware capabilities or a thin source-aware wrapper around the same model.
- Exact unavailable-state wording may follow current AppShell conventions while retaining stable diagnostic codes.

**Do Not Change:**

- Renderer bundle, file-rail interaction model, working-tree staging behavior, focus contract, or pane kind.
- Persist patches, repository snapshots, or list rows to make restore appear instant.

**Replan If:**

- Production history/stash panes would require a second renderer handle/channel or a new pane kind.
- Source-aware reuse cannot update both store and live Bonsplit content atomically through existing seams.

## Task 5: Native Git Actions, Dynamic Confirmation, Refresh, And Diagnostics

**Goal:** All history/stash entry points dispatch stable native actions, re-resolve opaque current targets, authorize dynamic prompts safely, publish mandatory refresh, and record bounded Git evidence.

**Files / Ownership:**

- Modify: `IbudoCommands/Git/GitActionHandlers.swift`
- Modify: `IbudoCommands/BuiltInGitActionDescriptors.swift`
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`
- Modify: `Ibudo/Git/GitFocusedRepoMutationCoordinator.swift`
- Create/Modify: `Ibudo/Git/GitStashMutationAuthorization.swift`
- Modify: `Ibudo/Git/GitRefreshCoordinator.swift` and `.06` receipt/effect seams only as required for accepted Stash publication and partial-failure refresh.
- Modify: `Ibudo/Runtime/GitRuntimeCoordinator.swift`
- Modify: `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+Registry.swift`
- Modify: `Ibudo/RuntimeComposition/GitRuntimeComposition.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/GitActionSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests.swift`
- Test: current component Git-context, refresh, remote-privacy, diagnostics, and Activity suites.

**Contract Delta:**

- Register stable `git.*` actions for open commit diff, open stash diff, create stash, apply stash, pop stash, and drop stash.
- Use typed payload schemas. Row actions accept only an opaque native target ID; stash creation accepts only the closed target enum and optional message.
- Declare commit/stash opens as session mutations and user-triggered reads; declare stash commands as external mutations. Record user-triggered success/failure Activity behavior.
- Re-resolve every opaque target through the current History-tab native presentation model and current followed-repository receipt. A target from another repo/tab/generation or a missing/expired row is unavailable and triggers safe slice revalidation; stash-open dispatch then performs Task 4's native presented-selector/object preflight before pane creation or focus.
- Keep static descriptor confirmation disabled for Apply/Pop/Drop. Async runtime preflight returns a target-specific prompt only when current state requires it.
- Apply/Pop on a clean current tree proceeds without a prompt. Current dirty Apply/Pop returns a prompt naming the action and bounded stash metadata. Drop always returns a destructive prompt. Every prompt includes Cancel through the existing alert flow.
- Bind and consume confirmation authority by repository, action, stash object ID, and preflight state generation. Final queued preflight remains authoritative.
- If final queued preflight rejects changed state, stale authority, or a changed exact target, do not return another confirmation prompt from the same dispatch. End before Git invocation, publish a current-operation inline notification, and require the user to invoke Apply, Pop, or Drop again.
- While one stash mutation is pending for a repository, disable conflicting create/apply/pop/drop actions; keep read-only row navigation and open captured panes available.
- After every command-started result, prepare visible working-tree Changes panes, submit immediate status/Stash refresh through `GitRefreshCoordinator`, and let accepted status fan out diff reacquisition. Watcher events may form one bounded trailing `.06` refresh.
- Preserve safe rows and documents on refresh/mutation failure. Publish scoped inline feedback from current operation identity only; a late operation cannot overwrite newer feedback. Final-preflight refusal copy is action-specific: `Stash was not applied`, `Stash was not popped`, or `Stash was not dropped`, followed by `The repository changed before Git could start. Review the current changes and try again.`
- User-triggered commit/stash diff acquisition and every command-started stash mutation record bounded success/failure Activity Events. Background cancellation may remain trace-only.
- Trace repository identity, surface receipt, source kind, bounded opaque source fingerprint, operation family, request/operation/generation IDs, confirmation phase, refresh slices, duration, result, and stable code.
- Exclude absolute paths, stash messages, commit subjects, authors, filenames/content, raw patches/output, environment values, prompt text, and arbitrary payloads from traces and Activity metadata.
- Remote/SSH contexts expose current unavailable behavior and start no local read, mutation, watcher, pane capture, or target lookup.

**Required Evidence:**

```sh
swift test --filter IbudoCommandsSwiftPMTests.GitActionSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.BuiltInActionCatalogSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitRefreshDiagnosticsSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
just focused-test IbudoComponentTests IbudoComponentTests/GitRefreshCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapChangesPaneTests
```

- Action tests prove IDs, schemas, side effects, async routing, availability, opaque target rejection, and absence of static confirmation.
- Component tests prove clean/dirty/drop prompts, target copy, stale/wrong/replayed confirmation refusal, final-preflight inline notification, fresh user invocation after refusal, same-repo pending exclusion, independent repositories, immediate success/partial-failure refresh, visible working-tree diff fan-out, and remote exclusion.
- Diagnostics tests scan structured metadata and prove required bounded fields without sensitive content.

**Implementation Guidance:**

- Follow the existing single-round async command-routing confirmation loop and native prompt-state patterns. Keep stash authority and changed-state inline notification ownership in the Git domain rather than broadening generic confirmation behavior.
- Generate opaque target IDs and confirmation IDs natively. Do not derive authority by concatenating repository paths, refs, object IDs, subjects, or messages.
- Keep internal watcher and post-mutation refresh receipts outside the action dispatcher; actions authorize user intent, while the coordinator reconciles external truth.

**Allowed Freedom:**

- Exact internal action handler grouping may differ if the six descriptors remain independently discoverable and testable.
- Inline recovery wording may follow existing Git panel conventions.

**Do Not Change:**

- Add keybindings, menus, command-palette-only extras, unrelated Git actions, or generic confirmation framework redesign.
- Report success before accepted refresh truth is published for removal-sensitive Pop/Drop outcomes.

**Replan If:**

- Operation-scoped inline notification cannot be published for every supported Git action entry point without broadening the generic confirmation framework.
- Opaque target lookup would require trusting object IDs or refs supplied directly by SwiftUI/WebKit.

## Task 6: Operational History Tab And Transient Stash Picker

**Goal:** The existing History tab presents bounded operational commit/stash rows, one transient Create Stash flow, clear pending/error states, and discoverable row actions without becoming a diff viewer.

**Files / Ownership:**

- Modify: `IbudoAppShell/Git/GitPanelPresentationModels.swift`
- Modify: `IbudoAppShell/Git/GitPanelTransientState.swift`
- Modify: `IbudoAppShell/Git/GitPanelModels.swift`
- Modify: `IbudoAppShell/Git/GitPanelView.swift`
- Create if cohesive: `IbudoAppShell/Git/GitStashCreatePicker.swift`
- Modify: `Ibudo/NativeWorkspaceTabWindowFactory.swift`
- Modify: current AppShell dispatch/presentation seam only as required to present the transient picker and existing action confirmation flow.
- Test: `IbudoTests/GitPanelViewTests.swift`, with a cohesive History/Stash extension/file if needed.
- Modify: `project.yml` and regenerate only when a new Xcode test/source membership entry is required.

**Contract Delta:**

- Keep Changes and History as the only Git-panel tabs and leave the commit box plus Changes-tab behavior unchanged.
- Show all currently bounded recent commit rows rather than a three-row preview. Display short hash, subject, author, and authored time where available; retain the opaque target ID for activation.
- Activating a commit row dispatches the exact open-commit action. It does not render a sidebar diff or expose commit mutation actions.
- Replace stash count/subject preview with the current bounded stash rows in Git order. Display selector, subject, optional branch, and optional time without resorting.
- Activating a stash row dispatches exact open-stash. Expose Apply, Pop, and Drop through a discoverable context menu or compact row action lane.
- Place one Create Stash affordance in the Stashes section. It presents one transient flow with exactly five targets, an optional message, submit, and Cancel.
- Keep picker draft runtime-only. Cancel closes it without action dispatch or state mutation.
- Represent first load, ready rows, empty history, no stashes, revalidation with retained rows, one pending mutation, failed slice with retained rows, repository unavailable, and remote unavailable distinctly.
- During revalidation or failure, keep last-safe rows visible. Do not replace them with a spinner or empty state.
- Disable the pending target row and all conflicting stash mutation/create actions for that repository. Keep commit/stash navigation and already-open panes usable.
- Show final-preflight refusal as an inline notification below the Stashes heading, not as a modal or second confirmation prompt. Keep it visible across the immediate status/Stash revalidation and clear it only when a newer stash operation begins or the followed repository/tab changes. Invoking the action again starts a fresh preflight.
- Send only model-produced opaque row IDs and closed stash targets through action requests. Views do not carry repo roots, refs, hashes, commands, or confirmation authority.
- Keep the existing unavailable Pull Requests entry unchanged.

**Required Evidence:**

```sh
just generate
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
```

- Model/view tests prove bounded rows, exact Git order, metadata presentation, empty/loading/revalidating/pending/failed/unavailable states, retained safe content, action request payloads, conflicting-action disablement, action-specific inline notification placement/lifetime, and unchanged Changes/commit/PR surfaces.
- Picker tests prove exactly five targets, optional message handling, Cancel no-op, unavailable target presentation, and one dispatch per confirmed submission.
- Tests verify no repository path/ref/object ID enters a view-constructed payload.

**Implementation Guidance:**

- Keep business availability and confirmation in native Git runtime policy. AppShell renders current presentation and dispatches requests.
- Use current AppChrome typography, spacing, context-menu, popover/sheet, focus, and pointing-hand conventions.
- Preserve the current History tab scroll-anchor behavior across same-repository refresh.

**Allowed Freedom:**

- Choose context menu or compact action lane for Apply/Pop/Drop based on the smallest accessible implementation.
- Choose popover or sheet for the transient picker if keyboard focus and cancellation are testable.

**Do Not Change:**

- Sidebar width/chrome, renderer UI, right-sidebar tab set, commit controls, Pull Requests availability, or unrelated panel models.
- Add copy, branch, search, pagination, graph, filter, or network affordances.

**Replan If:**

- Discoverable actions cannot be exposed accessibly without a broader Git-panel redesign.
- The generic confirmation presenter cannot identify the dynamic action/target or render Drop as destructive.

## Task 7: Runtime Acceptance, Completion Evidence, And Scope Closeout

**Goal:** Integrated local-repository, runtime, renderer, restore, diagnostics, and debug-build evidence proves every `.07` exit criterion before completion documentation is written.

**Files / Ownership:**

- Extend: `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift` and cohesive extensions.
- Extend: `IbudoTests/GitRefreshCoordinatorTests.swift` and cohesive extensions.
- Extend: `IbudoTests/RuntimeLaunchBootstrapChangesPaneTests.swift` and cohesive extensions.
- Extend: `IbudoTests/ChangesPaneHostedAppTests.swift`.
- Extend: current session-restore and remote Git privacy suites where their ownership applies.
- Create narrow component/integration test files only for behavior that cannot fit those existing suites cohesively.
- Modify: `project.yml`; generated `Ibudo.xcodeproj/project.pbxproj` only through `just generate`.
- Create after verification: `docs/specs/2026-07-28-ibudo-git-changes-07-completion.md`.
- Modify after verification: `docs/specs/2026-06-02-ibudo-task-completion.md`.

**Contract Delta:**

- Visiting History lazily materializes History/Stash through `.06`; cached rows remain visible through current refresh and scoped failure.
- Commit/stash row activation opens exact read-only panes; working-tree panes remain distinct; terminal focus, sidebar retarget, branch/HEAD movement, and stash renumbering do not retarget.
- Apply/Pop dirty prompts and Drop prompts pass through the same action authority from all supported entry points.
- Wrong-target, stale-generation, mismatched, and replayed confirmations fail before command invocation, preserve external state, publish the current operation's inline notification, and require a new user invocation.
- Started operations refresh status/Stash and visible working-tree panes on success and possible partial failure.
- Open stash panes retain exact identity through renumbering and last-safe content after removal/unavailability.
- Pane close and app teardown cancel acquisitions and release renderer/runtime ownership.
- Remote contexts start no local Git read, mutation, watcher, or pane.
- Activity and trace evidence covers user-triggered reads/mutations without sensitive content.
- Completion documentation records tests that actually executed separately from targets that merely built and leaves manual UI acceptance explicitly user-owned.

**Required Evidence:**

```sh
just swiftpm-test
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
just focused-test IbudoComponentTests IbudoComponentTests/GitRefreshCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapChangesPaneTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/ChangesPaneHostedAppTests
just diff-renderer-test
just diff-renderer-verify
just build-debug-app
swiftlint lint --no-cache --only-rule file_length
git diff --check
test -z "$(git diff --no-index --check /dev/null docs/specs/2026-07-28-ibudo-git-changes-07-design.md 2>&1)"
test -z "$(git diff --no-index --check /dev/null docs/plans/2026-07-28-ibudo-git-changes-07.md 2>&1)"
```

- Every focused selector executes nonzero tests and passes.
- Real-repository tests cover all five stash-create targets, ignored-file exclusion, clean/dirty Apply/Pop, Pop conflict, Drop, stale renumber, queue ordering, exact commit parents, stash untracked content, and exact-source behavior after external mutations.
- Runtime tests cover list retention, action authority, confirmation replay safety, changed-state inline notification and fresh reinvocation, refresh fan-out, source-unavailable retention, cancellation, remote exclusion, and redacted Activity/trace evidence.
- `just build-debug-app` reports `** BUILD SUCCEEDED **`.
- SwiftLint exits successfully with no `file_length` errors; warning-level findings are accepted.
- Whitespace checks produce no output.
- Write the completion document and tracker update only after the evidence above passes, then rerun `git diff --check`.

**Implementation Guidance:**

- Iterate with focused selectors; run `just swiftpm-test` only for the final acceptance pass because the full suite is intentionally slower.
- Use bounded deterministic polling in runtime tests and real process/repository state rather than fixed sleeps.
- Keep all repositories and filesystem changes test-owned and disposable.

**Allowed Freedom:**

- Split component tests along panel, captured-source, mutation/confirmation, refresh, restore, and hosted-renderer ownership.

**Do Not Change:**

- Do not mark `git-changes.08`, `git-changes.09`, `git-changes.10`, or `hardening.02` complete.
- Do not claim manual visual, picker, confirmation, keyboard, focus, scrolling, or interaction acceptance.
- Do not add unrelated cleanup to satisfy lint or test membership.

**Replan If:**

- Any catalog criterion lacks direct automated, repository-state, Activity, or trace evidence.
- Tests require unbounded waits, shared developer repositories, retained temporary artifacts, or network access.
- `file_length` compliance would require unrelated test edits or lint policy changes.

## Final Verification Checklist

- [ ] The History tab shows the existing bounded commit slice and current bounded stash slice without presentation sorting.
- [ ] Every commit and stash row carries native full object identity while views dispatch only opaque current targets.
- [ ] Root, ordinary, and merge commits render deterministic first-parent read-only diffs.
- [ ] Stash diffs remain exact across renumbering and include recorded untracked content.
- [ ] Working-tree, commit, and stash panes never alias outside their exact captured source identity.
- [ ] Read-only panes retain file rail, navigation, selection, copy, find, progress, fallback, focus, recovery, and teardown without mutation controls.
- [ ] The picker offers exactly tracked, keep-index, include-untracked, staged, and validated-unstaged targets plus optional message and Cancel.
- [ ] Ignored files remain outside every `.07` stash-create target.
- [ ] Clean Apply/Pop skips confirmation; every current dirty Apply/Pop confirms; every Drop confirms destructively.
- [ ] Confirmation authority is one-use and bound to repository, action, stash object, and preflight generation.
- [ ] Changed final-preflight state starts no Git command, returns no second prompt, publishes the action-specific inline notification, and requires a new user invocation.
- [ ] Every stash mutation final-preflights inside the per-repository queue and stale selector/object identity blocks before invocation.
- [ ] Every command-started success or possible partial failure immediately refreshes status/Stash and accepted visible working-tree diffs.
- [ ] Apply retention, Pop conflict/removal, and Drop removal are reported only from authoritative refreshed truth.
- [ ] Last-known-good lists and documents remain visible through scoped reads, mutations, object unavailability, and renderer failures.
- [ ] Sidebar and pane publication rejects stale workspace/tab/pane/provider/repository/source/request/generation results.
- [ ] Persistence stores reconstructible exact source intent and no patches, lists, operations, confirmations, or watcher state.
- [ ] Remote contexts start no local Git command, watcher, mutation, or captured source.
- [ ] Activity and traces are bounded and exclude paths, messages, subjects, authors, filenames/content, patches/output, environment, and confirmation text.
- [ ] Existing Changes-tab, commit box, Pull Requests entry, working-tree pane, renderer, and `.06` refresh behavior remain passing.
- [ ] No pagination, search, graph, copy, branch, GitHub/PR, remote Git, renderer redesign, network, polling, speculative cache, or hardening work entered scope.
- [ ] Focused and full automated commands execute and pass; manual UI acceptance remains user-owned.

## Completion Evidence Map

| Catalog criterion | Completion evidence |
| --- | --- |
| Recent commits can open captured diff views. | Full-object contract/parser tests, root/ordinary/merge real-repo acquisition, exact pane reuse tests, component activation, restore, and hosted renderer evidence. |
| Stash list shows newest first. | Delimiter-safe parser tests preserve Git order, real-repo multi-stash reads, and AppShell model/view tests prove no presentation sorting. |
| Apply/pop confirms when working tree is dirty. | Pure dirty-state table, dynamic action tests, final queued preflight refusal with inline notification and fresh user invocation, and real-repo clean/dirty/conflict evidence. |
| Drop always confirms. | Descriptor/runtime confirmation tests, exact-target one-use authorization, stale/replay rejection, and real-repo Drop evidence. |
| Status refreshes after stash operations. | Mutation outcome tests, `.06` routing/coordinator tests, visible working-tree pane fan-out, and partial-failure runtime evidence. |

Completion does not include branch workflows, GitHub/PR workflows, remote Git, file history, stash branch/copy/search, pagination, renderer redesign, polling/network work, speculative caching, or large-repository hardening.
