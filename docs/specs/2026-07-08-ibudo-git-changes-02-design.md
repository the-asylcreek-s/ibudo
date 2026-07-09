# Ibudo Git Changes 02 Design

Date: 2026-07-08
Task: `git-changes.02: Focused Repo Resolution`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The catalog, completion tracker, completed Git service foundation, terminal
context resolver, pane/context contract, right-sidebar architecture, file-tree
panel implementation, and local reference scans answer the remaining product
questions. The only ambiguity is a stale-looking mismatch in the older
Git/Changes contract table, which assigns broad sidebar and action work to
`.02`. The current catalog, completion tracker, and shipped `.01` boundary are
more specific: `.02` owns focused repo resolution and Changes pane repo capture;
`.03` owns the rich Git sidebar.

This design resolves `.02` as follows:

- Follow the selected workspace tab's last focused terminal-like context.
- Resolve only local terminal `localCWD` values through `GitRepositoryResolver`.
- Represent repo, no-repo, remote-unavailable, and no-terminal states
  explicitly.
- Populate lightweight repo context for command/action consumers from the
  resolved repo and existing Git snapshot service.
- Add typed Changes pane context so creation captures `repoRoot`.
- Keep Git sidebar controls, changed-file buckets, mutations, diff rendering,
  GitHub, watchers, and remote Git out of scope.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `git-changes.02`,
  dependencies, exit criteria, and downstream Git tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed
  `git-changes.01`, `terminal.05`, `terminal-context.02`, pane/runtime,
  file-tree, diagnostics, and app-shell work.
- `docs/specs/2026-06-02-ibudo-git-and-changes-contract-design.md`.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md`.
- `docs/architecture-decisions/08-git-and-changes-architecture.md`.
- `docs/architecture-decisions/16-right-sidebar-panel-architecture.md`.
- `docs/architecture-decisions/27-terminal-tool-context-and-capabilities.md`.
- `docs/specs/2026-07-06-ibudo-git-changes-01-design.md` and completion.
- `docs/specs/2026-07-03-ibudo-terminal-context-02-design.md` and completion.
- `docs/specs/2026-07-08-ibudo-file-preview-03-design.md` and completion.
- Current source around `ActionContextSnapshot`, `RepoActionContext`,
  `ResolvedTerminalContextSnapshot`, `TerminalContextResolver`,
  `WorkspaceTabActionContextProjection`, `FileTreeRuntimeStore`,
  `GitRepositoryResolver`, `GitRepositoryStore`,
  `GitRepositoryRefreshService`, `PanelModeID.git`, and the current empty
  Changes pane session payload.
- Local references under
  `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}` for active repo
  state, local-vs-remote context, terminal cwd provenance, and captured diff
  surfaces.

## Decision

Implement `.02` as the Git follow-context runtime:

```text
selected workspace tab
  -> last focused terminal-like pane
  -> ResolvedTerminalContextSnapshot
  -> local terminal localCWD
  -> GitRepositoryResolver
  -> Git panel context state
  -> optional GitRepositoryRefreshService snapshot
  -> ActionContextSnapshot.repo when available
  -> ChangesPaneContext when opened
