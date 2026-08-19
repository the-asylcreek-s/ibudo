# Ibudo Git Changes 10 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Add explicit, bounded Fetch, Pull, Push, and Publish workflows to the followed local repository's Git panel with exact ref authority, per-repository serialization, post-start truth refresh, ambiguous-push reconciliation, and user-owned visual and real-host acceptance.

**Architecture:** Add a transient remote-sync domain beside the existing local Git and GitHub domains. Typed policy projects cached availability, a queued service reacquires exact local and remote authority before constructing non-interactive Git commands, and an app-owned coordinator routes outcomes, local refresh, targeted GitHub refresh, Activity, traces, and matching-panel publication. Views dispatch registered actions and render typed state; they never resolve remotes, build refspecs, or execute Git.

**Tech Stack:** Swift 6, SwiftPM, SwiftUI, AppKit, XCTest, Swift Testing, Git CLI, existing `GitProcessCommandRunner`, `GitOperationQueue`, `GitRepositoryStore`, `GitRefreshCoordinator`, `GitHubWorkflowCoordinator`, `ActionDispatcher`, `RuntimeTraceRecorder`, and `ActivityEventStore`

**Source Spec:** `docs/specs/2026-08-08-ibudo-git-changes-10-design.md`

**Approved Spec SHA-256:** `4f6a9ebffa41435e5c5244e5a567f98440167f191d5106a5b4c93dcaa3cd150a`

---

## Repo Reconciliation

- Verified: `git-changes.03`, `.06`, `.08`, and `.09` are complete and provide the followed-repository panel, generation-bound context, repository store, exact branch refs, per-repository operation queue, refresh coordinator, action routing, Activity/trace seams, and targeted GitHub refresh ownership required by `.10`.
- Material catalog gap: the catalog references `git-changes.10` as downstream work but has no `.10` task entry, and the completion tracker has no `.10` row. Its only incomplete claimed prerequisite is the stale `composer.05` reverse edge, while the recovered approved `.10` boundary depends on completed `.03`, `.06`, `.08`, and `.09`. The implementation must first remove only `git-changes.10` from `composer.05`'s `Unblocks` metadata, add the recovered `Git Network Sync Workflows` boundary and a `Not started` row, then mark only `.10` complete after accepted evidence exists; do not change `composer.05` status or normalize any other edge.
- Reconciled older architecture text: ADR 08's general table mentions command-palette force push and a dedicated Pull With Rebase action. The approved `.10` specification explicitly excludes both; implementation follows the specification and does not edit ADR 08 in this task.
- Verified dirty baseline: `justfile` has a user-owned `run-debug-app` addition and the approved source specification is untracked. Preserve both; do not restore, rewrite, stage, or commit them as incidental implementation work.
- Verified: `GitRepositoryRefreshService` already reads configured remote names before parsing branches, but `GitRepositorySnapshot` does not retain them. `.10` must retain names in the Branch slice without storing remote URLs or credentials.
- Verified: `GitBranchEntry` stores exact local and remote-tracking refs and object IDs, but its current upstream fields do not expose Git's exact upstream remote name and remote-side ref. Live sync authority must use Git's upstream atoms instead of deriving executable refs from display strings.
- Verified: `GitProcessInvocation` and `GitFoundationProcessExecutor` already support inherited, closed, and data stdin plus bounded output, timeout, cancellation, and graceful-then-forced termination. `GitCommandRequest` currently always produces inherited stdin; extend only that request/runner seam so remote commands and reconciliation reads can require closed stdin while existing local commands remain unchanged.
- Verified: the Git runner preserves inherited credential-helper and askpass environment, forces `GIT_TERMINAL_PROMPT=0`, strips ambient repository-scope variables, avoids a shell, and bounds stdout/stderr. `.10` needs a 120-second injected network timeout and stricter diagnostic redaction, not another process framework or credential store.
- Verified: `GitOperationQueue` serializes different operations for the same canonical repository and permits cross-repository concurrency. It rejects duplicate operation IDs but does not suppress semantically duplicate remote requests or retain unresolved Push/Publish exclusion; the transient remote-sync coordinator must own those rules.
- Verified: the generic mutation refresh mapping treats `.branch` as Branch plus Working Tree. `.10` requires action-specific post-start effects: Fetch/Push/Publish refresh Branch only, while Pull refreshes Branch, Working Tree, History, and active working-tree diffs. Do not route Fetch through a broader generic effect that changes this contract.
- Verified: `GitHubWorkflowCoordinator.refreshCurrentAfterLocalMutation(workspaceTabID:)` reacquires current-branch PR state after a local mutation, but `.10` also needs explicit-operation-driven list refresh after applied Push/Publish and a HEAD-changing Pull. Add a narrow injected callback; do not let the Git service own GitHub state or introduce panel-open polling.
- Verified: the Git-panel header currently contains repository title, local Refresh, Branch, cached ahead/behind, and working-tree counts. It has no Sync row or remote picker. Add cohesive remote-sync projection/view files rather than enlarging the already long general panel and focused-runtime files.
- Verified: pure production and test sources are recursive under their SwiftPM targets. New component/integration test files need explicit `project.yml` membership and regeneration; production sources do not need individual XcodeGen entries.
- Verified: maintained automated tests can use injected command results and disposable local bare repositories. No automated test needs internet access, a real Git host, credentials, credential-helper UI, protected branches, or remote hooks.
- Verified against current Git documentation: named Fetch avoids Git's implicit default-remote selection; Pull accepts an explicit repository and refspec while preserving configured integration policy unless override flags are passed; Push porcelain exposes full symbolic ref status; upstream atoms expose exact remote name and remote-side ref; and `ls-remote --exit-code` distinguishes an absent exact ref from a transport failure.
- Reconciled acceptance: automated checks own authority, argv, parsing, serialization, refresh, state routing, privacy, and deterministic local-repository behavior. Sync-row density/wording and real transport, credential, protection, hook, conflict-recovery, cancellation, and multi-window feel remain user-owned.

## Local Command Policy

- Do not commit, branch, stage, push, or open a PR unless the user explicitly requests it.
- Preserve the user-owned `justfile` edit and untracked approved specification. Limit implementation and verification diffs to `.10` ownership.
- Run every Swift, SwiftPM, SwiftLint, XcodeGen, Xcode, and wrapping `just` command outside the sandbox.
- Add failing focused tests before each implementation slice. A focused Xcode selector that executes zero tests is failed evidence.
- Use `swift test --filter <SuiteName>` for pure contracts, policies, parsers, services, queueing, and disposable local-repository behavior. Run `just swiftpm-test` at closeout.
- Use `just focused-test <scheme> <selector>` for component or hosted evidence so the shared DerivedData path, serial workers, and `-enableCodeCoverage NO` remain intact.
- Use injected command results for authentication, transport, cancellation, timeout, truncation, and ambiguous response cases. Use local bare remotes only for deterministic Git behavior; no maintained test may contact a real remote host.
- Create disposable repositories with isolated temporary directories and remove them after each test. Do not leave `/private/tmp/ibudo-*` artifacts.
- Add new Xcode test files to `project.yml`, keep the unit/component/integration split intact, and run `just generate`. Do not hand-edit `Ibudo.xcodeproj/project.pbxproj`.
- Format only changed Swift files with `swift-format format --in-place <files>` unless the user separately requests repository-wide formatting.
- After changing Swift, run `swiftlint lint --no-cache --only-rule file_length` across the repository. It must exit successfully with no error-level finding; split only along cohesive ownership or test-suite boundaries.
- Build `IbudoDebug.app` with `just build-debug-app` after production composition and generated-project wiring are complete.
- Manual UI and real-host acceptance remain user-owned and must not be reported as automated proof.

## File / Ownership Map

Preferred new file and suite names may adapt to existing naming if ownership, dependency direction, target membership, and evidence remain equivalent.

- Modify first: `docs/specs/2026-06-02-ibudo-task-catalog.md`
  Remove only the stale `composer.05` → `git-changes.10` `Unblocks` edge, then add `git-changes.10: Git Network Sync Workflows` after `.09`, with the recovered purpose, completed prerequisites, and exit criteria from the approved Done Boundary. Preserve `composer.05` as `Not started` and leave every other catalog edge unchanged.
- Modify first and at closeout: `docs/specs/2026-06-02-ibudo-task-completion.md`
  Add `.10` as `Not started`; change only that row to `Complete` after the completion document and required evidence exist.
- Create: `IbudoCore/Git/GitRemoteSyncContracts.swift`
  Owns action, exact authority, upstream identity, pre-command remote observation, command-start disposition, typed outcome, failure/recovery class, transient operation state, and bounded presentation contracts.
