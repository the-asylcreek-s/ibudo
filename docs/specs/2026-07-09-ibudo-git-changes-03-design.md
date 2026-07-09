# Ibudo Git Changes 03 Design

Date: 2026-07-09
Task: `git-changes.03: Git Sidebar Panel`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The task catalog, completion tracker, completed Git service foundation,
focused-repo runtime, action registry, activity event store, right-sidebar
contract, current implementation, and local reference scans answer the open
questions. `git-changes.03` should build on the shipped `.02` follow-mode Git
panel and add the first operational compact Git sidebar. It should not reopen
repo resolution, Changes pane capture, diff rendering, branch workflows, stash
workflows, GitHub PR workflows, file watching, or remote Git.

This design resolves `.03` as follows:

- Keep the Git sidebar in follow mode from the selected tab's last focused
  local terminal repo.
- Load and render repo snapshots in the sidebar: repo header, branch/sync
  summary, changed-file buckets, commit readiness, recent history preview, and
  stash preview.
- Implement file-level stage and unstage through the existing per-repo
  `GitOperationQueue`.
- Implement commit of exactly staged content, enabled only when staged changes
  and a non-empty message are present.
- Route Git command failures to inline/action feedback and durable activity
  events.
- Keep file diffs, hunk staging, branch picker, stash mutations, PR operations,
  watcher refresh, and remote Git for downstream catalog tasks.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `git-changes.03`,
  dependencies, exit criteria, and downstream Git tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed
  `git-changes.01`, `git-changes.02`, `command-system.01`,
  `activity-diagnostics.01`, file-tree, pane, terminal-context, and app-shell
  work.
- `docs/specs/2026-06-02-ibudo-git-and-changes-contract-design.md`.
- `docs/architecture-decisions/08-git-and-changes-architecture.md`.
- `docs/architecture-decisions/16-right-sidebar-panel-architecture.md`.
- `docs/architecture-decisions/05-command-and-action-registry.md`.
- `docs/specs/2026-07-06-ibudo-git-changes-01-design.md` and completion.
- `docs/specs/2026-07-08-ibudo-git-changes-02-design.md` and completion.
- `docs/specs/2026-06-03-ibudo-command-system-01-design.md` and completion.
- `docs/specs/2026-06-05-ibudo-activity-diagnostics-01-design.md` and
  completion.
- Current source around `GitFocusedRepoRuntimeStore`,
  `GitFocusedRepoRuntimeModel`, `GitRepositoryStore`,
  `GitRepositoryRefreshService`, `GitOperationQueue`, `GitPanelModel`,
  `GitPanelView`, `GitActionHandlers`, `ActionContextSnapshot`, and
  `RuntimeLaunchBootstrap`.
- Local references under
  `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}` for status buckets,
  pending operation feedback, repo identity, stale-context handling, compact
  sidebar structure, and local-vs-remote boundaries.

## Decision

Implement `.03` as the first real Git sidebar runtime and UI layer:

```text
selected workspace tab
  -> .02 focused repo context
  -> GitRepositoryStore / GitRepositoryRefreshService snapshot
  -> GitSidebarRuntimeModel
     -> native GitPanelModel
     -> file-level action requests
     -> GitOperationQueue mutations
     -> targeted snapshot refresh
     -> inline feedback + activity events on command failure
```

The sidebar remains compact. It shows operational state and file-level controls,
but it does not render diffs. Opening a changed file or the "Open Changes"
control focuses or creates a captured Changes pane for the repo, optionally with
a selected file target when that context is available. The full diff renderer
and hunk-level behavior belong to `.04` and `.05`.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Native sidebar over existing repo snapshots plus file-level mutations | Selected | Satisfies `.03` exit criteria, uses `.01` and `.02`, and keeps downstream Git work separate. |
| Implement the full Git command center now | Rejected | Fetch/pull/push, branch picker, stash apply/pop/drop, PRs, hunk staging, and watcher refresh span `.06` through `.09`. |
| Keep `.03` as a visual-only sidebar | Rejected | The exit criteria require correct buckets, file-level stage/unstage, commit availability, and command failure handling. |
| Put a mini diff renderer in the sidebar | Rejected | The contract says diff detail belongs in captured Changes panes and the reusable renderer host. |
| Flatten all changed files into one list | Rejected | The task explicitly requires staged, unstaged, and untracked buckets; flattened status hides commit readiness. |

## Scope

Included:

- Extend the Git sidebar runtime to refresh and hold a `GitRepositorySnapshot`
  for the resolved `.02` repo context.
