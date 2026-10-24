# Git panel conflict resolution implementation plan

Status: implemented, reviewed, and verified in the isolated debug app for local and managed SSH repositories.

Source contract: [research and agreed decisions](../spikes/2026-10-22-git-panel-conflict-resolution.md).

## Outcome and boundaries

Resolve text conflicts through Use current, Use incoming, and Use both within
the existing native Git panel diffs, for local and SSH repositories. Choices
write immediately; Both keeps current then incoming. Custom editing remains
in the user's editor. Unsupported conflicts remain visible with guidance.

Accepted text becomes ordinary diff content. Keep it visible without jumping
to the next conflict. Do not retain resolved-region models, badges, styling,
or historical counts. Only the Undo subsystem retains resolution history.

Undo is per file and in reverse order for the current app session. Navigation
and collapse preserve history; staging or external changes invalidate it silently. Never undo over external edits. Once current file content has
no unresolved regions, enable the existing file staging checkbox using Git's
current unmerged index as authority. Do not automatically stage, commit, or continue Git.

No new pane, separate merge editor, arbitrary inline editing, or full WebKit
Changes pane redesign. Existing non-conflict diff and staging behavior stays
intact.

## Ownership and sequence

Proposed new type/file names are adaptable to existing module conventions.
Complete each slice coherently before exposing its actions in the UI.

### 1. Acquire current conflicts and model text choices

Modify/discover: `IbudoCore/Git/`, `IbudoServices/Git/GitChangesDiffService.swift`,
`GitRepositoryServiceBundle.swift`, and `GitRepositoryFiles.swift`.
Create cohesive conflict acquisition/parsing types alongside existing Git
services. Test under the Core or Services SwiftPM test target as appropriate.

- Read unmerged index stages and bounded working-file content through the
  captured repository bundle. Do not feed combined diff output to the ordinary
  two-way patch parser or reconstruct writable content from display hunks.
- Represent only currently unresolved regions. Resolve choices by replacing
  the selected region and preserving surrounding bytes.
- Recognize supported standard and diff3/zdiff3 marker forms and marker widths.
  Preserve line endings and final-newline behavior. Reject ambiguous,
  truncated, binary, or unsupported input with useful guidance.
- Derive side labels from the actual operation and revision identities,
  including rebase semantics. Never assume ours always means the user's branch.
- After acceptance, regenerate ordinary diff/context content from current
  bytes. Do not retain a special resolved-section representation.

Evidence: focused SwiftPM cases for multiple regions, choices and Both order,
base-marker exclusion, surrounding edits, newline variants, malformed input,
and actual merge/rebase fixtures. Replan if acquisition cannot distinguish
supported text conflicts without guessing.

### 2. Add guarded working-file mutation for local and SSH

Modify: repository bundle/files and existing captured-context mutation routing
under `Ibudo/Git/`. Discover the narrowest reusable write primitive before
extending transport. SSH discovery targets are
`IbudoTerminalRuntime/SSH/SSHRemoteGitTransport.swift`, the remote Git contracts,
and `RemoteHelpers/ibudo-remote/internal/remotegit/` and `internal/server/git.go`.

- Implement one repository-bound resolution operation through the existing
  operation queue. Validate repository identity, file kind/path, index state,
  selected region, and expected file bytes before mutation.
- Write only the selected file and preserve permissions and unrelated edits.
  Stale content or context must refuse and refresh, without applying the choice.
- Revalidate file identity/content and Git state at the write boundary, then
  publish atomically. Refuse detected changes. The user accepted that a separate
  editor saving between the final check and replacement can still race; these
  checks are stale-action protection, not cross-editor exclusion. Preserve a
  recovery copy of the checked content, without claiming it captures racing
  saves. Exercise both refusal paths and this documented limitation.
- On SSH timeout or lost acknowledgement, reread authoritative content before
  deciding success or retry. Do not blindly apply the same choice again.
- Keep failures actionable and leave the index unchanged by content choices.

Evidence: local and remote service tests for successful replacement, stale
file/context refusal, symlinks, permissions, disconnect/ambiguous outcome, and
external writes. Run remote-helper tests if its protocol or implementation
changes. Replan if safe remote writes require broader unrelated filesystem work.

### 3. Add session Undo and explicit staging

Modify: runtime Git mutation/state ownership under `Ibudo/Git/`; create a
cohesive Undo owner if existing runtime state has no suitable home. Use pure
SwiftPM coverage where possible and existing component test seams for runtime
routing.

