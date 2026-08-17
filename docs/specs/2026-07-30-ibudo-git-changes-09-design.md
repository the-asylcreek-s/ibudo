# Ibudo Git Changes 09 Design

Date: 2026-07-30

Task: `git-changes.09: GitHub PR Workflows`

## Brainstorm Result

No user-facing clarification is needed before writing this specification.

The catalog, completion tracker, Git and browser architecture decisions,
completed branch/browser work, current implementation, local references, and
primary GitHub CLI documentation settle the task-level decisions:

- Keep GitHub PR management in the followed local repository's Git panel.
- Use non-interactive, structured `gh` commands for repository resolution, PR
  reads, live head-ref identity, exact-base merge-queue authority, creation,
  checkout, close, and merge.
- Keep current-branch PR state and filtered PR lists as independent
  last-known-good GitHub state, separate from local Git snapshots.
- Refresh GitHub state only after explicit user requests and relevant PR
  operations. Do not poll or contact GitHub merely because the panel opens.
- Require explicit push or publish authorization in the Create PR form when the
  current branch is not known to be present at its remote head.
- Open PR URLs in the system browser by default, with a TOML-backed setting for
  an embedded Ibudo browser pane.
- Run checkout and local push/cleanup through the existing per-repository Git
  operation queue.
- Bind PR actions and confirmations to the exact GitHub repository, PR number,
  local context generation, and head object where the consequence depends on
  the head.
- Keep review threads, review comments, approvals, worktrees, general sync
  controls, and provider abstraction out of scope.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md`.
- `docs/specs/2026-06-02-ibudo-task-completion.md`.
- `docs/specs/2026-06-02-ibudo-git-and-changes-contract-design.md`.
- `docs/architecture-decisions/08-git-and-changes-architecture.md`.
- `docs/architecture-decisions/11-settings-config-and-theme-architecture.md`.
- `docs/architecture-decisions/20-data-model-and-storage-architecture.md`.
- `docs/architecture-decisions/22-error-handling-and-recovery-model.md`.
- `docs/architecture-decisions/23-testing-strategy.md`.
- Completed `git-changes.07`, `git-changes.08`, `browser.01`, and
  `browser.03` designs and completion evidence.
- The accepted dirty `git-changes.08` implementation, including branch
  identity, operation ownership, final preflight, refresh, native modal,
  action-dispatch privacy, and focused tests.
- Current Git-panel PR placeholder, focused-repository runtime, repository
  store, operation queue, action registry, activity, configuration, SQLite
  cache table, and browser handoff seams.
- Local reference projects under
  `/Users/asyl/Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`.
- GitHub CLI documentation for
  [`gh auth status`](https://cli.github.com/manual/gh_auth_status),
  [`gh repo view`](https://cli.github.com/manual/gh_repo_view),
  [`gh repo set-default`](https://cli.github.com/manual/gh_repo_set-default),
  [`gh pr list`](https://cli.github.com/manual/gh_pr_list),
  [`gh pr view`](https://cli.github.com/manual/gh_pr_view),
  [`gh pr checks`](https://cli.github.com/manual/gh_pr_checks),
  [`gh pr create`](https://cli.github.com/manual/gh_pr_create),
  [`gh pr checkout`](https://cli.github.com/manual/gh_pr_checkout),
  [`gh pr close`](https://cli.github.com/manual/gh_pr_close), and
  [`gh pr merge`](https://cli.github.com/manual/gh_pr_merge).
- GitHub documentation for
  [merging pull requests](https://docs.github.com/en/pull-requests/collaborating-with-pull-requests/incorporating-changes-from-a-pull-request/merging-a-pull-request)
  and
  [merge queues](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/managing-a-merge-queue).

## Catalog Boundary

The `.09` catalog contract is:

```text
Add GitHub PR list, current branch PR, create PR, open PR, checkout PR,
close PR, and merge PR through gh.

gh authentication failure is handled clearly.
Current branch PR metadata is shown when available.
Create PR supports title, body, base, draft, and push/publish as needed.
Merge/close/checkout confirm when high consequence.
PR review comments are not modeled.
```

The formal prerequisites are `git-changes.08`, `browser.03`, and `browser.01`.
All three are complete. The accepted `.08` working-tree changes are the branch,
targeting, mutation, and native-presentation foundation for this task.

The broader Git architecture settles additional `.09` behavior:

- filtered PR lists support Open, Closed, Merged, and All, with Open selected
  initially;
- current-branch metadata includes number, title, state, draft, base,
  mergeability, and checks;
- dirty-tree checkout confirms;
- close and merge always confirm;
- ordinary merges support merge commit, squash, and rebase when the exact base
  allows them; queue-required bases use the queue-configured method;
- remote branch deletion, local branch deletion, and switching after an
  immediate merge are optional and default off; and
- PR review comments and review panes remain excluded.

General fetch, pull, push, publish, force push, remote branch deletion, and
worktree workflows remain outside `.09`. The only push/publish and branch
cleanup in scope are explicit steps required by Create PR or chosen as part of
an immediately completed PR merge.

## Decision

Add a GitHub domain beside the existing local Git domain:

```text
followed local repository and captured ActionContextSnapshot
  -> non-interactive GitHub repository resolution through gh
       -> exact host + owner/name identity
       -> authentication and repository capabilities
  -> GitHubRepositoryStore
       -> current-branch PR state bound to local branch + HEAD
       -> filtered PR-list state
       -> independent last-known-good refresh state
       -> SQLite GitHubCacheStore projection
  -> focused Git runtime projection
       -> existing Pull Requests section in History, Stash, PR
       -> native Create PR and Merge PR forms
       -> exact row targets and pending ownership
  -> github.* registered actions
       -> GitHubService for gh reads and mutations
       -> GitOperationQueue for push, checkout, switch, and local delete
       -> typed browser handoff for Open PR
  -> targeted local and GitHub refresh
       -> accept only if repository, context generation, branch, and HEAD match
