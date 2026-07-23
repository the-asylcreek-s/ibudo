# Changes Pane Rendering Policy Design

Date: 2026-07-21

## Goal

Keep the Changes pane understandable as the changed-file count grows without
duplicating highlighting policy already owned by Pierre CodeView.

The pane keeps its existing visual design. This work changes contracts,
selection, and which diff items are presented; it does not change CSS.

## Decisions

### Source modes

The Changes pane supports exactly two source modes:

- Unstaged, which is the default for new panes.
- Staged.

Combined mode is removed from native contracts, Git acquisition, bridge
schemas, the source picker, fixtures, and tests. No compatibility or migration
path is retained. A persisted pane containing the removed value may fail to
restore, enter the existing degraded path, and be closed by the user.

### Presentation threshold

The file rail row count is the authoritative changed-file count.

- With 20 files or fewer, the diff surface presents every file accordion.
- With 21 files or more, the diff surface presents only the selected file's
  accordion and opens the Files panel by default.

Every accordion starts collapsed. The threshold is independent of source byte
count, line count, generated-file detection, and other content properties.

When focused-file presentation begins, selection resolves in this order:

1. The pane's current selected repository-relative path when it is still in the
   file rail.
2. The first path in the file rail's existing order.

Selecting a file in the Files panel immediately replaces the presented
accordion. Selection continues through the existing typed
`selectFile` intent so Swift remains authoritative for persisted pane context.
The Files panel may be hidden again after its initial automatic opening.

### Rendering safety

The diff contract no longer classifies content as normal or large. Soft
thresholds for normal source bytes, file count, line count, and maximum line
length are removed.

The highlighting byte budget is removed from Swift and web contracts. Ibudo
does not disable or downgrade CodeView highlighting based on aggregate source
bytes; CodeView owns its highlighting scheduling and optimization.

Hard safety limits remain for:

- total retained source bytes;
- total file count;
- total line count;
- maximum single-line bytes;
- encoded native-to-WebKit document size;
- encoded bridge batch size and items per batch; and
- bounded fallback content.

Content within those hard limits remains structurally renderable. Content that
exceeds a hard limit, is binary, cannot be parsed safely, or cannot fit a safe
transport fragment uses the existing bounded fallback behavior. Generated and
deletion-heavy content receives no special size classification.

## Architecture

Swift remains authoritative for repository identity, source mode, Git
acquisition, safety bounds, file-rail rows, selected path, persistence, action
eligibility, and lifecycle. The WebKit renderer remains presentation-only.

The structured bridge continues to deliver the complete bounded document in
ordered, acknowledged batches. The renderer retains the normalized source
model for selection, copy, find, and file switching, but passes only the files
selected by the presentation policy to Pierre CodeView.

Focused-file presentation is a Changes-pane rule. Reusable renderer documents
without a Changes-pane projection retain the existing multi-file behavior.

No CSS selectors, declarations, generated styles, layout measurements, or
visual tokens are changed.

## State And Lifecycle

- A new Changes pane starts in Unstaged mode.
- A new document starts with all file accordions collapsed.
- At 21 or more files, a new pane is initialized with a visible file rail.
- A later explicit Hide files action is respected and is not immediately
  overridden.
- Refresh, Staged/Unstaged switching, stale content, retry, and file actions
  retain the selected path when it remains valid and otherwise fall back to the
  first rail path.
- Cancellation, generation replacement, and release continue to clear obsolete
  renderer work and retained state.

## Error And Fallback Behavior

- Removed Combined values are unsupported and may use the existing restore
  degradation path.
- Hard safety-limit violations remain explicit bounded fallbacks rather than
  partial structured diffs presented as complete.
- Binary and malformed content remains metadata-only or bounded plain text.
- Failure to select the requested path falls back to the first valid rail path;
  an empty rail presents the existing empty state.
- Renderer or worker failure preserves the existing degraded presentation.

## Verification

Automated coverage must prove:

- native and web source-mode contracts accept only Unstaged and Staged;
- new Changes panes default to Unstaged;
- removed Combined payloads are rejected rather than migrated;
- render-policy payloads contain only hard safety limits and fallback length;
- no highlighting budget or normal/large classification remains;
- 20 file-rail rows present all collapsed accordions;
- 21 file-rail rows present only the selected collapsed accordion;
- an invalid or absent selection falls back to the first rail path;
- selecting another file swaps the presented accordion;
- the Files panel automatically opens once in focused-file presentation and
  can subsequently be hidden; and
- reusable non-Changes renderer documents preserve multi-file presentation.

Computer Use checkpoints must confirm in the real debug app that:

- the source picker contains only Unstaged and Staged;
- a small Changes pane still shows all collapsed file accordions; and
- a Changes pane above the threshold opens the Files panel and shows only the
  selected file accordion, which changes when another rail file is selected.

## Exclusions

- CSS or visual redesign.
- Pagination, continuation tokens, or Load more controls.
- New highlighting queues, caches, or scheduling.
- Changes to hard safety-limit values.
- Combined-mode migration or backward compatibility.
- Watcher coordination, split diffs, discard, or downstream Git workflows.

## Acceptance

The work is complete when the Changes pane exposes only Unstaged and Staged,
uses focused-file presentation above 20 file-rail rows, delegates highlighting
optimization to CodeView, retains hard bounded fallbacks, passes focused and
aggregate verification, and matches the specified behavior in the debug app
without any CSS changes.
