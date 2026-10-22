# Git panel conflict resolution research

Status: core behavior agreed; implementation authorized and in progress.

## Established constraints

- Conflict actions live inside the existing Git panel diffs. No new pane,
  panel, or separate merge editor.
- Agree on expected behavior before implementing it.
- First version uses inline buttons. Custom resolutions remain in the user's
  editor, with changes observed by the Git panel. Confirmed by the user.
- After the last conflict is resolved, leave the file unstaged for review and
  use the existing file staging checkbox. Updated after interactive review.
- Each inline choice immediately updates the working file, with Undo available.
  No separate draft or Apply step. Confirmed by the user.
- Use both keeps current content first, then incoming content. No alternate
  ordering control is needed. Confirmed by the user.
- Initial resolution support covers text conflicts containing conflict markers.
  Other conflict types remain visible with guidance to resolve externally.
  Confirmed by the user.
- Include both local and SSH repositories in the first version. Confirmed by
  the user.
- Undo retains per-file choices in reverse order during the current app
  session, including across panel collapse and file navigation. Staging or an
  external edit clears that file's history silently. Undo must not
  overwrite external edits. Confirmed by the user.
- After acceptance, keep the resulting text visible in place and navigate to
  the next conflict only on request. The section becomes ordinary diff content:
  no resolved badge, special styling, or retained resolved-region UI model.
  Only Undo retains resolution history. Confirmed and clarified by the user.
- Writes and Undo recheck external edits before atomic replacement. The user
  accepted the remaining race with an unrelated editor saving between the
  final check and replacement, and will avoid simultaneous saves. This does
  not promise cross-editor locking. Recovery copies contain checked content,
  not edits racing after the check. SSH uncertainty must not cause blind retry.
- Worktree: `/Users/asyl/.codex/worktrees/git-conflict-resolution/ibudo`.
- Branch: `feat/git-conflict-resolution`, based on local `main` at `338ac52`.
  Cached `origin/main` is six commits ahead at `c865389`; remote verification
  failed because shell authentication was unavailable and connector access
  returned 404. This is not a claim that local main is the current remote tip.
- Initial research changed debug isolation tooling only; feature work is now
  authorized in this worktree.

## Editor precedents