- Create: `IbudoCore/Git/GitRemoteSyncPolicy.swift`
  Owns Fetch/Pull/Push/Publish availability, exact remote-selection matrix, Pull-only option-like upstream refusal, unresolved blocking, action-specific local/GitHub refresh effects, and detached/no-upstream/missing-upstream behavior.
- Modify narrowly: `IbudoCore/Git/GitContracts.swift`
  Retain the current `GitBranchSnapshot` identity and ahead/behind truth plus configured remote names in `GitRepositorySnapshot` as Branch-slice local state.
- Test: new focused remote-sync contract/policy suites under `SwiftPMTests/IbudoCoreSwiftPMTests/`.
- Modify narrowly: `IbudoServices/Git/GitCommandRunner.swift`
  Let `GitCommandRequest` select inherited or closed stdin while preserving every existing local invocation default and environment behavior.
- Modify: `IbudoServices/Git/GitRepositoryRefreshService.swift`, `GitRepositoryStore.swift`, and focused parser/store tests
  Acquire and merge current attached/detached branch identity, ahead/behind, branch entries, and configured remote names through Branch refresh, last-known-good projection, slice merges, failures, and stale-result rejection without reading or changing Working Tree file/status truth.
- Create: `IbudoServices/Git/GitRemoteSyncAuthorityService.swift`
  Acquires canonical repository identity, attached/detached state, exact local ref/HEAD, configured remotes, upstream remote name, upstream remote-side ref, remote-tracking ref/object, and Pull operation markers.
- Create: `IbudoServices/Git/GitRemoteSyncParsers.swift`
  Parses bounded upstream observations, exact `ls-remote` present/absent/unreadable results, Push porcelain for the requested ref only, and classified Pull/reconciliation evidence without treating ordinary Push destination absence as permission to create it.
- Create: `IbudoServices/Git/GitRemoteSyncService.swift`
  Owns inside-queue final preflight, exact argv, 120-second closed-stdin execution, ordinary Push destination-existence refusal, post-start outcome classification, exact remote readback, no-retry behavior, and structured refresh requirements.
- Create: `IbudoServices/Git/GitRemoteSyncDiagnostics.swift`
  Records the required bounded lifecycle spans without repository paths, remotes, refs, object IDs, URLs, raw output, or credential/askpass values.
- Test: focused authority/parser/service/diagnostic/queue suites and disposable local bare-repository evidence under `SwiftPMTests/IbudoServicesSwiftPMTests/`.
- Create: `IbudoCommands/Git/GitRemoteSyncActionHandlers.swift`
  Owns payload validation, exact selected-remote decoding, availability, and async dispatch for the four stable actions.
- Create: `IbudoCommands/BuiltInGitRemoteSyncActionDescriptors.swift`
  Registers `git.fetch`, `git.pull`, `git.push`, and `git.publish` as external-state, Activity-recorded, Git-panel actions.
- Modify narrowly: `IbudoCommands/BuiltInActions.swift` and `BuiltInActionRegistry.swift`
  Compose the remote-sync action family without enlarging local mutation handlers or exposing it through Local Control.
- Test: focused remote-sync action, descriptor, catalog, async-dispatch, and Local Control suites under `SwiftPMTests/IbudoCommandsSwiftPMTests/`.
- Create: `Ibudo/Git/GitRemoteSyncWorkflowCoordinator.swift`
  Owns captured panel authority, duplicate suppression, repository-owned operation lifecycle, refresh fan-out, unresolved current-runtime exclusion, target-safe publication, Activity lifecycle, and cancellation/termination.
- Create: `Ibudo/Git/GitRemoteSyncActivityRecorder.swift`
  Owns one bounded `.git` Activity lifecycle per user-dispatched remote action and outcome reclassification.
- Modify narrowly: `IbudoStorage/Activity/ActivityEventStore.swift`
  Generalizes in-place Activity reclassification only enough to support an expected `.git` category while preserving existing `.github` behavior and category-safe updates.
- Test: `SwiftPMTests/IbudoStorageSwiftPMTests/ActivityEventStoreSwiftPMTests.swift`
  Proves `.git` lifecycle reclassification updates one row in place and preserves missing-event and wrong-category protection.
