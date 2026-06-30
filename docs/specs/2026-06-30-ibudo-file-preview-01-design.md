# Ibudo File Preview 01 Design

Date: 2026-06-30
Task: `file-preview.01: File Surface Boundary`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The catalog, completion tracker, pane/context contract, file tree ADR, SSH
boundary docs, completed pane/terminal/storage work, current code, and local
references answer the remaining questions. `file-preview.01` is a boundary
task: it defines ownership, read-only preview scope, local/remote source
contexts, supported preview types, action surfaces, diagnostics, and downstream
routing. It does not implement local file preview UI, the Files sidebar tree,
watchers, indexing, SFTP reads, remote preview, composer chips, or editor
behavior.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `file-preview.01`,
  `file-preview.02`, `file-preview.03`, `file-preview.04`,
  `file-preview.05`, `file-preview.06`, `ssh.03`, `ssh.04`,
  `composer.04`, and `terminal-context.02`.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed product,
  pane/context, command, diagnostics, pane runtime, workspace, terminal,
  storage/restore, SSH, and snippets prerequisites.
- `docs/specs/2026-06-02-ibudo-product-boundary-contract-design.md` and
  `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md`.
- `docs/architecture-decisions/09-file-tree-and-file-preview-architecture.md`,
  `05-command-and-action-registry.md`, `06-terminal-shell-integration.md`,
  `07-ssh-architecture.md`, `16-right-sidebar-panel-architecture.md`,
  `23-testing-strategy.md`, `27-terminal-tool-context-and-capabilities.md`, and
  `28-tool-pane-navigation-and-local-integration-endpoint.md`.
- Completed specs for `terminal.05`, `ssh.01`, `ssh.02`,
  `storage-restore.02`, `storage-restore.03`, and `snippets.02`.
- Current code around `PaneKind.filePreview`, `PanelModeID.files`, action
  contexts, keymap contexts, session payload placeholders, restore pruning,
  Activity Events, and file-tree cache tables.
- Local references under
  `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`.

## Decision

Define file surfaces around typed source locations and captured preview context:

```text
Files panel
  -> follows last focused terminal-like context
  -> resolves a current local or remote root
  -> exposes file tree actions

File preview pane
  -> captures one file location at open time
  -> reads for inspection only
  -> never retargets when terminal focus changes
```

Local and remote locations must be modeled separately from day one. A remote
path is never a local path string, and a plain SSH terminal without app-owned
remote capability must show an explicit unavailable state for remote file
features.

Ibudo's file preview is read/reference-oriented. It may display text, images,
documents, media, metadata, errors, and selected lines for later composer
context. It must not become an editor buffer, save surface, conflict editor, or
source-modification workflow.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Typed local/remote source model with captured preview panes | Selected | Matches the pane/context contract, SSH boundary, and file tree ADR while keeping local and remote behavior explicit. |
| Treat all files as plain path strings | Rejected | This would let remote cwd leak into local services and would make SSH, restore, and stale-result behavior ambiguous. |
| Build a Zed-like editor/worktree model | Rejected | Ibudo is not an editor. The useful lesson is typed project paths and lazy tree state, not editable buffers. |
| Implement local preview, tree, watching, and remote reads now | Rejected | Those are downstream catalog tasks. `file-preview.01` should leave clear contracts for them. |

## Scope

Included:

- Define file source/location contracts for local and remote files.
- Define file preview pane context and file tree root context.
- Define the read-only/no-editor boundary.
- Define supported preview type decisions and read-limit policy.
- Define preview states for missing, binary, oversized, unavailable, failed, and
  stale files.
- Define file preview actions and file tree panel responsibilities.
- Define persistence/restore intent for future file preview panes.
- Define diagnostics, stale-result, and activity-event boundaries.
- Define how downstream tasks route through completed pane, command, storage,
  diagnostics, terminal, and SSH work.

Excluded:

- Local file preview pane implementation. That is `file-preview.02`.
- Local Files sidebar/tree implementation. That is `file-preview.03`.
- File watchers and automatic refresh. That is `file-preview.04`.
- Local search/index records beyond acknowledging the existing rebuildable cache
  boundary. That is `file-preview.05`.
- Remote file tree and preview UI. That is `file-preview.06`.
- SSH remote cwd tracking and SFTP/helper-backed reads. Those are `ssh.03` and
  `ssh.04`.
- Composer chips from selected preview lines. That is `composer.04`.
- nvim-to-Ibudo file routing. That is `terminal-context.04`.
- tmux/nvim context detection. That belongs to terminal-context tasks, not file
  preview boundary work.
- Git status computation, Git-aware file actions, or diff rendering.
- Any editing, save, format, conflict-resolution, or source-modification
  workflow.

## Source Location Model

Future implementation should add file contracts near the existing pane/context
contracts, using this shape:

```text
FileLocation
  local
    absolutePath
    rootPath
  remote
    authority
    absolutePath
    capabilitySessionID
    capabilityState
    trust

FileAuthority
  localMachine
  ssh
    hostIntentID
    displayLabel
    user
    host
    port
```

Rules:

- Local file paths are absolute local filesystem paths.
- Remote file paths are absolute remote paths scoped by an SSH authority.
- Stored/protocol remote paths do not use `~`; UI may display home-relative
  paths after the absolute path is known.
- File preview panes capture `FileLocation` at open time and do not retarget.
- Files panel follow mode derives its root from the last focused terminal-like
  context.
- Focusing a browser, file preview, Changes pane, snippets surface, or captured
  panel does not change the Files panel root.
- A local terminal can drive only local file roots.
- An SSH pane can drive remote file roots only when trusted remote cwd and
  app-owned remote capability are available.
- Plain `ssh` launched inside a local terminal remains local terminal context and
  does not unlock remote file tree or preview.
- Remote file operations and preview reads must not shell out through the
  interactive SSH terminal or ad hoc background `ssh cat/ls` commands.

## Pane And Panel Context

`PaneKind.filePreview` already exists and remains non-terminal-like. Future
implementation should add a concrete file preview context:

```text
FilePreviewPaneContext
  location
  detectedType
  previewMode
  readLimit
  scrollPosition
  selection
  lastLoadedMetadata
  lastError
```

`FilePreviewPaneContext` is pane-owned durable context. It may persist path,
source location, selected preview mode, scroll position, and lightweight
metadata. It must not persist file contents, full binary data, stale async tasks,
or remote helper process state.

The Files panel uses follow-mode panel context:

```text
FileTreePanelContext
  rootLocation
  sourcePaneContentID
  followMode
  filters
  expandedPaths
  selectedPaths
  loadingState
```

Panel rules:

- Follow mode targets the current last focused terminal-like pane.
- Manual root changes pause follow mode until the user chooses Follow Pane CWD.
- Captured file tree panes, if implemented later, capture root and filters and
  do not follow later focus.
- Async tree and preview work carries workspace tab ID, pane or panel identity,
  source location, context generation, and request ID.
- Stale results are discarded when the panel retargets or a captured pane no
  longer matches the request identity.

## Supported Preview Types

| File type | Boundary decision |
| --- | --- |
| Text/code | Read-only text preview with byte and line caps. Line numbers and selection are allowed. |
| Markdown | Read-only rendered preview. Source toggle is allowed later, still read-only. |
| Image | Native image preview where practical. |
| PDF | Native or QuickLook preview where practical. |
| Audio/video | Native media or QuickLook preview where practical. |
| CSV/structured text | Text preview first; richer table preview is later scope. |
| Binary/unknown | Metadata, copy path, and open externally actions. |
| Too large | Metadata, size reason, copy path, and open externally actions. |
| Missing/permission denied | Explicit state with recovery actions that do not mutate the file. |

Read-limit policy:

- Text preview reads must have byte and line caps.
- Binary detection happens before loading an entire file.
- Large files are never eagerly loaded into memory.
- Range loading should be part of the contract so large-file and line-context
  features can be added later.