| Editor | Relevant behavior |
| --- | --- |
| [Zed Project Diff](https://zed.dev/docs/git#merge-conflicts) | Actions above conflict regions in the existing diff: use either labelled side or both. Both puts current content first. Manual editing is available; staging is separate. Closest match to the requested location. |
| [VS Code inline conflicts](https://code.visualstudio.com/docs/sourcecontrol/merge-conflicts) | Accept Current, Accept Incoming, Accept Both, and Compare Changes appear above regions. The separate three-way merge editor is optional and outside this proposal. |
| [Diffview](https://github.com/sindrets/diffview.nvim/blob/main/doc/diffview.txt) | Default merge layout has ours, editable local result, and theirs. Optional `diff1_plain` shows one editable result buffer. Per-conflict actions choose ours, theirs, base, all, or none, with previous/next navigation. |

Diffview's [all action](https://github.com/sindrets/diffview.nvim/blob/main/lua/diffview/actions.lua)
concatenates ours, base, and theirs when a base region exists. It should not be
copied as the definition of a two-sided Both action.

[Git documents](https://git-scm.com/docs/git-checkout#Documentation/git-checkout.txt---ours)
that ours/theirs refer to index stages 2/3. During a rebase, ours is the branch
being rebased onto and theirs is the replayed work. Labels need operation and
branch/commit context rather than assuming ours always means the user's edits.

## Current code map

Paths below are relative to this worktree and describe the inspected baseline.

1. `IbudoServices/Git/GitParsers.swift:501` parses unmerged porcelain records.
   All seven status pairs are recognized at line 635. Stage blob IDs and modes
   are not retained. `IbudoCore/Git/GitContracts.swift:97` stores conflict kind
   and optional paths, but no conflict regions.
2. `IbudoAppShell/Git/GitPanelModels.swift:578` groups conflicted files.
   Conflict row stage/unstage controls are disabled at line 679.
3. `IbudoAppShell/Git/GitSidebarDiffState.swift:364` loads expanded native
   sidebar files through `GitSidebarDiffProvider.file`.
   `Ibudo/Git/GitFocusedRepoRuntimeStore+SidebarDiff.swift:18` validates the
   repository, source pane, generation, and service bundle around reads.
4. `IbudoServices/Git/GitChangesDiffService.swift:152` acquires sidebar diffs
   using ordinary `git diff`. `GitUnifiedPatchParser.swift:36` recognizes
   `diff --git`, not combined `diff --cc`. Conflict content therefore does not
   become ordinary native diff hunks. The sidebar can return unavailable or
   no-changes fallback rather than its existing conflict-specific message.
5. `IbudoAppShell/Git/GitPanelNativeChangesList.swift:283` owns the expanded
   file's content. It delegates to `GitSidebarExpandableDiff` and
   `GitSidebarDiffText`. This is the intended location for conflict blocks.
   `GitSidebarDiffTextView.swift:237` already draws an inline hunk action and
   line 437 provides a menu. Conflict choices require multiple actions per
   region instead of the current singular stage/unstage action.
6. `Ibudo/Git/GitFocusedRepoHunkMutation.swift:14` and
   `GitFocusedRepoBoundMutation.swift:5` demonstrate captured-context mutation
   routing, serialization, and refresh. `GitRepositoryHunkService.swift:5`
   changes the index. Conflict acceptance must instead change working-file
   content and needs its own operation.
7. `IbudoServices/Git/GitRepositoryServiceBundle.swift:41` composes local and
   SSH implementations of the same service interfaces.
   `GitRepositoryFiles.swift:15` currently provides reads, metadata, and Git
   administrative checks, but no working-file write capability. Safe local
   and SSH replacement must be designed before promising parity.

The full WebKit Changes pane is a separate path and is not the requested UI.

## Resolve versus stage

The native sidebar disables staging conflicts, but
`Ibudo/Git/GitFocusedRepoMutationCoordinator.swift:651` permits stage in the
runtime and `GitRepositoryMutationService.swift:25` runs `git add`. The full
Changes pane also exposes staging for conflicted files. Existing tests cover
that behavior. Reusing these paths without an explicit completion rule would
make the new workflow inconsistent.

A disposable Git fixture at
`/Users/asyl/Library/Caches/ibudo-conflicts/fixture` confirms:

- An unmerged text file produces `diff --cc demo.txt`.
- Removing conflict markers alone leaves porcelain status `u UU` and all
  three unmerged index stages intact.
- Therefore text resolution and Git staging are distinct operations.

The fixture was constructed with index plumbing, without creating commits,
and restored to two unresolved text regions after the observation.

Runtime observation in `IbudoDebug-conflicts`: the Git panel lists `demo.txt`.
Expanding it displays "A text preview is unavailable for this file." and an
"Open full diff" button. This confirms the sidebar gap in the inspected build;
the proposed resolver must replace that fallback in the same file section.

## Proposed behavior, awaiting agreement

- Expanding a conflicted file shows both alternatives within its existing
  Git panel diff, with an action row above each conflict.
- Offer Use current, Use incoming, and Use both with branch/commit context.
  Both means current then incoming, excluding base text and conflict markers.
  Avoid a vague Reject action. Keeping neither can be an explicit later choice.
- Keep literal markers and their labels visible, with compact inline choices.
  No conflict navigator. Put Undo in the file more-options menu.
- Choosing an option replaces only that conflict in the working file, retains
  unrelated edits, and refreshes the existing diff. Provide undo for accepted
  choices while protecting edits made externally since the choice.
- After the final text conflict, enable the file staging checkbox,
  derived from current content and Git's unmerged index. Do not retain a
  resolved-section state or automatically stage, commit, or continue Git.
- Validate the captured file content before a write; stale actions refresh
  instead of overwriting another editor's changes.
- Binary, delete/modify, rename, submodule, and unsupported text conflicts
  need explicit handling. Do not present text choices that cannot apply.

The user confirmed inline buttons, external editing for custom resolutions,
immediate working-file updates with Undo, and explicit staging after review.
The user also confirmed current-first, incoming-second ordering for Use both.
The user confirmed text conflicts first, with unsupported conflict types kept
visible and accompanied by external-resolution guidance.
The user confirmed both local and SSH repository support in the first version.
SSH requires safe remote working-file writes and verification in addition to
the existing read operations.
The user confirmed the proposed Undo lifetime and external-edit protection.
The user confirmed manual navigation after acceptance and explicitly rejected
marking or remembering resolved sections in the UI. Rebuild presentation from
current content; only Undo owns historical resolution information. File-level
staging readiness follows current content and Git index state, not remembered
sections. The core interaction decisions are settled and implementation of
the saved plan is authorized.

## Isolated debug tooling

Verification used the temporary `just run-isolated-debug conflicts` recipe.
The recipe and supporting isolation overrides were removed before publication
at the user's request. The following records the verification environment.

- Product: `IbudoDebug-conflicts.app`.
- Bundle ID: `com.ibudo.app.debug.conflicts`.
- DerivedData: `~/Library/Developer/Xcode/DerivedData/ibudo-dev-conflicts`.
- Database and config: `~/Library/Application Support/IbudoDebug-conflicts`.
- Logs: `~/Library/Logs/IbudoDebug-conflicts`.
- Debug-only environment switches route config to the instance directory and
  disable local-control startup, avoiding shared socket/discovery publication.
- The distinct bundle ID also skips the standard shared integration installer.

Verified: Xcode build succeeded, app window opened, actual Info.plist identity
and namespace matched, launched process received both isolation switches, and
the instance created its own database/config/log files. Existing release,
standard debug, and native-changes debug processes remained running.
Repository file-length lint passed with zero errors; warning-level findings
remain. This records the initial setup checkpoint before feature implementation.

## Verification needed after implementation is authorized

Exercise real merge and rebase conflicts, multiple blocks, both ordering,
undo, external edits, marker styles, no final newline, and staging/completion.
Cover local and SSH behavior within the chosen scope. Check narrow sidebar
layout and keyboard access in the isolated app. Existing parser/fallback and
staging tests do not establish any of these new resolution behaviors.

The later interactive review supersedes the navigator and dedicated staging
button: retain literal markers, remove repeated side labels, place Undo in the
file menu, and stage using the existing checkbox.

Latest UI feedback: remove informational Undo-cleared notices, including after
staging and external changes. Keep history invalidation and actionable errors.
The existing hunk-action placement predates this feature and is unchanged.
