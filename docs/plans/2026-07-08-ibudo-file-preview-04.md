# Ibudo File Preview 04 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Implement `file-preview.04` as runtime-only local file watching that coalesces filesystem changes and refreshes the selected visible Files root plus the selected tab's focused local file-preview pane through existing refresh APIs.

**Architecture:** Add pure watch contracts and routing policy, add a narrow macOS local watcher service behind an async stream interface, then wire a runtime coordinator that owns watcher lifetimes, coalescing, in-flight refresh keys, diagnostics, and cleanup. The coordinator schedules existing file-tree and file-preview refreshes; it does not become a new tree loader, preview reader, action dispatcher, index, Git service, or file-operation layer.

**Tech Stack:** Swift 6, Swift Concurrency, Foundation, Darwin/CoreServices or Dispatch filesystem primitives, `IbudoCore`, `IbudoServices`, `Ibudo`, `IbudoStorage`, `IbudoDiagnostics`, SwiftPM tests, XCTest component tests, XcodeGen `project.yml`, `just`.

**Source Spec:** `docs/specs/2026-07-08-ibudo-file-preview-04-design.md`

---

## Repo Reconciliation

- Verified: `docs/specs/2026-06-02-ibudo-task-catalog.md` defines `file-preview.04` as local file watching and preview refresh, depends on `file-preview.03` and `terminal.05`, and has exit evidence for coalescing, focused preview stale/deleted handling, activity diagnostics, and avoiding UI-thread scans.
- Verified: `docs/specs/2026-06-02-ibudo-task-completion.md` marks `file-preview.03` complete and `file-preview.04` not started.
- Verified: `FileTreeRuntimeModel.refresh(path:)` already refreshes one directory through `LocalFileTreeService.list` and preserves stale-result safety through request identity checks.
- Verified: `FilePreviewRuntimeStore.refresh(paneID:)` already refreshes a preview pane through `FilePreviewRuntimeModel.refresh()` and updates persisted lightweight preview metadata through the existing context update path.
- Verified: `LocalFileTreeService.list` runs listing work in a detached task and records whether it executed on the main thread.
- Verified: `LocalFilePreviewService.load` currently lives in `Ibudo/FilePreview/LocalFilePreviewService.swift`, runs preview reads in a detached task, and resolves deleted paths as `.missing`.
- Verified: file-tree runtime state exposes `rootContext`, `directoryStates`, `expandedEntryIDs`, selected entry state, filters, and request generations needed for watcher routing.
- Verified: selected-tab action context and pane focus state are available through `IbudoRuntime.currentActionContext()`, `ActionContextSnapshot.keyboardOwnerPane`, `commandDeliveryTargetPane`, `selectedPane`, and `workspaceTab.focusState.selectedPaneContentID`.
- Verified: Activity Events already have category `.fileTree`, scope types `.panel` and `.pane`, pane kind `.filePreview`, and redaction through `ActivityEventStore`.
- Verified: current file-tree listing failures already append `.fileTree` Activity Events scoped to the visible Files panel.
- Verified: runtime traces use `RuntimeTraceRecorder`, and file-tree paths already use `LocalFileTreeDiagnostics.displayPath(_:)` for home-relative and redacted path strings.
- Verified: no production local file watcher or FSEvents abstraction currently exists under `Ibudo`, `IbudoCore`, `IbudoServices`, or their tests.
- Verified: SwiftPM targets in `Package.swift` are path-based. New SwiftPM tests under existing `SwiftPMTests/<TargetName>SwiftPMTests/` directories do not require target membership changes.
- Verified: production Xcode targets in `project.yml` include source directories recursively. New app/service source files under existing target directories do not require explicit source membership unless a new framework dependency is added.
- Verified: `IbudoComponentTests` has an explicit source list in `project.yml`. New component test files under `IbudoTests` must be added to `IbudoComponentTests`, excluded from `IbudoUnitTests` when app-host behavior is required, and followed by `just generate`.

## Local Command Policy

- Do not commit unless explicitly requested.
- Prefer SwiftPM tests for pure watch contracts, routing, coalescing, diagnostics, and service behavior.
- Use repo `just` recipes for Xcode checks so shared DerivedData, serial execution, and `-enableCodeCoverage NO` are preserved.
- Use `just focused-test <scheme> <test-selector>` for runtime bootstrap, app-host, and component checks.
- Run `just generate` only after `project.yml` changes.
- Run `just build-debug-app` before completion because this task wires app runtime lifecycle and macOS filesystem primitives.
- Run `git diff --check` before completion.
- Tests can take at least two minutes; keep focused selectors while iterating.
- Do not put reusable build state under `/private/tmp`. Remove disposable `/private/tmp/ibudo-*` paths created by watcher tests unless the user explicitly asks to preserve them.

## File / Ownership Map

- Create: `IbudoCore/FileWatch/LocalFileWatchContracts.swift`
  Owns pure watch scopes, event kinds, failures, generations, changed-path payloads, and refresh-key value types.
