# Ibudo File Preview 02 Design

Date: 2026-07-01
Task: `file-preview.02: Local File Preview Pane`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The catalog, completed `file-preview.01` boundary, pane/context contract, pane
operations, command system, storage/restore docs, diagnostics docs, current code,
and local references answer the remaining questions. `file-preview.02` should add
local captured preview panes. It should not add the Files sidebar tree, watchers,
indexing, remote file reads, composer chips, nvim routing, Git status, or editing.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `file-preview.02`.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed
  `file-preview.01`, pane, command, workspace, terminal, SSH, diagnostics, and
  storage/restore work.
- `docs/specs/2026-06-30-ibudo-file-preview-01-design.md` and
  `docs/specs/2026-07-01-ibudo-file-preview-01-completion.md`.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md`.
- `docs/architecture-decisions/04-pane-content-lifecycle.md`,
  `05-command-and-action-registry.md`,
  `09-file-tree-and-file-preview-architecture.md`, and `23-testing-strategy.md`.
- Completed specs for `panes-layout.03`, `panes-layout.04`,
  `storage-restore.02`, and `storage-restore.03`.
- Current code around `PaneKind.filePreview`, `PaneContentRecord`,
  `PaneContentRenderer`, `ActionContextSnapshot`, `BuiltInActions`,
  `SessionPanePayloadV1`, `SessionRestorePlanner`, and
  `SessionPersistenceCoordinator`.
- Local references under
  `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`.

## Decision

Implement a local file preview pane as a captured, read-only pane content:

```text
file_tree.open_preview or file_preview.open
  -> validate local absolute file path
  -> focus existing matching local preview pane, or create one
  -> attach FilePreviewPaneContext to PaneContentRecord
  -> render through FilePreviewRuntimeModel
  -> load current file state with capped local reads
```

The preview pane captures one local file path at open time. It updates
`focusedPaneContentID` when focused, never updates
`lastFocusedTerminalLikePaneContentID`, and never retargets when terminal or SSH
focus changes.

Text/code and image previews are first-class in this task. PDF, audio, video,
and unknown document types use a narrow Quick Look/native-preview host where
practical; if that host cannot load the file, the pane shows metadata plus
`Open Externally` and `Reveal in Finder`. Binary, missing, unreadable, and
oversized files always show explicit states.

`.02` must include one minimal user-facing way to create a preview pane before
the Files sidebar/tree exists: `Open Local File Preview...` from the menu and/or
command palette. That route presents a native `NSOpenPanel`, starts in the last
local terminal-like cwd when available and otherwise the default cwd, and then
dispatches `file_preview.open(path:)` through `ActionDispatcher`. This is not
the Files sidebar/tree panel; `.03` remains responsible for tree browsing.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Captured local preview pane with resolver/loader/runtime seams | Selected | Satisfies the catalog, reuses pane operations, keeps file reads bounded, and leaves Files tree/remote/search work to later tasks. |
| Implement the Files sidebar tree first and open previews from it only | Rejected | `file-preview.03` owns the tree. `.02` can accept an explicit local path through actions and tests. |
| Treat preview as a generic placeholder pane plus external opener | Rejected | Would not satisfy pane-hosted preview or explicit state evidence. |
| Build an editor-like buffer model | Rejected | Contradicts the no-editor boundary. |

## Scope

Included:

- Add local file preview contracts for local `FileLocation` and
  `FilePreviewPaneContext`.
- Add a local preview resolver and loader with generation-checked async results.
- Add first-class read-only text/code preview with line numbers, text selection,
  copy selection, visible truncation state, and scroll preservation.
- Add first-class image preview with fit, actual-size, zoom, and pan state where
  practical.
- Add Quick Look/native document host for local PDF/audio/video/document previews
  where practical, with explicit unsupported fallback.
- Show explicit states for missing, unreadable, directory, binary, oversized,
  unsupported, loading, failed, and stale results.
- Add `file_preview.*` action descriptors and runtime handlers.
- Add an `Open Local File Preview...` command/menu/palette route that obtains a
  local file path through `NSOpenPanel` and dispatches `file_preview.open(path:)`
  through `ActionRegistry`/`ActionDispatcher`.
- Add `file_tree.open_preview` as an action-backed local-path entrypoint without
  adding the Files sidebar tree.
- Focus an existing matching local preview pane instead of duplicating it.
- Extend session payloads and restore planning for local `.filePreview` panes.
- Add diagnostics and Activity Events without recording file contents.

Excluded:

- Files sidebar/tree UI, lazy directory loading, tree selection, and tree filters.
- File watching and automatic refresh.
- File search/index records.
- Remote cwd tracking, SFTP/helper-backed reads, and remote file preview.
- tmux/nvim context detection or file routing.
- Composer chips from selected preview lines.
- Git status badges, diff rendering, Git-aware context actions, or repo scanning.
- Editing, save, format, rename, delete, move, conflict resolution, code
  intelligence, LSP state, symbol search, or inline diagnostics.
- Rich PDF/media chrome beyond a bounded native/Quick Look preview host.

## Module Boundary

| Target | Responsibility |
| --- | --- |
| `IbudoCore` | `FileLocation`, `LocalFileLocation`, `FilePreviewPaneContext`, preview mode, selection/scroll value types, detected type, load state, and read-limit policy values. |
| `IbudoPaneRuntime` | Store-level creation/focus helpers for `.filePreview` pane records and focus behavior. |
| `IbudoCommands` | `file_preview.*` and `file_tree.open_preview` descriptors, payload schemas, availability, and handler interfaces. |
| `IbudoAppShell` | File preview pane SwiftUI/AppKit host, text/image/document rendering, local feedback states, context-menu buttons, and failure display. |
| `Ibudo` | Runtime assembly, local filesystem service implementation, pane creation/focus handlers, session payload projection, restore planning, and persistence coordination. |
| `IbudoDiagnostics` | Existing trace and activity contracts; add event codes only where existing domains are insufficient. |

No new `IbudoServices` target is required for `.02`. Keep local filesystem read
services as narrow app-owned services for now, behind protocols so they can move
to a future services module without changing preview contracts.

## Context Model

Add local-only context now, while preserving the `file-preview.01` shape for
remote support later:

```text
LocalFileLocation
  absolutePath
  rootPath?