```

The Git right-sidebar mode follows `lastTerminalLikePane`, not whichever pane
currently owns keyboard focus. Focusing browser, file preview, Changes, snippets,
the composer, or the sidebar itself must not retarget Git context.

SSH terminal context is terminal-like, but it is remote. In `.02`, SSH-focused
Git resolves to a remote-unavailable state and must not call local Git with a
remote path or parse terminal text as a repo path.

Changes panes are captured repo panes. Creating one from the Git context stores
the resolved `repoRoot` on the pane context. The pane may render a minimal
captured-state view until `.05`, but its identity and session payload must
already prove that later focus changes do not retarget it.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Runtime follow-context plus typed unavailable states | Selected | Satisfies `.02`, reuses `.01` and terminal-context work, and gives `.03` a clean panel model without implementing `.03` UI now. |
| Build the rich Git sidebar now | Rejected | Crosses into `.03`: buckets, commit controls, file actions, branch/history/stash/PR entry points, and action feedback. |
| Only add `ActionContextSnapshot.repo` root without a panel runtime | Rejected | Cannot distinguish no terminal, no repo, remote unavailable, stale result, and refresh failure for the Git mode or tests. |
| Treat SSH remote cwd as a path-like Git input | Rejected | Contradicts the SSH and terminal-context contracts; remote Git needs a later remote capability contract. |
| Add manual repo selector in `.02` | Rejected | References show selectors are useful later, but catalog `.02` is follow-mode resolution from focused terminal context. |

## Scope

Included:

- Add focused Git context contracts for follow target, resolution state,
  request identity, explicit unavailable reasons, and optional snapshot detail.
- Add an app runtime store/model that is scoped by workspace tab and follows
  the tab's last terminal-like resolved context.
- Resolve available local terminal contexts through `GitRepositoryResolver`.
- Represent no-terminal, no-local-cwd, no-repo, missing path, Git unavailable,
  remote-unavailable, resolving, resolved, refresh-failed, and stale-result
  states explicitly.
- On resolved repos, route through `GitRepositoryStore` and
  `GitRepositoryRefreshService` for lightweight snapshot readiness and
  last-known-good preservation.
- Populate `ActionContextSnapshot.repo` only when a repo is resolved.
- Add typed `ChangesPaneContext` or equivalent durable context replacing the
  current empty Changes pane payload.
- Add an action-backed creation path for a Changes pane that captures the
  current resolved repo root.
- Render at most a narrow Git context surface for `.git` mode: resolved repo,
  no-repo, remote-unavailable, loading, and refresh-failed states.
- Add bounded diagnostics/traces for retargeting, resolution success,
  unavailable state, refresh failure, and stale-result discard.
- Prove behavior with focused SwiftPM/component tests using real temporary Git
  repositories where Git behavior matters.

Excluded:

- Rich Git sidebar layout, changed-file buckets, counts, staging controls,
  commit box, history preview, stashes, branch picker, sync controls, and PR
  entry points. Those are `git-changes.03`.
- Stage, unstage, discard, commit, amend, stash, branch, fetch, pull, push, or
  PR action handlers.
- GitHub/`gh` integration.
- Diff parser payloads, reusable diff renderer, hunk staging, line staging, and
  full Changes pane rendering.
- File watching, automatic coalesced Git refresh, dirty badges, and large-repo
  hardening.
- Remote Git over SSH or helper-based remote repo discovery.
- Durable Git/GitHub cache schema.
- Manual repo selector or pin/follow toggle for the Git sidebar.
- Public CLI behavior or helper integration changes.

## Route Through Completed Work

Use completed foundations directly:

- Read terminal context from `ActionContextSnapshot.lastTerminalLikePane` and
  `ResolvedTerminalContextSnapshot`; do not inspect raw shell, tmux, nvim, or
  SSH provider state.
- Preserve pane focus semantics from `PaneFocusReducer`: only terminal and SSH
  terminal panes update last terminal-like context.
- Mirror the file-tree follow-mode shape from `FileTreeRuntimeStore`: per-tab
  runtime model, retarget identity, explicit remote-unavailable state, stale
  result rejection, and action-context validation.
- Use `GitRepositoryResolver.resolve(path:requestID:)` for repo root discovery.
- Use `GitRepositoryRefreshService.refresh(...)` for available repo snapshots,
  passing `workspaceID`, `workspaceTabID`, `paneContentID`, and
  `panelMode = PanelModeID.git.rawValue`.
- Use existing `GitRepositorySnapshot`, `GitRepositoryAvailability`,
  `GitContractError`, and store freshness behavior instead of new Git models for
  status truth.
- Keep `RightSidebarTabState` and `PanelModeID.git` as the sidebar identity.
- Keep `PaneKind.changes` as the pane kind, but replace the empty durable
  context with a typed repo-capturing context.

## Focused Git Context Model

Preferred contract shape; adapt names to local conventions:

```text
GitFocusedRepoTarget
  workspaceID
  workspaceTabID
  sourcePaneContentID
  sourcePaneTitle
  sourcePaneIndex
  localCWD
  cwdSource
  terminalProviderGeneration

