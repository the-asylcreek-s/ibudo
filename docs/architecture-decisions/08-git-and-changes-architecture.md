# Git And Changes Architecture

Status: agreed.

- Git and diff state are owned by repo-scoped native models/services, not by views.
- Use the Git CLI for local Git operations.
- Use the GitHub CLI (`gh`) for GitHub PR operations.
- Do not use libgit2 initially.
- Git sidebar follows the nearest Git repo from the focused local or managed SSH terminal cwd.
- When the focused local terminal cwd is inside a repo subdirectory, the Git panel resolves to the repo root and operates on the whole repository.
- Changes panes capture the repo root they were created for and do not retarget when focus changes.
- Changes panes, including captured commit and stash diffs, use native AppKit text and SwiftUI controls through `DiffRendererRuntimeSession`.
- The pane shares the Git sidebar Changes view's toolbars, file headers, tree, context expansion, hunk actions and comment popover. History, branch/network controls and the commit box stay outside the pane.
- Pane actions bind to the captured repository and managed execution target, not the sidebar's currently focused terminal. Captured comparisons are read-only; Finder and external application actions require a local repository.
- PR review panes are not part of the agreed Ibudo shape.
- GitHub PR list/create/open actions belong in the Git sidebar/panel model, not a PR review pane.
- Remote Git uses the captured managed SSH execution target and fails closed when that target is unavailable.

Core model:

```text
GitRepositoryModel(repoRoot)
  repositoryMetadata
  branchState
  workingTreeState
  stashState
  commitHistoryState
  pullRequestState
  operationQueue
  diffCache
  refreshCoordinator
```

Surface ownership:

| Surface | Scope | Behavior |
| --- | --- | --- |
| Git sidebar panel | Focused local terminal repo | Compact daily Git control center |
| Changes pane | Captured repo root | Spacious diff/staging surface with its own selected file/diff mode |
| Diff viewer | Given repo/source/file | Native pane host and text views with lazy loading and comments |
| Branch picker | Current Git panel repo | Fast switch/create branch flow |
| Commit/history/stash pickers | Current Git panel repo | Modal/picker flows, not permanent panes |
| PR list/detail | Current Git panel repo, GitHub via `gh` | Lightweight PR management, not PR review |
| Composer comment chips | Current composer draft | Ephemeral local anchors cleared on send/discard/app quit |

Git sidebar panel structure:

| Section | Contents |
| --- | --- |
| Header | repo name/root, current branch, refresh/fetch, overflow menu |
| Sync | ahead/behind, fetch, pull, push, publish branch |
| Changes | staged, unstaged, untracked, counts, stage all/unstage all, open Changes pane |
| Commit | message box, commit staged, commit all tracked |
| History | recent commits preview, open commit diff |
| Stashes | stash count, view/apply/pop/drop |
| Pull Requests | current branch PR, list PRs, create/open/checkout via `gh` |

Git operation model:

| Operation family | Owner | Notes |
| --- | --- | --- |
| Status/changed files | `GitRepositoryModel` | Parse structured CLI output, prefer porcelain/null-delimited formats |
| Stage/unstage file | `GitOperationQueue` | Refresh affected status and diff state after completion |
| Stage/unstage hunk | `GitOperationQueue` | Day one in the Changes pane with stale-state checks |
| Stage/unstage line/range | `GitOperationQueue` | Deferred |
| Discard/restore | `GitOperationQueue` | Require destructive confirmation in UI/action layer |
| Commit/amend | `GitOperationQueue` | Commit exactly what is staged; run through Git CLI so hooks/config/user identity apply |
| Stash/list/apply/pop/drop | `GitOperationQueue` | State refresh after mutation |
| Branch checkout/create/delete | `GitOperationQueue` | Refresh branch, status, and history state |
| Fetch/pull/push | `GitOperationQueue` | Surface auth/errors through native UI and activity log |
| PR list/create/open | `GitHubService` via `gh` | GitHub-only for now |

Day-one Git actions:

| Area | Actions |
| --- | --- |
| Status | refresh, fetch |
| Sync | pull, push, publish branch |
| Changes | stage/unstage file, stage all, unstage all, discard tracked file, trash untracked file |
| Commit | commit, amend, amend no-edit |
| Branch | switch branch, create branch, delete branch, rename current branch |
| History | view recent commits, open commit diff |
| Stash | stash all, list, apply, pop, drop |
| Pull Requests | current branch PR, list PRs, create PR, open PR in browser, checkout PR, close PR, merge PR |

Changes buckets:

| Bucket | Actions |
| --- | --- |
| Staged | unstage file, unstage all, open diff |
| Unstaged | stage file, stage all, discard file, open diff |
| Untracked | stage file, stage all, trash/delete file, open diff/preview when possible |

- Untracked files are not mixed into `Unstaged`.
- Untracked destructive actions use trash/delete semantics, not restore semantics.
- Sidebar supports file-level staging.
- Changes pane supports file-level and hunk-level staging.
- Line-level staging is deferred.
- File checkboxes can be tri-state: checked is staged, unchecked is unstaged, mixed is partially staged or both staged and unstaged.

Commit behavior:

| Action | Availability | Behavior |
| --- | --- | --- |
| Commit | Enabled only when at least one file/hunk is staged | Commits exactly what is staged |
| Amend | Enabled only when at least one file/hunk is staged | Amends exactly what is staged |
| Amend no-edit | Enabled only when at least one file/hunk is staged | Amends with `--no-edit` from overflow/command palette |
| Uncommit | Command palette only | No visible undo bar |

- There is no `Commit All`.
- Commit and amend actions never implicitly stage files.
- Untracked files must be staged deliberately before they can be committed.
- Commit message is required for normal commit.
- Amend may prefill the previous commit message.
- Commit and amend share the same commit box using a mode toggle or split action.

Branch behavior:

| Action | Day one | Behavior |
| --- | --- | --- |
| Switch branch | yes | Use branch picker |
| Create branch | yes | Explicit name required |
| Delete branch | yes | Confirm; disallow deleting current branch |
| Rename current branch | yes | Explicit new name required |
| Fetch before branch picker | no | User-triggered only |
| Remote branches | yes | Checkout creates local tracking branch |
| Worktrees | no | Owned by workspace/worktree flows, not Git panel |

Sync behavior:

| Action | Behavior |
| --- | --- |
| Fetch | Manual only; refreshes branch, ahead/behind, and PR metadata |
| Pull | Normal `git pull`; no auto-rebase unless user Git config says so |
| Push | Push current branch to its upstream |
| Publish | Shown when branch has no upstream; pushes with upstream |
| Force push | Command palette only and always confirmed |
| Pull with rebase | Command palette only day one |

- No automatic fetch when opening the Git panel.
- Git network actions are explicit user actions.

Stash creation behavior:

| Target | Git shape |
| --- | --- |
| Stash all changes | `git stash push` |
| Stash all changes and keep index | `git stash push --keep-index` |
| Stash all changes including untracked files | `git stash push --include-untracked` |
| Stash staged changes | `git stash push --staged` |
| Stash unstaged changes | `git stash push --keep-index` after validating staged/index state |

- Stash creation opens a target picker, not multiple permanent sidebar buttons.
- Stash creation supports an optional custom message.
- Cancel is a no-op.
- After stash creation, refresh status and stash list.

Stash list behavior:

| Action | Day one | Behavior |
| --- | --- | --- |
| View stash list | yes | Newest first |
| Open stash diff | yes | Opens captured diff viewer |
| Apply stash | yes | Confirm if working tree is dirty |
| Pop stash | yes | Confirm if working tree is dirty |
| Drop stash | yes | Always confirm |
| Copy stash ref | yes | Copies `stash@{n}` |
| Create branch from stash | yes | Uses Git-native stash branch flow |
| Search/filter stashes | no | Deferred |

Pull request behavior:

| Area | Day one behavior |
| --- | --- |
| Current branch PR | Show number, title, state, draft, base, mergeability, and checks |
| PR list | Open by default; filter open/closed/merged/all |
| Create PR | Title, body, base branch, draft; push/publish as needed |
| Open PR | Browser pane or system browser depending app setting |
| Checkout PR | Confirm if working tree is dirty |
| Close PR | Confirm before running |
| Merge PR | Confirm; choose merge method |
| Checks | Show success/failure/pending counts and overall status |