- Preview failures show a stable reason rather than a generic blank pane.
- Preview selection may produce line/range context later, but the selection
  itself does not imply editing.

## No-Editor Boundary

File preview panes may:

- display file content for inspection
- select and copy text
- copy file paths
- reveal or open local files externally
- preserve read position
- expose selected lines to later composer-chip workflows

File preview panes must not:

- edit, save, format, rename, delete, or move file contents
- become a conflict editor
- own code intelligence, language-server state, diagnostics, or symbol search
- infer terminal cwd or retarget the Files panel
- persist file contents in session restore
- bypass external tools for source-editing workflows

Source editing happens in a terminal, SSH pane, registered external editor, or
future explicit editor integration. Ibudo file preview remains read-only unless a
separate product decision changes the file-pane boundary.

## Action Surface

All actions must route through `ActionRegistry`; views expose actions but do not
own behavior. Action IDs should use stable `file_preview.*` and `file_tree.*`
namespaces.

Preview pane actions:

| Action | Availability |
| --- | --- |
| `file_preview.copy_path` | Local and remote locations. Copies plain path string. |
| `file_preview.copy_selection` | Text-like previews with selected text. |
| `file_preview.open_externally` | Local only. Uses system opener or configured external editor. |
| `file_preview.reveal_in_finder` | Local only. |
| `file_preview.refresh` | Local in `file-preview.02`; watcher-backed refresh in `file-preview.04`; remote in `file-preview.06`. |
| `file_preview.open_in_editor` | Deferred until external/nvim routing exists. Must be unavailable without a trusted target. |

File tree panel actions:

| Action | Availability |
| --- | --- |
| `file_tree.open_preview` | Local in `file-preview.02`/`.03`; remote in `file-preview.06`. |
| `file_tree.copy_path` | Local and remote. Plain string, not shell-escaped. |
| `file_tree.copy_relative_path` | Relative to current tree root. Plain string. |
| `file_tree.insert_path` | Inserts shell-escaped path text into the last focused terminal-like pane; never sends Enter. |
| `file_tree.insert_relative_path` | Same as above, relative to tree root. |
| `file_tree.open_terminal_here` | Local directories and containing directory for files. |
| `file_tree.open_ssh_here` | Remote directories after remote context support exists. |
| `file_tree.refresh` | Manual refresh; watcher refresh is later. |
| `file_tree.toggle_dotfiles` | File tree panel state. |
| `file_tree.toggle_noise` | File tree panel state. |
| `file_tree.toggle_changed_only` | Local only after Git status source exists. |
| `file_tree.new_file` / `file_tree.new_folder` | Later file tree implementation; inline name validation required. |
| `file_tree.rename` | Later file tree implementation; inline name validation required. |
| `file_tree.move_to_trash` | Local only. |
| `file_tree.delete_permanently` | Local and remote only with dispatcher-owned confirmation. |
| `file_tree.cut_files` / `file_tree.copy_files` / `file_tree.paste_files` | Local-only later scope. |
| `file_tree.reveal_in_finder` | Local only. |
| `file_tree.open_externally` | Local only. |

Path insertion rules:

- Insert actions send shell-escaped text only.
- Insert actions target the last focused terminal-like pane in the current
  workspace tab.
- If no terminal-like target exists, the action is unavailable with an explicit
  reason.
- Local paths may be inserted into SSH panes and remote paths may be inserted
  into local terminals as text only.
- Insert never sends Enter.

## File Tree Responsibilities

The Files panel owns file navigation state, not file-preview pane rendering.

Responsibilities:

- Resolve current root from the last focused terminal-like context.
- Show explicit unavailable state when there is no terminal-like context.
- Show `remote context unavailable` for SSH contexts without trusted remote
  capability.