GitFocusedRepoState
  unavailable(reason)
  resolving(target, requestID)
  resolved(context)
  refreshFailed(context, error)

GitFocusedRepoContext
  workspaceID
  workspaceTabID
  sourcePaneContentID
  sourcePaneTitle
  sourcePaneIndex
  localCWD
  cwdSource
  terminalProviderGeneration
  repositoryID
  repoRoot
  pathKind
  snapshot
  resolvedAt
  requestID
  contextGeneration
```

Unavailable reasons should be stable:

```text
no_terminal_context
no_local_cwd
remote_git_unavailable
path_missing
path_not_absolute
not_a_repository
git_unavailable
repo_unavailable
refresh_failed
stale_result
```

The runtime state owns unavailable distinctions. `ActionContextSnapshot.repo`
stays source-compatible and should be non-nil only for a currently resolved
repo:

```text
RepoActionContext
  root = repoRoot
  branch = snapshot.branch.currentName when available
  hasStagedChanges = snapshot.workingTree.hasStagedChanges
  hasUnstagedChanges = snapshot.workingTree.hasUnstagedChanges
  selectedTarget = nil in .02
```

If resolution is unavailable, `ActionContextSnapshot.repo` remains nil. Consumers
that need the reason must read the Git panel runtime state, not infer it from
nil.

## Resolution Rules

Target selection:

- Use the selected workspace tab.
- Use that tab's `lastTerminalLikePane`, not arbitrary focus.
- If the last terminal-like pane has `paneKind == .terminal` and a valid
  `resolvedTerminalContext.localCWD`, resolve that path.
- If the pane has `paneKind == .sshTerminal`, `remoteCWD`, or no local cwd,
  show remote or no-context unavailable state and do not invoke local Git.
- If no last terminal-like pane exists, show no-terminal state.

Retarget identity:

```text
workspaceID
workspaceTabID
sourcePaneContentID
localCWD
cwdSource
terminalProviderGeneration
```

Retargeting behavior:

- Same identity should preserve the current state and avoid duplicate
  resolution.
- Changed identity increments the Git context generation, clears stale pending
  requests for the previous target, and resolves the new target.
- Switching workspace tabs shows each tab's own Git context state.
- Non-terminal pane focus does not retarget Git.
- Closing or removing the source terminal-like pane falls back through existing
  last-terminal-like focus history; if none remains, Git becomes unavailable.

Resolution behavior:

- Non-repo cwd returns no-repo state, not a thrown programming error.
- Missing or inaccessible local cwd returns a structured unavailable state.
- Resolved subdirectories and files canonicalize to repo root.
- Resolution and refresh results carry request identity and context generation.
- Stale results are discarded and traced.
- Failed refresh preserves the resolved repo context when safe, using the last
  known good snapshot if present.

Refresh behavior:

- `.02` may refresh when a new repo root resolves or when a manual refresh
  action is invoked from the narrow context surface.
- `.02` must not add file watchers, automatic polling, GitHub polling, or broad
  coalescing. That is `git-changes.06`.

## Git Panel Surface

The `.git` sidebar mode should become truthful before it becomes rich.

Allowed `.02` panel states:

- Loading or resolving current terminal repo.
- Resolved repo root, display name, current branch when snapshot exists, and a
  way to open a captured Changes pane.
- No repo for the current local cwd.
- Remote Git unavailable for SSH terminal context.
- No terminal context.
- Refresh failed with last known repo still visible when safe.

The `.02` panel must not show changed-file buckets, stage/unstage buttons,
commit controls, branch/history/stash/PR sections, dirty badges, mini diffs, or
GitHub actions.

## Changes Pane Capture

Add a durable Changes pane context with repo identity:

```text
ChangesPaneContext
  repoRoot
  repositoryID
  sourceWorkspaceID
  sourceWorkspaceTabID
  sourcePaneContentID
  openedFromPanelMode
  selectedFile
  diffMode
  displayMode
  rendererRestoreState
