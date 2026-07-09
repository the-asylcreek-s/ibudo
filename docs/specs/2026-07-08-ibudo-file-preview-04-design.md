# Ibudo File Preview 04 Design

Date: 2026-07-08
Task: `file-preview.04: File Watching And Preview Refresh`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The catalog, completion tracker, completed file-preview/file-tree work, terminal
metadata docs, runtime trace policy, testing strategy, current runtime APIs, and
local references answer the product questions. The remaining ambiguities are
implementation choices, resolved here:

- Watch the selected workspace tab's active local Files root only while the
  Files panel is visible.
- Watch the selected workspace tab's focused/command-target local file-preview
  pane, not every background preview pane.
- Refresh hidden or newly focused surfaces lazily by reconciling them when they
  become visible or focused.
- Treat stale preview content as existing content during a refresh plus
  generation-checked stale-result discard. Deleted files use the existing
  missing-file state.
- Do not follow renames or moves for preview panes. A preview captures its
  original path; if that path disappears after a rename, the pane shows the
  existing missing-file state.
- Manual refresh remains immediate. User-invoked `file_tree.refresh` and
  `file_preview.refresh` actions do not wait for watcher debounce.
- Use existing `.fileTree` Activity Event category for both tree and preview
  watcher failures in this task, with pane/panel scope distinguishing the
  affected surface.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `file-preview.04`.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed
  `terminal.05`, `file-preview.01`, `file-preview.02`, and `file-preview.03`.
- `docs/architecture-decisions/09-file-tree-and-file-preview-architecture.md`
  and `docs/architecture-decisions/23-testing-strategy.md`.
- `docs/specs/2026-06-30-ibudo-file-preview-01-design.md`.
- `docs/specs/2026-07-01-ibudo-file-preview-02-design.md`.
- `docs/specs/2026-07-08-ibudo-file-preview-03-design.md` and completion
  evidence.
- Current code around `FilePreviewRuntimeStore`, `FilePreviewRuntimeModel`,
  `LocalFilePreviewService`, `FileTreeRuntimeStore`, `FileTreeRuntimeModel`,
  `LocalFileTreeService`, `RuntimeLaunchBootstrap`, and Activity Events.
- Local references under
  `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`.

## Decision

Add a local file-watch refresh layer that observes the currently relevant local
filesystem scopes, coalesces bursts, and routes refreshes through the completed
file-tree and file-preview runtimes:

```text
local filesystem event
  -> local watcher service
  -> keyed coalescing refresh coordinator
  -> FileTreeRuntimeModel.refresh(path:)
  -> FilePreviewRuntimeStore.refresh(paneID:)
  -> existing generation checks, loaders, UI states, traces, and activity paths
```

The watcher layer is not a new file tree, preview loader, action handler, index,
or Git refresh system. It is a scheduler for the existing refresh APIs.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Selected-tab watcher coordinator over existing runtimes | Selected | Satisfies the catalog with minimal state, avoids background watchers for hidden tabs, and reuses current generation-checked refresh paths. |
| Watch every open local Files root and preview pane | Rejected for `.04` | More complete, but broadens lifecycle, resource, and stale-state behavior beyond the exit criteria. |
| Route watcher refresh through `ActionDispatcher` actions | Rejected | `file_tree.refresh` and `file_preview.refresh` are user-command receipts with active-context validation. Background watcher refreshes need internal runtime receipts and traces. |
| Polling-only refresh | Rejected | It avoids FSEvents complexity but wastes work and does not satisfy file-change-driven refresh. |

## Scope

Included:

- Add local filesystem watch contracts for changed, created, removed, rescan,
  unknown, start failure, and stream failure events.
- Add a local watch service hidden behind an `AsyncStream`-style interface.
- Add a refresh coordinator that owns watcher lifetimes, event coalescing,
  in-flight/pending refresh keys, and lifecycle cleanup.
- Watch the active visible Files panel's local root for the selected workspace
  tab.
- Watch the focused/command-target local file-preview pane for the selected
  workspace tab.
- Coalesce bursts before refreshing tree directories or preview panes.
- Refresh the nearest loaded parent directory for changed paths where possible.
- Fall back to refreshing root plus still-expanded loaded directories for rescan
  or broad/uncertain events.
