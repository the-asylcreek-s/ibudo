# Ibudo Git Changes 06 Design

Date: 2026-07-23

Task: `git-changes.06: Git Refresh And File Watch Coordination`

## Brainstorm Result

No user-facing clarification is needed before writing this specification.

The catalog, completion tracker, Git and Changes contract, completed Git sidebar,
file-watch, diagnostics, and Changes-pane work, current runtime seams, local
references, and primary Apple/Git documentation settle the task-level decisions:

- Add one refresh coordinator per canonical local repository, shared by all
  currently relevant Ibudo consumers of that repository.
- Keep watcher demand bounded to the visible Git sidebar and visible captured
  Changes panes. Hidden and background surfaces release demand and revalidate
  when they become relevant again.
- Watch the worktree and Git-resolved administrative paths. Do not assume
  `<repo>/.git` is a directory or that all metadata is inside the worktree.
- Coalesce watcher bursts by repository while unioning refresh domains. A later
  event must not erase an earlier index, HEAD, ref, or rescan implication.
- Manual refresh and successful mutation completion bypass watcher delay but
  still enter the same repository coordinator.
- Share status acquisition across consumers. Pane-specific diff acquisition
  remains owned by each captured Changes pane.
- Keep the existing repository store and surface generations as final stale
  result guards.
- Do not add polling when the cache freshness threshold expires.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `git-changes.06`, its
  dependencies, exit criteria, and downstream tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md`.
- `docs/specs/2026-06-02-ibudo-git-and-changes-contract-design.md`.
- `docs/architecture-decisions/08-git-and-changes-architecture.md`.
- `docs/architecture-decisions/23-testing-strategy.md`.
- Completed `git-changes.01`, `.02`, `.03`, `.04`, and `.05` designs, plans,
  completion evidence, and the Git-panel stale-while-revalidate design.
- Completed `file-preview.04` design, plan, completion evidence, watcher
  contracts, service, coordinator, and tests.
- Completed `activity-diagnostics.02` design and completion evidence.
- Current source around `GitRepositoryStore`,
  `GitRepositoryRefreshService`, `GitOperationQueue`,
  `GitRepositoryMutationService`, `GitFocusedRepoRuntimeModel`,
  `GitFocusedRepoRuntimeStore`, `GitRuntimeCoordinator`,
  `ChangesPaneRuntimeModel`, `DiffRuntimeCoordinator`,
  `LocalFileWatchService`, `FileWatchCoalescer`, and their focused tests.
- Local references under
  `/Users/asyl/Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`.
- Apple File System Events documentation for stream latency, file events,
  dropped-event rescan requirements, and root-change behavior.
- Git documentation for `rev-parse --absolute-git-dir`,
  `--git-common-dir`, `--git-path`, repository layout, and linked worktrees.

## Decision

Add repository-keyed Git refresh coordination over the completed Git store,
refresh service, local watcher primitives, runtime trace policy, sidebar runtime,
and captured Changes-pane runtime.

```text
relevant local Git consumer
  -> repository demand registration
  -> Git-resolved worktree and administrative watch layout
  -> repository watcher event routing
  -> repository-keyed refresh coordinator
       -> coalesce and union refresh domains
       -> cancel or supersede obsolete work
       -> GitRepositoryRefreshService
       -> GitRepositoryStore generation acceptance
  -> current consumer publication
       -> followed Git sidebar snapshot
       -> visible captured Changes-pane diff reacquisition
  -> bounded runtime traces and failure activity
