# Ibudo Git Changes 01 Design

Date: 2026-07-06
Task: `git-changes.01: Git Service Foundation`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The catalog, completion tracker, Git/Changes contract, pane/context contract,
app module boundary, terminal-context work, command-system work, and local
reference scans answer the product questions. The remaining choices are
implementation boundaries for the first Git service slice.

This design resolves them as follows:

- Add the first real `IbudoServices` target for native service code.
- Put stable Git value contracts in `IbudoCore`.
- Keep shelling out, parsing, per-repo models, refresh identity, and mutation
  queue infrastructure in `IbudoServices`.
- Implement local Git only, through `git`, using stable machine-readable output.
- Keep sidebar UI, focused terminal retargeting, Changes panes, diff rendering,
  GitHub PR flows, watchers, and public CLI integration in later catalog tasks.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `git-changes.01`
  dependencies, exit criteria, and downstream Git tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed
  `architecture-contracts.04`, `app-shell.03`, pane/workspace, command,
  terminal-context, diagnostics, storage, and file-preview work.
- `docs/specs/2026-06-02-ibudo-git-and-changes-contract-design.md`.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md`.
- `docs/specs/2026-06-02-ibudo-app-shell-03-design.md`.
- `docs/architecture-decisions/05-command-and-action-registry.md`.
- `docs/architecture-decisions/08-git-and-changes-architecture.md`.
- `docs/architecture-decisions/26-user-managed-workspaces.md`.
- `docs/architecture-decisions/27-terminal-tool-context-and-capabilities.md`.
- `docs/architecture-decisions/28-tool-pane-navigation-and-local-integration-endpoint.md`.
- Current code around `ActionContextSnapshot`, `RepoActionContext`,
  `BuiltInActions`, `WorkspaceTabActionContextProjection`,
  `TerminalContextResolver`, right-sidebar descriptors, diagnostics trace
  recorders, and the tmux process-runner pattern.
- Local references under
  `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}` for repo-scoped Git
  service patterns, stable parsing, per-repo cache identity, and UI boundaries.

## Decision

Implement `git-changes.01` as a local Git service/model foundation.

The app should gain a native, repo-scoped service layer that can:

```text
local path
  -> GitRepositoryResolver
     -> canonical local repo root or structured unavailable state
     -> GitRepositoryStore repo model
        -> branch snapshot
        -> working tree snapshot
        -> recent history snapshot
        -> stash snapshot
        -> in-memory cache/freshness state
        -> per-repo mutation queue
```

Views, panels, command handlers, and future renderers must not parse Git output
or run Git commands directly. They consume typed repo snapshots and dispatch
typed operations through the service layer.

For `.01`, consumers are mostly tests and future task seams. `git-changes.02`
will connect resolved terminal cwd to repo resolution. `git-changes.03` will
populate the Git sidebar and action context from these models.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Create `IbudoServices` now with `IbudoCore` Git contracts | Selected | This is the first real service-specific task, matches `app-shell.03`, keeps Git below views, and gives later panels one foundation. |
| Keep Git service code inside `Ibudo` runtime bootstrap | Rejected | It would repeat the pre-module-boundary problem and make parser/model tests depend on app assembly. |
| Build Git sidebar, repo follow mode, and service together | Rejected | That crosses into `git-changes.02` and `.03`, hides service correctness behind UI, and expands UX scope. |
| Start with SQLite-backed Git caches | Rejected for `.01` | The contract allows derived caches in SQLite, but `.01` can satisfy cache ownership with in-memory freshness state. Durable Git cache schema can wait for a user-facing cache need. |

## Scope

Included:

- Create `IbudoServices` in `Package.swift`, `project.yml`, and source layout.
- Add `IbudoServicesSwiftPMTests`.
- Add `IbudoCore` Git contracts for repository identity, branch state, working
  tree files, status buckets, history entries, stash entries, cache freshness,
  request identity, operation IDs, operation families, and structured errors.
- Add a local Git command runner boundary that runs commands with explicit repo
  scope.
- Add repo root resolution from absolute local paths.
- Add structured parsing for status, branch/upstream/ahead-behind, recent
  history, and stash list.
- Add a repo model store keyed by canonical repo root.
- Add refresh generation and stale-result rejection.
- Add a per-repo mutation queue abstraction with pending operation state.
- Add in-memory cache state for last known good snapshots and refresh metadata.
- Classify Git failures into stable domain errors.
- Reuse diagnostics redaction and external-operation trace categories for Git.
- Prove behavior with focused SwiftPM tests and real temporary Git repositories.

Excluded:

- Git right-sidebar UI.
- Focused terminal cwd to repo follow behavior.
- Populating `ActionContextSnapshot.repo` from live Git state.
- Git action dispatch handlers for commit, discard, stage, unstage, stash,
  branch, fetch, pull, push, or PR operations.
- Changes pane creation, captured Changes pane restore, and pane rendering.
- Diff parser and diff renderer host.
- Hunk-level or line-level staging.
- Filesystem watching and automatic refresh coordination.
- Durable SQLite Git/GitHub caches.
- `gh`/GitHub service implementation.
- Remote Git over SSH or any inference from terminal text.
- Public `ibudo` CLI commands.

## Module Boundary

| Area | Responsibility |
| --- | --- |
| `IbudoCore` | Pure Git contracts: IDs, snapshots, buckets, operation metadata, cache metadata, and errors. |
| `IbudoServices` | Git process runner, command construction, parsing, repository resolver, repo model store, refresh coordinator, operation queue. |
| `IbudoDiagnostics` | Existing trace/redaction helpers for external Git operations. |
| `IbudoCommands` | No runtime Git dispatch change in `.01`; existing action descriptors may continue to report missing Git runtime. |
| `IbudoPaneRuntime` | No ownership change; terminal-context consumers remain downstream. |
| `Ibudo` | Only app/package wiring needed to compile the new target. No Git UI wiring in `.01`. |

`IbudoServices` may depend on `IbudoCore`, `IbudoDiagnostics`, and Foundation.
It must not depend on SwiftUI, AppKit, WebKit, storage, pane runtime, command
registry, or terminal runtime.

## Git Contracts

Core values should be stable and renderer/UI-neutral:

```text
GitRepositoryID
GitRepositorySnapshot
  repoRoot
  displayName
  availability
  branch
  status
  history
  stash
  cache
  pendingOperations

