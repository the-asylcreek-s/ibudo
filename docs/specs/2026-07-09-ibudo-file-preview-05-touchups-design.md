# Ibudo File Preview 05 Touchups Design

Date: 2026-07-09

Status: Approved

Parent task: `file-preview.05` Local Search And File Index

## Context

`file-preview.05` is implemented and its approved design remains unchanged in
`docs/specs/2026-07-09-ibudo-file-preview-05-design.md`. Manual acceptance found
small visual, keyboard, and Root Search action follow-ups. This document owns
those touchups without reopening or rewriting the completed parent design.

## Inputs Reviewed

- The approved `file-preview.05` design, plan, implementation, and completion
  evidence.
- The current Files search field and indexed result-row implementation.
- The current command-palette selection and action-list behavior.
- Existing snippet-row secondary actions and Files-panel context-menu actions.
- User screenshots showing the desired placeholder tone and crowded result
  rows.

## Decision

Make a narrow follow-up across the existing Files-panel and Root Search seams:

- keep the current search/index/runtime ownership unchanged;
- use a Files-specific AppKit-backed search field for reliable palette-like key
  interception while the field retains focus;
- keep search-result selection transient in `FileTreePanelViewState`;
- reuse existing file and nvim action IDs for Root Search actions;
- derive nvim precedence from the captured `lastTerminalLikePane` only.

Do not refactor the command-palette search field into a general component in
this follow-up. That would broaden a small interaction fix into shared input
infrastructure.

## Files Search Field

- The placeholder uses the same tertiary foreground token as the Files root
  source detail, equivalent to `AppChromeStyle.tertiaryText`, rather than the
  system placeholder color.
- Typed text keeps the existing primary foreground token and font.
- The field intercepts Up, Down, and Return without surrendering text focus.
- Normal text editing, selection, clipboard shortcuts, and query updates remain
  unchanged.

## Search Result Layout

- Each file result uses a 42-point content height.
- Basename and relative path use 3 points of internal vertical spacing.
- Neighboring file rows use 4 points of explicit inter-row spacing.
- Selected-row highlighting is contained within the row with the existing
  selected fill, so the inter-row gap remains visible.
- Status and result-limit rows remain outside the file-row spacing contract.

## Search Result Keyboard Interaction

- Non-empty search results have a dedicated selected result ID separate from
  the lazy tree selection.
- Up and Down move by one visible result and clamp at the first and last row.
- If no result is selected, Down selects the first row and Up selects the last.
- Return dispatches `file_preview.open` for the selected result with `path` and
  `root_path`.
- The selected row scrolls into view as keyboard selection moves.
- Compatible result refreshes preserve the selected ID. If it disappears, the
  first visible result becomes selected.
- Clearing the query clears search selection and restores the unchanged lazy
  tree path and tree selection.
- Mouse activation keeps the existing single-click open behavior and updates
  search selection before dispatch.

## Root Search File Actions

Every file row exposes ordered, executable actions through the existing palette
action-list behavior.

When the captured `lastTerminalLikePane` has an available nvim context:

1. `Open in nvim - Current Window` is the primary action.
2. `Open in nvim - Vertical Split` is the first secondary action.
3. `Open in nvim - Horizontal Split` is the second secondary action.
4. `Open Preview` follows.
5. `Copy Path` follows.
6. `Copy Relative Path` follows.
7. `Reveal in Finder` follows.
8. `Open Externally` follows.

The three nvim actions use `tool.nvim.open_file` with `path`, the appropriate
`mode`, and an explicit `pane_id` for the captured last terminal-like pane.

Without an available nvim context:

1. `Open Preview` is the primary action.
2. `Copy Path` follows.
3. `Copy Relative Path` follows.
4. `Reveal in Finder` follows.
5. `Open Externally` follows.

Preview uses `file_preview.open` with `path` and `root_path`. Copy and external
actions reuse `file_tree.copy_path`, `file_tree.copy_relative_path`,
`file_tree.reveal_in_finder`, and `file_tree.open_externally` with their existing
payload contracts.

## Boundaries

- No index, storage, watcher, ranking, or query-policy changes.
- No new file action IDs and no file mutation actions.
- No recent-file or command-usage persistence for file rows.
- No nvim discovery beyond the captured `lastTerminalLikePane` context.
- No shared command-palette input refactor.
- No changes to empty-query lazy tree keyboard behavior.

## Verification

Pure/component coverage should prove:

- placeholder styling uses the approved tertiary token;
- search selection moves, clamps, preserves compatible selection, falls back
  when needed, clears with the query, and activates with Return;
- row height, internal spacing, and inter-row spacing use the approved values;
- file action order and payloads are exact with and without nvim;
- nvim primary and split actions target the captured last terminal-like pane;
- existing empty-query tree navigation and Root Search dispatch remain intact.

Run the focused checks:

```sh
swift test --filter FileSearchRootSearchSourceSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testCommandPaletteIncludesCurrentRootFileRows
just build-debug-app
```

Manual UI acceptance remains user-owned:

- compare the placeholder against the Files root source-detail tone;
- confirm rows have visible internal and inter-row breathing room;
- confirm Up/Down selection, automatic scrolling, and Return activation;
- confirm file action ordering in palette contexts with and without nvim.
