# Ibudo Git Changes 03 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Build the first operational compact Git sidebar for the focused local repository, including snapshot-backed buckets, file-level stage/unstage, commit of staged content, inline feedback, and durable Git failure events.

**Architecture:** Keep `.02` focused local repository resolution as the authority for repo identity, source pane provenance, and remote-unavailable states. Add Git mutations in `IbudoServices` behind `GitOperationQueue`, dispatch them through `IbudoCommands`, coordinate snapshot refresh and pending state in the app runtime, and render a compact SwiftUI sidebar from typed panel models.

**Tech Stack:** Swift 6, SwiftUI, `IbudoCore`, `IbudoServices`, `IbudoCommands`, `IbudoStorage`, SwiftPM tests, Xcode component tests, XcodeGen `project.yml`, Ibudo `just` recipes.

**Source Spec:** `docs/specs/2026-07-09-ibudo-git-changes-03-design.md`

---

## Repo Reconciliation

- Verified: `docs/specs/2026-06-02-ibudo-task-catalog.md` defines `git-changes.03` as the compact Git sidebar with repo header, branch/sync, staged/unstaged/untracked buckets, commit box, history preview, stashes, PR entry points, file-level stage/unstage through the Git operation queue, commit availability, and command failure feedback.
- Verified: `docs/specs/2026-06-02-ibudo-task-completion.md` marks `git-changes.01` and `git-changes.02` complete, while `git-changes.03` is not started.
- Verified: older Git/Changes contract docs use earlier task numbering for some Git sidebar and Changes pane responsibilities. This plan follows the dated `.03` source spec and current catalog/tracker boundary.
- Verified: `IbudoCore/Git/GitContracts.swift` already owns `GitRepositorySnapshot`, `GitWorkingTreeSnapshot`, `GitChangedFile`, `GitStatusBucket`, `GitOperationFamily.stage`, `GitOperationFamily.unstage`, `GitOperationFamily.commit`, `GitOperationRequest`, `GitOperationCompletion`, `GitPendingOperation`, and `GitContractError`.
- Verified: `IbudoCore/Git/GitFocusedRepoContracts.swift` already owns focused repo state, unavailable reasons, `GitFocusedRepoContext`, `GitFocusedRepoPanelState`, and typed `ChangesPaneContext`.
- Verified: `IbudoServices/Git/GitRepositoryRefreshService.swift` reads status, recent history, and stashes through `GitCommandRunning`, then updates `GitRepositoryStore`.
- Verified: `IbudoServices/Git/GitOperationQueue.swift` serializes operations by canonical repo root, records pending operations in `GitRepositoryStore` when attached, clears pending state after success or failure, and returns requested refresh domains.
- Verified: `IbudoServices/Git/GitCommandRunner.swift` executes Git as argument arrays with `git -C <repoRoot>`, disabled color/pager/external diff, bounded stdout/stderr, `GIT_TERMINAL_PROMPT=0`, and redacted command summaries.
- Verified: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift` and `Ibudo/Git/GitFocusedRepoRuntimeStore.swift` resolve the selected tab's last focused local terminal repo, but do not yet maintain sidebar snapshot, selected file, commit draft, row pending state, or mutation results.
- Verified: `Ibudo/RuntimeLaunchBootstrap.swift` enriches `ActionContextSnapshot.repo` from the focused Git context and snapshot flags when a matching resolved context exists.
- Verified negative evidence: `IbudoCommands/Git/GitActionHandlers.swift` currently dispatches only `git.open_changes`; `IbudoCommands/BuiltInActions.swift` currently keeps `git.commit` and `git.discard_selected` unavailable at runtime.
- Verified: `IbudoAppShell/Git/GitPanelModels.swift` and `IbudoAppShell/Git/GitPanelView.swift` currently render the narrow `.02` Git panel with repo metadata and Open Changes only.
- Verified: `ActivityEventDraft` supports category `.git`, scoped repo/panel context, action IDs, diagnostic codes, status, severity, attention state, and bounded metadata without a new storage schema.
- Verified: `Package.swift` has directory-based SwiftPM test membership for `IbudoServicesSwiftPMTests`, `IbudoCommandsSwiftPMTests`, and other pure targets.
- Verified: `project.yml` explicitly lists Xcode component tests; new `IbudoTests` component test files must be added there. Existing `RuntimeLaunchBootstrapGitContextTests.swift` and `GitPanelViewTests.swift` are already in the component target.

## Local Command Policy

- Do not commit unless the user explicitly requests it.
- Put pure service, command, and contract tests under `SwiftPMTests/<TargetName>SwiftPMTests/`.
- Run SwiftPM checks with focused selectors such as `swift test --filter IbudoServicesSwiftPMTests.GitRepositoryMutationServiceSwiftPMTests`.
- A SwiftPM command that exits successfully while running zero tests is failing evidence and must not be accepted.
- Run Xcode checks through `just focused-test <scheme> <test-selector>` so the shared DerivedData path, serial settings, and `-enableCodeCoverage NO` are used.
- Run `just generate` after changing `project.yml`.
- Rebuild the debug app with `just build-debug-app` before handoff.
- Use test-owned temporary Git repositories and remove them in teardown.
- Do not put reusable build state or lasting test artifacts in `/private/tmp`.

## File / Ownership Map

- Create: `IbudoServices/Git/GitRepositoryMutationService.swift`
  Owns file-level stage, file-level unstage, and normal commit execution through `GitOperationQueue` and `GitCommandRunning`.
- Modify: `IbudoServices/Git/GitErrorClassifier.swift`
  Owns structured Git command failure classification only if existing helpers cannot represent mutation failures with stable diagnostic codes.
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryMutationServiceSwiftPMTests.swift`
  Proves real temporary repo mutation behavior, refresh-domain requests, path validation, and structured failures.