- Create: `IbudoCore/FileWatch/FileWatchRoutingPolicy.swift`
  Owns local path validation for watch scopes, event-to-refresh-key routing, nearest loaded parent selection, rescan fallback selection, and preview event matching.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/LocalFileWatchContractSwiftPMTests.swift`
  Proves Codable/equality/hash stability, local-only path rejection, scope identity, and failure values.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/FileWatchRoutingPolicySwiftPMTests.swift`
  Proves nearest loaded parent routing, expanded-directory rescan routing, preview event matching, root-boundary rejection, and unknown/broad event behavior.
- Create: `IbudoServices/FileWatch/LocalFileWatchService.swift`
  Preferred location for the production watcher protocol and local macOS implementation. Owns `AsyncStream` creation, recursive root watching, single-file watching, start failure reporting, stream failure reporting, explicit stop, and non-blocking callbacks.
- Create: `IbudoServices/FileWatch/FileWatchCoalescer.swift`
  Owns keyed throttle windows, in-flight and pending refresh-key state, latest-event merging, and deterministic drain hooks.
- Create: `IbudoServices/FileWatch/FileWatchDiagnostics.swift`
  Owns bounded trace and activity metadata builders for watch scopes, event kinds, changed-path counts, durations, and diagnostic codes.
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/LocalFileWatchServiceSwiftPMTests.swift`
  Proves fake stream behavior, invalid scope failure, stop idempotency, cancellation, nearest-existing-ancestor recovery contract, and no filesystem reads in callbacks.
- Test: `IbudoTests/FileWatchProductionSmokeTests.swift`
  Owns dedicated serial, isolated production watcher smoke coverage for root and preview watchers only.
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/FileWatchCoalescerSwiftPMTests.swift`
  Proves 250-300 ms throttle behavior, one active refresh per key, pending rerun after active completion, sustained storm boundedness, and deterministic drain-key hooks.
- Create: `Ibudo/FileWatch/FileWatchRefreshCoordinator.swift`
  Owns selected-surface subscription lifecycle, lazy reconcile refreshes, runtime refresh dispatch, trace emission, Activity Event emission and deduplication, watcher task cancellation, and app teardown cleanup.
- Modify: `Ibudo/FileTree/FileTreeRuntimeModel.swift`
  Add only the minimum read-only helper needed by watcher routing if direct state inspection would duplicate private model knowledge. Acceptable helpers include loaded-directory paths or loaded-directory identity lookup.
- Modify: `Ibudo/FilePreview/FilePreviewRuntimeStore.swift`
  Only if the coordinator needs a read-only selected preview context helper that cannot be derived from `model(for:)` and the selected action context.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Instantiate and own the watch refresh coordinator, pass fake watcher/coalescer hooks for tests, reconcile subscriptions after tree/preview runtime reconciliation, and stop subscriptions during lifecycle cleanup.
- Modify: `Package.swift`
  Required only if the selected watcher service target needs an explicit linked framework such as CoreServices for SwiftPM builds.
- Modify: `project.yml`
  Required if adding new component test files or if the selected watcher service target needs an explicit SDK dependency.
- Generated: `Ibudo.xcodeproj/project.pbxproj`
  May change after `just generate` if `project.yml` changes.
- Test: `IbudoTests/FileWatchRefreshCoordinatorTests.swift`
  Preferred component coverage location for lifecycle wiring, fake watcher events, runtime refresh calls, lazy visible/focus refresh, activity diagnostics, and cancellation.
- Test: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`
  Extend only for selected visible Files panel watcher behavior that belongs with existing Files runtime bootstrap coverage.
- Test: `IbudoTests/RuntimeLaunchBootstrapFilePreviewTests.swift`
  Extend only for focused preview watcher behavior that belongs with existing preview runtime bootstrap coverage.
- Create: `docs/specs/2026-07-08-ibudo-file-preview-04-completion.md`
  Owns final completion evidence after implementation.
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`
  Mark `file-preview.04` complete only after final verification passes and the completion document exists.

## Explicit Non-Goals

- Do not add local file search, fuzzy lookup, content search, SQLite file index records, or search-result persistence.
- Do not add Git status badges, Git refresh coordination, ignored-file truth from Git, repository watchers, diffs, staging, or changed-only filtering.
- Do not add remote file tree, SFTP reads, remote previews, remote file watching, SSH helper filesystem events, or remote path support.
- Do not add file creation, rename, delete, move, copy, paste, drag/drop, trash, destructive confirmations, or file-operation UI.
- Do not follow renames or moves for preview panes. A preview pane keeps its captured original path and shows the existing missing-file state when that path disappears.
- Do not add composer chips, selected-line chips, attachments, composer target changes, or file-preview selection transfer.
- Do not add terminal path linkification, OSC hyperlink routing, path-under-cursor parsing, terminal Cmd-click behavior, or "open terminal here".
- Do not add editing, saving, formatting, code intelligence, conflict resolution, external editor preference UI, or browser-like preview behavior.
- Do not persist watcher scopes, event generations, refresh queues, failure-dedup keys, cached directory listings, stat results, or preview contents.
- Do not change `file_tree.open_preview`, `file_preview.open`, preview read caps, Quick Look behavior, existing file-tree manual actions, or session restore payloads.

## Contract Values

Watch scopes:

