# Ibudo Git Changes 10 Design

Date: 2026-08-08

Task: `git-changes.10: Git Network Sync Workflows`

## Brainstorm Result

No user-facing clarification is needed before writing this specification.

The Git architecture, completed `.03` through `.09` work, current source and
tests, local references, and primary Git documentation settle the task-level
decisions:

- Add explicit Fetch, Pull, Push, and Publish actions to the followed local
  repository's Git sidebar.
- Keep manual Refresh local-only. Network access occurs only after an explicit
  Fetch, Pull, Push, or Publish action.
- Pull the current attached branch from its exact configured upstream and
  preserve the user's Git pull configuration.
- Push the current attached branch to its exact configured upstream. Publish a
  same-name branch only after an exact remote has been selected.
- Use the only configured remote when selection is unambiguous, but never assume
  `origin`; invoke no shell, force operation, automatic mutation retry, or local
  Git against an SSH/remote context.
- Serialize remote work through the existing repository operation queue,
  revalidate exact authority inside the queue, and refresh repository truth
  after every started command, including failures and cancellation.
- Reuse configured credential helpers and askpass integrations without opening
  a terminal prompt or adding credential storage to Ibudo.
- Keep force push, pull-with-rebase as a separate action, remote management,
  automatic fetch, and a combined one-click Sync action out of this task.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` and
  `docs/specs/2026-06-02-ibudo-task-completion.md`.
- `docs/specs/2026-06-02-ibudo-git-and-changes-contract-design.md`.
- `docs/architecture-decisions/08-git-and-changes-architecture.md`.
- Completed `git-changes.03`, `.06`, `.08`, and `.09` designs, plans, and
  completion evidence.
- Current Git contracts, branch/status parsers, command runner, repository
  store, operation queue, refresh coordinator, focused-repository mutation
  coordinator, action registry, Git-panel model/view, GitHub push flow, and
  focused tests.
- Local references under
  `/Users/asyl/Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`. Zed and
  Muxy supplied relevant comparison points; the other inspected references did
  not contain a material Git-sidebar sync precedent.
- Primary Git documentation for
  [`git fetch`](https://git-scm.com/docs/git-fetch),
  [`git pull`](https://git-scm.com/docs/git-pull),
  [`git push`](https://git-scm.com/docs/git-push),
  [`git status`](https://git-scm.com/docs/git-status),
  [`git for-each-ref`](https://git-scm.com/docs/git-for-each-ref), and
  [Git credentials](https://git-scm.com/docs/gitcredentials).

## Catalog Boundary Repair

The current task catalog references `git-changes.10` as downstream work but
contains no `.10` heading or exit criteria. The `.05` completion record uses the
historical title `Commit And Push Flow`. Commit shipped in `.03`, while `.03`,
`.06`, `.08`, and `.09` explicitly defer general fetch, pull, push, and publish
work.

This specification therefore retains the `.10` identity and narrows its current
name to `Git Network Sync Workflows`. It does not edit the catalog or completion
tracker. Those documents should be aligned when the implementation plan is
accepted, without reviving already-completed commit scope or stale historical
task labels.

The recovered boundary is:

```text
Add explicit Fetch, Pull, Push, and Publish workflows to the followed local
repository's Git sidebar.

Network actions use exact local branch, remote, and upstream authority.
No action guesses a remote or performs force, automatic, or remote-SSH Git.
Started operations refresh local truth and expose actionable outcomes.
```

## Decision

Add a small remote-sync domain over the existing local Git foundation:

```text
followed local repository + captured ActionContextSnapshot
  -> cached sync presentation
       configured remote names
       current branch/upstream and cached ahead/behind
       pending action and last outcome
  -> explicit git.fetch / git.pull / git.push / git.publish action
  -> live GitRemoteSyncAuthority acquisition
       canonical repository
       context generation
       exact local full ref and object ID
       exact upstream remote and remote-side full ref when present
  -> final preflight inside GitOperationQueue
  -> GitRemoteSyncService
       bounded non-interactive Git CLI execution
       structured result and post-start reconciliation
  -> GitRefreshCoordinator
       branch, status, history, active diff, and relevant PR refresh
  -> current Git-panel publication, Activity Event, and runtime trace