- Render a compact native Git panel with:
  - repo header and root trust signal;
  - current branch, upstream, ahead/behind, and manual refresh state;
  - staged, unstaged, untracked, conflicted, partially staged, renamed, and
    deleted file buckets derived from `GitWorkingTreeSnapshot`;
  - file-level stage and unstage controls;
  - commit message box and commit action for staged content;
  - recent history preview from the existing snapshot;
  - stash preview/count from the existing snapshot;
  - reserved branch/stash/PR entry seams that do not call branch, stash, or
    GitHub workflows in `.03`.
- Add action descriptors and handlers for `.03` Git actions, including at least:
  - `git.refresh`;
  - `git.stage_file`;
  - `git.unstage_file`;
  - implemented `git.commit`;
  - existing `git.open_changes`.
- Keep Git command execution in `IbudoServices`; app/runtime/action code should
  dispatch typed operations and must not shell out directly.
- Route file-level stage/unstage and commit through `GitOperationQueue`.
- Refresh affected repo snapshot domains after each `.03` mutation:
  - stage/unstage refreshes status;
  - commit refreshes branch, status, and recent history.
- Preserve pending operation state in the panel so rows do not flicker or show
  stale affordances while queued work is running.
- Keep `ActionContextSnapshot.repo` populated only for the currently resolved
  local Git repo, including staged/unstaged flags from the latest safe snapshot.
- Show actionable inline feedback for Git command failures and append activity
  events for failed user-triggered Git commands.
- Add runtime traces for manual refresh, stage, unstage, commit, stale result
  rejection, and panel snapshot refresh.
- Prove behavior with focused service, command, runtime, and app-shell tests.

Excluded:

- Full Changes pane rendering.
- Reusable diff renderer host.
- Hunk-level or line-level stage/unstage.
- Diff parsing, diff payloads, binary/large diff rendering, and patch safety.
- File watching, `.git` watching, automatic coalescing, polling, and large-repo
  hardening.
- Fetch, pull, push, publish, force push, and remote/network sync mutations.
- Branch picker, branch switch/create/delete/rename, and remote branch checkout.
- Stash create/apply/pop/drop, stash diff viewing, and stash branch workflows.
- Commit amend and amend no-edit.
- Discard, restore, trash untracked, and destructive bulk actions.
- GitHub service, `gh` calls, PR list/create/open/checkout/close/merge, and PR
  review surfaces.
- Durable Git/GitHub cache schema.
- Remote Git over SSH.
- Public CLI/helper behavior.

## Route Through Completed Work

Use completed seams directly:

- Keep `.02` as the authority for selected-tab focused local terminal repo
  resolution. `.03` must not inspect raw terminal text, tmux, nvim, SSH, or
  provider internals.
- Use `GitFocusedRepoRuntimeStore` and `GitFocusedRepoContext` for repo
  retargeting, unavailable states, stale-result identity, and source pane
  provenance.
- Use `GitRepositoryStore` and `GitRepositoryRefreshService` for repo snapshots
  instead of adding view-owned Git parsing.
- Use `GitWorkingTreeSnapshot.changedFiles` and `GitStatusBucket` as the source
  for sidebar buckets.
- Use `GitOperationQueue` for serialized per-repo mutations.
- Add any `.03` mutation executor under `IbudoServices/Git` so command and UI
  layers consume typed results instead of process output.
- Use `ActionRegistry` and `ActionDispatcher` for every button, row action,
  keybinding, context menu, and future palette entry.
- Use `ActivityEventStore` for user-triggered Git command failures.
- Use the existing `git.open_changes` Changes pane capture path; extend payload
  or context only as needed for file-targeted opening.
- Keep the right-sidebar architecture: one Git mode, per-tab active mode, and
  retargeting only from last focused terminal-like pane.

## Sidebar Runtime Model

`.03` should introduce or extend a small runtime model that combines focused
repo context with safe snapshot state:

```text
GitSidebarRuntimeState
  unavailable(reason)
  resolving(target)
  loadingSnapshot(context)
  ready(context, snapshot, uiState)
  refreshFailed(context, snapshot?, error, uiState)
  operationFailed(context, snapshot?, failure, uiState)

GitSidebarUIState
  selectedFilePath
  expandedBuckets
  commitMessage
  pendingRowOperations
  lastInlineFailure
```

Rules:

- Retargeting to a different focused repo clears selected file and inline
  failure state.