FilePreviewPaneContext
  location: local
  detectedType
  previewMode
  readLimit
  scrollPosition
  selection
  lastLoadedMetadata
  lastError
```

Rules:

- `absolutePath` must be absolute and normalized.
- `rootPath` is optional in `.02`; it is populated when a caller has a known
  source root and nil when the caller opens an explicit path.
- Paths are local filesystem paths only. Remote paths are rejected with an
  unavailable result.
- Directories do not open as file previews; they show an explicit directory state
  if a preview pane is already created from a stale or invalid restored context.
- The context persists path, selected mode, scroll position, selection range, and
  lightweight metadata only.
- The context never persists file contents, binary data, loaded image data,
  Quick Look sessions, read tasks, or external editor state.

`PaneContentRecord` should gain a `filePreviewContext` field rather than storing
preview data in a view model or overloading terminal context. `effectiveTitle`
for a file preview pane should default to the file basename.

## Open And Focus Rules

`.02` must expose this user-facing creation route:

```text
Open Local File Preview...
  -> native NSOpenPanel, files only
  -> initial directory = last local terminal-like cwd when available, else default cwd
  -> dispatch file_preview.open(path: selected_absolute_path)
```

The chooser route is only a local file picker and dispatcher bridge. It must not
create the Files sidebar/tree panel, directory browser state, tree selection, or
file-tree filters. If the user cancels the panel, no action dispatch or session
mutation occurs.

Actions may also open a local preview from:

- an explicit absolute local path payload
- a relative path plus a local root payload
- a future file tree selected item
- a future command palette file result
- a future terminal/nvim integration request

Only the first two are required in `.02`.

Open behavior:

1. Resolve the payload to a normalized local absolute path.
2. Reject remote, empty, relative-without-root, NUL-containing, or malformed
   paths with an unavailable result.
3. If a local file preview pane for the same normalized absolute path already
   exists in the selected workspace tab, focus it.
4. Otherwise create a `.filePreview` `PaneContentRecord` through the completed
   pane operation path, append it to the selected split, and focus it.
5. Start a preview load for that pane's captured context.

Opening a preview mutates session state. Focusing an existing matching preview
may use the normal pane focus path and should not duplicate the pane.

## Preview Loading

Use a resolver/loader split:

```text
PreviewKindResolver
  -> stat path
  -> reject directory/missing/unreadable
  -> sniff first bytes
  -> classify text, image, quickLookCandidate, binary, oversized

LocalFilePreviewLoader
  -> read bounded payload for selected preview mode
  -> emit generation-checked result