```

`GitRemoteSyncService` owns network command construction and outcome
classification. It is not a second repository store, a forge abstraction, a
credential manager, or a general process framework.

Views render typed state and dispatch registered actions. They do not resolve
remotes, construct refspecs, parse Git output, or launch processes.

## Scope

Included:

- Add registered `git.fetch`, `git.pull`, `git.push`, and `git.publish` actions.
- Add a compact Sync row to the existing Git-panel header.
- Keep the existing local Refresh button separate from Fetch.
- Show the existing cached ahead/behind counts as locally known upstream state.
- Acquire configured remote names during the existing branch slice refresh.
- Resolve exact current-branch and upstream authority before each network action.
- Fetch the current upstream remote when one exists.
- Fetch the only configured remote directly when no upstream exists.
- Present an exact remote picker when Fetch or Publish has multiple eligible
  remotes and no upstream selects one.
- Pull the attached current branch from its exact configured upstream.
- Push the attached current branch to its exact configured upstream.
- Publish an attached no-upstream branch to the selected remote under the same
  branch name and set that exact upstream.
- Preserve normal non-force Git rejection and the user's pull configuration.
- Serialize all four actions per repository while preserving cross-repository
  concurrency.
- Revalidate repository, context generation, branch, local object, remote, and
  upstream identity immediately before execution.
- Close command stdin, prevent terminal prompting, retain configured credential
  helper and askpass behavior, and bound output and execution time.
- Refresh affected local and GitHub state after every started command.
- Surface pending, succeeded, rejected, authentication-required,
  needs-user-action, cancelled, timed-out, stale, and unresolved outcomes.
- Add focused service, parser, policy, runtime, action, and UI-model evidence.

Excluded:

- Commit or amend changes; normal commit already belongs to `.03`.
- A combined Sync action or inferred fetch-then-pull/push sequence.
- Automatic fetch on panel open, branch-picker open, focus, timer, or idle.
- Fetch All, prune, prune-tags, explicit tag workflows, or background polling.
- Pull With Rebase as a separate action. A configured `pull.rebase` remains
  respected by ordinary Pull.
- Force push, force-with-lease, force-with-includes, or any force bypass.
- Arbitrary Push To, arbitrary destination branch naming, remote branch delete,
  or upstream editing.
- Adding, removing, renaming, or changing remote URLs.
- Automatic stash, reset, discard, checkout, conflict resolution, or abort.
- Remote SSH Git, SFTP, helper-side Git execution, or remote diff state.
- Worktree workflows, submodule UI, Git LFS UI, partial-clone controls, or
  large-repository tuning without evidence.
- PR workflow redesign, forge abstraction, new GitHub polling, or changes to
  `.09` mutation semantics.
- App-owned Git credential storage or a new authentication modal.
- Durable storage of successful sync state or cached repository truth.

## Route Through Completed Work

- `GitRepositoryStore` remains the canonical last-known-good local repository
  state and per-slice generation guard.
- `GitRepositoryRefreshService` continues to acquire Branch, Working Tree,
  History, and Stash slices. Its existing `git remote` read should retain the
  configured names in the Branch slice instead of discarding them after branch
  parsing.
- `GitBranchEntry` remains exact local/remote-tracking ref identity. Sync adds a
  live current-upstream observation rather than treating display names as
  executable authority.
- `GitProcessCommandRunner` remains the process boundary. Extend requests with a
  standard-input policy so remote commands can use closed stdin without changing
  existing local commands.
- `GitOperationQueue` remains canonical per-repository mutation ownership.
- `GitRefreshCoordinator` remains the only post-operation local refresh fan-out.
- `GitFocusedRepoRuntimeModel` and its captured repository/context generation
  remain follow-mode authority for the panel.
- Existing action registration, async dispatch, inline feedback, Activity Event,
  and runtime trace paths remain the presentation and observability seams.
- `.09` remains the owner of GitHub PR state. `.10` calls its existing targeted
  refresh hook after relevant network work; it does not parse or store PR state.
- The `.09` exact-ref push is a correctness precedent, not a general service to
  call directly. Its GitHub-specific Create authorization stays unchanged.

## Sync Contracts

Add typed contracts equivalent to:

```text
GitRemoteSyncAction
  fetch(remoteName)
  pull
  push
  publish(remoteName)

GitRemoteSyncAuthority
  repositoryID
  contextGeneration
  localFullRef
  localObjectID
  configuredRemoteNames
  upstreamRemoteName?
  upstreamRemoteFullRef?
  remoteTrackingFullRef?
  remoteTrackingObjectID?