- Modify narrowly: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift` and `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`
  Own the established stored observation, lifecycle, construction, reset, and UI-revision hooks needed to project repository-owned remote-sync state; cohesive workflow logic may remain in focused extensions.
- Create: `Ibudo/Git/GitFocusedRepoRuntimeModel+RemoteSync.swift` and `GitFocusedRepoRuntimeStore+RemoteSync.swift`
  Project repository-owned transient sync state into the current panel generation whenever the canonical repository matches, and expose action availability without moving captured execution authority out of the coordinator.
- Modify narrowly: `Ibudo/NativeWorkspaceTabWindowFactory.swift`
  Projects canonical-repository-matched focused-runtime remote-sync state through `nativeWorkspaceTabGitPanelTransientState`, binding each publication to the panel's current generation through the established observation/revision path.
- Create: `Ibudo/GitHub/GitHubWorkflowCoordinator+GitRemoteRefresh.swift`
  Exposes a narrow explicit-operation callback for current-branch and list refresh after the accepted `.10` consequences.
- Modify narrowly: `Ibudo/Git/GitHistoryStashTracePrivacy.swift`, `Ibudo/Runtime/IbudoRuntime.swift`, `Ibudo/RuntimeComposition/GitRuntimeComposition.swift`, and `CommandRoutingLaunchBootstrap+Registry.swift`
  Compose the workflow and keep all four action dispatch spans path-private.
- Create: `IbudoAppShell/Git/GitPanelRemoteSyncModels.swift`
  Projects exact button availability, pending label, remote choices, cached counts, and concise outcome/recovery copy.
- Create: `IbudoAppShell/Git/GitPanelRemoteSyncRow.swift`
  Renders explicit Fetch, Pull, and Push-or-Publish controls plus inline state with accessibility/help labels.
- Create: `IbudoAppShell/Git/GitPanelRemotePicker.swift`
  Owns the transient exact-remote picker for Fetch/Publish without network activity.
- Modify narrowly: `IbudoAppShell/Git/GitPanelModels.swift`, `GitPanelTransientState.swift`, and `GitPanelView.swift`
  Insert the Sync row below Branch/count state and route typed requests through the existing dispatch seam.
- Test: extend Git-panel, focused-context runtime, refresh, GitHub refresh, Activity/trace, process-environment, and remote/SSH privacy component suites; create focused `.10` files where ownership is clearer.
- Modify: `project.yml`; generate `Ibudo.xcodeproj/project.pbxproj` only through `just generate` if Xcode test membership changes.
- Create after full implementation verification: `docs/specs/2026-08-10-ibudo-git-changes-10-completion.md`.

## Explicit Non-Goals

- Do not add a combined Sync action or any inferred Fetch-then-Pull/Push workflow.
- Do not fetch on panel open, branch-picker open, focus, timer, idle, watcher event, or ordinary local Refresh.
- Do not add Fetch All, prune, prune-tags, explicit tag controls, background polling, or a forced fetch refspec. Preserve Git's configured remote fetch behavior.
- Do not add force push, force-with-lease, force-if-includes, a separate Pull With Rebase action, or policy overrides such as `--rebase`, `--no-rebase`, `--ff-only`, `--no-ff`, or `--autostash`.
- Do not add arbitrary Push To, arbitrary destination branch naming, remote branch deletion, upstream editing, remote add/remove/rename/URL mutation, or remote management UI.
- Do not add automatic stash, reset, discard, checkout, conflict resolution, continuation, or abort.
- Do not add remote SSH Git, SFTP, helper-side Git, remote diff state, worktrees, submodule UI, Git LFS UI, partial-clone controls, or speculative large-repository tuning.
- Do not redesign GitHub PR workflows, create a forge abstraction, add GitHub polling, or change `.09` mutation semantics.
- Do not store credentials, remote URLs, usernames, askpass values, successful sync state, repository snapshots, or unresolved blocks durably.
- Do not add a terminal console, raw output view, progress percentage, sync history, permanent remote-management section, new pane, or new Git-panel tab.
- Do not modify the approved specification, ADRs, catalog/tracker content other than the recovered `.10` entry/row and removal of the stale `composer.05` → `.10` reverse edge, remote helpers, renderer assets, or unrelated tests.

## Task 1: Restore Task Routing And Add Pure Remote-Sync Contracts

**Goal:** The catalog/tracker formally route `.10`, and pure modules can represent every accepted action, authority, selection, availability, refresh, outcome, and unresolved-block state without executing Git or importing UI/runtime dependencies.

**Files / Ownership:**

- Modify: `docs/specs/2026-06-02-ibudo-task-catalog.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`
- Create: `IbudoCore/Git/GitRemoteSyncContracts.swift`
- Create: `IbudoCore/Git/GitRemoteSyncPolicy.swift`
- Test: new focused Core SwiftPM suites

**Contract Delta:**

- Remove only `git-changes.10` from `composer.05`'s `Unblocks` metadata because `.05` remains `Not started` and is not a prerequisite of the recovered approved boundary. If that leaves the single-item `Unblocks: git-changes.10` line empty, remove that line; do not change `composer.05` status or any other relationship.
- Add catalog metadata for `git-changes.10: Git Network Sync Workflows`, Track `Git and Changes`, Size `XL`, technical risk `high`, UX risk `high`, depending only on completed `.03`, `.06`, `.08`, and `.09`; use the approved recovered boundary and Done Boundary as its purpose and exit criteria.
- Add `.10` to Layer 6 as `Not started` with the approved design as evidence. Do not change any existing tracker row.
- Add stable actions equivalent to `fetch(remoteName)`, `pull`, `push`, and `publish(remoteName)`; remote-bearing cases require an exact non-empty configured name, including names beginning `-` where the action supports end-of-options separation.
- Add authority bound to canonical `GitRepositoryID`, captured context generation, exact local full ref and object, configured remotes, optional exact upstream remote name/remote-side full ref/local remote-tracking full ref/object, and optional exact pre-command remote object/absence.
- Add typed command-start disposition and outcomes covering succeeded, not applied/rejected, authentication required, needs user action, cancelled, timed out, stale, and unresolved without carrying raw stdout/stderr.
- Add a transient repository sync projection containing selected picker action, pending operation/action, last inline outcome, and the exact remote whose accepted Fetch may clear an unresolved Push/Publish block.
- Availability must distinguish no repository, remote/SSH context, detached HEAD, no remotes, one or many remotes, a Pull upstream remote name beginning `-`, no upstream, missing/gone upstream tracking ref, busy, stale authority, and unresolved state.
- Preserve configured/upstream/selected remote names beginning `-` as exact authority. Fetch, Push, Publish, and exact remote readback remain available and use argv end-of-options separation without guessing or substitution. Pull alone is unavailable in cached policy and refused again at dispatch and queued final preflight when its exact upstream remote begins `-`, with one stable rename/reconfigure diagnostic before any network command.
- Target rules are exact: upstream selects Fetch when present; otherwise one remote selects itself and many require a picker; Pull/Push require an attached exact upstream; Publish replaces Push only for an attached no-upstream branch and requires one exact remote.
- Add action-specific post-start effects: Fetch/Push/Publish refresh Branch; Pull refreshes Branch, Working Tree, History, and active working-tree diffs. GitHub effects are success-only and match the specification table.
- Preserve cached ahead/behind values as presentation only. They never authorize Push/Pull or prove server state.

**Required Evidence:**

- Add failing tests first for every availability row, detached Fetch, missing-upstream Pull/Push refusal, one/many/no-remote selection, exact `--all` and `-evil` Fetch/Push/Publish targets, Pull-only option-like-upstream refusal, option-like picker authority, no `origin` preference, busy suppression, stale authority, unresolved block, exact Fetch unblock, and action-specific refresh matrices.
- Inspect the catalog diff and prove its only changes are removal of the stale `composer.05` → `.10` reverse edge and addition of the recovered `.10` entry. Inspect the tracker diff and prove its only change is the new `.10` row.
- Run before implementation and confirm the new tests fail because the contracts/policy do not exist.
- Then run:

```sh
swift test --filter GitRemoteSyncContractSwiftPMTests
swift test --filter GitRemoteSyncPolicySwiftPMTests
```

- Expected final evidence: both suites pass; no Core type imports AppKit, SwiftUI, process, GitHub, storage, or diagnostics modules.

**Implementation Guidance:**

- Keep exact refs and object IDs as typed execution identity; keep display labels and recovery copy out of Core.
- Reuse `GitRepositoryID`, `GitObjectID`, `GitOperationID`, and existing refresh contracts where their semantics match.
- Keep the unresolved block runtime-only and keyed by canonical repository plus exact remote consequence.

**Allowed Freedom:**

- Split contracts and policy into additional cohesive files if needed for `file_length`.
- Adapt type names to existing conventions while preserving the complete state and invariants.

**Do Not Change:**

- Do not modify the approved specification, ADR 08, existing task identities, `composer.05` status, any catalog relationship other than the stale `composer.05` → `.10` reverse edge, or any existing tracker row.
- Do not add process execution, command construction, UI copy, GitHub state, persistence, or credentials.

**Replan If:**

- Adding the recovered catalog entry or removing the exact stale `composer.05` reverse edge exposes a dependency conflict not already settled by the completed `.03`, `.06`, `.08`, and `.09` evidence.
- The outcome model cannot distinguish command-not-started safety from command-started ambiguity without changing a shared Git contract.

## Task 2: Retain Remote Names And Acquire Exact Live Authority

**Goal:** Branch refresh acquires and merges the current branch identity, ahead/behind truth, branch entries, and configured remote names, while an injected local authority service reacquires every exact fact needed for inside-queue Fetch/Pull/Push/Publish preflight without deriving executable identity from display names.

**Files / Ownership:**

- Modify: `IbudoCore/Git/GitContracts.swift`
- Modify: `IbudoServices/Git/GitRepositoryRefreshService.swift`
- Modify: `IbudoServices/Git/GitRepositoryStore.swift`
- Create: `IbudoServices/Git/GitRemoteSyncAuthorityService.swift`
- Create: `IbudoServices/Git/GitRemoteSyncParsers.swift`
- Test: focused snapshot/store/refresh, authority, and parser SwiftPM suites

**Contract Delta:**

- Extend the Branch slice to acquire and merge the current `GitBranchSnapshot` truth needed by the panel: attached/detached current identity and ahead/behind, together with branch entries and sorted, deduplicated configured remote names.
- Retain that Branch-slice truth through accepted Branch refresh, last-known-good fallback, partial slice merge, pending operations, failure, and stale-result discard. A Branch-only refresh must neither read nor change Working Tree file/status truth; a Working Tree-only refresh must not regress current branch identity, ahead/behind, branch entries, or configured remote names.
- Keep remote URLs and credential data out of the snapshot and diagnostics.
- Acquire canonical repository identity and exact attached/detached HEAD through machine-readable Git reads.
- For an attached current branch, acquire exact local `refs/heads/...`, HEAD object, `%(upstream)`, `%(upstream:remotename)`, and `%(upstream:remoteref)`; never rewrite `refs/remotes/<name>/...` or parse a display string to guess the remote-side ref.
- Acquire the local remote-tracking object only when the exact upstream tracking ref exists. A configured upstream with a missing tracking ref keeps Fetch available but blocks Pull/Push.
- Observe configured remote names again during live acquisition; selection must still be configured during final preflight.
- Preserve option-like configured/upstream/selected remote names exactly during parsing and live authority acquisition. Fetch, Push, Publish, and exact `ls-remote` readback pass them after argv `--`; Pull policy, dispatch, and queued final preflight alone refuse an exact upstream beginning `-` before any network subprocess starts, without sanitizing, prefixing, replacing, or guessing the name.
- Observe Pull continuation state after a started command using exact Git operation markers plus refreshed status, covering merge, rebase, and conflict states without treating them as ordinary clean failures.
- Parse exact `git ls-remote -- <remote> <remote-side-full-ref>` results as present(object), absent, or unreadable. Absence is authoritative only when the command successfully contacted the remote and returned no exact match; preserve the invoking action so the service can refuse ordinary Push absence while allowing Publish absence.
- Parse Push porcelain per full `<source>:<destination>` record and ignore other refs when classifying the requested consequence.
- Bound record counts, bytes, ref/name lengths, and malformed/duplicate exact-ref output conservatively.

**Required Evidence:**

- Add failing snapshot/store tests for initial Branch truth, accepted Branch refresh updating attached/detached identity and ahead/behind, partial Working Tree refresh preservation, Branch-only refresh preserving Working Tree files/status, Branch failure last-known-good retention, Branch stale discard, multi-remote names containing slashes or overlapping prefixes, and URL/credential absence.
- Add authority/parser fixtures for attached/detached HEAD, no upstream, exact custom fetch mapping, upstream remote names containing slashes, exact `--all` and `-evil` configured/upstream/selected names retained as authority, Pull-only option-like refusal input, missing tracking ref, changed branch/HEAD/upstream/remote, merge/rebase/conflict markers, exact remote present/absent/unreadable, action-preserving Push-versus-Publish absence input, malformed/truncated output, and extra Push porcelain refs.
- Run:

```sh
swift test --filter GitRepositoryRefreshServiceSwiftPMTests
swift test --filter GitRepositoryStoreSwiftPMTests
swift test --filter GitRemoteSyncAuthoritySwiftPMTests
swift test --filter GitRemoteSyncParserSwiftPMTests
```

- Expected final evidence: all suites pass; a custom upstream remote-side ref remains exact and is never reconstructed from its remote-tracking display name; Branch-only accepted refresh changes current identity/ahead/behind while Working Tree file/status truth remains byte-for-byte unchanged.

**Implementation Guidance:**

- Prefer one bounded `for-each-ref` observation for the current local ref and upstream atoms, with separate exact reads only where Git cannot provide the required fact safely.
- Treat cached snapshot values as UI input only; final authority acquisition always reads live local Git state.
- Keep operation-marker filesystem inspection inside the authority/service boundary and validate paths through Git rather than assuming `.git` layout.

**Allowed Freedom:**

- Extend `GitBranchParser` or keep `.10` authority parsing isolated in `GitRemoteSyncParsers` if the wire formats remain distinct and existing branch parsing stays unchanged.
- Add focused test support for deterministic command sequences.

**Do Not Change:**

- Do not cache remote URLs, fetch refspecs, credentials, or live server state in `GitRepositorySnapshot`.
- Do not run network commands during Branch refresh or authority presentation projection.

**Replan If:**

- Git's upstream atoms cannot preserve an accepted custom upstream mapping in the supported system Git version.
- Retaining configured remotes in the Branch slice requires a repository-store migration or durable storage.

## Task 3: Execute Exact Remote Commands And Reconcile Ambiguous Outcomes

**Goal:** A queued service performs each explicit network action with closed stdin, exact argv, live final preflight, no force or retry, and authoritative post-start classification including exact Push/Publish readback.

**Files / Ownership:**

- Modify narrowly: `IbudoServices/Git/GitCommandRunner.swift`
- Create: `IbudoServices/Git/GitRemoteSyncService.swift`
- Extend: `IbudoServices/Git/GitRemoteSyncParsers.swift`
- Test: runner, service, queue, reconciliation, and local bare-repository SwiftPM suites

**Contract Delta:**

- Add a `GitCommandRequest` stdin policy whose default remains inherited. Remote commands, authority reconciliation reads, and exact remote readback use closed stdin.
- Keep `GIT_TERMINAL_PROMPT=0`, inherited credential-helper/askpass integration, bounded stdout/stderr, sanitized summaries, no shell, and graceful-then-forced cancellation. Inject a 120-second production network timeout; local reads keep current shorter limits.
- Enqueue all four actions as `.remote` through the existing canonical repository queue. Reacquire and compare repository, captured context generation, attached branch, exact local ref, HEAD object for Push/Publish, upstream binding for Pull/Push, and selected configured remote for Fetch/Publish inside the queued closure.
- At the queued final live preflight, revalidate that every configured/upstream/selected remote operand is nonempty and still exactly configured. Fetch, Push, Publish, and exact readback accept names beginning `-` and preserve them behind argv `--`; Pull alone refuses an exact upstream beginning `-` with the stable rename/reconfigure diagnostic before any network subprocess. Never guess or substitute a different remote.
- A fact changed during the initial inside-queue authority preflight returns stale without starting a network command. Queue cancellation before command start returns cancelled with no refresh requirement.
- Fetch argv is exactly `fetch -- <remote>` with no Fetch All, prune, prune-tags, explicit tag flag, forced refspec, or second operation.
- Ordinary Pull argv is exactly `pull --no-edit <upstream-remote> <upstream-remote-side-full-ref>` with no merge/rebase/fast-forward/autostash policy override. Dirty-tree acceptance remains Git-owned; the Pull-only option-like refusal occurs before construction.
- Push argv is exactly `push --porcelain -- <upstream-remote> <local-full-ref>:<upstream-remote-side-full-ref>` with no force option.
- Publish argv is exactly `push --porcelain --set-upstream -- <selected-remote> <local-full-ref>:<same-name-refs/heads destination>`; after apparent success, reacquire local upstream and require the selected exact binding before success.
- Immediately before Push/Publish, capture the exact destination remote ref object or authoritative absence with exactly `ls-remote -- <remote> <remote-side-full-ref>`; this is reconciliation evidence, not permission to force or bypass rejection.
- For ordinary Push, authoritative absence of that exact upstream remote-side ref stops before the consequence `push` subprocess. Classify the already-started action as not applied/rejected, require Branch refresh, and provide bounded guidance that the intended remote branch/upstream must be inspected and explicitly restored outside this action before a new user-initiated operation. Do not recreate the branch, force, retry, switch to Publish/Republish, or run any other consequence command automatically.
- For Publish, authoritative absence remains admissible because creating that exact same-name destination is the explicit requested consequence. Continue to the existing post-observation authority recheck and Publish subprocess; do not generalize this exception to ordinary Push.
- After that remote observation and immediately before launching Push/Publish, recheck inside the same queue ownership interval that canonical repository and captured context generation, attached exact local ref, captured HEAD object, Push upstream binding, and Publish selected configured remote still match. If any fact changed while `ls-remote` was in flight or after it completed, do not launch Push/Publish; return stale as a post-start outcome and retain the required post-start refresh because the remote observation already started.
- Treat the action as started when any network subprocess begins, including the pre-command exact remote observation. From that point, cancellation or failure still carries the action's post-start refresh requirement even if the consequence Push/Publish command never starts.
- After a started Fetch/Pull, classify from process state plus accepted refreshed local/operation evidence. A merge/rebase/conflict continuation is `needsUserAction`, not retryable failure.
- After a started Push/Publish timeout, cancellation, lost response, or ambiguous remote failure, re-read only the exact destination ref: captured local object means succeeded; unchanged proven pre-command object or still-absent new Publish means not applied; unreadable or different truth means unresolved.
- A normal non-fast-forward, protected-branch, or hook rejection is not applied with actionable recovery and never suggests force. Authentication-required classification may guide recovery but never substitutes for exact success/readback authority.
- Never auto-retry Fetch, Pull, Push, Publish, or reconciliation. Preserve any accepted partial Git truth.

**Required Evidence:**

- Extend runner tests first to prove existing local requests still inherit stdin byte-for-byte while remote requests close stdin and preserve supported askpass/helper environment.
- Add argv tests for all four actions, exact custom upstream mapping, same-name Publish, no guessed `origin`, no shell, no force, no Fetch All/prune/tag flags, and no Pull policy overrides. For configured/upstream/selected `--all` and `-evil`, prove exact selected-only Fetch, Push, Publish, and `ls-remote` argv place `--` before the remote operand and never guess or broaden. Prove Pull cached policy, dispatch, and queued final preflight refuse an option-like exact upstream with the stable guidance and zero network commands, while ordinary Pull argv is unchanged.
- Add queue tests for same-repository serialization, duplicate suppression at workflow admission, inside-queue stale branch/HEAD/upstream/remote rejection before command start, captured A generation 1 rejection after A → B → A generation 3, cancellation before start, and cross-repository concurrency. Add injected Push and Publish sequencing tests that mutate the relevant local authority while `ls-remote` is in flight or at completion, then prove the consequence Push/Publish command never starts, the result is post-start stale, and post-start refresh remains required.
- Add injected reconciliation tests for applied, already-up-to-date, non-fast-forward, protected/hook rejection, auth required, timeout, cancellation, lost response, remote unchanged, remote changed unexpectedly, unreadable remote, Publish local-upstream mismatch, malformed porcelain, and action-specific authoritative absence. The Push-absence test starts `ls-remote`, returns authoritative absence despite stale local upstream/tracking authority, proves zero consequence Push subprocesses and no fallback Publish/Republish, classifies post-start not-applied/rejected with bounded recovery, and requires Branch refresh; the Publish-absence test proves creation remains allowed.
- Add disposable local bare-repository tests for selected-only Fetch; configured `--all` and `-evil` remotes used exactly by Fetch, Push, Publish, and remote readback without broadening or substitution; option-like-upstream Pull zero-start refusal; ahead/behind refresh input; exact ordinary fast-forward Pull; configured merge/rebase/ff policy ownership; dirty-tree refusal/success without stash; conflicted Pull state preservation; exact Push; non-fast-forward rejection; same-name Publish/upstream; custom upstream mapping; and externally deleted ordinary Push destination. For deletion evidence, establish an upstream and local remote-tracking ref, delete only the branch in the disposable bare remote through the fixture's external actor, run ordinary non-pruning Fetch and prove the stale upstream/tracking ref is preserved, then prove exact `ls-remote` reports absence, zero consequence Push subprocesses run, the remote branch is not recreated, the result is post-start not-applied/rejected, and Branch refresh remains required.
- Run:

```sh
swift test --filter GitCommandRunnerSwiftPMTests
swift test --filter GitOperationQueueSwiftPMTests
swift test --filter GitRemoteSyncServiceSwiftPMTests
swift test --filter GitRemoteSyncReconciliationSwiftPMTests
swift test --filter GitRemoteSyncLocalRepositorySwiftPMTests
```

- Expected final evidence: all suites pass without internet or real credentials; every temporary repository is removed.

**Implementation Guidance:**

- Return a structured result carrying whether a command started, typed outcome, diagnostic code, and required refresh/GitHub effects so callers cannot skip post-start refresh on thrown command failures.
- Keep action-specific absence admissibility in the service contract: parsed absence is evidence, ordinary Push maps it to post-start not-applied/rejected before consequence launch, and Publish may proceed because creation is its declared consequence.
- Separate command exit diagnostics from authoritative consequence classification. Push porcelain and exact readback decide the pushed ref outcome.
- Preserve existing local Git runner behavior with regression assertions rather than creating a second process executor.

**Allowed Freedom:**

- Split service execution, Pull classification, and Push reconciliation into cohesive files if needed for clarity or `file_length`.
- Use local `file://` or filesystem-path bare remotes in tests according to existing fixture conventions.

