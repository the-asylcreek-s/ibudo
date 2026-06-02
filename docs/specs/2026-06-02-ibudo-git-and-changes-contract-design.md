# Ibudo Git And Changes Contract Design

Date: 2026-06-02

## Purpose

This document defines Ibudo's Git and changes contract for `architecture-contracts.04`.

It locks repo-scoped Git ownership, operation queues, Git sidebar context, Changes pane capture, reusable diff renderer authority, PR boundaries, destructive safety, diagnostics, and test evidence.

## Contract Summary

Ibudo owns Git state through repo-scoped native models and services. Views render state and dispatch actions; they do not parse Git output, own mutations, or decide stale safety.

The Git sidebar is a follow-mode panel resolved from the last focused local terminal cwd. Changes panes are captured repo panes. Diff rendering uses a native pane host with a bundled WKWebView renderer, while native services remain authoritative for Git state, patch safety, composer comment chips, confirmations, diagnostics, and lifecycle.

Local Git uses the `git` CLI. Scoped GitHub PR operations use the `gh` CLI. Remote Git is unavailable until a later remote capability contract explicitly adds it.

## Repo Ownership

`GitRepositoryModel(repoRoot)` is the source of truth for a local repository known to Ibudo.

Expected model domains:

| Domain | Role |
| --- | --- |
| Repository metadata | Repo root, display name, remotes, default branch, capabilities, and availability. |
| Branch state | Current branch, upstream, ahead/behind, local branches, and remote branches. |
| Working tree state | Staged, unstaged, untracked, conflicted, renamed, deleted, ignored, and partially staged files. |
| Stash state | Stash list metadata and selected stash diff state. |
| History state | Recent commits, paginated history, and file history request state. |
| Pull request state | GitHub metadata loaded through `gh`, scoped to the current repo. |
| Operation queue | Serialized mutations and pending operation state for the repo. |
| Diff cache | Rebuildable diff payloads, cache keys, size classifications, and freshness metadata. |
| Refresh coordinator | Coalesced, cancellable status, branch, history, stash, diff, and PR refresh work. |

External Git repositories remain the source of truth for repository contents and refs. Ibudo models are parsed, cached, and derived views over that external state.

## Service Boundaries

Local Git operations run through a native Git service boundary using explicit repo roots.

Command execution rules:

| Need | Contract |
| --- | --- |
| Repo scope | Run Git commands with explicit `git -C <repoRoot>` semantics. |
| Machine output | Prefer porcelain, NUL-delimited, custom format, or otherwise stable CLI output. |
| Human output | Do not parse human-oriented output when Git offers a stable alternative. |
| Color and external tools | Disable color and external diff tools for machine-read output. |
| Cancellation | Reads and long-running operations must be cancellable where practical. |
| Errors | Convert Git failures into structured domain errors with repo and action scope. |

GitHub PR operations run through a separate GitHub service boundary using `gh`.

`gh` output must use JSON where available. Auth, network, permission, and GitHub validation failures become structured domain errors and activity records.

Views, embedded renderers, command palette rows, menus, toolbar buttons, and context menus dispatch action requests. They do not shell out directly.

## Context And Surface Ownership

The Git sidebar follows the nearest local Git repo from the last focused local terminal cwd in the active workspace tab.

If the cwd is inside a repo subdirectory, the Git sidebar resolves to the repo root and operates on the whole repo.

Changes panes capture `repoRoot` at creation. They do not retarget when focus changes, when the Git sidebar follows another repo, or when another workspace tab becomes active.

Surface ownership:

| Surface | Scope | Contract |
| --- | --- | --- |
| Git sidebar panel | Followed local terminal repo | Compact daily Git control center. Retargets from terminal-like local cwd. |
| Changes pane | Captured repo root | Spacious diff and staging surface. Keeps selected file, mode, file rail, and renderer hints. |
| Diff viewer | Explicit diff source | Reusable native host and bundled renderer for working tree, commit, stash, and future local diff surfaces. |
| Branch, stash, history, and PR flows | Current repo/action context | Picker, modal, or command flow. Not permanent panes unless a downstream task defines one. |
| Composer comment chips | Current composer draft | Ephemeral local anchors created from file or diff selections. |