- Key history by complete repository identity and file, including SSH endpoint.
  Record successful changes only. View disposal must not own history lifetime.
- Undo validates the expected current bytes and index state before reversing
  the latest choice. Its historical data must not feed diff presentation.
- Distinguish the app's own acknowledged writes from external changes without
  hiding external edits. External edits or staging invalidate affected history.
- Compute staging readiness afresh from current content plus index state,
  including after an external editor removes the last markers. Revalidate
  before staging so a stale enabled button cannot stage new unresolved content.
- After staging, refresh through the existing repository lifecycle. Preserve
  merge/rebase continuation as a separate user responsibility.

Evidence: multiple choices and reverse undo, switching files/repositories,
collapse/reopen, external edits, external staging, app restart, stale stage
actions, and isolated histories for local and remote repositories.

### 4. Integrate the existing native Git panel diff

Modify: `IbudoAppShell/Git/GitPanelNativeChangesList.swift`,
`GitSidebarDiffState.swift`, `GitSidebarDiffTextView.swift`, and runtime provider
bindings in `Ibudo/Git/GitFocusedRepoRuntimeStore+SidebarDiff.swift`.
Test: existing sidebar state/text-view component tests and focused additions.

- Render a compact choice row above each current unresolved region. Preserve
  literal markers, their branch labels, base content, and working-file line
  numbers. Do not add a conflict navigator or repeated side-label blocks.
- Following acceptance, keep the viewport anchored to the resulting content
  using ordinary diff/context presentation. Remove conflict controls for that
  region immediately; do not add a resolved label or preserve its identity.
- Put Undo in the existing file more-options menu. Keep the file staging
  checkbox visible and disabled until the current file is eligible.
- Keep unsupported conflicts and errors in the same file section, with
  external-resolution guidance. Preserve keyboard access and narrow layouts.

Evidence: isolated-app inspection of multiple conflicts and all three choices,
remaining count, no automatic navigation, ordinary presentation after a
choice, Undo, external editor refresh, and explicit staging. A file resolved
externally and one resolved through buttons must have equivalent presentation
for equivalent current content/index, apart from Undo availability.

## Final verification and repository rules

- Work only in the conflict worktree; check branch and baseline before changes.
  Verify a newer main before integration if repository access becomes available.
- No commits or PRs without explicit instructions.
- Use pure tests under `SwiftPMTests/<TargetName>SwiftPMTests`; `Package.swift`
  owns membership. Run focused `swift test --filter <suite>` using actual new
  suite names, then relevant existing Git regression coverage.
- For AppKit/runtime checks, use `just focused-test IbudoComponentTests
  <test-selector>` with selectors chosen from the resulting suites. Verification
  used a private DerivedData directory, removed during publication cleanup.
  Xcode checks stay serial and use `-enableCodeCoverage NO` through the recipes.
- Run `just remote-helper-test` when helper code changes; synchronize and verify
  bundled helpers using the existing recipes before remote app acceptance.
- Update project membership where needed and run `just generate` after adding,
  moving, or deleting source/resource files. Run Swift/Xcode commands without
  a sandbox, using the stable DerivedData directory rather than temporary builds.
- Run `swiftlint lint --no-cache --only-rule file_length` across the repository;
  warnings are allowed, errors are not. Do not suppress rules or split unrelated
  tests to satisfy them. Run `git diff --check`.
- Verification used the temporary `just run-isolated-debug conflicts` recipe,
  removed before publication. Use disposable local and SSH fixtures and keep
  verification isolated from other agents' apps, build output, and sessions.
- Completion requires runtime evidence for local and SSH selection, Undo,
  external edits, stage-after-review, and ordinary post-resolution display.
  If remote execution cannot be exercised, report it as unverified rather than
  claiming parity from mocks alone.

## Implementation and verification notes

The implementation uses `GitConflictDocument` for byte-preserving choices,
`GitConflictResolutionService` for acquisition and queued mutations, and
`GitConflictUndoHistory` owned by the runtime store. The sidebar renders only
current unresolved regions. There is no resolved-region model.

Supported inputs are regular UTF-8 UU/AA files up to 4 MiB and 20,000 lines.
Permissions and bounded extended attributes are preserved. Symlink/hardlink,
ACL, special-mode, malformed, and other unsupported conflicts retain external
resolution guidance. Private checked-content recovery copies live beneath the
actual worktree Git directory in `ibudo-conflict-recovery`, with path companions.
An ambiguous write disables conflict actions for that file for the app session;
a subsequent read displays authoritative content without creating Undo history.

