# Ibudo Git Changes 09 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Add GitHub pull-request workflows to the followed local repository's Git panel through non-interactive `gh`, with exact repository/PR identity, explicit network activity, safe Create/Checkout/Close/Merge authorization, authoritative mutation reconciliation, cached last-known-good state, and user-owned visual acceptance.

**Architecture:** Add a GitHub domain beside the existing local Git domain. A bounded `gh` service resolves exact GitHub identity and acquires typed PR state; a separate repository store and SQLite cache retain independent current-branch and filtered-list projections, while app-owned coordination binds actions to captured local context and serializes GitHub mutations. Existing Git queue, browser policy, action registry, Activity/trace infrastructure, and native modal patterns remain the execution and presentation seams.

**Tech Stack:** Swift 6, SwiftPM, SwiftUI, AppKit, XCTest, Swift Testing, Git CLI, GitHub CLI, GRDB/SQLite, TOML configuration, existing `GitOperationQueue`, `GitRefreshCoordinator`, `ActionDispatcher`, `BrowserExternalOpenRequest`, `RuntimeTraceRecorder`, and `ActivityEventStore`

**Source Spec:** `docs/specs/2026-07-30-ibudo-git-changes-09-design.md`

**Approved Spec SHA-256:** `9f6f6b0922fc86e913b4bd5e662630169fbf38bc9eb565e659500ae71e1e8623`

---

## Repo Reconciliation

- Verified: the catalog prerequisites `git-changes.08`, `browser.03`, and `browser.01` are complete. The completion tracker records `.09` as not started.
- Verified: the accepted `.08` implementation is present as current working-tree state, including exact branch refs, `GitFocusedRepoContext.contextGeneration`, per-repository queueing, final mutation preflight, repository-wide pending reprojection, targeted refresh, native modal lifecycle, and private action-dispatch traces. Implementation must preserve that dirty baseline rather than restoring overlapping files from `HEAD`.
- Verified: local repository truth is owned by `GitRepositoryStore` and `GitRepositorySnapshot`. No GitHub identity, PR, check, merge-authority, GitHub refresh, or unresolved-mutation contract currently exists; `.09` must not add these values to the local Git snapshot.
- Verified: `GitPanelHistory` contains the passive PR placeholder inside the existing `History, Stash, PR` tab. `GitPanelModel` currently projects only `Create PR / Unavailable`; no separate PR pane, sidebar mode, or Root Search row is needed.
- Verified: `github_cache(cache_key, payload, expires_at, updated_at)` already exists in the initial SQLite schema, and `storage.github_cache_ttl_minutes` already defaults to ten minutes. There is no `GitHubCacheStore`, so `.09` needs typed cache access but no schema migration.
- Verified: `IbudoConfig.Browser` currently owns only `defaultSearchEngine`; the config loader and template already route browser settings through TOML. The PR destination must extend that model and must not use `UserDefaults`.
- Verified: system-browser handoff already uses `BrowserExternalOpenRequest` with `.systemBrowser`; embedded navigation already dispatches `browser.open_url`. Git UI must route through an app-owned adapter rather than call `NSWorkspace` or construct WebKit state.
- Verified: `GitProcessInvocation` and `GitFoundationProcessExecutor` already provide cancellable bounded stdout/stderr and timeout handling for an injected executable, but they do not accept standard-input data and contain Git-specific diagnostics. The `gh pr create --body-file -` contract requires a bounded non-interactive stdin-capable GitHub runner; any neutralization of the existing executor must remain narrow and preserve all Git runner behavior.
- Verified: production module membership is recursive. Pure test targets are declared in `Package.swift`; new component and hosted tests under `IbudoTests` require explicit `project.yml` membership, correct exclusion from `IbudoUnitTests`, and `just generate`.
- Verified: `IbudoServices` depends on `IbudoCore` and `IbudoDiagnostics`, not `IbudoStorage`. Runtime composition must inject typed cache functions or an app-owned cache adapter into the GitHub store; Services must not import GRDB or Storage.
- Verified: `BuiltInActions` currently composes Git and branch handlers, and `GitHistoryStashTracePrivacy` owns repository-path omission for private Git action dispatch. `.09` needs its own GitHub action handler family while extending the same dispatcher privacy decision.
- Verified: `GitFocusedRepoRuntimeModel` and `GitFocusedRepoRuntimeStore` are at or near the SwiftLint `file_length` error threshold. GitHub ownership should live in cohesive GitHub-specific files with only unavoidable stored-state/composition hooks in those existing types.
- Reconciled refresh: opening/focusing the Git panel, local watcher events, and ordinary local Git refresh do not authorize GitHub network access. Cached projection, explicit filter selection, Sync, and operation-driven reconciliation are separate GitHub paths.
- Reconciled testing: maintained tests use injected runners and fixtures and must not depend on a developer's `gh` binary, GitHub account, token, network, repository, merge queue, or browser preference.
- Reconciled UI acceptance: focused automated evidence and a rebuilt `IbudoDebug.app` are agent-owned. PR density, wording, keyboard/pointer feel, real GitHub/auth/fork/protected-branch behavior, and system/embedded-browser experience remain user-owned.

No catalog, completion-tracker, architecture, or current-repo contradiction requires changing the approved specification.

## Local Command Policy

- Do not commit unless the user explicitly requests it.
- Work on the current branch unless the user explicitly requests a branch.
- Preserve all pre-existing `.08` working-tree changes. Stage or edit only `.09` files and intentional overlapping hooks.
- Run every Swift, SwiftPM, SwiftLint, XcodeGen, Xcode, and wrapping `just` command outside the sandbox.
- Use focused `swift test --filter ...` selectors while iterating on pure contracts, parsers, cache behavior, stores, services, action policies, and temporary local Git repository behavior. Run `just swiftpm-test` for the full pure-module closeout.
- Use `just focused-test <scheme> <selector>` for component and hosted evidence so the shared DerivedData path, serial workers, and `-enableCodeCoverage NO` remain intact. A selector that executes zero tests is failed evidence.
- Use injected `gh` results and JSON fixtures for maintained GitHub tests. Use real disposable local Git repositories only for local push/upstream/dirty-tree/branch-cleanup behavior; no maintained test may contact GitHub.
- Keep subprocess waits bounded. Remove disposable repositories and any `/private/tmp/ibudo-*` artifacts after each test.
- Add component and hosted test files to `project.yml`, exclude them from `IbudoUnitTests`, and run `just generate`. Do not add recursive production files individually.
- Format only changed Swift files with `swift-format format --in-place <files>` unless the user separately requests repository-wide formatting.
- After changing Swift, run `swiftlint lint --no-cache --only-rule file_length` across the repository. It must exit successfully with no error-level finding; split only on cohesive ownership or test-suite boundaries.
- Build with `just build-debug-app` after action, runtime, storage, browser, AppShell, and generated-project wiring is complete.
- Manual visual and real-account acceptance remains user-owned.

## File / Ownership Map

Preferred new file names below may adapt to current naming if ownership, dependency direction, target membership, and evidence remain equivalent.

- Create: `IbudoCore/GitHub/GitHubContracts.swift`
  Owns exact host plus `owner/name` repository identity, base-repository/number PR identity, bounded PR summaries, filters, current-branch details, check buckets/overall status, refresh/query identity, live head-ref identity, browser destination, and stable failure classes.
- Create: `IbudoCore/GitHub/GitHubMutationContracts.swift`
  Owns Create authorization plans, merge methods and exact-base queue authority, one-use confirmation bindings, applied/not-applied/unresolved outcomes, cleanup progress, repository-wide operation state, and the minimal durable unresolved-reconciliation record contract.
- Test: focused GitHub contract and policy suites under `SwiftPMTests/IbudoCoreSwiftPMTests/`.
- Modify narrowly: `IbudoStorage/Configuration/IbudoConfig.swift`, `IbudoConfigLoader.swift`, and `ConfigurationTemplateWriter.swift`
  Add `browser.pull_request_open_destination` with `system_browser` default and `embedded_browser` alternative while preserving current TOML reload/error behavior.
