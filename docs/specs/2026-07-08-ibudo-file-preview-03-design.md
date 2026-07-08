# Ibudo File Preview 03 Design

Date: 2026-07-08
Task: `file-preview.03: File Tree Panel Foundation`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The catalog, completion tracker, completed file-preview, pane, terminal
metadata, resolved terminal-context, nvim routing, and sidebar architecture docs
answer the remaining product questions. The apparent scope tension between the
file tree ADR and the `.03` catalog entry resolves in favor of the catalog:
`.03` adds a local Files sidebar foundation with tree browsing, bounded directory
loading, and action-backed open/reveal behavior. It does not add file creation,
rename, delete, move/copy, live watching, search/indexing, Git badges, remote
tree support, composer chips, terminal Cmd-click file detection, or editing.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `file-preview.03` and
  neighboring file-preview tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed
  `file-preview.01`, `file-preview.02`, `panes-layout.04`, `terminal.05`,
  `terminal-context.02`, `terminal-context.04`, and `terminal-context.05`.
- `docs/specs/2026-06-30-ibudo-file-preview-01-design.md`.
- `docs/specs/2026-07-01-ibudo-file-preview-02-design.md` and completion
  evidence.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md`.
- `docs/architecture-decisions/09-file-tree-and-file-preview-architecture.md`,
  `16-right-sidebar-panel-architecture.md`,
  `18-pane-identity-titles-indexes-and-terminal-metadata.md`, and
  `27-terminal-tool-context-and-capabilities.md`.
- Current code around `RightSidebarTabState`, `PanelModeID.files`,
  `ActionContextSnapshot.lastTerminalLikePane`,
  `WorkspaceTabActionContextProjection`, `FilePreviewActionHandlers`,
  `file_tree.open_preview`, `FilePreviewRuntimeStore`, and
  `RuntimeLaunchBootstrap`.
- Local references under
  `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`.

## Decision

Implement `.03` as the local Files right-sidebar mode:

```text
selected workspace tab
  -> last focused terminal-like pane
  -> resolved terminal context
  -> local cwd root when available
  -> async lazy local directory listings
  -> Files panel tree state
  -> action-backed open/reveal/copy/refresh behavior
```

The Files panel follows the current workspace tab's
`lastFocusedTerminalLikePaneContentID`, not the currently focused pane. Focusing
a browser pane, file preview pane, Changes pane, captured panel, snippets panel,
or the sidebar itself must not retarget the tree. If a later terminal focus
changes the resolved local cwd, the follow-mode Files panel retargets to that
root and discards stale listing results.

`file-preview.03` is local-only. A local terminal context with a resolved
`localCWD` shows a local file tree. An SSH terminal context shows an explicit
remote-unavailable state until `ssh.04` and `file-preview.06` provide app-owned
remote filesystem reads. A plain `ssh` command running inside a local terminal
does not become a remote file tree; it remains whatever local cwd the terminal
metadata resolver reports.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Follow-mode local Files sidebar using resolved terminal context | Selected | Satisfies the catalog, reuses completed pane focus and terminal context work, and leaves remote/search/watch/file-manager scope to later tasks. |
| Captured file tree pane first | Rejected for `.03` | The catalog asks for the panel foundation. Captured Files panes remain supported by the architecture but are not needed for the exit criteria. |
| Broad file manager with create/rename/delete/move/copy | Rejected for `.03` | The ADR lists eventual behavior, but `.03` exit criteria require browse/open/reveal and bounded loading only. Mutating operations need confirmation, validation, refresh, and failure flows better handled by a later task. |

## Scope

Included:

- Add local file tree contracts for roots, entries, selection, expansion,
  filters, load states, request identity, and bounded directory results.
- Add a local directory listing service that runs off the main actor, validates
  local roots, lazy-loads children on expansion, classifies files/directories,
  sorts predictably, and caps very large directories.
- Render the Files right-sidebar mode with root header, unavailable/loading/error
  states, expandable hierarchy rows, file/folder icons, selection, and concise
  action controls.
- Retarget the panel from `ActionContextSnapshot.lastTerminalLikePane` and its
  `resolvedTerminalContext.localCWD`.
- Keep non-terminal pane focus from retargeting the Files panel.
- Dispatch open preview through the existing `file_tree.open_preview` action.
- Add local tree actions for refresh, copy path, copy relative path, reveal in
  Finder, and open externally through `ActionRegistry`.
- Add dotfile and static-noise toggles owned by Files panel state.
- Record bounded diagnostics and Activity Events for user-visible failures.
- Retain lightweight per-workspace-tab Files panel UI state at runtime while
  using existing sidebar persistence for mode, visibility, and width.

Excluded:

- File watching and automatic refresh. That is `file-preview.04`.
- Local search, full file indexing, path fuzzy search, and content search. That
  is `file-preview.05`.
- Remote file tree and remote preview. That is `file-preview.06`, after remote
  filesystem capability work.
- File creation, folder creation, rename, delete, move/copy, drag/drop, cut,
  paste, duplicate, and trash workflows.
- Git status badges, ignored-file truth from Git, changed-only filtering, diffs,
  staging, or Git-aware context actions.
- Composer chips from selected preview lines.
- Terminal Cmd-click file detection, OSC hyperlink routing, path-under-cursor
  parsing, and terminal output linkification.
- Opening terminal panes from tree rows until a command-backed terminal creation
  route exists.
- Editing, saving, formatting, conflict resolution, code intelligence, LSP
  state, or external editor preference UI.

## Route Through Completed Work

Use completed foundations directly:

- Read panel context from `WorkspaceTabActionContextProjection` and
  `ActionContextSnapshot.lastTerminalLikePane`.
- Use `TerminalContextResolver` output already projected into action context.
  Do not inspect raw tmux, nvim, shell, or SSH provider state from the tree.
- Preserve `PaneFocusReducer` semantics: only terminal and SSH terminal panes
  update `lastFocusedTerminalLikePaneContentID`.
- Use `RightSidebarTabState` and `PanelModeID.files` for visibility and active
  mode, not a new top-level sidebar system.
- Use existing `file_tree.open_preview` and `file_preview.open` behavior to
  create or focus preview panes.
- Keep file preview loading, type resolution, read limits, Quick Look, text
  selection, image viewing, and preview metadata in the existing preview runtime.
- Use the existing action dispatcher for all visible tree actions.

## Model

Add contracts in the existing file-preview/file-tree ownership area:

```text
FileTreeRootContext
  location: local root path
  sourcePaneContentID
  workspaceTabID
  contextGeneration
  followMode