Verification completed:

- Core: nine parser tests and three Undo tests passed.
- Services: 18 tests passed, including a real rebase, external writes before
  and after publication, metadata changes, context retargeting, stale Git
  state, and uncertain/mismatched remote acknowledgements.
- Components: four conflict tests and 20 existing sidebar state tests passed.
  The command used `-parallel-testing-enabled NO -enableCodeCoverage NO` and
  `ibudo-dev-conflicts` DerivedData. Two existing component sources import an
  unavailable `Ibudo` module: `SSHProfilesRuntimePublicationTests.swift` and
  `SSHStartupTraceRecordingTests.swift`. They were excluded by a command-line
  build setting for this focused run; neither source was modified.
- Remote helper: the full Go suite passed after the final publication-identity
  and protocol-event corrections. Linux amd64/arm64 cross-builds passed; Linux
  runtime behavior was not exercised.
- Live isolated local app: two regions, current/incoming/both, ordinary text
  after acceptance, collapse/reopen Undo, external-edit invalidation and
  explanation, final choice staying UU, and explicit staging were verified
  against both the UI and Git index/file contents.

- Live managed SSH app: the saved `mini` profile reached ready state and tracked
  the remote fixture directory. Current, Both (current then incoming), Undo,
  external-edit invalidation after refresh, Incoming, and Stage resolved file
  were verified against the UI and remote file/index. The final choice retained
  all three unmerged index stages; explicit staging removed them and staged
  exactly the reviewed file. Accepted regions had ordinary diff presentation.
- The quality reviewer reported no remaining findings after the final protocol
  fix. The isolated app built successfully; bundled helpers matched generated
  artifacts. Repository-wide file-length lint passed with warnings and zero
  errors; `git diff --check` passed.

The isolated recipe separates bundle, data, configuration, logs, DerivedData,
and local-control behavior. Its DEBUG-only remote helper namespace changes
installation paths, skips shared shell/plugin installers, and disables helper
pruning. SSH verification reuses an existing compatible shell integration;
normal per-session records still occur. After SSH verification, shared shell
integration hashes and the tool-helper symlink were unchanged, prior helper
versions remained, and only `1.0.debug-conflicts` was added. Release behavior is
unchanged.

Logs are under `~/Library/Logs/ibudo-conflicts-*.log`. The local disposable
fixture is `~/Library/Caches/ibudo-conflicts/fixture`, restored to two conflicts
for interactive review. The remote fixture is
`~/Library/Caches/ibudo-conflicts/ssh-fixture` on `mini`; its resolution is staged
and the test SSH terminal has been closed. No source commits or PRs
have been created. The worktree starts from local `main` at `338ac52`; fetching
newer main was unavailable with the session's GitHub credentials.


## UI revision after interactive review

The user requested visible conflict markers, removal of the navigator and
redundant side labels, Undo in the file more-options menu, and staging through
the existing checkbox. This supersedes the earlier navigator and dedicated
Stage resolved file button. Conflict source lines render as working-file text,
without artificial deletion/addition signs; ordinary diff styling resumes after
acceptance. The checkbox invokes the same checked conflict staging operation.

