# Ibudo Git Changes 07 Design

Date: 2026-07-28

Task: `git-changes.07: History And Stash Workflows`

## Brainstorm Result

No user-facing clarification is needed before writing this specification.

The catalog, completion tracker, Git and Changes architecture, completed
Changes-pane and refresh coordination work, current implementation, local
references, and primary Git documentation settle the task-level decisions:

- Make the existing Git-panel History tab operational for bounded recent history
  and the current bounded stash list.
- Open commit and stash rows as read-only captured diff panes backed by the
  existing source-neutral renderer.
- Capture immutable Git object identity so a commit rewrite or stash renumber
  cannot silently retarget an open diff.
- Keep stash creation in one transient target picker with an optional message.
- Serialize stash mutations through the existing per-repository operation queue.
- Require a current dirty-tree confirmation for Apply and Pop, and an exact
  target-bound confirmation for every Drop.
- Route post-operation status, stash, and visible working-tree diff refresh
  through the completed repository refresh coordinator.
- Preserve last-known-good lists and diff documents when a read or mutation
  fails.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for the exact `.07`
  boundary, dependencies, exit criteria, and downstream tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md`.
- `docs/specs/2026-06-02-ibudo-git-and-changes-contract-design.md`.
- `docs/architecture-decisions/08-git-and-changes-architecture.md`.
- `docs/architecture-decisions/23-testing-strategy.md`.
- Completed `git-changes.03`, `.04`, `.05`, and `.06` designs, plans,
  completion evidence, and later accepted Changes-pane rendering decisions.
- Current history and stash contracts, parsers, repository store, refresh
  service, mutation service, operation queue, refresh coordinator, Git-panel
  model/view, Changes-pane runtime, action routing, and focused tests.
- Local references under
  `/Users/asyl/Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`.
- Git documentation for
  [`git stash`](https://git-scm.com/docs/git-stash),
  [`git show`](https://git-scm.com/docs/git-show),
  [`git rev-list`](https://git-scm.com/docs/git-rev-list), and
  [`git status`](https://git-scm.com/docs/git-status).
- Apple guidance for
  [alerts](https://developer.apple.com/design/human-interface-guidelines/alerts).

## Catalog Boundary

The `.07` catalog contract is:

```text
Add recent commit diffs, stash list, stash create/apply/pop/drop,
and stash diff viewing.

Recent commits can open captured diff views.
Stash list shows newest first.
Apply/pop confirms when working tree is dirty.
Drop always confirms.
Status refreshes after stash operations.
```

The direct prerequisites are `git-changes.05` and `git-changes.06`. Both are
complete.

The broader Git architecture describes additional history and stash ideas.
Pagination, file history, copy SHA, opening commits on GitHub, copying stash
refs, creating a branch from a stash, and stash search are not part of this
catalog task.

## Decision

Extend the existing Git sidebar, captured Changes-pane model, source-neutral
diff acquisition, mutation service, and refresh coordinator rather than adding
a second Git model or renderer:

```text
followed local repository
  -> Git panel History tab
       -> bounded recent commit rows
       -> newest-first stash rows
       -> transient Create Stash picker
  -> open row
       -> exact captured diff source
            commit(full object ID)
            stash(presented ref, full object ID)
       -> existing pane-keyed native/WebKit renderer
  -> stash action
       -> current repo and stash preflight
       -> target-bound confirmation when required
       -> per-repository GitOperationQueue
       -> GitRepositoryMutationService
       -> repository refresh coordinator
            working-tree status
            stash slice
            visible working-tree Changes diffs
