# Ibudo Composer 04 Design

Date: 2026-08-26

Task: `composer.04: File Preview Selection Chips`

## Brainstorm result

No user-facing clarification is needed before writing this specification.

The catalog, completed composer and file-preview work, agreed composer
architecture, current source, the source-comment spike, local references, and
primary terminal documentation settle the task-level decisions:

- Add ephemeral source comments from one local file-preview line or an inclusive
  local line range.
- Keep each source comment as a structured item in the active workspace-tab
  composer draft. File previews derive markers from that draft and never own a
  second copy.
- Reuse the spike's gutter selection, pane-local editor, source markers, and one
  aggregate composer pill.
- Serialize comments through the existing single composer output boundary under
  the agreed `Comments:` section. Do not convert them into shell comments.
- Clear body and source comments together after a matching successful send or
  explicit composer clear. Preserve both after unavailable or failed delivery.
- Keep comments session-only. Normal restart restore, crash recovery, remote
  files, diff comments, source rebasing, and durable annotations remain outside
  this task.

The spike's remaining interaction questions do not require broader product
direction. This specification chooses the smallest consistent rules: source
comments remain independent even when ranges overlap, every pane showing the
same local file derives the same tab-owned markers, click-away cancels unsaved
popover edits, bulk removal is immediate, and source ranges remain
literal snapshots without automatic rebasing or stale-source warnings.

## Inputs reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `composer.04`, its direct
  dependencies, exit criteria, and downstream tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for current completion state.
- `docs/spikes/2026-08-26-composer-04-source-comment-spike.md` for the exercised
  interaction, AppKit geometry, focus findings, and unresolved edge cases.
- `docs/architecture-decisions/10-composer-and-paste-targeting-architecture.md`
  and `17-composer-and-bottom-drawer-architecture.md` for draft ownership,
  structured output, delivery, and successful-send behavior.
- `docs/specs/2026-06-02-ibudo-storage-and-restore-contract-design.md` and
  `docs/architecture-decisions/03-persistence-and-restore-model.md` for the
  session-only composer boundary.
- Completed `composer.01`, `.02`, `.03`, `file-preview.02`, `file-preview.03`,
  and `file-preview.04` designs, plans, and completion evidence.
- Current composer contracts, workspace-tab store, send handlers, drawer,
  local-file contracts, file-preview runtime, `NSTextView` host, gutter, and
  focused tests.
- Local references under
  `/Users/asyl/Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`. Zed and
  T3 Code supplied relevant typed-provenance and serialization lessons; Ghostty
  and Macterm confirmed that terminal paste remains a separate safety boundary.