- `LocalFileWatchScope.treeRoot(workspaceID, workspaceTabID, rootPath, sourcePaneContentID)`
- `LocalFileWatchScope.previewPane(workspaceID, workspaceTabID, paneID, location)`

Watch events and failures:

- `LocalFileWatchEvent` carries `scope`, `changedPaths`, `kind`, `generation`, and `emittedAt`.
- Event kinds are `changed`, `created`, `removed`, `rescan`, and `unknown`.
- `LocalFileWatchFailure` carries `scope`, `reason`, `diagnosticCode`, and `message`.
- Failure reasons are `startFailed`, `streamFailed`, `invalidPath`, and `unavailable`.

Refresh keys:

- `FileWatchRefreshKey.treeDirectory(workspaceTabID, rootPath, directoryPath)`
- `FileWatchRefreshKey.previewPane(paneID, filePath)`

Path invariants:

- Watch contracts accept local absolute paths only.
- Reject remote paths, relative paths without a trusted root, NUL bytes, and malformed file URLs before watcher creation.
- Every watch scope has an active local root before watcher creation.
- For `treeRoot`, the active root is the selected visible Files root; tree scope validation and tree event routing reject paths outside that root.
- For `previewPane`, the active root is the pane's captured trusted local `LocalFileLocation` plus its nearest-existing-ancestor recovery scope; preview validation does not compare against the Files panel root unless the preview was opened from that tree.
- Preview event routing rejects paths outside the watched file, its parent, or the active recovery ancestor, while preserving broad/rescan events for that ancestor.
- Diagnostics and activity metadata use home-relative and redacted display paths, not raw unbounded strings.

Lifecycle:

- Watch the selected workspace tab's visible Files panel only when the sidebar is visible, active mode is `.files`, and the tree model has a local root context.
- Stop the Files watcher when selected tab changes, the sidebar hides, active mode changes, root retargets, model closes, or the app tears down.
- Watch the selected workspace tab's focused or command-target local `.filePreview` pane only.
- Stop the preview watcher when focus or command target leaves that pane, the pane closes, selected tab changes, preview context path changes, or the app tears down.
- When a hidden Files panel becomes visible, or a hidden/background preview becomes focused, trigger one normal refresh before starting that watcher.
- Hidden sidebars and background workspace tabs do not keep watchers active.

Refresh behavior:

- Manual `file_tree.refresh` and `file_preview.refresh` remain immediate and do not wait for watcher debounce.
- Watcher refreshes go directly through runtime APIs, not `ActionDispatcher`.
- Tree refresh uses `FileTreeRuntimeModel.refresh(path:)`.
- Preview refresh uses `FilePreviewRuntimeStore.refresh(paneID:)`.
- A changed file under a loaded directory refreshes the nearest loaded parent directory.
- A changed directory that is loaded or expanded refreshes that directory.
- Create, remove, rename-like, or unknown events refresh the nearest loaded parent directory when identifiable.
- Rescan and broad root events refresh the root and currently expanded loaded directories.
- Watch events never enumerate the whole root solely because the event arrived.
- Preview events refresh the focused preview pane when the event concerns the watched file, its parent, or a broad/rescan watched ancestor.
- Existing preview content remains visible while refresh is pending.
- Deleted preview files resolve through `LocalFilePreviewService` to the existing missing-file state.
- Existing generation/request identity checks remain the final stale-result gate.

## Dangerous Operations

- Watcher setup opens local watcher subscriptions and may open file descriptors for watched files or ancestors. It must not write, delete, rename, move, copy, or chmod any filesystem entry.
- `stop()` is idempotent and closes/cancels underlying streams, file descriptors, dispatch sources, and consumer tasks.
- Start failure leaves the current tree or preview state unchanged, records diagnostics, and does not retry in a tight loop.
- Stream failure stops the failed subscription, preserves the last loaded tree or current preview content when the existing runtime state supports it, records diagnostics, and waits for the next lifecycle reconcile or explicit restart path.
- Watcher-triggered refresh failures must not blank the tree outside existing runtime states. Existing last loaded tree state stays visible where the model already supports it.
- Stale watcher events after tab switch, root retarget, pane close, or preview retarget must be discarded without refreshing the old target.
- Real watcher smoke tests use temporary directories only, deterministic timeouts, explicit `stop()`, cleanup of every created temp path, and a dedicated serial, isolated focused test path outside normal fast SwiftPM coverage.

## Observability

- Emit runtime traces for:
  - `file.watch.subscription_started`
  - `file.watch.subscription_stopped`
  - `file.watch.subscription_failed`
  - `file.watch.event_received`
  - `file.watch.refresh_enqueued`
  - `file.watch.refresh_coalesced`
  - `file.watch.refresh_started`
  - `file.watch.refresh_completed`
  - `file.watch.refresh_failed`
  - `file.watch.refresh_stale_discarded`