- Create: `IbudoStorage/GitHub/GitHubCacheStore.swift`
  Owns typed, versioned, TTL-aware query-cache access plus versioned unresolved-reconciliation record load/save/delete operations over the existing `github_cache` table.
- Test: focused configuration and cache-store suites under `SwiftPMTests/IbudoConfigurationSwiftPMTests/` and `SwiftPMTests/IbudoStorageSwiftPMTests/`.
- Create: `IbudoServices/GitHub/GitHubCommandRunner.swift`
  Owns executable discovery, non-interactive environment, closed or explicit stdin, bounded output/runtime, cancellation, sanitized command summaries, and missing-`gh` classification.
- Modify narrowly if required: `IbudoServices/Git/GitCommandRunner.swift`
  Add reusable explicit stdin support or neutral process diagnostics only where the GitHub runner needs it; preserve existing Git argv, environment, cancellation, and output behavior.
- Create: `IbudoServices/GitHub/GitHubParsers.swift`
  Decodes only requested structured repository/auth/PR/check/head-ref/merge-queue fields and maps unknown values conservatively.
- Create: `IbudoServices/GitHub/GitHubService.swift`
  Owns exact repository/auth resolution, PR list/current/detail/check reads, live head identity, exact-base merge authority, and non-interactive Create/Checkout/Close/Merge/API command construction.
- Create: `IbudoServices/GitHub/GitHubRepositoryStore.swift`
  Owns repository metadata, independent current-branch and per-filter last-known-good state, query generations, freshness/errors, cached projection, target registry, and stale-result rejection.
- Create: `IbudoServices/GitHub/GitHubOperationCoordinator.swift`
  Owns one active or unresolved GitHub mutation per exact GitHub repository independently of views and local Git queue lifetime, restoring durable unresolved exclusions through injected record access.
- Create cohesively as needed: `IbudoServices/GitHub/GitHubCreateService.swift` and `GitHubPullRequestMutationService.swift`
  Own live Create authorization/push/create/reconciliation and Checkout/Close/Merge/final-preflight/cleanup behavior without putting workflows in views.
- Test: focused runner, parser, resolver, read, store, operation, Create, Checkout, Close, Merge, and reconciliation suites under `SwiftPMTests/IbudoServicesSwiftPMTests/`, with reusable fixtures under a GitHub-specific test-support file.
- Create: `IbudoCommands/GitHub/GitHubActionHandlers.swift`
  Owns opaque-target payload resolution, typed availability, confirmation input, and dispatch for the eight `github.*` actions.
- Create: `IbudoCommands/BuiltInGitHubActionDescriptors.swift`
  Owns stable descriptors, side-effect/activity metadata, command-palette eligibility, and Local Control exclusion.
- Modify narrowly: `IbudoCommands/BuiltInActions.swift` and `BuiltInActionRegistry.swift`
  Compose the GitHub action family without broadening unrelated Git handlers.
- Test: focused GitHub action, descriptor, payload, availability, catalog, and Local Control suites under `SwiftPMTests/IbudoCommandsSwiftPMTests/`.
- Create: `Ibudo/GitHub/GitHubWorkflowCoordinator.swift`
  Owns captured action/runtime authorization, operation lifecycle, reconciliation/recovery, local/GitHub refresh fan-out, Activity Events, and app termination.
- Create: `Ibudo/Git/GitFocusedRepoRuntimeModel+GitHub.swift` and `GitFocusedRepoRuntimeStore+GitHub.swift`
  Project GitHub query/operation state into matching local-repository tabs while preserving context-generation, tab/pane, branch, HEAD, and repository checks.