GitRemoteSyncOutcome
  succeeded
  notApplied
  needsUserAction
  cancelled
  timedOut
  unresolved
```

The authority contains execution identity, not presentation strings. Remote
names and refs are arguments, never shell fragments. Object IDs are preflight
and reconciliation evidence; they do not replace exact refs.

Configured remotes are derived local Git configuration. Store their names in
the Branch slice so the panel can render availability without a network read.
Do not cache remote URLs or credentials in the repository snapshot.

The sync projection is transient runtime state keyed by canonical repository:

```text
availability by action
selected remote when a picker is open
pending action and operation ID
last inline outcome
```

It is cleared or reprojected when the followed context generation changes. A
running operation remains repository-owned even when its initiating panel
retargets or closes; completion publishes only to a currently matching panel.

## Authority Acquisition And Final Preflight

Cached counts and branch rows decide presentation only. Immediately before a
network command, acquire live local authority with machine-readable Git reads:

- canonical repository identity;
- exact current local full ref, or detached state;
- current `HEAD` object ID;
- configured remote names;
- upstream remote name;
- upstream remote-side full ref;
- local remote-tracking full ref and object ID when present; and
- repository operation-in-progress state relevant to Pull reconciliation.

Use Git's upstream atoms/configuration rather than deriving a remote-side ref by
string replacement. Custom fetch refspecs must not silently retarget Pull or
Push.

Final preflight runs inside the repository queue and requires:

- the canonical repository still matches the request;
- the captured context generation still matches for a followed-panel action;
- the current branch is still attached and is the captured exact local ref;
- `HEAD` still has the captured object ID for Push or Publish;
- the upstream binding still matches for Pull or Push; and
- the selected remote is still configured for Fetch or Publish.

A changed binding produces a stale result and starts no network command. The
user must invoke the action again against current state.

Configured remote names beginning with `-` remain exact executable authority
for Fetch, Push, Publish, and remote-ref reconciliation. Those actions place
`--` before the remote operand so Git cannot parse the configured name as an
option; they never guess or substitute another remote. Pull is unavailable when
its exact upstream remote name begins with `-`: final preflight refuses it
before network start and directs the user to rename or configure a
non-option-like remote. Pull for every other exact configured upstream is
unchanged.

Fetch may run while detached because it does not integrate or publish `HEAD`.
Pull, Push, and Publish require an attached current branch.

If upstream configuration exists but its local remote-tracking ref is gone,
Fetch remains available for the configured remote. Pull and Push remain
unavailable until Fetch restores exact upstream authority. This task does not
silently recreate a deleted remote branch or add a Republish workflow.

## Fetch

Fetch is always explicit and affects local remote-tracking knowledge only.

Target selection:

- With a current upstream, Fetch targets that exact upstream remote.
- Without an upstream and with one configured remote, Fetch targets that remote.
- Without an upstream and with multiple configured remotes, Fetch opens a
  picker and runs only after selection.
- With no configured remotes, Fetch is unavailable with setup guidance.

Run the equivalent of:

```text
git fetch -- <exact-remote>
```

Do not add `--all`, `--prune`, `--prune-tags`, `--tags`, a forced refspec, or an
implicit second operation. Git configuration remains authoritative for the
selected remote's normal fetch refspecs and submodule recursion.

After any started Fetch, refresh Branch state. On successful Fetch, also request
the relevant `.09` current-branch PR refresh. A failed or cancelled Fetch may
have updated some local refs, so refresh before presenting the outcome and never
restore the pre-fetch snapshot over accepted Git truth.

## Pull

Pull is available only for an attached branch with an exact configured
upstream whose remote name does not begin with `-`. An option-like upstream
remote makes Pull unavailable with stable guidance to rename or configure a
non-option-like remote; invoking Pull against that state is refused in final
preflight before any network command starts. Otherwise it runs the equivalent
of:

```text
git pull --no-edit <exact-upstream-remote> <exact-remote-side-full-ref>
```

Passing the exact remote and remote-side ref prevents default-remote ambiguity.
`--no-edit` prevents an integration commit from opening an editor. Do not pass
`--rebase`, `--no-rebase`, `--ff-only`, `--no-ff`, or `--autostash`; repository
and user Git configuration remains authoritative as agreed in ADR 08.

Ibudo does not reject all dirty working trees in advance. Git decides whether
the configured pull can proceed. Ibudo performs no automatic stash, reset, or
cleanup.

After every started Pull, inspect and refresh Branch, Working Tree, History, and
active working-tree diffs. If Git stops in a merge, rebase, or conflict state,
classify the outcome as `needsUserAction`, keep conflict state visible, and tell
the user to continue or abort through Git in a terminal. Do not label that state
as a clean failure or offer an automatic retry.

## Push

Push is available only for an attached branch with an exact configured
upstream. Run the equivalent of:

```text
git push --porcelain -- <exact-upstream-remote>
  <exact-local-full-ref>:<exact-remote-side-full-ref>