- Trace attributes may include workspace ID, workspace tab ID, pane ID, panel mode, scope type, refresh key, generation, event kind, changed-path count, coalesced event count, duration, and diagnostic code.
- Trace attributes must not include file contents, directory contents, terminal output, raw provider payloads, credentials, unbounded paths, or symlink-expanded secret paths.
- Activity Event types:
  - `file_tree.watcher.failed` for Files panel watcher startup or stream failures.
  - `file_preview.watcher.failed` for preview watcher startup or stream failures.
  - `file_tree.watcher.refresh_failed` only when watcher-triggered tree refresh visibly fails for the selected tab.
  - `file_preview.watcher.refresh_failed` only when watcher-triggered focused preview refresh fails outside ordinary missing, unreadable, unsupported, binary, directory, or oversized states.
- Activity Events use category `.fileTree` for this task.
- Panel watcher events use `scopeType = .panel` and `scopeID = "files"`.
- Preview watcher events use `scopeType = .pane`, `paneKind = .filePreview`, and the affected pane ID.
- Deduplicate watcher failure activity by watch scope and diagnostic code until a successful watcher refresh or subscription restart clears the failure key.

## Task 1: Watch Contracts And Routing Policy

**Goal:** Define pure watch contracts and routing decisions that can be tested without real filesystem streams.

**Files / Ownership:**

- Create: `IbudoCore/FileWatch/LocalFileWatchContracts.swift`
- Create: `IbudoCore/FileWatch/FileWatchRoutingPolicy.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/LocalFileWatchContractSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/FileWatchRoutingPolicySwiftPMTests.swift`

**Contract Delta:**

- Add local-only watch scope, event, failure, generation, and refresh-key value types.
- Reject invalid watch paths before subscriptions are created.
- Map tree watch events to the nearest loaded parent, loaded/expanded changed directory, or root plus expanded loaded directories for rescan.
- Map preview watch events to the focused pane only when the watched file, parent, or watched ancestor is implicated.
- Preserve existing `LocalFileLocation`, `FileTreeRootContext`, `FileTreePanelState`, and `FilePreviewPaneContext` behavior.
- Explicit non-goal: no real watcher, coalescing timer, runtime store, Activity Event, UI, action descriptor, search, Git, remote file, or file mutation behavior in this task.

**Required Evidence:**

- Before implementation, `swift test --filter LocalFileWatchContractSwiftPMTests` is expected to fail because the contracts do not exist.
- After implementation, `swift test --filter LocalFileWatchContractSwiftPMTests` passes.
- After implementation, `swift test --filter FileWatchRoutingPolicySwiftPMTests` passes.
- Tests prove remote paths, relative paths, NUL bytes, malformed file URLs, and outside-root tree paths are rejected.
- Tests prove preview scopes use the captured trusted local `LocalFileLocation` and nearest-existing-ancestor recovery scope as their active root, without comparing against an unrelated Files panel root.
- Tests prove preview scopes still reject remote paths, relative paths, NUL bytes, malformed file URLs, and event paths outside the watched file, parent, or active recovery ancestor.
- Tests prove rescan selects root plus expanded loaded directories and does not imply whole-root enumeration.

**Implementation Guidance:**

- Keep value types `Sendable`, `Equatable`, `Hashable`, and `Codable` where they may cross runtime or diagnostics boundaries.
- Reuse `WorkspaceID`, `WorkspaceTabID`, `PaneContentID`, `PanelModeID`, `LocalFileLocation`, and `FileTreePolicy` instead of string-only path contracts.
- Keep routing policy lexical and state-based. Filesystem reads belong in existing services or the watcher primitive, not in core policy.

**Allowed Freedom:**

- Names can adapt to existing repo style if the contract values, invariants, and tests remain equivalent.
- Routing helpers can be split across files under `IbudoCore/FileWatch` if ownership remains pure and dependency direction stays `IbudoCore` only.

**Do Not Change:**

- `LocalFileLocation` validation semantics.
- `FileTreePolicy` row limiting, dotfile/static-noise filtering, or sort behavior.
- File-preview read limits or preview resolution states.
- Session payloads.

**Replan If:**

- Core watch contracts require dependencies outside `IbudoCore`.
- Event routing cannot be expressed from `FileTreePanelState` without adding filesystem reads.

## Task 2: Local Watch Service And Coalescer

**Goal:** Add a production local watcher interface plus deterministic coalescing that can be driven by fake streams in tests.

**Files / Ownership:**

- Create: `IbudoServices/FileWatch/LocalFileWatchService.swift`
- Create: `IbudoServices/FileWatch/FileWatchCoalescer.swift`
- Create: `IbudoServices/FileWatch/FileWatchDiagnostics.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/LocalFileWatchServiceSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/FileWatchCoalescerSwiftPMTests.swift`
- Test: `IbudoTests/FileWatchProductionSmokeTests.swift`
- Modify: `Package.swift` only if the chosen watcher primitive needs an explicit linked framework in SwiftPM.
- Modify: `project.yml` only if the chosen watcher primitive needs an explicit SDK dependency in Xcode or the dedicated production smoke test is added to `IbudoComponentTests`.

**Contract Delta:**