```

The coordinator schedules authoritative Git reads. It is not a second repository
model, file index, diff cache, polling service, or view-owned refresh path.

## Scope

Included:

- Add Git-specific local repository watch contracts and watch-layout resolution.
- Resolve the worktree, worktree-specific Git directory, common Git directory,
  index, HEAD, refs, and packed-refs paths through Git.
- Share one active repository watch set across relevant consumers of the same
  canonical repository.
- Register demand from the visible Git sidebar and visible captured Changes
  panes.
- Stop repository watchers when no relevant consumer remains.
- Revalidate a consumer when it becomes relevant before relying on future
  watcher events.
- Coalesce watcher events per repository over a bounded short window.
- Union refresh domains across a burst and while a refresh is already running.
- Route context resolution, watcher events, manual refresh, and successful
  mutation completion through the same repository coordinator.
- Refresh the repository store once, then publish only to current consumers.
- Reacquire visible Changes-pane diffs after accepted status changes without
  retargeting captured panes.
- Cancel obsolete scheduled, watcher, status, and pane refresh work.
- Retain existing last-known-good sidebar snapshots and Changes documents during
  revalidation.
- Trace refresh timing, coalescing, cancellation, stale rejection, rescan
  fallback, and watcher lifecycle.
- Surface selected/visible watcher and refresh failures through bounded Git
  Activity Events using existing failure presentation where applicable.

Excluded:

- History and stash mutation workflows; those remain `git-changes.07`.
- Branch workflows; those remain `git-changes.08`.
- GitHub PR workflows, `gh`, or GitHub polling; those remain
  `git-changes.09`.
- Fetch, pull, push, publish, or any automatic network operation.
- Remote Git, remote file watching, SFTP, or running local `git -C` against
  remote paths.
- Cache-expiry timers, fixed-interval polling, idle polling, or automatic fetch.
- Durable watcher registrations, event queues, refresh tasks, or Git snapshots.
- Large-repository tuning, adaptive debounce, watcher budgets, or profiling
  work beyond bounded correctness safeguards; those remain `hardening.02`.
- New Git sidebar controls, Changes-pane controls, diff modes, renderer
  behavior, staging granularity, destructive actions, or visual redesign.
- Replacing Git CLI reads with libgit2 or a filesystem-derived Git model.
- A generic refresh framework for unrelated services.

## Route Through Completed Work

Use completed work directly:

- `GitRepositoryStore` remains the canonical repository-root cache and the final
  per-slice generation guard.
- `GitRepositoryRefreshService` remains the only status/history/stash snapshot
  acquisition path.
- `GitRepositoryMutationService` and `GitOperationQueue` remain the mutation
  authority. Their returned `GitOperationCompletion.refreshDomains` values
  determine post-mutation refresh scope.
- `GitFocusedRepoRuntimeModel` remains the Git sidebar's follow-mode context,
  presentation, and source-pane authority.
- The Git-panel stale-while-revalidate behavior remains intact: cached safe
  content stays visible while current data is acquired.
- `ChangesPaneRuntimeModel` remains the captured repo, pane generation,
  active source mode, last-safe-document, and pane-specific diff authority.
- `DiffRuntimeCoordinator` remains the owner of one Changes runtime model and
  renderer handle per pane content ID.
- Existing Git command cancellation continues to terminate the associated
  process when possible.
- Existing file-watch production primitives and explicit `stop()` lifecycle may
  be reused behind Git-owned contracts.
- Existing `RuntimeTraceRecorder` and `ActivityEventStore` carry observability.

Do not route background watcher events through `ActionDispatcher`. Actions remain
user-command receipts; watcher events are internal repository refresh receipts.

## Repository Demand And Watch Lifetime

The app runtime owns repository demand registrations.

Demand sources:

- The selected workspace tab's Git sidebar while the right sidebar is visible
  in Git mode and its followed context resolves to a local repository.
- A captured Changes pane while that pane is visible and its captured repository
  remains a valid local repository.
- A manual command may issue a one-shot refresh for its validated local context
  without creating persistent watcher demand.

Demand rules:

- Canonical repository root is the sharing key.
- Multiple consumers of one repository share one watch set and one refresh
  coordinator entry.
- A visible captured Changes pane may keep local demand even when terminal focus
  moves elsewhere. Its captured local identity, not current terminal focus,
  authorizes that demand.
- A background workspace tab, hidden Git sidebar, or hidden Changes pane does
  not retain watcher demand.
- When a surface becomes relevant, register the watch set first, then request an
  immediate catch-up refresh. Events arriving during the refresh become pending
  trailing work.
- When the final consumer leaves, invalidate ownership synchronously, stop all
  subscriptions, cancel scheduled and in-flight work, and remove runtime-only
  failure-dedup state.
- A root-changed event invalidates the affected repository watch layout and
  subscriptions. While demand remains, revalidate the canonical local
  repository, resolve and install its current watch set, then request a broad
  catch-up refresh.
- A watcher stream that finishes or fails clears its active registration so a
  later lifecycle reconcile can restart it.

This is deliberately narrower than watching every cached or open repository.
`hardening.02` may revise resource policy with measured evidence.

## Repository Watch Layout

Add a Git-owned resolver that accepts a validated canonical local repository root
and returns a watch layout derived through Git.

The layout must distinguish:

```text
canonical worktree root
worktree-specific Git directory
common Git directory
resolved index path
resolved HEAD path
resolved refs directory
resolved packed-refs path
```

Resolution rules:

- Use Git plumbing such as `rev-parse --absolute-git-dir`,
  `--git-common-dir`, and `--git-path`; do not join `.git` paths by assumption.
- Normalize relative Git output against the command's explicit repository root.
- Accept only absolute local paths after normalization.
- Administrative paths may validly live outside the worktree for linked
  worktrees and submodules. Their trust comes from the Git resolver result, not
  lexical containment in the worktree.
- Reject remote path syntax, NUL bytes, malformed paths, unresolved paths, and
  repository identity mismatches before watcher creation.
- Treat `.git` files, linked-worktree administrative directories, missing
  packed refs, unborn HEAD, and delete/recreate flows as normal repository
  layouts.

Watch sources:

- Recursively watch the worktree for tracked, untracked, created, removed, and
  renamed content changes.
- Watch the resolved index and HEAD with delete/recreate recovery.
- Watch the resolved refs directory and packed-refs path.
- Use the resolved common directory where Git stores shared refs.
- Deduplicate overlapping physical watch paths within one repository layout.

FSEvents dropped-detail flags, unknown broad events, and watched-root replacement
must produce a rescan-style repository refresh. Root-change detection must use
the required FSEvents stream flag when that signal is part of the source.

Git remains authoritative after every event. Watcher path classification only
chooses refresh domains; it never mutates cached Git truth directly.

## Event Routing

Use a small pure routing policy.

| Signal | Required refresh effect |
| --- | --- |
| Worktree content create/change/remove/rename | Working-tree status and active visible Changes-pane diffs |
| Index change or replacement | Working-tree status and active visible Changes-pane diffs |
| HEAD change or replacement | Working-tree status, active visible Changes-pane diffs, and History invalidation |
| Branch/tag refs change | Working-tree status, active visible Changes-pane diffs, and History invalidation |
| Packed-refs change | Working-tree status, active visible Changes-pane diffs, History invalidation, and Stash invalidation; revalidate Stash immediately only when the current consumer already presents stash data |
| Stash ref change | Stash invalidation; revalidate immediately only when the current consumer already presents stash data |
| Root-changed event | Invalidate the affected watch layout and subscriptions; while demand remains, revalidate and reinstall the watch set, then broadly refresh currently materialized slices and active diffs |
| Dropped, unknown, or unclassifiable event | Broad local repository refresh for currently materialized slices and active diffs |

History and stash invalidation follows the shipped lazy-slice policy:

- If the current consumer already presents an affected History or Stash slice,
  revalidate that materialized slice immediately.
- Otherwise retain cached values, mark the affected slice invalidated, and
  revalidate on the next History-tab visit.
- Do not introduce `.07` history or stash mutations.

When classification is uncertain, request the broader safe local refresh.
Correctness must not depend on filtering object writes, hook files, lock files,
or other Git-internal noise. Safe noise filtering may be added only when it does
not suppress observable repository changes.

## Refresh Requests

Represent each request with enough typed information to coordinate and diagnose
it:

```text
canonical repository root
trigger: context | watcher | manual | mutation
requested repository slices
active-diff invalidation flag
operation ID when mutation-triggered
consumer receipts
repository refresh generation
created time
```

A sidebar consumer receipt captures:

```text
workspace ID
workspace tab ID
source pane content ID
resolved context generation
terminal provider generation
canonical repository root
```

A Changes-pane consumer receipt captures:

```text
pane content ID
captured repository identity
pane acquisition generation
active source mode
```

Consumer receipts authorize publication, not repository acquisition. A shared
repository refresh may remain useful to another current consumer after one
consumer becomes stale.

## Coalescing And Precedence

Use one repository-keyed state machine:

```text
idle
  -> scheduled
  -> running
  -> idle
       or immediate trailing run when pending domains exist
