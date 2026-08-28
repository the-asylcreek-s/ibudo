# Composer.04 source comment spike findings

## Status

The spike is complete. It confirmed that Ibudo can create, display, edit, and delete unsent comments attached to one source line or an inclusive source range.

The proven interaction is suitable for `composer.04`. The spike itself is not the catalog implementation because it uses transient state and does not integrate with the real composer draft lifecycle.

## What we learned

### Comment entry belongs in the source preview

The editor works best as a pane-local overlay near the selected code. A modal would hide the source context and slow down consecutive comments.

The verified interaction is:

- Hover a source line to reveal `+` in the gutter.
- Click the gutter to target one logical line.
- Drag through the gutter to target an inclusive logical range.
- Release to open the comment editor beneath the final selected line.
- Use `Command-Return` to add the comment.
- Use `Escape` or Cancel to close without adding.

The editor shows the file, selected range, a short source excerpt, and a multiline input. Dragging inside the source text remains normal text selection.

### Unsent comments need markers in each file

A user scanning a file needs to see where comments already exist without opening the composer.

The spike verified two gutter markers:

- A dot marks a single commented line.
- A vertical rail marks a multiline range.

Markers update immediately when comments are added or deleted. They scroll with the existing line-number gutter and remain aligned when source wrapping is enabled.

### The composer should summarize comments, not repeat them

One chip per comment made the composer noisy and repeated details already visible in the source preview. The refined interaction uses one `N comments` pill for the active workspace-tab draft.

Hovering or clicking the pill opens a summary above it. Each row shows:

- the repository-relative file path;
- `R` and the logical line or range;
- the user's comment text.

The summary is read-only. Editing and deleting an individual comment belongs in the file preview where the user can see the referenced code. Clicking a dot or rail opens a pane-local management panel for the comments attached to that line. The panel provides edit and delete actions. The pill's hover state still exposes a control that removes all source comments from the draft.

The catalog calls these items "chips." For the full implementation, a chip should remain a composer-owned context item in the draft model. The composer may represent several source-comment chips with one aggregate pill.

## Proven technical approach

### Keep source geometry at the AppKit boundary

`FilePreviewTextHost` already owns the `NSTextView`, TextKit layout, scrolling, and line-number gutter. Extending that boundary was enough to support comment selection without adding another source renderer.

The gutter maps pointer positions to logical lines by inspecting TextKit line fragments. Wrapped visual rows resolve to the same logical source line. This prevents wrapped text from producing incorrect ranges.

Comment dragging starts only in a narrow gutter region. It does not compete with `NSTextView` selection.

The AppKit boundary should continue to emit a small payload containing:

- inclusive one-based start and end lines;
- the vertical anchor for the editor.

SwiftUI should continue to own the comment editor, marker management panel, and composer summary.

### Comments belong to the composer draft

The spike's transient store scopes comments by workspace-tab ID. The source preview queries that state by path to draw markers. The composer reads all comments for the active tab to build its count and summary.

This proved the required ownership direction. The file preview must observe composer draft items. It must not own a separate copy of comment state.

### Focus transfer must be explicit

The comment editor must request first responder after it appears. After Add or Cancel, the source text view must explicitly regain focus. SwiftUI view updates did not make that keyboard flow reliable on their own.

### Hover cannot be the only access path

The hover card works for pointer use, but the summary must also open by clicking the pill. The production version needs keyboard focus, activation, and accessibility actions for the same operations.

The full task can reuse the proven interaction and geometry approach. It should replace the transient spike state with composer-owned draft state.

## Details that cost time to discover

- A `ScrollView` inside the composer overlay needs an explicit height. A maximum height alone allowed the summary to collapse.
- The pill and summary need a short hover-dismissal delay. Without it, the summary closes while the pointer crosses the gap between them.
- The line-number gutter needs enough width for the marker, `+`, and line number. The original width could not fit all three cleanly.
- Marker clicks and new-comment clicks need separate gutter hit regions. The marker target must be wider than the drawn dot or rail, while `+` starts a new selection farther to the right.
- Markers must use logical line numbers. Drawing from visual fragment indices breaks wrapped lines.
- Changing the active source path must cancel an open comment editor. Otherwise a draft can be saved against the wrong file.
- Comment text should be trimmed and empty additions or updates rejected at the mutation boundary.
- The absolute local path belongs in the model. Repository-relative paths are display values and should be derived.
- Source excerpts are useful in the entry editor. Repeating them in the composer summary wastes space.

## Mapping to the catalog contract

`composer.04` requires local file selections to create ephemeral composer context items. Each item stores a local path, line range, selected text where useful, and user comment text. Items belong to the active draft, follow restore rules, and clear on send or discard.

The spike confirmed:

- local source lines can create single-line and multiline items;
- the item can carry path, range, excerpt, and comment text;
- several items can coexist in one workspace-tab draft;
- edits and deletions can update the source preview and composer together;
- remote file support can remain excluded.

The full implementation still needs:

- integration with the composer draft model delivered by `composer.03`;
- persistence and restoration under the existing storage rules;
- clearing items after send or discard;
- outgoing context serialization;
- selected-text capture with a defined size policy;
- production accessibility and keyboard navigation for the marker panel and composer summary;
- behavior for long paths, long comments, narrow composers, and large comment counts.

## Recommended production item shape

The real model needs, at minimum:

- a stable item ID;
- ownership through its containing workspace-tab draft;
- a normalized absolute local path;
- an inclusive one-based logical line range;
- the selected source text when useful;
- the user's comment text.

The composer draft should expose mutations for add, update, remove, remove all, send, discard, and restore. File previews should derive their gutter markers by querying the active draft for their path.

Line numbers alone satisfy the current catalog contract, but they become stale when a file changes. The full specification must decide whether comments remain literal snapshots or record a lightweight content identity that can warn when the source no longer matches. Automatic range rebasing was not explored.

## Unresolved product behavior

The spike did not decide:

- whether overlapping or adjacent ranges should merge visually;
- how duplicate comments on the same range should appear in the gutter;
- how markers behave when the same file is open in multiple panes;
- what click-away should do when the entry editor contains unsaved text;
- whether deleting all comments needs confirmation or undo;
- whether restored comments should warn when their source file changed.

These are specification decisions. They do not require another feasibility spike unless the chosen behavior changes the source anchor model.

## Verification evidence

We exercised the completed spike in `IbudoDebug` with a local source file. The live run confirmed:

- single-line creation;
- multiline gutter dragging;
- persistent dot and rail markers;
- multiple comments in one active draft;
- the aggregate composer pill and expanded summary;
- repository-relative path display;
- source-marker edit, cancel, save, individual delete, and composer-level bulk delete;
- normal source-text selection.

The debug app built successfully. SwiftLint reported no serious `file_length` violations, and `git diff --check` passed. Automated tests were intentionally omitted because the work was a feasibility spike.