- Add a narrow protocol for starting a watch scope and receiving `AsyncStream` values for events or failures.
- Production tree root watcher uses a macOS-native recursive local watcher suitable for FSEvents-style directory streams.
- Production preview watcher uses single-file watching with nearest-existing-ancestor recovery so delete/recreate can still refresh.
- Watch callbacks are non-blocking and never run directory listing or preview reads.
- `stop()` cancels streams and releases underlying system resources once, even when called repeatedly.
- Coalescing uses a bounded leading-edge throttle of 250-300 ms.
- During a sustained storm, emit at most one refresh per key per window and never wait indefinitely for the filesystem to settle.
- Keyed in-flight handling allows one queued or active refresh per `FileWatchRefreshKey`; new events merge into one pending value and run once after active refresh completes.
- Explicit non-goal: no runtime store calls, Activity Events, UI changes, session persistence, search/indexing, Git, remote watching, or file mutation behavior in this task.

**Required Evidence:**

- Before implementation, `swift test --filter LocalFileWatchServiceSwiftPMTests` is expected to fail because the service protocol and fake stream do not exist.
- After implementation, `swift test --filter LocalFileWatchServiceSwiftPMTests` passes.
- After implementation, `swift test --filter FileWatchCoalescerSwiftPMTests` passes.
- `LocalFileWatchServiceSwiftPMTests` remains fake-stream coverage for normal fast service behavior; it does not run real production watcher smoke checks.
- `IBUDO_REAL_FILE_WATCHER_SMOKE=1 just focused-test IbudoComponentTests IbudoComponentTests/FileWatchProductionSmokeTests` passes through a dedicated serial, isolated focused path.
- The production smoke path uses temporary directories and files, deterministic timeouts, explicit `stop()`, and cleanup to prove the real local root watcher emits for one local file create/change/remove or rescan case.
- The production smoke path proves the `previewPane` watcher emits modify, delete, and recreate events through nearest-existing-ancestor recovery.
- If `Package.swift` or `project.yml` changes for framework linkage or smoke test membership, `swift test --filter LocalFileWatchServiceSwiftPMTests`, `IBUDO_REAL_FILE_WATCHER_SMOKE=1 just focused-test IbudoComponentTests IbudoComponentTests/FileWatchProductionSmokeTests`, and `just generate` pass.
- Tests prove no callback path performs a directory listing or preview load.

**Implementation Guidance:**

- Prefer `IbudoServices/FileWatch` for the primitive because the target already owns Foundation services and depends only on core and diagnostics.
- If CoreServices or another macOS primitive cannot be cleanly linked from `IbudoServices`, move only the production primitive under `Ibudo/FileWatch` behind the same protocol and keep pure contracts/coalescing in the lower targets.
- Use fake streams and a fake clock/scheduler for nearly all behavior tests.
- Keep fake streams for routing, failure, cancellation, and coalescing breadth. Keep production watcher smoke checks narrow, serial, isolated from normal fast suites, and repo-native; do not add broad watcher scripts.

**Allowed Freedom:**

- The exact macOS primitive can vary between FSEvents, DispatchSource, kqueue-style file descriptors, or a small combination, provided recursive root and single-file delete/recreate contracts hold.
- The coalescer may expose test-only drain hooks under internal access rather than public API.

**Do Not Change:**

- `LocalFileTreeService.list`.
- `LocalFilePreviewService.load`.
- Existing manual refresh action handlers.
- Existing file-tree action descriptors.

**Replan If:**

- The chosen primitive cannot emit delete/recreate or rescan-like signals for the watched scopes without polling.
- Linkage forces a new target or dependency direction that would couple `IbudoServices` to app runtime state.

## Task 3: Runtime Watch Refresh Coordinator

**Goal:** Add a runtime coordinator that owns active subscriptions, routes watcher events through coalescing, and refreshes existing tree/preview runtimes.

**Files / Ownership:**

- Create: `Ibudo/FileWatch/FileWatchRefreshCoordinator.swift`
- Discovery/Modify: `Ibudo/FileTree/FileTreeRuntimeModel.swift`
  First derive routing from existing `state`; add a minimal read-only loaded-directory helper only when deriving it externally would duplicate private model knowledge.
- Discovery/Modify: `Ibudo/FilePreview/FilePreviewRuntimeStore.swift`
  First derive selected preview context from `model(for:)` and action context; add a minimal read-only helper only when those current APIs cannot identify the watched preview pane.
- Test: `IbudoTests/FileWatchRefreshCoordinatorTests.swift`
- Modify: `project.yml` if `IbudoTests/FileWatchRefreshCoordinatorTests.swift` is added.
- Generated: `Ibudo.xcodeproj/project.pbxproj` if `project.yml` changes.

**Contract Delta:**

- Maintain at most one Files-panel tree subscription for the selected visible local Files root.
- Maintain at most one preview subscription for the selected tab's focused or command-target local file-preview pane.
- Stop stale subscriptions before starting replacements when tab, sidebar, root, pane, or context identity changes.
- Trigger one normal refresh before starting a watcher when a Files panel becomes visible or a preview pane becomes focused after being hidden or backgrounded.
- Route tree refresh keys to `FileTreeRuntimeModel.refresh(path:)`.
- Route preview refresh keys to `FilePreviewRuntimeStore.refresh(paneID:)`.
- Keep existing content visible during watcher-triggered preview refresh loading.
- Treat ordinary deleted, unreadable, unsupported, binary, directory, and oversized preview results as existing preview states, not watcher refresh failures.
- Discard stale watcher events after root retarget, pane close, selected tab switch, or preview context change.
- Explicit non-goal: do not dispatch `file_tree.refresh` or `file_preview.refresh` actions from watcher events.