- Modify: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryRefreshServiceSwiftPMTests.swift`
  Extends real-repo status coverage only for bucket cases not already covered by parser tests.
- Modify: `SwiftPMTests/IbudoServicesSwiftPMTests/GitParserSwiftPMTests.swift`
  Covers status bucket parser cases that are brittle to create with real repositories.
- Modify: `IbudoCommands/Git/GitActionHandlers.swift`
  Owns `.03` Git action availability and dispatch seams for refresh, stage file, unstage file, commit, and existing open Changes.
- Modify: `IbudoCommands/BuiltInActions.swift`
  Owns stable action descriptors, payload schemas, side effects, confirmation policy, and activity flags.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/GitActionSwiftPMTests.swift`
  Proves descriptors, availability, payload validation, and default unavailable runtime behavior.
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
  Owns per-tab sidebar state, snapshot refresh generation, selected file, expanded buckets, commit draft, pending row operations, last inline failure, stale-result rejection, and trace emission.
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`
  Owns dependency injection for refresh and mutation services, per-tab model lookup, tab cleanup, and selected-tab reconciliation.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Owns runtime wiring, command handlers, `ActionContextSnapshot.repo` enrichment, activity event appends, file-targeted Changes pane opening, and refresh scheduling.
- Test: `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift`
  Proves runtime retargeting, snapshot refresh, mutations, commit draft behavior, stale-result rejection, activity events, and action-context flags.
- Modify: `IbudoAppShell/Git/GitPanelModels.swift`
  Owns compact sidebar presentation mapping from runtime state to rows, buckets, actions, commit readiness, history/stash previews, pending state, and inline failures.
- Modify: `IbudoAppShell/Git/GitPanelView.swift`
  Owns SwiftUI rendering and dispatch of `.03` Git panel controls.
- Test: `IbudoTests/GitPanelViewTests.swift`
  Proves rendered model content, clean/unavailable states, action IDs, disabled unavailable PR entry point, pending rows, and excluded workflow absence.
- Modify: `project.yml`
  Only if new Xcode component test files are created instead of extending existing test files.
- No change expected: `Package.swift`
  SwiftPM test membership is directory-based unless a new target is introduced, which this plan does not require.

Preferred file names above are ownership boundaries. Adapt names to existing conventions if a smaller diff preserves the same module direction: pure contracts in `IbudoCore`, Git process/service behavior in `IbudoServices`, descriptors in `IbudoCommands`, app runtime coordination in `Ibudo`, and SwiftUI in `IbudoAppShell`.

## Explicit Non-Goals

- Do not implement full Changes pane rendering, reusable diff renderer host, hunk staging, line staging, diff parsing payloads, binary diff rendering, or patch safety.
- Do not implement file watching, `.git` watching, automatic polling, coalesced background refresh, or large-repo hardening.
- Do not implement fetch, pull, push, publish, force push, remote sync mutations, or remote Git over SSH.
- Do not implement branch switch/create/delete/rename, remote branch checkout, commit amend, amend no-edit, stash create/apply/pop/drop, stash diffs, or stash branch workflows.
- Do not implement discard, restore working tree, clean/trash untracked files, checkout-file restore, reset-worktree, or destructive bulk actions.
- Do not implement GitHub service calls, `gh` calls, PR list/create/open/checkout/close/merge, or PR review surfaces.
- Do not add a durable Git/GitHub cache schema or public CLI/helper behavior.
- Do not persist raw Git output, patches, secrets, environment values, or unbounded path text in traces or activity events.

## Task 1: Git Mutation Service

**Goal:** `IbudoServices` exposes typed file-level stage, file-level unstage, and normal commit operations that run through `GitOperationQueue` and return refresh-domain intent.

**Files / Ownership:**

- Create: `IbudoServices/Git/GitRepositoryMutationService.swift`
- Modify: `IbudoServices/Git/GitErrorClassifier.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryMutationServiceSwiftPMTests.swift`
- Modify: `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryRefreshServiceSwiftPMTests.swift`
- Modify: `SwiftPMTests/IbudoServicesSwiftPMTests/GitParserSwiftPMTests.swift`

**Contract Delta:**

- Add a service, preferred name `GitRepositoryMutationService`, with adaptable method names for:
  - stage one snapshot file row identified by its repo-relative row path;
  - unstage one snapshot file row identified by its repo-relative row path;
  - commit exactly the currently staged index with a required message.
- Every mutation uses a `GitOperationRequest` with the canonical repo root and operation family `.stage`, `.unstage`, or `.commit`, and is enqueued through `GitOperationQueue`.
- Stage/unstage requests do not accept caller-supplied command pathspecs. They carry the current snapshot row, and the service derives validated literal Git pathspecs from that row.
- For normal rows, stage/unstage derive one pathspec from `path`. For renamed rows, derive and validate both `oldPath` and `path` where Git needs both sides so the full rename index state is staged or unstaged together.
- File-level stage/unstage must invoke Git with the global `--literal-pathspecs` option before the subcommand. Do not rely on shell escaping, glob escaping, or caller-supplied quoting to make wildcard or magic path characters safe.
- The service validates repo root and every derived file path before enqueueing:
  - repo root must be canonicalizable and absolute;
  - file path must be non-empty, repo-relative, not contain NUL, and not escape through `..`;
  - commit message must be non-empty after trimming whitespace.
- Exact Git arguments are part of the contract:

```text
stage file:   ["--literal-pathspecs", "add", "--", <validated-pathspec>...]
unstage file: ["--literal-pathspecs", "reset", "--", <validated-pathspec>...]
commit:       ["commit", "--message", <trimmed-message>]
```

- The command runner still supplies `git -C <repoRoot>` before these arguments, disabled pager/color/external diff, bounded output, and non-prompting environment.
- Stage success returns refresh domains `{status}`.
- Unstage success returns refresh domains `{status}`.
- Commit success returns refresh domains `{branch, status, history}`.
- Mutation failures throw `GitContractError` with operation family, repo root, retry suitability, redacted command summary, and stable diagnostic code.
- No mutation service method stages files implicitly during commit, allows an empty commit message, discards working tree content, creates stashes, changes branches, or contacts a remote.

**Required Evidence:**

- Add focused tests first; before implementation the new mutation test selector should fail because the service does not exist.
- After implementation:

```sh
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryMutationServiceSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryRefreshServiceSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitParserSwiftPMTests
```

- Tests must prove:
  - stage updates index state for tracked and untracked files;
  - unstage removes index state while preserving working tree content for staged tracked, untracked, deleted, and partially staged files;
  - stage and unstage renamed rows derive both `oldPath` and `path` pathspecs where needed, clear the full rename index state, do not leave one side staged or unstaged, and preserve working tree content;
  - stage and unstage filenames with wildcard or magic pathspec characters such as `a*b.txt`, `a?b.txt`, and `:(literal)x` mutate only the selected snapshot row;
  - commit creates a commit from exactly staged content and leaves unstaged content untouched;
  - empty commit message is blocked before `GitCommandRunning` is called;
  - absolute, empty, NUL-containing, and escaping file paths are blocked before `GitCommandRunning` is called;
  - queue pending state appears while an operation is running and clears after success or failure;
  - structured command failures preserve repo/action scope and do not expose raw stdout, stderr, patches, or secrets;
  - staged, unstaged, untracked, renamed, deleted, partially staged, and conflicted bucket inputs remain distinguishable. Use real temporary repositories where practical and parser fixtures for conflict cases that would make the test brittle.

**Implementation Guidance:**

- Reuse `GitCommandRequest` and `GitCommandRunning`; do not create a second process runner.
- Prefer one mutation service instance wired with the shared `GitRepositoryStore` and `GitOperationQueue`.
- Use `GitErrorClassifier` helpers for process, timeout, cancellation, and exit-code failures. Add only narrow mutation-specific helpers if existing helpers cannot express stable codes.
- Keep rollback out of this task. If a Git command fails, report the structured failure and let the runtime preserve the last safe snapshot.
- Keep file-level stage/unstage only. Do not add hunk, line, or patch payloads while adding rename pathspec handling.

**Allowed Freedom:**

- The service may expose separate request structs for stage, unstage, and commit if that keeps validation explicit.
- Refresh-domain mapping may include `.cache` if the existing store model requires it, but it must not broaden into watchers or remote sync.

**Do Not Change:**

- Do not alter status parsing semantics unrelated to `.03` bucket evidence.
- Do not modify `GitOperationQueue` FIFO semantics except for narrowly required metadata needed by mutation tests.
- Do not add destructive Git commands.

**Replan If:**

- A supported system Git does not honor `git reset -- <path>` as a file-level index-only operation. Stop before changing commands, keep unstage non-destructive and file-level, and prove any replacement preserves working tree content for staged tracked, untracked, deleted, and partially staged files.
- Commit signing or hook execution requires an interactive prompt in normal Git configuration. Keep the current command non-interactive and surface the failure; do not bypass user Git config.
- Real repository setup for a bucket class becomes flaky. Move that bucket to parser fixtures and keep real-repo coverage for practical mutation behavior.

## Task 2: Git Action Descriptors And Dispatch

**Goal:** The command registry exposes `.03` Git actions with stable descriptors, payload schemas, availability checks, and runtime-backed handlers.

**Files / Ownership:**

- Modify: `IbudoCommands/Git/GitActionHandlers.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/GitActionSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests.swift`

**Contract Delta:**

- Add or activate descriptors for:
  - `git.refresh`
  - `git.stage_file`
  - `git.unstage_file`
  - `git.commit`
  - existing `git.open_changes`
- Keep `git.discard_selected` unavailable; it remains outside this spec.
- Payload schemas:
  - `git.stage_file`: required string `path` identifying a row in the latest safe snapshot;
  - `git.unstage_file`: required string `path` identifying a row in the latest safe snapshot;
  - `git.commit`: required string `message` unless the runtime-owned draft is explicitly passed through a validated internal dispatch path.
- Side effects:
  - `git.refresh` reads external Git state and mutates sidebar/runtime state only. Because `ActionSideEffects` has no read-external-only flag, it must not use `.mutatesExternalState`; use no side-effect flag unless existing registry convention requires `.mutatesSession`.
  - `git.refresh`, `git.stage_file`, `git.unstage_file`, and `git.commit` record activity on user-triggered failure.
  - `git.stage_file`, `git.unstage_file`, and `git.commit` use `.mutatesExternalState`.
- Availability:
  - refresh requires a resolved local repo context;
  - stage and unstage require a resolved local repo context and a non-empty snapshot row path payload;
  - commit requires a resolved local repo context, latest safe snapshot with staged changes, and a non-empty trimmed message;
  - SSH/remote, no-terminal, no-local-cwd, no-repo, stale selection, missing path, empty message, and missing staged changes return stable diagnostic codes.
- Dispatch revalidates availability on the main actor before invoking runtime handlers.
- Default built-ins without a runtime keep `.03` Git actions unavailable with `missing_git_runtime` after payload and context checks pass.

**Required Evidence:**

- Before implementation, updated `GitActionSwiftPMTests` should fail because the new descriptors and handlers are absent or unavailable.
- After implementation:

```sh
swift test --filter IbudoCommandsSwiftPMTests.GitActionSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.BuiltInActionCatalogSwiftPMTests
```

- Tests must assert action IDs, titles, `.git` category, `.gitPanel` context, side effects, payload schemas, confirmation policy, records-activity flags, default unavailable runtime behavior, and availability diagnostics for missing repo, missing path, missing staged changes, and empty commit message.
- Tests must assert excluded destructive and line-level workflows are absent or unavailable: `git.stage_line`, `git.unstage_line`, `git.discard_selected`, `git.restore_file`, `git.clean`, and `git.checkout_file` must not gain runnable handlers.

**Implementation Guidance:**

- Follow the current `GitActionHandlers` pattern and expand it with typed closures for refresh, stage file, unstage file, and commit.
- Keep payload parsing in `IbudoCommands`; keep snapshot row lookup and action validity checks in runtime because runtime owns the latest safe snapshot, then pass the current row to the mutation service for pathspec derivation.
- Do not make `git.commit` stage files, infer messages, or prompt for text.

**Allowed Freedom:**

- If passing the commit draft as action payload creates unnecessary churn, the runtime may dispatch a validated internal request that supplies the draft before reaching the handler. The final descriptor must still make message requirement testable.

**Do Not Change:**

- Do not add branch, stash, remote, GitHub, hunk, discard, amend, or diff-renderer action handlers.
- Do not add destructive confirmations other than preserving the existing unavailable `git.discard_selected` descriptor.

**Replan If:**

- The action dispatcher cannot express payload-dependent availability without broad API changes. Replan around a narrow runtime pre-dispatch validation path and keep descriptor tests explicit.

## Task 3: Sidebar Runtime State And Snapshot Coordination

**Goal:** The per-tab Git runtime holds the `.03` sidebar state, refreshes snapshots for the focused repo, coordinates queued mutations, rejects stale results, and keeps action context flags truthful.

**Files / Ownership:**

- Modify: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
- Modify: `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift`
- Modify: `project.yml` only if new component test files are created

**Contract Delta:**

- Extend the existing focused Git runtime instead of adding a competing repo resolver.
- Preferred runtime shape; adapt names to existing conventions:

```text
GitSidebarUIState
  selectedFilePath
  expandedBuckets
  commitMessage
  pendingRowOperations
  lastInlineFailure