- Modify narrowly: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`, `GitFocusedRepoRuntimeStore.swift`, and `Ibudo/RuntimeComposition/GitRuntimeComposition.swift`
  Add only unavoidable GitHub lifecycle/composition hooks and inject cache/browser/config dependencies.
- Create: `Ibudo/GitHub/GitHubModalCoordinator.swift`
  Owns native Create/Merge form and confirmation sessions, captured origin/focus identity, retained drafts, pending controls, cancellation, retarget, and termination cleanup.
- Create: `Ibudo/GitHub/GitHubBrowserHandoff.swift`
  Validates exact-host HTTP(S) PR URLs and routes system or embedded opening through existing browser contracts.
- Modify narrowly: `Ibudo/Git/GitHistoryStashTracePrivacy.swift` and dispatcher/activity seams
  Omit `context.repo_path` for all eight `github.*` actions and record one bounded `.github` Activity Event per user-visible operation.
- Create: `IbudoAppShell/Git/GitPanelPullRequests.swift`
  Replaces the passive placeholder with Current Branch, Sync, state filters, bounded rows, state-specific recovery, and row actions.
- Create: `IbudoAppShell/Git/GitPanelPullRequestModels.swift`
  Owns pure UI projection, compact check counts, failure/loading/stale/empty copy, opaque request creation, and state-valid row menus.
- Create: `IbudoAppShell/Git/GitHubCreatePullRequestForm.swift` and `GitHubMergePullRequestForm.swift`
  Own native form content and accessibility without running `git`, `gh`, SQLite, browser, or mutation logic.
- Modify narrowly: `IbudoAppShell/Git/GitPanelHistoryView.swift`, `GitPanelModels.swift`, and `GitPanelTransientState.swift`
  Replace the PR placeholder and carry app-projected GitHub state without adding another panel tab or pane.
- Test: extend Git-panel, runtime Git-context, command-palette, refresh, browser, activity, trace, remote-privacy, and termination component suites; add hosted Create/Merge/confirmation modal tests when AppKit event-loop behavior is required.
- Modify: `project.yml`; update `Ibudo.xcodeproj/project.pbxproj` only through `just generate` when Xcode test membership changes.
- Create after implementation verification passes: `docs/specs/2026-07-30-ibudo-git-changes-09-completion.md`.
- Modify after implementation verification passes: `docs/specs/2026-06-02-ibudo-task-completion.md`.

## Explicit Non-Goals

- Do not model PR review threads, comments, inline review, approvals, reviewers, assignees, labels, milestones, projects, issues, files, changed-file lists, or remote diffs.
- Do not add PR panes, review panes, composer review chips, Root Search PR rows, global PR UI, or a new Git-panel mode/tab.
- Do not add check log/detail UI, check reruns, update-branch, administrator bypass, auto-merge administration, or merge-queue administration.
- Do not add PR search, ownership filters, pagination, or more than the latest 30 rows for the selected state.
- Do not add GitLab, Bitbucket, forge/provider protocols, or provider-selection UI.
- Do not add general Fetch/Pull/Push/Publish controls, force push, force checkout, force branch deletion, or remote-tracking synchronization. The only push/publish and branch cleanup are consequences explicitly authorized by Create or an immediately applied Merge.
- Do not create forks, repositories, remotes, upstreams, or `gh` defaults. Do not run `gh repo set-default`.
- Do not add worktree creation, checkout into another workspace, or remote/SSH GitHub execution.
- Do not poll, prefetch on panel open/focus, react to ordinary local watcher events with network work, or add speculative background retries.
- Do not persist Create title/body, modal state, confirmations, tokens, auth output, operation-process handles, or raw `gh` output.
- Do not add a SQLite migration, a second GitHub table, a local Git snapshot slice, a generic networking layer, or speculative profiling/scale infrastructure.
- Do not expose `github.*` through Local Control.
- Do not redesign surrounding History/Stash UI, Git header/chrome, branch picker, Changes panes, browser pane, command palette, or renderer.

## Authorization, Reconciliation, And Privacy Safety

- A local root or remote name is routing context, never GitHub identity. Every accepted GitHub target uses normalized host plus `owner/name`; every PR target uses that repository ID plus number. Title, URL, branch display text, or user-supplied number never substitutes for an opaque runtime target.
- Opening/focusing the Git panel starts no `gh` process. Only explicit filter selection without cache, Sync, and an accepted operation/reconciliation path may contact GitHub.
- Every `gh` command is non-interactive, bounded, cancellable, receives closed or explicit stdin, disables prompts/pagers, and requests structured output where supported. Repository-scoped commands that support repository selection pass exact `[HOST/]OWNER/REPO` through `--repo`; authenticated `gh api` passes the exact host through `--hostname` and a literal safely encoded endpoint containing exact owner/repository/ref, with no ambient placeholders or `GH_REPO`. No command uses `--show-token`, interactive repository selection, or `gh repo set-default`.
- Authentication and repository resolution remain distinct. Missing `gh`, unresolved repository, ambiguous selection, known-host auth failure, unknown-host auth failure, ready, and retained-data read failure are never collapsed into “No pull requests.”
- Cached or last-known-good state may render but never authorizes a mutation. Mutation dispatch revalidates current local repo/context/branch/HEAD plus exact server PR/head/base/queue facts required by that operation.
- `GitHubOperationCoordinator` admits at most one Create/Close/Merge mutation per exact GitHub repository. An unresolved started mutation retains exclusion after process resources are released and across tab/window retargeting.
- Push/publish, Checkout, Switch, and local delete additionally use the existing canonical local `GitOperationQueue`. No queue slot is held while waiting for form input, browser handoff, or confirmation.
- Checkout performs authoritative final preflight inside its admitted local queue execution. If dirty-tree confirmation becomes newly required or any confirmation-bound fact changes, it releases ownership and requires fresh presentation.
- Once Create, Close, or Merge starts, every reported process result—including zero, nonzero, timeout, cancellation, or lost response—requires exact authoritative readback. Process status is diagnostic evidence only.
- `applied` requires exact server truth confirming the intended consequence. `not applied` requires exact truth excluding it. Missing or ambiguous truth is `unresolved`; it blocks same-repository Create/Close/Merge and all merge cleanup until Sync or later reconciliation establishes truth.
- Applied immediate merge cleanup runs only for the options already confirmed, in Switch → non-force local delete → exact fork-safe remote delete order. It stops on first failure and never rolls back the merge or completed cleanup. Scheduled/queued/unresolved merges run no cleanup.
- Create body travels only through stdin with `--body-file -`; title/body never enter a temporary file, cache, Activity Event, trace, or command summary.
- Runtime state may retain exact target identity required for correctness. Persisted Activity/trace data is bounded and excludes absolute repo root, remote URLs, private `owner/name`, account login, token source/scopes/tokens, title/body, raw args with user content, raw stdout/stderr, browser query/fragment, and worktree branch paths.
- Every `github.*` dispatch span omits `context.repo_path` from Git-panel and command-palette entry points.

## Task 1: Typed GitHub Contracts, Settings, And Pure Policy

**Goal:** Pure modules can represent every accepted GitHub repository, PR, check, refresh, authorization, merge, cleanup, outcome, and browser-destination state without `gh`, SQLite, AppKit, or UI ownership.

**Files / Ownership:**

- Create: `IbudoCore/GitHub/GitHubContracts.swift`
- Create: `IbudoCore/GitHub/GitHubMutationContracts.swift`
- Modify: `IbudoStorage/Configuration/IbudoConfig.swift`
- Modify: `IbudoStorage/Configuration/IbudoConfigLoader.swift`
- Modify: `IbudoStorage/Configuration/ConfigurationTemplateWriter.swift`
- Test: new focused Core and Configuration SwiftPM suites

**Contract Delta:**

- Add exact normalized `GitHubRepositoryID(host, owner/name)` and `GitHubPullRequestID(repositoryID, number)` values; reject empty, malformed, negative/zero, or unbounded input.
- Add bounded PR summary/detail contracts for state, draft, base/head names, head object, optional head repository, cross-repository classification, mergeability/state, URL, update time, and typed checks.
- Keep row identity stable at base repository plus PR number even when a deleted fork removes live head-repository identity.
- Add Open, Closed, Merged, and All filters with Open as initial selection and a fixed maximum of 30 rows.
- Add exact check bucket counts and conservative overall precedence: no-checks → failing → pending → unknown → cancelled → skipping → passing.
- Map wire `cancel` to domain `cancelled`; unknown future values increment `unknown` and cannot become passing.
- Add current-branch query identity bound to local full ref, local HEAD, head repository/ref, and query generation; list identity includes exact filter and generation.
- Add live head-ref, ordinary merge methods/default, queue-required method/capability/entry status, confirmation, Create publish plan, applied/not-applied/unresolved, cleanup progress, and operation ownership contracts.
- Add stable failure classes from the design without storing raw command output or private content.
- Add `GitHubPullRequestOpenDestination` with raw TOML values `system_browser` and `embedded_browser`; default to system browser.
- Preserve every existing config default and unknown/invalid-key diagnostic contract.

**Required Evidence:**

- Add failing tests first for malformed identity, deleted-fork summary identity, all check precedence boundaries, mixed unknown buckets, no-checks, filter defaults/limits, merge authority, outcome state, and browser setting default/parse/template behavior.
- Run focused tests before implementation and confirm the new assertions fail for missing contracts.
- Then run:

```sh
swift test --filter GitHubContractSwiftPMTests
swift test --filter GitHubCheckPolicySwiftPMTests
swift test --filter GitHubMutationContractSwiftPMTests
swift test --filter ConfigurationBoundarySwiftPMTests
swift test --filter ConfigurationTemplateWriterSwiftPMTests
```

- Expected final evidence: all focused suites pass; generated default TOML contains `pull_request_open_destination = "system_browser"`; invalid values produce the existing typed config diagnostic and do not silently change destination.

**Implementation Guidance:**

- Keep domain types `Sendable`, `Equatable`, and `Codable` only where cache/runtime transport requires it.
- Bound strings at domain ingress, not only in views.
- Keep UI copy out of Core except stable typed reasons required by existing action availability conventions.

**Allowed Freedom:**

- Split the two proposed Core files further if a cohesive contract family would otherwise approach `file_length`.
- Adapt enum/type names to established Ibudo naming while preserving exact wire values and invariants.

**Do Not Change:**

- Do not add GitHub state to `GitRepositorySnapshot`.
- Do not add provider protocols, API clients, network code, SQLite, AppKit, SwiftUI, or action handlers.
- Do not change the existing `github_cache_ttl_minutes` default or storage range.

**Replan If:**

- Exact repository identity cannot be normalized from host plus `nameWithOwner` without retaining a remote URL as identity.
- The current config model cannot add the destination while preserving TOML reload/diagnostic behavior.

## Task 2: Bounded `gh` Runner, Repository/Auth Resolution, And Structured Reads

**Goal:** An injected, non-interactive `gh` boundary resolves exact repository/auth state and returns bounded typed PR/check/head/merge-authority reads with no UI, cache, or real-network test dependency.

**Files / Ownership:**

- Create: `IbudoServices/GitHub/GitHubCommandRunner.swift`
- Create: `IbudoServices/GitHub/GitHubParsers.swift`
- Create: `IbudoServices/GitHub/GitHubService.swift`
- Modify narrowly if required: `IbudoServices/Git/GitCommandRunner.swift`
- Test: new runner/parser/service fixtures and SwiftPM suites under `SwiftPMTests/IbudoServicesSwiftPMTests/`

**Contract Delta:**

- Resolve a followed local repository through non-interactive structured `gh repo view --json ...`; acquire `nameWithOwner`, URL, default branch, repository-wide merge/squash/rebase allowances, and viewer default merge method; normalize URL host plus `nameWithOwner`; classify no repository, ambiguity, missing executable, pre-resolution auth failure, and malformed output separately.
- After resolution, validate the active account for that exact host through `gh auth status --active --hostname <host> --json hosts`; exit status alone is insufficient and `--show-token` is forbidden.
- Pass exact `[HOST/]OWNER/REPO` through `--repo` on subsequent repository-scoped commands that support repository selection. For `gh api`, pass the exact host through `--hostname` and construct a literal safely encoded endpoint from the exact owner, repository, and ref without ambient placeholders or `GH_REPO`.
- Add bounded structured reads for selected-state list, exact current-branch PR, exact PR detail, checks, live head repository/ref object identity, and exact-base merge queue authority/status.
- Bind current-branch lookup to captured base repository plus exact head repository/ref, local branch, and local HEAD. “No matching PR” is successful absence.
- Treat `gh pr checks` exit 8 with structured data as a successful pending result; authoritative no-check output is successful zero counts. Other timeout/cancel/JSON/command failures remain failures.
- Acquire no PR body, comments, files, reviews, check logs, tokens, scopes, or raw auth output.
- Construct mutation argv for Create, Checkout, Close, ordinary Merge, queued Merge, and exact remote-head deletion, but do not yet coordinate multi-step mutation lifecycles.
- Extend the process seam only as needed for explicit bounded stdin and neutral executable diagnostics; existing Git requests remain byte-for-byte equivalent in tests.

**Required Evidence:**

- Add fixture tests for GitHub.com and enterprise host identity, known/unknown host auth recovery, ambiguity, missing `gh`, inactive auth state with zero exit, malformed/truncated JSON, timeout, cancellation, bounded output, and prompt/pager environment.
- Add parser tests for every requested PR field, deleted fork, unknown enum values, `cancel`, zero checks, pending exit 8, exact-base ordinary/queue authority, unavailable queue facts, and 30-row enforcement.
- Add argv tests proving exact `--repo` for commands that support repository selection; exact `gh api --hostname` plus literal safely encoded owner/repository/ref endpoint targeting; no ambient selector, placeholder, or `GH_REPO`; explicit structured fields; no `--show-token`; no body in argv; no strategy flag for queue-required Merge; `--match-head-commit` for ordinary Merge; and no force/admin flags.
- Run:

```sh
swift test --filter GitHubCommandRunnerSwiftPMTests
swift test --filter GitHubParserSwiftPMTests
swift test --filter GitHubRepositoryResolverSwiftPMTests
swift test --filter GitHubServiceSwiftPMTests
swift test --filter GitCommandRunnerSwiftPMTests
```

- Expected final evidence: all tests pass with injected process results; no test invokes a developer `gh` binary or network.

**Implementation Guidance:**

- Prefer the current bounded/cancellable process machinery where it can safely accept an arbitrary executable and explicit stdin; keep `GitHubCommandRunning` as the injected domain boundary.
- Disable `GH_PROMPT`, pagers, color, update notices, and interactive stdin according to supported `gh` environment behavior; do not erase unrelated environment values unless privacy or non-interactivity requires it.
- Keep only bounded stable diagnostic codes/previews. Never construct a traceable command summary from title, body, remote URL, private `owner/name`, or raw JSON.

**Allowed Freedom:**

- Use `Decodable` wire structs per command or a shared narrow JSON decoder.
- Keep exact-base merge authority behind an injected reader if the final supported structured command differs from ordinary `gh pr view`.

**Do Not Change:**

- Do not run `gh repo set-default`, `gh auth login`, browser auth, GraphQL fallback for unsupported Create heads, or any interactive selector.
- Do not add retry, caching, operation ownership, UI, or Activity Events.
- Do not make existing Git command execution depend on `gh`.

**Replan If:**

- The installed/supported `gh` structured fields cannot establish an exact required merge-queue method, queue capability, or current entry/status without a bounded structured read described by the approved design.
- Current process execution cannot accept explicit stdin without destabilizing existing Git execution; isolate the GitHub executor rather than broadening the refactor.

## Task 3: SQLite Cache, Independent Last-Known-Good Store, And Explicit Acquisition

**Goal:** GitHub state projects from versioned TTL cache immediately when valid, refreshes only on explicit authorization, retains independent last-known-good queries on failure, and rejects stale A-to-B-to-A results.

**Files / Ownership:**

- Create: `IbudoStorage/GitHub/GitHubCacheStore.swift`
- Create: `IbudoServices/GitHub/GitHubRepositoryStore.swift`
- Create: `IbudoServices/GitHub/GitHubOperationCoordinator.swift`
- Extend: `IbudoCore/GitHub/GitHubMutationContracts.swift` with the minimal versioned durable unresolved-reconciliation record
- Modify: runtime composition only enough to inject query-cache and unresolved-record load/save/delete closures plus configured TTL
- Test: new Storage and Services SwiftPM suites

**Contract Delta:**

- Use the existing `github_cache` table with versioned typed payloads. Keys include exact GitHub repository and query identity; current-branch keys also include head repository/ref and local HEAD.
- Load unexpired cache as fresh projection. Expired accepted data may remain visible as stale but never authorizes a mutation. Corrupt/unknown-version entries are ignored or deleted as rebuildable data without blocking startup.
- Keep repository metadata, current-branch state, and Open/Closed/Merged/All list state independent, each with its own accepted value, generation, freshness, pending state, and last error.
- Opening/focusing/retargeting the Git panel performs no `gh` request. Selecting an uncached filter is an explicit read. Sync resolves repository/auth, selected filter, and current branch.
- External local branch or HEAD change invalidates only the current-branch projection without contacting GitHub.
- Bind result acceptance to canonical local repository, exact GitHub repository, workspace tab/source context generation, query generation, branch/ref/HEAD for current state, and filter for list state.
- Reject repo and branch A-to-B-to-A late results even when visible identity repeats.
- Detach accepted state on confirmed GitHub repository-identity change rather than relabel it.
- Register opaque runtime target IDs for accepted PR rows/details; clear or invalidate targets when their binding is no longer accepted.
- Own active/unresolved GitHub mutation state independently of view/model lifetime. Reads may overlap, but Sync is disabled while a mutation command runs and becomes recovery for unresolved mutation.
- Persist a minimal versioned unresolved-reconciliation record through the existing `github_cache` storage seam once a started Create/Close/Merge lacks authoritative classification, before termination or process release can reopen mutation authorization. The record contains only the exact repository/operation target and intended consequence needed for later reconciliation, including still-valid previously authorized cleanup consequence when applicable; it contains no title, body, token/auth output, raw process output, process handle, confirmation, or modal state.
- On startup, load unresolved records without network access and restore same-repository mutation exclusion before exposing mutation availability. Explicit Sync or later reconciliation must reconcile the exact restored operation before ordinary repository/auth/list/current refresh or mutation authorization.
- Retain the durable record while classification is unresolved. Resolve/delete it and reopen authorization only after authoritative exact server truth classifies the operation as applied or not applied.
- Keep `IbudoServices` independent of `IbudoStorage` through injected typed query-cache and unresolved-record functions; runtime composition owns the Storage adapter.

**Required Evidence:**

- Add focused storage tests for query key separation, payload version, exact-repository separation, TTL boundary, expiry/stale projection, corruption, overwrite transaction, and no schema migration; add unresolved-record round-trip/version/replacement/deletion tests proving it is not TTL-expired and contains none of the forbidden transient or secret fields.
- Add store tests for independent current/filter retention, empty success, read failure with retained value, repo and branch A-to-B-to-A rejection, filter mismatch, local HEAD invalidation without read, repository identity replacement, opaque target invalidation, and cache-not-authority.
- Add operation coordinator tests for one mutation per repository, concurrent different repositories, view detachment/reprojection, active Sync refusal, unresolved exclusion after process release, durable record save before release/termination, startup load restoring exclusion without a GitHub read, exact restored-operation-first Sync, retained record while unresolved, and deletion/reopened authorization only after applied or not-applied classification.
- Run:

```sh
swift test --filter GitHubCacheStoreSwiftPMTests
swift test --filter GitHubRepositoryStoreSwiftPMTests
swift test --filter GitHubOperationCoordinatorSwiftPMTests
swift test --filter MigrationRunnerSwiftPMTests
```

- Expected final evidence: existing schema tests still find exactly the existing `github_cache`; no new migration or table appears; instrumentation proves panel-open/focus/retarget and unresolved-record startup restoration call no GitHub reader.

**Implementation Guidance:**

- Follow existing GRDB store transaction/codec patterns. Cache payloads are rebuildable, not session state.
- Keep cache timestamps injected in tests.
- Make store publication explicit after accepted results; never allow a cache row to bypass runtime context checks.

**Allowed Freedom:**

- Store repository metadata, query payloads, and unresolved records under distinct versioned keys or envelopes in the existing table if independent expiry/replacement and non-expiring unresolved restoration remain testable.
- Choose actor/store method names consistent with `GitRepositoryStore`.

**Do Not Change:**

- Do not alter the schema, initial migration, local `git_repo_cache`, or session restore.
- Do not add timers, watcher-triggered reads, idle refresh, speculative prefetch, or automatic network retry.
- Do not persist opaque runtime target IDs, general pending/session state, process handles, confirmations, modal state, title, body, tokens, auth output, or raw command output.

**Replan If:**

- The existing table cannot provide atomic per-refresh-batch replacement without a schema change.
- App runtime cannot inject cache functions without introducing `IbudoStorage` into `IbudoServices`.

## Task 4: Create PR Authorization, Push/Publish, Command, And Readback

**Goal:** Create PR safely captures exact local/server identity, requires the specified explicit push or publish consequence, sends body only through stdin, and reconciles every started Create outcome before releasing GitHub mutation authority.

**Files / Ownership:**

- Create: `IbudoServices/GitHub/GitHubCreateService.swift`
- Modify or reuse narrowly: local Git preflight/remote observation and `GitOperationQueue` seams
- Extend: `GitHubRepositoryStore` and `GitHubOperationCoordinator` for Create lifecycle
- Test: focused Create policy/service and disposable local-repository suites

**Contract Delta:**

- Accept only attached captured branches with exact local repo/context generation/full ref/HEAD, exact base GitHub repository/default or selected base, exact supported head repository/owner/ref, and no existing open PR.
- Before initially presenting the form, use an exact bounded `baseOID..headOID` Git read. Prefill title/body from the sole comparison commit's subject/body only when exactly one commit is returned; otherwise leave both blank. Do not select a latest non-merge commit from multiple commits, and never replace a retained draft with suggested text.
- Use bare `--head <branch>` for a head in the base repository, including organization-owned repositories. Continue rejecting organization-owned heads in a different repository because `gh` does not support the required owner selector; do not add a GraphQL/API fallback.
- Implement the exact publish matrix:
  - any `behind > 0`, including divergence, is unavailable;
  - configured upstream at captured HEAD and matching live server head permits Create without push;
  - strictly ahead/not-behind with live server head equal to observed upstream permits Push & Create;
  - no upstream requires explicit selection of a local remote resolving to the supported exact head repository/ref;
  - equal live head permits Create, absent live head permits Publish & Create, differing live head refuses;
  - any live server/local remote-tracking mismatch refuses.
- Never guess `origin`, create a fork/remote/upstream, force push, or start push before the form-disclosed consequence is submitted.
- Serialize push/publish through `GitOperationQueue` with captured remote and explicit head ref. After success, reread local HEAD/upstream and live server head; create only if all remain at captured HEAD.
- Invoke non-interactive `gh pr create` with explicit base/head/title, `--body-file -`, optional `--draft`, and body bytes through stdin. Do not auto-open the new PR.
- If push succeeds but Create is stale/not-applied/unresolved, preserve the push, refresh local branch truth, retain form values, and report a partial outcome.
- Once Create starts, reconcile every reported result against exact server truth. Applied refreshes affected list/current state and clears the form; not-applied releases ownership and permits only freshly authorized retry; unresolved retains form input and repository mutation exclusion.
- A not-applied retry skips another push only when fresh live server/local upstream identity still equals captured HEAD.

**Required Evidence:**

- Add policy tests for attached/detached, existing PR, unsupported head owner, every upstream/ahead/behind/live-head matrix row, no-upstream remote selection, no `origin` guessing, and server/local mismatch.
- Add command tests proving exact refs, no force, body only on stdin, no temp file, explicit `--head`, and no browser action.
- Add lifecycle tests for push refusal, push success then stale HEAD, post-push live mismatch, Create zero/nonzero/timeout/cancel/lost response followed by applied/not-applied/unresolved readback, retained/cleared drafts, partial outcome, fresh retry, and blocked unresolved retry.
- Use disposable local bare remotes for push/upstream behavior and injected GitHub reads/commands for server truth.
- Run:

```sh
swift test --filter GitHubCreatePolicySwiftPMTests
swift test --filter GitHubCreateServiceSwiftPMTests
swift test --filter GitHubCreateLocalRepositorySwiftPMTests
swift test --filter GitOperationQueueSwiftPMTests
```

- Expected final evidence: all tests pass; maintained tests make no GitHub request; fixture inspection proves no title/body/cache/trace/temp-file persistence.

**Implementation Guidance:**

- Treat publish planning and execution authorization as typed values so the form can show the exact consequence without owning Git logic.
- Reuse `.08` canonical repository queue identity and final preflight patterns. Keep GitHub mutation ownership distinct from the local queue.
- Record whether the Create subprocess actually started; preflight refusal is not a started mutation and needs no server reconciliation.

**Allowed Freedom:**

- Put live remote/upstream observation in a focused GitHub Create preflight type or extend an existing Git service if the dependency direction remains local-Git-owned.
- Split authorization and execution into separate cohesive files.

**Do Not Change:**

- Do not add general push/publish UI, force behavior, fork creation, remote mutation, temp body files, automatic open, or retry.
- Do not clear retained form input on not-applied or unresolved outcome.
- Do not roll back a successful push.

**Replan If:**

- Supported non-interactive `gh pr create --head` cannot represent the approved captured head repository/ref.
- Exact live server-head identity cannot be established before and after push with the bounded structured reads from Task 2.

## Task 5: Checkout, Close, Merge, Reconciliation, And Confirmed Cleanup

**Goal:** Checkout, Close, and Merge use exact targets, consequence-bound confirmation, final live authority, local queueing where required, and authoritative server readback before mutation ownership or cleanup changes.

**Files / Ownership:**

- Create or extend: `IbudoServices/GitHub/GitHubPullRequestMutationService.swift`
- Extend: `GitHubOperationCoordinator`, `GitHubRepositoryStore`, and existing local branch workflow/queue adapters
- Test: focused mutation policy/service/reconciliation and disposable local-repository suites

**Contract Delta:**

- Checkout runs exact `gh pr checkout <number> --repo <repository>` without force/detach/submodule/local-name flags.
- Present dirty-tree confirmation only when the captured working tree is dirty. Its one-use authority names exact repository/PR/head/context and explains normal Git refusal risk.
- Inside admitted `GitOperationQueue` execution, immediately revalidate local/GitHub repository, PR number/head object, context generation, local branch/HEAD, working tree, mutation ownership, and dirty-confirmation binding. Never wait for confirmation while holding the queue.
- If execution-time dirt newly requires confirmation or a bound fact changed, refuse, release ownership, and require fresh presentation. Refresh local Branch/Working Tree/History after success or command-started failure because `gh` may fetch before checkout refusal; refresh current-branch PR after accepted branch state.
- Close is available only for an accepted open PR and always uses one-use confirmation bound to repository, number, title, head/base, and current accepted target. It passes no comment or delete-branch flag.
- Merge is available only for an open non-draft PR with exact head/check/base authority. Ordinary bases expose only repository/base-allowed merge, squash, or rebase and require one selected method. Queue-required bases expose the queue-configured method as non-selectable context and bind exact capability/entry/status/deferred consequence.
- For either merge mode, disclose and bind the exact immediate-versus-deferred consequence before confirmation. Pending checks or repository protection must not silently turn an immediate confirmation into auto-merge or queue entry; a deferred result is authorized only when its exact capability/status and consequence were presented.
- Re-read exact PR, checks, head object, exact-base allowed/queue method, capability, entry/status, and immediate/deferred consequence immediately before Merge. Any change invalidates the form confirmation.
- Ordinary Merge passes `--match-head-commit` and exactly one allowed strategy. Queue-required Merge passes no strategy flag. Neither path uses `--admin`.
- Reconcile every reported Close/Merge result. Merged is applied immediate; authoritative queued/deferred entry is applied scheduled; exact truth excluding the consequence is not applied; unavailable/ambiguous truth is unresolved.
- Cleanup options default off. Run them only after applied immediate merge and while their exact bindings remain valid: switch through `.08` to an existing non-head local target, delete exact non-current local head non-force, then delete exact remote head through authenticated `gh api --hostname <exact host>` using a literal safely encoded endpoint containing the exact head owner/repository/ref and no ambient placeholder or `GH_REPO`.
- Remote deletion targets the PR head repository/ref and never the base repository for a fork. Stop cleanup at first failure; report completed/remaining steps and never roll back merge or earlier cleanup.
- Scheduled/queued/unresolved merge retains all branches and runs no cleanup. Not-applied requires fresh presentation/confirmation. Unresolved blocks Create/Close/Merge until Sync/later reconciliation.

**Required Evidence:**

- Add Checkout tests for clean/no-confirm, dirty/confirm, compatible and conflicting dirt, queue wait followed by changed head/context/dirt, no input wait in queue, no force flags, local collision passthrough, and refresh after success/failure.
- Add Close tests for exact always-confirm behavior, state change, no delete/comment flags, and every process-result/readback classification.
- Add Merge tests for ordinary method filtering/default/required selection, unavailable exact-base authority, queue method non-selection, queue status binding, changed authority refusal, strategy omission on queue bases, `--match-head-commit`, no admin, immediate/queued/not-applied/unresolved readback, and unresolved cleanup suppression.
- Add cleanup tests for defaults off, current-head rules, switch target validation, exact ordered steps, fork-safe `gh api --hostname` plus literal safely encoded head owner/repository/ref endpoint, absence of ambient placeholders and `GH_REPO`, first-failure stop, partial result, no rollback, and no cleanup for deferred outcomes.
- Add operation tests covering simultaneous tabs/windows, different repositories, active Sync refusal, unresolved Sync recovery, termination cancellation with durable unresolved save, terminate/relaunch restoration without network, exact restored-operation-first reconciliation, and later applied classification continuing only still-valid previously confirmed cleanup.
- Run:

```sh
swift test --filter GitHubCheckoutPullRequestSwiftPMTests
swift test --filter GitHubClosePullRequestSwiftPMTests
swift test --filter GitHubMergePullRequestSwiftPMTests
swift test --filter GitHubMutationReconciliationSwiftPMTests
swift test --filter GitHubMergeCleanupSwiftPMTests
swift test --filter GitBranchMutationServiceSwiftPMTests
swift test --filter GitOperationQueueSwiftPMTests
```

- Expected final evidence: all tests pass; argv scans find no force/admin/unapproved flags; every started Create/Close/Merge test records one authoritative classification independent of exit status.

**Implementation Guidance:**

- Reuse `.08` branch switch/delete services through typed adapters; do not duplicate branch command construction in the GitHub service.
- Make confirmation values one-use and hashable/equatable over exact consequence-bound facts.
- Keep cleanup authorization with the original accepted Merge operation; later reconciliation cannot invent new options.

**Allowed Freedom:**

- Separate Checkout from server mutation code if that produces clearer queue ownership.
- Represent queue authority with command-specific wire types before converting to Core contracts.

**Do Not Change:**

- Do not add force checkout/delete, administrator bypass, general auto-merge, merge-queue administration, update-branch, fetch/pull, or retry.
- Do not use subprocess success alone as applied.
- Do not release unresolved mutation exclusion merely because a process ended or the app terminated.

**Replan If:**

- `.08` branch adapters cannot execute confirmed Switch/Delete without reconstructing targets from current focus.
- Exact queue-configured method and current queue consequence cannot be rebound at final preflight/readback.

## Task 6: Stable Actions, Focused Runtime, Browser Routing, Activity, And Privacy

**Goal:** Git-panel and command-palette intents dispatch the same eight stable `github.*` actions against opaque captured targets; app runtime owns GitHub lifecycle, refresh, browser destination, pending reprojection, Activity, and private traces.

**Files / Ownership:**

- Create: `IbudoCommands/GitHub/GitHubActionHandlers.swift`
- Create: `IbudoCommands/BuiltInGitHubActionDescriptors.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Modify: `IbudoCommands/BuiltInActionRegistry.swift`
- Create: `Ibudo/GitHub/GitHubWorkflowCoordinator.swift`
- Create: `Ibudo/Git/GitFocusedRepoRuntimeModel+GitHub.swift`
- Create: `Ibudo/Git/GitFocusedRepoRuntimeStore+GitHub.swift`
- Create: `Ibudo/GitHub/GitHubBrowserHandoff.swift`
- Modify narrowly: runtime composition, Git focused model/store hooks, trace privacy, Activity routing, command-palette composition
- Test: Commands SwiftPM plus focused component runtime/browser/activity/privacy suites