```

Required behavior:

- Watcher events enter a bounded short coalescing window. Reuse the existing
  275 ms default initially; the exact duration is an implementation default,
  not an acceptance threshold.
- Pending requests union repository slices, diff invalidation, triggers, and
  relevant mutation IDs.
- At most one shared repository snapshot acquisition runs per canonical repo.
- Events received while acquisition runs produce at most one trailing run with
  the union of still-pending domains.
- A scheduled watcher refresh is promoted immediately when a manual or mutation
  request arrives.
- A manual request never waits for a fresh debounce window.
- A successful mutation uses its returned refresh domains and never waits for
  the filesystem watcher to confirm the mutation.
- A same-repository request already running is allowed to finish; a current
  manual or mutation request received during it gets one immediate trailing run
  so the newer point-in-time state is acquired.
- Context replacement immediately invalidates that consumer receipt. Cancel
  scheduled or in-flight work only when no remaining current consumer can use
  it, the repository identity is replaced, the app tears down, or an
  incompatible generation supersedes the request.
- Cancellation is cooperative. Every late result still passes store and
  consumer identity guards.

Do not use a single latest-event slot when it would discard earlier refresh
domains.

## Trigger Matrix

| Trigger | Scheduling | Repository slices | Surface effect |
| --- | --- | --- | --- |
| Local context resolves or rebinds | Immediate | Working tree | Publish only to the current followed sidebar receipt |
| Watcher burst | Coalesced | Routed union | Update all current consumers for the repo |
| Sidebar manual Refresh | Immediate | Working tree; add History/Stash when the History tab is selected | Preserve cached panel content while revalidating |
| Changes-pane manual Refresh | Immediate | Working tree | Reacquire only that pane's active diff after shared status acceptance |
| Stage/unstage completion | Immediate | Completion domains, normally status | Refresh current sidebar status and active visible Changes-pane diffs |
| Commit completion | Immediate | Completion domains, including branch/status/history | Refresh status and active diffs; invalidate or refresh History by current visibility |
| Surface becomes visible/relevant | Immediate after watch registration | Slices needed by that surface | Catch up before relying on later events |

Cache `staleAfter` remains freshness metadata. Expiry alone does not schedule a
refresh.

## Shared Status And Changes-Pane Diffs

All sidebar and Changes-pane status requests enter the repository coordinator.
They must not start competing `GitRepositoryStore` generations for the same
repository event.

After an accepted working-tree outcome:

- The current followed sidebar receives the accepted repository snapshot.
- Each visible captured Changes pane for that repository may reacquire its
  current diff source from the accepted status snapshot.
- Pane-specific diff acquisition remains cancellable and generation checked.
- Different visible Changes panes may acquire different active source modes.
- A hidden Changes pane does not acquire a diff. It refreshes when it becomes
  visible.
- Focus or sidebar retargeting never changes a captured pane's repository.
- One pane closing cancels only its pane-specific diff work and removes its
  demand. Shared repository work continues if another consumer remains.

Mutation completion fan-out must use the coordinator. The initiating surface
must not refresh only itself while leaving another visible surface stale.

## Stale Results And Cancellation

The repository store remains the final shared acquisition guard:

- canonical repository root must match;
- request and per-slice refresh generations must be current;
- mismatched or superseded outcomes are discarded.

Sidebar publication additionally requires:

- current workspace and workspace tab;
- current resolved context generation;
- current source pane content ID;
- current terminal provider generation;
- current canonical local repository root.

Changes-pane publication additionally requires:

- the same pane content ID;
- the same immutable captured repository identity;
- the current pane request/document/generation and source mode;
- an open runtime model.

Important distinctions:

- Sidebar focus/repo changes invalidate sidebar receipts and cancel request work
  that is not still useful to another current consumer.
- Focus changes do not invalidate an otherwise current captured Changes-pane
  receipt.
- Cancellation does not authorize publication. A cancelled task that completes
  late is still rejected by identity.
- A discarded result must not clear a newer pending, refresh, failure, or
  mutation state.

## Local And Remote Boundary

Only typed local repository contexts may create repository watchers or invoke
local Git.

- A followed SSH, remote tmux, remote nvim, or other typed remote context
  unregisters prior sidebar demand, cancels obsolete sidebar work, and keeps the
  existing remote-Git-unavailable state.
- Remote path strings are never reinterpreted as local paths.
- No local watch-layout resolver or `git -C` command runs for a remote context.
- A separately visible captured local Changes pane remains valid local work even
  when terminal focus moves to a remote pane.
- Future remote Git must use the remote capability boundary and must not reuse
  this local watcher service.

## Failure Behavior

Watcher startup or stream failure:

- Clear the active watch registration.
- Keep last-known-good Git and Changes content.
- Keep manual refresh available.
- If root-changed recovery cannot revalidate the canonical local repository or
  reinstall its watch set, apply this same failure behavior.
- Record a failed watcher trace and one deduplicated Git Activity Event per
  repository and diagnostic code, carrying bounded current panel or pane context
  when available.
- Allow lifecycle reconciliation to retry after the scope changes or restarts.

Automatic refresh failure:

- Preserve the store's last successful slice values.
- Preserve the Changes pane's last safe document.
- Scope existing stale/failure presentation to the affected slice or pane.
- Record bounded diagnostics.
- Do not blank unrelated surfaces or show a global error.

Manual or mutation-triggered failure keeps existing actionable inline and
Activity Event behavior. Mutations are not automatically retried.

Deduplicate watcher and automatic-refresh failure activity by canonical
repository identity and diagnostic code until a successful refresh or watcher
restart clears the key.

## Diagnostics

Preserve existing Git sidebar, repository store, command, and Changes-pane
traces. Add repository-coordinator evidence for:

```text
git.watch.subscription_started
git.watch.subscription_stopped
git.watch.subscription_failed
git.watch.event_received
git.watch.rescan_requested
git.refresh.requested
git.refresh.coalesced
git.refresh.started
git.refresh.cancelled
git.refresh.completed
git.refresh.failed
git.refresh.stale_discarded
```

Trace attributes may include:

- opaque repository identity;
- trigger and requested slices;
- active-diff invalidation;
- request, refresh, context, and pane generations;
- workspace, tab, source pane, and Changes pane IDs;
- operation ID and operation family;
- consumer count;
- coalesced event/request count;
- cache hit/miss;
- cancellation or stale-rejection reason;
- duration and diagnostic code.

Use bounded display paths only where needed. Do not record raw Git output,
patches, file contents, full unbounded paths, terminal output, environment
values, credentials, or watcher payload dumps.

Routine coalescing, cancellation, and stale rejection remain runtime traces.
Activity Events are for watcher failures and current user-visible refresh or
mutation failures.

## UI Behavior

No new persistent UI is required.

Git sidebar:

- Safe cached rows stay visible while automatic or manual revalidation runs.
- The existing refresh affordance reflects current working-tree acquisition.
- Automatic refresh reconciles existing rows and retained panel state.
- Current slice failures use existing scoped stale/failure presentation.

Changes pane:

- Last safe content remains visible while watcher-triggered status and active
  diff acquisition run.
- Selection, file rail state, scroll/focus restore intent, and current source
  mode follow the completed `.05` reconciliation rules.
- Removed paths lose invalid selection and action identity through existing
  refresh reconciliation.
- The WebView and pane runtime are not recreated solely because a watcher event
  arrived.

Manual visual and interaction acceptance remains user-owned. Automated evidence
must prove runtime state, refresh routing, and trace behavior without claiming
visual signoff.

## Persistence

Repository watch layouts, demand registrations, watcher generations, coalesced
requests, pending domains, consumer receipts, cancellation state, and failure
deduplication are runtime-only.

Do not persist:

- active watch paths or subscriptions;
- repository event queues;
- refresh tasks or receipts;
- status or diff payloads as restore authority;
- remote-to-local path interpretations.

Session restore recreates existing sidebar and Changes-pane intent. Watchers
start only after a restored surface becomes relevant and its local repository
identity is revalidated.

## Required Safeguards And Deferred Optimizations

Required correctness safeguards:

- canonical repository identity;
- Git-resolved worktree and administrative paths;
- bounded coalescing with domain union;
- one active shared status acquisition per repository;
- one trailing pass for events received during acquisition;
- immediate post-mutation refresh;
- explicit watcher/task teardown;
- process cancellation plus late-result rejection;
- dropped-event broad refresh;
- local-only context validation;
- last-known-good content preservation;
- bounded redacted diagnostics.

Deferred without evidence:

- adaptive debounce;
- automatic cache-expiry polling;
- watcher activation for every cached repository;
- suppression of all self-generated watcher events;
- broad Git-internal path filtering;
- dynamic large-repo watcher budgets;
- speculative incremental status parsing;
- automatic network refresh.

## Testing

Use the cheapest reliable layer and real temporary repositories for Git behavior.

### Pure And SwiftPM Tests

- Watch-layout path validation rejects remote, relative, malformed, and
  mismatched repository results.
- Event routing maps worktree, index, HEAD, refs, packed refs, stash, and broad
  events to the correct domain union.
- Coalescing unions domains across a burst.
- Events during an active refresh produce one trailing run.
- Manual and mutation triggers promote scheduled watcher work immediately.
- Loss of final demand cancels scheduled and active work.
- Late cancelled results cannot publish.
- Failure activity deduplicates and resets after success or restart.
- `GitOperationCompletion.refreshDomains` maps to repository slices and active
  diff invalidation without rebuilding mutation-specific policy in views.

### Real Repository And Watcher Evidence

- Ordinary tracked and untracked worktree edits refresh status.
- External `git add` changes index truth and refreshes status/diffs.
- External commit, checkout, reset, or ref update refreshes branch/status and
  invalidates History correctly.
- After `git pack-refs --all` packs `refs/stash`, external `git stash clear`
  changes `packed-refs`, invalidates Stash, and immediately refreshes a
  currently presented stash slice.
- Index and HEAD delete/recreate sequences recover.
- A linked worktree resolves and watches its worktree-specific Git directory and
  common refs correctly.
- A `.git` file or submodule-style administrative layout is not treated as a
  `.git` directory.
- A root-changed fake event invalidates the old watch layout, reinstalls the
  current watch set while demand remains, requests a broad catch-up refresh, and
  observes a subsequent event through the recovered subscriptions.
- Dropped fake events request a broad authoritative refresh.
- Real watcher tests are serialized, timeout-bounded, and clean up temporary
  paths.

### Runtime And Component Tests

- Visible Git sidebar starts local repository demand; hiding or changing mode
  releases it.
- A visible captured Changes pane registers its captured repository without
  following terminal focus.
- Sidebar and Changes pane for one repo share one watch set and one status
  acquisition.
- Background tabs and hidden Changes panes do not retain demand or acquire
  diffs.
- Becoming relevant registers the watcher before catch-up refresh and processes
  an event received during that refresh.
- Rapid watcher events coalesce without losing index/HEAD implications.
- Manual refresh bypasses watcher delay.
- Successful stage/unstage refreshes the initiating and other visible current
  consumers.
- Successful commit refreshes branch/status/diffs and applies History
  invalidation policy.
- Source-pane, provider-generation, workspace-tab, and repo retarget changes
  reject stale sidebar publication.
- Captured-pane generation and close reject stale Changes publication.
- Remote contexts create no local watcher and invoke no local Git command.
- Watcher and automatic-refresh failures preserve safe content and produce
  bounded traces/activity.
- Cancellation traces show the cancelled request, reason, and duration.

### Verification Boundary

Run focused SwiftPM and Xcode selectors for the Git store/refresh service, watch
routing/coalescing, focused-repo runtime, Changes-pane runtime, and bootstrap
lifecycle:

```sh
just swiftpm-test
just focused-test IbudoComponentTests IbudoComponentTests/GitRefreshCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapChangesPaneTests
IBUDO_REAL_FILE_WATCHER_SMOKE=1 just focused-test IbudoComponentTests IbudoComponentTests/GitRepositoryWatchProductionSmokeTests
just build-debug-app
swiftlint lint --no-cache --only-rule file_length
git diff --check
git diff --no-index --check /dev/null docs/specs/2026-07-23-ibudo-git-changes-06-design.md
```

All Xcode tests must use the shared DerivedData path, run serially, and pass
`-enableCodeCoverage NO` through the repository recipes.

## Exit Criteria Mapping

| Catalog criterion | Design answer |
| --- | --- |
| Git status refreshes are coalesced. | One canonical-repo coordinator uses bounded watcher coalescing, domain union, one active acquisition, and one trailing pass. |
| Mutations trigger targeted refresh. | Successful mutations submit their returned `refreshDomains` immediately and fan accepted state out to all current repo consumers. |
| Stale async results are discarded when focus/repo changes. | Store generations guard shared acquisition; consumer receipts guard sidebar and captured-pane publication. |
| Stale guards include resolved context generation and source pane for sidebar work. | Sidebar receipts require workspace, tab, source pane, context generation, provider generation, and canonical repo identity. |
| Remote SSH/tool contexts never start local watchers or Git commands. | Only validated typed local contexts can register repository demand or enter the local Git resolver/refresh path. |
| Trace evidence shows refresh timing and cancellation. | Repository watcher and refresh spans include trigger, domains, generations, duration, cancellation, coalescing, and stale-rejection reason. |

## Completion Evidence

`git-changes.06` is complete when implementation evidence shows:

```text
The visible Git sidebar and visible captured Changes panes share repository-keyed local watcher and refresh coordination.
Worktree, index, HEAD, refs, packed-refs, manual refresh, and successful mutation completion route through one authoritative coordinator.
Watcher bursts coalesce without losing refresh domains, and events received during acquisition produce one bounded trailing pass.
Root-changed recovery reinstalls the current watch layout while demand remains, catches up authoritatively, and observes later events.
Status acquisition is shared; current captured panes reacquire only their pane-specific active diffs.
Sidebar publication requires current resolved generation and source pane, while captured panes remain bound to their immutable local repository.
Remote contexts start no local watcher and run no local Git command.
Obsolete work is cancelled, late results are rejected, and traces prove timing, cancellation, rescan fallback, and stale discard.
Safe cached sidebar state and last-safe Changes documents survive revalidation and failure.
Focused pure, real-repository, watcher, runtime, and component tests execute and pass.
The debug app builds, SwiftLint file_length has no errors, whitespace checks pass, and manual UI acceptance remains user-owned.
```