```

- A resolved local repo context triggers snapshot refresh through `GitRepositoryRefreshService`.
- Manual refresh is user-triggered through `git.refresh` and does not introduce polling or watchers.
- Retargeting rules:
  - different repo identity clears selected file, inline failure, and pending row state;
  - same repo identity preserves expanded buckets and commit draft;
  - switching workspace tabs shows that tab's own sidebar state;
  - non-terminal focus does not retarget away from the selected tab's last focused terminal-like repo;
  - SSH/remote contexts remain unavailable and do not call local Git.
- Snapshot refresh results carry repo root, request ID, context generation, workspace ID, tab ID, source pane ID, and panel mode.
- Stale refresh and stale operation results are discarded and traced without changing the current safe snapshot.
- Stage/unstage runtime preflight:
  - requires a matching resolved local repo context;
  - requires the payload path to resolve to one row in the latest safe snapshot;
  - requires the row's current bucket/state to permit the requested action;
  - passes the current snapshot row to the mutation service instead of trusting caller-supplied pathspecs;
  - marks the affected row pending until the queued operation and targeted status refresh settle.
- Commit runtime preflight:
  - requires a matching resolved local repo context;
  - requires staged changes in the latest safe snapshot;
  - requires a non-empty trimmed commit message;
  - never stages files implicitly.
- On stage/unstage success, refresh status and update `ActionContextSnapshot.repo` staged/unstaged flags from the latest safe snapshot.
- On commit success, clear the commit draft for that repo/tab and refresh branch, status, and recent history.
- On mutation failure, preserve the last safe snapshot, clear only the relevant pending marker, keep the commit draft for commit failures, set inline failure state, and append the activity event defined in Task 4.
- Opening a changed file row or Open Changes focuses/creates the captured Changes pane for the repo. File-row opening may set `ChangesPaneContext.selectedFile`; it must not render diffs in `.03`.

**Required Evidence:**

- Before implementation, add or update component tests so they fail on missing snapshot-backed state and mutation handlers.
- After implementation:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
```