**Contract Delta:**

- Register exactly:
  - `github.refresh_pull_requests`
  - `github.open_create_pull_request_modal`
  - `github.create_pull_request`
  - `github.open_pull_request`
  - `github.checkout_pull_request`
  - `github.close_pull_request`
  - `github.open_merge_pull_request_modal`
  - `github.merge_pull_request`
- Presentation actions start no `git`/`gh`, claim no queue/operation ownership, and record no mutation Activity Event. Form submission and confirmed mutations do.
- Row/current actions resolve opaque runtime target IDs carrying exact local repository/context generation, GitHub repository, PR number, head identity, and query acceptance. Recompute availability at dispatch and refuse stale cached actions before command start.
- Command palette exposes Sync, Create, Open/Checkout/Close/Merge Current PR only when a captured exact target is available. Do not add PR Root Search rows.
- Runtime loads durable unresolved records before exposing GitHub mutation availability, restores matching repository exclusion without network, then projects valid cached state on launch/retarget; it invalidates current-branch state on local branch/HEAD change, runs explicit selected-filter/Sync reads, and applies targeted local/GitHub refresh after classified outcomes.
- Pending, unresolved, and classified operations survive originating view/tab close and reproject to matching tabs/windows. Retarget never abandons accepted work.
- Open PR validates HTTP(S) and exact repository host. System destination sends `BrowserExternalOpenRequest(url, .action("github.open_pull_request"), .systemBrowser)`; embedded destination dispatches `browser.open_url` with the captured workspace-tab target. Decline/failure remains visible.
- Remote/SSH contexts expose no GitHub action availability and start no local `git` or `gh`.
- One user-visible GitHub operation records one `.github` Activity Event. Started Create/Close/Merge events show authoritative applied/not-applied/unresolved outcome and later reclassification on the same operation; internal subprocesses do not create separate user events.
- Extend private dispatcher policy to all eight action IDs. Trace/activity metadata is limited to action ID, PR number, host classification, hashed repository identity, operation ID, result, stable diagnostic code, and bounded consequence flags.
- Ensure all eight actions remain rejected by Local Control.

