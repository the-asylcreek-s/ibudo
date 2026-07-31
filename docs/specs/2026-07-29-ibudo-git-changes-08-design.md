# Ibudo Git Changes 08 Design

Date: 2026-07-29

Task: `git-changes.08: Branch Workflows`

## Brainstorm Result

No user-facing clarification is needed before writing this specification.

The catalog, completion tracker, Git and Changes contracts, completed Git-panel
and command-palette work, current implementation, local references, and primary
Git documentation settle the task-level decisions:

- Turn the passive branch summary in the Git-panel header into a searchable,
  panel-owned branch popover for the currently followed local repository.
- Reuse the command palette's typed Root Search model so cached branch rows are
  discoverable there with the same primary-action and secondary-action
  treatment as existing File and SSH Profile rows.
- List local and locally cached remote-tracking branches without fetching.
- Switch with Git's normal working-tree safety: compatible dirty changes may
  move with the switch, but Git must refuse a switch that would overwrite local
  work.
- Create and switch to a new branch from execution-time `HEAD`.
- Checkout an explicitly selected remote-tracking branch by creating a local
  branch with direct upstream tracking.
- Rename only the current attached branch.
- Delete only non-current local branches, always after an exact target-bound
  confirmation, using Git's non-force merged-branch protection.
- Serialize mutations through the existing repository operation queue and
  reconcile state through the existing refresh coordinator.
- Keep worktrees, network operations, force operations, and PR workflows out of
  scope.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for the exact `.08`
  boundary, dependencies, exit criteria, and downstream task.
- `docs/specs/2026-06-02-ibudo-task-completion.md`.
- `docs/specs/2026-06-02-ibudo-git-and-changes-contract-design.md`.
- `docs/architecture-decisions/08-git-and-changes-architecture.md`.
- `docs/architecture-decisions/23-testing-strategy.md`.
- Completed `command-system.03` and `git-changes.03` designs, plans, and
  completion evidence.
- Completed `git-changes.06` and `.07` refresh, picker, mutation,
  confirmation, and failure-recovery seams.
- Current branch/status contracts and parser, repository store, refresh
  service, operation queue, mutation service, refresh coordinator, Git-panel
  model/view, Root Search model, action registry, action handlers, and focused
  tests.
- Existing Rename Pane native input-modal presentation in
  `Ibudo/IbudoAppCommands.swift`.
- Local references under
  `/Users/asyl/Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`.
