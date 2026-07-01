# file-preview.02 Completion Evidence

Date: 2026-07-01

Implemented `file-preview.02: Local File Preview Pane` as a pane-hosted,
read-only local file preview workflow.

## Scope Completed

- Added the user-facing `Open Local File Preview...` route that obtains a local
  path with `NSOpenPanel` and dispatches `file_preview.open(path:)`.
- Added `file_preview.*` and `file_tree.open_preview` action descriptors and
  handlers so preview creation, refresh, copy path, reveal, and open externally
  run through the action registry and dispatcher.
- Added durable local preview pane context for path, source, mode, scroll,
  selection, zoom, pan, metadata, and load identity without persisting file
  contents or native preview sessions.
- Added create-or-focus behavior for local preview panes so opening the same
  path focuses the existing pane instead of duplicating it.
- Added local file resolution, bounded reads, metadata loading, stale-result
  protection, runtime cleanup, and restored preview startup loading.
- Added explicit states for loading, stale, missing, unreadable, directory,
  binary, oversized, unsupported, failed, and truncated text previews.
- Added read-only text preview rendering with selectable text, line numbers,
  horizontal and vertical scrolling, and bounded large-file behavior.
- Added a text preview Wrap toggle that keeps no-wrap as the default, disables
  horizontal scrolling in wrap mode, and uses TextKit line fragments so wrapped
  continuation rows do not repeat logical line numbers.
- Added icon-only preview actions with reusable app-shell icon button controls,
  hover tooltips, and accessibility labels. The text Wrap icon uses
  `text.alignleft`; path actions use `doc.on.doc`, `folder`,
  `arrow.up.right.square`, and `arrow.clockwise`.
- Added image preview rendering with fit, actual-size, zoom, pan, and reset
  controls.
- Added native preview hosting with Quick Look for supported document/media
  types and explicit fallback states when native rendering is unavailable.
- Added Quick Look candidate routing for common video file extensions, including
  `mov`, `mp4`, `m4v`, and `mkv`, with the MKV playback limitation recorded
  below.
- Added session snapshot and restore support for local preview panes while
  keeping `.filePreview` non-terminal-like.
- Added runtime/app-shell wiring so preview panes render real preview content
  instead of the previous non-terminal placeholder.
- Added Bonsplit focus bridging for AppKit-backed preview interactions so
  clicking text, PDF, document, and other native preview surfaces moves pane
  focus to the preview pane instead of leaving the terminal pane visually
  focused.

## Catalog Criteria

| Criterion | Evidence |
| --- | --- |
| Preview pane opens for a local file path. | `Open Local File Preview...`, `file_preview.open(path:)`, and `file_tree.open_preview` create or focus `.filePreview` panes with captured local path context. |
| Preview pane does not retarget when terminal focus changes. | Preview context is stored on the pane record and `.filePreview` remains non-terminal-like, so terminal focus and cwd changes do not retarget preview content. |
| Missing, binary, and oversized files show explicit states. | The resolver, loader, runtime model, and pane view expose explicit unavailable, unsupported, oversized, failed, and truncated states. |
| Preview actions dispatch through the action registry. | Copy path, reveal, open externally, refresh, chooser-open, and direct open are registered actions handled through `ActionDispatcher`. |

## User UI Evidence

The final behavior was accepted through user-owned UI verification in the
implementation thread:

- Native document previews were first shown as unavailable, then fixed; the user
  confirmed native/document previews worked afterward.
- Large and text-like files exposed rendering hangs, blank rows, horizontal
  drift, excess left padding, and line-number/title-row bleed. The final text
  path was accepted after the user confirmed it looked good.
- Image zoom originally let the image cover its controls and then caused the
  pane to behave as if rendering continuously after zoom-in. The final image
  geometry and zoom behavior were accepted in UI testing.
- AppKit-backed previews originally stole first responder without moving pane
  focus, leaving the terminal red focus border visible. The Bonsplit focus
  bridge was accepted after the user confirmed it worked in practice.
- Video routing was validated for Quick Look-supported video formats. MKV was
  separately proven to render only a file icon, not playable video, and is not
  counted as completed playback scope.
- Text wrapping was added after research into AppKit, Zed, and STTextView. The
  user accepted the final UI behavior with the Wrap control in the preview
  header.