- Refresh a focused preview pane when its watched file changes, is recreated, or
  is deleted.
- Surface watcher startup and stream failures through runtime traces and Activity
  Events.
- Keep all expensive filesystem reads off the UI thread by reusing existing
  services.

Excluded:

- Local file search, fuzzy lookup, content search, or SQLite file index records.
  That is `file-preview.05`.
- Git status badges, Git refresh coordination, ignored-file truth from Git, or
  repository watcher ownership. That remains `git-changes.06` and related Git
  tasks.
- Remote file tree, SFTP reads, remote previews, remote file watching, or SSH
  helper filesystem events.
- File creation, rename, delete, move, copy, paste, drag/drop, trash, or
  destructive confirmations.
- Composer chips, selected-line chips, attachments, or file-preview selection
  transfer.
- Terminal path linkification, OSC hyperlink routing, path-under-cursor parsing,
  or terminal Cmd-click behavior.
- Editing, saving, formatting, code intelligence, conflict resolution, or
  external editor preference UI.
- Durable persistence of watcher subscriptions, event queues, cached directory
  listings, or preview content.

## Route Through Completed Work

Use completed work directly:

- Tree refresh calls `FileTreeRuntimeModel.refresh(path:)` on the selected tab's
  current model.
- Preview refresh calls `FilePreviewRuntimeStore.refresh(paneID:)`.
- Existing `LocalFileTreeService.list` keeps directory listing and stat work off
  the main actor.
- Existing `LocalFilePreviewService.load` keeps preview reads and type
  resolution off the main actor.
- Existing file-tree request identity discards stale tree results.
- Existing file-preview request identity discards stale preview results.
- Existing file-preview loading states handle missing, unreadable, binary,
  unsupported, oversized, and ready states.
- Completed `terminal.05` metadata remains upstream of the `.03` Files root
  context. The watcher consumes the selected local root already resolved by the
  Files panel; it must not infer cwd from terminal process state itself.
- Existing sidebar mode, tab selection, and pane focus facts decide watch scope.
- Existing `RuntimeTraceRecorder` and `ActivityEventStore` carry diagnostics.

Do not change `file_tree.open_preview`, `file_preview.open`, preview read caps,
Quick Look behavior, file tree actions, or session restore payloads for this
task.

## Watch Contracts

Add small value types, preferably in the file-preview/file-tree ownership area:

```text
LocalFileWatchScope
  treeRoot(workspaceID, workspaceTabID, rootPath, sourcePaneContentID)
  previewPane(workspaceID, workspaceTabID, paneID, location)

LocalFileWatchEvent
  scope
  changedPaths
  kind: changed | created | removed | rescan | unknown
  generation
  emittedAt

LocalFileWatchFailure
  scope
  reason: startFailed | streamFailed | invalidPath | unavailable
  diagnosticCode
  message

FileWatchRefreshKey
  treeDirectory(workspaceTabID, rootPath, directoryPath)
  previewPane(paneID, filePath)
```

Paths in watch contracts are local absolute paths only. Remote paths, relative
paths without a trusted root, NUL bytes, and paths outside the active root are
rejected before watcher creation.

`rescan` is first-class. Filesystem watchers can lose exact event detail or
report broad directory changes. A rescan event means "refresh the root and
currently expanded loaded directories", not "scan the whole tree".

## Watch Lifecycle

The coordinator owns all active watcher subscriptions.

Files panel watcher:

- Start when the selected workspace tab has the Files sidebar visible, the
  active mode is `.files`, and `FileTreeRuntimeModel.state.rootContext` is a
  local root.
- Stop when the selected tab changes, the Files sidebar hides, the active mode
  changes, the root retargets, the model closes, or the app tears down.
- If the Files panel becomes visible after being hidden, reconcile the root and
  trigger one normal refresh before starting the watcher.
- Do not keep watchers active for hidden sidebars or background workspace tabs.

Preview watcher:

- Start when the selected workspace tab's selected/command-target pane is a
  local `.filePreview` pane with a valid `FilePreviewPaneContext`.
- Stop when focus/command target leaves that pane, the pane closes, the selected
  tab changes, the preview context path changes, or the app tears down.