```

History and stash list state remains repo-scoped derived Git state. Captured
diff state remains pane-scoped. The renderer receives structured documents and
never receives repository paths, Git commands, or mutation authority.

## Scope

Included:

- Replace the current three-row history preview with an operational bounded
  recent-commit list in the existing History tab.
- Replace the current stash count/subject preview with the current bounded
  stash list.
- Preserve Git's native newest-first stash reflog order.
- Open a recent commit as an exact captured read-only diff source.
- Open a stash as an exact captured read-only diff source.
- Reuse the existing native pane host, WebKit runtime, structured diff
  document, file rail, fallback policy, and renderer lifecycle.
- Add one transient stash-create target picker with an optional message.
- Support the agreed stash-create targets: tracked changes, tracked changes
  while keeping the index, changes including untracked files, staged changes,
  and validated unstaged changes.
- Add Apply, Pop, and Drop for a selected current stash.
- Add dirty-tree confirmation for Apply and Pop.
- Add unconditional destructive confirmation for Drop.
- Serialize every stash mutation with the existing repository operation queue.
- Revalidate followed repository, current stash identity, working-tree state,
  operation ownership, and confirmation authority before mutation.
- Refresh working-tree status and stash state after every started stash
  operation, including a command failure that may have partially changed the
  repository.
- Reacquire visible working-tree Changes diffs when refreshed status changes.
- Keep structured inline feedback, Activity Events, and bounded runtime traces.
- Preserve last-known-good history, stash, and captured diff content during
  revalidation or failure.
- Add focused automated evidence and a rebuilt debug app.

Excluded:

- History pagination, continuation tokens, Load More, search, filters, or a Git
  graph.
- File history or file-at-commit workflows.
- Copy SHA, copy stash ref, or open commit on GitHub.
- Create branch from stash, stash clear, stash export/import, or stash-to-branch
  workflows.
- Interactive, partial, path-selected, ignored-file, or command-line-editor
  stash creation.
- An Apply/Pop option that restores the recorded index with `--index`.
- Commit checkout, reset, revert, cherry-pick, amend, or uncommit.
- Branch workflows; those remain `git-changes.08`.
- GitHub, PR, fetch, pull, push, publish, or network work.
- Branch/range, PR, or remote diff sources.
- Remote Git or running local `git -C` against remote paths.
- Working-tree file/hunk mutation controls in commit or stash diff views.
- Hunk staging, discard, comment chips, or renderer redesign.
- A new permanent History pane, Stash pane, or duplicate diff renderer.
- Durable Git snapshots, raw patches, operation tasks, confirmation tokens, or
  watcher state.
- Large-repository tuning or speculative acquisition optimization; that remains
  `hardening.02`.

## Route Through Completed Work

Use completed work directly:

- `GitRepositoryStore` remains the canonical local repository cache and final
  per-slice generation guard.
- `GitRepositoryRefreshService` remains the only acquisition path for
  working-tree, history, and stash repository slices.
- Existing history and stash parsers remain the metadata parsers. Extend their
  typed output only where exact object identity is missing.
- `GitFocusedRepoRuntimeModel` remains the History-tab follow-mode context,
  selected-tab, lazy materialization, and source-pane authority.
- `GitRepositoryMutationService` and `GitOperationQueue` remain the only local
  Git mutation authority.
- `GitRefreshCoordinator` remains the only post-mutation status/stash fan-out
  path.
- `ChangesPaneContext` remains the basis for durable captured repository
  identity, selected file, file rail, and renderer restore intent.
- `ChangesPaneRuntimeModel` remains the pane generation, last-safe-document,
  cancellation, and publication authority.
- `DiffRuntimeCoordinator` and `IbudoDiffRuntime` keep one renderer handle per
  pane content ID.
- The completed source-neutral `DiffDocument` parser and WebKit bridge remain
  the presentation boundary.
- Existing action registry, dispatcher, confirmation, Activity Event, and
  runtime trace infrastructure carry the new workflows.

Do not route internal watcher events or post-mutation refresh receipts through
the action dispatcher. Actions authorize user intent; the refresh coordinator
owns repository reconciliation.

## Git Panel Behavior

The existing Changes and History tabs remain the only Git-panel tabs.

The History tab contains:

```text
History
  bounded recent commit rows

Stashes
  Create Stash
  newest-first stash rows

Pull Requests
  existing unavailable entry