- Preview pane actions were converted from text buttons to SF Symbol icon
  buttons with hover help. The user selected `text.alignleft` for Wrap and
  accepted the final icon-only toolbar behavior.

No screenshot or recording artifacts are committed; the evidence is the user's
runtime verification in the implementation thread.

## Verification

Implementation verification covered both pure contracts and app/runtime paths:

```sh
just swiftpm-test
just unit-test
just component-test
git diff --check
```

Recorded results for the main preview implementation:

- `just swiftpm-test`: 741 tests passed.
- `just unit-test`: 187 tests passed.
- `just component-test`: 515 tests passed, 2 skipped.
- `git diff --check`: clean.

The Bonsplit AppKit focus bridge was separately checked with:

```sh
swift build
git diff --check
```

Recorded result:

- `swift build` in `vendor/bonsplit`: passed.
- `git diff --check`: clean.

Follow-up verification after the initial implementation:

- Video Quick Look policy coverage: `swift test --filter IbudoCoreSwiftPMTests`
  passed, covering 87 tests.
- Text wrapping: focused `FilePreviewPaneViewTests` passed during the
  implementation pass with 18 tests and 0 failures; later reviewer findings for
  empty text and wrapped continuation rows were fixed with focused test coverage.
- Icon action controls: scoped whitespace checks passed for the reusable icon
  component and file preview toolbar usage.
- High-reasoning review of text wrapping found no P1/P2 issues after the
  follow-up fixes.

Later Swift/Xcode commands could not be rerun with non-interactive sudo in this
session because `sudo -n` required a password.

## Shipped Commits

- `aea41ed feat(file-preview): add local preview panes`
- `3da3f3f fix(bonsplit): focus panes from appkit interactions`
- `34e903f feat(file-preview): add video quick look candidates`
- `09d2f41 feat(file-preview): add text line wrapping`
- `1d3bee2 feat(file-preview): use icon preview actions`

## Evidence Map

- Design: `docs/specs/2026-07-01-ibudo-file-preview-02-design.md`.
- Plan: `docs/plans/2026-07-01-ibudo-file-preview-02.md`.
- Core contracts and policy: `IbudoCore/FilePreview/`.
- Action descriptors and handlers: `IbudoCommands/FilePreview/`.
- Runtime loading and adapters: `Ibudo/FilePreview/`.
- App shell rendering: `IbudoAppShell/FilePreview/`.
- Reusable app-shell icon controls: `IbudoAppShell/AppChrome/IconActionButton.swift`.
- Pane/runtime/session wiring: `Ibudo/`, `IbudoPaneRuntime/`, and
  `IbudoAppShell/AppChrome/`.
- AppKit focus bridge: `vendor/bonsplit/Sources/Bonsplit/Internal/Views/PaneContainerView.swift`.
- SwiftPM and Xcode coverage: `SwiftPMTests/` and `IbudoTests/`.

## MKV Anecdote

The MKV experiment was useful because it showed the practical boundary of Quick
Look. Adding `.mkv` to native-preview candidate routing let the pane hand the
file to Quick Look, but the UI evidence showed only a VLC-styled MKV file icon,
not playback. Having VLC installed locally did not make Quick Look play the file
inside Ibudo.

The follow-up should not be a Quick Look plugin inside `file-preview.02`. A
modern Quick Look extension would still need its own decoder/player surface and
would add system-wide extension packaging complexity. The cleaner path is:

- Treat MKV as unsupported in-pane for now, with open externally as the honest
  fallback.
- If in-pane MKV playback becomes a product requirement, create a separate media
  preview task that evaluates `libmpv` or `VLCKit`, including packaging,
  licensing, controls, lifecycle, and focus behavior.

## Deferred Scope

- Files sidebar/tree browsing remains `file-preview.03`.
- File watching and automatic refresh remain `file-preview.04`.
- Local file index/search remains `file-preview.05`.
- Remote file preview remains `file-preview.06`, with SSH prerequisites in
  `ssh.03` and `ssh.04`.
- Composer file-preview selection chips remain `composer.04`.
- Terminal/nvim file routing remains `terminal-context.04`.
- Editing, save, rename, delete, move, formatting, diagnostics, diff rendering,
  Git status computation, and conflict resolution remain out of scope.
- Full MKV playback remains a future media-preview task.