**Required Evidence:**

- Before implementation, `just focused-test IbudoComponentTests IbudoComponentTests/FileWatchRefreshCoordinatorTests` is expected to fail if the new test file is added before the coordinator exists.
- After implementation, `just focused-test IbudoComponentTests IbudoComponentTests/FileWatchRefreshCoordinatorTests` passes.
- Tests prove selected visible Files panel starts a root watcher and hidden or background Files panels do not.
- Tests prove a hidden Files panel becoming visible calls `FileTreeRuntimeModel.refresh(path:)` exactly once for the current root before starting the root watcher.
- Tests prove root retarget stops the old watcher and starts the new watcher.
- Tests prove changed-file events refresh only the affected loaded parent directory.
- Tests prove broad rescan refreshes root plus expanded loaded directories only.
- Tests prove a focused local `.filePreview` pane starts exactly one preview watcher and refreshes through `FilePreviewRuntimeStore.refresh(paneID:)`.
- Tests prove a local `.filePreview` pane that is the command delivery target starts exactly one preview watcher, refreshes through `FilePreviewRuntimeStore.refresh(paneID:)`, and stops when command target changes.
- Tests prove a selected but not focused and not command-target local file-preview pane does not start or retain a preview watcher.
- Tests prove fake watcher bursts for the same refresh key are coalesced at the coordinator boundary before calling tree or preview refresh APIs: one refresh per throttle window, plus one latest pending rerun after an active refresh completes.
- Tests prove manual `file_tree.refresh` and `file_preview.refresh` actions bypass watcher coalescing and call the existing refresh path immediately.
- Tests prove a hidden or backgrounded preview pane becoming focused calls `FilePreviewRuntimeStore.refresh(paneID:)` exactly once before starting the preview watcher.
- Tests prove a watcher-triggered focused or command-target preview refresh keeps previous ready content visible while the refresh is held pending, then transitions to updated content after success or the existing missing state after deletion.
- Tests prove deleted focused or command-target preview file resolves to the existing missing state.
- Tests prove late watcher-triggered preview refresh results after pane close or preview retarget are discarded by existing generation/request identity checks and do not overwrite the new or closed target.
- Tests prove consumer tasks are cancelled when tab, pane, model, or app lifecycle ends.

**Implementation Guidance:**

- Keep runtime coordination on the main actor and keep watcher callbacks off the main actor except for scheduling concise state updates.
- Use generation/scope identity from watch events and current runtime state before calling refresh.
- Prefer direct runtime methods over action dispatch because watcher refreshes are internal receipts, not user-command receipts.
- Keep fake watcher and fake coalescer injection available through bootstrap test seams.

**Allowed Freedom:**

- The coordinator can own coalescing directly or delegate to `FileWatchCoalescer`, as long as tests prove the same keyed behavior.
- Preview watcher source can use `keyboardOwnerPane` and `commandDeliveryTargetPane` in the order that matches current action-context semantics. `selectedPane` is not an independent fallback; it is valid only as a consistency check when it resolves to the same pane as `keyboardOwnerPane` or `commandDeliveryTargetPane`.

**Do Not Change:**

- Manual file-tree and file-preview action behavior.
- File-tree selection, expansion, filtering, keyboard behavior, or sidebar UI.
- File-preview pane creation, focus, metadata update, read limits, or Quick Look behavior.
- Runtime session persistence payloads.

**Replan If:**

- Current action context cannot identify the focused or command-target preview pane reliably enough to watch only one pane.
- Existing file-tree state does not expose enough loaded-directory information without broadening runtime model ownership.

## Task 4: Runtime Lifecycle Wiring

**Goal:** Wire the coordinator into runtime bootstrap so watcher subscriptions follow selected visible/focused surfaces and clean up reliably.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/IbudoApp.swift` only if app teardown or runtime creation must explicitly stop the coordinator outside bootstrap ownership.
- Modify: `Ibudo/NativeWorkspaceTabWindowFactory.swift` only if selected-window sidebar/focus hooks need to notify runtime without duplicating existing reconcile paths.
- Test: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapFilePreviewTests.swift`
- Test: `IbudoTests/FileWatchRefreshCoordinatorTests.swift`

**Contract Delta:**

- Runtime construction creates one coordinator with the current `FileTreeRuntimeStore`, `FilePreviewRuntimeStore`, `ActivityEventStore`, `RuntimeTraceRecorder`, watcher factory, and coalescer.
- Existing `scheduleFileTreeRuntimeReconcile()` and `scheduleFilePreviewRuntimeReconcile()` paths also reconcile watcher subscriptions after their runtime state settles.
- Sidebar visibility, active mode changes, selected tab changes, pane focus changes, pane close, preview context update, and root retarget all lead to subscription reconciliation.
- App/runtime teardown stops every active watcher and cancels consumer tasks.
- No watcher subscription is restored from persisted session data. Watchers start only after restored selected visible or focused local surfaces exist again.
- Explicit non-goal: no new persistent watcher UI, no settings toggle, and no migration.