```

Views render typed state and dispatch registered actions. They do not execute
`gh`, parse JSON, push branches, mutate local Git, or open URLs directly.

## Scope

In scope:

- Detect missing `gh`, authentication failure, unsupported repositories, and
  ambiguous GitHub repository selection.
- Resolve the exact GitHub host and `owner/name` for the followed local repo.
- Show the current local branch's PR when available.
- Show a bounded PR list with Open, Closed, Merged, and All filters.
- Manually sync the selected list and current-branch PR.
- Create a PR with title, body, base, draft, and an explicit push/publish step
  when needed.
- Open a PR in the configured system or embedded browser destination.
- Checkout a selected PR through `gh`.
- Close an open PR after confirmation.
- Merge an open non-draft PR with an allowed method after confirmation.
- Resolve the exact base branch's effective merge mode, including required
  merge-queue method and current PR queue status, before offering merge.
- Optionally switch to the local base branch, delete the local head branch, and
  delete the remote head branch after an immediately completed merge.
- Retain last-known-good GitHub state across transient read failures.
- Use the existing `github_cache` table and configured ten-minute default TTL.
- Record bounded GitHub activity and sanitized runtime evidence.

Out of scope:

- PR review threads, comments, inline review, approvals, requested reviewers,
  assignments, labels, milestones, projects, or issue linking.
- PR diff panes, remote diffs, changed-file lists, or review composer chips.
- Check log/details UI, reruns, approvals, update-branch, auto-merge management,
  administrator bypass, or merge-queue administration.
- Creating forks, creating GitHub repositories, adding remotes, or mutating
  `gh repo set-default`.
- General fetch/pull/push/publish UI, force push, force checkout, or force local
  branch deletion.
- Worktree creation or checkout into another workspace.
- PR search, ownership filters, pagination, or more than the latest 30 rows for
  a selected state.
- GitLab, Bitbucket, or a generic forge/provider abstraction.
- Local-control exposure.
- Idle polling or speculative background prefetch.

## Route Through Completed Work

- Keep the Git panel local-only and followed-repository scoped. SSH and remote
  contexts start neither `git` nor `gh`.
- Reuse `.08` canonical repository identity, `contextGeneration`, exact branch
  refs, repository-wide pending projection, operation lifetimes, native modal
  lifecycle, and final authorization checks.
- Reuse `GitOperationQueue` for every `.09` step that can change local refs,
  upstreams, the working tree, or a remote Git ref through `git`.
- Keep GitHub state separate from `GitRepositorySnapshot`; the existing local
  Branch, Working Tree, History, and Stash slices remain local Git truth.
- Extend the existing History tab PR placeholder rather than adding a pane,
  sidebar mode, or global PR surface.
- Use the existing action registry and async dispatch path for every surface.
- Use the browser policy and browser runtime instead of calling `NSWorkspace`
  or WebKit from Git UI.
- Use the existing `github_cache` SQLite table. No schema migration is needed.
- Extend the existing private Git action-dispatch trace policy to all
  `github.*` actions.

## Repository And Authentication Authority

`GitHubRepositoryID` is the exact normalized pair:

```text
host + owner/name
```

Local repo root is routing context, not GitHub identity. Remote names such as
`origin` are not identity and are never guessed.

An explicit GitHub sync or mutation resolves the repository with a
non-interactive structured `gh repo view --json` request from the canonical
local repo root. The response supplies:

- `nameWithOwner`;
- `url`;
- `defaultBranchRef`;
- `mergeCommitAllowed`;
- `squashMergeAllowed`;
- `rebaseMergeAllowed`; and
- `viewerDefaultMergeMethod`.

The normalized URL host plus `nameWithOwner` form the ID. Subsequent
repository-scoped `gh` commands that support repository selection pass the
exact `[HOST/]OWNER/REPO` through `--repo`; they do not ask `gh` to choose
again. `gh api`, which has no `--repo` option, instead passes the exact host
through `--hostname` and uses a literal, safely encoded endpoint containing
the exact owner, repository, and ref. It does not use ambient repository
placeholders or `GH_REPO`.

Repository-wide allowed methods do not establish the effective merge mode for
a PR's exact base branch. Merge presentation, final preflight, and readback
each use a typed structured `gh`-backed read of GitHub's effective authority
for that exact base ref. It reports whether a merge queue is required, the
queue-configured merge method when required, the PR's queue capability, and
its current queue-entry/status identity. If this authority cannot be acquired,
Merge is unavailable. This read observes queue configuration and state only;
`.09` does not administer either.

If multiple remotes make resolution ambiguous, Ibudo shows an actionable
failure directing the user to configure `gh repo set-default`. Ibudo does not
choose `origin`, open the interactive selector, or change `gh` configuration.

Repository resolution can itself fail because `gh` requires authentication
before it can return structured repository identity. Ibudo classifies that
result as authentication required even though `GitHubRepositoryID` is still
unresolved. Recovery names a candidate host only when it is unambiguously
available from safe local routing evidence. Otherwise it directs the user to
generic recovery guidance, `gh auth login`, without guessing a remote name,
host, or repository identity or launching an interactive flow. Repository
resolution is retried after authentication.

After successful resolution, authentication is checked for the exact host with
`gh auth status --active --hostname <host> --json hosts`. JSON exit status alone
is insufficient; the active account must have `state == "success"`. Ibudo never
uses `--show-token` and never persists or traces account tokens, scopes, or raw
authentication output.

All `gh` processes:

- have prompts and pagers disabled;
- receive closed or explicit standard input;
- request only structured JSON where the command supports it;
- have bounded stdout, stderr, and runtime;
- are cancellable during termination; and
- never run for remote/SSH repo paths.

Repository resolution and authentication have distinct states:

```text
gh missing
repository unresolved
repository selection ambiguous
authentication required, with host known or unresolved
ready
read failed with retained data
```

None of the unavailable states is presented as “No pull requests.”

## Pull Request Contracts

Stable identity:

```text
GitHubPullRequestID
  repositoryID: GitHubRepositoryID
  number: Int