GitBranchSnapshot
  head
  upstream
  ahead
  behind
  detachedHead

GitWorkingTreeSnapshot
  files[]
  hasStagedChanges
  hasUnstagedChanges
  hasUntrackedChanges
  hasConflicts

GitChangedFile
  path
  oldPath
  status
  stagedState
  unstagedState
  bucket
  partiallyStaged
  conflict

GitHistoryEntry
  hash
  parents
  authorName
  authorEmail
  authoredAt
  subject

GitStashEntry
  ref
  index
  hash
  subject
```

Status buckets must distinguish staged, unstaged, untracked, conflicted,
renamed, deleted, ignored, and partially staged states without forcing UI
layout decisions.

## Git CLI Boundary

Local Git commands run through one runner boundary:

```text
GitCommandRequest
  repoRoot
  arguments
  environment
  timeout
  requestIdentity
```

Rules:

- Use explicit repo scope equivalent to `git -C <repoRoot>`.
- Prefer porcelain, NUL-delimited, or custom format output.
- Disable color, pagers, prompts where inappropriate, and external diff tools
  for machine-read operations.
- Use non-locking read behavior where Git supports it.
- Treat command stderr/stdout as diagnostic input, not user-facing model data.
- Redact and truncate command output in diagnostics.
- Support cancellation where the runner and caller can reasonably do so.

Exact command strings belong to the implementation plan. The required stable
families are:

- repo root: `rev-parse` style absolute top-level resolution
- status/branch: porcelain v2 with NUL records and branch headers
- history: custom `log --format` records with bounded count
- stash: custom `stash list --format` records with bounded count

## Repo Resolution

`GitRepositoryResolver` accepts an absolute local path and returns:

- `resolved(repoRoot, originalPath, pathKind)`
- `unavailable(reason, originalPath)`

Rules:

- Relative paths are rejected before shelling out.
- Missing paths produce a structured path error.
- File paths resolve through their parent directory.
- Subdirectories resolve to the canonical repo root.
- Non-repo paths return a no-repo state, not a thrown programming error.
- SSH/remote context is unavailable in `.01`; remote strings are not parsed as
  local paths.

`git-changes.02` will decide which resolver input comes from focused terminal
context.

## Repo Model And Refresh

`GitRepositoryStore` owns one `GitRepositoryModel` per canonical repo root.

Each model tracks:

- current snapshot
- last known good snapshot
- refresh generation
- pending refreshes
- pending operations
- cache freshness
- last structured error where useful

Every refresh request carries:

```text
repoRoot
requestID
refreshGeneration
operationID?
workspaceID?
workspaceTabID?
paneContentID?
panelMode?
diffSource?
```

In `.01`, workspace, pane, panel, and diff fields are optional identity fields
for downstream consumers. The service must preserve them when supplied but must
not require a workspace or pane to refresh a repo.

Stale results are discarded when their repo root or generation no longer matches
the current model. Failed refreshes preserve last known good state unless the
repo is confirmed unavailable.

## Operation Queue

Each repo has one serialized mutation queue.

`.01` must implement the queue abstraction, operation IDs, pending-state model,
and completion hooks. It does not need to expose every Git mutation yet.

Queue rules:

- Mutations for one repo run serially.
- Mutations for different repos may run concurrently.
- Reads may run concurrently when identity-checked.
- Completion can request targeted refresh of branch, status, history, stash, or
  cache state.
- Mutations are not auto-retried.
- Structured failures preserve operation family, repo scope, command scope, and
  retry suitability.

The implementation can prove serialization with test operations before later
tasks bind concrete stage/unstage/commit operations.

## Errors And Diagnostics

Git errors should be stable domain values:

```text
git_unavailable
path_not_absolute
path_missing
not_a_repository
repo_unavailable
command_failed
parse_failed
timeout
cancelled
stale_result
remote_git_unavailable
operation_busy
```

Each error carries enough context for recovery:

- repo root when known
- original path when relevant
- operation family
- diagnostic code
- retry suitability
- bounded message
- redacted command summary

Do not store full command output, patch content, secrets, environment dumps, or
unbounded paths in diagnostics. Activity events can be added where operation
results are user-meaningful, but `.01` should not invent Git UI feedback.

## Local Reference Lessons

- Muxy and t3code reinforce a shared typed Git core with stable status DTOs and
  `git -C` command scope.
- Zed and cmux reinforce stable porcelain parsing, pending operation state, and
  a strict split between compact Git controls and richer diff views.
- Warp reinforces per-repo model handles and stale-result matching, while its
  remote/PR-heavy scope remains outside Ibudo day one.
- Macterm and Ghostty do not provide a Git changes pattern for this task.
- Avoid implicit staging during commit. Ibudo commits exactly staged content in
  later tasks.

## Testing

Use the cheapest reliable layer.

SwiftPM contract/parser coverage:

- Git value contracts are pure and stable.
- Status parser handles clean, staged, unstaged, untracked, deleted, renamed,
  conflicted, ignored, and partially staged records.
- Branch parser handles branch name, detached head, upstream, ahead, and behind.
- History and stash parsers handle bounded custom-format records.
- Error classifier maps common Git failures to stable domain errors.
- Request identity rejects stale refresh results.
- Per-repo queue serializes same-repo mutations and allows different repos to
  proceed independently.

SwiftPM real-repo coverage:

- Temporary repo root resolution works from the root and subdirectories.
- Non-repo and missing paths produce structured unavailable states.
- Status refresh sees staged, unstaged, and untracked files in separate buckets.
- Recent history reads committed entries from a real temporary repo.
- Stash list reads a real stash entry.
- Failed Git command preserves last known good snapshot where applicable.

Xcode/app coverage is only needed if implementation touches project wiring in a
way SwiftPM cannot prove. No runtime UI acceptance is required for `.01`.

Expected verification commands for implementation:

```text
just swiftpm-test --filter IbudoCoreSwiftPMTests
just swiftpm-test --filter IbudoServicesSwiftPMTests
just build-debug-app
git diff --check
```

Use `-enableCodeCoverage NO` through the repo `just` recipes for any Xcode test
run needed by implementation.

## Exit Criteria Mapping

| Catalog criterion | Design answer |
| --- | --- |
| Repo root resolution works for local paths. | `GitRepositoryResolver` resolves absolute local roots, subdirectories, files, non-repo paths, and missing paths with structured results. |
| Status parsing uses stable Git formats where possible. | Status and branch parsing use porcelain v2 with NUL records and branch headers. History and stash use bounded custom formats. |
| Per-repo model owns branch, status, history, stash, and cache state. | `GitRepositoryModel` is keyed by canonical repo root and owns branch, working tree, history, stash, cache freshness, pending operations, and last known good state. |
| Git failures produce structured errors. | Git failures classify into stable `GitServiceError` values with repo/action scope, retry suitability, bounded messages, and redacted diagnostics. |

## Completion Evidence

`git-changes.01` is complete when implementation evidence shows:

```text
IbudoServices exists as the first real service target and compiles through SwiftPM and the app project.
IbudoCore exposes pure Git contracts for repo identity, branch, status, history, stash, cache, request identity, operations, and errors.
Local repo root resolution works for real temporary repositories and structured non-repo cases.
Status, branch, history, and stash parsing use stable machine-readable Git output.
GitRepositoryModel owns per-repo branch, status, history, stash, cache freshness, and pending operation state.
Refresh identity rejects stale results and preserves last known good state after safe failures.
Per-repo operation queues serialize same-repo mutations without blocking unrelated repos.
Git failures produce structured domain errors with redacted diagnostics.
No Git sidebar UI, Changes pane UI, diff renderer, GitHub PR service, remote Git, watcher refresh, or public CLI behavior is implemented in this task.
Focused SwiftPM tests and required project build checks pass.
The implementation plan and completion evidence link back to this design.
The completion tracker links the design, plan, and completion evidence after implementation is actually complete.
```