FileTreeEntry
  id
  name
  absolutePath
  relativePath
  kind: directory | file | symlink | package | unknown
  displayKind
  byteSize
  modificationDate
  isHidden
  isStaticNoise
  childState

FileTreeDirectoryState
  idle | loading | loaded(entries, isLimited, totalReturned)
  failed(reason)
  unavailable(reason)

FileTreePanelState
  rootContext
  expandedDirectoryIDs
  selectedEntryID
  filters
  requestGeneration
```

`FileTreeEntry.id` should be stable within a root and derive from normalized
path identity, not row position. Directory listing requests carry:

```text
workspace_id
workspace_tab_id
panel_mode = files
root_path
directory_path
source_pane_content_id
context_generation
request_id
```

If the root, source pane, generation, selected workspace tab, or directory path
no longer matches when a listing result returns, discard the result and trace a
stale-result event.

## Root Resolution

Root resolution rules:

- Use `context.lastTerminalLikePane.resolvedTerminalContext.localCWD` when it is
  an absolute local directory.
- If the last terminal-like pane has a remote context, show
  `remote context unavailable`; do not try to map the remote path locally.
- If no valid last terminal-like pane exists, show `No terminal context`.
- If the local cwd no longer exists or is not readable, show an explicit
  unavailable state with the path displayed in redacted/home-relative form.
- Retarget only when the source terminal-like pane or its resolved local cwd
  changes.
- Do not retarget when the selected/focused pane changes to a non-terminal kind.

The panel follows the selected workspace tab. Switching workspace tabs shows the
Files state for that tab and resolves from that tab's own last terminal-like
context.

## Directory Loading

Directory loading rules:

- Load only the root directory initially.
- Load children only when a directory expands or refreshes.
- Perform filesystem listing, stat, and symlink classification off the main
  actor.
- Validate that listed child paths remain under the current root after symlink
  resolution where a root boundary matters for actions.
- Sort directories before files, then by localized standard name comparison.
- Hide dotfiles and static-noise entries by default, with toggles to show them.
- Static-noise entries are the existing ADR list:
  `.git`, `node_modules`, `vendor`, `dist`, `build`, `target`, `.next`,
  `.svelte-kit`, `.cache`, and `.DS_Store`.
- Cap each directory listing at 2,000 returned rows. If the directory contains
  more entries, show a limited state instead of blocking the UI or trying to
  render everything.
- Keep expanded and selected paths if they still exist after a manual refresh or
  retarget to the same root.

The 2,000-entry cap is a foundation guard, not search. It can be revisited when
`file-preview.05` adds a file index and search results.

## Actions

Add or wire these action descriptors:

| Action ID | Context | Payload | Behavior |
| --- | --- | --- | --- |
| `file_tree.open_preview` | File tree panel | `path`, optional `root_path` | Existing action; opens or focuses a local file preview pane. Directories expand/collapse instead of previewing. |
| `file_tree.refresh` | File tree panel | optional `path` | Refreshes root or selected/target directory listing. |
| `file_tree.copy_path` | File tree panel | `path` | Copies the plain absolute local path. |
| `file_tree.copy_relative_path` | File tree panel | `path`, `root_path` | Copies path relative to the current root. |
| `file_tree.reveal_in_finder` | File tree panel | `path` | Local-only Finder reveal through app-owned external action service. |
| `file_tree.open_externally` | File tree panel | `path` | Local-only system open through `NSWorkspace`. |
| `file_tree.toggle_dotfiles` | File tree panel | none | Toggles hidden dotfile visibility. |
| `file_tree.toggle_noise` | File tree panel | none | Toggles static-noise visibility. |

Availability rules:

- Tree actions require an active Files panel with a local root, except toggle
  actions, which may run whenever the Files panel exists.
- `open_preview` requires a selected or payload-targeted file, not a directory.
- `reveal_in_finder` and `open_externally` require local paths inside the active
  root.
- Copy actions copy plain strings, not shell-escaped strings.
- Invalid paths, paths outside the active root, missing targets, remote contexts,
  and unavailable runtime state return explicit dispatcher failures or
  unavailable results.

Do not add mutating file operations in `.03`.

## UI

The Files panel should be dense and utilitarian:

- Header: root basename, home-relative full path tooltip, source pane index/title
  when available, refresh action, filter menu.
- Body states: no terminal context, remote unavailable, loading root, failed
  root, empty directory, and bounded/limited directory.
- Tree rows: disclosure control for directories, SF Symbol file/folder icons,
  basename, optional subtle metadata, selected row state, hover action affordance
  where practical.
- Interaction: single click selects; double click or Return opens preview for a
  file; double click or Return expands/collapses a directory.
- Context menu: Open Preview, Copy Path, Copy Relative Path, Reveal in Finder,
  Open Externally, Refresh.
- Keyboard basics: Up/Down selection, Left collapse or parent, Right expand,
  Return primary action, Command-R refresh when focus is in the tree if that
  does not conflict with existing app routing.

The panel should not steal terminal-like context. Interacting with the sidebar
may affect keyboard focus, but it must not update
`lastFocusedTerminalLikePaneContentID`.

## Diagnostics And Activity

Trace:

- root resolved, retargeted, unavailable, and remote-unavailable states
- directory load started, completed, failed, limited, and stale-discarded
- action dispatch results for tree actions

Activity Events:

- Record user-visible failures such as unreadable root, reveal/open failure, and
  repeated directory listing failure.
- Do not record successful listing of normal directories as activity.
- Do not persist file contents, directory contents, terminal output, raw provider
  payloads, credentials, or unbounded paths in diagnostics.

Use existing redaction and home-relative path formatting where paths are shown
in UI or diagnostics.

## Persistence And Restore

Persist only existing sidebar state:

- active sidebar mode and visibility through existing `RightSidebarTabState`
- per-mode width through existing sidebar state

Files-specific filters, expanded paths, selected path, loading state, and cached
entries are session-runtime state in `.03`. They do not need durable restore to
satisfy the catalog criteria.

Do not persist directory entries, stat results, file contents, listing tasks, or
watcher subscriptions. On restore, the Files panel resolves from the restored
last terminal-like context and reloads visible directories from the live
filesystem.

If a same-session refresh finds that expanded or selected paths no longer exist,
drop them silently and show the nearest still-valid ancestor when possible.

## Testing

Use focused SwiftPM tests for pure contracts and reducers, then component/UI
tests for runtime and app-shell behavior.

Suggested coverage:

- `FileTreeRootContext` and entry identity normalization.
- Local directory listing classification, sorting, dotfile/static-noise
  filtering, root-boundary validation, unreadable/missing states, and large
  directory limiting.
- Stale result rejection when root or source pane generation changes.
- Files panel root follows last focused terminal-like pane.
- Focusing browser, file preview, Changes, captured panel, snippets, or sidebar
  does not retarget the tree.
- SSH remote context shows remote unavailable and does not call local directory
  listing.
- `file_tree.open_preview` dispatches through the existing preview path and
  focuses an existing matching preview pane.
- New tree actions dispatch through `ActionRegistry` and return explicit
  unavailable/failure reasons.
- Sidebar UI renders root, loading, empty, failed, limited, and unavailable
  states without layout jumps.

Run `git diff --check`. Run SwiftPM tests for pure contracts first. Run focused
Xcode/component tests for touched runtime/app-shell paths with
`-enableCodeCoverage NO` through the repo `just` recipes.

## Exit Criteria Mapping

| Catalog criterion | Design answer |
| --- | --- |
| File tree follows last focused terminal-like pane. | Files panel resolves from `lastTerminalLikePane.resolvedTerminalContext.localCWD` and retargets only when that source changes. |
| Focusing browser, file preview, or changes pane does not retarget file tree. | Non-terminal focus updates only selected/focused pane state; Files panel continues using the last terminal-like pane. |
| Open/reveal actions dispatch through action registry. | `file_tree.open_preview`, `file_tree.reveal_in_finder`, `file_tree.open_externally`, copy, refresh, and toggles are descriptors handled through `ActionDispatcher`. |
| Large directories show loading or bounded behavior. | Directory listings are async, lazy, generation-checked, and capped at 2,000 rows per directory with a visible limited state. |

## Completion Evidence

`file-preview.03` is complete when implementation evidence shows:

```text
The Files sidebar mode renders a local tree for the last focused terminal-like local cwd.
The tree does not retarget when browser, file preview, Changes, captured panel, or sidebar focus changes.
Open preview and reveal/open/copy/refresh/toggle actions dispatch through the action registry.
Directory loading is lazy, async, generation-checked, and visibly bounded for large directories.
SSH/remote contexts show explicit remote-unavailable state and do not use local file APIs.
Focused pure/runtime/app-shell tests pass for the touched surfaces.
```
