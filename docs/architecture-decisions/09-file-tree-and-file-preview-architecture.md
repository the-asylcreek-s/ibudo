# File Tree And File Preview Architecture

Status: agreed.

- The file tree panel follows the focused terminal or SSH cwd.
- A file tree pane, if created later, captures its root path and does not retarget when focus changes.
- File tree state is owned by native models/services, not views.
- File preview is read-only inspection.
- Ibudo is not an editor.
- Opening a file from the tree opens a file preview pane, not an editable buffer.
- Remote file tree and preview require the SSH remote capability layer.
- Without remote capability, SSH-scoped file tree/preview surfaces show `remote context unavailable`.

Core model:

```text
FileTreeModel
  rootPath
  location
  entries
  expandedPaths
  selectedPaths
  filters
  loadingState
  watcherSubscription
  remoteSubscription
  gitStatusOverlay

FilePreviewPaneContent
  path
  location
  detectedType
  previewMode
  readLimit
  scrollPosition
```

Surface ownership:

| Surface | Scope | Behavior |
| --- | --- | --- |
| File tree panel | Focused terminal/SSH cwd | Resolves current root and follows focus context |
| File tree pane | Captured root path | Expanded tree view for a fixed root |
| File preview pane | Captured file path | Read-only preview of one file |
| Command palette | Current app context | Dispatches file tree and preview actions through `ActionRegistry` |

File tree behavior:

- Local file trees use native filesystem APIs.
- Directory children are lazy-loaded on expansion.
- Expanded paths can be persisted where useful.
- File tree refreshes should be coalesced.
- Local filesystem watchers update visible/loaded directories.
- Known heavy directories should be pruned for search/filtering.
- Filtering should support filename/path matching, hide ignored/noise files, and show only changed files.
- File search results should be capped.
- Git status badges come from `GitRepositoryModel`, not independent Git logic inside the file tree.
- Ignored-file detection can use Git CLI metadata where needed.

File operations:

| Operation | Behavior |
| --- | --- |
| Create file/folder | User supplies a name in an inline field under selected directory or tree root |
| Rename | Inline rename field on selected file/folder |
| Move to Trash | Local-only action |
| Delete permanently | Local and remote action, always confirmed |
| Copy/cut/paste files | Local-only day one |
| Drag/drop within tree | Local-only day one |
| Reveal in Finder | Local-only action |
| Copy absolute path | Local path or remote path string |
| Copy relative path | Relative to tree root |
| Insert path | Shell-escaped path text into focused terminal/SSH |
| Insert relative path | Shell-escaped relative path text into focused terminal/SSH |
| Open terminal here | Creates terminal/SSH pane at selected directory |
| Open externally | Local-only system opener |

Safety rules:

- Permanent delete always requires confirmation.
- Remote delete is permanent from day one and must clearly say it cannot be undone.
- Local default destructive action is Move to Trash; explicit Delete Permanently is also available.
- File operations must validate paths are inside the tree root unless an action explicitly supports external paths.
- Failed file operations should surface in the relevant panel/pane and activity log.
- Remote file operations fail inline when helper context is unavailable.

Create and rename rules:

- New file/folder opens an empty inline name field.
- User must supply a name.
- Empty names, `/`, NUL, `.`, and `..` are invalid.
- Ibudo does not auto-generate `untitled` names.
- Name conflicts show inline error and keep the field active.
- Return commits; Escape cancels.
- Blur commits only if the name changed and is valid.
- After success, refresh the parent directory and select the created/renamed item.

Movement rules:

| Action | Local | Remote |
| --- | --- | --- |
| Cut/copy/paste files | day one | deferred |
| Drag/drop within tree | day one | deferred |
| Duplicate | deferred | deferred |
| Drag local file into remote tree | deferred | deferred |
| Drag remote file out | deferred | deferred |
| Copy/insert paths | day one | day one |

Path insertion rules:

- Insert Path sends shell-escaped absolute paths to the target terminal/SSH.
- Insert Relative Path sends shell-escaped paths relative to the file tree root.
- Copy Path and Copy Relative Path copy plain strings, not shell-escaped strings.
- Multi-select insertion sends space-separated shell-escaped paths.
- Target is the most recent focused terminal/SSH pane in the current workspace tab.
- If no target exists, show an inline/command error.
- Local paths may be inserted into SSH panes and remote paths may be inserted into local terminals; insertion is text only.
- Insert never sends Enter.

File preview behavior:

| File type | Preview behavior |
| --- | --- |
| Text/code | Read-only text preview with byte/line caps |
| Markdown | Read-only rendered preview, with source toggle later |
| Image | Native image preview |
| PDF | Native/QuickLook preview where practical |
| Audio/video | Native media/QuickLook preview where practical |
| CSV/structured text | Text preview first; richer table preview can come later |
| Binary/unknown | Metadata and open externally |
| Too large | Metadata and open externally |