**Required Evidence:**

- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests` passes.
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests` passes.
- `just focused-test IbudoComponentTests IbudoComponentTests/FileWatchRefreshCoordinatorTests` passes if the new coordinator test file exists.
- Tests prove hidden sidebars and background tabs do not retain active tree watchers.
- Tests prove preview watchers stop when focus or command target leaves the watched preview pane.
- Tests prove restore starts watchers only after selected visible/focused local surfaces are reconciled.
- Tests prove visibility and focus reconciliation order is refresh-once-before-watch-start for restored or newly visible/focused local surfaces.

**Implementation Guidance:**

- Reuse existing runtime scheduling points instead of adding parallel lifecycle pathways.
- Keep the coordinator owned by `IbudoRuntime` so tests can inspect or drain it through internal access.
- Avoid adding lifecycle hooks to SwiftUI views unless runtime-level reconciliation cannot observe the needed state.

**Allowed Freedom:**

- The coordinator may expose internal test snapshots for active scopes and pending refresh keys.
- Lifecycle reconciliation can be triggered by one combined method if it keeps tree and preview watcher scopes independent.

**Do Not Change:**

- Right sidebar presentation semantics.
- `RightSidebarTabState` persistence.
- `WorkspaceTabStore` focus reducers except for a narrow notification hook if runtime cannot observe existing mutations.
- Session restore schemas or migrations.

**Replan If:**

- Runtime lifecycle events cannot be observed from bootstrap without moving ownership into app-shell view state.
- Watcher start/stop would require persistent state or a schema change.

## Task 5: Diagnostics And Activity Evidence

**Goal:** Surface watcher failures and watcher-triggered refresh failures through runtime traces and Activity Events with redacted metadata.

**Files / Ownership:**

- Modify: `Ibudo/FileWatch/FileWatchRefreshCoordinator.swift`
- Modify: `IbudoServices/FileWatch/FileWatchDiagnostics.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/FileWatchDiagnosticsSwiftPMTests.swift`
- Test: `IbudoTests/FileWatchRefreshCoordinatorTests.swift`

**Contract Delta:**

- Emit every trace name listed in the Observability section at the appropriate lifecycle or refresh point.
- Use `RuntimeTraceRecorder` category `.asyncService` for watcher subscription/event/refresh spans unless an existing diagnostic convention clearly fits better.
- Use `.fileTree` Activity Event category for both tree and preview watcher failures.
- Use panel scope for Files panel failures and pane scope with `.filePreview` for preview failures.
- Deduplicate failure activity by watch scope and diagnostic code until a successful watcher refresh or subscription restart clears the key.
- Do not record routine successful refreshes as Activity Events.
- Do not record raw unbounded paths, file contents, directory contents, terminal output, credentials, or symlink-expanded secret paths.

**Required Evidence:**

- `swift test --filter FileWatchDiagnosticsSwiftPMTests` passes.
- `just focused-test IbudoComponentTests IbudoComponentTests/FileWatchRefreshCoordinatorTests` passes.
- Tests prove watcher startup failures and stream failures append `file_tree.watcher.failed` and `file_preview.watcher.failed` Activity Events with category `.fileTree`, expected panel or `.filePreview` pane scope, diagnostic code, and redacted/home-relative metadata.
- Tests prove watcher startup failures and stream failures emit `file.watch.subscription_failed` traces without raw unbounded paths, temp-directory secrets, file contents, or credentials.
- Tests prove watcher-triggered tree refresh failures append `file_tree.watcher.refresh_failed` Activity Events scoped to the selected Files panel and emit `file.watch.refresh_failed` traces.
- Tests prove watcher-triggered focused or command-target preview refresh failures append `file_preview.watcher.refresh_failed` Activity Events scoped to the affected preview pane and emit `file.watch.refresh_failed` traces.
- Tests prove duplicate watcher and watcher-refresh failures do not append duplicate Activity Events until a success or restart clears the dedup key.
- Tests prove ordinary deleted preview refresh resolves to missing state without `file_preview.watcher.refresh_failed`.
- Tests prove trace lines include required names and never include raw temp-directory secrets or file contents.

**Implementation Guidance:**

- Reuse `LocalFileTreeDiagnostics.displayPath(_:)` for path display unless `FileWatchDiagnostics` wraps it for watch-specific metadata.
- Keep failure messages short and stable enough for tests to assert event type, category, diagnostic code, and scope.
- Activity Event append failures should not crash runtime watcher coordination.

**Allowed Freedom:**

- Diagnostic helper names can adapt to existing style.
- The coordinator may use one helper for both tree and preview failure drafts if scope differences stay explicit in tests.

**Do Not Change:**

- Existing file-tree listing failure Activity Event behavior.
- Existing file-tree action failure Activity Event behavior.
- Activity Event schema or migration files.

**Replan If:**