GitHub's [one-click conflict editor](https://github.blog/changelog/2025-10-02-one-click-merge-conflict-resolution-now-in-the-web-interface/)
keeps conflict markers visible alongside current/incoming/both actions. Its
[documentation](https://docs.github.com/en/pull-requests/how-tos/merge-and-close-pull-requests/resolving-a-merge-conflict-on-github)
also separates editing from file-level resolution. Ibudo keeps its existing
Git panel and uses the file checkbox for that final staging step.


VS Code's [inline conflict documentation](https://code.visualstudio.com/docs/sourcecontrol/merge-conflicts)
and [merge decorator implementation](https://github.com/microsoft/vscode/blob/main/extensions/merge-conflict/src/mergeDecorator.ts)
confirm visible literal markers, compact actions above them, distinct side
backgrounds, and removal of decorations after acceptance. The revised Ibudo
renderer uses theme colors for current/incoming and a neutral base section;
it keeps ordinary diff addition/deletion semantics outside unresolved regions.

The final UI revision passed 40 focused component tests: six conflict, 20
sidebar state, and 14 native text-view tests, with the same two pre-existing
component source exclusions documented above. File-length lint passed with
zero errors. The quality reviewer found no blocking issues in the UI wiring
or tint boundaries.

Live UI verification confirmed visible marker text, disabled checkbox while
markers remain, Undo through the file menu restoring markers, checkbox
enablement after the final choice, and checkbox staging producing the exact
reviewed Git index contents. The final isolated app build succeeded and was
reopened. Automated screenshot capture returned blank images, so final visual
acceptance of spacing and tint remains for user review in the running app.

Latest UI feedback: remove informational Undo-cleared notices, including after
staging and external changes. Keep history invalidation and actionable errors.
The existing hunk-action placement predates this feature and is unchanged.

Notice-removal verification: 25 affected component tests passed, with the same
pre-existing exclusions. Repository-wide file-length lint passed with zero
errors, and `git diff --check` passed.

Playground expansion: both the local `fixture` and mini's `ssh-fixture` now
contain 16 additional unmerged regions across `settings.conf` (5), `README.md`
(4), `menu.txt` (4, including empty sides), and `diff3.txt` (3). Existing
`demo.txt` content/index were preserved. Inline choices now have pipe separators.

## Independent conflict choices

Conflict actions now enter a FIFO queue across the current sidebar repository.
Only regions already selected are disabled; other choices remain clickable.
Writes stay serial. After a successful choice, queued selections for that file
are rebased by region order onto the verified result, so shifts in byte offsets
and identical conflict blocks cannot redirect a choice. This mapping exists
only for pending actions and is discarded when they complete.

Undo/staging wait for pending choices in their file. A stale or uncertain write
drops that file's remaining queued choices and rereads its current content;
there are no automatic mutation retries. Repository or mode changes discard
pending choices, while same-owner refreshes and collapse preserve them.

Verification: 28 focused component tests passed, covering serial execution
across files, updated snapshots after earlier choices, duplicate clicks,
identical blocks, same-owner refresh, owner changes, and uncertain outcomes.
The quality reviewer found no blockers. File-length lint passed with no errors.

Live queue verification used the rebuilt and restarted isolated app. On the
local repository, accessibility inspection showed only the selected region
disabled while the other regions stayed enabled; two subsequent choices were
submitted back to back and produced the expected file bytes. Managed SSH to
mini likewise accepted consecutive choices and preserved the remaining
unresolved region. Both files retained their unmerged index entries until
explicit staging. The dedicated verification fixtures were removed afterward,
preserving the user's playground edits. Mini remains open at
`~/Library/Caches/ibudo-conflicts/ssh-fixture` in the managed connection.

## Staging preview continuity

The staging callback now clears conflict controls without clearing the cached
diff. Refreshed Git status removes the row and its preview together. A focused
regression test first reproduced the missing preview; all 30 conflict/sidebar
state tests then passed with the fix, including refresh-before-completion and
completion-before-refresh ordering. File-length lint passed with no errors,
and the quality reviewer found no blockers.

The isolated app was rebuilt and restarted. Live local staging retained the
resolved text while the checkbox became disabled, then removed the row on
refresh. Managed SSH staging removed its row without an observed loading
placeholder. Both index contents matched the reviewed current-then-incoming
text. Dedicated verification files were removed; user playground edits were
preserved. Mini remains open in its managed SSH fixture repository.

## Publication cleanup

At the user's request, temporary debug isolation changes were removed before
publication: the launch recipe, custom product/bundle settings, configuration
and local-control overrides, and remote helper namespace/bootstrap overrides.
Conflict test membership remains in `project.yml`. The isolated app and its
private build/runtime artifacts are disposable; the local and SSH playground
repositories remain available for the user.

After removing isolation overrides, the normal `IbudoDebug` configuration built
successfully. The 30 focused component tests, selected conflict/service SwiftPM
tests, full remote-helper Go suite, bundled-helper verification, file-length
lint, and whitespace checks passed. Component verification used the same two
pre-existing source exclusions documented above.

Integration with the latest `main` preserved its GitHub helper routing,
checkout validation, shared syntax drawing, and sidebar file limit. Helper
binaries and their manifest were regenerated from the combined sources. The
normal app build, 44 focused component tests, selected SwiftPM tests, full Go
suite, helper verification, file-length lint, and whitespace checks passed
again after integration. Review found no blocking integration issues.