SSH-focused Git panels show Git unavailable day one. Remote Git support requires a later remote capability design and must not be inferred from SSH terminal text.

## Operation Queue And Refresh Rules

Each repo has one serialized mutation queue.

Mutations in different repos may run concurrently. Read refreshes may run concurrently when they are coalesced, cancellable, and identity-checked.

Every async Git request carries enough identity to reject stale work:

```text
repoRoot
requestID
refreshGeneration
operationID when caused by a mutation
workspaceID when applicable
workspaceTabID when applicable
paneContentID or panelMode when applicable
diffSource when applicable
```

Follow-mode panels discard stale results after retargeting.

Captured Changes panes accept results only for their captured repo and current generation. App focus changes do not invalidate valid captured-pane results.

Mutation completion triggers targeted refresh for affected status, branch, history, stash, PR, and diff state. Filesystem watcher refreshes are coalesced. Network refreshes such as fetch, pull, push, publish, and PR sync are user-triggered and not automatic polling.

Mutations are not auto-retried. Git lock, auth, hook, conflict, checkout safety, and patch-apply failures surface an actionable retry path where appropriate.

## Diff Source Contract

Diff sources are typed native values.

```text
DiffSource
  workingTree(staged | unstaged | combined)
  commit(hash)
  stash(ref)
  range(baseRef, headRef)
```

Day-one diff source support:

| Source | Contract |
| --- | --- |
| Working tree combined | Supported. |
| Working tree unstaged | Supported. |
| Staged/index | Supported. |
| Commit diff | Supported. |
| File history commit diff | Supported. |
| Stash diff | Supported. |
| Branch/range diff | Deferred. |
| PR diff | Deferred. |

`DiffFile` and `DiffHunk` payloads are parsed into Ibudo-owned structs before they reach the renderer.

```text
DiffFile
  path
  oldPath
  status
  stats
  binary
  sizeClass

DiffHunk
  oldRange
  newRange
  lines[]
```

Large, binary, generated, deletion-heavy, long-line, stale, and parse-failed diffs have bounded fallback states. Exact numeric thresholds belong to implementation spikes.

## Renderer Ownership

The reusable diff renderer is a bundled WKWebView surface hosted by native panes.

The bundled renderer may use Svelte and Pierre Diffs for rich code and diff rendering. It receives typed payloads and emits typed intents.

Native owns:

- diff source selection
- repo state
- patch generation
- stale checks
- hunk stage, unstage, and discard operations
- destructive confirmations
- composer comment chip creation
- command routing
- diagnostics
- renderer lifecycle
- cache invalidation

The renderer may own:

- local render tree state
- scroll and viewport state
- visible selection state
- expanded and collapsed visual rows
- syntax highlighting workers
- renderer-side virtualization
- transient visual affordances

The renderer must not own:

- pane identity
- persisted app state
- Git mutations
- file mutations
- composer comment chips
- command dispatch authority
- destructive confirmations
- diagnostics source of truth
- cross-pane retargeting
- storage writes

Renderer intents are revalidated by native services before they mutate app state or external resources.

## Changes Pane Contract

Changes panes are captured repo panes.

Persisted restore intent includes:

| Field | Role |
| --- | --- |
| `repoRoot` | Captured local repo root. |
| `selectedFile` | Best-effort selected file restore. |
| `diffMode` | Combined, unstaged, or staged view state. |
| `displayMode` | Split or unified diff preference. |
| `fileRailState` | Collapsed state, filter text, and selected section where applicable. |
| `rendererRestoreState` | Best-effort scroll, expansion, and navigation hints. |

Restore recreates the pane from intent and refreshes Git state. It does not treat cached diff payloads as authoritative after restart.

