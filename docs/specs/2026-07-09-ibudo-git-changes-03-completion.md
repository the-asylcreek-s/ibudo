# Ibudo git-changes.03 Completion

Date: 2026-07-09

Task: `git-changes.03` Git Sidebar Panel

Design: `docs/specs/2026-07-09-ibudo-git-changes-03-design.md`

Plan: `docs/plans/2026-07-09-ibudo-git-changes-03.md`

## Scope Completed

- Added the first operational compact Git sidebar for the selected tab's
  focused local terminal repository.
- Added snapshot-backed panel state for repo header, trust/root signal, branch
  and upstream summary, ahead/behind state, manual refresh state, changed-file
  buckets, recent history preview, stash preview, clean state, unavailable
  states, pending row operations, commit draft, and inline Git failures.
- Added file-level `git.stage_file` and `git.unstage_file` actions routed
  through `IbudoCommands`, the app Git runtime, `IbudoServices`, and the
  per-repo `GitOperationQueue`.
- Added normal `git.commit` behavior for exactly staged content with a required
  non-empty message. Commit is blocked while row mutations are pending so queued
  stage/unstage work cannot change the committed index underneath the user.
- Added manual `git.refresh` routing and targeted refresh-domain handling after
  stage, unstage, and commit mutations.
- Added file-row and primary-panel `git.open_changes` routing so captured
  Changes panes can open with the selected file context when available.
- Added command-failure feedback through inline Git panel state and durable
  Git-scoped activity events.
- Preserved `.02` focused-repo authority for selected-tab local repo identity,
  remote-unavailable states, stale context rejection, source pane provenance,
  and `ActionContextSnapshot.repo` enrichment.

## Boundary Held

- No full Changes pane rendering or reusable diff renderer host.
- No hunk-level or line-level stage/unstage.
- No diff parsing payloads, binary diff rendering, patch safety, or mini diff
  renderer in the sidebar.
- No file watching, `.git` watching, automatic polling, coalesced background
  refresh, or large-repo hardening.
- No fetch, pull, push, publish, force push, branch mutation, remote branch,
  stash mutation, amend, discard, restore, clean, checkout-file, reset-worktree,
  GitHub, PR, `gh`, durable Git/GitHub cache, remote Git over SSH, or public
  CLI/helper behavior.
- Manual UI verification remains user-owned. This document records automated
  verification and review evidence, but does not claim visual or interaction
  acceptance.

## Evidence Map

- Design: `docs/specs/2026-07-09-ibudo-git-changes-03-design.md`.
- Plan: `docs/plans/2026-07-09-ibudo-git-changes-03.md`.
- Mutation service: `IbudoServices/Git/GitRepositoryMutationService.swift`.
- Action descriptors and handlers: `IbudoCommands/BuiltInActions.swift` and
  `IbudoCommands/Git/GitActionHandlers.swift`.
- Runtime coordination: `Ibudo/Git/GitFocusedRepoRuntimeModel.swift`,
  `Ibudo/Git/GitFocusedRepoRuntimeStore.swift`, and
  `Ibudo/RuntimeLaunchBootstrap.swift`.
- App-shell panel models and UI: `IbudoAppShell/Git/GitPanelModels.swift` and
  `IbudoAppShell/Git/GitPanelView.swift`.
- Detached native-window action bridge:
  `Ibudo/NativeWorkspaceTabWindowFactory.swift`.
- Automated coverage:
  `SwiftPMTests/IbudoServicesSwiftPMTests/GitRepositoryMutationServiceSwiftPMTests.swift`,
  `SwiftPMTests/IbudoCommandsSwiftPMTests/GitActionSwiftPMTests.swift`,
  `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests.swift`,
  `SwiftPMTests/IbudoCommandsSwiftPMTests/EffectiveShortcutMapSwiftPMTests.swift`,
  `IbudoTests/GitPanelViewTests.swift`,
  `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift`, and
  `IbudoTests/WorkspaceTabWindowActionBridgeTests.swift`.

## Final Review Evidence

The implementation completed repeated blocker-focused five-reviewer blind
review passes against the full implementation, source spec, and plan.

Confirmed blockers found during review were fixed before the final pass:

- the default Git panel commit shortcut was invalid once `git.commit` gained a
  message payload requirement;
- changed-file rows could not open captured Changes panes with selected-file
  context;
- conflicted rows could not stage after manual conflict resolution;
- literal snapshot row paths with leading or trailing whitespace were trimmed
  before runtime lookup;
- commit drafts were cleared while retargeting within the same resolved repo;
- command catalog tests still expected whitespace-only paths to be missing
  after literal path handling was corrected;
- commit could be queued while row mutations were pending, allowing pending
  stage/unstage work to change the committed index.

The final blind review pass returned five clean results:
`ACTIONABLE_FINDINGS: NONE`.

## Recorded Verification

SwiftPM command/action tests:

```sh
swift test --filter IbudoCommandsSwiftPMTests.GitActionSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.BuiltInActionCatalogSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.EffectiveShortcutMapSwiftPMTests
```

Result: passed with 7, 34, and 25 Swift Testing tests respectively. These
selectors covered Git action descriptors, payload validation, draft-backed
commit routing, default runtime unavailability, excluded workflows staying
unavailable or absent, literal path payload preservation, command catalog
behavior, and default Git commit shortcut resolution.

SwiftPM service tests:

```sh
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryMutationServiceSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitRepositoryRefreshServiceSwiftPMTests
swift test --filter IbudoServicesSwiftPMTests.GitParserSwiftPMTests
```

Result: passed with 9, 7, and 15 Swift Testing tests respectively. This covered
real temporary-repo stage, unstage, commit, rename handling, literal pathspec
behavior, path and message validation, pending operation state, refresh domains,
structured failure behavior, refresh service behavior, parser bucket coverage,
and stable classifier behavior.

Xcode component tests:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/GitPanelViewTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
```

Result: passed with 14 and 43 XCTest tests respectively. These checks covered
Git panel rendering, row actions, pending state, commit readiness, conflict-row
stage behavior, selected-file Changes pane routing, snapshot refresh,
stage/unstage/commit runtime coordination, stale-result rejection, same-repo
draft preservation, inline failure/activity recording, remote-unavailable
states, and focused-repo action-context flags.

Xcode integration test:

```sh
just focused-test IbudoIntegrationTests IbudoIntegrationTests/WorkspaceTabWindowActionBridgeTests
```

Result: passed with 20 XCTest tests. This covered detached native-window Git
action dispatch and detached commit-draft context routing.

Debug app build:

```sh
just build-debug-app
```

Result: passed. The recipe ran `xcodegen generate --spec project.yml` and
`xcodebuild build ... -scheme IbudoDebug ... -derivedDataPath
~/Library/Developer/Xcode/DerivedData/ibudo-dev`; output ended
`** BUILD SUCCEEDED **`.

Whitespace check:

```sh
git diff --check
```

Result: passed with no output.

## Tracker Scope

Only `git-changes.03` is complete. `git-changes.04`, `git-changes.05`,
`git-changes.06`, `git-changes.07`, `git-changes.08`, `git-changes.09`,
remote Git, reusable diff rendering, full Changes panes, hunk and line staging,
branch workflows, stash workflows, PR workflows, watcher refresh, and large-repo
hardening remain out of scope.