- Lazy-load directory children on expansion.
- Preserve expansion and selection across refresh when paths still exist.
- Bound work for large directories and show loading/unavailable states.
- Apply filters for dotfiles, noise/ignored entries, changed-only, and text
  matching when the owning implementation task provides those data sources.
- Source Git badges from Git models; do not compute Git truth inside the file
  tree.
- Route actions through `ActionRegistry`.
- Surface failures inline and through Activity Events when the operation is
  user-visible or debug-worthy.

Non-responsibilities:

- Rendering file contents inside the tree.
- Owning preview read limits or file preview scroll state.
- Owning Git repo status truth.
- Owning remote helper startup or SFTP reads.
- Owning terminal cwd resolution beyond consuming the terminal-like context.
- Owning file search indexes beyond consuming rebuildable index/search services
  when `file-preview.05` exists.

## Remote Behavior

Remote file tree and preview are structured remote features, not SSH terminal
side effects.

Rules:

- `ssh.03` owns trusted remote cwd.
- `ssh.04` owns app-owned helper/SFTP directory listing and file read support.
- `file-preview.06` owns remote file tree and preview UI.
- Remote preview reads require helper/SFTP capability and must handle latency,
  errors, unavailable state, stale results, and oversized files.
- Helper disconnect keeps the SSH terminal usable and makes remote file surfaces
  unavailable or stale.
- Captured remote preview panes capture source location and capability/session
  identity. They do not silently switch to another SSH pane.
- Plain OSC 7, terminal title text, prompt text, or shell output must not retarget
  remote file roots.

## Persistence And Restore

Future file preview implementation should extend the existing session payload
slot for `filePreviewContext`.

Persist:

- pane kind `.filePreview`
- captured `FileLocation`
- preferred preview mode
- scroll position
- lightweight selection/range state where useful
- last detected type and bounded metadata if useful for immediate display

Do not persist:

- file contents
- binary blobs
- remote helper process state
- in-flight read tasks
- stale tree entries as source of truth
- editing buffers or unsaved changes

Restore behavior:

- A restored local file preview pane reopens the captured path and reads current
  file state.
- If the file is missing, inaccessible, binary, or too large, the pane stays open
  with the matching explicit state.
- A restored remote preview pane remains unavailable until remote context support
  exists and the captured remote capability can be validated.
- Invalid preview context is pruned or restored as unavailable with diagnostics,
  following the existing session restore policy for invalid pane records.
- Follow-mode Files sidebar restores mode/filter state, then retargets from the
  restored terminal-like context when available.

The existing `file_tree_index` table is a rebuildable cache. It must not become
the source of truth for file existence or preview content.

## Diagnostics

Use existing diagnostics infrastructure.

Activity Events should initially use category `file_tree` for file surface
operations unless a later implementation introduces a separate preview category.

User-visible events:

| Event | Status |
| --- | --- |
| Preview read failed | `failed` |
| Preview unavailable for remote context | `blocked` |
| File missing during restore or refresh | `failed` or `blocked` depending on action |
| File operation failed | `failed` |
| File operation succeeded for mutating tree actions | `succeeded` |
| Watcher/index failure in later tasks | `failed` |

Runtime traces may use:

```text
file.preview.open
file.preview.read_started
file.preview.read_succeeded
file.preview.read_failed
file.preview.stale_result_discarded
file.tree.root_changed
file.tree.load_started
file.tree.load_succeeded
file.tree.load_failed
file.tree.action_failed
```

Diagnostics may include workspace tab ID, pane ID, panel mode, source pane ID,
local path, remote context display string, file type, byte count, line count,
read limit, diagnostic code, duration, and trace IDs.

Diagnostics must not include file contents, binary payloads, unbounded snippets
of text, credentials, SSH argv secrets, private key contents, agent tokens, or
unbounded remote helper payloads.

## Module Placement

When implementation begins, keep contracts and behavior split by ownership:

| Area | Suggested home |
| --- | --- |
| File location and preview contracts | `IbudoCore/FilePreview` |
| File tree and preview action handlers | `IbudoCommands/FilePreview` |
| Local filesystem read/list services | `IbudoServices` or a future file service module |
| Preview pane and Files panel UI | `IbudoAppShell/FilePreview` or mode-specific app-shell files |
| Session payload projection/restore | existing `Ibudo` session restore path |
| Activity and runtime traces | existing `IbudoDiagnostics` and `ActivityEventStore` paths |

Do not put filesystem services, action dispatch, session persistence, and UI
state into one view model.

## Route Through Completed Work

- Use `PaneKind.filePreview` as non-terminal-like pane content.
- Use `PanelModeID.files` for the right sidebar Files mode.
- Preserve `focusedPaneContentID` versus `lastFocusedTerminalLikePaneContentID`.
- Use completed pane operations for opening/focusing/moving/closing preview panes.
- Use `ActionRegistry`, `ActionDispatcher`, keymap contexts, and command palette
  metadata for all file actions.
- Use existing session payload and restore planning paths; extend them instead of
  creating a separate restore store.
- Use completed `terminal.05` local cwd metadata for local Files panel roots.
- Use `ssh.01`/`ssh.02` remote context rules; do not project fake local cwd for
  SSH panes.
- When `terminal-context.02` exists, context-aware file surfaces should consume
  resolved terminal context snapshots instead of provider-specific shell/tmux/nvim
  details.
- Use existing Activity Events and runtime trace redaction.
- Keep UI acceptance user-owned where visual behavior is involved.

## Testing Guidance

Downstream implementation should test at the cheapest reliable layer.

Pure SwiftPM tests:

- `FileLocation` local/remote Codable and equality behavior.
- File preview type decision policy.
- Text read-limit and binary/oversized decisions.
- Path formatting, relative path, and shell-escaped insertion policy.
- File tree create/rename name validation when those actions are implemented.
- Stale-result identity checks.
- Restore payload validation for `filePreviewContext`.

Integration/component tests:

- Local preview service handles missing, permission-denied, binary, too-large,
  and valid text files.
- File preview pane captures path and does not retarget after terminal focus
  changes.
- Files panel follows last focused local terminal cwd.
- Focusing file preview, browser, or Changes panes does not retarget the Files
  panel.
- Remote helper unavailable produces explicit unavailable state without breaking
  SSH terminal panes.
- Activity Events and traces exclude file contents.

Runtime acceptance:

- The Files panel follows focused terminal/SSH context according to available
  capability.
- Opening a file creates or focuses a read-only file preview pane.
- The preview pane remains tied to the captured file after focus changes.
- Large, binary, missing, and unavailable files show explicit states.
- Failed operations show inline feedback and Activity Log evidence.

Watcher tests belong to `file-preview.04` and should remain serialized.

## Exit Criteria Mapping

| Catalog criterion | Design answer |
| --- | --- |
| File preview is explicitly read/reference-oriented. | The no-editor boundary defines allowed inspection behavior and rejects editing, save, conflict, and code-intelligence ownership. |
| No full editing workflow is implied. | Editing, save, formatting, conflict resolution, and source mutation are excluded and routed to terminals, external editors, or future explicit tasks. |
| Local and remote source contexts are modeled separately. | `FileLocation` separates local absolute paths from SSH-scoped remote authorities, capability state, and trust. |
| Preview actions and file tree panel responsibilities are listed. | The action surface and file tree responsibility sections enumerate preview actions, tree actions, availability, and ownership. |

## Completion Evidence

`file-preview.01` is complete when this design boundary is accepted and linked
from the task completion tracker:

- File preview is defined as read-only inspection.
- Local and remote file locations are separated.
- File preview pane context and Files panel context ownership are explicit.
- Supported preview types and failure states are listed.
- Action registry ownership is explicit.
- Downstream ownership for `file-preview.02`, `file-preview.03`,
  `file-preview.04`, `file-preview.05`, `file-preview.06`, `ssh.03`,
  `ssh.04`, `composer.04`, and terminal-context tasks is explicit.