- Required watcher metadata cannot be represented by existing `ActivityEventContext` without schema changes.
- Redaction helpers cannot bound or sanitize watcher paths without changing shared redaction behavior.

## Task 6: Completion Evidence And Tracker Closeout

**Goal:** Record completion evidence for `file-preview.04` only after focused tests, build, and scoped non-goal checks pass.

**Files / Ownership:**

- Create: `docs/specs/2026-07-08-ibudo-file-preview-04-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

**Contract Delta:**

- Completion document links the source design, implementation plan, verification commands, and notable accepted fixes.
- Completion tracker row for `file-preview.04` changes from `Not started` to `Complete` only after the completion document exists.
- Tracker links design, plan, and completion evidence.
- Explicit non-goal: no task-catalog scope rewrite and no status changes for `file-preview.05`, Git tasks, remote file tasks, composer tasks, or editor tasks.

**Required Evidence:**

- `git diff --check` passes.
- `git diff --no-index --check /dev/null docs/specs/2026-07-08-ibudo-file-preview-04-completion.md` emits no whitespace diagnostics before the completion doc is tracked; exit code 1 is expected for a no-index diff when the new file has differences.
- `rg -n "\| \`file-preview\.04\` .* Complete .*2026-07-08-ibudo-file-preview-04-design\.md.*2026-07-08-ibudo-file-preview-04\.md.*2026-07-08-ibudo-file-preview-04-completion\.md" docs/specs/2026-06-02-ibudo-task-completion.md` returns the updated tracker row.
- The scoped non-goal scan in Final Verification has no matches beyond intentionally existing pre-task code.

**Implementation Guidance:**

- Follow the existing completion-doc pattern used by completed file-preview tasks.
- Include exact verification command results and any real watcher-test cleanup notes.
- Keep completion language factual: confirmed working, intentionally deferred, and residual UI verification boundaries if any.

**Allowed Freedom:**

- Completion doc section names may match the latest repo convention if they still include design, plan, implementation summary, and evidence.

**Do Not Change:**

- `file-preview.05` tracker status.
- Git task statuses.
- Task catalog scope text.

**Replan If:**

- Final verification fails and the fix would require implementing excluded search, Git, remote, mutation, composer, terminal linkification, or editor behavior.

## Final Verification

Run these checks after implementation and before marking `file-preview.04` complete:

```sh
swift test --filter LocalFileWatchContractSwiftPMTests
swift test --filter FileWatchRoutingPolicySwiftPMTests
swift test --filter LocalFileWatchServiceSwiftPMTests
swift test --filter FileWatchCoalescerSwiftPMTests
swift test --filter FileWatchDiagnosticsSwiftPMTests
IBUDO_REAL_FILE_WATCHER_SMOKE=1 just focused-test IbudoComponentTests IbudoComponentTests/FileWatchProductionSmokeTests
just focused-test IbudoComponentTests IbudoComponentTests/FileWatchRefreshCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests
just build-debug-app
git diff --check
```

The `LocalFileWatchServiceSwiftPMTests` evidence stays on fake streams for normal fast coverage. Production watcher smoke evidence comes only from the dedicated serial, isolated focused path above. Root watcher coverage stays minimal. Preview watcher smoke coverage proves modify, delete, and recreate events reach the event stream through nearest-existing-ancestor recovery. Both smoke checks use temporary paths, deterministic timeouts, explicit `stop()`, and cleanup.

Run this scoped non-goal scan against production, test, and configuration paths, not docs/specs:

```sh
rg -n "LocalSearch|FileIndex|SFTP|RemoteFile|git_status|GitStatus|composer_chip|OSC hyperlink|cmd_click|file_tree\.(create|mkdir|rename|delete|move|paste|trash)" Ibudo IbudoCore IbudoServices IbudoCommands IbudoAppShell IbudoTests SwiftPMTests Package.swift project.yml
```

Completion requires evidence that:

- Selected visible local Files roots install watcher-backed refresh and stop on hide, retarget, tab switch, and teardown.
- Visibility and focus reconciliation call `FileTreeRuntimeModel.refresh(path:)` or `FilePreviewRuntimeStore.refresh(paneID:)` exactly once before starting the corresponding watcher.
- The dedicated production smoke path proves the local root watcher emits for local file changes and the `previewPane` watcher emits watched-file modify, delete, and recreate events, with temporary paths cleaned up.
- Watcher events refresh loaded tree directories through existing `FileTreeRuntimeModel.refresh(path:)` with coordinator-boundary coalescing and stale-result safety.
- The selected tab's focused or command-target local preview pane refreshes after file changes, keeps previous ready content visible while a watcher-triggered refresh is pending, updates after success, and shows the existing missing state after deletion.
- Late watcher-triggered preview refresh results after pane close or preview retarget are discarded by existing generation/request identity evidence and do not overwrite the new or closed target.
- Watcher startup, stream, and visible watcher-triggered refresh failures are visible in `.fileTree` Activity Events and runtime traces with redacted paths and non-duplicated failure events.
- Expensive filesystem listing and preview reads remain off the UI thread through existing services.
- Focused pure, runtime, component, build, whitespace, and non-goal checks pass.
- The completion tracker links the design, plan, and completion evidence.