```

The explicit refspec prevents `push.default`, `remote.<name>.push`, aliases, or
a guessed remote from widening the consequence. Do not pass a force option.
Local pre-push hooks and the remote's normal protections remain authoritative.

Cached ahead/behind counts do not authorize Push and are not live server truth.
Push may report already up to date. A normal non-fast-forward or protected-
branch rejection is `notApplied` with actionable recovery, not an invitation to
force.

Use porcelain output only to classify the exact pushed ref. Never treat a
different ref's success as this action's success.

## Publish

Publish replaces Push when the attached current branch has no upstream.

- If exactly one remote is configured, the UI names that remote in the
  consequence.
- If multiple remotes are configured, the user selects one before dispatch.
- The destination is the same branch name under `refs/heads` on the selected
  remote. This task does not add arbitrary destination naming.
- Ibudo never chooses `origin` merely because that name exists.

Run the equivalent of:

```text
git push --porcelain --set-upstream -- <selected-remote>
  <exact-local-full-ref>:<same-name-remote-full-ref>
```

Git's non-fast-forward protection applies if the destination already exists.
After success, reacquire the current branch and require its upstream to equal
the selected remote/ref before reporting Publish complete.

## Non-Interactive Execution

Remote commands use the existing process executor with a network-specific,
injected timeout. The production default is 120 seconds; local reads retain
their shorter existing bounds.

For Fetch, Pull, Push, Publish, and reconciliation reads:

- pass arguments directly without a shell;
- place `--` before every exact option-like remote operand used by Fetch, Push,
  Publish, or remote-ref reconciliation;
- close stdin;
- retain `GIT_TERMINAL_PROMPT=0`;
- retain configured credential helpers and askpass programs;
- bound stdout and stderr;
- sanitize command summaries and Activity/trace payloads; and
- terminate the process on task cancellation or timeout using the existing
  graceful-then-forced process lifecycle.

Ibudo does not claim that closed stdin prevents every external authentication
UI. Configured credential helpers or askpass programs may open their own UI.
When credentials cannot be acquired, surface authentication-required guidance
and suggest completing setup or the operation in a terminal.

Do not record remote URLs, usernames embedded in URLs, credentials, askpass
values, repository paths, or raw command output in action traces.

## Outcome Reconciliation

Process termination is not sufficient proof for every started operation.

- Fetch always refreshes accepted local ref truth after start.
- Pull always refreshes local `HEAD`, operation-in-progress markers, status,
  history, and active diffs after start.
- Push and Publish re-read the exact server ref when the command times out,
  is cancelled, loses its response, or returns an ambiguous remote failure.

Exact server-ref readback uses the equivalent of
`git ls-remote -- <exact-remote> <exact-remote-side-full-ref>`, including when
the configured remote name begins with `-`.

For Push and Publish reconciliation:

- remote ref equals the captured local object: `succeeded`;
- remote ref still equals the proven pre-command object, or remains absent for
  a new Publish: `notApplied`;
- remote truth cannot be read or matches neither proven state: `unresolved`.

An unresolved result remains visible in the current runtime and disables Push
and Publish for that sync projection. The user must Fetch the exact remote; an
accepted Fetch clears the block and allows a new explicit invocation. The block
is not persisted: after relaunch every invocation still performs a complete live
preflight, and all `.10` pushes are non-force exact-ref operations.

Do not auto-retry any network command.

## Refresh And Cross-Domain Effects

Refresh after every started action, not only exit-code success:

| Action | Local refresh | GitHub refresh |
| --- | --- | --- |
| Fetch | Branch | Current-branch PR metadata after success |
| Pull | Branch, Working Tree, History, active working-tree diffs | Current branch and lists when local `HEAD` changes |
| Push | Branch | Current branch and lists after applied success |
| Publish | Branch | Current branch and lists after applied success |

The existing refresh coordinator remains authoritative for local state. The
GitHub callback is targeted, explicit-operation-driven, and a no-op when `.09`
state is unavailable. It must not create panel-open or idle polling.

If a panel retargets while work is running, complete repository-owned refresh
and Activity recording, but do not publish the old repository's inline outcome
into the new panel context.

## UI Expectations

Keep the Git sidebar compact:

- Preserve the repository title, Branch control, ahead/behind counts, local
  Refresh button, Changes/History tabs, and commit box.
- Add a Sync row below the Branch/count row with explicit Fetch, Pull, and Push
  or Publish actions. Do not add a one-click Sync action.
- Show Push when the attached branch has an upstream. Show Publish when it does
  not. Pull remains visible but unavailable without an upstream.
- Fetch remains available in detached state when at least one remote can be
  selected. Pull, Push, and Publish are unavailable while detached.
- Multiple-remote Fetch and Publish use a transient panel-owned picker. Opening
  it starts no network command.
- While one remote operation owns the repository, disable the other remote
  actions and show the active label, such as `Fetching…` or `Pushing…`.
- Keep cached ahead/behind counts visible while work runs. They represent local
  remote-tracking knowledge until the post-operation refresh is accepted.
- Show concise inline success or failure beneath the Sync row. Preserve the
  existing Activity surface for bounded details and recovery.
- Give every icon/button a text help label and accessibility label. Keyboard and
  pointer activation must dispatch the same typed action.

Do not add a permanent remote-management section, progress percentage, console
output view, credential form, or sync history list.

## Availability And Failure States

The panel and action registry must distinguish:

- no local repository;
- remote/SSH context;
- detached `HEAD`;
- no configured remotes;
- no upstream;
- option-like upstream remote making Pull unavailable;
- missing or gone upstream ref;
- multiple remotes requiring selection;
- repository remote operation busy;
- stale repository/context/branch authority;
- authentication required;
- network/transport failure;
- non-fast-forward or protected-branch rejection;
- hook rejection;
- pull conflict or continuation required;
- cancellation;
- timeout; and
- unresolved remote outcome.

Do not infer authentication, protection, or conflict success from one generic
stderr substring. Use command structure, exit state, porcelain push status,
live local state, and exact remote readback where applicable. Raw bounded stderr
may inform recovery text but is not executable authority.

## Observability And Privacy

Record bounded spans for:

```text
git.remote.requested
git.remote.preflight_started
git.remote.preflight_rejected
git.remote.command_started
git.remote.command_completed
git.remote.command_failed
git.remote.reconciliation_started
git.remote.reconciliation_completed
git.remote.refresh_requested
```

Include action kind, operation ID, timing, command-started disposition, outcome,
refresh domains, and stable diagnostic code. Exclude repository path, remote
URL, branch/ref names, object IDs, usernames, credentials, raw output, and
askpass/environment values.

Every user-dispatched action records one Activity lifecycle. Internal
reconciliation and refresh are phases of that action, not duplicate user
actions.

## Test Strategy

Pure SwiftPM tests should prove:

- exact action/authority/outcome contract validation;
- availability matrices for attached, detached, upstream, no-upstream,
  no-remote, multi-remote, busy, stale, and unresolved states;
- remote selection never guesses `origin`;
- exact upstream remote-side ref acquisition;
- command arguments and refspecs for Fetch, Pull, Push, and Publish;
- option-like remote names use argv `--` separation for Fetch, Push, Publish,
  and exact `ls-remote` readback without guessing or substitution;
- Pull with an option-like exact upstream is unavailable and final preflight
  starts zero network commands, while ordinary exact-upstream Pull is
  unchanged;
- Pull passes no merge/rebase/force/autostash policy override;
- Push/Publish always use `--porcelain`, exact refs, and no force option;
- Publish sets only the selected exact upstream;
- closed stdin, terminal-prompt prevention, injected timeout, output bounds,
  cancellation, and redaction;
- push porcelain parsing and exact-ref result selection;
- applied, not-applied, needs-user-action, and unresolved reconciliation;
- same-repository serialization, duplicate suppression, and cross-repository
  concurrency; and
- post-start refresh domains for success, rejection, timeout, and cancellation.

Temporary local-repository tests should use local bare remotes and prove:

- Fetch updates remote-tracking state and ahead/behind after refresh;
- Fetch targets only the selected remote in a multi-remote repository;
- option-like configured remotes safely support Fetch, Push, Publish, and exact
  server-ref readback;
- Pull fast-forwards an exact upstream;
- configured merge/rebase/fast-forward policy remains Git-owned;
- dirty-tree Pull succeeds or refuses according to Git without automatic stash;
- conflicted Pull leaves visible repository state for terminal recovery;
- Push updates only the configured exact upstream ref;
- non-fast-forward Push is rejected without force;
- Publish creates the same-name remote branch and records its exact upstream;
- a changed branch, `HEAD`, upstream, or selected remote fails final preflight
  before network command start; and
- custom upstream mappings do not get rewritten by display-name assumptions.

Focused Xcode/runtime tests should prove:

- all four actions are registered and unavailable in remote contexts;
- panel requests carry the captured repository and context generation;
- A-to-B-to-A retargeting rejects stale work;
- pending ownership survives panel retarget/close and reprojects only to a
  matching repository;
- the Sync row and remote picker dispatch typed requests without direct Git;
- started failures still refresh local truth;
- successful Fetch/Push/Publish triggers the bounded `.09` refresh hook;
- no panel-open, branch-picker-open, or focus event starts network work; and
- action and runtime traces omit repository, ref, URL, object, output, and
  credential material.

Do not require live internet, a real Git host, or real credentials in automated
tests. Inject command results and use local bare repositories. Real credential,
transport, and protected-branch behavior belongs to manual acceptance.

Closeout verification must include:

- focused SwiftPM suites;
- focused Xcode selectors in their owning schemes;
- `just unit-test`;
- `just component-test`;
- `just integration-test`;
- `just build-debug-app`;
- `swiftlint lint --no-cache --only-rule file_length`;
- `git diff --check`; and
- the existing SSH/privacy filesystem scan proving remote Git execution and
  secret-bearing paths were not introduced.

All Xcode tests use `-enableCodeCoverage NO` through the maintained recipes.

## User-Owned UI Acceptance

The user owns final manual acceptance for:

- Sync-row density, labels, hierarchy, truncation, loading, and failure states at
  common window sizes;
- keyboard and pointer operation of Fetch, Pull, Push, Publish, and remote
  selection;
- no-upstream and multi-remote Publish consequence clarity;
- pending-state feedback during real slow network operations;
- real credential-helper, askpass, SSH host-key, authentication, permission,
  protected-branch, and hook behavior;
- dirty-tree and conflicted Pull recovery wording;
- non-fast-forward Push recovery without force encouragement;
- cancelled, timed-out, and unresolved outcome wording;
- cached ahead/behind behavior before and after Fetch; and
- multi-tab/window retargeting while a network action runs.

Automated checks own command construction, authority, queueing, state routing,
refresh, privacy, and deterministic local-repository behavior. They do not claim
subjective UI acceptance or real remote-provider behavior.

## Done Boundary

`git-changes.10` is complete when:

```text
The followed local Git repository exposes explicit Fetch, Pull, Push, and Publish actions without adding a one-click Sync operation.
Fetch is manual, targets one exact remote, and refreshes locally known upstream state without implicit all/prune/tag behavior.
Pull integrates the exact configured upstream while preserving user Git policy and leaving conflict recovery explicit.
Pull refuses an option-like exact upstream remote before network start with stable setup guidance, while Fetch, Push, Publish, and exact remote readback safely preserve that configured remote through argv end-of-options separation.
Push updates only the exact configured upstream ref without force, and Publish uses an explicitly selected remote and records the same-name upstream.
Every remote operation uses captured context, live final preflight, per-repository queue ownership, bounded non-interactive execution, and post-start truth refresh.
Ambiguous started outcomes are reconciled where possible and otherwise remain visibly unresolved without automatic retry.
Relevant successful operations trigger targeted GitHub refresh without panel-open or idle polling.
Remote contexts start no local Git work, and diagnostics contain no repository, ref, URL, object, output, or credential material.
Focused automated checks and the debug app build pass, while final manual UI and real-host acceptance remain user-owned.
```

Completing `.10` must not claim force push, a dedicated pull-rebase action,
remote management, automatic fetch, remote SSH Git, credential storage, provider
abstraction, worktree/submodule UI, or Git/Changes redesign.