```

Recent commit rows show enough existing typed metadata to identify the commit:
short hash, subject, author, and authored time where available. Activating a row
opens or focuses the exact captured commit diff.

Stash rows show the current reflog selector, subject, originating branch, and
created time where available. Activating a row opens or focuses its exact
captured stash diff. Apply, Pop, and Drop are row-scoped actions. Exact visual
placement may use a context menu or row action lane, but the actions must remain
discoverable without turning the sidebar into a diff viewer.

The list states are:

- first load;
- ready with rows;
- empty repository history;
- no stashes;
- background or manual revalidation with last safe rows retained;
- one pending stash mutation;
- current slice failed with last safe rows retained;
- repository unavailable or remote Git unavailable.

Only one mutation runs per repository. While a stash mutation is pending, its
target row and conflicting stash-create/apply/pop/drop actions are unavailable.
Read-only row navigation and already-open captured diff panes remain usable.

The existing commit box and Changes-tab behavior remain unchanged.

## Recent History

The repository refresh service continues to acquire a bounded recent-history
slice. `.07` does not add pagination or a second history cache.

History ordering comes from the explicit Git history query. Rows carry the full
commit object ID even when the UI displays a short hash. The full object ID is
the only commit diff authority.

Opening a row:

1. Revalidates that the followed local repository context is current.
2. Resolves the selected full object ID as a commit in that repository.
3. Captures the repository and commit object ID in a read-only diff pane.
4. Acquires a structured document for that exact commit.
5. Publishes only when pane, repository, source, request, and generation remain
   current.

Commit diff semantics are deterministic:

- A normal commit compares its first parent with the commit.
- A root commit compares the empty tree with the commit.
- A merge commit compares its first parent with the merge commit.

This task does not add combined-merge, per-parent, branch/range, or commit
message rendering inside the diff document.

## Stash List And Identity

`git stash list` order is authoritative. `stash@{0}` is newest, and later rows
follow Git's reflog order. Ibudo must not resort stashes by localized date,
subject, or branch label.

A stash row carries:

```text
presented reflog selector
presented index
full stash object ID
subject
optional branch
optional created time
```

The reflog selector and index are mutable presentation addresses. The full
object ID is captured authority.

Before opening a stash or invoking a stash mutation, native code resolves the
current presented selector and requires it to match the row's captured full
object ID. If the selector has been renumbered before the final queued
preflight, the action is rejected, the stash slice is refreshed, and the user
must act on a current row. Opening remains bound to the full object ID and does
not adopt whatever object now occupies an old `stash@{n}`. Mutation
exact-target protection applies to repository state observed before command
invocation; the mutable selector cannot provide an atomic guarantee against an
external reflog mutation while Git is executing.

## Captured Commit And Stash Diffs

Generalize the captured diff source without overloading the existing
working-tree mode:

```text
CapturedDiffSource
  workingTree(workingTree | staged)
  commit(objectID)
  stash(ref, objectID)