**Do Not Change:**

- Do not add automatic retries, rollback, stash/reset, conflict commands, force flags, remote mutation, credential capture, or live-network tests.
- Do not make Fetch prune stale remote-tracking refs, automatically recreate an absent ordinary Push destination, or route that recovery through Publish/Republish.
- Do not report a Push/Publish as successful from exit code or a different ref's porcelain record.

**Replan If:**

- The current operation queue cannot keep final preflight and command execution under one repository ownership interval.
- Exact remote readback cannot distinguish authoritative absence from transport/auth failure in the supported Git version.

## Task 4: Coordinate Runtime Ownership, Refresh, GitHub Effects, Activity, And Privacy

**Goal:** Remote operations survive panel retarget/close as repository-owned work, refresh every started consequence, publish only to a panel currently targeting the same canonical repository, and expose one private Activity/trace lifecycle with current-runtime unresolved blocking.

**Files / Ownership:**

- Create: `Ibudo/Git/GitRemoteSyncWorkflowCoordinator.swift`
- Create: `Ibudo/Git/GitRemoteSyncActivityRecorder.swift`
- Modify narrowly: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
- Modify narrowly: `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`
- Create: `Ibudo/Git/GitFocusedRepoRuntimeModel+RemoteSync.swift`
- Create: `Ibudo/Git/GitFocusedRepoRuntimeStore+RemoteSync.swift`
- Modify narrowly: `Ibudo/NativeWorkspaceTabWindowFactory.swift`
- Create: `Ibudo/GitHub/GitHubWorkflowCoordinator+GitRemoteRefresh.swift`
- Modify narrowly: `Ibudo/Git/GitHistoryStashTracePrivacy.swift`
- Modify narrowly: `IbudoStorage/Activity/ActivityEventStore.swift`
- Test: `SwiftPMTests/IbudoStorageSwiftPMTests/ActivityEventStoreSwiftPMTests.swift`
- Test: focused runtime, refresh, GitHub callback, Activity, trace, retarget, and termination component suites