**Required Evidence:**

- Add descriptor/payload/availability tests for all eight actions, presentation-vs-mutation side effects, confirmation flow, stale opaque targets, palette eligibility, and Local Control rejection.
- Add component tests for repo/context/branch/HEAD capture, repo and branch A-to-B-to-A refusal, explicit reads, no panel-open read, selected-filter routing, targeted refresh, pending/unresolved reprojection, remote exclusion, and a terminate/relaunch composition cycle proving durable unresolved exclusion restores without network and exact-operation reconciliation precedes ordinary Sync work.
- Add browser tests for destination config, exact-host scheme validation, system request source/disposition, embedded captured-tab routing, query/fragment diagnostic stripping, and opener decline.
- Add Activity/trace tests proving one event per user operation, authoritative reclassification, bounded metadata, no subprocess flood, and omission of `context.repo_path`, private owner/name, title/body, remote URL, auth/token output, raw args/stdout/stderr, and browser query/fragment.
- Run:

```sh
swift test --filter GitHubActionSwiftPMTests
swift test --filter BuiltInActionCatalogSwiftPMTests
swift test --filter LocalControlAllowlistSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitHubTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapBrowserTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitSSHPrivacyTests
```

- Preferred future component suite names are adaptable to project conventions, but each focused selector must execute a nonzero test count.