```

Working-tree source behavior remains exactly as shipped by `.05`.
The full object ID is stable stash source identity. The reflog ref is retained
only as descriptive metadata and as a mutation preflight address.

Opening a commit or stash source:

- Reuses an existing live pane only when captured repository, source workspace,
  source workspace tab, source kind, and full object identity match.
- Otherwise creates a new captured read-only diff pane.
- Does not repurpose an existing working-tree Changes pane or a pane captured to
  another commit or stash.
- Persists the exact source identity with the existing selected-file, file-rail,
  and renderer restore intent.
- Does not retarget when terminal focus, Git-panel context, branch, HEAD, or
  stash indices change.

Read-only diff panes retain the existing file rail, selection, navigation,
copy, find, progress, fallback, focus, and lifecycle behavior. They do not show
Working Tree/Staged switching or file Stage/Unstage actions.

Commit acquisition produces the source-neutral document for the deterministic
parent comparison above.

Stash acquisition explicitly requests a patch for the selected stash and
includes recorded untracked content when present. It renders the stash's
combined saved delta relative to its base; it does not expose separate staged
and unstaged mutation lanes.

Reflog renumbering alone does not invalidate an open stash diff because the
captured object ID remains exact. If a commit object becomes unavailable or a
stash object is no longer present in the current stash list, an open pane keeps
its last safe document with a source-unavailable state. It does not adopt
another commit or stash. Explicit Refresh retries the exact captured source
after current local repository validation.

## Stash Creation

Create Stash opens one transient picker. It does not add multiple permanent
sidebar buttons.

The picker contains an optional message and these targets:

| Target | Required behavior |
| --- | --- |
| Tracked changes | Save staged and unstaged tracked changes; leave untracked and ignored files. |
| Tracked changes, keep index | Save tracked changes while leaving the current index applied. |
| Include untracked | Save tracked and untracked changes; leave ignored files. |
| Staged changes | Save only staged changes. |
| Unstaged changes | Save tracked unstaged changes while retaining current staged/index state. |

Target availability derives from the current accepted working-tree snapshot and
is revalidated by the mutation service. Unmerged/conflicted or otherwise
unsupported Git states surface a structured failure rather than a fallback to a
different target.

The message is trimmed. An empty result means no custom message. The message is
passed as one argv value, never interpolated into a shell command, diagnostic,
or Activity Event.

Cancel is a no-op. Create does not require confirmation.

Ignored files are never included by `.07`; there is no `--all` target.

## Apply, Pop, And Drop

Apply restores the selected stash without removing its current list entry.

Pop restores the selected stash and lets Git remove it only when application
succeeds. A conflict or other application failure must not be reported as a
removed stash; the authoritative post-operation refresh decides current truth.

Apply and Pop use Git's normal behavior. `.07` does not add an `--index` restore
variant.

Drop is authorized only when the selected stash's presented ref still resolves
to the captured object ID at the final queued preflight. Once invoked, Git
resolves the mutable selector against then-current repository state.

Every action request carries an opaque native-owned target identity. Renderer
and view payloads cannot supply an arbitrary repository path, ref, object ID, or
Git command.

## Confirmation And Mutation Preflight

Dirty-tree safety applies to Apply and Pop. A repository is dirty when the
current authoritative working-tree snapshot contains any staged, unstaged,
untracked, partially staged, renamed, deleted, or conflicted change. Ignored
files alone do not make it dirty.

The preflight sequence is:

1. Revalidate the followed local repository receipt.
2. Refresh or otherwise acquire current authoritative working-tree and stash
   identity for the queued repository operation.
3. Require the presented stash ref to resolve to the captured object ID.
4. For Apply or Pop, issue confirmation only when the current tree is dirty.
5. For Drop, always issue destructive confirmation.
6. Bind the confirmation to repository identity, action, stash object ID, and
   the preflight state generation.
7. On confirmed dispatch, revalidate the same facts in the final queued
   preflight immediately before command invocation.

A stale, mismatched, replayed, or wrong-target confirmation cannot authorize a
mutation against the state observed before command invocation. If relevant
state changes before invocation, the old confirmation is rejected and a fresh
preflight determines whether a new confirmation is needed.

Confirmation copy names Apply, Pop, or Drop and identifies the selected stash
with bounded current metadata. Drop uses a destructive action label. Every
prompt offers Cancel. Cancel performs no Git command and creates no operation
or refresh receipt.

A clean-tree Apply or Pop proceeds without confirmation after the same current
identity preflight.

## Mutation And Refresh Coordination

All stash mutations run in the existing per-repository `GitOperationQueue`.
Mutations in different repositories may run independently.

The mutation service returns refresh domains, but `.07` also treats a command
failure after execution starts as refresh-requiring because Apply or Pop can
leave conflicts or partial working-tree/index changes.

After Create, Apply, Pop, or Drop starts a Git command, completion or failure
submits an immediate repository refresh for:

- working-tree status and branch metadata;
- the stash slice;
- active visible working-tree Changes diffs through accepted status fan-out.

The refresh does not wait for a watcher event. Filesystem events caused by the
same operation may coalesce into a bounded trailing refresh through `.06`.
If an external process mutates the stash reflog while Git is executing, Git's
result and this mandatory authoritative refresh determine the resulting stash
and working-tree truth; the earlier selector-to-object match is not treated as
an atomic lock.

Captured commit diffs remain bound to their object ID.

Captured stash diffs remain bound to their object ID. If refreshed stash state
renumbers the object, the pane remains current under the same object identity.
If the refreshed stash list no longer contains that object, the pane becomes
source-unavailable while retaining its last safe document.

History is not refreshed merely because a stash changed. A Git result that
changes HEAD follows the existing `.06` History invalidation policy.

## Stale Results And Cancellation

Repository slice acquisition keeps the existing store generation checks.

Git-panel publication additionally requires:

- current workspace and workspace tab;
- current source terminal pane and resolved context generation;
- current terminal provider generation;
- current canonical local repository;
- current History-tab consumer receipt where relevant.

Captured diff publication additionally requires:

- the same live pane content ID;
- the same captured repository identity;
- the same captured source kind and full object ID;
- the current request, document, generation, and selected source;
- an open renderer runtime model.

Newer list or diff acquisition cancels or supersedes older work where practical.
Late completion still passes every identity guard. Cancellation never
authorizes publication or mutation.

## Local And Remote Boundary

Only a current typed local repository context can load history, list stashes,
open commit/stash diffs, or start stash mutations.

An SSH or remote tool context:

- shows the existing remote Git unavailable state;
- starts no local Git command;
- creates no local watcher or repository demand;
- cannot reinterpret a remote path as a local repository;
- cannot restore a captured local diff pane from remote context.

Remote history and stash support requires a future remote Git capability and
must not reuse this local command service by inference.

## Persistence

Persist captured pane intent:

- canonical repository identity;
- source workspace and workspace tab identity;
- exact captured diff source kind and full object ID;
- presented stash ref only as descriptive source metadata;
- selected file;
- file-rail state;
- renderer restore hints.

Restore revalidates the local repository and exact Git object source before
acquiring a fresh document. Persisted diff payloads are never authoritative.

Do not persist:

- history or stash lists as restore authority;
- raw Git output or patches;
- stash-create picker drafts;
- pending operations or queue state;
- confirmation prompts or tokens;
- dirty-tree preflight state;
- refresh tasks, watcher receipts, or cancellation state.

## Errors And Diagnostics

Required stable failure classes include:

- repository unavailable or remote Git unavailable;
- history or stash list read failed, timed out, cancelled, or parse failed;
- commit or stash object unavailable or not of the expected type;
- stale stash selector/object mismatch;
- stash target unavailable for current working-tree state;
- confirmation required, stale, mismatched, or cancelled;
- stash command unavailable, failed, timed out, cancelled, or conflicted;
- operation busy or superseded;
- commit or stash diff failed, timed out, cancelled, output-bounded, or parse
  failed;
- renderer unavailable or degraded.

Read failures preserve the last successful affected slice. Captured diff
failures preserve the last safe document. Mutation failures show scoped inline
feedback and the authoritative refreshed repository state.

User-triggered diff acquisition and every started stash mutation record bounded
Git-scoped success or failure Activity Events. Background cancellation may
remain trace-only.

Diagnostics may include repository identity, surface receipt, source kind,
bounded opaque source fingerprint, operation family, request/operation/
generation IDs, confirmation phase, refresh slices, duration, result, and
stable diagnostic code.

Diagnostics must not include absolute repository paths, stash messages, commit
subjects, author data, file contents, raw patches, raw Git output, environment
values, confirmation text, or unbounded filenames.

## Action Routing

Add stable Git action authority for:

- open captured commit diff;
- open captured stash diff;
- create stash;
- apply stash;
- pop stash;
- drop stash.

The exact IDs follow the existing `git.*` namespace. Each descriptor declares
its typed payload, context, external/session side effects, Activity behavior,
and availability.

The Git panel constructs requests only from its current native presentation
model. Dispatch re-resolves the followed repository and selected typed object.
No view, picker, WebKit intent, command palette row, menu, or keybinding shells
out directly.

Apply/Pop confirmation is dynamic because it depends on current dirty state.
Drop confirmation is dynamic and target-bound even though it is always
required.

## Required Safeguards And Deferred Optimizations

Required correctness and resource safeguards:

- bounded recent-history and stash acquisition;
- delimiter-safe machine-readable parsing;
- full Git object IDs as captured source identity;
- current stash ref-to-object revalidation;
- explicit repository scoping and argv command construction;
- per-repository mutation serialization;
- current dirty-tree preflight;
- target- and generation-bound confirmation;
- immediate post-operation status/stash refresh, including partial-failure
  paths;
- cancellation plus late-result rejection;
- last-known-good list and document preservation;
- existing diff size, bridge, cache, and renderer lifecycle bounds;
- bounded redacted diagnostics.

Deferred without evidence or catalog authority:

- history pagination or prefetch;
- speculative diff preloading for every visible row;
- adaptive history/stash limits;
- a second commit/stash diff cache;
- automatic polling;
- watcher activation for every cached repository;
- automatic network refresh;
- large-repository tuning beyond existing correctness bounds.

## Testing

Use the cheapest reliable layer. Git behavior uses real temporary repositories;
fixtures and mocks are limited to parser, policy, and error boundaries.

### Pure And SwiftPM Tests

- Captured diff source Codable and equality distinguish working-tree, commit, and
  stash object identity.
- Exact-match pane reuse never aliases different commits, stashes, repositories,
  or source workspace tabs.
- Stash list preserves Git order and does not date-sort presentation metadata.
- Stash target validation maps each agreed target to the intended command shape.
- Empty custom message omits the message argument; non-empty content remains one
  argv value.
- Dirty-tree policy covers staged, unstaged, untracked, partially staged,
  renamed, deleted, and conflicted states while ignoring ignored-only state.
- Apply/Pop confirmation is absent for a current clean tree and required for a
  current dirty tree.
- Drop confirmation is always required and exact-target bound.
- Stale ref/object and confirmation generation mismatches are rejected.
- Refresh-domain mapping includes status, stash, and active working-tree diff
  invalidation after stash mutations and partial failures.
- Commit parent selection covers root, ordinary, and merge commits.
- Commit and stash diff parsing retains existing rename, delete, binary,
  mode-only, submodule, long-line, and fallback behavior.

### Real Repository Service Evidence

Use isolated temporary repositories for:

- newest-first stash list ordering across several entries;
- optional stash message;
- tracked, keep-index, include-untracked, staged-only, and validated
  unstaged-only creation;
- ignored files remaining outside every `.07` target;
- Apply on a clean tree without confirmation;
- Apply and Pop on a dirty tree only after current confirmation;
- successful Apply retaining the stash;
- successful Pop removing the preflight-matched stash when no external reflog
  mutation races command execution;
- Pop conflict retaining the stash and refreshing conflict/status truth;
- Drop removing the preflight-matched stash when no external reflog mutation
  races command execution;
- stash renumber between presentation and command invocation rejecting the
  stale action;
- same-repository queue serialization and independent cross-repository
  mutations;
- refresh after successful operations and command failures that may mutate the
  worktree or index;
- commit diff acquisition for root, ordinary, and merge commits;
- stash diff acquisition including recorded untracked content;
- exact-source behavior after branch movement, external commit, external stash
  creation, pop, and drop.

### Runtime And Component Evidence

- Visiting the History tab lazily materializes current History and Stash slices
  through the `.06` coordinator.
- Cached rows remain visible during revalidation and scoped failures.
- Activating a commit or stash row opens the correct captured source pane.
- A working-tree Changes pane is not repurposed by a commit or stash open.
- Terminal focus, sidebar retargeting, branch movement, and stash renumbering do
  not retarget an open captured diff.
- Pane close cancels acquisition and releases renderer/runtime ownership.
- Apply/Pop dirty confirmation and Drop confirmation are dispatched through the
  same action authority as other entry points.
- Wrong-target, stale-generation, and replayed confirmations cannot pass the
  final pre-invocation authorization.
- Started operations refresh status/stash and current visible working-tree
  Changes panes on success and partial failure.
- Remote context starts no local Git read, mutation, watcher, or captured diff.
- User-triggered failures and successes produce bounded Activity/trace evidence
  without sensitive content.

### App-Shell And Hosted Evidence

- History and stash rows expose the required activation and mutation affordances.
- Empty, loading, revalidating, pending, failed, and unavailable states remain
  clear while safe content stays visible.
- The stash-create picker exposes exactly the agreed targets, optional message,
  and Cancel.
- Confirmation dialogs identify the intended action and stash; Drop is
  destructive.
- Read-only commit/stash panes reuse the existing file rail and renderer without
  Working Tree/Staged or file mutation controls.
- Existing WebKit focus, selection, navigation, copy, find, progress, fallback,
  recovery, and teardown behavior remains intact.

### Verification Boundary

Implementation verification should include:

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
git diff --no-index --check /dev/null docs/specs/2026-07-28-ibudo-git-changes-07-design.md
```

