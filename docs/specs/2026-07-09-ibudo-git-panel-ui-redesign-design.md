# Ibudo Git Panel UI Redesign

Date: 2026-07-09
Target: `git-changes.03`

## Purpose

Replace the current metadata-heavy Git sidebar with a cohesive operational layout inspired by Zed while preserving Ibudo's right-sidebar ownership, captured Changes pane, native action routing, and Gruvbox theme.

## Approved Layout

The Git sidebar uses four vertically stacked regions:

1. A compact two-row repository header.
2. Changes and History tabs.
3. A scrollable file tree grouped into Tracked, Untracked, and Conflicts.
4. A sticky action row and commit box.

The sidebar remains approximately 400 points wide. It does not render diffs.

## Repository Header

The header uses two full-width rows with space-between alignment.

- Row one shows the repository name on the left and Refresh plus overflow controls on the right.
- Row two shows the branch with behind/ahead counts on the left and total additions/deletions on the right.
- The header does not show a file count.
- Root, upstream, source terminal, and trust information remain available from the overflow control instead of occupying permanent rows.

Refresh continues to dispatch `git.refresh`.

## Tabs

- Changes is the default tab and shows the working-tree hierarchy.
- History contains the existing recent-history and stash previews.
- Reserved PR information remains passive until the later PR workflow task.
- Switching tabs changes panel presentation only and does not retarget the repository.

## Change Buckets And Tree

The working tree uses stable semantic buckets:

- Tracked contains every tracked changed path, whether staged, unstaged, or partially staged.
- Untracked contains paths Git has never tracked.
- Conflicts contains unresolved merge-conflict paths.

Rows are arranged into a compact repository-relative file tree. Folder rows appear only when needed to express shared path hierarchy.

Renamed and deleted files remain in Tracked with status badges. A partially staged file appears once in Tracked with a mixed checkbox rather than appearing in multiple buckets.

When a conflict is resolved, its path leaves Conflicts and moves to Tracked. It is unchecked while unstaged and filled when staged. A resolved tracked file never becomes Untracked.

## Checkbox Staging

Checkboxes express index membership and replace the current plus/minus row buttons.

- Empty square: the path is not staged; selecting it stages the file.
- Filled square with no glyph: the path is fully staged; selecting it unstages the file.
- Square with a dash: the path or folder is partially staged.
- Folder checkboxes derive their state from descendants and stage or unstage the eligible descendants.
- Conflict rows do not show checkboxes while unresolved.
- Pending operations disable the affected checkbox and retain the last safe visible state until refresh settles.

Clicking a file row selects it. Enter, double-click, or the file's open action dispatches `git.open_changes` with that path.

## Bulk Actions

The action row sits immediately above the commit message box.

- Open Changes is left aligned.
- Unstage All and Stage All form a right-aligned group.
- Stage All and Unstage All are explicit new Git actions routed through the existing action registry and per-repository operation queue.
- Stage All includes tracked changes and untracked paths, matching Git's whole-working-tree staging semantics.
- Unstage All removes all index changes while preserving working-tree content.
- Bulk operations use the same pending, stale-result, failure, refresh, trace, and activity-event rules as file operations.

## Commit Box

The commit box is sticky at the bottom of the sidebar.

- The placeholder is `Message (staged changes only)`.
- Commit is enabled only when staged content exists, the trimmed message is non-empty, and no conflicting Git mutation is pending.
- Commit operates on exactly staged content and never stages implicitly.
- The adjacent disclosure control is a reserved seam; it must not expose unimplemented amend or other commit modes.

## Theme

The panel uses `IbudoTheme` and `AppChromeStyle` tokens rather than hardcoded independent styling.

- Background and text use the Gruvbox background/foreground tokens and existing opacity tiers.
- Buttons and checkboxes use neutral foreground-based fills and borders.
- The accent color is reserved for selection and focus treatment.
- Green, red, and yellow are limited to semantic Git information such as additions, deletions, conflicts, and status badges.
- Typography uses Maple Mono through the existing theme font helpers.

## Existing Capability Mapping

| Current capability | Redesigned location |
| --- | --- |
| Open Changes | Sticky action row and file-row open behavior |
| Refresh | Header control |
| Stage file | Empty file checkbox |
| Unstage file | Filled file checkbox |
| Commit | Sticky commit box |
| Recent history | History tab |
| Stash preview | History tab |
| Repository metadata | Header and overflow |
| Disabled PR seam | Overflow or History tab, still passive |

No implemented operation is removed. Stage All, Unstage All, folder staging, tab presentation, and the metadata overflow are additions required by the approved design.

## State And Failure Behavior

- Existing resolving, no-terminal, no-repository, remote-unavailable, refresh-failed, clean-tree, and inline-failure states remain supported.
- A clean repository shows a concise clean state in Changes.
- Failed mutations preserve the last safe snapshot and show actionable inline feedback.
- Retargeting follows the existing selected-tab focused-repository contract.
- Existing captured Changes panes never retarget with the sidebar.

## Scope Boundaries

Included:

- Native SwiftUI panel restructuring.
- Tracked, Untracked, and Conflicts tree projection.
- Checkbox and folder staging behavior.
- Stage All and Unstage All actions.
- Existing action relocation and metadata compaction.
- Theme-token adoption.

Excluded:

- Diff rendering in the sidebar.
- Hunk or line staging.
- Conflict-resolution editing.
- Fetch, pull, push, branch mutations, stash mutations, and PR workflows.
- Amend and alternate commit modes.
- File watching and automatic refresh coordination.
- Remote Git.

## Verification Boundary

Agent-owned verification covers model projections, action requests, bulk-operation routing, pending/error behavior, focused tests, and a debug build. Visual acceptance remains user-owned.