- Watch the file path with nearest-existing-ancestor recovery so delete/recreate
  flows can still produce refresh events.
- If a preview pane becomes focused after being hidden or backgrounded, trigger
  one normal refresh before starting the watcher.

The coordinator must cancel consumer tasks and stop watcher objects explicitly.
Watcher state is runtime-only and not persisted.

## Coalescing And Refresh

Use a bounded leading-edge throttle, initially 250-300 ms. During a sustained
storm, emit at most one refresh per key per window; do not wait indefinitely for
the filesystem to settle.

Use keyed in-flight handling:

- One queued or active refresh per `FileWatchRefreshKey`.
- New events for an active key merge into one pending value.
- When the active refresh completes, process the latest pending value once.
- Stale model identity checks remain the final safety gate.
- Provide deterministic test hooks to drain a refresh key.

Tree routing:

- For a changed file under a loaded directory, refresh the nearest loaded parent
  directory.
- For a changed directory that is loaded or expanded, refresh that directory.
- For create, remove, rename-like, or unknown events, refresh the nearest loaded
  parent directory when it can be identified.
- For rescan or broad root events, refresh the root and currently expanded loaded
  directories.
- Never enumerate the whole root solely because a watch event arrived.

Preview routing:

- Refresh the focused preview pane when the event is for the watched file, its
  parent, or a broad/rescan event for its watched ancestor.
- Keep existing preview content visible while the refresh is loading.
- If the file was deleted, `LocalFilePreviewService` must resolve the refresh as
  missing and the existing preview UI shows the missing-file state.
- If the file was renamed or moved, keep the captured original path and show
  missing for that path. Following renames belongs to a future file-operation or
  editor-style task, not watcher refresh.
- If a refresh result returns after the pane closes or retargets, existing
  generation checks discard it.

## Watcher Service

The production watcher should use macOS-native primitives behind a narrow
protocol:

- Recursive root watcher: FSEvents with file-level events for local tree roots.
- Single file watcher: DispatchSource/kqueue-style file descriptor events plus
  nearest-existing-ancestor recovery for preview files.
- Consumer-facing API: `AsyncStream<LocalFileWatchEvent>` plus explicit `stop()`.
- Callbacks on watcher queues must be non-blocking.
- Expensive directory and preview reads are not performed by the watcher.
- Test watcher: deterministic fake stream and clock, no real FSEvents.

The service can live under `IbudoServices/FileWatch` if the target can own the
macOS filesystem primitive cleanly. If target ownership makes that awkward, keep
the primitive in `Ibudo/FileWatch` behind the same protocol and keep pure routing
contracts outside the app target.

## UI Behavior

No new persistent watcher UI is required.

Files panel:

- Existing loading states may appear when a watched directory refreshes.
- Existing selection and expansion preservation rules still apply.
- If an expanded directory or selected path disappears, existing nearest-valid
  ancestor behavior should apply.
- Watcher failures should not blank the tree. Show the last loaded tree state
  where possible and surface the failure through diagnostics/activity.

Preview pane:

- Existing content stays visible while a watcher refresh is pending.
- Refresh success updates the visible preview content and persisted lightweight
  metadata through the existing context update path.
- Deleted files show the existing missing-file state.
- Unreadable or unsupported replacement files show the existing explicit state.
- No save/edit/conflict affordance is added.

## Diagnostics And Activity

Trace routine watcher behavior, but keep Activity Events for user/debug-visible
failures.

Runtime trace names:

```text
file.watch.subscription_started
file.watch.subscription_stopped
file.watch.subscription_failed
file.watch.event_received
file.watch.refresh_enqueued
file.watch.refresh_coalesced
file.watch.refresh_started
file.watch.refresh_completed
file.watch.refresh_failed
file.watch.refresh_stale_discarded
```

Trace attributes may include workspace ID, workspace tab ID, pane ID, panel mode,
watch scope, refresh key, generation, event kind, changed-path count, coalesced
event count, duration, and diagnostic code. Paths must use existing
home-relative/redacted formatting, not raw unbounded strings.

Activity Events:

- `file_tree.watcher.failed` for Files panel watcher startup or stream failures.
- `file_preview.watcher.failed` for preview watcher startup or stream failures.
- `file_tree.watcher.refresh_failed` only when a watcher-triggered tree refresh
  fails in a way visible to the selected tab.
- `file_preview.watcher.refresh_failed` only when a watcher-triggered focused
  preview refresh fails outside ordinary missing/unreadable states.

Use category `.fileTree` for this task and distinguish scope with:

- panel failures: `scopeType = .panel`, `scopeID = "files"`.
- preview failures: `scopeType = .pane`, `paneKind = .filePreview`, and the
  affected pane ID.

Deduplicate failure activity by watch scope and diagnostic code until a
successful watcher refresh or subscription restart clears the failure key.

Diagnostics must not record file contents, directory contents, terminal output,
raw provider payloads, credentials, unbounded paths, or symlink-expanded secret
paths.

## Persistence And Restore

Watcher subscriptions, pending events, refresh queues, and failure-dedup keys are
runtime-only.

Do not persist:

- watcher scopes
- event generations
- refresh queues
- cached file contents
- directory listings
- loaded stat results
- expanded paths or selected paths beyond existing `.03` runtime behavior

On app restore, preview panes and the Files sidebar use existing restore and
reconcile paths. Watchers start only after the corresponding selected visible or
focused local surface exists again.

## Testing

Use the cheapest reliable layer.

SwiftPM or pure unit tests:

- watch scope value equality and invalid-path rejection
- event-to-refresh-key routing
- nearest loaded parent selection for tree refresh
- rescan fallback to root plus expanded loaded directories
- keyed coalescing, in-flight pending rerun, and drain-key behavior
- failure deduplication by scope and diagnostic code

Component/runtime tests:

- selected visible Files panel starts a root watcher and hidden/background Files
  panels do not.
- root retarget stops the old watcher and starts the new one.
- watcher events refresh the affected loaded parent directory without scanning
  the whole tree.
- broad rescan refreshes root plus expanded loaded directories only.
- focused preview watcher refreshes through `FilePreviewRuntimeStore.refresh`.
- deleted focused preview file resolves to the existing missing state.
- watcher startup/stream failures append Activity Events with redacted metadata.
- watcher consumer tasks are cancelled when tab/pane/model/app lifecycle ends.

Real FSEvents tests:

- Keep them serialized and isolated from fast unit suites.
- Prefer fake event streams for most behavior.
- If a real watcher test is needed, use a temporary directory, a deterministic
  timeout, and cleanup every temp path after the test.

Verification commands should stay focused:

```sh
just swiftpm-test
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
just focused-test IbudoComponentTests IbudoComponentTests/FilePreviewRuntimeModelTests
git diff --check
```

Broader `just build-debug-app` is appropriate before completion because this
touches app runtime wiring.

## Exit Criteria Mapping

| Catalog criterion | Design answer |
| --- | --- |
| File changes coalesce refreshes. | The watcher coordinator uses a bounded throttle and keyed in-flight/pending refresh handling. |
| Focused preview updates or shows stale/deleted state. | The selected tab's focused local preview pane is watched and refreshed through `FilePreviewRuntimeStore.refresh`; old content remains during loading and deleted files resolve to the existing missing state. |
| Watcher failures are visible in activity diagnostics. | Watcher startup, stream, and visible refresh failures emit file-tree category Activity Events with panel or pane scope and redacted metadata. |
| UI thread does not run expensive scans. | Watcher callbacks are non-blocking, refresh scheduling runs on main only for model coordination, and existing tree/preview services keep filesystem reads off-main. |

## Completion Evidence

`file-preview.04` is complete when implementation evidence shows:

```text
Selected visible local Files roots install watcher-backed refresh and stop on hide, retarget, tab switch, and teardown.
Watcher events refresh loaded tree directories through existing FileTreeRuntimeModel APIs with coalescing and stale-result safety.
The selected tab's focused local preview pane refreshes after file changes and shows the existing missing state after deletion.
Watcher startup or stream failures are visible in Activity Events and runtime traces with redacted paths.
Expensive filesystem listing and preview reads remain off the UI thread.
Focused pure/runtime/component tests pass, real watcher tests are serialized if used, and build-debug-app passes.
The completion tracker links the design, plan, and completion evidence.
```