PR merge behavior:

| Option | Behavior |
| --- | --- |
| Merge method | Supports merge commit, squash, and rebase |
| Delete remote branch | Optional checkbox, default off |
| Delete local branch | Optional checkbox, default off |
| Switch after merge | Optional checkbox, default off |
| Switch target | Defaults to PR base branch |

- PR operations use GitHub CLI (`gh`) day one.
- PR review comments are not part of the Git panel.
- PR merge and close are high-consequence actions and always require confirmation.

Discard and restore behavior:

| Target | Behavior |
| --- | --- |
| Tracked unstaged file | Discard with confirmation |
| Tracked staged file | Unstage first or discard staged version with explicit wording |
| Hunk | Discard hunk with confirmation |
| Untracked file | Move to Trash by default |
| Untracked hard delete | Context menu/command palette, always confirmed |
| Discard all | Command palette only, always confirmed |

- Destructive bulk actions are available but not primary sidebar buttons.
- Staging actions remain visually separate from destructive actions.

Refresh and live-update behavior:

| Trigger | Behavior |
| --- | --- |
| File watcher change | Coalesced status refresh |
| `.git/HEAD` change | Branch, status, and history refresh |
| Index change | Status and diff refresh |
| Ibudo Git operation completes | Immediate targeted refresh |
| Manual Refresh | Full repo refresh |
| Fetch completes | Refresh refs, ahead/behind, and PR metadata |
| PR manual sync | Refresh PR list only |

- There is no idle GitHub polling.
- PR metadata refreshes manually, after GitHub operations, and after relevant fetches.
- Optional PR auto-sync interval can be added later.

Git command execution and errors:

| Area | Decision |
| --- | --- |
| Mutation queue | Serialized per repo |
| Concurrent read refreshes | Allowed, coalesced, cancellable |
| Concurrent mutations in different repos | Allowed |
| Git lock errors | Show actionable inline error and allow retry |
| Hooks | Respect hooks; show hook output on failure |
| Auth prompts | Let Git/SSH/credential helpers work; capture stderr on failure |
| Long operations | Show operation progress in Git panel and activity log |
| Conflicts | Surface conflict state in Changes bucket and diff viewer |
| Activity log | Record every Git and `gh` operation success/failure |

Conflict behavior:

| Feature | Day one |
| --- | --- |
| Detect conflicted files | yes |
| Show conflict bucket/status | yes |
| Open conflicted file preview/diff | yes |
| Accept ours/theirs/both buttons | no |
| Mark resolved/stage file | yes |
| Conflict editor | no |

- Ibudo is not an editor.
- Conflict editing happens in the terminal or an external editor.
- Ibudo helps users see conflicted files and stage resolved files.

History behavior:

| Feature | Day one |
| --- | --- |
| Recent commits list | yes |
| Pagination/load more | yes |
| Open commit diff | yes |
| Copy SHA | yes |
| Open commit on GitHub | yes, if remote resolves |
| File history | yes |
| Open file-at-commit diff | yes |
| Checkout commit | no |
| Reset/revert/cherry-pick | no, command palette later |
| Git graph | no, deferred |

- File history is reachable from file tree, Git panel rows, Changes pane rows, and command palette.

Git panel layout behavior:

| Layout piece | Behavior |
| --- | --- |
| Sections | Collapsible |
| Changes buckets | Independently collapsible |
| Header | Always visible |
| Commit box | Sticky near bottom of panel |
| PR/stash/history | Compact rows, expandable into pickers |
| Empty states | Concise and contextual |
| Dirty repo badge | Shown in sidebar toggle/status bar |
| Mini diff preview | Not shown in Git sidebar |

- Git sidebar stays operational.
- Diff detail belongs in the Changes pane.

Selection and cross-surface behavior:

| Action | Behavior |
| --- | --- |
| Click changed file row | Select row |
| Enter/double click changed file row | Open/focus Changes pane at file |
| Stage checkbox | Stage/unstage without opening diff |
| Open Changes Pane button | Opens captured repo Changes pane |
| Existing Changes pane for repo | Focus it and preserve current mode unless action targets a file |
| Git panel retargets repo | Existing Changes panes do not retarget |
| Comment chip from diff | Composer-owned and cleared on send |

Diff model:

```text
DiffSource
  workingTree(staged | unstaged | combined)
  commit(hash)
  stash(ref)
  range(baseRef, headRef)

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

Changes pane diff modes:

| Mode | Purpose |
| --- | --- |
| Combined | Default; staged and unstaged grouped by file |
| Working Tree | Unstaged changes |
| Staged | Index changes |

Diff display style:

- The current Changes pane contract is unified diff display.

Changes pane source model:

| Diff source | Day one |
| --- | --- |
| Working tree combined | yes |
| Working tree unstaged | yes |
| Staged/index | yes |
| Commit diff | yes |
| File history commit diff | yes |
| Stash diff | yes |
| Branch/range diff | no |
| PR diff | no |

Changes pane structure:

| Region | Purpose |
| --- | --- |
| Left file rail | Navigation/filter list, collapsible |
| Top toolbar | Source, mode, split/unified, whitespace, refresh, collapse |
| Main diff area | Accordion-style file diff list |
| Comment affordance | Create composer comment chips |
| Status strip | File count, additions/deletions, large-diff state |

- The left file rail is visible by default on wide panes and collapsed on narrow panes.
- The main diff area uses an accordion-style file list similar to GitHub/Thelm.
- Expanded files load and render their diffs lazily.
- Collapsed files show path, status, additions/deletions, and stage state.
- Default expansion opens the selected file only.
- Expand all is allowed but respects large-diff limits.
- Hunk staging controls are only visible in expanded files.

Hunk controls:

| Control | Where | Behavior |
| --- | --- | --- |
| Stage hunk | Hunk header | Stage patch for that hunk |
| Unstage hunk | Hunk header | Unstage patch for that hunk |
| Discard hunk | Hunk header overflow | Confirm first |
| Copy hunk | Hunk header overflow | Copy patch text |
| Comment hunk/line | Line gutter/selection | Create composer comment chip |
| Next/previous hunk | Toolbar, keyboard, command palette | Navigate expanded diffs |

- Line-level staging is deferred.
- Line/range comments are day one because composer chips depend on them.

Stale diff and patch safety:

| Case | Behavior |
| --- | --- |
| File changed since diff loaded | Mark file stale |
| Stale hunk stage/unstage | Disabled until refresh |
| Stale comment anchor | Marked stale but editable/deletable |
| Refresh | Preserve expanded files and scroll where possible |
| Patch fails | Show inline error, refresh file status/diff |
| Conflicting operation in progress | Disable controls for affected file |

- Hunk operations apply patches and must not run against stale diff state.

Changes pane actions:

| Action | Binding shape |
| --- | --- |
| Next/previous file | Command palette plus configurable keymap |
| Next/previous hunk | Command palette plus configurable keymap |
| Stage/unstage focused hunk | Command palette plus configurable keymap |
| Discard focused hunk | Command palette only unless user binds it |
| Toggle split/unified | Command palette plus toolbar |
| Toggle file rail | Command palette plus toolbar |
| Expand/collapse file | Enter/Space when row focused |
| Comment selection | Command palette plus inline affordance |

- No fixed Vim-like keys by default.
- Stable action IDs are exposed through the command/action registry.

Diff rendering implementation:

| Layer | Approach |
| --- | --- |
| Diff parser | Parse Git unified patch into Ibudo structs |
| Diff renderer | Native session in AppShell, sharing the sidebar Changes presentation components |
| Syntax highlighting | Shared native syntax state with complete source context when available |
| Word diff | Native changed-word backgrounds |
| Whitespace toggle | Day one if cheap; otherwise command exists disabled |
| Large diff fallback | Metadata plus `Load full diff` when renderable; raw patch fallback if parse fails |
| Patch application | Use `git apply --cached` and reverse patches for hunk stage/unstage/discard |

- Production Changes panes use `NativeChangesPaneSessionFactory`. WebKit remains available for explicit legacy renderer tests.
- The renderer receives typed payloads from native services and emits selection/action intents back to native.
- Native services remain authoritative for Git state, patch freshness, staging, unstaging, discard, comment chip ownership, command routing, and pane lifecycle.
- The renderer supports incremental file replacement, stable file identity, native selection restoration and lifecycle cleanup.

Large diff policy:

- Classify diffs before rendering.
- Supported size classes are `normal`, `large`, and `unrenderable`.
- Large diffs are collapsed by default.
- Renderable large diffs can be loaded explicitly.
- Unrenderable diffs show metadata and an explanation instead of attempting to render.
- Long-line, binary, generated-file, deletion-heavy, and total-size heuristics should all feed size classification.
- Binary files show metadata only.
- Generated/vendor files are collapsed by default.
- Parse failures show raw patch fallback.
- Expand all skips unrenderable files and keeps large files collapsed.
- Hunk staging is disabled on stale or unloaded large diffs.
- Exact numeric thresholds will be chosen during implementation spikes.

Comment model:

```text
ComposerCommentChip
  repoRoot
  sourceKey
  filePath
  side
  startLine
  endLine
  selectedText
  comment
