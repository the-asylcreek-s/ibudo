# Ibudo File Preview 05 Search Actions And Focus Follow-ups Design

Date: 2026-07-09

Status: Approved

Parent follow-up: `docs/specs/2026-07-09-ibudo-file-preview-05-touchups-design.md`

## Context

Manual acceptance of the implemented Files-search touchups found four related
interaction gaps. Search-result activation correctly selects the created file
preview pane in the pane ownership model, but the native search field can remain
the AppKit first responder and retain visual focus. Search results also include
containers that cannot be opened, always activate Preview instead of respecting
the Files root's nvim source pane, and lack the actions available on normal file
rows.

This document owns those follow-ups. It does not amend the approved parent or
touchups designs.

## Evidence

- Runtime traces show failed `file_preview.open` dispatches for directory search
  results with `file_preview_directory_unsupported`.
- Successful search-result Preview dispatches create or focus a file-preview
  pane and explicitly claim that pane as keyboard owner.
- The screenshot shows the Files search field retaining native visual focus
  after that pane claim.
- The existing normal file-row context menu already defines the desired file
  actions and ordering.

## Decision

Keep the changes local to Files search:

- exclude container records from visible indexed-search results;
- derive each search row's primary action from the Files root source pane;
- give search rows the same applicable context-menu actions as normal file
  rows;
- explicitly resign the Files search field after a successful open action so
  native visual focus agrees with pane ownership.

Do not change the app-wide focus coordinator. The mismatch is caused by the
Files-specific native field retaining first-responder status after dispatch,
while pane ownership already transitions correctly.

## Search Result Eligibility

Visible search results contain only non-container records. Directories and
packages are excluded before search-selection reconciliation and result-count
presentation, so keyboard selection, empty-state rendering, and limited-result
labels operate on actionable rows only.

The index and stored records remain unchanged. Filtering is a Files-panel
presentation policy rather than an indexing or query-policy change.

## Primary Activation

Mouse activation and Return use the same primary-action resolver.

When the Files root's source pane has an available nvim context, the primary
action is `tool.nvim.open_file` in `current_window` mode with the search result's
absolute path and the source pane's explicit `pane_id`.

Otherwise, the primary action is `file_preview.open` with `path` and
`root_path`.

The search field resigns native first-responder status only after a successful
primary open. The query, results, and selected search-result ID remain intact.
Failed or unavailable opens retain search focus and preserve feedback behavior.

## Context Menu

Every search file row exposes the normal file-row menu:

1. Open Preview.
2. Open in nvim submenu when nvim is available:
   - Current Window.
   - Vertical Split.
   - Horizontal Split.
3. Copy Path.
4. Copy Relative Path.
5. Reveal in Finder.
6. Open Externally.
7. Refresh.

Search-row actions reuse existing action IDs and payload contracts. Nvim actions
explicitly target the Files root source pane. Successful Preview or nvim opens
resign search-field focus; copy, reveal, external-open, and refresh actions do
not change search focus.

## Focus Handoff

The AppKit-backed Files search field accepts a monotonically increasing blur
request token. After a successful open dispatch, the Files panel increments the
token. On the next representable update, the field resigns the current field
editor through its owning window.

This preserves ordinary text editing and avoids reaching into global window
state. It also avoids changing pane-focus coordination that already selects and
claims the created Preview pane correctly.

## Boundaries

- No app-wide focus coordinator changes.
- No search-index, storage, watcher, ranking, or persistence changes.
- No folder actions or directory navigation from indexed search.
- No search-query clearing after activation.
- No new action IDs.
- No changes to normal non-search file rows.

## Verification

Automated coverage should prove:

- visible search rows exclude directories and packages;
- selection and result counts operate on the filtered file-only rows;
- mouse and Return resolve to nvim current-window when the source pane has nvim;
- Preview remains the fallback without nvim;
- all search-row context-menu requests have the normal file-row payloads;
- successful open dispatch requests a native field blur;
- failed open dispatch preserves field focus;
- the created Preview pane remains selected and keyboard-owned;
- existing Files search keyboard, palette file actions, and normal file-row
  behavior remain intact.

Manual acceptance remains user-owned:

- confirm the search field loses visual focus after opening Preview;
- confirm nvim-backed search-result activation opens the file in nvim;
- confirm no folders appear in indexed search results;
- confirm the search-row context menu matches normal file rows.