**Contract Delta:**

- Capture canonical repository, context generation, workspace/tab/source pane, exact action, and selected remote at dispatch. Retain captured generation for dispatch and final execution authority, and refuse stale A-to-B-to-A requests before service admission or queued execution.
- Admit at most one remote operation per repository and suppress duplicate or competing remote requests instead of merely queueing another user action. Operations in other repositories remain concurrent.
- Key pending, outcome, and unresolved presentation by canonical repository, independent of the initiating panel lifetime. A retargeted or closed panel cannot cancel accepted repository work, and repository A state must never publish while the panel targets repository B.
- After every started command, submit an exact `.10` refresh effect through `GitRefreshCoordinator` and await accepted local truth before final inline publication: Fetch/Push/Publish Branch only; Pull Branch, Working Tree, History, and active working-tree diffs.
- Fetch's accepted Branch-only refresh acquires and merges the current branch identity and ahead/behind together with branch entries/configured remotes, then updates the visible cached counts without reading or changing Working Tree file/status truth. Preserve cached ahead/behind while work is pending and update them only from accepted Branch truth.
- Store repository-owned remote-sync observation and lifecycle state in the established focused runtime model/store seams. On every repository or context-generation change, clear the old panel projection, then reproject pending/outcome/unresolved state whenever the current canonical repository matches. Bind each publication to the panel's current generation as its target-safety token; do not require the operation's originating generation for presentation. The coordinator retains captured-generation dispatch/final-preflight authority.
- In production, `NativeWorkspaceTabWindowFactory` must feed that canonical-repository-matched, current-generation-bound projection through `nativeWorkspaceTabGitPanelTransientState` and trigger the established focused-runtime UI observation/revision path on projection changes. Direct test-only or AppShell initializer injection is not sufficient production wiring.
- Invoke the injected GitHub hook only for successful Fetch current-branch metadata, HEAD-changing Pull current/lists, applied Push current/lists, and applied Publish current/lists. The hook is a no-op when `.09` has no matching state.
- On unresolved Push/Publish, retain the exact remote block in the current runtime and disable both actions for that repository projection. Only an accepted explicit Fetch of that exact remote clears it; relaunch does not restore it.
- Cancellation/timeout remains visible according to classified outcome. Never auto-dispatch another action.
- Record one `.git` Activity lifecycle per user action; internal preflight, command, reconciliation, local refresh, and GitHub refresh are phases, not extra user operations.
- Generalize the existing GitHub-only Activity reclassification contract only enough for callers to supply the expected `.github` or `.git` category. Reclassify the started row atomically in place, require the stored category to match, and preserve the existing `.github`, missing-event, and wrong-category behavior; do not append a second terminal row.
- Emit exactly the required bounded trace names: `git.remote.requested`, `git.remote.preflight_started`, `git.remote.preflight_rejected`, `git.remote.command_started`, `git.remote.command_completed`, `git.remote.command_failed`, `git.remote.reconciliation_started`, `git.remote.reconciliation_completed`, and `git.remote.refresh_requested`.
- Trace/Activity fields may include action kind, operation ID, timing, command-started disposition, outcome, refresh domains, and stable diagnostic code. Exclude repository paths, repo display names, remote names/URLs, refs, object IDs, usernames, credentials, askpass/environment values, and raw output.
- Add all four action IDs to the existing dispatch privacy policy so `context.repo_path` is omitted from Git-panel and command-palette traces.
- Termination cancels owned tasks/processes, awaits cleanup, clears transient picker/outcome/unresolved projection, and leaves no durable sync state.

**Required Evidence:**

- Add component tests for same-repository duplicate suppression, cross-repository concurrency, stale A generation-1 request refusal after A-to-B-to-A generation-3 retarget, panel close/retarget survival, canonical-repository-only reprojection, accepted-refresh-before-outcome ordering, and termination cancellation/cleanup.
- Add production runtime/factory component evidence for A generation 1 → B → A generation 3 while the repository-owned operation is pending and again while its outcome/unresolved block exists: `nativeWorkspaceTabGitPanelTransientState` clears A state in B, never publishes A into B, reprojects A state on return, binds it to generation 3 rather than generation 1, and advances the established UI observation/revision path. Do not count direct AppShell injection alone as this evidence.
- Add refresh/store/component tests proving a started failure/cancel/timeout, authoritative ordinary Push destination absence, or post-observation stale Push/Publish still requests exact local truth, a pre-network stale result requests none, Fetch reads/merges Branch identity and ahead/behind without reading Working Tree/History or changing Working Tree data, a Branch-only accepted refresh changes visible cached ahead/behind after Fetch, and Pull invalidates active working-tree diffs.
- Add GitHub callback tests for the exact success/HEAD-change matrix and for no panel-open/focus/watcher callback.
- Add unresolved tests for repository-wide block, exact-remote Fetch requirement, failed/stale Fetch retention, accepted Fetch clearing, and no relaunch persistence.
- Add Activity/trace tests for one lifecycle, required phase names, bounded fields, and omission of path, remote, ref, object, URL, raw output, username, credentials, and environment values.
- Extend the focused storage suite to prove a `.git` started row is reclassified in place to its terminal state with one row total, existing `.github` reclassification remains unchanged, and missing-event or mismatched expected-category updates are rejected without modifying or appending a row.
- Run:

```sh
swift test --filter ActivityEventStoreSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitRemoteSyncTests
just focused-test IbudoComponentTests IbudoComponentTests/GitRefreshCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitHubTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitSSHPrivacyTests
```

- Preferred future selector names are adaptable, but each focused selector must execute a nonzero test count.

**Implementation Guidance:**

- Keep GitHub refresh behind an injected app-level callback so Services and Core remain forge-independent.
- Use existing focused-repository context matching and repository refresh receipts; do not invent a second context identity.
- Use the existing focused-runtime observation/revision and `nativeWorkspaceTabGitPanelTransientState` construction seams; do not bypass production projection through an AppShell-only state injection.
- Use cohesive extension files because general focused-runtime files are already near the SwiftLint threshold.

**Allowed Freedom:**

- Split workflow lifecycle, refresh routing, and projection into additional focused extensions.
- Choose bounded Activity summary/recovery copy consistent with existing Git operations.

**Do Not Change:**

- Do not persist sync projections or unresolved blocks, alter `.09` query/mutation authority, add polling, publish repository A into repository B, or use an operation's originating generation as the target-safety token for a newly matching panel.
- Do not include private execution identity in diagnostic persistence.

**Replan If:**

- Existing refresh receipts cannot prove accepted truth for a started operation after its initiating panel disappears.
- Targeted GitHub current/list refresh requires broad `.09` redesign or changes mutation semantics.

## Task 5: Register Stable Actions And Route Async Dispatch

**Goal:** `git.fetch`, `git.pull`, `git.push`, and `git.publish` are stable registered actions whose availability and payloads remain exact across Git-panel and command-palette dispatch while remote contexts and Local Control remain excluded.

**Files / Ownership:**

- Create: `IbudoCommands/Git/GitRemoteSyncActionHandlers.swift`
- Create: `IbudoCommands/BuiltInGitRemoteSyncActionDescriptors.swift`
- Modify narrowly: `IbudoCommands/BuiltInActions.swift`
- Modify narrowly: `IbudoCommands/BuiltInActionRegistry.swift`
- Modify narrowly: `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+Registry.swift`
- Test: new remote-sync action SwiftPM suite plus existing catalog/async-dispatch/Local Control suites

**Contract Delta:**

- Register exactly `git.fetch`, `git.pull`, `git.push`, and `git.publish` with Git category, Git-panel context, external-state side effects, async handlers, unavailable recovery, and one Activity lifecycle.
- Fetch and Publish accept only an exact selected remote payload when the policy requires selection. Pull and Push accept no remote/ref payload from UI; runtime authority supplies their exact upstream.
- Recompute live runtime availability at dispatch. This first live preflight validates every configured/upstream/selected remote operand as exact and still configured. It preserves option-like targets for Fetch/Push/Publish and refuses only Pull whose exact upstream begins `-`; cached panel buttons and command-palette rows cannot authorize stale actions.
- Command palette may expose the four actions only when the captured followed local repository supplies a valid exact target. A multi-remote Fetch/Publish action without selected remote remains panel-picker-owned rather than guessing.
- Remote/SSH, detached Pull/Push/Publish, missing upstream, missing tracking ref, busy, stale, unresolved, and Pull with an option-like exact upstream refuse before service command start with stable diagnostic codes. Fetch/Push/Publish retain `--all`, `-evil`, and other exact configured targets and never replace them with another remote.
- Keep all four actions rejected by Local Control and excluded from unrelated Root Search sources.
- Opening a remote picker is panel interaction, not a registered network action and not an Activity event.

**Required Evidence:**

- Add failing tests for exact descriptors, payload schema, side effects, Activity flags, async dispatch, missing/unknown remote payload, configured/upstream/selected `--all` and `-evil` Fetch/Push/Publish admission, Pull-only refusal, stale context, each availability state, and command-palette eligibility.
- Extend catalog and Local Control tests to prove all four IDs are registered once and externally unavailable through Local Control.
- Add dispatch tests proving no action guesses `origin`, constructs refs, or starts work from remote/SSH context.
- Run:

```sh
swift test --filter GitRemoteSyncActionSwiftPMTests
swift test --filter BuiltInActionCatalogSwiftPMTests
swift test --filter LocalControlAllowlistSwiftPMTests
```

- Expected final evidence: all suites pass and action dispatch reaches only the app-owned remote-sync coordinator.

**Implementation Guidance:**

- Keep remote-sync handlers separate from existing `GitActionHandlers` and `GitBranchActionHandlers` to avoid unrelated initializer churn and file growth.
- Reuse the existing async dispatch path and captured `RepoActionContext.contextGeneration`.

**Allowed Freedom:**

- Place command-palette title/availability projection beside the descriptors or in a small remote-sync source.
- Use one typed handler entry point with action decoding if the four public descriptors stay explicit.

**Do Not Change:**

- Do not add Local Control actions, new Root Search rows, shell commands, raw refs/remotes in view payloads, or implicit network sequences.
- Do not change existing Git/GitHub action semantics.

**Replan If:**

- Existing async action dispatch cannot return a pending receipt while preserving later inline publication and Activity reclassification.
- Command-palette execution cannot carry the same captured context-generation authority as Git-panel execution.

## Task 6: Add The Compact Sync Row And Exact Remote Picker

**Goal:** The Git panel renders explicit Fetch, Pull, and Push-or-Publish controls, exact remote selection, pending state, cached counts, and concise classified outcomes without executing or authorizing Git in SwiftUI.

**Files / Ownership:**

- Create: `IbudoAppShell/Git/GitPanelRemoteSyncModels.swift`
- Create: `IbudoAppShell/Git/GitPanelRemoteSyncRow.swift`
- Create: `IbudoAppShell/Git/GitPanelRemotePicker.swift`
- Modify narrowly: `IbudoAppShell/Git/GitPanelModels.swift`
- Modify narrowly: `IbudoAppShell/Git/GitPanelTransientState.swift`
- Modify narrowly: `IbudoAppShell/Git/GitPanelView.swift`
- Test: pure projection and Git-panel component suites

**Contract Delta:**

- Preserve title, local Refresh, Branch control, cached ahead/behind, Changes/History tabs, working-tree counts, and commit box.
- Add one Sync row below the Branch/count row with explicit Fetch, Pull, and Push when attached upstream exists or Publish when no upstream exists. Never render a combined Sync button.
- Keep Pull visible but unavailable without an exact upstream. Allow Fetch while detached when one remote exists or a remote can be selected; disable Pull/Push/Publish while detached.
- For multiple eligible remotes, Fetch/Publish opens a transient panel-owned picker naming exact remotes. Opening, changing, or cancelling the picker starts no network action.
- Display option-like configured remote names exactly and retain them as executable Fetch/Publish picker authority. Push remains available for an exact option-like upstream; Pull alone is unavailable with stable rename/reconfigure guidance. Never substitute another remote.
- One configured remote is named directly in Publish consequence copy; no configured remote shows setup guidance.
- While one remote operation owns the repository, disable all remote actions and show the active label such as `Fetching…`, `Pulling…`, `Pushing…`, or `Publishing…`.
- Keep cached ahead/behind visible while pending and label them as locally known state through help/accessibility copy where needed.
- Show concise inline succeeded, rejected, authentication-required, needs-user-action, cancelled, timed-out, stale, and unresolved copy beneath the row. Ordinary Push destination-absence copy says the remote branch/upstream must be inspected and explicitly restored outside this action before another user-initiated operation; it never offers automatic recreation, force, retry, Publish, or Republish.
- Give every button, icon, remote choice, pending label, and inline result a text help label, accessibility label/identifier, and keyboard path. Pointer and keyboard activation dispatch the same typed request.
- Clear picker/inline projection on every context-generation change; reproject repository-owned pending/outcome/unresolved state whenever the current canonical repository matches, bound to the panel's new current generation.
- UI projection and views execute no Git/GitHub/process work, resolve no upstreams, construct no refspecs, and inspect no raw output.

**Required Evidence:**