```

For `.02`, `selectedFile` is nil unless a caller explicitly passes a file target,
`diffMode` defaults to combined working-tree intent, `displayMode` defaults to
the agreed diff display default, and renderer restore state is empty.

Creation rules:

- Creating a Changes pane requires an available resolved repo context.
- The created pane stores `repoRoot` and does not follow future Git sidebar
  retargeting.
- If an existing Changes pane for the same repo can be focused without changing
  its selected mode, that is allowed; otherwise create a new captured pane.
- Opening from no-repo, remote-unavailable, or no-terminal state is unavailable
  with a stable diagnostic reason.
- Session persistence stores the typed Changes pane context and restores the
  pane as captured intent. `.02` does not need to render diffs after restore.

## Observability

Record bounded runtime traces for:

- Git context target resolved from terminal context.
- Git context unavailable state.
- Repo resolution start/success/failure.
- Git snapshot refresh start/success/failure when used.
- Stale resolution or refresh result discard.
- Changes pane capture success/unavailable.

Trace attributes should include workspace id, tab id, source pane id, panel mode,
cwd source, provider generation, repo root when available, request id, and
diagnostic code. Do not record raw Git output, patches, secrets, or unbounded
paths.

Activity Log entries are only required for user-visible failures in `.02`, such
as manual refresh failure or failed Changes pane creation. Background no-repo and
remote-unavailable states can remain runtime traces unless they block a user
action.

## Testing

Required automated coverage:

- Pure contract tests for Git focused context state, unavailable reasons,
  identity, and Codable behavior where persistence is involved.
- Resolver/runtime tests with real temporary Git repositories:
  - local terminal cwd inside repo resolves canonical repo root;
  - local terminal cwd outside repo produces no-repo state;
  - missing cwd produces structured unavailable state;
  - SSH terminal context produces remote-unavailable without calling local Git;
  - non-terminal focus does not retarget from the last terminal-like repo;
  - workspace-tab switching preserves separate Git context state;
  - stale resolution or refresh results are discarded.
- Projection tests proving `ActionContextSnapshot.repo` is populated only for a
  resolved repo and uses snapshot branch/staged/unstaged fields when available.
- Component tests proving `.git` sidebar state renders only the narrow `.02`
  states and does not expose `.03` controls.
- Pane/session tests proving Changes pane creation captures `repoRoot`, persists
  typed context, and does not retarget after terminal focus changes.
- Existing Git service SwiftPM tests continue to pass.

Verification commands should follow repo policy:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
just focused-test IbudoUnitTests IbudoUnitTests/SessionRestorePlannerTests
just build-debug-app
git diff --check
git diff --no-index --check /dev/null docs/specs/2026-07-08-ibudo-git-changes-02-design.md
```

Exact test selectors may be adjusted in the implementation plan after repo
reconciliation. Xcode commands must use existing `just` recipes, shared
DerivedData, serial test flags, and code coverage disabled.

## Reference Lessons Applied

- Zed separates active repository state from diff views; Ibudo should let the
  sidebar follow context while Changes panes capture repo identity.
- Warp and Ghostty both distinguish local cwd from remote context; Ibudo should
  refuse remote Git locally instead of coercing remote strings into paths.
- Muxy and T3 Code key VCS work by concrete project/worktree or environment/cwd
  context; Ibudo should key by canonical repo root and source pane identity, not
  display labels.
- cmux demonstrates that Git metadata can be optional in live sidebar state;
  leaving a repo should produce a clean absent/no-repo state rather than stale
  branch metadata.
- MacTerm reinforces local/remote path separation and conservative persistence
  of structural context instead of live runtime objects.

## Completion Boundary

`git-changes.02` is complete when:

- The Git sidebar mode follows the selected tab's last focused local terminal
  cwd to a resolved canonical repo root.
- Non-repo local cwd shows no-repo state.
- SSH-focused terminal context shows remote Git unavailable and performs no
  local Git lookup.
- Creating a Changes pane captures the resolved repo root in typed pane context.
- `ActionContextSnapshot.repo` is available only for resolved local repos.
- Stale async resolution and refresh results are discarded.
- The debug app builds and focused tests prove the above.

Completing `.02` must not claim `git-changes.03`, `.04`, `.05`, `.06`, `.07`,
`.08`, `.09`, or `hardening.02`.