```

Comment rules:

- Local change comments are not PR review comments.
- Comments are composer-owned, ephemeral, and local only.
- Comments can target a file line/range or file-level selection.
- Comments can be edited or deleted before the composer message is sent.
- Comments should carry enough source context to produce a useful structured composer message.
- Comments are cleared when the composer message is sent, discarded, or the app quits.
- If the underlying diff changes before send, mark the comment anchor as stale rather than guessing a new location.

Comment chip behavior in diffs:

| Action | Behavior |
| --- | --- |
| Select line/range in diff | Show comment action |
| Create comment | Add composer-owned comment chip |
| Edit comment | Update chip body and preview text |
| Delete comment | Remove chip |
| Stale anchor | Keep comment editable/deletable and mark stale |
| Send composer | Serialize comments section and clear chips |
| Discard composer | Clear chips |
| Close Changes pane | Preserve chips because composer owns them |

CLI behavior:

- Run Git commands with an explicit repo root, equivalent to `git -C <repoRoot>`.
- Prefer structured or stable formats: `status --porcelain -z`, `diff --numstat`, `diff --name-status -z`, `log --format`, and `gh --json`.
- Disable color and external diff tools for machine-read output.
- Keep command execution cancellable.
- Coalesce filesystem-triggered refreshes.
- Record Git and GitHub operation success/failure in the activity log.

Command formats:

| Need | Approach |
| --- | --- |
| Status | `git status --porcelain=v2 -z --branch` |
| File stats | `git diff --numstat` and `git diff --cached --numstat` |
| Diffs | `git diff --no-ext-diff --no-color`, separate staged/unstaged |
| Branches | `git branch --format` plus remote refs |
| Ahead/behind | Porcelain branch `# branch.ab` where possible |
| History | `git log --format` with delimiter-safe output |
| Stashes | `git stash list --format`, stash diff on demand |
| PRs | `gh pr list/view --json` |
| GitHub checks | `gh pr checks --json` or PR status rollup from `gh pr view --json` |

- Do not parse human-oriented output where Git or `gh` has a structured or delimiter-safe format.

Reference lessons:

- Warp's code review diff state separates local and remote models behind the same event shape.
- Warp uses snapshots, metadata updates, and file deltas for remote diff state.
- Warp classifies large and unrenderable diffs before rendering.
- Warp's comments carry target, line content, base/head, origin, and outdated state.
- Zed centralizes Git state and operations in `GitStore`, with UI surfaces dispatching actions into it.
- Zed tracks pending Git operations and hunk staging state so diff bases do not go stale silently.
- Zed exposes Git panel actions through stable action IDs.
- muxy proves a Swift Git surface can start with Git CLI and `gh`, porcelain parsing, diff caching, file watching, and refresh coalescing.
- muxy's diff viewer separation, cache keys, preview line limit, and session comment anchors are a useful baseline for Ibudo.