- Primary documentation for
  [POSIX shell comments](https://pubs.opengroup.org/onlinepubs/9799919799/utilities/V3_chap02.html),
  [zsh interactive comments](https://zsh.sourceforge.io/Doc/Release/Options.html),
  [Bash Readline paste](https://www.gnu.org/s/bash/manual/html_node/Commands-For-Text.html),
  and [xterm bracketed paste](https://www.invisible-island.net/xterm/ctlseqs/ctlseqs.html).

## Catalog boundary

`composer.04` owns local source-comment items created from text file previews.
It establishes the composer draft and source-preview seams that downstream diff
and remote comment tasks can reuse without implementing either downstream task.

Included:

- Single-line and inclusive multiline comment selection in local text source
  previews.
- Composer-owned source-comment contracts, validation, serialization, and
  workspace-tab mutations.
- Source-preview entry, markers, editing, individual deletion, and focus flow.
- One aggregate composer comment pill, comment summary, and remove-all control.
- Exact send/discard lifecycle integration.
- Session-only ownership and normal-restart exclusion.
- Production keyboard, accessibility, layout, and focused verification.

Excluded:

- Remote file previews or remote provenance; `composer.06` owns them.
- Diff selections, diff renderer changes, side identity, or diff comments;
  `composer.05` owns them.
- GitHub comments, PR review comments, code-review threads, or persistent repo
  annotations.
- Image attachments, rendered composer preview, Copy Output, send history,
  target selection, or broader composer redesign.
- Rendered-Markdown comment selection. Markdown comments are created and shown
  in source mode only.
- Image, Quick Look, metadata, binary, directory, or unavailable preview
  comments.
- Normal-restart persistence, crash recovery, a composer storage schema, or
  recall reconstruction.
- Source-content hashing, watcher-driven stale detection, line rebasing,
  automatic range merging, or comment migration after file moves.
- New shell-comment syntax, target-specific output formats, or a recipient
  protocol for shells and terminal applications.
- New terminal paste encoding or control-byte handling.
- Source editor behavior. The preview remains read-only source with normal text
  selection.

## Route through completed work

- `composer.01` remains authoritative for one composer draft per workspace tab.
- `composer.02` remains authoritative for drawer presentation, terminal-like
  target resolution, exact paste delivery, and successful-send focus behavior.
- The accepted `composer.03` closeout remains authoritative for composer-focused
  snippet insertion. Appending a snippet changes body text only and preserves
  source comments.
- `file-preview.02` supplies normalized `LocalFileLocation`, bounded local text
  loading, source presentation, and the existing `NSTextView` host.
- `file-preview.03` supplies local file-tree-to-preview routing and matching
  preview-pane focus/open behavior.
- `file-preview.04` may refresh displayed content, but it does not mutate or
  rebase source-comment ranges.
- `WorkspaceTabStore` remains the mutation owner. Composer body and comment edits
  do not become durable session mutations.
- `TerminalRuntimeRegistry.pasteText` remains the delivery boundary. Composer
  serialization supplies text; terminal runtime code owns paste safety.
- Existing action routing, activity recording, and runtime traces remain the
  send observability path. Draft edit content never enters those records.

Both direct catalog dependencies are complete:

| Dependency | Status | Reused authority |
| --- | --- | --- |
| `composer.03` | Complete | Active composer context and body insertion behavior. |
| `file-preview.03` | Complete | Local file tree, preview routing, and pane lifecycle. |

This task unblocks `composer.05` and `composer.06` but does not pre-implement
their provenance models.

## Decision

Extend the existing workspace-tab composer draft with typed local source
comments and project them into both the composer drawer and local source
previews:

```text
WorkspaceTabRecord
  ComposerTabState
    ComposerDraft
      bodyText
      sourceComments[]

local text preview for tab + normalized local path
  -> filter active draft sourceComments by path
  -> gutter markers and pane-local editor/management panel

composer drawer for tab
  -> aggregate comment count and comment summary
  -> ComposerDraft.renderableText
  -> existing terminal-like paste delivery
```

The source preview emits selection intent and consumes draft projections. It
does not store comments in `FilePreviewRuntimeModel`, pane context, preview
selection state, or a separate observable store.

Draft edits use typed store/runtime closures, like existing body editing. Do not
place comment text or selected source in generic `ActionRequest` payloads.
Existing registered `composer.send` and `composer.clear` actions remain the
public send and discard paths.

## Source comment contract

Add pure `IbudoCore` values equivalent to:

```text
ComposerSourceCommentID
  stable opaque value

ComposerSourceLineRange
  startLine
  endLine

ComposerSourceComment
  id
  location
  lineRange
  selectedText
  selectedTextWasTruncated
  commentText
```

Contract rules:

- `location` is a validated `LocalFileLocation`. Its `path` is a normalized
  absolute local path and is the item identity authority.
- `rootPath` is optional display context. Repository/root-relative labels are
  derived when that trusted root contains the path; otherwise UI falls back to
  the normalized absolute path. Do not add Git repository resolution solely for
  label formatting.
- Lines are one-based, logical, and inclusive. Both lines must be positive and
  `startLine <= endLine`.
- `id` is stable for the lifetime of the item. Editing text does not replace the
  ID or reorder the item.
- `commentText` is trimmed at the mutation boundary. Empty or whitespace-only
  additions and updates are rejected.
- Internal comment line breaks are preserved. The text is opaque user content,
  not Markdown, XML, a shell fragment, or an action payload.
- `selectedText` is the creation-time text for the selected logical range as
  currently displayed by the bounded preview. It supports entry context and
  future inspection; it is not serialized into outgoing composer text.
- Captured selected text is bounded to 64 KiB of valid UTF-8 per item. A larger
  selection stores a valid prefix and sets `selectedTextWasTruncated`. The entry
  UI visibly marks a truncated excerpt.
- No pane ID, workspace ID, repository ID, file-content hash, modification time,
  remote identity, diff side, or durable storage identity is added.

`ComposerDraft` becomes:

```text
ComposerDraft
  bodyText
  sourceComments[]
```

Its derived behavior changes as follows:

- `hasAuthorContent` is true when body text has non-whitespace content or at
  least one valid source comment exists.
- `renderableText` returns the exact outgoing structured text.
- `renderableBodyText` may remain as a body-only compatibility helper while
  callers migrate, but send must use `renderableText`.
- An empty body with one or more comments is sendable.
- Body updates preserve source comments.
- Source-comment edits preserve body text and composer presentation.

The array preserves creation order. Duplicate comments on the same range and
overlapping or adjacent ranges remain separate items.

## Workspace-tab mutations

Add typed `WorkspaceTabStore` mutations for:

```text
add source comment
update source comment text by ID
remove source comment by ID
remove all source comments
clear whole composer draft
clear whole composer draft when it still matches a submitted snapshot
```

Mutations always require an explicit workspace-tab ID. Expected results include
updated, tab not found, comment not found, and invalid comment.

Rules:

- Adding creates one item in the specified tab only.
- Updating changes `commentText` only. Path, range, selected snapshot, and ID are
  immutable.
- Removing one item does not affect body text or other comments.
- Remove All Comments preserves body text and presentation.
- `composer.clear` becomes the explicit whole-draft discard: it clears body text
  and all source comments while preserving presentation and target state.
- Routine mutations clear stale composer send errors, matching body editing.
- Switching tabs or workspaces reveals the selected tab's independent comments.
- Closing a tab discards its in-memory comments with the rest of its runtime
  draft state.

Do not persist source comments through normal session snapshots. The catalog's
restore criterion routes through the existing storage rule: drafts and comment
chips survive tab switching and hide/show during the running session and are
cleared on normal app quit. Crash-only restore remains future work.

## Source preview interaction

Updated by the user-approved [September popover spike](../spikes/2026-09-05-composer-comment-popover.md).

Use the interaction proven by the spike:

1. Hover a logical source line to reveal `+` in the gutter.
2. Click the add region to select one logical line.
3. Drag within the add region to select an inclusive logical range.
4. Release to open a native popover anchored beside the final selected line.
5. Show `Lx` or `Lx-Ly` and a multiline comment input. Omit the filename and
   source excerpt; size the popover to its content with compact actions.
6. `Command-Return` adds the trimmed comment.
7. Escape or Cancel closes without adding.
8. After Add, Escape, or Cancel, explicitly return first responder to the source
   text view when that preview is still current.

Gutter pointer interaction is the only way to select a new comment range and
open its entry editor. Do not expose a keyboard command or accessibility action
that initiates comment creation.

Changing the pane's source location while an entry or management panel is open
cancels that transient UI before the new source appears. A callback must carry
the selected tab ID and `LocalFileLocation`; a stale callback must not create an
item for the replacement file.

Click-away dismisses the popover and discards unsaved text without committing.
It must not steal focus from the interaction that dismissed it. Add, Save,
Delete, Cancel, and Escape restore focus to the current source preview.

Source-text dragging remains native `NSTextView` selection. Comment selection
starts only inside the dedicated gutter add region and must not alter the
existing file-preview selection or Copy Selection behavior.

Comment creation is available only while a complete or truncated local text
preview is shown in source mode. Selection is limited to lines currently loaded
and displayed; a truncated preview never reads additional file content to build
a comment.

## Gutter geometry and markers

Keep TextKit geometry in `FilePreviewTextHost` and
`FilePreviewLineNumberGutterView`:

- Map pointer positions and visible fragments to one-based logical source lines.
- Wrapped visual fragments of one source line resolve to the same logical line.
- Emit only the inclusive logical range and a vertical editor anchor to SwiftUI.
- Widen the gutter enough for separate marker, add, and line-number regions.
- Give marker targets a larger hit region than the drawn dot or rail.
- Keep marker and add hit regions non-overlapping.
- Recompute markers when draft projection, source path, content layout, wrap
  mode, or scroll position changes.

Marker presentation:

- A dot marks a line covered by one or more single-line comments.
- A rail marks lines covered by one or more multiline comments.
- Overlapping and adjacent items may share drawn coverage, but never merge in
  the model.
- Activating a marker opens the same popover editor with the first matching
  comment already editable. There is no intermediate Edit button or heading.
- Previous/Next controls expose each independent overlapping or duplicate
  comment. Unsaved text or active IME composition disables switching.
- Delete removes the current item. Save, Delete, and Cancel close the popover.
- Markers update immediately after add, update, delete, remove-all, successful
  send, or explicit clear.
- Every source preview in the same workspace tab whose normalized absolute path
  matches the item derives the same marker set. Other tabs remain independent.

Stored ranges are literal snapshots. A later file refresh does not shift,
merge, hash, or warn about them. Markers are drawn only for stored lines that
exist in the current displayed source. The aggregate composer summary remains
the draft-level record when a source range is no longer visible.

## Composer presentation

Several source comments are represented by one aggregate pill rather than one
pill per item.

Pill rules:

- Show `1 comment` or `N comments` for the active workspace-tab draft.
- Place the pill with composer draft context without reducing the text editor to
  an unusable height in compact mode.
- Clicking or keyboard-activating the pill opens a summary above it.
- Hover may open the same summary, but is supplementary.
- Use the spike's short hover-dismissal delay so crossing the pill-to-summary
  gap does not close it.
- The summary has an explicit bounded height and scrolls when content exceeds
  that height.
- Each row shows a derived root-relative/absolute display path, `Lx` or
  `Lx-Ly`, and comment text. Source excerpts are omitted.
- Long paths and comments truncate visually without changing the stored value;
  accessibility exposes the complete label and comment.
- Each summary row can delete its exact comment without an open preview.
  Deleting one comment preserves body text and all other comments.
- A Remove All Comments control clears comments immediately without confirmation
  or undo and preserves body text.
- Existing Clear Composer remains the whole-draft discard and clears body plus
  comments.

Activating a summary row opens its file through existing file-preview routing
in the owning tab. Reuse an existing preview where the route supports it.
Opening the comment editor automatically is deferred; the user can activate
the marker. Navigation is not necessary to read or delete a comment.

## Post-entry keyboard and accessibility

Comment initiation remains pointer-only. Once an entry editor, marker panel, or
composer summary is open, hover cannot be the only operation path.

Required behavior:

- Once pointer interaction opens the editor, Add and Cancel are keyboard
  reachable.
- Marker management, edit, delete, pill activation, and remove-all are keyboard
  reachable.
- Marker accessibility labels include file display name and stored line/range;
  duplicate items remain individually named in the management panel.
- `Command-Return` adds or saves while the source-comment editor owns focus.
- Escape closes the top source-comment editor or management panel before any
  broader composer/pane behavior.
- IME marked text must not trigger Add or Save.
- Focus transfer is explicit at the AppKit boundary. SwiftUI state appearance
  alone is not accepted as proof of first-responder behavior.
- Normal source navigation, selection, Copy, Find, and scrolling remain usable.

## Outgoing serialization

The agreed composer `Comments:` format is authoritative. Do not use shell `#`
comments: interactive comment behavior differs across valid shells, including
zsh configurations, and comment syntax is not a universal terminal context
protocol.

Serialization is pure and deterministic:

```text
<body text exactly as authored>

Comments:
- /absolute/path/to/file.swift:L10-L14
  <comment line one>
  <comment line two>
```

Rules:

- Empty sections are omitted.
- With body and comments, append exactly `\n\nComments:\n` after the unchanged
  body, then serialize comments in creation order.
- With comments only, output begins with `Comments:` and has no leading blank
  line.
- A single line uses `:L10`; a range uses `:L10-L14`.
- Outgoing paths are normalized absolute local paths, matching the agreed
  composer architecture. Root-relative paths are presentation-only.
- Encode each original path character once: backslash becomes two backslash
  characters (`\\`), carriage return becomes `\r`, and line feed becomes `\n`.
  Do not escape the replacement backslashes again. Every item header therefore
  occupies one physical line.
- Trim outer comment whitespace once at mutation. During serialization, prefix
  every physical comment line, including internal blank lines, with two spaces.
- Do not serialize `selectedText`, truncation state, item ID, root path, pane ID,
  workspace identity, or file metadata.
- Treat path and comment values as opaque text. Do not interpolate XML tags,
  Markdown fences, shell quoting, or target-specific wrappers.
- The existing terminal runtime remains responsible for bracketed paste and
  control-byte safety. Composer code must not duplicate that encoding.

## Send and discard semantics

Evolve `ComposerSendSubmission` to snapshot the complete submitted draft and its
rendered output, not body text alone:

```text
ComposerSendSubmission
  workspaceTabID
  submittedDraft
  renderedText
  target
```

Send flow:

1. Read the selected tab's composer projection.
2. Require `draft.hasAuthorContent` and an available terminal-like target.
3. Snapshot the complete draft and compute `renderedText` once.
4. Deliver that exact rendered text through `TerminalRuntimeRegistry.pasteText`.
5. On success, clear body and comments only when the current draft still equals
   the submitted snapshot.
6. Keep the composer visible and restore existing target focus behavior.
7. On unavailable or failed delivery, preserve body and comments unchanged.

Comparing body text alone is insufficient: a comment can be added, edited, or
removed while delivery is in progress. A successful send must never clear a
newer draft mutation.

Successful matching send and `composer.clear` clear the whole draft. Remove All
Comments clears only comments. Hiding, expanding, compacting, tab switching,
snippet insertion, and target changes preserve comments.

## Module boundary

| Target | Responsibility |
| --- | --- |
| `IbudoCore` | Source-comment ID/range/item contracts, draft validation, author-content semantics, and pure outgoing serialization. |
| `IbudoPaneRuntime` | Workspace-tab ownership, projection, add/update/remove/remove-all/whole-draft mutations, full-snapshot conditional clear, and tab isolation. |
| `IbudoCommands` | Send availability and full-draft submission/clear semantics. Existing composer action IDs remain sufficient. |
| `IbudoAppShell` | Source gutter interaction, pane-local editor and management panel, aggregate composer pill/summary, keyboard flow, accessibility, and layout. No storage imports. |
| `Ibudo` | Supply tab-scoped draft projections and typed mutations to composer and file-preview surfaces; refresh shell state; deliver rendered text. |
| `IbudoTerminalRuntime` | No new contract. Continue owning terminal-safe paste behavior. |
| `IbudoStorage` | No schema or snapshot changes. Continue excluding composer draft content from normal restart restore. |

Do not add a separate source-comment runtime store, file-preview persistence
field, general attachment framework, or generic context-item abstraction solely
for possible future chip kinds.

## Error and edge behavior

| Case | Required behavior |
| --- | --- |
| Empty/whitespace comment | Reject add/update and keep editor open. |
| Invalid range or non-local path | Reject without mutating the draft. |
| Missing tab | Return tab-not-found; do not fall back to the selected tab. |
| Missing comment ID | Return comment-not-found; preserve current draft. |
| Source path changes with editor open | Cancel transient editor before showing replacement content. |
| Same file in multiple panes | All matching panes in the same tab derive identical markers. |
| Duplicate or overlapping ranges | Preserve independent items; popover navigation exposes every matching item. |
| File content changes | Keep literal range/snapshot; do not rebase or warn in `.04`. |
| Range no longer exists | Do not clamp it to a different line; omit nonexistent marker coverage and retain the item in composer summary. |
| Truncated source preview | Capture only displayed text and mark a capped excerpt when needed. |
| Long comment/path | Preserve data; bound and scroll/truncate presentation only. |
| Large comment count | Keep one aggregate pill and a bounded scrolling summary. |
| Failed/unavailable send | Preserve complete draft and surface existing send error. |
| Draft changes during send | Deliver the captured output but do not clear the newer draft after success. |
| Clear Composer | Immediately clear body and comments; no confirmation or undo. |
| Remove All Comments | Immediately clear comments only; no confirmation or undo. |

Routine comment edits create no Activity Events or content-bearing traces.
Composer send may record target kind, comment count, success/failure, and bounded
diagnostic codes. Never log body text, comment text, selected source, absolute
paths, clipboard contents, terminal output, or environment values.

## Testing

Keep pure contracts and reducers in SwiftPM. Use Xcode/component tests only for
AppKit geometry, SwiftUI/AppKit focus, runtime wiring, and app-host behavior.

Required pure coverage:

- Range validation and normalized local-path enforcement.
- Trimmed nonempty comment validation.
- 64 KiB selected-text capture and valid UTF-8 truncation state.
- Body-only, comments-only, and body-plus-comments author-content semantics.
- Exact deterministic serialization for single lines, ranges, multiline
  comments, internal blank lines, path escaping, ordering, and omitted sections.
- Per-tab add/update/remove/remove-all isolation.
- Duplicate and overlapping comments remain independent.
- Body edits and snippet append preserve comments.
- Whole-draft clear removes body and comments.
- Successful send clears only a fully matching submitted draft.
- A body or comment mutation during delivery prevents post-send clearing.
- Failed and unavailable delivery preserve the complete draft.
- Normal session snapshot projection excludes source comments.

Required AppKit/AppShell coverage:

- Gutter click selects one logical line.
- Forward and reverse gutter drags produce the same inclusive range.
- Wrapped fragments resolve to one logical line and keep markers aligned.
- Text-view dragging remains normal source selection.
- Marker and add hit regions do not conflict.
- Dot, rail, duplicate, overlapping, add, edit, delete, and remove-all projection
  changes appear immediately.
- Source replacement cancels an open editor and rejects stale callbacks.
- Editor first-responder acquisition and source focus restoration after
  Add/Cancel/Escape.
- IME marked text does not add or save.
- Pill click and keyboard activation expose the same summary as hover.
- Compact/expanded and narrow composer layouts remain usable with long paths,
  long comments, and enough rows to scroll.
- Accessibility labels/actions exist for manage, edit, delete, and remove-all
  paths without initiating comment creation.

Required runtime evidence:

- A local source comment created in one preview appears in that source preview's
  marker projection and in the selected tab's composer summary.
- Another workspace tab does not show or mutate those comments.
- Comments-only send pastes the exact `Comments:` payload.
- Body-plus-comments send pastes one exact structured payload without adding
  Return.
- Successful send clears matching body and comments; failure preserves both.
- Clear Composer removes body and comments; Remove All Comments preserves body.
- No comment/source content appears in activity or trace records.

Runtime UI verification is required because the task's highest-risk behavior is
pointer geometry, focus transfer, wrapping, hover timing, layout, and
accessibility. Exercise `IbudoDebug` with a real local source file and record:

- single-line and multiline creation;
- wrapped-source alignment;
- multiple, duplicate, and overlapping comments;
- edit, cancel, save, individual delete, remove-all, and whole-draft clear;
- source-preview marker projection and two workspace tabs;
- composer compact/expanded/narrow layouts and a scrolling large-count summary;
- keyboard operation after pointer-opened entry and VoiceOver operation for
  existing-comment management and composer controls;
- normal source selection and Copy Selection;
- exact successful-send and failed-send lifecycle.

Implementation verification must use repository `just` recipes, shared
DerivedData, serial Xcode execution, and `-enableCodeCoverage NO`. Any Swift
implementation must also pass:

```sh
swiftlint lint --no-cache --only-rule file_length
git diff --check
```

## Exit criteria mapping

| Catalog criterion | Design answer |
| --- | --- |
| Selected file lines can create a composer chip. | Local source gutter click/drag creates one typed tab-owned source comment through the pane-local editor. |
| Chip stores local path, line range, selected text where useful, and user comment text. | `ComposerSourceComment` stores normalized `LocalFileLocation`, an inclusive one-based range, a bounded selected-text snapshot, and trimmed multiline comment text. |
| Chips live in active draft and clear on send/discard. | `ComposerDraft.sourceComments` is workspace-tab owned; matching successful send and Clear Composer clear the whole draft. |
| Unsent draft restore behavior follows storage rules. | Source comments remain session-only, survive in-session tab/hide/show changes, and remain excluded from normal restart restore. |
| Remote file preview chips are excluded and owned by `composer.06`. | The item accepts only `LocalFileLocation`; no remote identity, RPC, or remote preview UI is added. |

## Acceptance evidence

`composer.04` is complete when evidence shows:

```text
One local source line or inclusive logical range creates a validated source comment.
The active workspace-tab draft is the only owner of source-comment state.
Matching source previews derive aligned, accessible markers without breaking text selection.
The composer exposes one aggregate, keyboard-accessible comment summary.
Send produces the exact agreed structured text and clears only a matching successful draft.
Clear/discard, failure, tab isolation, and session-only restore behavior match the contract.
Remote previews, diff comments, persistent annotations, and source rebasing remain absent.
```

The completion tracker should remain unchanged until implementation and the
required automated plus live UI evidence are complete.