- Tests must prove:
  - focused local terminal repo still resolves through `.02` behavior;
  - non-terminal focus does not retarget;
  - SSH/remote context performs no local refresh or mutation;
  - snapshot refresh populates repo snapshot and action-context staged/unstaged flags;
  - manual refresh updates the snapshot without polling;
  - stage and unstage dispatch through `GitOperationQueue`, set pending row state, refresh status, and clear pending state;
  - stage and unstage of renamed rows use the current snapshot row with both `oldPath` and `path` where needed, preserve working tree content, and do not leave one side staged or unstaged;
  - stage and unstage of rows whose paths contain wildcard or magic pathspec characters mutate only the selected snapshot row;
  - commit is blocked without staged changes or message, commits staged content when valid, clears draft only on success, and refreshes branch/status/history;
  - stale refresh and stale operation results are discarded;
  - selected file retargeting to Changes pane preserves captured repo identity.

**Implementation Guidance:**

- Keep using `GitFocusedRepoRuntimeStore.reconcileSelectedTab(context:liveTabIDs:)` as the selected-tab entrypoint.
- Inject refresh and mutation dependencies for tests instead of shelling out from component tests.
- Update `gitRepoActionContext(for:matching:)` only from matching focused repo state and latest safe snapshot.
- Keep pending state keyed by repo root, operation family, and snapshot row identity for row operations; include rename source and destination paths when required to avoid clearing the wrong side.