**Implementation Guidance:**

- Keep GitHub handlers separate from existing local Git handlers; compose both through `BuiltInActions`.
- Use app runtime as the only place where GitHub service/store, local Git queue/refresh, browser routing, config, Activity, trace, and UI projection meet.
- Hash exact repository identity before diagnostic persistence; retain the unhashed value only in runtime authorization state.

**Allowed Freedom:**

- Put command-palette Current PR source logic in a small GitHub-specific source or directly in action descriptor availability if captured-target behavior stays identical.
- Split workflow coordinator extensions by Create/Checkout/Merge lifecycle if file length or ownership warrants it.

**Do Not Change:**

- Do not expose raw repository/PR payload in views or palette rows.
- Do not add Local Control actions, PR Root Search rows, automatic reads, browser calls from SwiftUI, or generic GitHub activity for each subprocess.
- Do not alter `.08` branch trace privacy or queue ownership semantics.

**Replan If:**

- Existing action confirmation cannot bind the full one-use consequence without a contract change shared by other actions.
- Pending/unresolved operation state cannot reproject independently of a `GitFocusedRepoRuntimeModel` lifetime.

## Task 7: Pull Requests Section And Native Create/Merge Workflows

**Goal:** The existing History tab presents distinct current-branch and filtered PR state, state-valid actions, and operable native Create/Merge/confirmation sessions while all execution remains behind registered actions.