- Retargeting to the same identity preserves expanded buckets and commit draft.
- Switching workspace tabs shows that tab's own Git sidebar runtime state.
- Non-terminal focus does not retarget the Git sidebar.
- SSH-focused contexts show remote Git unavailable and do not call local Git.
- No-repo and no-terminal states continue to use `.02` unavailable reasons.
- Snapshot refresh results carry repo root, request ID, context generation,
  workspace ID, tab ID, source pane ID, and panel mode.
- Stale snapshot or operation results are discarded and traced.
- Working tree details are live derived state, not persisted session truth.

## Status Buckets

Bucket display is derived from `GitChangedFile` values:

| Bucket | Rows | Primary row action |
| --- | --- | --- |
| Conflicted | files with conflict state | stage after user resolves file, when Git permits |
| Staged | staged or partially staged files | unstage file |
| Unstaged | tracked unstaged files | stage file |
| Untracked | untracked files | stage file |
| Renamed/Deleted | shown in their effective staged/unstaged bucket with status badges | stage or unstage by current state |

Partially staged files may appear in both staged and unstaged buckets if that is
clearer for the panel model, or in a dedicated mixed state inside the affected
bucket. The implementation plan should choose the shape that best matches the
current `GitChangedFile` model, but tests must prove a partially staged file
does not collapse into a single misleading state.

Empty buckets should be concise and contextual. A clean repository should show a
clean state instead of empty repeated sections.

## File-Level Operations

Stage and unstage operations are file-level only in `.03`.

Rules:

- Stage and unstage requests require resolved repo context and a valid file path
  from the current snapshot.
- `git.stage_file` and `git.unstage_file` payloads must include a repo-relative
  file path. They may include snapshot/request identity for stale-selection
  validation, but repo root comes from the action context and runtime model, not
  from an untrusted button payload.
- Stage untracked files deliberately; untracked files are not committed unless
  staged first.
- Unstage only acts on staged/index state.
- Operations run through `GitOperationQueue` with `GitOperationFamily.stage` or
  `.unstage`.
- The sidebar marks affected rows pending until operation completion and
  targeted refresh settles.
- On success, refresh status for the repo and update `ActionContextSnapshot.repo`
  staged/unstaged flags.
- On failure, preserve the last safe snapshot, show a row or panel failure, and
  append an activity event with repo/action context and redacted diagnostics.
- No destructive discard/delete actions are implemented in `.03`.

Exact Git command strings belong in the implementation plan. They must use
explicit repo scope, machine-safe arguments, no external diff tools, and
delimiter-safe path handling.

## Commit Flow

Commit operates on exactly staged content.

Rules:

- Normal commit is enabled only when the latest safe snapshot has staged
  changes and the commit message draft is non-empty after trimming whitespace.
- Commit never stages files implicitly.
- Commit does not allow an empty message and does not auto-generate a message.
- Commit uses the user's Git config, hooks, signing, and credential helpers.
- Hook, identity, lock, auth, signing, and command failures surface as inline
  feedback and activity events.
- On success, clear the commit draft for that repo/tab and refresh status,
  branch/ahead-behind, and recent history.
- Commit success may record a bounded trace; command failure must append a
  durable activity event.
- Amend and amend-no-edit are deferred.

The existing `git.commit` descriptor should become real in `.03` instead of
returning `missing_git_runtime` when a staged snapshot and message are present.
The `git.commit` request must carry the commit message as typed payload or a
validated runtime-owned draft value passed into dispatch; either way, dispatch
revalidates that the message is non-empty and the repo still has staged changes
before shelling out.

## History, Stash, Branch, Sync, And PR Surface

`.03` provides structure and lightweight read-only status for downstream flows:

- Branch/sync section shows current branch, upstream, ahead/behind, and manual
  refresh. Fetch/pull/push/publish are deferred.
- History section can show a small recent-commit preview from
  `GitRepositorySnapshot.recentHistory`. Opening commit diffs is deferred.
- Stash section can show stash count and newest entries from
  `GitRepositorySnapshot.stashes`. Stash create/apply/pop/drop and stash diffs
  are deferred.
- Branch picker entry is a disabled or hidden action seam until
  `git-changes.08`.
- PR entry points are reserved through a visible disabled/unavailable row or
  control in the compact Git sidebar. `.03` must not call `gh`, inspect GitHub
  metadata, show PR review surfaces, or invoke PR workflows.

Normal visible UI should not advertise workflows that cannot run except for the
required unavailable PR entry point. The command registry may still carry
unavailable downstream actions when needed for stable IDs, tests, or future
palette integration.

## Feedback And Activity Events