```

Typed summary:

```text
GitHubPullRequestSummary
  id
  title
  state: open | closed | merged
  isDraft
  baseRefName
  headRefName
  headObjectID
  headRepositoryID, or unavailable
  isCrossRepository: yes | no | unknown
  mergeability
  mergeState
  url
  updatedAt
```

The summary's stable row identity remains the base `repositoryID` plus PR
number. A closed or merged PR remains displayable when a deleted fork makes
`headRepositoryID` unavailable while GitHub still reports its head ref name
and object ID. That absence is not a summary read failure; only actions whose
authorization or target requires the live head repository become unavailable.

Current-branch detail additionally owns a typed check summary:

```text
counts
  pass
  fail
  pending
  skipping
  cancelled
  unknown
overallStatus
  failing | pending | passing | cancelled | skipping | unknown | no-checks
```

The current `gh pr checks --json bucket` wire value `cancel` maps to the domain
count `cancelled`. Overall status is derived conservatively from the complete
count set with this precedence:

1. `no-checks` when every count is zero;
2. `failing` when `fail > 0`, regardless of every other count;
3. `pending` when `pending > 0`;
4. `unknown` when `unknown > 0`;
5. `cancelled` when `cancelled > 0`;
6. `skipping` when `skipping > 0`; and
7. `passing` only when `pass > 0` and every other count is zero.

This ordering covers mixed buckets without allowing a known failure to be
weakened or an unknown value to become passing. Unknown future `gh` enum values
increment `unknown` and remain displayable. They do not crash parsing or
silently become success.

Create authorization uses a typed live head-ref identity:

```text
GitHubHeadRefIdentity
  repositoryID
  fullRef
  objectID, or absent
```

Merge authorization uses typed exact-base authority:

```text
GitHubPullRequestMergeAuthority
  repositoryID
  pullRequestNumber
  baseRefName
  ordinary allowed/default methods
    or required queue-configured method
  queue capability
  queue entry identity/status, when present
```

Unknown or unavailable queue requirement, required queue method, or applicable
queue capability/entry status is not merge authorization.

PR title, repository identity, head/base names, and URLs are bounded before
entering UI/cache state. PR bodies, comments, files, reviews, check logs, and
raw command output are not acquired.

The service uses narrow commands:

- `gh pr list --repo <id> --state <filter> --limit 30 --json <fields>`;
- a non-interactive structured `gh`-backed current-branch PR query that passes
  the exact base repository through `--repo`, targets the exact captured head
  repository/ref with a supported explicit selector or equivalent structured
  query, and binds acceptance to the captured local branch and local HEAD;
- `gh pr view <number> --repo <id> --json <fields>` for exact action preflight;
- `gh pr checks <number> --repo <id> --json bucket` for current/detail check
  counts;
- structured `gh`-backed live repository/ref object identity reads for Create
  authorization; and
- structured `gh`-backed exact-base merge authority and PR queue-entry/status
  reads for Merge presentation, final preflight, and readback.

`gh pr checks` structured `bucket` values own check classification. Exit code
`8` means pending checks, not read failure. An authoritative result with no
reported checks is also successful and produces zero counts in every bucket,
even when `gh` distinguishes that result from its ordinary successful exit.
Other command failures remain read failures.

An empty list and an exact current-branch query that finds no PR are successful
values. Auth, repository, timeout, cancellation, JSON, and command failures are
separate.

## State, Refresh, And Cache

`GitHubRepositoryStore` owns independent last-known-good query state:

```text
repository metadata
current branch PR for exact local full ref + local HEAD object ID
Open list
Closed list
Merged list
All list
pending and unresolved GitHub operations
per-query generation, freshness, and last error
```

Acquisition rules:

- Opening or focusing the Git panel performs no GitHub network request.
- On launch or retarget, valid cached state may be projected immediately.
- Selecting an uncached PR filter is an explicit read and fetches that filter.
- Sync PRs refreshes repository/auth state, the selected filter, and the
  current-branch PR.
- Every reported outcome from a Create, Close, or Merge command that started
  first undergoes authoritative exact server reconciliation. An applied result
  refreshes the selected list and affected current-branch projection. A
  confirmed not-applied result refreshes the relevant accepted server state
  before a freshly authorized retry. An unresolved result retains
  last-known-good projections as stale and blocks same-repository GitHub
  mutations until explicit Sync or later reconciliation establishes truth.
- A successful checkout refreshes local Branch, Working Tree, and History, then
  refreshes current-branch PR state for the newly accepted branch.
- External local branch/HEAD changes invalidate current-branch PR projection
  without contacting GitHub.
- A future explicit Fetch action may request PR refresh through the same API;
  `.09` does not add Fetch.
- There is no timer, panel-open refresh, or idle polling.

Every asynchronous result is bound to:

- canonical local repository ID;
- exact GitHub repository ID;
- workspace tab and source context generation;
- query generation;
- local branch full ref and HEAD object ID for current-branch state; and
- selected filter for list state.

Late A-to-B-to-A results are rejected even when the visible repo, branch name,
or PR number matches again.

`GitHubCacheStore` uses the existing `github_cache` table. Cache keys include
the exact GitHub repository identity and query identity; current-branch keys
also include head repository/ref and local HEAD object ID. Payloads are typed,
versioned, rebuildable values.

`storage.github_cache_ttl_minutes` remains authoritative, with ten minutes as
the default. Expired data may remain visible as explicitly stale
last-known-good state until Sync, but it is never treated as fresh or used to
authorize a mutation. Failed refreshes retain accepted data and show the
failure beside it. A confirmed repository-identity change detaches the old
projection rather than relabeling it as the new repository.

## Git Panel

Replace the passive PR placeholder in `History, Stash, PR` with:

```text
Pull Requests                                      Sync
  Current Branch
    #42 Fix focus handoff             Open · Pending · 2 pass / 1 pending
    main <- feature/focus
    Open   Checkout   Close   Merge

  Open | Closed | Merged | All
    #42 Fix focus handoff                    Draft
    #37 Preserve pane identity               Open