Preview limits:

- Text previews must have byte and line caps.
- Range loading should be supported for future large-file and context features.
- Binary detection should happen before loading entire files.
- Large files should not be eagerly loaded into memory.
- Preview failures should show an explicit reason.

Remote behavior:

- Remote file tree requires the SSH remote capability layer.
- Remote preview requires explicit remote file read support.
- Remote tree uses `ibudo-remote` RPC, not ad hoc SSH commands.
- Day-one remote refresh is manual plus refresh after Ibudo-triggered operations.
- Remote `fs.watch` is deferred.
- Remote capability absence is a degraded feature state, not an SSH terminal failure.
- Plain SSH sessions do not get remote file tree.

Day-one remote helper filesystem RPC:

| Method | Purpose |
| --- | --- |
| `fs.home` | Return remote home directory |
| `fs.list` | List directory entries |
| `fs.stat` | Fetch metadata |
| `fs.read` | Read preview content |
| `fs.create` | Create empty file |
| `fs.mkdir` | Create folder |
| `fs.rename` | Rename within the same parent |
| `fs.delete` | Permanent delete, recursive when confirmed |

Remote helper constraints:

- Paths are absolute remote paths.
- `fs.rename` is rename-only day one, not arbitrary move.
- `fs.delete` supports multiple paths and returns per-path failures.
- The app confirms delete before calling helper; helper does not prompt.
- Helper validates absolute paths and rejects relative paths, NUL, empty paths, and invalid names.

Root and follow behavior:

- File tree panel follows focused terminal/SSH cwd.
- Remote helper `hello.home` is the root until trusted remote cwd is known.
- If the user manually changes root, auto-follow pauses until they choose Follow Pane CWD.
- File tree pane captures root/helper/session at creation.
- On helper reconnect, restore selected root if it still exists; otherwise fallback to cwd, then home.

Refresh and stale behavior:

- Local trees use native filesystem watchers where practical.
- Refreshes are coalesced.
- Remote trees refresh manually and after Ibudo-triggered operations.
- Expanded paths are preserved if they still exist.
- Selection is preserved if path still exists; otherwise moves to nearest existing parent.
- Preview pane for a missing file shows stale/missing state.

Filtering and search:

- Filter loaded tree by name/path.
- Hide dotfiles.
- Hide ignored/noise files.
- Show only changed files locally; remote changed-only waits for remote git support.
- Fuzzy file search is scoped to the current tree root.
- Full content search is not day one.
- Remote search runs over loaded entries only.
- Heavy/noise directories are pruned.
- Search results are capped.
- Selected path and ancestors stay visible even if filters would hide them.

Default pruned/noise entries (`files.noise` in `config.toml` replaces this list):

```text
.DS_Store
.build
.cache
.git
.next
.svelte-kit
.swiftpm
build
dist
node_modules
target
vendor
```

Context menu and command palette actions:

| Action | Availability |
| --- | --- |
| Open Preview | local and remote |
| New File | local and remote |
| New Folder | local and remote |
| Rename | local and remote |
| Move to Trash | local only |
| Delete Permanently | local and remote |
| Copy Path | local and remote |
| Copy Relative Path | local and remote |
| Insert Path | local and remote |
| Insert Relative Path | local and remote |
| Open Terminal/SSH Here | local and remote |
| Refresh | local and remote |
| Toggle Dotfiles | local and remote |
| Toggle Ignored/Noise | local and remote |
| Toggle Changed Only | local only until remote git exists |
| Cut/Copy/Paste Files | local only |
| Reveal in Finder | local only |
| Open Externally | local only |

Preview pane behavior:

- Single click selects only.
- Enter or double click opens file preview pane.
- Opening the same path focuses the existing preview pane instead of duplicating it.
- File preview pane captures path and location at open time.
- Directory open expands/collapses in the tree.
- Remote preview requires helper; if helper disconnects, preview shows remote context unavailable.

Reference lessons:

- Zed separates worktree scanning, snapshots, local/remote worktrees, ignored/private files, and project panel UI.
- Zed's project panel actions include create, rename, trash/delete, copy/paste, reveal, system open, terminal open, and split open.
- Warp's remote file tree protocol uses navigation requests, file tree fetches, chunked responses, and incremental update pushes.
- Warp's text file reader supports byte budgets, line ranges, line counts, and binary fallback.
- Warp separates file target routing between markdown, code, text, external editor, system default, and binary/system generic.
- muxy's Swift file tree state is a useful baseline for lazy children, expanded paths, selection, filters, Git markers, and watcher refresh.
- muxy's file search shows the value of pruning heavy directories and capping candidate/result counts.