The implementation plan must reconcile exact selectors and target membership
with the then-current project. All Swift/Xcode commands use the repository
recipes, shared DerivedData, serial test execution, and disabled code coverage.

Automated verification is agent-owned. Manual visual, picker, confirmation,
keyboard, focus, scrolling, and interaction acceptance in the rebuilt
`IbudoDebug.app` remains user-owned and is not claimed by this specification.

## Exit Criteria Mapping

| Catalog criterion | Design answer |
| --- | --- |
| Recent commits can open captured diff views. | Each row carries a full commit object ID and opens or focuses an exact captured read-only source pane backed by the existing renderer. |
| Stash list shows newest first. | The panel preserves Git's authoritative stash reflog order and never presentation-sorts it. |
| Apply/pop confirms when working tree is dirty. | Current queued preflight defines dirty state, binds confirmation to repo/action/stash/state generation, and revalidates immediately before command invocation. |
| Drop always confirms. | Every Drop requires an exact-target destructive confirmation that cannot be replayed for another stash or generation. |
| Status refreshes after stash operations. | Every started Create/Apply/Pop/Drop submits immediate working-tree and stash refresh on success or possible partial failure, then fans accepted status to visible working-tree diff panes. |

## Reference Lessons Applied

- Git's stash reflog order and full object IDs separate mutable presentation
  selectors from stable captured identity.