**Allowed Freedom:**

- Runtime state may remain in `GitFocusedRepoRuntimeModel` or be split into a small helper type if that lowers complexity.
- Partially staged files may appear in both staged and unstaged buckets, or as a dedicated mixed state, if tests prove they are not collapsed into one misleading row.

**Do Not Change:**

- Do not inspect raw terminal text, tmux internals, nvim provider internals, or SSH provider internals directly.
- Do not add file watchers, automatic polling, remote Git, branch mutations, stash mutations, PR calls, hunk staging, or destructive discard.

**Replan If:**

- Snapshot refresh inside selected-tab reconciliation causes repeated process execution or main-actor stalls. Move refresh to explicit task scheduling while keeping the same state contract.
- Runtime cannot reliably identify stale mutation results with existing context generation. Add a narrow generation token rather than weakening stale rejection.

## Task 4: Feedback, Activity Events, And Runtime Traces

**Goal:** User-triggered `.03` Git failures are visible in the sidebar, durable in the activity log, and traceable without persisting sensitive or unbounded Git output.

**Files / Ownership:**

- Modify: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `IbudoAppShell/Git/GitPanelModels.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift`
- Test: `IbudoTests/GitPanelViewTests.swift`

**Contract Delta:**

- Inline feedback names the failed action and gives a concise recovery path.
- Activity events use:

```text
git.refresh.failed
git.stage_file.failed
git.unstage_file.failed
git.commit.failed
```

- Activity event fields include category `.git`, action ID, repo path, workspace ID, workspace tab ID, source pane ID, panel scope, diagnostic code, severity, status, attention state, and bounded metadata.
- Raw Git output, full patches, secrets, environment values, and unbounded path text are not persisted.
- Availability rejections for no repo, no staged changes, empty message, remote-unavailable context, stale file selection, and missing selected file use stable diagnostic codes.
- Background no-repo and remote-unavailable states remain panel state and runtime traces unless a user action fails.
- Runtime traces cover:

```text
git.sidebar.refresh_requested
git.sidebar.snapshot_refreshed
git.sidebar.stale_result_discarded
git.stage_file.requested
git.stage_file.succeeded
git.stage_file.failed
git.unstage_file.requested
git.unstage_file.succeeded
git.unstage_file.failed
git.commit.requested
git.commit.succeeded
git.commit.failed
```

Exact trace names may adapt if the repo already has a stronger naming convention, but tests must assert separate trace evidence for manual refresh, stage, unstage, commit, stale rejection, and panel snapshot refresh.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
```

- Tests must assert failed refresh, stage, unstage, and commit append activity events with `.git` category and redacted bounded metadata.
- Tests must assert inline failure state preserves the previous safe snapshot.
- Tests must assert trace sinks receive the required action and stale-result events.

**Implementation Guidance:**

- Reuse the existing `RuntimeTraceRecorder` and `ActivityEventStore` wiring from `RuntimeLaunchBootstrap`.
- Keep activity creation centralized near runtime action handling so command, repo, tab, and pane context are all available.
- Use existing redaction helpers when converting `GitContractError` into metadata.

**Allowed Freedom:**

- Inline failure may be attached to a row or to the panel as long as the model exposes the action ID, diagnostic code, user-facing summary, and recovery text.

**Do Not Change:**

- Do not add a storage migration for `.03` activity events.
- Do not persist full command summaries, stdout, stderr, patches, environment, or absolute paths beyond existing bounded context fields.

**Replan If:**

- Existing activity context cannot represent source pane plus repo scope together. Add only a narrow metadata field and keep it bounded; do not redesign activity storage.

## Task 5: Compact Git Sidebar Model And View

**Goal:** The Git right sidebar renders the `.03` operational surface from typed model state without exposing downstream workflows as runnable controls.

**Files / Ownership:**

- Modify: `IbudoAppShell/Git/GitPanelModels.swift`
- Modify: `IbudoAppShell/Git/GitPanelView.swift`
- Test: `IbudoTests/GitPanelViewTests.swift`
- Modify: `project.yml` only if new component test files are created

**Contract Delta:**

- Render a compact native Git panel with:
  - repo header and root trust signal;
  - branch, upstream, ahead/behind, and manual refresh state;
  - staged, unstaged, untracked, conflicted, renamed, deleted, and partially staged file representation derived from `GitWorkingTreeSnapshot.changedFiles`;
  - row-level stage and unstage controls where valid;
  - commit message box and commit action;
  - recent history preview from `GitRepositorySnapshot.recentHistory`;
  - stash preview/count from `GitRepositorySnapshot.stashes`;
  - required PR entry point shown as unavailable, without invoking GitHub or `gh`;
  - inline failure and pending operation states.
- Clean repositories show one concise clean state instead of repeated empty sections.
- Empty buckets are contextual and compact.
- Pending rows disable duplicate row actions and avoid flicker while queued work and targeted refresh are running.
- Commit action is enabled only when the latest safe snapshot has staged changes and the draft message is non-empty after trimming.
- The panel exposes `git.open_changes`, `git.refresh`, `git.stage_file`, `git.unstage_file`, and `git.commit` action requests only where valid.
- Opening a changed file row may request a file-targeted Changes pane. The panel does not render diffs.
- Disabled or unavailable branch/stash controls may exist only as non-runnable seams where the spec requires structure. PR entry point must be unavailable. Normal UI should not advertise unsupported workflows beyond that required unavailable PR entry point.

**Required Evidence:**

- Before implementation, update `GitPanelViewTests` so current narrow `.02` model fails.
- After implementation:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
```