- Add pure projection tests for attached/upstream, no-upstream, detached, no/one/many remotes, exact option-like `--all`/`-evil` Fetch/Publish picker authority, option-like-upstream Push availability and Pull guidance, missing tracking ref, busy, stale, unresolved, all outcome copy, cached counts, exact request payloads, and no `origin` preference.
- Add component tests for Sync-row hierarchy, Push/Publish replacement, Pull visibility, picker open/select/cancel, `--all`/`-evil` exact selection, zero network dispatch on picker open, pending labels, disabled competing actions, A generation 1 → B clearing → A generation 3 pending/outcome/unresolved reprojection, keyboard/pointer request equality, help, and accessibility identifiers.
- Run:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitRemoteSyncTests
```

- Confirm each selector executes a nonzero test count. Rebuild `IbudoDebug.app` for user-owned manual acceptance after automated evidence passes.

**Implementation Guidance:**

- Follow existing compact header typography and spacing; keep the new row cohesive rather than adding controls to the title row.
- Keep picker state in panel transient state and exact operation state in the app coordinator.
- Split view/model ownership rather than growing `GitPanelModels.swift` or `GitPanelView.swift` past file-length limits.

**Allowed Freedom:**

- Use a compact popover, menu, or anchored picker matching existing panel conventions, provided it remains exact, transient, keyboard-operable, and network-free until selection dispatch.
- Choose concise user-facing copy consistent with existing Git-panel tone while preserving every classified state and recovery boundary.

**Do Not Change:**

- Do not add a new pane/tab, permanent remote section, progress percentage, console output, credential form, remote management, sync history, or Git-panel redesign.
- Do not claim subjective visual acceptance from component tests.

**Replan If:**

- The accepted Sync-row hierarchy cannot fit common window widths without removing or materially relocating an existing header control.
- The existing panel dispatch seam cannot preserve captured action context through an anchored remote picker.

## Task 7: Compose Production, Verify The Full Matrix, And Close `.10`

**Goal:** Remote sync is production-composed, generated, regression-tested, built, privacy-checked, and documented; only then is `.10` marked complete while manual UI and real-host acceptance remain user-owned.

**Files / Ownership:**

- Modify narrowly: `Ibudo/Runtime/IbudoRuntime.swift`
- Modify narrowly: `Ibudo/RuntimeComposition/GitRuntimeComposition.swift`
- Modify narrowly: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
- Modify narrowly: `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`
- Modify narrowly: `Ibudo/NativeWorkspaceTabWindowFactory.swift`
- Modify narrowly: runtime termination and action registry composition seams established in prior tasks
- Discovery: `Package.swift`
  Confirm recursive pure-test membership; no manifest edit is expected for suites in existing test directories.
- Modify: `project.yml`
- Generate: `Ibudo.xcodeproj/project.pbxproj` through `just generate`
- Extend: focused existing Git, GitHub, action, panel, refresh, runtime, Activity/trace, and SSH/privacy regression suites
- Create: `docs/specs/2026-08-10-ibudo-git-changes-10-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

**Contract Delta:**

- Compose production remote-sync authority/service/coordinator, shared operation queue, exact refresh bridge, targeted GitHub callback, actions, canonical-repository-matched/current-generation-bound focused-runtime projection through `nativeWorkspaceTabGitPanelTransientState`, established UI observation/revision notifications, Activity, trace, and termination lifecycle.
- Preserve existing local Refresh, status, staging, commit, History/Stash, Branch, Changes-pane, GitHub PR, browser, persistence, action, and remote/SSH behavior.
- Confirm every new source and test belongs to the intended SwiftPM/Xcode target and every focused selector executes tests.
- Record completion only after all required automated commands, privacy scans, and debug build pass. The completion document maps each accepted Done Boundary item to concrete evidence and explicitly leaves subjective UI and real-host behavior user-owned.
- Change only the `.10` tracker row from `Not started` to `Complete`; do not change downstream state or revive historical Commit And Push scope.

**Required Evidence:**

- Run every focused SwiftPM suite introduced in Tasks 1–5, then:

```sh
just swiftpm-test
```

- Run focused Xcode selectors in their owning schemes for Git-panel projection, production factory A generation 1 → B → A generation 3 pending/outcome/unresolved reset and canonical-repository reprojection, remote-sync runtime lifecycle and stale originating-generation refusal, exact Fetch Branch-slice/ahead-behind routing with Working Tree preservation, GitHub explicit-operation refresh, process environment, Activity/trace privacy, and remote/SSH exclusion. Confirm nonzero execution counts.
- Run full maintained verification:

```sh
just unit-test
just component-test
just integration-test
just build-debug-app
swiftlint lint --no-cache --only-rule file_length
git diff --check
```

- Expected evidence: every command exits zero; Xcode recipes remain serial and use `-enableCodeCoverage NO`; SwiftLint reports no error-level `file_length` finding.
- Run scoped source safety checks over production paths, not specs/plans or negative-test assertions:

```sh
test -z "$(rg -l 'ibudo-remote|remote-helpers|SSHRemoteCapability|SSHRemoteCWD' Ibudo/Git/GitRemoteSync*.swift IbudoServices/Git/GitRemoteSync*.swift IbudoCommands/Git/GitRemoteSync*.swift IbudoAppShell/Git/GitPanelRemote*.swift 2>/dev/null)"
test -z "$(rg -n -- '/bin/(sh|zsh|bash)|--force|--force-with-lease|--force-if-includes|--prune|--prune-tags|--tags|remote add|remote remove|remote rename|remote set-url' IbudoServices/Git/GitRemoteSync*.swift Ibudo/Git/GitRemoteSync*.swift IbudoCommands/Git/GitRemoteSync*.swift 2>/dev/null)"
test "$(shasum -a 256 docs/specs/2026-08-08-ibudo-git-changes-10-design.md | awk '{print $1}')" = "4f6a9ebffa41435e5c5244e5a567f98440167f191d5106a5b4c93dcaa3cd150a"
git diff -- docs/architecture-decisions/08-git-and-changes-architecture.md
```

- Expected safety evidence: both scans are empty, the approved spec checksum matches, and ADR 08 has no `.10` implementation diff. Do not use a raw `--all` source ban: `--all` is valid exact configured-remote data. Instead inspect the remote-sync policy/action/UI diff to confirm leading-dash refusal exists only for Pull, picker authority retains option-like names, and Fetch/Push/Publish/readback command construction places `--` before the exact remote; the focused argv tests prove no Fetch All flag is introduced.
- Inspect the catalog diff separately and confirm its only changes are removal of `git-changes.10` from `composer.05`'s `Unblocks` metadata and addition of the recovered `.10` entry; `composer.05` remains `Not started`, and every other relationship/content block is byte-for-byte unchanged. Inspect the tracker diff separately and confirm only the `.10` row was added/advanced.
- Add completion evidence for every final checklist item, including exact test commands, nonzero Xcode execution counts, build/lint/diff results, privacy scan output, and the boundary between automated and user-owned acceptance.

**Implementation Guidance:**

- If a full-suite failure is unrelated, retain focused `.10` evidence and report the baseline failure; do not edit unrelated tests to force green or mark `.10` complete.
- Keep the approved spec checksum stable because the source spec is currently untracked and ordinary Git diff cannot protect it.
- Update the completion document and tracker only after implementation verification, not during intermediate tasks.

**Allowed Freedom:**

- Add cohesive test-support files and adjust preferred selector names to actual generated suite names while preserving behavior coverage and nonzero execution.
- Split production composition into focused extensions if file length requires it.

**Do Not Change:**

- Do not commit, branch, stage, push, open a PR, or publish without explicit user instruction.
- Do not modify the approved specification, ADRs, user-owned `justfile` edit, catalog/tracker content other than the recovered `.10` entry/row and exact stale `composer.05` → `.10` edge removal, remote helpers, renderer assets, or unrelated tests.
- Do not add real-host behavior to maintained automated tests or claim user-owned acceptance.

**Replan If:**

- A required target cannot be tested in its documented SwiftPM/component/integration layer without changing host dependencies.
- Full verification exposes a specification contradiction, privacy leak, remote/SSH execution path, shared queue regression, or `.09` authority regression.

## Final Verification Checklist

