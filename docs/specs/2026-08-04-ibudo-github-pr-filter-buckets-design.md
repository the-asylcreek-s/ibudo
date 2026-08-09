# GitHub Pull Request Filter Buckets

**Status:** Accepted

**Supersedes:** The pull-request presentation, filter selection, refresh, and
cache-acquisition contracts in
`2026-07-30-ibudo-git-changes-09-design.md`. All unrelated `.09` contracts
remain in force.

## Goal

Make pull-request filtering immediate and predictable by treating the GitHub
CLI as an external API adapter and by giving every visible filter combination
its own stale-while-revalidate bucket.

The Pull Requests panel presents one list. `Current Branch` is an orthogonal
scope toggle for that list, not a separate current-pull-request section.

## Product Contract

The selected pull-request list is the combination of:

- branch scope: `All Branches` or `Current Branch`;
- state: `All`, `Open`, `Merged`, or `Closed`.

This produces eight independently cached buckets per repository context:

| Branch scope | States |
| --- | --- |
| All Branches | All, Open, Merged, Closed |
| Current Branch | All, Open, Merged, Closed |

`All Branches + Open` is selected initially.

Enabling `Current Branch` replaces the visible list with the matching
current-branch bucket. Disabling it returns to the matching all-branches
bucket. The selected state filter does not change when the branch scope
changes.

There is no separate current-branch pull-request projection or hidden ninth
bucket in the panel.

## Query Identity

Each bucket is identified by:

```text
repository identity
repository context generation
branch scope
pull-request state
```

The `Current Branch` scope additionally includes the exact published branch
identity needed by the external API request. A local branch or published-head
change produces new current-branch query identities without invalidating the
four all-branches buckets.

Rows and responses remain bound to stable GitHub repository and pull-request
identities. Titles and visible branch labels are never used as identity.

## Selection And Refresh

Filter selection and refresh are different operations.

Selecting a bucket:

1. updates the selected query immediately;
2. immediately projects that bucket's retained value, if present;
3. performs no read when the bucket is fresh;
4. starts a read for only that bucket when it is missing or stale.

Selecting the already-selected bucket is a no-op.

The header refresh button force-refreshes only the selected bucket. It does
not refresh repository metadata, another state bucket, another branch-scope
bucket, current-branch checks, or a separate current-pull-request query.

Repository or authentication resolution may occur when required to execute
the selected external API request, but filter selection must not be routed
through a repository-wide synchronization workflow.

## Stale-While-Revalidate

Each of the eight buckets independently owns:

- retained rows;
- freshness;
- refresh state;
- last failure;
- query generation;
- in-flight acquisition identity.

Selection projects retained rows before starting revalidation. A stale bucket
continues to show its retained rows with bucket-specific refresh status.

A valid response is accepted into the bucket that originated it even when the
user has since selected another bucket. It may warm that bucket's cache, but it
must not replace the currently visible list.

At most one equivalent read should be active for the same bucket. A newer
forced refresh of that bucket supersedes its older generation. Reads for
different buckets may complete independently and are not reported as failures
merely because selection changed.

A bucket failure marks only that bucket stale or failed. It does not make the
repository, another bucket, or the selected filter unavailable.

## External API Boundary

The GitHub CLI is an implementation detail of the GitHub service adapter.

The panel, presentation model, action handlers, workflow coordinator, and
repository store operate on typed pull-request queries and results. They do
not assemble commands, interpret CLI output, or coordinate multiple unrelated
GitHub reads to satisfy a filter change.

The production GitHub service translates one bucket query into one bounded
pull-request-list request:

```text
gh pr list --repo <repository> --state <state> --limit 30 --json <fields>
```

For `Current Branch`, the adapter adds the published head constraint required
for that branch. Parsing and GitHub/CLI failure classification remain inside
the service boundary and return typed results to the caller.

Operations such as Create, Close, Checkout, and Merge may perform their own
authoritative external API reads. Those reads do not become filter buckets and
do not broaden a list refresh.

## Action Contract

Filter controls dispatch a local selection request containing the complete
desired bucket identity. The selection request must not invoke the GitHub CLI.

If the selected bucket needs acquisition, the runtime starts a bucket-scoped
read after publishing the new selection and any retained rows.

`github.refresh_pull_requests` remains the explicit header refresh action, but
its effect changes to force-refreshing only the selected bucket.

Rapid selection follows latest-selection-wins presentation while allowing
valid reads for previously selected buckets to populate their own caches.
Superseded reads are not surfaced as user-facing unavailable actions.

## Presentation

The header contains:

- `Pull Requests`;
- the refresh button;
- the create button;
- `Current Branch` as the independent scope capsule;
- the state capsules in the order `All`, `Open`, `Merged`, `Closed`.

Exactly one state capsule is selected. `Current Branch` may independently be
selected. The visible rows always belong to the resulting composite bucket.

Selection feedback is immediate. Loading, refreshing, retained-data, empty,
and failure messages describe only the visible bucket. Idle empty state is
presented as no pull requests, not as loading.

## Migration From `.09`

The implementation removes the panel's separate current-pull-request slice
and replaces the state-only list key with the composite bucket key.

Existing cached all-branches state lists may migrate directly to their
equivalent all-branches buckets. Existing single-current-pull-request cache
entries do not represent current-branch list buckets and must not be migrated
as if they did.

The existing full `refresh(targetID:filter:)` workflow must no longer serve
filter selection. Repository-wide synchronization remains available only to
workflows that genuinely require it outside this panel contract.

## Acceptance Criteria

- The panel exposes the eight branch-scope and state combinations.
- `All Branches + Open` is the initial selection.
- Selecting any filter changes its visual state immediately.
- A fresh cached bucket is displayed without a network request.
- A missing or stale bucket reads only that bucket.
- Refresh force-refreshes only the visible bucket.
- Current Branch replaces the list rather than presenting a special PR view.
- Switching away does not invalidate or reject a valid response for another
  bucket.
- Re-selecting the active bucket performs no work.
- Rapid switching does not produce user-facing unavailable results.
- Failures and retained data remain isolated per bucket.
- GitHub CLI command construction and parsing remain inside the GitHub service
  adapter.
- Filter selection performs no repository-wide or current-PR synchronization.