- Tests must assert:
  - repo header, root, branch/sync, buckets, commit readiness, history preview, stash preview, clean state, unavailable states, pending rows, and inline failures;
  - staged rows expose unstage, unstaged/untracked rows expose stage, and invalid rows do not expose row actions;
  - partially staged files are represented without collapsing into one misleading state;
  - commit request includes the validated message path chosen in Task 2;
  - unavailable PR entry point is visible but not runnable;
  - forbidden runnable actions for diff rendering, hunk staging, line staging, destructive discard/restore/clean/checkout-file/reset-worktree actions, branch mutations, stash mutations, remote mutations, watchers, and GitHub/PR operations are absent.

**Implementation Guidance:**

- Keep `GitPanelModel` as the mapping layer between runtime state and SwiftUI.
- Follow `AppChromeStyle` and existing right-sidebar component density.
- Use stable row IDs based on bucket plus repo-relative path so pending state does not resize or reorder unexpectedly.
- Use SF Symbols or existing icon style for compact row/action buttons.

**Allowed Freedom:**

- Bucket ordering and exact label text may adapt to the existing app chrome, but tests must cover the behavioral content and action availability.

**Do Not Change:**

- Do not create a landing/help surface.
- Do not add a diff renderer, branch picker, stash mutation UI, remote sync UI, GitHub UI, or watcher controls.

**Replan If:**

- The current right-sidebar width cannot fit the required controls without overlapping text. Replan the model into denser rows or secondary row menus while preserving all required `.03` actions.

## Task 6: Integration, Project Membership, And Scope Guards

**Goal:** The `.03` implementation is buildable, generated project membership is current, and source checks prove the implementation stayed inside the spec boundary.

**Files / Ownership:**

- Modify: `project.yml` if new Xcode component tests are created.
- Generated/config: Xcode project files generated by `just generate` if `project.yml` changes.
- Test: focused SwiftPM and Xcode selectors from earlier tasks.

**Contract Delta:**

- New SwiftPM tests are picked up by directory membership.
- New Xcode component tests are listed in `project.yml` and generated before running Xcode checks.
- The debug app builds after all `.03` changes.
- Scope scans show no runnable implementation of excluded workflows.
- Existing `.02` focused repo resolution and captured Changes pane behavior remain intact.

**Required Evidence:**

```sh
just generate
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryMutationServiceSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryRefreshServiceSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitParserSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.GitActionSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.BuiltInActionCatalogSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
just build-debug-app
git diff --check
```

- Run `just generate` only when `project.yml` or generated project membership changes.
- If `docs/plans/2026-07-09-ibudo-git-changes-03.md` remains untracked during implementation closeout, also run:

```sh
git diff --no-index --check /dev/null docs/plans/2026-07-09-ibudo-git-changes-03.md
```

- Acceptance signal for this no-index whitespace check is empty output. Because this compares `/dev/null` with an untracked plan file, exit code 1 is acceptable when output is empty.
- Scope guard scan for changed tracked files and untracked production files:

```sh
guard_pattern='("git\.(fetch|pull|push|publish|branch_|stash_|amend|stage_hunk|unstage_hunk|stage_line|unstage_line|discard_selected|restore_file|clean|checkout_file)"|github\.|/usr/bin/gh|git reset( --(hard|mixed|soft|merge|keep)|$)|"reset", "--(hard|mixed|soft|merge|keep)"|"reset", "HEAD"|"reset"\]|checkout --|"checkout", "--"|clean -|"clean", "-)'
guard_failed=0

if git diff -- Ibudo IbudoCore IbudoServices IbudoCommands IbudoAppShell project.yml |
  rg -n "^\+.*${guard_pattern}"
then
  guard_failed=1
fi

while IFS= read -r -d '' file
do
  if rg -n "$guard_pattern" "$file"; then
    guard_failed=1
  fi
done < <(git ls-files -z --others --exclude-standard -- Ibudo IbudoCore IbudoServices IbudoCommands IbudoAppShell project.yml)

test "$guard_failed" -eq 0
```

Expected result: no added production line or untracked production file introduces a runnable excluded workflow. No matches pass; matches are printed by `rg` and fail the guard. The untracked scan uses `git ls-files --others --exclude-standard` and does not require staging before running the guard. Existing unavailable placeholders are acceptable only when tests prove they remain unavailable.

**Implementation Guidance:**

- Keep each task passing before moving to the next.
- Prefer extending existing `RuntimeLaunchBootstrapGitContextTests.swift` and `GitPanelViewTests.swift` to avoid unnecessary `project.yml` churn.
- If new component test files are clearer, add them to `project.yml`, run `just generate`, and include generated project changes in the implementation diff.

**Allowed Freedom:**

- Broaden focused selectors only when a change touches shared behavior.

**Do Not Change:**

- Do not mark downstream Git/Changes tasks complete.
- Do not add unrelated refactors, visual redesign, or storage migrations.

**Replan If:**

- Focused tests expose that `.02` repo resolution semantics need changes beyond snapshot/mutation coordination.
- Scope scans find new runnable excluded actions needed to satisfy a test. The test is out of scope and must be corrected or the plan must be revised.

## Final Verification

Completion requires all acceptance-critical evidence below:

```sh
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryMutationServiceSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryRefreshServiceSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitParserSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.GitActionSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.BuiltInActionCatalogSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
just build-debug-app
git diff --check
guard_pattern='("git\.(fetch|pull|push|publish|branch_|stash_|amend|stage_hunk|unstage_hunk|stage_line|unstage_line|discard_selected|restore_file|clean|checkout_file)"|github\.|/usr/bin/gh|git reset( --(hard|mixed|soft|merge|keep)|$)|"reset", "--(hard|mixed|soft|merge|keep)"|"reset", "HEAD"|"reset"\]|checkout --|"checkout", "--"|clean -|"clean", "-)'
guard_failed=0

if git diff -- Ibudo IbudoCore IbudoServices IbudoCommands IbudoAppShell project.yml |
  rg -n "^\+.*${guard_pattern}"
then
  guard_failed=1
fi

while IFS= read -r -d '' file
do
  if rg -n "$guard_pattern" "$file"; then
    guard_failed=1
  fi
done < <(git ls-files -z --others --exclude-standard -- Ibudo IbudoCore IbudoServices IbudoCommands IbudoAppShell project.yml)

test "$guard_failed" -eq 0
```

The scope scan must show no added production line or untracked production file that introduces a runnable excluded workflow; no matches pass, matches print and the final `test` exits 1. If `project.yml` changes, run `just generate` before Xcode tests. If this plan file remains untracked, run the no-index whitespace check named in Task 6 and accept empty output even if the command exits 1.

The implementation is complete only when the Git sidebar retargets from the selected tab's focused local terminal repo, unavailable states remain truthful, snapshot buckets are correct, stage/unstage run through the per-repo operation queue, commit operates only on staged content with a required message, command failures show inline feedback and activity events, stale results are rejected, and the debug app builds.