```

Presentation rules:

- Open is the initial filter.
- Lists contain at most the latest 30 rows returned by `gh`.
- Current-branch state is visually distinct from the filtered list.
- Current metadata shows number, title, state/draft, base/head, mergeability,
  and the typed overall check status alongside compact nonzero bucket counts.
  `no-checks` is shown distinctly, and unknown counts are never presented as
  passing.
- A successful empty current query shows Create PR for an attached local
  branch.
- Detached HEAD explains why Create PR is unavailable.
- Missing `gh`, auth failure, ambiguous repository, stale retained data,
  loading, empty, and failed states use distinct copy.
- Pending and unresolved operations stay attached to the exact repository and
  reproject into a matching tab/window after retargeting.
- PR title is never used as action identity.

Activating a row opens that PR using the configured browser destination.
Row menus expose only state-valid Checkout, Close, and Merge actions.

The command palette may expose Sync PRs, Create PR, Open Current PR, Checkout
Current PR, Close Current PR, and Merge Current PR when a captured exact target
is available. `.09` does not add PR rows to Root Search.

## Action Contract

Register:

| Action ID | Effect |
| --- | --- |
| `github.refresh_pull_requests` | Refresh selected filter and current branch PR. |
| `github.open_create_pull_request_modal` | Present the native Create PR form for captured repo/branch/HEAD. |
| `github.create_pull_request` | Perform any authorized push/publish, then create the PR. |
| `github.open_pull_request` | Open the exact PR URL through browser policy. |
| `github.checkout_pull_request` | Checkout the exact PR through `gh`. |
| `github.close_pull_request` | Close the exact open PR after confirmation. |
| `github.open_merge_pull_request_modal` | Present ordinary merge choices or queue-controlled context for the exact open PR. |
| `github.merge_pull_request` | Merge the exact PR under its bound ordinary method or queue authority, then run chosen cleanup only after an authoritatively applied immediate merge. |

PR row actions carry an opaque runtime target ID. The runtime-owned target maps
to exact repository/PR/head identity and the context generation that produced
the row. Raw title, URL, branch text, or user-supplied PR number cannot replace
that mapping.

Presentation actions never start `git`/`gh`, enter an operation queue, or record
a mutation Activity Event. Form submission and confirmed mutation actions do.

Availability is recomputed at dispatch. A visible cached action can still be
refused as stale before any command starts.

## Create PR

The native Create PR form captures:

- required non-empty title;
- body, which may be empty;
- required base branch, initially the resolved repository default;
- draft toggle, default off;
- exact head repository and branch;
- required push/publish remote when applicable; and
- a consequence summary and submit label.

When the exact initially selected base-to-head comparison contains one commit,
the form initially uses that commit's subject as the title and its body as the
description. Zero or multiple comparison commits, a failed or truncated Git
read, or a changed selection produce no suggested text. Ibudo does not choose a
latest non-merge commit from a multi-commit comparison. A retained Create draft
always overrides suggested text.

Body and title remain transient. Cancel, an authoritatively applied creation,
repository retarget, or app termination clears them. A not-applied or
unresolved create retains the form values for correction or a later authorized
retry. Body text is sent to `gh pr create` through standard input with
`--body-file -`; it is never written to a temporary file, trace, Activity
Event, or cache.

The captured branch must be attached. Immediately before any push/publish or
direct creation, Ibudo re-resolves:

- local repo and context generation;
- current local full ref and HEAD object ID;
- exact GitHub base repository;
- head repository/owner and head branch;
- upstream remote/ref and locally known ahead/behind state, when configured;
- the live GitHub head repository/ref object identity;
- whether an open PR already exists for the current branch.

Create is available only when the exact head repository can be represented by
the supported non-interactive `gh pr create --head` form. Organization-owned
heads are supported only when the head and base are the same repository, using
the bare branch form. Unsupported forms, including organization-owned heads in
a different repository, are detected before any push or publish and expose an
actionable unavailable state. `.09` does not add an API or GraphQL fallback.

Publish policy:

- Any observed upstream state with `behind > 0` makes Create unavailable,
  including a diverged `ahead > 0, behind > 0` branch. Recovery is
  synchronization outside `.09`; Ibudo does not force push or add general sync.
- With a configured upstream and `behind == 0`, submit is `Create PR` without a
  push only when the live GitHub head repository/ref object ID equals the
  captured local HEAD and agrees with the locally observed upstream identity.
- With a configured upstream, `Push & Create PR` is available only when local
  state is strictly `ahead > 0, behind == 0` and the live GitHub head still
  equals the locally observed upstream object identity.
- If no upstream exists, the user must choose a local remote that resolves to
  the exact supported GitHub head repository/ref. When that live head equals
  the captured local HEAD, `Create PR` is available without push or publish.
  When it is absent, `Publish & Create PR` is available. When it exists at a
  different object ID, Create is unavailable with synchronization guidance.
- A live server/local remote-tracking mismatch for a configured upstream makes
  Create unavailable with synchronization guidance.
- Ibudo never guesses `origin`, creates a fork, adds a remote, or starts a push
  without the consequence being shown in the form.

Push/publish runs through `GitOperationQueue` using the captured remote and
explicit head ref. It does not use force. After push succeeds, Ibudo re-reads
local HEAD, upstream state, and live GitHub head identity. PR creation proceeds
only when the live server head now equals the captured local HEAD. If any
identity changed or disagrees, PR creation stops and reports that the branch
was pushed but the captured create request is stale.

PR creation is non-interactive and always passes explicit base and head:

```text
gh pr create
  --repo <base repository>
  --base <base branch>
  --head <head owner:branch or branch>
  --title <title>
  --body-file -
  [--draft]