If the captured repo is missing or no longer a Git repo, the pane remains open in an unavailable state with recovery actions and diagnostics.

Hunk staging and unstaging are supported day one when the diff is fresh and loaded. Line-level staging is deferred. Stale hunk operations are disabled until refresh.

## Git Sidebar Contract

The Git sidebar is operational and compact. Diff detail belongs in the Changes pane or reusable diff viewer.

The sidebar may expose:

- repo header and refresh/fetch controls
- branch and sync state
- staged, unstaged, untracked, and conflicted buckets
- file-level stage and unstage actions
- commit and amend actions for staged content
- branch picker flows
- recent history and stash entry points
- scoped PR list/create/open/checkout/close/merge actions through `gh`

The sidebar does not own a mini diff renderer. Opening a changed file focuses or opens a captured Changes pane for the repo and optional file target.

Commit and amend operate on exactly staged content. They do not implicitly stage files. Untracked files must be deliberately staged before they can be committed.

## PR Boundary

Ibudo supports scoped GitHub PR management through `gh`.

Allowed PR scope:

| Area | Contract |
| --- | --- |
| Current branch PR | Show lightweight metadata and actions. |
| PR list | List/filter PRs for the current repo. |
| Create PR | Create using title, body, base branch, and draft state. |
| Open PR | Open in browser pane or system browser according to app settings. |
| Checkout PR | Checkout through `gh` with dirty-worktree safety. |
| Close PR | Confirm before running. |
| Merge PR | Confirm before running and choose merge method. |

Excluded PR scope:

- PR review panes
- GitHub review comments
- persistent review threads
- review submission
- durable GitHub-style annotation workflows
- PR diff review as a dedicated product surface

Local diff comments create composer-owned ephemeral chips only.

## Destructive Safety

Destructive Git and GitHub operations require dispatcher-owned confirmation regardless of entrypoint.

Entrypoints include the Git sidebar, Changes pane, diff renderer intents, command palette, keybindings, menus, context menus, toolbar buttons, and debug actions.

Destructive operations include:

| Operation | Safety rule |
| --- | --- |
| Discard tracked file or hunk | Confirm with explicit target wording. |
| Discard all | Command palette or explicit flow only; always confirm. |
| Delete untracked file | Move to Trash by default where possible. |
| Hard delete untracked file | Explicit hard-delete action; always confirm. |
| Delete branch | Confirm and disallow deleting the current branch. |
| Drop stash | Always confirm. |
| Force push | Command palette or explicit flow only; always confirm. |
| Close PR | Always confirm. |
| Merge PR | Always confirm. |

Staging, unstaging, fetch, refresh, copy, open, preview, and non-mutating navigation actions are not destructive.

## Storage And Cache Boundaries

SQLite may store rebuildable Git/GitHub caches, recent repos, operation history, activity records, and restored Changes pane context.

SQLite does not own external repo truth. Git repos, Git config, refs, index, working tree, hooks, remotes, and GitHub state remain external.

Git and GitHub caches are derived and clearable through the cache boundary. Clearing caches must not mutate repos.

Session restore preserves pane intent and UI state, not authoritative diff content.

Keychain owns credentials only if Ibudo later stores any GitHub or Git-related secret. `gh` authentication remains external unless a later contract changes it.

## Diagnostics And Errors

Git and GitHub operations record meaningful success and failure outcomes in Activity Log.

Activity records include repo scope, action id when available, operation family, result, duration, and redacted/truncated diagnostic context.

Failure routing:

| Failure context | Primary surface | Secondary record |
| --- | --- | --- |
| Focused Git panel action | Inline Git panel error | Activity Log |
| Focused Changes pane action | Inline pane or file/hunk error | Activity Log |
| Background refresh failure | Stale state marker or compact warning | Activity Log when meaningful |
| Cross-surface operation failure | Toast when user attention is useful | Activity Log |
| Renderer failure | Pane-level degraded state | Activity Log and runtime diagnostics |