**Files / Ownership:**

- Create: `IbudoAppShell/Git/GitPanelPullRequests.swift`
- Create: `IbudoAppShell/Git/GitPanelPullRequestModels.swift`
- Create: `IbudoAppShell/Git/GitHubCreatePullRequestForm.swift`
- Create: `IbudoAppShell/Git/GitHubMergePullRequestForm.swift`
- Create: `Ibudo/GitHub/GitHubModalCoordinator.swift`
- Modify: `IbudoAppShell/Git/GitPanelHistoryView.swift`
- Modify: `IbudoAppShell/Git/GitPanelModels.swift`
- Modify: `IbudoAppShell/Git/GitPanelTransientState.swift`
- Modify narrowly: native app/window focus-origin registration and runtime presentation hooks
- Test: Git-panel projection/component tests and hosted AppKit modal tests

**Contract Delta:**

- Replace the `PR / Create PR / Unavailable` placeholder with Pull Requests, Sync, distinct Current Branch state, and Open/Closed/Merged/All filters; Open is initial and each list shows at most 30 accepted rows.
- Render number/title/state/draft/base/head/mergeability plus typed overall checks and compact nonzero counts. Keep no-checks, unknown, cancelled, skipping, pending, failing, and passing distinct; never weaken failure or render unknown as passing.
- Distinguish loading, successful empty, no-current-PR, detached HEAD, missing `gh`, unresolved repository, ambiguity, auth required, stale retained data, read failure, active mutation, and unresolved recovery.
- Show Create PR only for an attached current branch with successful no-current-PR state and accepted Create availability.
- Row activation opens the exact PR. Row menus expose only state-valid Checkout, Close, and Merge. Current actions and row actions dispatch opaque target IDs.
- Keep closed/merged deleted-fork rows displayable when head-repository identity is unavailable; disable only actions that require the live head repository and explain that unavailability.
- Native Create form captures required trimmed title, optional body, required base initially set to the resolved repository default, draft off by default, exact head context, explicit remote when needed, and consequence-specific `Create PR`, `Push & Create PR`, or `Publish & Create PR` label.
- Clear Create title/body on cancel, applied create, repo retarget, or termination. Retain them on not-applied/unresolved results and show actionable feedback.
- Native Merge form shows exact target/head/base, allowed ordinary method or non-selectable queue method/status, remote/local delete and Switch options default off, and valid local switch targets. Enforce current-head cleanup availability rules before submission.
- Close/Merge confirmations bind exact target and consequence. Dirty Checkout confirmation uses the same target-bound native lifecycle.
- Modal sessions block background interaction while real controls dispatch. Return focus to the originating Git surface only if its window/tab/repository identity remains valid. Termination closes every modal session.
- UI projections and forms run no `git`, `gh`, SQLite, browser, or operation coordination directly.

**Required Evidence:**

- Add pure projection tests for all current/filter states, compact check combinations, deleted-fork rows, exact action menus, detached/Create state, stale retained errors, unresolved Sync recovery, and opaque requests.
- Add component tests for explicit filter/Sync dispatch, no panel-open dispatch, current/row action registry routing, form retained/cleared state, pending/unresolved reprojection, browser open, and remote unavailability.
- Add hosted tests proving Create/Merge/confirmation background blocking, actual text/toggle/button dispatch, one-use confirmation, deferred presentation after picker/palette dismissal if applicable, focus return, originating window close/replacement, and termination cleanup.
- Run:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitHubTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/GitHubPullRequestModalHostedAppTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/GitHubPullRequestModalShutdownHostedAppTests
```

- Preferred future hosted suite names are adaptable, but each selector must execute nonzero tests and use real native control events for modal-operability evidence.
- Rebuild `IbudoDebug.app` for user-owned visual acceptance after automated suites pass.

**Implementation Guidance:**

- Follow existing Git-panel typography/density and `.08` native modal session-driving patterns.
- Keep current-branch content visually separate from the selected filtered list even if the same PR appears in both.
- Use accessibility identifiers for Sync, filters, current actions, rows, forms, consequence labels, cleanup toggles, confirmation, failures, and unresolved recovery.

**Allowed Freedom:**

- Split view files by Current Branch, list, and form sections if cohesive and needed for `file_length`.
- Choose concise display copy consistent with existing Git-panel style while preserving every distinct state and consequence.

**Do Not Change:**

- Do not add a new pane/tab/sidebar, PR search, pagination, reviews/comments/files/check logs, general Git sync, or surrounding UI redesign.
- Do not claim subjective UI acceptance from component or hosted tests.
- Do not let views construct raw repository/PR identity or execute side effects.

**Replan If:**

- The current History tab layout cannot show distinct current/filter state at common window sizes without changing the accepted panel hierarchy.
- Existing native modal coordination cannot keep controls operable while blocking background windows and preserving captured origin identity.

## Task 8: Runtime Integration, Regression Matrix, Privacy Scan, And Task Closeout

**Goal:** GitHub PR workflows are fully composed, generated, regression-tested, built, privacy-checked, and documented without entering review, general sync, provider, worktree, polling, or remote scope.

**Files / Ownership:**

- Discovery: `Package.swift`
  Confirm the existing recursive pure-test target membership; no package-manifest change is expected for new suites in current test directories.
- Modify: `project.yml`
- Generate: `Ibudo.xcodeproj/project.pbxproj` through `just generate`
- Extend: focused existing Git/browser/config/storage/runtime/trace/remote-privacy tests where ownership is already established
- Create: `docs/specs/2026-07-30-ibudo-git-changes-09-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

**Contract Delta:**

- Compose production `gh` runner/service/store/cache/operation coordinator, exact local Git queue/refresh adapters, GitHub actions, browser destination, Git-panel projection, modal coordinators, Activity, trace, and termination lifecycle.
- Preserve existing local Branch, Working Tree, History, Stash, Changes-pane, browser, config, persistence, action-registry, and remote/SSH behavior.
- Ensure no new source/resource file is omitted from SwiftPM or Xcode target membership.
- Record completion only after the full required automated matrix and debug build pass. Mark only `git-changes.09` complete; do not modify catalog content or downstream task state.
- Record user-owned manual acceptance separately from automated proof and do not claim real account/provider behavior without user verification.

**Required Evidence:**

- Run every focused SwiftPM suite introduced in Tasks 1–6, then:

```sh
just swiftpm-test
```

- Run focused Xcode selectors in their owning schemes, including Git-panel projection, GitHub runtime terminate/relaunch restoration, browser routing, Activity/trace privacy, remote exclusion, native modal interaction, and termination. Confirm each executes a nonzero test count.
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
- Run scoped safety scans over production/test/config paths, not specs/plans:

```sh
test -z "$(rg -l 'ibudo-remote|remote-helpers|SSHRemote' Ibudo/GitHub IbudoServices/GitHub IbudoStorage/GitHub IbudoCommands/GitHub 2>/dev/null)"
test -z "$(rg -n -- '--show-token|--admin|--force|GH_REPO|context\.repo_path' Ibudo/GitHub IbudoServices/GitHub IbudoStorage/GitHub IbudoCommands/GitHub IbudoAppShell/Git Ibudo/Git/GitHistoryStashTracePrivacy.swift 2>/dev/null)"
test "$(shasum -a 256 docs/specs/2026-07-30-ibudo-git-changes-09-design.md | awk '{print $1}')" = "9f6f6b0922fc86e913b4bd5e662630169fbf38bc9eb565e659500ae71e1e8623"
git diff -- docs/specs/2026-06-02-ibudo-task-catalog.md
```

- Inspect any expected privacy-test references separately rather than weakening the production scan.
- Add completion evidence mapping every catalog criterion and Done Boundary item to concrete tests/runtime checks, including the focused unresolved-record storage/coordinator suites and runtime terminate/relaunch selector with zero-network startup and restored-operation-first Sync assertions.

**Implementation Guidance:**

- If full-suite failures are unrelated, capture independent focused `.09` evidence and report the baseline failure; do not edit unrelated tests to force green.
- Keep the approved spec checksum stable throughout implementation because the source spec is currently untracked and ordinary Git diff cannot protect it.
- Update the tracker and completion record only after implementation verification, not during intermediate tasks.

**Allowed Freedom:**

- Add focused test-support files and fixture JSON grouped by owning module.
- Adjust selectors to actual class/suite names after `just generate`, while preserving the stated behavior coverage.

**Do Not Change:**

- Do not commit, branch, push, open a PR, or publish without explicit user instruction.
- Do not change the source spec, task catalog, unrelated tracker rows, ADRs, renderer assets, remote helpers, or unrelated tests.
- Do not add live GitHub acceptance to the maintained automated suite.

**Replan If:**

- Any required target cannot be tested in the documented SwiftPM/component/integration layer without changing its host dependency.
- Full verification exposes a specification contradiction, cross-module dependency violation, privacy leak, or unresolved `.08` regression.

## Final Verification Checklist

- [ ] The followed local repository resolves to exact host plus `owner/name` through non-interactive structured `gh`; missing, ambiguous, pre-resolution auth, exact-host auth, unsupported, and ready states remain distinct.
- [ ] Repository-scoped commands with repository selection pass exact `--repo`; `gh api` passes exact `--hostname` and a literal safely encoded owner/repository/ref endpoint with no ambient placeholder or `GH_REPO`.
- [ ] Opening/focusing/retargeting the Git panel and local watcher refresh start no GitHub network work.
- [ ] Current-branch PR state is bound to exact local full ref/HEAD and shows number, title, state/draft, base/head, mergeability, overall checks, and compact counts when available.
- [ ] Check aggregation preserves failure dominance, pending/unknown/cancelled/skipping precedence, distinct no-checks, `cancel` mapping, and no unknown-to-passing collapse.
- [ ] Open/Closed/Merged/All list states are independent last-known-good queries, Open is initial, and no list exceeds 30 rows.
- [ ] Empty, loading, stale-retained, failed, missing-`gh`, auth, ambiguous, detached, no-current-PR, active, and unresolved states use distinct behavior.
- [ ] Cache keys include exact repository/query identity and current-branch head identity; version, TTL, expiry, corruption, and repository separation are verified without a schema migration.
- [ ] Repo and branch A-to-B-to-A late results are rejected by context/query generations even when visible identity repeats.
- [ ] Create captures title/body/base/draft/head and exact consequence; body uses stdin only and is absent from temp files, cache, traces, Activity, and argv summaries.
- [ ] Create never guesses `origin`, creates forks/remotes/upstreams, or pushes without explicit consequence.
- [ ] Behind/diverged, unsupported head owner, live server/local mismatch, no-upstream equal/absent/different head, configured-upstream equal/ahead states follow the exact publish matrix.
- [ ] Push/publish uses the local Git queue and post-push live equality; partial push success is preserved and reported.
- [ ] Open PR validates exact-host HTTP(S) and follows TOML-backed system/embedded destination through existing browser contracts.
- [ ] Checkout uses exact PR/repository, dirty-only one-use confirmation, final preflight inside the local queue, no input wait while queued, no force flags, and local/GitHub refresh after command-started outcomes.
- [ ] Close always confirms exact open PR and passes neither a comment nor branch deletion.
- [ ] Ordinary Merge filters/selects allowed methods, binds exact head, passes `--match-head-commit`, and never passes `--admin`.
- [ ] Queue-required Merge binds exact queue-configured method/capability/status/consequence and passes no user strategy flag.
- [ ] Every started Create/Close/Merge result is classified from authoritative exact server truth as applied, not applied, or unresolved, never from exit status alone.
- [ ] A minimal versioned unresolved record in the existing `github_cache` seam survives process/view termination and app relaunch, restores same-repository Create/Close/Merge exclusion without network, reconciles the exact operation before ordinary Sync work, and is removed only after authoritative applied/not-applied classification.
- [ ] Immediate Merge cleanup defaults off, runs Switch → non-force local delete → fork-safe remote delete only after applied immediate merge, stops at first failure, and never rolls back.
- [ ] Scheduled/queued/unresolved Merge performs no cleanup.
- [ ] Pending/unresolved/classified operations reproject to matching tabs/windows and do not depend on originating view lifetime.
- [ ] All eight `github.*` actions dispatch through the registry with opaque targets; presentation actions start no process or mutation Activity Event.
- [ ] Command palette exposes only captured current-PR actions; Root Search receives no PR rows; Local Control rejects all `github.*`.
- [ ] One bounded `.github` Activity Event represents one user-visible operation; internal subprocesses do not flood Activity.
- [ ] GitHub traces/Activity omit repo root, remote URL, private `owner/name`, login/token/scopes, title/body, raw args/output, browser query/fragment, and worktree paths.
- [ ] Every `github.*` dispatch span omits `context.repo_path`.
- [ ] Remote/SSH contexts start no local GitHub read, mutation, queue, modal, or browser workflow.
- [ ] Existing local Git, branch, History/Stash, Changes-pane, browser, config, persistence, action, and remote-privacy behavior remains passing.
- [ ] No reviews/comments/files/check logs, general sync, force/admin, worktree, provider abstraction, pagination/search, Local Control, or polling entered scope.
- [ ] Focused and full SwiftPM, unit, component, and integration commands pass; every focused Xcode selector executes nonzero tests.
- [ ] `IbudoDebug.app` builds, `git diff --check` passes, and repository-wide SwiftLint `file_length` exits with no error-level findings.
- [ ] Manual PR-section density, wording, keyboard/pointer flow, real `gh`/GitHub failure behavior, and system/embedded browser acceptance remain user-owned.

## Completion Evidence Map

| Catalog criterion | Completion evidence |
| --- | --- |
| `gh` authentication failure is handled clearly. | Missing/unresolved/ambiguous/auth/ready parser and runtime-state tests, known/unknown-host recovery tests, non-interactive command evidence, retained-data failure projection, and user-owned real-auth acceptance. |
| Current branch PR metadata is shown when available. | Branch/HEAD-bound current-query tests, exact repository/number row identity, deleted-fork summary tests, check aggregation tests, Git-panel projection tests, and stale-result rejection. |
| Create PR supports title, body, base, draft, and push/publish as needed. | Native form tests, full live-head/upstream matrix, stdin-body/argv privacy evidence, local queue/post-push equality tests, partial outcome tests, and applied/not-applied/unresolved readback. |
| Merge/close/checkout confirm when high consequence. | Always-confirm Close/Merge, dirty-only Checkout confirmation, one-use exact target/authority bindings, inside-queue Checkout preflight, exact-base Merge authority, started-mutation reconciliation, and cleanup suppression/ordering tests. |
| PR review comments are not modeled. | Scoped source/action/UI scans and absence of review/comment/file/check-log contracts, actions, stores, panes, and composer integration. |

Completion does not include PR review/comments/approvals, remote diff panes, check detail/reruns, general Git sync, force/admin workflows, worktrees, provider abstraction, pagination/search, Local Control, or idle GitHub polling.
