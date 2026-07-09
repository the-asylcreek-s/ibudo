# Ibudo git-changes.02 Completion

Date: 2026-07-09

Task: `git-changes.02` Focused Repo Resolution

Design: `docs/specs/2026-07-08-ibudo-git-changes-02-design.md`

Plan: `docs/plans/2026-07-08-ibudo-git-changes-02.md`

## Scope Completed

- Added focused Git contracts for follow targets, resolved repo context,
  unavailable reasons, panel state, diagnostics payloads, and typed
  `ChangesPaneContext`.
- Added captured Changes pane creation/focus behavior to the workspace-tab store
  while keeping Changes panes non-terminal-like.
- Added a per-workspace-tab focused Git runtime that follows the selected tab's
  last terminal-like context, resolves local terminal cwd values through
  `GitRepositoryResolver`, and exposes explicit no-terminal, no-local-cwd,
  no-repo, missing-path, remote-unavailable, resolved, refresh-failed, and stale
  result states.
- Enriched `ActionContextSnapshot.repo` only for resolved local Git context,
  including canonical repo root, branch, staged flag, and unstaged flag when a
  snapshot is available.
- Added the narrow `git.open_changes` action path for opening captured Changes
  panes from resolved repo context.
- Added a narrow Git right-sidebar panel for `.02` states without rich Git
  controls.
- Added typed session persistence and restore planning for captured Changes pane
  context while preserving legacy empty-context decode safety.
- Added bounded runtime traces for focused repo resolving, resolved state,
  unavailable state, refresh failure, stale-result discard, and Changes pane
  capture paths.

## Boundary Held

- No rich Git sidebar with changed-file buckets, dirty badges, commit box,
  branch picker, sync controls, history, stash, PR entries, or mini diffs.
- No stage, unstage, discard, commit, amend, stash, branch, fetch, pull, push,
  or PR mutation handlers.
- No reusable diff renderer, hunk staging, line staging, or full Changes pane
  rendering.
- No file watching, polling, refresh coalescing, large-repo hardening, durable
  Git/GitHub cache schema, remote Git, GitHub integration, or public helper/CLI
  behavior.
- Manual UI verification remains user-owned. This document records automated
  verification, review evidence, and runtime trace inspection, but does not
  claim visual or interaction signoff.

## Evidence Map

- Core contracts: `IbudoCore/Git/GitFocusedRepoContracts.swift` and
  `IbudoCore/Git/GitContracts.swift`.
- Workspace-tab capture behavior:
  `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift` and
  `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`.
- App runtime follow mode: `Ibudo/Git/`.
- Action wiring: `IbudoCommands/Git/`, `IbudoCommands/BuiltInActions.swift`,
  and `Ibudo/RuntimeLaunchBootstrap.swift`.
- App-shell Git panel: `IbudoAppShell/Git/` plus app chrome/sidebar wiring.
- Session persistence and restore: `Ibudo/SessionPayloads.swift` and
  `Ibudo/SessionRestorePlanner.swift`.
- Automated coverage:
  `SwiftPMTests/IbudoCoreSwiftPMTests/GitFocusedRepoContractSwiftPMTests.swift`,
  `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+ChangesPane.swift`,
  `SwiftPMTests/IbudoCommandsSwiftPMTests/GitActionSwiftPMTests.swift`,
  `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift`,
  `IbudoTests/GitPanelViewTests.swift`,
  `IbudoTests/SessionSnapshotProjectionTests.swift`, and
  `IbudoTests/SessionRestorePlannerTests.swift`.

## Recorded Verification

Implementation-thread SwiftPM evidence:

```sh
swift test --filter GitFocusedRepoContractSwiftPMTests
swift test --filter GitActionSwiftPMTests
swift test --filter WorkspaceTabStoreSwiftPMTests
swift test --filter BuiltInActionCatalogSwiftPMTests
swift test --filter GitRepositoryRefreshServiceSwiftPMTests
```

Result: passed. These checks covered focused Git contracts, captured Changes pane
store behavior, Git action descriptors and availability, command catalog
behavior, and existing Git refresh service behavior used by the `.02` runtime.

Implementation-thread Xcode evidence:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
```

Result: passed 21 XCTest tests. This covered local repo resolution, no-repo and
remote-unavailable states, non-terminal focus preservation, tab isolation, stale
result handling, action-context repo enrichment, and captured Changes pane
creation.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
just focused-test IbudoComponentTests IbudoComponentTests/ActivityLaunchRecorderTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
just focused-test IbudoUnitTests IbudoUnitTests/AppShellSnippetsPanelTests
just focused-test IbudoUnitTests IbudoUnitTests/SessionSnapshotProjectionTests
just focused-test IbudoUnitTests IbudoUnitTests/SessionRestorePlannerTests
```

Result: passed. These checks covered narrow Git panel rendering, forbidden `.03`
controls staying absent, existing activity/trace behavior, sidebar regression
coverage, typed Changes pane session snapshots, and restore planning.

Debug app build:

```sh
just build-debug-app
```

Result: passed and rebuilt `IbudoDebug.app`.

Whitespace check:

```sh
git diff --check
```

Result: passed with no output.

Scoped non-goal scan:

```sh
rg -n "Stage|Unstage|Commit|Amend|Stash|Pull|Push|PR|GitHub|History|hunk|line stage|watcher|polling|coalesc" \
  Ibudo/Git IbudoAppShell/Git IbudoCommands/Git
```

Result: no matches in the new `.02` production panel/runtime/action paths.

## Review Evidence

The implementation completed a blocker-focused five-reviewer loop. The final
blind review pass returned five clean results with `ACTIONABLE_FINDINGS: NONE`.

## Runtime Trace Evidence

After user-owned app interaction, the runtime trace at
`~/Library/Logs/IbudoDebug/runtime.trace.ndjson` showed:

- `31` `git.focused_repo.resolving` spans, all succeeded.
- `22` `git.focused_repo.resolved` spans, all succeeded.
- `11` `git.focused_repo.unavailable` spans, all succeeded.
- No failed `git.*` spans.
- Resolved repo roots for `/Users/asyl/Documents/ibudo`, including terminal cwd
  values inside `/Users/asyl/Documents/ibudo/docs`.
- Expected unavailable states for `/Users/asyl/Documents` as `not_a_repository`
  and SSH/remote context as `remote_git_unavailable`.
- Final session writes succeeded with `warning_count=0`.

The same trace did not include a dedicated `git.open_changes` or Changes-pane
action event, so the post-interaction log inspection is focused-repo and panel
context evidence only. Captured Changes pane behavior is covered by automated
tests above.

## Tracker Scope

Only `git-changes.02` is complete. `git-changes.03`, `git-changes.04`,
`git-changes.05`, `git-changes.06`, `git-changes.07`, `git-changes.08`,
`git-changes.09`, `git-changes.10`, remote Git, rich Git sidebar controls,
diff rendering, Git mutations, watchers, and GitHub/PR workflows remain out of
scope.