Git failures should preserve last known good state when safe. Failed read refreshes must not clear successful prior state unless the repo is confirmed unavailable.

Diagnostic exports may include recent activity, redacted Git command summaries, repo state summaries, cache state, and trace IDs. Full command output, secrets, and large patches are not stored by default.

## Downstream Surface Expectations

This contract does not enumerate every Git action. The detailed day-one action matrix belongs to downstream Git and Changes implementation specs.

Downstream work should treat these as contracted surface shapes:

| Surface | Expected shape |
| --- | --- |
| `git-changes.01` | Repo root resolution, structured parsing, repo models, operation queues, errors, and cache state. |
| `git-changes.02` | Git sidebar follow behavior, file buckets, file-level actions, commit/amend, branch/sync/stash/history/PR entry points. |
| `git-changes.03` | Changes pane capture, source modes, selected file behavior, stale handling, hunk actions, and comment-chip intents. |
| `git-changes.04` | Native-hosted bundled renderer, typed bridge, lifecycle, large-diff fallback, and renderer diagnostics. |
| `composer.05` | Composer-owned local file and diff comment chips. |

## Test Evidence

Git tests use real temporary repositories for behavior. Mocked CLI output is reserved for parser and error-boundary tests.

Required coverage:

| Layer | Evidence |
| --- | --- |
| Unit | Porcelain and NUL-delimited parsing, diff parsing, branch/upstream parsing, `gh` JSON/error classification, stale-result policy, availability rules, destructive confirmation wording. |
| Integration | Repo root resolution, status refresh, stage/unstage file, stage/unstage hunk, discard tracked file, trash untracked file, commit exactly staged content, stash flows, branch flows, patch stale rejection, watcher refresh coalescing, structured failures. |
| Runtime acceptance | Git sidebar follows focused local terminal repo, Changes pane captures repo root and does not retarget, SSH Git unavailable state appears, renderer lifecycle is native-owned, Activity Log records Git and GitHub operation results. |

## Downstream Citation Rules

`git-changes.01` should cite this contract for repo model ownership, Git CLI boundaries, operation queue rules, structured parsing, refresh identity, cache boundaries, and error shaping.

`git-changes.02` should cite this contract for Git sidebar follow behavior, repo resolution, sidebar scope, destructive confirmations, PR boundaries, and action dispatch authority.

`git-changes.03` should cite this contract for Changes pane capture, diff source ownership, stale hunk policy, hunk staging boundaries, comment-chip routing, and restore intent.

`git-changes.04` should cite this contract for native-hosted renderer ownership, typed bridge rules, renderer lifecycle, large-diff fallback, and diagnostics.

`composer.05` should cite this contract for local diff comments as composer-owned ephemeral chips and for stale-anchor behavior.

`activity-diagnostics.01` should cite this contract for Git and GitHub activity records, redaction, and failure routing.

## Exclusions

This contract excludes:

- exact Swift type names
- exact SQLite schema definitions
- exact Git parser implementation
- exact CLI command strings beyond boundary guidance
- exact day-one action inventory
- exact visual layout
- exact large-diff numeric thresholds
- line-level staging
- branch/range diff implementation
- PR diff review
- PR review panes
- GitHub review comments
- persistent review threads
- remote Git support
- libgit2
- automatic GitHub polling
- cloud sync, collaboration, hosted backend, telemetry, or account requirements

## Completion Evidence

`architecture-contracts.04` is complete when:

- Git state ownership is documented as repo-scoped native models and services, not views.
- Git sidebar follow behavior and Changes pane capture behavior are explicit.
- Operation queue, refresh, stale-result, and structured error rules are documented.
- Diff renderer ownership is reusable, bundled, native-hosted, and bridge-limited.
- PR review panes and GitHub review comments are excluded.
- Destructive Git and GitHub operations require dispatcher-owned confirmation.
- Storage, cache, diagnostics, and test evidence boundaries are explicit.