- Git documentation for
  [`git switch`](https://git-scm.com/docs/git-switch),
  [`git branch`](https://git-scm.com/docs/git-branch),
  [`git for-each-ref`](https://git-scm.com/docs/git-for-each-ref), and
  [`git check-ref-format`](https://git-scm.com/docs/git-check-ref-format).

## Catalog Boundary

The `.08` catalog contract is:

```text
Add branch picker, switch, create, delete, rename current branch,
and remote branch checkout.

Branch switch refuses unsafe dirty-tree cases according to policy.
Create and rename require explicit names.
Delete confirms and disallows deleting current branch.
Remote branch checkout creates local tracking branch.
```

The formal prerequisites are `git-changes.03` and `command-system.03`. Both
are complete.

`git-changes.07` also explicitly unblocks `.08` and is complete. Its
repository-wide pending ownership, target-bound confirmation, refresh, and
failure behavior are reusable implementation seams, not new `.08`
prerequisites.

The broader Git architecture contains later branch-adjacent ideas. Fetch,
pull, push, publish, force push, pull with rebase, worktree management, branch
diffs, stash-to-branch, and GitHub PR workflows are not part of this task.

## Decision

Extend the existing repo-scoped Git state, Git-panel header, Root Search
sources, action routing, mutation service, and refresh coordinator:

```text
followed local repository
  -> repo-scoped branch summary and branch list
       -> current branch or detached HEAD
       -> local branch refs
       -> locally cached remote-tracking refs
  -> Git-panel branch header
       -> transient searchable branch picker
            switch local
            create from the exact submitted search query
            checkout selected remote when the derived name is unambiguous
            delete non-current local
            present rename / Checkout As input
  -> command palette captured repo
       -> typed Branch rows remain inside Root Search
       -> primary action switches or checks out the exact row
       -> secondary actions expose row-valid branch operations
  -> branch input presentation
       -> native modal captures repo, context, ref, and proposed name
       -> explicit submit dispatches paired mutation action
  -> branch mutation
       -> current repo and exact ref preflight
       -> target-bound confirmation when deleting
       -> GitOperationQueue
       -> GitRepositoryMutationService
       -> GitRefreshCoordinator
            branch list and current branch
            working-tree status
            recent history when materialized
            visible working-tree diffs
```

Branch state remains repo-scoped derived Git state. Picker state is transient
UI state. Views and Root Search sources render typed state and dispatch
actions; they never parse Git output or execute commands.

## Scope

Included:

- Make the current branch summary in the Git-panel header interactive.
- Open one transient searchable branch picker scoped to the repository
  captured when the flow opens.
- Show current branch or detached `HEAD` explicitly.
- List local branches and locally cached remote-tracking branches in one
  integrated branch list.
- Mark the current local branch and branches checked out in another linked
  worktree when Git reports that state.
- Search by local name, remote-qualified name, and upstream name.
- Add typed branch rows with primary and secondary actions to Root Search for
  the palette's captured local repository.
- Present native input modals for Rename Current Branch and Checkout As through
  separate presentation actions.
- Switch to a selected local branch.
- Create and switch to a new branch from execution-time `HEAD`.
- Checkout an explicitly selected remote-tracking branch by creating a direct
  local tracking branch.
- Rename the current attached branch.
- Delete a selected non-current local branch after confirmation.
- Validate explicit names with Git's branch-name rules.
- Serialize branch mutations with the existing repository operation queue.
- Revalidate repo, ref, current-branch, collision, worktree, and confirmation
  authority immediately before mutation.
- Refresh branch, status, history, and active working-tree diff state after a
  started branch mutation.
- Preserve last-known-good branch rows during revalidation and read failure.
- Surface structured inline feedback, Activity Events, and bounded runtime
  traces.
- Add focused automated evidence and rebuild the debug app.

Excluded:

- Automatic fetch before or while opening the picker.
- Any implicit network request.
- Fetch, pull, push, publish, upstream editing, or remote configuration.
- Deleting a server-side remote branch.
- Deleting a remote-tracking ref as a substitute for server-side deletion.
- Force switch, force create, force rename, or force delete.
- `git switch --discard-changes`, `git switch --merge`, automatic stash, or
  automatic reset.
- Creating from an arbitrary commit, tag, branch, or picker-selected base.
- Detached checkout or commit checkout.
- Rename of a non-current branch.
- Batch branch deletion.
- Branch descriptions, copy branch, or previous-branch shortcuts.
- Worktree create, open, move, lock, prune, repair, or remove.
- Ignoring Git's other-worktree protections.
- Branch/range diff sources or branch comparison.
- Stash-to-branch workflows.
- GitHub, PR, `gh`, or `.09` behavior.
- Remote Git execution or running local `git -C` against SSH paths.
- Durable branch-list snapshots, picker query, mutation tasks, or
  confirmation tokens.
- Pagination, recency ranking, or speculative large-ref optimization.

## Route Through Completed Work

Use completed work directly:

- `GitFocusedRepoRuntimeModel` remains follow-mode authority for the active
  workspace tab, source pane, canonical repository, context generation, and
  last-known-good state.
- `GitRepositoryStore` remains the canonical per-repository cache and
  generation guard.
- `GitRepositoryRefreshService` remains the only branch-list and current-state
  acquisition path.
- `GitRepositoryWatchService` and `GitRefreshRoutingPolicy` continue to turn
  `HEAD`, refs, packed-refs, index, and worktree changes into coalesced refresh
  work.
- `GitRepositoryMutationService` and `GitOperationQueue` remain the only local
  branch mutation authority.
- `GitRefreshCoordinator` remains the only post-mutation refresh fan-out path.
- `GitPanelModel` and `GitPanelTransientState` remain the Git-panel projection
  and transient interaction boundaries.
- App-shell branch-modal presentation state owns the captured request/context,
  native input-alert lifecycle, pending state, and focus restoration, following
  the existing Rename Pane modal convention.
- `ActionRegistry`, `ActionDispatcher`, `GitActionHandlers`, and the existing
  action-side-effect model remain the only user-intent dispatch path.
- `RootSearchRow`, `RootSearchResultKind.gitBranch`, `RootSearchAction`, and
  `RootSearchEngine` remain the command-palette presentation and search
  boundary.
- Existing inline failure, Activity Event, and runtime trace infrastructure
  carry branch outcomes.
- Existing app-shell focus restoration and native alert/popover conventions
  carry picker and branch-input-modal lifecycle.

Do not route watcher events, read refreshes, or post-mutation reconciliation
through the action dispatcher. Actions authorize user intent; the refresh
coordinator owns repository reconciliation.

## Branch State And Acquisition

Extend repo-scoped state with typed branch entries separate from the current
branch summary:

```text
GitBranchEntry
  fullRefName
  displayName
  kind(local | remoteTracking)
  objectID
  remoteName?
  upstreamFullRefName?
  upstreamDisplayName?
  isCurrent
  checkedOutWorktreePath?
```

`fullRefName` is the stable row and action identity:

- local: `refs/heads/<name>`;
- remote-tracking: `refs/remotes/<remote>/<name>`.

The object ID is typed acquisition metadata, not the logical branch identity.
Branch tips are expected to move. A switch continues to mean “switch to this
named branch,” not “detach at the object shown when the picker opened.”

Acquire branch entries with a machine-readable `git for-each-ref` format over
`refs/heads` and `refs/remotes`. Parse explicit separators, full ref name,
object ID, upstream, `HEAD`, symbolic-ref, and worktree-path fields. Do not
parse colorized or column-formatted `git branch` output.

Exclude symbolic remote `HEAD` aliases such as `origin/HEAD` from selectable
remote rows. Preserve duplicate branch leaf names across remotes as distinct
remote-qualified rows.

The existing porcelain-v2 status read remains authoritative for current
branch, detached `HEAD`, upstream, and ahead/behind summary. Branch-list reads
must not replace status parsing.

Add a branch-list refresh slice so branch-list failure can retain last-known
good rows without failing an otherwise successful working-tree/status read.
For a followed Git-panel repository, the branch slice is presented alongside
the working-tree slice because both the header picker and captured command
palette consume it.

Refresh routing must include the branch slice for:

- `HEAD` replacement;
- refs-directory change;
- packed-refs change;
- unknown or dropped watcher detail;
- manual full refresh;
- branch mutation completion.

No branch read performs a fetch. Remote rows represent local remote-tracking
refs already present in the repository.

## UI Expectations

Branch workflows have two distinct presentation surfaces. They share typed
repository state and mutation actions, but they do not open or redirect one
another.

### Git-Panel Branch Popover

The branch control in the Git-panel repository header is the only control that
opens the branch picker. The picker is a native transient popover anchored to
that control and owned by the Git panel:

- it is visually attached to the branch control;
- it remains within the Git-panel interaction context;
- it is not a centered application modal, sheet, command-palette replacement,
  or window-wide overlay;
- opening it does not move focus to another workspace surface;
- closing it returns focus to the branch control or the previously focused
  Git-panel element;
- it uses Ibudo's existing Gruvbox, Maple Mono, translucent-region, spacing,
  corner-radius, separator, and control-density conventions;
- it presents one searchable list containing local and remote-tracking
  branches, plus the create affordance, mutation feedback, and row actions,
  without reproducing the surrounding application chrome inside the popover;
- it follows the Popover Layout And Focus contract below.

The panel may evolve the exact popover density through the UI spike, but the
anchor, ownership, and non-modal behavior are fixed.

#### Popover Layout And Focus

The popover layout is:

```text
popover header
bounded scrolling branch list
fixed search input
```

The branch list is one integrated visual list:

- the current branch appears first;
- remaining local and remote-tracking branches appear together by display
  name;
- there are no Local or Remote section headers;
- every row uses one leading SF Symbol for its most relevant state:
  - `checkmark` for the current branch;
  - `arrow.trianglehead.branch` for an available local branch;
  - `suitcase.fill` for a branch checked out in another linked worktree;
  - `cloud.fill` for a remote-tracking branch;
- Current, Local, Remote, and Worktree do not appear as trailing row text.

The search input is a fixed footer outside the branch list's scroll view. It
does not move when branch rows scroll. The branch-list scroll view has an
explicit maximum height derived from the available Git-panel and screen
geometry, so the popover grows only to that bound and then scrolls its rows.
Filtering to fewer rows may reduce the popover height.

Opening the popover immediately makes the search input first responder, using
the same focus behavior as the command palette's secondary-action popover.
Typing therefore filters without an additional click. Closing the popover
restores focus according to the Git-panel ownership rule above.

#### Git-Panel Row Actions

The Git-panel popover uses the same domain actions as Root Search, but owns its
own row presentation:

| Row or control | Primary action | Secondary actions |
| --- | --- | --- |
| New Branch or unmatched search query | Create and switch using the exact submitted search query | None |
| Current local branch | No-op | Open Rename Current Branch Modal |
| Other available local branch | Switch to the exact full local ref | Delete Branch |
| Local branch in another worktree | Unavailable | No mutating action |
| Remote-tracking branch with a free derived local name | Checkout the exact remote ref with direct tracking | Open Checkout Remote Branch Modal (`Checkout As…`) |
| Remote-tracking branch already tracked by the derived-name local branch | Switch to that exact local branch | Open Checkout Remote Branch Modal (`Checkout As…`) |
| Remote-tracking branch with a conflicting derived local branch | Unavailable | Open Checkout Remote Branch Modal (`Checkout As…`) |

Primary row activation dispatches the action shown above. An ellipsis or
equivalent native row-menu affordance exposes secondary actions. Create Branch
uses the fixed search field as its explicit name input and dispatches
`git.create_branch` directly. Selecting a name-requiring secondary action
dispatches its presentation action; it never performs the Git mutation
directly.

#### Branch Input Modals

Rename Current Branch and Checkout Remote Branch As use native application-
modal input alerts matching the existing Rename Pane presentation: an
`NSAlert`-style modal with an accessory `NSTextField`, focused input, a primary
submit button, and Cancel.

Each modal input workflow has two stable actions:

```text
presentation action
  -> capture repository, context generation, target ref, and proposed name
  -> close the source popover or palette
  -> open the native input modal

mutation action
  -> receive the immutable captured identity plus submitted explicit name
  -> validate and run final queued preflight
  -> start the Git mutation
```

The action pairs are:

| Workflow | Presentation action | Mutation action |
| --- | --- | --- |
| Rename Current Branch | `git.open_rename_current_branch_modal` | `git.rename_current_branch` |
| Checkout Remote Branch As | `git.open_checkout_remote_branch_modal` | `git.checkout_remote_branch` |

Presentation actions do not mutate Git, enter the repository operation queue,
or record a branch-mutation Activity Event. Submitting the modal dispatches the
paired mutation action with the exact captured repository and target identity.

The Rename modal prefills the current branch display name. The Checkout As
modal prefills the derived local name and shows the exact remote-tracking ref.

Submitting disables conflicting modal controls and keeps the modal presented
while the paired mutation action is pending. Validation, preflight, or Git
failure keeps the modal open with the submitted name and actionable feedback.
Success closes the modal. No presentation action automatically retries or
dispatches a second mutation.

The presentation action dismisses the originating Git-panel popover or command
palette before opening the modal. Cancel starts no mutation and restores focus
to the originating surface's captured focus target; it does not reopen a stale
popover or palette. Repository retargeting or context-generation change while
the modal is open invalidates submission and requires reopening the flow.

These presentation actions exist only as secondary actions on compatible typed
Branch rows. Root Search must not expose either as a generic Command row.

### Command-Palette Branch Rows

Root Search presents cached branches as typed `Branch` rows using the same
row model as existing File and SSH Profile results. The palette never opens,
focuses, or reveals the Git-panel popover.

Every branch row has one primary-action slot and the existing secondary-action
list affordance:

| Row | Primary action | Secondary actions |
| --- | --- | --- |
| Current local branch | Unavailable because the branch is already current | Open Rename Current Branch Modal |
| Other available local branch | Switch to the exact full local ref | Delete Branch |
| Local branch in another worktree | Unavailable | No mutating action |
| Remote-tracking branch with a free derived local name | Checkout the exact remote ref with direct tracking | Open Checkout Remote Branch Modal (`Checkout As…`) |
| Remote-tracking branch already tracked by the derived local branch | Switch to that exact local branch | Open Checkout Remote Branch Modal (`Checkout As…`) |
| Remote-tracking branch with a conflicting derived local branch | Unavailable because checkout requires another name | Open Checkout Remote Branch Modal (`Checkout As…`) |

Secondary actions use the command palette's existing action-list presentation.
Name-requiring entries dispatch the presentation actions defined above, which
dismiss the palette before showing the input modal. They do not introduce
nested branch pickers. Availability, confirmation, final preflight, queueing,
mutation, and refresh behavior remain owned by the same domain actions used by
the Git panel.

Create Branch remains a Git-panel popover affordance. Root Search does not add
a Create Branch row, a branch-modal command, or a generic `Switch Branch…` or
`Open Branch Picker…` command.

## Branch Picker

The branch name in the Git-panel header becomes a button. It opens the native
panel-owned popover defined by UI Expectations for the currently followed
local repository.

The picker contains:

```text
Search branches

Branches
  current branch first
  remaining local and remote-tracking branches together by display name

New Branch
```

Rows show:

- branch name;
- one leading state icon:
  - checkmark for the current branch;
  - `arrow.trianglehead.branch` for an available local branch;
  - `suitcase.fill` for a branch checked out in another linked worktree;
  - `cloud.fill` for a remote-tracking branch;
- upstream or remote qualification where useful;
- no trailing Current, Local, Remote, or Worktree text label.

The fixed search footer receives focus immediately when the popover opens. Only
the bounded branch-list region scrolls.

The picker states are:

- first load;
- ready;
- no local branches;
- no remote-tracking branches;
- detached `HEAD`;
- background or manual revalidation with last safe rows retained;
- one repository branch mutation pending;
- branch-list failure with last safe rows retained;
- repository unavailable;
- remote Git unavailable.

Opening captures repository, workspace/tab/source-pane, and context-generation
identity. Later focus movement or Git-panel retargeting must not redirect an
already-open flow. If that captured context is no longer current when a
mutation is requested, close or invalidate the flow and require a new one.

Search query, selection, and pending delete confirmation reset when the picker
closes or changes repository. Escape closes the picker. Dispatching an exact
local-branch switch or direct remote-tracking checkout closes the picker
immediately after the request is accepted for dispatch; later command or
reconciliation failure appears in the Git panel.
Dispatching a branch input presentation action captures the target identity,
closes the picker, and opens the corresponding modal. Successful creation or
Checkout As closes its modal after the operation succeeds; a failure keeps the
active picker or modal open with actionable feedback. Successful deletion keeps
the picker open on refreshed rows.

While a branch mutation is pending for the repository, conflicting branch
mutations are unavailable across panels and palette flows. Search and
read-only navigation remain available.

## Command Palette

`command-system.03` reserved `RootSearchResultKind.gitBranch` for this task.
Use it rather than encoding branches as generic command rows.

For the palette's captured local repository:

- cached local and remote-tracking branches appear as typed `Branch` rows when
  the captured repository's branch slice is available;
- a local row's primary action switches that exact local ref;
- a remote row's primary action checks out that exact remote-tracking ref when
  its derived local name is free, switches that derived-name local branch when
  it already tracks the exact remote ref, or is unavailable when the derived
  name collides;
- the palette's existing secondary-action list exposes Open Rename Current
  Branch Modal, Delete Branch, or Open Checkout Remote Branch Modal
  (`Checkout As…`) only when valid for that exact row;
- current and unavailable other-worktree rows do not dispatch;
- presentation and mutation payloads carry canonical repository identity and
  full ref identity where applicable, not only a display label.

Root Search sources derive rows from typed cached state. They do not start Git
commands, refresh repositories, or decide confirmation.

If branch state is unavailable for the captured repository, Root Search shows
no branch rows. It does not open the Git panel or start a branch read. Do not
display stale rows from a different captured repository.

## Switch Local Branch

Selecting a non-current local row requests a plain Git switch to that local
branch.

Policy:

- Do not require an entirely clean working tree.
- Let Git carry compatible staged and unstaged changes across the switch.
- Let Git refuse when the target would overwrite or lose local changes.
- Never add force, discard, merge, reset, or automatic stash flags.
- Do not confirm a normal switch.
- Treat selecting the current branch as a no-op.
- Refuse a branch checked out in another linked worktree; do not override
  Git's protection.

Immediately before the queued command:

- validate the canonical repository and captured action context;
- resolve the exact full local ref;
- verify that it still exists and is a local branch;
- verify that it is not now current;
- recheck linked-worktree occupancy;
- reject a stale, missing, retargeted, or wrong-kind selection.

A branch tip moving while the picker is open does not by itself invalidate the
selection. Git command failure remains authoritative after the final preflight;
Ibudo must not retry against a different target.

## Create Branch

The fixed popover search field is the Create Branch name input. Activating
`New Branch` for an unmatched query dispatches `git.create_branch` directly
with the captured repository identity and the exact submitted query. The
submitted name is explicit, non-empty, and not silently replaced with a
generated alternative.

Validation:

- reject an empty name or one with leading or trailing whitespace rather than
  silently changing the submitted name;
- validate with `git check-ref-format --branch`;
- reject previous-checkout shorthand or any validation result that does not
  equal the submitted explicit name;
- reject an existing local branch;
- pass the name as a separate process argument.

Creation means create and switch from execution-time `HEAD` in one
transactional Git switch operation. It does not create an inactive branch.

Do not expose force-create or an arbitrary start point. In detached `HEAD`,
creation is available and anchors the current detached commit when Git permits
it. Working-tree safety is the same as local switching.

If the branch appears externally between validation and execution, surface
Git's collision error and refresh. Do not generate a suffixed name.

## Remote Branch Checkout

Remote checkout operates only on locally cached remote-tracking refs. Selecting
`refs/remotes/<remote>/<branch>` never fetches.

The default local name is the remote branch path after the remote component,
preserving nested names. The UI shows the exact selected remote and the local
name that will be created.

Before execution:

- revalidate the exact remote-tracking full ref and remote component;
- reject a symbolic remote `HEAD` row;
- revalidate the local name with the same explicit branch-name rules;
- check for a local-name collision;
- recheck captured repository and context identity.

Behavior:

- When the local name is free, create and switch to it with direct upstream
  tracking to the explicitly selected remote ref.
- When the derived-name local branch already exists and tracks that exact
  remote ref, route to that exact local-branch switch rather than changing its
  configuration.
- When the derived local name exists with no upstream or a different upstream,
  require an explicit different local name through
  `git.open_checkout_remote_branch_modal`.
- A differently named local branch that tracks the selected remote ref does not
  redirect checkout. If the derived local name is free, create it with direct
  tracking as requested.
- Never silently prefer `origin`, use Git's remote guessing, rewrite an
  existing branch's upstream, or reset an existing branch.

The dirty-tree policy is the same as local switching. A stale or deleted
remote-tracking ref is an actionable failure followed by branch refresh.

## Rename Current Branch

Rename is available only when `HEAD` is attached to a named local branch.

`git.open_rename_current_branch_modal` captures the exact current full ref and
opens the prefilled modal. Modal submission dispatches
`git.rename_current_branch`. Before mutation, revalidate that the repository is
unchanged and the same branch is still current. If `HEAD` detached or changed
branches, reject the stale request.

The new name:

- is explicit and non-empty;
- uses the same Git-backed validation as branch creation;
- must not collide with an existing local branch;
- is passed to non-force current-branch rename.

Use Git's normal rename semantics so branch configuration and reflog move with
the branch. Do not rename remote refs or offer force overwrite.

Rename does not require destructive confirmation.

## Delete Local Branch

Delete is available only for a non-current local branch.

Every delete requires an exact target-bound confirmation naming the branch.
The confirmation authority is scoped to:

```text
repositoryID
full local ref
confirmed object ID
action ID
single dispatch
```

Before showing the prompt and again immediately before the queued command:

- validate captured repository and context identity;
- resolve the exact local ref;
- resolve its current object ID and require the final queued preflight to match
  the object ID that was confirmed;
- reject a remote-tracking row;
- reject the current branch;
- reject a branch checked out in another linked worktree;
- reject missing or changed selection identity.

Use non-force `git branch -d`. Git must refuse an unmerged branch according to
its upstream, or `HEAD` when no upstream exists. Surface that refusal with
actionable wording.

Force delete is excluded. A refusal does not open an automatic force-delete
escalation. Server-side remote deletion and remote-tracking-ref deletion are
also excluded.

After confirmation, a repo retarget, target change, or current-branch change
invalidates the request. Confirmation is not reusable for another branch or
another attempt. If the branch tip moves between confirmation and final
preflight, refresh and require a new confirmation rather than deleting a
different revision under the same ref name.

## Action Identity And Captured Context

Repository identity has one consistent owner:

- every branch presentation and mutation `ActionRequest` payload carries the
  typed canonical repository identity, including the repository-store key and
  canonical local root;
- the dispatcher separately receives the immutable captured
  `ActionContextSnapshot`, which owns workspace, tab, source pane, focused
  window, and context-generation identity;
- action handlers never reconstruct the target repository from current focus
  after dispatch;
- final preflight requires the payload repository identity to match the
  repository still authorized by the captured context.

Presentation actions store both the request payload and captured context in
transient branch-modal state. Modal submission builds the paired mutation
request by preserving that exact repository, ref, and context identity and
adding only the user's explicit submitted name. Later focus movement cannot
retarget the modal or its mutation request.

This identity contract applies equally to Git-panel controls, Root Search
primary actions, Root Search secondary actions, menus, and future shortcuts.

## Mutation Ownership And Stale Safety

All branch mutations use `GitOperationFamily.branch` and the existing
per-repository `GitOperationQueue`.

Required final queued preflight:

```text
canonical repo still matches
captured context still authorizes that repo
full ref still exists with expected local/remote kind
current HEAD still satisfies action-specific rules
linked-worktree state still permits the action
destination name is still valid and free when required
delete confirmation still matches exact ref and object ID
```

The preflight protects Ibudo from stale cached state. It cannot make external
Git processes atomic with Ibudo. If an external process changes refs after the
preflight, accept Git's command result as authoritative, do not retry, and
refresh from repository truth.

Do not optimistically publish a new current branch or remove/rename rows before
Git succeeds.

## Refresh And Failure Behavior

Every started branch mutation returns or synthesizes refresh intent for:

- branch list and current branch;
- working-tree status;
- recent history when materialized;
- active working-tree Changes diffs.

The refresh coordinator performs the fan-out. Branch actions do not call
individual views or renderer handles.

Refresh after command failure when the command started, because repository
state may have changed externally or before failure became observable. A
preflight rejection that starts no Git mutation refreshes only the stale slice
needed to recover the flow.

Successful branch change invalidates visible working-tree diff acquisition.
Captured commit and stash diff panes remain bound to their immutable object
identity and do not retarget to the new branch.

Failure policy:

- keep last-known-good branch rows during read failure;
- after local-switch or direct remote-checkout failure, report in the Git panel
  because its picker has already dismissed; keep the picker open after other
  recoverable direct row-mutation failures;
- keep a branch input modal open after its recoverable validation, preflight,
  or mutation failure;
- show concise inline feedback in the picker, branch input modal, or Git panel;
- record every started branch mutation success or failure as an Activity
  Event;
- record bounded action, operation, and refresh trace attributes;
- never put full command output, repository content, or unbounded branch names
  into traces;
- do not auto-retry mutations.

Expected failures include invalid names, collisions, stale refs, current-branch
delete, other-worktree occupancy, unsafe dirty-tree switch, unmerged delete,
Git lock failure, timeout, cancellation, and repository disappearance.

## Persistence And Restore

Branch lists are rebuildable repository cache state, not durable session
authority.

Do not persist:

- branch rows or object IDs;
- picker query or selected row;
- branch input modal state or rename/Checkout As drafts;
- pending mutation state;
- confirmation authority;
- watcher generations.

On app restore, the Git panel follows the existing focused-repository contract
and reacquires branch state from Git. No branch picker reopens automatically.

## Actions

Add stable actions through the existing registry and dispatcher:

| Action | Purpose | Payload |
| --- | --- | --- |
| `git.create_branch` | Create and switch from `HEAD` | repository identity and explicit name |
| `git.open_rename_current_branch_modal` | Present Rename Current Branch input | repository identity and captured current full ref |
| `git.rename_current_branch` | Rename captured current branch | repository identity, captured current full ref, and explicit new name |
| `git.open_checkout_remote_branch_modal` | Present Checkout As input | repository identity, full remote ref, and proposed local name |
| `git.checkout_remote_branch` | Create direct-tracking local branch | repository identity, full remote ref, and explicit local name |
| `git.switch_branch` | Switch exact local ref | repository identity and full local ref identity |
| `git.delete_branch` | Delete exact non-current local ref | repository identity, full local ref, and captured object ID |

The two `git.open_*_modal` actions declare only a transient UI-presentation
side effect. They do not declare external-state mutation or record a
branch-mutation Activity Event. The five mutating actions declare
external-state side effects and record Activity Events. `git.delete_branch`
uses domain-owned, target-bound confirmation because its prompt and final
validity depend on live branch state.

Availability must distinguish:

- missing resolved local repository;
- remote Git unavailable;
- detached `HEAD`;
- current row;
- wrong ref kind;
- branch mutation pending;
- other-worktree occupancy;
- missing or invalid explicit name;
- stale captured context.

Presentation-action availability requires the captured repository and
action-specific target to be valid, but does not require the user-entered name
before opening the modal. The paired mutation action additionally requires and
validates the submitted explicit name.

Picker controls, branch Root Search primary and secondary actions, menus, and
future shortcuts dispatch the presentation or mutation actions defined above.
None receives a private presentation or mutation path.

## Tests And Verification

### Pure Contract And Parser Tests

Add SwiftPM coverage for:

- local and remote-tracking ref parsing;
- full ref identity and display-name derivation;
- symbolic remote `HEAD` exclusion;
- duplicate leaf names across remotes;
- current, upstream, gone-upstream, detached, and other-worktree metadata;
- unusual valid branch names and invalid formats;
- malformed or partial machine output;
- branch slice store generations and last-known-good retention;
- watcher and mutation refresh routing for branch state;
- Root Search branch rows and exact payload identity;
- presentation-action and mutation-action schemas preserve canonical
  repository and full-ref identity.

### Real Temporary-Repository Service Tests

Use disposable local repositories to prove:

- clean local switch;
- dirty but compatible switch succeeds;
- dirty overwrite-risk switch is refused without data loss;
- create-and-switch from attached and detached `HEAD`;
- invalid-name and collision refusal;
- current-branch rename and collision refusal;
- non-current merged delete succeeds;
- current, unmerged, and other-worktree delete refuse;
- remote-tracking checkout creates direct upstream tracking;
- exact remote selection with duplicate names across remotes;
- derived-name same-upstream local collision routes to that local switch;
- a differently named local branch tracking the selected remote does not
  redirect checkout when the derived local name is free;
- conflicting local collision requires another name;
- missing or changed refs fail safely;
- per-repository queue ordering and cross-repository independence;
- expected refresh domains and structured failures.

Do not add network-dependent tests.

### Command And Runtime Tests

Cover:

- descriptor metadata, payload schemas, availability, and Activity recording;
- panel controls and palette row actions dispatch through the same mapped
  presentation and mutation actions;
- the Git-panel Create Branch row dispatches `git.create_branch` directly with
  the exact submitted search query;
- Rename and Checkout As controls dispatch only their presentation action, and
  only modal submission dispatches the paired mutation action;
- modal presentation actions are row-bound secondary actions and never generic
  Root Search Command rows;
- presentation actions record no branch-mutation Activity Event and start no
  Git command;
- modal submission preserves the original repository identity, target ref, and
  captured `ActionContextSnapshot` after focus movement;
- captured-repository and generation checks;
- picker or palette repo retarget during queued work;
- repository-wide pending ownership across tabs and detached windows;
- exact delete confirmation, cancellation, replay, and mismatch rejection;
- no command after preflight refusal;
- last-known-good branch rows after refresh failure;
- branch/status/history/diff refresh fan-out;
- branch header updates only after accepted refresh;
- remote and SSH Git contexts remain unavailable.

### Component And App-Hosted Tests

Use component coverage for:

- branch header opens the anchored panel-owned popover;
- search, keyboard selection, integrated local/remote ordering, and leading
  current/local/worktree/remote state icons;
- search receives first responder immediately, remains fixed while the bounded
  branch-list viewport scrolls, and restores focus when the popover closes;
- loading, empty, detached, revalidating, failed, and pending states;
- the Git-panel primary/secondary row-action matrix for current, local,
  other-worktree, remote-free, remote-tracked, and remote-collision rows;
- Create Branch direct submission from the fixed search field;
- Rename Current Branch and Checkout As modal presentation, prefill,
  validation, pending, failure, success, and cancellation;
- Root Search Branch rows use direct primary actions and the existing
  secondary-action list without opening the Git-panel popover, and
  name-requiring secondary actions dismiss the palette before their modal;
- direct local-switch or remote-checkout failure appears in the Git panel after
  immediate picker dismissal; other recoverable failures keep the applicable
  picker or branch input modal usable;
- success close/retain behavior;
- accessibility labels and focus return.

Use app-hosted coverage for native branch-input modal focus, key-window
ownership, modal/palette dismissal ordering, focus restoration, and
detached-window palette routing. Keep other component behavior app-unhosted.

### Build And Manual Verification

Agent-owned verification:

- focused SwiftPM suites;
- focused Xcode component/runtime suites where required;
- `just build-debug-app`;
- repository-wide SwiftLint `file_length` check after Swift changes;
- formatting and whitespace checks required by the implementation plan.

User-owned verification:

- picker placement and density;
- search and keyboard feel;
- focus restoration;
- long and duplicate branch-name readability;
- pending and failure feedback clarity;
- destructive confirmation wording and acceptance.

## Acceptance Criteria

`git-changes.08` is complete when:

- The Git-panel branch summary opens a searchable, anchored, panel-owned
  popover for its captured local repository.
- Local and locally cached remote-tracking branches share one visual list but
  remain distinct through their leading icon and full ref identity.
- The command palette exposes typed Branch rows for its captured repository,
  with direct primary actions and the existing secondary-action list, without
  opening or focusing the Git-panel popover.
- Create Branch is available only from the Git-panel popover and dispatches
  directly from its exact submitted search query; it has no presentation modal
  and no Root Search row or command.
- Rename and Checkout As use separate modal-presentation and Git-mutation
  actions; opening a modal starts no Git command, and only explicit modal
  submission dispatches the paired mutation.
- Every branch presentation and mutation request preserves canonical
  repository identity, exact ref identity where applicable, and its captured
  action context through final preflight.
- A local switch carries compatible dirt and refuses overwrite-risk dirt
  without force, discard, merge, reset, or automatic stash.
- Create requires a valid explicit name and atomically creates and switches
  from execution-time `HEAD`.
- Remote checkout uses the explicitly selected remote ref and creates direct
  local tracking without fetching or guessing.
- Rename requires a valid explicit name and affects only the captured current
  attached branch.
- Delete always confirms, never deletes the current or another-worktree branch,
  and uses non-force merged-branch protection.
- Stale, retargeted, missing, wrong-kind, and collision cases execute no
  unintended branch mutation.
- All branch mutations use the repository operation queue and refresh through
  the coordinator.
- Read and mutation failures preserve last-known-good UI where safe and produce
  actionable inline, Activity Event, and trace evidence.
- Focused automated evidence passes, the debug app builds, and manual UI
  acceptance remains explicitly user-owned.

## Deferred Work

Remain deferred:

- GitHub PR workflows in `git-changes.09`;
- fetch, pull, push, publish, and other network sync actions;
- force branch operations;
- server-side remote branch deletion;
- arbitrary-base branch creation;
- worktree workflows;
- branch/range diffs;
- stash-to-branch;
- remote Git execution;
- branch pagination, recency ranking, or large-repository tuning without
  evidence.