- Git's documented Push, Apply, Pop, Drop, and Show semantics define repository
  behavior; Ibudo adds the catalog-required confirmation and refresh policy.
- Zed demonstrates why a stash action must compare the current index/ref with
  captured object identity before mutation. Its editor surface, remote dispatch,
  and unconfirmed destructive actions are not copied.
- Muxy reinforces bounded delimiter-safe history acquisition. Its revert,
  cherry-pick, and broader source-control workflows remain outside `.07`.
- The completed Ibudo Changes pane and refresh coordinator remain authoritative
  over renderer lifecycle, captured repository identity, lazy slice
  materialization, coalescing, stale rejection, and current consumer
  publication.

## Completion Evidence

`git-changes.07` is complete when implementation evidence shows:

```text
The followed local repository's History tab presents bounded recent commits and the current newest-first stash list.
Recent commits and stashes open exact captured read-only diff panes without replacing working-tree Changes panes or retargeting after context changes.
Create Stash exposes the agreed target picker and optional message.
Apply and Pop require current dirty-tree confirmation, while Drop always requires exact-target destructive confirmation.
Every stash mutation uses the per-repository queue, rejects stale stash and confirmation identity at final preflight, and refreshes status/stash after success or possible partial failure.
Last-known-good lists and captured documents survive scoped read, mutation, and renderer failures.
Remote contexts start no local Git work.
Focused automated checks and the debug app build pass, while manual UI acceptance remains user-owned.
```

Completing `.07` must not claim branch workflows, GitHub/PR workflows, remote
Git, file history, stash-branch/copy actions, history pagination, renderer
redesign, or large-repository hardening.