```

Passing `--head` prevents `gh` from opening its own push/fork prompt. Existing
configured fork remotes are supported only when their head repository and
branch are representable by this `--head` form; automatic fork creation is not.

If push succeeds but PR creation is not authoritatively confirmed as applied,
Ibudo does not roll back the push. It reports a partial outcome, retains form
input, and refreshes local branch truth. A result classified as not applied
permits a freshly authorized retry without another push only if a new live
authorization read shows the server head and local upstream identity at the
captured HEAD. An unresolved result blocks retry under the shared contract.

After the Create command starts, every reported outcome is reconciled against
authoritative exact server truth, including a zero or nonzero exit, timeout,
cancellation, or lost response. A returned URL may identify the exact PR for
readback, but subprocess status alone never establishes whether creation was
applied. Reconciliation classifies the intended exact creation as applied, not
applied, or unresolved under the shared started-mutation contract below. This
readback does not authorize a push or creation that lacked the live head-ref
preflight. An applied result refreshes current/list state. Creation does not
automatically open the browser.

## Open PR And Browser Destination

Add the TOML-backed setting:

```toml
[browser]
pull_request_open_destination = "system_browser"
```

Allowed values are `system_browser` and `embedded_browser`. The default is
`system_browser`. The setting lives in `IbudoConfig.Browser`, participates in
the existing config loader/template and effective runtime configuration, and
does not use `UserDefaults`.

Open PR validates that the stored URL is an `http` or `https` URL for the
resolved PR repository host.

- `system_browser` sends a typed `BrowserExternalOpenRequest` with
  `.systemBrowser` disposition and Git-panel/action source.
- `embedded_browser` dispatches the existing `browser.open_url` path with the
  captured workspace-tab target.

The Git panel never calls `NSWorkspace` or constructs a WebView. Failure to
open remains visible. Browser diagnostics retain scheme, host, source,
disposition, and result while stripping query and fragment data.

## Checkout PR

Checkout uses:

```text
gh pr checkout <number> --repo <repository>
```

It does not pass `--force`, `--detach`, `--recurse-submodules`, or a guessed
local branch name.

Before entering `GitOperationQueue`, presentation and ownership checks validate
the captured target and determine whether dirty-tree confirmation is required.
They do not authorize execution after queue waiting.

Inside the admitted queued execution, immediately before `gh pr checkout`,
authoritative final preflight revalidates:

- exact local and GitHub repository identity;
- exact PR number and current head object ID;
- captured context generation;
- current local branch/HEAD and working-tree state; and
- absence of another repository mutation owner.

A dirty working tree requires a one-use confirmation naming the exact PR and
explaining that `gh`/Git may refuse checkout if local work would be
overwritten. Clean checkout does not require confirmation. Ibudo relies on
normal Git safety and does not preemptively reject compatible dirty changes.
If a confirmation-bound fact changed while waiting for the queue, or the
authoritative working-tree state now requires a dirty-tree confirmation not
validly bound to the request, checkout refuses, releases queue ownership, and
requires fresh presentation. Ibudo never waits for user input while holding
the queue.

Existing local-name collisions and fork checkout behavior remain owned by
`gh`. Failures are surfaced without retrying with force.

Success refreshes Branch, Working Tree, History, and current-branch PR state.
Failure also refreshes local truth because `gh` may have fetched refs before
refusing the final checkout.

## Close PR

Close is available only for an accepted open PR and always requires a one-use,
target-bound confirmation showing repository, PR number, title, and head/base.

The command is:

```text
gh pr close <number> --repo <repository>
```

`.09` does not add a closing comment or pass `--delete-branch`. If the PR
changed state before execution, or after the Close command starts any outcome
is reported, the result is reconciled with fresh authoritative exact PR truth
and classified as applied, not applied, or unresolved under the shared
started-mutation contract below.

## Merge PR

The native Merge PR form shows:

- exact PR number, title, head, base, and current head object ID;
- for an ordinary base, only repository-allowed merge commit, squash, and
  rebase methods, with the allowed default when available;
- for a queue-required base, the queue-configured method as non-selectable
  context plus exact queue capability/status;
- Delete remote head branch, default off;
- Delete local head branch, default off;
- Switch after merge, default off; and
- switch target, initially the PR base branch when that local branch exists.

Delete local head is unavailable while that branch is current unless Switch
after merge is selected with a valid non-head local target.

For an ordinary base, the user must select one allowed merge method. For a base
that requires a merge queue, no user strategy is selected or bound: the form
and confirmation bind the queue-configured method as context, the exact queue
capability/status, and the deferred consequence.

Submitting the form produces a one-use confirmation bound to the exact PR,
head object ID, effective ordinary-or-queue merge authority, cleanup choices,
and immediate-versus-deferred consequence. Immediately before execution,
Ibudo re-reads the exact PR, checks, exact-base merge authority, and current
queue entry/status. A changed head, ordinary allowed method, queue requirement,
queue-configured method, queue capability/status, or consequence refuses the
old confirmation and requires a fresh presentation. If exact-base queue
authority is unavailable, Merge remains unavailable.

An ordinary merge uses:

```text
gh pr merge <number>
  --repo <repository>
  --match-head-commit <head object ID>
  --merge | --squash | --rebase