- [ ] The catalog removes only the stale `composer.05` → `.10` `Unblocks` edge while adding the recovered `.10` task; `composer.05` remains `Not started`, every other catalog relationship is unchanged, the tracker adds/advances only `.10`, and prerequisites `.03`, `.06`, `.08`, and `.09` remain complete.
- [ ] The followed local repository exposes explicit Fetch, Pull, Push, and Publish actions with no combined Sync action.
- [ ] Local Refresh, panel open/focus, branch-picker open, watcher activity, timer, and idle state start no network Git command.
- [ ] Current attached/detached branch identity, ahead/behind, branch entries, and configured remote names are Branch-slice local state; URLs, usernames, and credentials are not cached.
- [ ] Fetch targets the exact upstream remote, sole configured remote, or explicit picker choice and never guesses `origin`.
- [ ] Configured/upstream/selected remote names beginning `-`, including `--all` and `-evil`, remain exact Fetch/Push/Publish/readback authority and are never guessed or substituted; Pull alone is unavailable/refused in cached policy, dispatch, and queued-final preflight with stable rename/reconfigure guidance and zero network subprocesses.
- [ ] Exact argv is `fetch -- <remote>`, ordinary `pull --no-edit <remote> <remote-side-ref>`, `push --porcelain -- <remote> <source>:<destination>`, `push --porcelain --set-upstream -- <remote> <source>:<destination>`, and `ls-remote -- <remote> <remote-side-ref>`. Fetch passes no Fetch All/prune/prune-tags/tag/refspec override.
- [ ] Fetch refreshes accepted Branch truth after every started result; the Branch-only merge updates visible cached ahead/behind while preserving Working Tree file/status truth unchanged.
- [ ] Pull requires an attached exact upstream and runs with exact remote/ref plus `--no-edit` and no integration-policy/autostash override.
- [ ] Dirty-tree Pull remains Git-owned; merge/rebase/conflict continuation stays visible and requires terminal recovery without automatic cleanup/retry.
- [ ] Push requires an attached exact upstream and uses `--porcelain` plus exact local/destination full refs without force.
- [ ] Publish appears only for an attached no-upstream branch, uses an explicit exact remote and same-name destination, passes `--set-upstream`, and verifies the resulting exact upstream.
- [ ] If pre-command `ls-remote` authoritatively reports the exact ordinary Push destination absent, the action stops with zero consequence Push subprocesses, is post-start not-applied/rejected with Branch refresh, never recreates the branch or offers automatic force/retry/Publish/Republish, and gives bounded explicit-recovery guidance. The same authoritative absence remains admissible for Publish because branch creation is its requested consequence.
- [ ] Cached ahead/behind counts remain presentation only and never authorize a network action.
- [ ] Repository, context generation, branch, HEAD, upstream, and selected remote are reacquired and revalidated inside the existing repository queue, including immediately after Push/Publish remote observation and before consequence-command launch.
- [ ] Same-repository remote work is serialized and duplicate-suppressed; different repositories remain concurrent.
- [ ] Every remote/reconciliation process uses argv without a shell, closed stdin, `GIT_TERMINAL_PROMPT=0`, inherited credential helpers/askpass, bounded output, injected timeout, and cancellable graceful-then-forced termination.
- [ ] Existing local Git requests still inherit stdin and retain prior argv/environment behavior.
- [ ] Normal non-fast-forward, protection, and hook rejections are not applied and never suggest force.
- [ ] Ambiguous Push/Publish results are reconciled against only the exact remote ref and proven pre-command state.
- [ ] Unreadable or unexpected remote truth becomes unresolved and never triggers automatic retry.
- [ ] Unresolved Push/Publish blocks both actions for the repository in the current runtime until an accepted Fetch of the exact remote clears it; relaunch does not persist the block.
- [ ] Every started action refreshes exact local domains, including failure, cancellation, timeout, and post-observation stale Push/Publish; only pre-network stale/refused work has no refresh consequence.
- [ ] Successful Fetch, HEAD-changing Pull, applied Push, and applied Publish trigger only the specified targeted GitHub refresh and no polling.
- [ ] Pending ownership survives initiating panel retarget/close and completes repository refresh/Activity. Captured generation remains dispatch/final-preflight authority, while presentation is keyed by canonical repository and never publishes repository A into repository B.
- [ ] Production `NativeWorkspaceTabWindowFactory` projects repository-owned pending/outcome/unresolved state through `nativeWorkspaceTabGitPanelTransientState`, clears on every context change, and for A generation 1 → B → A generation 3 reprojects matching A state bound to generation 3 as the target-safety token while advancing the established UI observation/revision path.
- [ ] The Sync row preserves existing header controls, renders Fetch/Pull/Push-or-Publish, keeps cached counts visible, and exposes exact picker/pending/outcome states.
- [ ] Remote picker open/change/cancel starts no network work; keyboard and pointer activation dispatch identical typed requests.
- [ ] All controls and states have help, accessibility labels, and stable test identifiers.
- [ ] All four actions are registered, use async dispatch, omit `context.repo_path`, and remain unavailable through Local Control and remote/SSH contexts.
- [ ] One bounded `.git` Activity lifecycle represents each user action, with its started row reclassified in place through category-safe storage; required trace phases exclude repository, remote, ref, object, URL, output, username, credential, and environment material.
- [ ] Existing Git status/staging/commit/History/Stash/Branch/Changes-pane and GitHub PR behavior remains passing.
- [ ] No force, dedicated pull-rebase, Sync, auto-fetch, remote management, credential storage, provider abstraction, remote SSH Git, worktree/submodule/LFS UI, console, progress percentage, or polling entered scope.
- [ ] Focused and full SwiftPM, unit, component, and integration checks pass; focused Xcode selectors execute nonzero tests.
- [ ] `IbudoDebug.app` builds, `git diff --check` passes, the spec checksum matches, and repository-wide SwiftLint `file_length` exits with no error-level finding.
- [ ] Sync-row density/wording and real credential, host-key, authentication, permission, protected-branch, hook, conflict, slow-network, cancellation, timeout, unresolved, and multi-window behavior remain user-owned manual acceptance.

## Completion Evidence Map

| `.10` exit criterion | Completion evidence |
| --- | --- |
| Explicit Fetch, Pull, Push, and Publish with no combined Sync | Action descriptor/catalog tests, pure availability matrix, Git-panel projection/component tests, and scoped source scan. |
| Exact remote/ref authority with no guessed remote or force | Upstream-atom parser tests, inside-queue initial and post-observation stale authority tests, action-specific exact-ref absence tests, option-like `--all`/`-evil` Fetch/Push/Publish/readback exact-argv tests, Pull-only zero-start refusal tests, custom mapping fixtures, option-like multi-remote picker tests, and no-force source scan. |
| Manual Fetch and preserved Git policy | No-implicit-dispatch component tests, selected-only local bare Fetch including `--all`/`-evil` remotes without Fetch All broadening, externally deleted upstream fixture proving ordinary non-pruning Fetch preserves stale tracking authority, Pull ordinary-argv and option-like zero-start refusal tests, and configured merge/rebase/ff local-repository fixtures. |
| Per-repository serialization and post-start truth refresh | Queue concurrency tests, duplicate-suppression runtime tests, Fetch Branch-slice refresh/store/component tests proving visible ahead/behind changes with unchanged Working Tree data, refresh ordering/domain tests, retarget/close lifecycle tests, and accepted store generations. |
| Ambiguous Push/Publish reconciliation without retry | Exact pre-command/readback parser and service tests covering applied, unchanged, unexpected, unreadable, timeout, cancellation, and unresolved Fetch-unblock behavior, plus injected and disposable bare-repository evidence that authoritative ordinary Push absence stops before the consequence subprocess as post-start not-applied/rejected with Branch refresh and no recreation while Publish absence remains creation-authorizing. |
| Targeted GitHub refresh without polling | Explicit-operation callback matrix tests plus negative panel-open/focus/watcher tests. |
| Production panel projection wiring | Focused-runtime and native-window-factory A generation 1 → B → A generation 3 tests proving pending/outcome/unresolved clearing, canonical-repository reprojection bound to the current generation, no A-to-B publication, and UI observation/revision advancement; direct AppShell injection is excluded as sole evidence. |
| Remote/SSH exclusion and private diagnostics | Action/runtime refusal tests, `RuntimeLaunchBootstrapGitSSHPrivacyTests`, Activity/trace field tests, and remote-helper/privacy source scans. |
| Automated verification and debug build pass; manual acceptance remains user-owned | Focused/full command transcript, nonzero selector counts, `just build-debug-app`, SwiftLint/file-length, diff/checksum scans, completion document, and explicit manual-acceptance boundary. |

Completion does not include force push, a dedicated Pull With Rebase action, remote management, automatic fetch, remote SSH Git, credential storage, provider abstraction, worktree/submodule/LFS UI, Git/Changes redesign, or user-owned visual and real-host acceptance.