```

Every load carries:

```text
workspace_id
workspace_tab_id
pane_content_id
location
context_generation
request_id
```

If the pane's captured context changes or the pane closes before a result
returns, discard the result and trace `file.preview.stale_result_discarded`.

Read policy:

| Value | Initial policy |
| --- | --- |
| Binary sniff | Read at most 8 KiB before deciding binary/text hints. |
| Text read cap | Read at most 2 MiB and 20,000 lines. |
| Quick Look handoff cap | No eager app-side content read; pass local URL to native host after stat/readability checks. |
| Image loading | Load through native image APIs after stat/readability checks; reject files above the configured preview cap with oversized state. |

Text files over the cap show a visible truncated state with file size, bytes read,
and lines loaded. Files too large for the selected preview mode show an
oversized state rather than blocking the UI or loading the whole file.

## Preview States

`FilePreviewLoadState` should be explicit:

| State | Meaning |
| --- | --- |
| `idle` | Pane exists but no load started yet. |
| `loading` | Current request is running. |
| `textReady` | Capped text content and metadata are available. |
| `imageReady` | Image metadata and render handle are available. |
| `nativeReady` | Native/Quick Look host has accepted the local URL. |
| `truncated` | Text preview loaded a capped prefix. |
| `binaryUnsupported` | Binary file has no inline preview in `.02`. |
| `oversized` | File exceeds the selected preview mode cap. |
| `directoryUnsupported` | Path is a directory, not a previewable file. |
| `missing` | Path no longer exists. |
| `unreadable` | File exists but cannot be read. |
| `unsupported` | File type is known but no `.02` renderer supports it. |
| `failed` | A read, decode, or renderer error occurred. |

All non-ready states should keep the pane open and show copy-path/open-externally
actions when valid for the local path.

## Renderer Behavior

Widen `PaneContentRenderer` so non-terminal panes can render real content based
on `PaneContentRecord`, not only ID/title/kind placeholders.

Text preview:

- read-only text surface
- line numbers
- native selection and copy where practical
- monospaced font from app defaults
- visible truncation/oversized messaging
- no find, edit, save, syntax highlighting, diagnostics, minimap, or LSP

Image preview:

- fit to pane by default
- actual size toggle
- zoom in/out/reset
- pan when zoomed
- no annotation or editing

Native/Quick Look preview:

- owns AppKit/Quick Look session lifetime outside SwiftUI view churn
- releases sessions on pane close
- degrades to metadata state if the host refuses the file
- does not add custom rich PDF/media controls

## Actions

Add descriptors with lowercase stable IDs.

| Action ID | Context | Payload | Side effects |
| --- | --- | --- | --- |
| `file_preview.choose_local_file` | `WorkspaceTab` | none | presents `NSOpenPanel`; dispatches `file_preview.open` only after selection |
| `file_preview.open` | `WorkspaceTab` | required `path`, optional `root_path` | `mutatesSession` |
| `file_tree.open_preview` | `FileTreePanel` | required `path`, optional `root_path` | `mutatesSession` |
| `file_preview.refresh` | `FilePreviewPane` | optional `pane_id` | none unless metadata changes are persisted |
| `file_preview.copy_path` | `FilePreviewPane` | optional `pane_id` | none |
| `file_preview.copy_selection` | `FilePreviewPane` | optional `pane_id` | none |
| `file_preview.reveal_in_finder` | `FilePreviewPane` | optional `pane_id` | none |
| `file_preview.open_externally` | `FilePreviewPane` | optional `pane_id` | none |

Availability:

- `file_preview.choose_local_file` requires a selected workspace tab. It uses
  the last local terminal-like cwd as the panel directory when available and
  otherwise lets the panel start from the default cwd.
- `file_preview.open` requires a selected workspace tab and a valid local path
  payload.
- `file_tree.open_preview` is registered for future tree callers, but `.02`
  only supports explicit local path payloads; without a payload it is unavailable.
- Preview-pane actions require a focused or payload-targeted `.filePreview` pane.
- `copy_selection` requires selected text in a text-like preview.
- `reveal_in_finder` and `open_externally` are local-only.
- All action failures return explicit user-facing reasons through the dispatcher.

No file preview action mutates external file contents in `.02`.

## Persistence And Restore

Extend the existing `SessionPanePayloadV1.filePreviewContext` slot from an empty
placeholder to a typed local preview payload.

Persist:

- pane kind `.filePreview`
- normalized local path
- optional root path
- selected preview mode
- scroll position
- lightweight selection range
- last detected type and bounded metadata

Do not persist:

- file contents
- binary/image/document data
- Quick Look/native viewer objects
- in-flight requests
- stale errors as source of truth

Restore:

- `SessionRestorePlanner` should accept valid local `.filePreview` pane rows.
- Invalid, remote, malformed, or missing required context should be pruned or
  restored as unavailable according to existing restore diagnostics policy.
- Restored local preview panes reopen the captured path and read current file
  state after app startup.
- Missing, unreadable, binary, unsupported, or oversized restored files keep the
  pane open with the matching explicit state.
- Restored preview panes do not launch terminal, SSH, browser, Git, or remote
  helper runtime.

## Diagnostics

Runtime traces:

```text
file.preview.open
file.preview.focus_existing
file.preview.read_started
file.preview.read_succeeded
file.preview.read_failed
file.preview.stale_result_discarded
file.preview.restore_unavailable
```

Activity Events:

- Record failed open/read/refresh/reveal/open-external operations when the user
  invoked an action.
- Record restore warnings for invalid or unavailable preview context when useful.
- Do not record routine successful reads as high-volume Activity Events.

Diagnostics may include pane ID, workspace tab ID, normalized local path, file
size, detected type, read cap, bytes read, line count, duration, request ID, and
diagnostic code.

Diagnostics must not include file contents, selected text, binary payloads,
unbounded snippets, credential-like paths from command text, or Quick Look
payloads.

## Testing

Use the cheapest reliable layer.

SwiftPM unit tests:

- local `FileLocation` normalization and Codable behavior
- preview type decisions for text, image, binary, directory, missing, unreadable,
  unsupported, and oversized inputs
- text cap and truncation metadata
- generation/stale-result discard logic
- action payload validation and availability
- restore payload validation for local preview context

Component/integration tests:

- local preview service reads valid text and image files from temp directories
- `Open Local File Preview...` uses the chooser adapter, seeds it from the last
  local terminal-like cwd when available, falls back to the default cwd, and
  dispatches `file_preview.open` with the selected local path
- missing, unreadable, binary, directory, unsupported, and oversized files show
  explicit states
- opening the same path focuses the existing preview pane instead of duplicating
  it
- focusing a file preview pane does not change last terminal-like context
- terminal focus changes do not retarget an existing preview pane
- session persistence stores preview context without file contents
- restore accepts valid local preview panes and degrades missing files explicitly
- action failures and traces redact file contents

Runtime/manual acceptance:

- Use `Open Local File Preview...` from the menu or command palette, choose a
  local file, and verify a preview pane opens without the Files sidebar/tree.
- Open a local text file preview pane and select/copy text.
- Open a local image preview pane and verify fit/zoom behavior.
- Open missing, binary, oversized, and unsupported files and verify explicit
  states.
- Change terminal focus after opening a preview and verify the preview remains
  tied to its captured path.
- Relaunch with an open local preview pane and verify the pane restores from the
  captured path.

Run focused SwiftPM tests first. Run broader Xcode/component checks only for code
paths touched by the implementation, using the repo `just` recipes and
`-enableCodeCoverage NO`.

## Exit Criteria Mapping

| Catalog criterion | Design answer |
| --- | --- |
| Preview pane opens for a local file path. | `file_preview.open` and `file_tree.open_preview` resolve explicit local path payloads and create/focus `.filePreview` pane records. |
| `.02` has a user-facing preview creation route before `.03`. | `Open Local File Preview...` uses `NSOpenPanel` to obtain a local path, then dispatches `file_preview.open(path:)` through `ActionDispatcher`; it does not add the Files sidebar/tree panel. |
| Preview pane does not retarget when terminal focus changes. | The pane captures `FilePreviewPaneContext`; focus updates only `focusedPaneContentID`, not terminal-like context. |
| Missing, binary, and oversized files show explicit states. | `FilePreviewLoadState` includes `missing`, `binaryUnsupported`, `oversized`, and related failure states. |
| Preview actions dispatch through the action registry. | All open, refresh, copy, reveal, and external-open behavior uses `ActionRegistry` and `ActionDispatcher`. |

## Completion Evidence

`file-preview.02` is complete when implementation evidence shows:

```text
Open Local File Preview... obtains a local file path without the Files sidebar/tree and dispatches file_preview.open(path:) through ActionDispatcher.
Local file preview pane opens from an explicit local path action.
Existing matching preview panes are focused instead of duplicated.
Preview panes preserve captured path across terminal focus changes.
Missing, binary, oversized, unreadable, unsupported, and failed states are visible.
Preview actions are registered and dispatch through ActionDispatcher.
Session persistence stores local preview context without file contents.
Restore accepts valid local preview panes and degrades invalid/missing files explicitly.
Focused tests and relevant runtime checks pass.
The completion tracker links the design, plan, and completion evidence.
```