User-triggered Git command failures must be visible and durable.

Required failure handling:

- Inline panel or row feedback names the failed action and a concise recovery
  path.
- Activity events use category `.git`, the action ID, repo context, source pane
  context, diagnostic code, severity, status, and redacted bounded metadata.
- Raw Git output, full patches, secrets, environment values, and unbounded paths
  are not persisted.
- Availability rejections caused by no repo, no staged changes, empty message,
  remote-unavailable context, or missing selected file should use stable
  diagnostic codes.
- Background no-repo and remote-unavailable states can remain panel state and
  runtime traces unless a user action fails.

Suggested event types:

```text
git.refresh.failed
git.stage_file.failed
git.unstage_file.failed
git.commit.failed
```

## Testing

Required automated coverage:

- Pure command tests:
  - `.03` Git action descriptors exist with stable IDs, side effects, payload
    schemas, confirmation policy where applicable, and availability rules;
  - `git.commit` is unavailable without repo context, staged changes, or a
    required message;
  - stage/unstage are unavailable without a resolved repo and selected snapshot
    file.
- Service tests with real temporary Git repositories:
  - status buckets distinguish staged, unstaged, untracked, conflicted, renamed,
    deleted, and partially staged files where practical;
  - stage file updates index state for tracked and untracked files;
  - unstage file updates index state without discarding working tree content;
  - commit creates a commit from exactly staged content and leaves unstaged
    content untouched;
  - Git command failures classify into structured errors.
- Runtime/component tests:
  - Git panel retargets only from focused local terminal repo;
  - non-terminal focus does not retarget;
  - SSH context remains remote-unavailable and performs no local Git mutation;
  - snapshot refresh populates panel buckets for the resolved repo;
  - stale refresh and operation results are discarded;
  - file-level stage/unstage uses `GitOperationQueue` and refreshes status;
  - commit clears draft only on success and refreshes branch/status/history;
  - failures append activity events and preserve last safe snapshot.
- App-shell model tests:
  - panel renders repo header, branch/sync summary, buckets, commit readiness,
    history preview, stash preview, and unavailable states;
  - clean repo state is concise;
  - forbidden downstream labels/actions for diff rendering, hunk staging,
    branch mutations, stash mutations, PR operations, watchers, and remote Git
    remain absent or unavailable.

Verification commands should use focused selectors from the implementation plan,
then rebuild the debug app:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
just focused-test IbudoComponentTests <git-sidebar-runtime-selector>
just focused-test IbudoComponentTests <git-panel-view-selector>
just build-debug-app
git diff --check
git diff --no-index --check /dev/null docs/specs/2026-07-09-ibudo-git-changes-03-design.md
```

Exact Xcode selectors should be chosen after reconciling target membership.
Xcode commands must use existing `just` recipes, shared DerivedData, serial test
flags, and code coverage disabled.

## Reference Lessons Applied

- Zed supports bucketed file lists and reconciles row state against pending Git
  operations; Ibudo should use pending operations to avoid misleading
  stage/unstage affordances.
- Zed and T3Code keep diff detail out of the compact status surface; Ibudo
  should route diff inspection to captured Changes panes.
- T3Code's optional or generated commit message flow does not apply; Ibudo
  requires an explicit message.
- Muxy's repo-scoped status shape maps well to Ibudo's header, branch/sync, and
  bucket model, but Muxy's extension and remote API scope stays out.
- cmux reinforces stale-CWD protection; sidebar snapshots and operation results
  must be tied to current repo identity.
- macterm and Ghostty reinforce stable logical pane identity and deriving live
  state instead of persisting runtime-heavy terminal or Git details.

## Completion Boundary

`git-changes.03` is complete when:

- The Git sidebar retargets only from the selected tab's focused local terminal
  repo path supplied by `.02`.
- Non-repo, no-terminal, no-local-cwd, and SSH/remote contexts keep the correct
  unavailable states.
- The panel displays correct staged, unstaged, and untracked buckets from a safe
  repo snapshot.
- File-level stage and unstage run through the per-repo Git operation queue and
  refresh status after completion.
- Commit is enabled only with staged changes and a required non-empty message,
  and commits exactly staged content.
- Git command failures show actionable feedback and append activity events.
- The debug app builds and focused tests prove the behavior above.

Completing `.03` must not claim `git-changes.04`, `.05`, `.06`, `.07`, `.08`,
`.09`, `.10`, remote Git, reusable diff rendering, hunk staging, branch
workflows, stash workflows, PR workflows, watcher refresh, or large-repo
hardening.