```

A queue-required merge uses the same command without `--merge`, `--squash`, or
`--rebase`; GitHub's queue-configured method controls the eventual merge.
Ibudo never passes `--admin` or bypasses branch protection. This one confirmed
request may authorize GitHub's documented deferred auto-merge or queue-entry
outcome only when the exact queue capability/status and deferred consequence
were disclosed and bound above. `.09` does not add general auto-merge or
merge-queue management.

After the Merge command starts, every reported outcome is reconciled against
authoritative exact PR and exact-base queue authority/entry truth, including a
zero or nonzero exit, timeout, cancellation, or lost response. Subprocess
status alone never establishes the merge consequence:

- state Merged authoritatively confirms an applied immediate merge;
- open with authoritative deferred or queue-entry status authoritatively
  confirms an applied scheduled/queued consequence;
- authoritative truth that excludes the confirmed merge consequence is not
  applied; and
- unavailable or ambiguous truth is unresolved.

Post-merge cleanup runs only after an immediately verified merged state.
Scheduled/queued outcomes keep all branches and report that cleanup was not
run.

Immediate cleanup order is:

1. switch to the selected existing local branch through the `.08` branch path;
2. delete the exact non-current local head with normal non-force Git deletion;
3. delete the exact remote head ref through authenticated `gh api`, using the
   exact host through `--hostname` and a literal, safely encoded head-repository
   endpoint without ambient repository placeholders.

Each step revalidates identity. Cleanup stops at the first failure and never
rolls back the successful merge or an earlier cleanup step. The result reports
exactly which steps completed and which remained. Remote deletion never
targets the base repository when the PR head belongs to a fork.

## Started GitHub Mutation Reconciliation

Once an authorized Create, Close, or Merge command actually starts, every
reported outcome requires authoritative reconciliation of the exact confirmed
server target and consequence. This includes zero and nonzero exits, timeout,
cancellation, and a lost response. The reconciliation uses the already scoped
structured GitHub truth; `.09` acquires no new network data category.

The user-visible operation outcome is:

- `applied` only when exact server truth authoritatively confirms the intended
  consequence;
- `not applied` only when exact server truth authoritatively excludes that
  consequence; or
- `unresolved` when reconciliation is unavailable or ambiguous.

For `applied`, Ibudo refreshes affected projections and continues only
consequences already authorized by the accepted confirmation. In particular,
merge cleanup runs only for an authoritatively immediate merge and only while
the exact cleanup bindings still authorize each step. For `not applied`, Ibudo
releases mutation ownership; retry requires a fresh presentation, preflight,
and confirmation where applicable.

For `unresolved`, process resources may be released, but the repository retains
an unresolved mutation state. It blocks retry and every new Create, Close, or
Merge for that exact repository and suppresses merge cleanup. Mutation
authorization is not reopened until explicit Sync or later reconciliation
authoritatively reclassifies the operation as applied or not applied. A later
applied classification may continue only still-valid, previously confirmed
consequences; it never invents new cleanup authorization.

## Operation Ownership And Concurrency

`GitHubOperationCoordinator` owns at most one GitHub mutation per exact GitHub
repository. Ownership is independent of any one view/model lifetime.

- Create, close, and merge claim GitHub mutation ownership.
- Push/publish, checkout, switch, and local delete additionally serialize
  through the existing canonical local `GitOperationQueue`.
- Reads may run concurrently, but generation checks reject stale results.
- Manual Sync is disabled while a mutation command is active. It becomes the
  explicit recovery action for an unresolved mutation and reconciles that
  exact operation before reopening ordinary refresh behavior.
- A tab close or retarget does not abandon an accepted running operation.
- Matching tabs/windows reproject pending, unresolved, and classified outcome
  state.
- A `not applied` classification releases mutation ownership. For `applied`,
  ownership is released after any already-confirmed immediate consequence
  completes or stops. `unresolved` retains repository mutation exclusion even
  after process resources are released.
- App termination cancels cancellable processes and records the bounded
  outcome. A started mutation whose server truth is not established remains
  unresolved; termination does not reopen mutation authorization or leave
  native modal sessions active.

The coordinator does not hold a local Git queue while waiting for user input,
browser handoff, or another confirmation.

## Failure, Activity, And Privacy

Stable failure classes include:

- `gh` executable missing or not executable;
- authentication required before or after host resolution;
- no supported GitHub repository;
- ambiguous GitHub repository selection;
- unsupported or malformed structured output;
- timeout or cancellation;
- lost mutation response or ambiguous post-start server truth;
- stale local context, branch, HEAD, PR head, or confirmation;
- permission or repository-policy refusal;
- push/publish failure;
- PR not found or no longer open;
- checkout refusal or local collision;
- close refusal;
- merge refusal, pending checks, draft state, or protected-branch result;
- unavailable exact-base merge-queue authority or changed queue
  capability/status;
- unavailable live head repository for an action that requires it;
- diverged upstream, unavailable live head identity, or live
  server/local-tracking mismatch;
- browser handoff decline;
- partial create or post-merge cleanup outcome; and
- unresolved started mutation awaiting explicit reconciliation.

Failures show bounded actionable feedback beside the PR section or active
modal. Auth recovery names a host only when repository identity has resolved or
safe local routing evidence supplies one unambiguously; otherwise it directs
the user to generic `gh auth login`. Ambiguous repository recovery directs the
user to `gh repo set-default`. Ibudo does not launch either flow interactively.
A missing head repository on an otherwise valid closed or merged PR summary is
not shown as a read failure; the row remains available while only
head-repository-dependent actions explain their unavailability.

One user-visible GitHub operation records one `.github` Activity Event with
action, the authoritative `applied`, `not applied`, or `unresolved` outcome
when a Create, Close, or Merge command started, diagnostic code, and bounded
consequence summary. A nonzero exit, timeout, cancellation, or lost response
is diagnostic evidence, not the mutation outcome by itself. If later
reconciliation reclassifies an unresolved operation, Activity presents that
authoritative classification for the same user-visible operation. Internal
`gh` subprocesses do not flood Activity Log with separate entries.

Traces and Activity Events must not include:

- absolute repo root;
- Git remote URLs;
- owner/name for private repositories;
- account login, token source, scopes, or tokens;
- PR title or body;
- raw command arguments containing user content;
- raw stdout/stderr;
- browser query strings or fragments; or
- local branch paths from worktree metadata.

Runtime-only typed state may retain exact repository and PR identity needed for
correctness. Diagnostics may use action ID, PR number, host classification,
hashed repository identity, operation ID, result, and stable diagnostic code.

All new `github.*` dispatch spans omit `context.repo_path` from both Git-panel
and command-palette entry points.

## Module Boundaries

Expected ownership:

- `IbudoCore`
  - GitHub repository/PR IDs, summaries, filters, check counts and overall
    status, merge methods, exact-base merge authority, live head-ref identity,
    refresh state, mutation outcomes, command errors, and browser destination
    enum.
- `IbudoServices`
  - non-interactive `gh` runner, structured parsers, repository/auth resolver,
    PR read/mutation service, GitHub store, generation checks, and operation
    coordinator.
- `IbudoStorage`
  - `GitHubCacheStore` over the existing `github_cache` table and TOML setting
    loading/template support.
- `IbudoCommands`
  - `github.*` descriptors, payload schemas, availability, opaque-target
    handlers, and confirmation contracts.
- `Ibudo`
  - focused-repository projection, runtime composition, operation lifecycle,
    refresh fan-out, activity/trace privacy, native modal coordination, and
    browser handoff adapter.
- `IbudoAppShell`
  - Pull Requests section, rows, filters, status/failure presentation, and
    Create/Merge form views.

`IbudoServices` must not import `IbudoStorage`. Runtime composition injects
typed cache load/save/clear functions or an app-owned adapter into the GitHub
store.

Do not put `Process`, JSON parsing, SQLite, `NSWorkspace`, or WebKit ownership
in SwiftUI views.

## Verification

Pure SwiftPM tests should verify:

- repository, PR, filter, checks, merge, refresh, and error contracts;
- `gh repo view`, auth, list, view, checks, create, checkout, close, merge, and
  API JSON parsing with fixtures proving the current check wire bucket
  `cancel` maps to domain `cancelled`, while unknown and malformed values
  retain their defined handling;
- overall check aggregation for every precedence boundary and mixed
  bucket/unknown combination, including known failure dominance, distinct
  no-checks, and no unknown-to-passing collapse;
- exact-repository current-branch lookup bound to the captured head
  repository/ref, local branch, and local HEAD, including no-PR success;
- missing `gh`, auth failure, ambiguous repo, empty/no-current-PR, zero-check
  success, pending-check exit code, timeout, cancellation, and bounded-output
  classification;
- pre-resolution auth failure with known and unknown candidate-host recovery;
- exact host/owner/name/number/head identity, stable base-repository/number row
  identity, deleted-fork summaries with unavailable head repository identity,
  and opaque row-target mapping;
- independent last-known-good query retention and generation rejection,
  including repo A-to-B-to-A and branch A-to-B-to-A;
- SQLite cache keys, payload versions, TTL/freshness, expiry, corruption, and
  repository separation;
- no panel-open or timer-triggered network reads;
- create validation, explicit push/publish plan, no `origin` guessing,
  unsupported head-owner rejection before push, any-behind and diverged
  unavailability, live server-head authorization, server/local-tracking
  mismatch refusal, no-upstream exact-remote create-without-push,
  absent-head publish policy, differing-head refusal, post-push live equality,
  stdin body, partial push success, freshly authorized retry after confirmed
  not-applied, blocked retry while unresolved, and post-start exact
  reconciliation;
- checkout dirty/clean confirmation policy, authoritative queued final
  preflight after queue waiting, refusal and release when confirmation-bound
  facts change or newly dirty state lacks a valid confirmation, no user-input
  wait while holding the queue, and absence of force flags;
- close confirmation and absence of branch deletion;
- authoritative exact reconciliation after every reported Create/Close/Merge
  outcome once its command starts, covering zero and nonzero exits, timeout,
  cancellation, and lost response; applied/not-applied/unresolved
  classification; fresh authorization after not-applied; and unresolved
  mutation exclusion until explicit or later reconciliation;
- ordinary merge method filtering and required selection, exact-base queue
  authority failure, non-selectable queue-configured method, queue
  capability/status binding, omission of strategy flags for queued bases,
  head-bound confirmation, bound immediate/deferred consequence,
  `--match-head-commit`, immediate/queued/unresolved outcomes, authoritative
  queue readback, cleanup suppression while unresolved, and still-bound
  cleanup sequencing after an applied immediate merge;
- browser setting parsing/defaults and exact system/embedded routing;
- GitHub operation ownership, unresolved exclusion after process release,
  explicit Sync recovery, and interaction with `GitOperationQueue`; and
- action payload, side-effect, availability, local-control exclusion, Activity
  Event, and trace privacy contracts.

Use injected command runners and fixtures. Maintained tests must not depend on
the developer's real `gh` installation, account, network, or repositories.

Focused Xcode/component tests should verify:

- focused repo/context capture and stale retarget rejection;
- PR projection into the existing History tab placeholder;
- current-branch overall check status beside compact counts, including
  failing, pending, passing, cancelled, skipping, unknown, and no-checks;
- explicit filter/sync acquisition and retained failures;
- action-registry routing from Git panel and command palette;
- pending and unresolved operation reprojection after tab/window retarget or
  close;
- targeted local/GitHub refresh after each authoritatively classified mutation
  outcome, retained stale state and mutation exclusion while unresolved, and
  explicit Sync reconciliation;
- native Create/Merge form lifecycle, retained input, and termination cleanup;
- one-use confirmations with exact target/options;
- browser handoff source/destination and opener decline;
- activity persistence and private dispatch traces; and
- SSH/remote contexts start no local `git` or `gh`.

Hosted AppKit tests should verify that Create/Merge forms and confirmations
block background interaction while their actual controls remain operable and
that focus returns to the originating Git surface only when it is still valid.

Closeout verification must include:

- focused SwiftPM suites;
- focused Xcode selectors in their owning schemes;
- `just unit-test`;
- `just component-test`;
- `just integration-test`;
- `just build-debug-app`;
- `swiftlint lint --no-cache --only-rule file_length`;
- `git diff --check`; and
- an SSH/privacy filesystem scan proving no remote helper path or secret was
  introduced into GitHub execution.

All Xcode tests use `-enableCodeCoverage NO` through the maintained recipes.

## User-Owned UI Acceptance

The user owns final manual acceptance for:

- PR-section density, hierarchy, truncation, loading, stale, empty, auth, and
  error states at common window sizes;
- keyboard and pointer use of filter, Sync, row actions, Create, and Merge;
- Create form title/body/base/draft behavior and clear Push/Publish wording;
- current-branch overall check status beside compact bucket counts, including
  distinct unknown and no-checks presentation;
- diverged and live server/local-tracking mismatch unavailability wording;
- deleted-fork closed/merged rows and unavailable head-dependent actions;
- no-upstream already-published, absent-head, and differing-head Create
  consequences;
- checkout confirmation with real compatible and conflicting dirty trees;
- close and merge confirmation wording;
- applied, not-applied, and unresolved Create/Close/Merge outcome wording,
  including blocked retry and Sync recovery when server truth is ambiguous;
- ordinary merge-method selection, queue-controlled method context, and
  cleanup-choice clarity;
- exact queue capability/status, deferred merge, and partial-outcome wording;
- system-browser and embedded-browser destinations;
- multi-tab/window retarget behavior while reads and mutations are running;
  and
- real `gh` authentication, repository ambiguity, fork, permission, and
  protected-branch failures.

Automated checks can prove contracts, routing, command construction, native
event handling, and diagnostics. They do not claim subjective UI acceptance or
real GitHub account behavior.

## Acceptance Mapping

- `gh` authentication failure is handled clearly.
  - Satisfied by host-qualified auth state when the host is known,
    pre-resolution auth state when it is not, distinct
    missing/auth/ambiguous states, non-interactive execution, and actionable
    recovery.
- Current branch PR metadata is shown when available.
  - Satisfied by branch/HEAD-bound current PR state with number, title, state,
    draft, base/head, mergeability, typed overall check status, and compact
    counts, plus stable base repository/number row identity when a historical
    PR's head repository is no longer available.
- Create PR supports title, body, base, draft, and push/publish as needed.
  - Satisfied by the native form, live server-head authorization, strict
    ahead/not-behind push policy, explicit no-upstream remote selection with
    direct Create for an equal live head or Publish for an absent live head,
    non-interactive `gh pr create`, and exact post-start reconciliation that
    classifies applied, not applied, or unresolved without trusting subprocess
    status alone.
- Merge/close/checkout confirm when high consequence.
  - Satisfied by always-confirm close/merge, dirty-tree checkout confirmation,
    ordinary selected-method or queue-authority bindings, final live preflight,
    including checkout's authoritative preflight inside queued execution, and
    no force/admin bypass, plus exact post-start reconciliation before mutation
    ownership is released or merge cleanup can proceed.
- PR review comments are not modeled.
  - Satisfied by excluding comments, reviews, remote diff/review panes, and
    composer review semantics from every contract and surface.

## Done Boundary

`git-changes.09` is complete when:

```text
The followed local Git repository resolves to exact GitHub/auth state through non-interactive gh.
The Git panel shows explicit current-branch PR and filtered-list states without panel-open polling, including typed overall check status beside compact counts.
Create PR captures title, body, base, and draft, and uses live server-head authority before any explicit push/publish or creation.
Open PR follows the TOML-backed system/embedded browser destination.
Checkout, close, and merge use exact targets, required confirmations, and final live preflight; checkout performs its authoritative final preflight inside queued execution, and queue-required merges use exact-base queue authority without a user strategy flag.
Every started Create, Close, or Merge command is reconciled after every reported outcome and classified from exact server truth as applied, not applied, or unresolved; unresolved state blocks same-repository GitHub mutations until truth is established.
Immediate merge cleanup is optional, non-force, ordered, and runs only after an applied immediate merge while its exact confirmed bindings remain valid.
Last-known-good GitHub state, SQLite TTL caching, stale-result rejection, operation ownership, and unresolved-operation exclusion are verified.
Remote contexts start no local git or gh work.
Focused automated checks and the debug app build pass, while manual UI acceptance remains user-owned.
```

Completing `.09` must not claim PR review/comments, remote diff panes, general
Git sync, force/admin workflows, worktrees, provider abstraction, pagination,
or idle GitHub polling.
