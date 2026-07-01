# Ibudo File Preview 02 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Add captured, read-only local file preview panes that open from explicit local paths or the `Open Local File Preview...` chooser, render bounded local content, preserve preview context through session restore, and keep Files sidebar/tree work out of this task.

**Architecture:** Add durable local preview contracts in `IbudoCore`, route all preview actions through `ActionRegistry`/`ActionDispatcher`, and create/focus `.filePreview` pane records through existing pane lifecycle APIs. Keep local filesystem reads behind narrow app-owned services, render preview content through `IbudoAppShell`, and persist only path, mode, scroll/selection, and lightweight metadata.

**Tech Stack:** Swift 6, SwiftUI, AppKit, Quick Look where practical, SwiftPM, Swift Testing, XCTest, XcodeGen, GRDB session payloads, `just`.

**Source Spec:** `docs/specs/2026-07-01-ibudo-file-preview-02-design.md`

---

## Constraints

- Do not commit unless explicitly requested.
- Keep the work inside `file-preview.02: Local File Preview Pane`.
- Satisfy the catalog exit criteria:
  - Preview pane opens for a local file path.
  - Preview pane does not retarget when terminal focus changes.
  - Missing, binary, and oversized files show explicit states.
  - Preview actions dispatch through the action registry.
- Include the user-facing creation route required by the spec: `Open Local File Preview...` opens an `NSOpenPanel`, then dispatches `file_preview.open(path:)`.
- Preserve the Files sidebar/tree boundary. Do not add tree browsing, lazy directory loading, tree selection, filters, watchers, search/index records, or Git badges.
- Preserve the local-only boundary. Do not add remote reads, SFTP/helper calls, remote cwd tracking, tmux/nvim routing, or remote preview fallback.
- Preserve the read-only boundary. Do not add editing, save, format, rename, delete, move, conflict resolution, LSP, inline diagnostics, symbol search, or rich editor behavior.
- Do not persist file contents, binary/image/document payloads, Quick Look sessions, in-flight requests, or stale errors.
- Keep `IbudoCommands` storage-free, runtime-free, and AppKit-free. File preview command handlers use injected closures for chooser, pane mutation, pasteboard, Finder, external-open, and refresh work.
- Keep `IbudoAppShell` storage-free. Preview views render injected state and dispatch action requests; they do not mutate session state or read SQLite.
- Keep `PaneKind.filePreview` non-terminal-like. Focusing a preview updates `focusedPaneContentID` but not `lastFocusedTerminalLikePaneContentID`.
- New SwiftPM files under existing target folders do not require `Package.swift` changes unless new dependencies are added.
- For each task that adds or requires new Xcode test files under `IbudoTests`, update `project.yml` as needed, run `just generate` so `Ibudo.xcodeproj/project.pbxproj` includes them, then run the focused Xcode selector. Task 8's `just generate` remains final confirmation, not deferred initial membership.
- Run Swift/Xcode/`just` commands with elevated permissions. Use repo `just` recipes, shared DerivedData from `justfile`, serial Xcode test recipes, and `-enableCodeCoverage NO`.
- Prefer focused checks while iterating. Tests can take at least two minutes.
- Do not leave large build/test artifacts in `/private/tmp`.
- Leave unrelated dirty or untracked files untouched. The untracked source spec is an input to this plan.

## Repo Reconciliation

- Verified source spec: `docs/specs/2026-07-01-ibudo-file-preview-02-design.md`.
- Verified catalog row: `docs/specs/2026-06-02-ibudo-task-catalog.md` defines `file-preview.02` as pane-hosted local previews with captured path/source context.
- Verified dependency tracker state: `file-preview.01`, `panes-layout.03`, `ssh.02`, `storage-restore.02`, `workspace.03`, `storage-restore.03`, `terminal.05`, `command-system.03`, and `command-system.04` are complete; `file-preview.02` and `file-preview.03` are not started.
- Verified `PaneKind.filePreview` exists and `PaneKind.isTerminalLike` returns false for `.filePreview`.
- Verified `KeymapContext.filePreviewPane` and `KeymapContext.fileTreePanel` exist, and `ActionContextDeriver` derives them from focused `.filePreview` panes and visible `.files` sidebars.
- Verified `PanelModeID.files` exists, but this task must not build the Files sidebar/tree.
- Verified `PaneContentRecord` currently has `terminalContext` and `sshTerminalContext`, but no `filePreviewContext`.
- Verified `SessionPanePayloadV1.filePreviewContext` is currently an empty placeholder payload.
- Verified `SessionRestorePlanner` currently restores `.terminal` and `.sshTerminal`; `.filePreview` is still unsupported.
- Verified `SessionRestorePlan` tracks restored terminal and SSH pane IDs. File preview restore may either add a dedicated restored file-preview ID list or trigger preview loads from restored pane records during runtime assembly.
- Verified `PaneContentRenderer` currently passes ID/title/kind/focus only, and injected rendering is used for terminal-like panes while other panes still render placeholders.
- Verified `ActionCategory` currently has SSH and snippets categories, but no file preview or file tree category.
- Verified `ActivityEventCategory.fileTree` and `DiagnosticDomain.fileTree` already exist; the file surface spec says preview activity should use `file_tree` unless a later implementation introduces a separate preview category.
- Verified `SessionPersistenceCoordinator` writes durable session state for successful actions whose descriptors include `.mutatesSession`.
- Verified `project.yml` explicitly lists component-test files for `IbudoComponentTests`.
- Verified `justfile` recipes use the shared DerivedData path and `-enableCodeCoverage NO` for Xcode tests.

## File And Ownership Map

- Create: `IbudoCore/FilePreview/FilePreviewContracts.swift`
  Owns local file location, preview pane context, preview mode, detected type, read limits, scroll/selection value types, metadata, request identity, and load-state contracts.
- Create: `IbudoCore/FilePreview/FilePreviewPolicy.swift`
  Owns pure normalization, path validation, resolver decisions, sniff limits, text caps, oversized decisions, and stale-result identity helpers.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/FilePreviewContractSwiftPMTests.swift`
  Proves Codable/equality defaults, local-only path rules, persisted-versus-ephemeral fields, and explicit load states.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/FilePreviewPolicySwiftPMTests.swift`
  Proves path validation, binary/text sniff decisions from bounded samples, oversized/truncated decisions, and stale-result discard identity.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
  Adds `filePreviewContext` to `PaneContentRecord` and title precedence for preview panes.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
  Owns create-or-focus behavior for local preview panes, focus semantics, layout insertion, context updates, and preview metadata/scroll/selection persistence helpers.
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+FilePreview.swift`
  Proves create, focus-existing, title, focus history, non-terminal-like behavior, and no local cwd retargeting.
- Modify: `IbudoCommands/ActionDescriptor.swift`
  Adds file preview/file tree action categories if current descriptor grouping requires them.
- Modify: `IbudoCommands/BuiltInActions.swift`
  Registers `file_preview.*` and `file_tree.open_preview` descriptors with the required payload schemas and side effects.
- Create: `IbudoCommands/FilePreview/FilePreviewActionHandlers.swift`
  Owns injected action availability, payload extraction, local path validation, command result mapping, and failure diagnostics.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/FilePreviewActionSwiftPMTests.swift`
  Proves descriptor shape, payload validation, chooser/open split, required-payload Root Search behavior, preview-pane action availability, and explicit failure results.
- Create: `Ibudo/FilePreview/LocalFilePreviewService.swift`
  Owns concrete local filesystem stat/read/image/native-handoff preparation, bounded reads, and no-content diagnostics attributes.
- Create: `Ibudo/FilePreview/FilePreviewRuntimeModel.swift`
  Owns pane-scoped async load state, generation checking, refresh, stale-result discard, and runtime trace emission.
- Create: `Ibudo/FilePreview/FilePreviewRuntimeStore.swift`
  Owns runtime models keyed by pane ID, model cleanup on pane close, and restore/startup loading for existing local preview panes.
- Create: `Ibudo/FilePreview/LocalFilePreviewChooser.swift`
  Owns `NSOpenPanel` presentation for `Open Local File Preview...`, cancellation behavior, initial-directory selection, and selected-path dispatch.
- Create: `Ibudo/FilePreview/FilePreviewExternalActions.swift`
  Owns copy path, copy selection, reveal in Finder, and open externally adapters.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Wires preview services, chooser, action handlers, renderer injection, command palette rows, session persistence observation, and restored preview startup loads.
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
  Adds any preview-specific context projection needed for focused preview actions without changing terminal-like cwd projection.
- Modify: `Ibudo/SessionPayloads.swift`
  Replaces the empty `filePreviewContext` placeholder with a typed local preview payload and keeps file contents out of snapshots.
- Modify: `Ibudo/SessionSnapshotProjection.swift`
  Persists typed preview context for `.filePreview` panes.
- Modify: `Ibudo/SessionRestorePlanner.swift`
  Restores valid local `.filePreview` panes, prunes malformed context, and preserves explicit unavailable states for missing/unreadable paths according to existing restore warning policy.
- Modify: `Ibudo/SessionRestorePlan.swift`
  Adds restored file-preview tracking only if runtime assembly needs an explicit list to start loads after restore.
- Modify: `Ibudo/AppSessionRestoreBootstrap.swift`
  Records restore warnings/activity for invalid or unavailable preview context using existing restore diagnostics paths.
- Modify: `Ibudo/SessionPersistenceCoordinator.swift`
  No policy override should be needed if preview descriptors use `.mutatesSession`; add coverage to prove this.
- Create: `IbudoAppShell/FilePreview/FilePreviewPaneView.swift`
  Owns the pane-level SwiftUI view, action toolbar/context actions, state rendering, and dispatch closures.
- Create: `IbudoAppShell/FilePreview/FilePreviewTextView.swift`
  Owns read-only text/code preview with line numbers, selection/copy support where practical, truncation/oversized messaging, and scroll preservation hooks.
- Create: `IbudoAppShell/FilePreview/FilePreviewImageView.swift`
  Owns fit, actual-size, zoom, reset, and pan state.
- Create: `IbudoAppShell/FilePreview/FilePreviewNativeHost.swift`
  Owns Quick Look/native preview host lifetime and fallback-to-metadata behavior.
- Modify: `IbudoAppShell/AppChrome/PaneContentRenderer.swift`
  Widens render requests so non-terminal panes can render from `PaneContentRecord` or typed preview context.
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift` and related render call sites
  Pass the widened render request and route `.filePreview` panes to the injected preview renderer.
- Test: `IbudoTests/PaneContentRendererTests.swift`
  Replaces placeholder expectations for `.filePreview` with real preview renderer injection evidence while preserving placeholders for unrelated non-terminal panes.
- Test: `IbudoTests/RuntimeLaunchBootstrapFilePreviewTests.swift`
  Proves action wiring, chooser dispatch, create/focus, service load state, trace/activity behavior, and session mutation observation.
- Test: `IbudoTests/FilePreviewLocalServiceTests.swift`
  Proves temp-file reads for valid text/images and explicit states for missing, unreadable, directory, binary, unsupported, and oversized files.
- Test: `IbudoTests/FilePreviewPaneViewTests.swift`
  Proves app-shell model/view state mapping and dispatched preview actions without using real filesystem reads.
- Modify/Test: `IbudoTests/SessionSnapshotProjectionTests.swift`
  Proves preview context persistence and file-content omission.
- Modify/Test: `IbudoTests/SessionRestorePlannerTests.swift`
  Proves valid local preview restore, malformed context pruning, missing-file unavailable restore, and no terminal/SSH runtime launch.
- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift`
  Proves restored file preview panes load current local state after startup and do not launch terminal, SSH, browser, Git, or helper runtimes.
- Modify/Test: `IbudoTests/PaneRuntime/WorkspaceTabActionContextTests.swift`
  Proves focused file preview context is available for preview actions and terminal-like cwd context is unchanged.
- Modify: `project.yml`
  Adds any new component test files and excludes them from `IbudoUnitTests` when they require app/runtime hosting.
- Generated: `Ibudo.xcodeproj/project.pbxproj`
  May change after `just generate`.
- Do not modify: storage schema/migrations unless repo evidence shows JSON payload evolution cannot support typed file preview context. If schema work becomes necessary, stop and replan.

## Contract Shapes

Preferred shape; adapt names to existing repo style while preserving behavior:

```swift
public struct LocalFileLocation: Sendable, Codable, Equatable {
  public var absolutePath: String
  public var rootPath: String?
}
```

Preferred shape for pane context:

```swift
public struct FilePreviewPaneContext: Sendable, Codable, Equatable {
  public var location: LocalFileLocation
  public var detectedType: FilePreviewDetectedType?
  public var previewMode: FilePreviewMode
  public var readLimit: FilePreviewReadLimitPolicy
  public var scrollPosition: FilePreviewScrollPosition
  public var selection: FilePreviewSelection?
  public var lastLoadedMetadata: FilePreviewMetadata?
  public var generation: UInt64
}
```

Contractual state names from the source spec:

```text
idle
loading
textReady
imageReady
nativeReady
truncated
binaryUnsupported
oversized
directoryUnsupported
missing
unreadable
unsupported
failed
```

Contractual read limits:

```text
binary sniff: at most 8 KiB
text read cap: at most 2 MiB and 20,000 lines
native preview: no eager app-side content read
image preview: native image APIs after stat/readability checks, with preview cap
```

Persisted context must include only normalized local path, optional root path, selected mode, scroll position, lightweight selection range, detected type, and bounded metadata. Runtime state, file contents, image/document data, Quick Look objects, in-flight requests, and stale errors must remain ephemeral.

## Dangerous Operations

- File preview reads are non-mutating. Reads must be bounded, cancellable or discardable by generation, and must leave pane/session state unchanged on stale completion.
- `Open Local File Preview...` must mutate nothing when the user cancels the panel. It must dispatch `file_preview.open` only after a selected local file path exists.
- `file_preview.copy_path` and `file_preview.copy_selection` write to the pasteboard. If pasteboard write fails, return a failed action result and leave session/file state unchanged.
- `file_preview.reveal_in_finder` and `file_preview.open_externally` invoke external system surfaces. They must target only validated local paths, record explicit failures, and never create/delete/modify files.
- `file_preview.refresh` may update preview metadata and persisted scroll/selection state, but must not persist file contents.
- Invalid, remote, empty, NUL-containing, relative-without-root, malformed, and direct directory opens must return unavailable without creating a pane. Missing, unreadable, binary, unsupported, oversized, and already-created path-known directory contexts must produce explicit unavailable/state results rather than broad fallback behavior.
- No deletion, rename, write, migration, process shutdown, app reset, file watching, background indexing, or external service write is part of this task.

## Observability

- Runtime traces must cover:
  - `file.preview.open`
  - `file.preview.focus_existing`
  - `file.preview.read_started`
  - `file.preview.read_succeeded`
  - `file.preview.read_failed`
  - `file.preview.stale_result_discarded`
  - `file.preview.restore_unavailable`
- Activity Events use `ActivityEventCategory.fileTree` and `DiagnosticDomain.fileTree` unless implementation evidence shows a preexisting file-preview-specific category has landed before execution.
- Record failed open/read/refresh/reveal/open-external operations when invoked by the user.
- Record restore warnings for invalid or unavailable preview context when useful.
- Do not record routine successful reads as high-volume Activity Events.
- Diagnostics may include pane ID, workspace tab ID, normalized local path, file size, detected type, read cap, bytes read, line count, duration, request ID, and diagnostic code.
- Diagnostics must not include file contents, selected text, binary payloads, unbounded snippets, credential-like paths from command text, or Quick Look payloads.

## Task 1: Core Preview Contracts And Policy

**Goal:** Define the local preview context, load states, and pure decision policy needed by later runtime, UI, and persistence tasks.

**Files / Ownership:**

- Create: `IbudoCore/FilePreview/FilePreviewContracts.swift`
- Create: `IbudoCore/FilePreview/FilePreviewPolicy.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/FilePreviewContractSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/FilePreviewPolicySwiftPMTests.swift`

**Contract Delta:**

- Add local-only `LocalFileLocation` with normalized absolute path and optional root path.
- Add `FilePreviewPaneContext` with persisted path/mode/scroll/selection/metadata and ephemeral-free Codable behavior.
- Add explicit detected type, preview mode, load state, metadata, read-limit, selection, and scroll value types.
- Add pure path validation that rejects remote, empty, relative-without-root, NUL-containing, malformed, and non-normalizable paths.
- Add pure resolver policy for text, image, Quick Look/native candidate, binary, directory, missing, unreadable, unsupported, oversized, and truncated outcomes based on filesystem metadata and bounded sniff samples.
- Add request identity/generation helpers so async results can be accepted only when workspace ID, tab ID, pane ID, location, and generation still match.
- Preserve `PaneKind.filePreview` as non-terminal-like.
- Explicit non-goal: no filesystem reads, UI, action descriptors, session payloads, file watching, search, remote paths, or editing behavior in this task.

**Required Evidence:**

- Before implementation, `swift test --filter FilePreviewContractSwiftPMTests` is expected to fail because the contract types do not exist.
- After implementation, `swift test --filter FilePreviewContractSwiftPMTests` passes.
- After implementation, `swift test --filter FilePreviewPolicySwiftPMTests` passes.
- Preferred selectors are adaptable to actual suite names created during execution.

**Implementation Guidance:**

- Keep contracts in `IbudoCore` so `IbudoCommands`, `IbudoPaneRuntime`, `IbudoAppShell`, and `Ibudo` can share them without reverse dependencies.
- Keep resolver policy pure by passing file metadata/sniff bytes as inputs. Concrete `FileManager` access belongs in `Ibudo` later.
- Prefer small Equatable/Codable structs over view-model state.

**Allowed Freedom:**

- Exact type names and file splits may adapt to repo style if all contract fields, exclusions, and tests remain covered.
- Detection may begin with conservative extension/MIME/sniff logic as long as text, image, binary, Quick Look candidate, unsupported, and oversized outcomes are observable.

**Do Not Change:**

- Do not add schema/migration files.
- Do not change terminal, SSH, snippets, Git, composer, or Files sidebar behavior.
- Do not persist file contents in any Codable type.

**Replan If:**

- `IbudoCore` cannot own the contracts without introducing a dependency cycle.
- A required preview state needs AppKit-only types in persisted contracts.
- Local path normalization cannot be made deterministic enough for create-or-focus matching.

## Task 2: File Preview Action Contracts

**Goal:** Register file preview actions and command-layer handlers with injected runtime closures, without implementing UI, filesystem reads, or pane mutation in `IbudoCommands`.

**Files / Ownership:**

- Modify: `IbudoCommands/ActionDescriptor.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Create: `IbudoCommands/FilePreview/FilePreviewActionHandlers.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/FilePreviewActionSwiftPMTests.swift`
- Modify/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionRootSearchSourceSwiftPMTests.swift`
- Modify/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests.swift`

**Contract Delta:**

- Register these descriptors:
  - `file_preview.choose_local_file`, `WorkspaceTab`, no payload, no session mutation by itself.
  - `file_preview.open`, `WorkspaceTab`, required `path`, optional `root_path`, `.mutatesSession`.
  - `file_tree.open_preview`, `FileTreePanel`, required `path`, optional `root_path`, `.mutatesSession`.
  - `file_preview.refresh`, `FilePreviewPane`, optional `pane_id`.
  - `file_preview.copy_path`, `FilePreviewPane`, optional `pane_id`.
  - `file_preview.copy_selection`, `FilePreviewPane`, optional `pane_id`.
  - `file_preview.reveal_in_finder`, `FilePreviewPane`, optional `pane_id`.
  - `file_preview.open_externally`, `FilePreviewPane`, optional `pane_id`.
- Add file preview/file tree action categories only as descriptor grouping; do not add sidebar/tree UI.
- `file_preview.choose_local_file` uses an injected chooser-opening closure and does not directly import AppKit.
- `file_preview.open` and `file_tree.open_preview` use an injected create-or-focus closure with validated local file path payloads.
- Direct `file_preview.open` and chooser attempts for directories return unavailable without creating a pane; `directoryUnsupported` is reserved for already-created stale/restored/path-known contexts or runtime service state.
- Preview-pane actions target a focused `.filePreview` pane or an explicit `pane_id`.
- `copy_selection` is unavailable unless the targeted text-like preview has selected text.
- All invalid payloads and unavailable states return explicit `ActionDispatchResult` values in `DiagnosticDomain.fileTree`.
- Root Search must show `file_preview.choose_local_file` and must hide required-payload `file_preview.open` and `file_tree.open_preview` as generic action rows.
- Explicit non-goal: no Files sidebar/tree implementation, no watcher-backed refresh, no remote payload support, no open-in-editor action.

**Required Evidence:**

- Before implementation, `swift test --filter FilePreviewActionSwiftPMTests` is expected to fail because descriptors/handlers do not exist.
- After implementation, `swift test --filter FilePreviewActionSwiftPMTests` passes.
- After implementation, `swift test --filter ActionRootSearchSourceSwiftPMTests` passes.
- After implementation, `swift test --filter BuiltInActionCatalogSwiftPMTests` passes.
- Preferred selectors are adaptable to actual suite names created during execution.

**Implementation Guidance:**

- Follow the existing `SSHActionHandlers` and `SnippetActionHandlers` injection pattern.
- Reuse `ActionPayloadSchema`, `ActionUnavailable`, `ActionDispatchFailure`, and `ActionRequest` validation conventions.
- Keep action IDs lowercase and stable.

**Allowed Freedom:**

- The handler result enum may be named to match local style if it distinguishes succeeded, unavailable, and failed outcomes.
- The target-pane resolution can live in handlers or injected closures as long as `IbudoCommands` stays storage/runtime/AppKit-free.

**Do Not Change:**

- Do not make views call preview handlers directly in production.
- Do not add `file_tree.*` actions beyond `file_tree.open_preview`.
- Do not add action payloads for remote locations.

**Replan If:**

- Existing command validation cannot represent optional pane targeting without weakening required payload validation.
- Action category additions create compatibility issues with existing catalog or shortcut tests.

## Task 3: Pane Runtime Creation, Focus, And Context

**Goal:** Make `.filePreview` a first-class pane record with captured local context and create-or-focus behavior in the selected workspace tab.

**Files / Ownership:**

- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+FilePreview.swift`
- Modify/Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/PaneFocusReducerSwiftPMTests.swift`

**Contract Delta:**

- Add `filePreviewContext: FilePreviewPaneContext?` to `PaneContentRecord`.
- `PaneContentRecord.effectiveTitle` for preview panes defaults to the file basename unless a user title override exists.
- Add selected-tab create-or-focus helper for normalized local preview locations.
- Opening the same normalized local path in the selected tab focuses the existing preview pane instead of duplicating it.
- Opening a new path creates a `.filePreview` pane through existing pane operations, appends it to the selected split, focuses it, and preserves layout invariants.
- Focusing a preview pane updates `focusedPaneContentID` and focus history, but does not update `lastFocusedTerminalLikePaneContentID`.
- Terminal or SSH focus changes never retarget an existing preview pane.
- Missing/unreadable restored contexts may keep a pane open with an explicit state. Direct open and chooser attempts for directories are rejected/unavailable without creating a pane; `directoryUnsupported` is reserved for already-created stale/restored/path-known contexts or runtime service state.
- Explicit non-goal: no filesystem read service, rendered content, session payload, or chooser UI in this task.

**Required Evidence:**

- Before implementation, `swift test --filter WorkspaceTabStoreFilePreviewSwiftPMTests` is expected to fail because preview helpers/context do not exist.
- After implementation, `swift test --filter WorkspaceTabStoreFilePreviewSwiftPMTests` passes.
- After implementation, `swift test --filter PaneFocusReducerSwiftPMTests` passes.
- Preferred selectors are adaptable to actual suite names created during execution.

**Implementation Guidance:**

- Mirror the narrow store-owned pane creation approach used for SSH panes, but keep preview non-terminal-like.
- Use normalized absolute path as the matching key.
- Keep helper names explicit about local preview scope.

**Allowed Freedom:**

- The store result enum may adapt to current naming, but must distinguish created, focused-existing, missing tab, invalid context, and layout rejected outcomes.
- Pane insertion may use the same selected-split fallback behavior as existing pane creation.

**Do Not Change:**

- Do not change terminal cwd inheritance.
- Do not make `.filePreview` terminal-like.
- Do not add right-sidebar Files state or retargeting logic.

**Replan If:**

- Existing pane operations cannot create non-terminal panes without broader layout changes.
- Focus history semantics conflict with keeping `lastFocusedTerminalLikePaneContentID` unchanged.

## Task 4: Local Preview Loading Runtime

**Goal:** Add bounded local filesystem loading and pane-scoped runtime state for preview panes.

**Files / Ownership:**

- Create: `Ibudo/FilePreview/LocalFilePreviewService.swift`
- Create: `Ibudo/FilePreview/FilePreviewRuntimeModel.swift`
- Create: `Ibudo/FilePreview/FilePreviewRuntimeStore.swift`
- Create: `Ibudo/FilePreview/FilePreviewExternalActions.swift`
- Test: `IbudoTests/FilePreviewLocalServiceTests.swift`
- Test: `IbudoTests/FilePreviewRuntimeModelTests.swift`

**Contract Delta:**

- Implement local stat/read service for normalized local paths only.
- Classify and load:
  - text/code with capped content and truncation metadata
  - image with metadata and native render handle
  - Quick Look/native candidate by URL handoff without eager content read
  - missing, unreadable, directory, binary, unsupported, oversized, failed, and stale states
- Enforce 8 KiB binary sniff, 2 MiB text read cap, 20,000-line text cap, no eager native-document content read, and image cap behavior.
- Every load carries workspace ID, workspace tab ID, pane content ID, location, context generation, and request ID.
- Async results are discarded when pane context changes, the pane closes, or generation/request identity no longer matches.
- `refresh` reloads the captured local path and may update lightweight metadata; it never changes the captured path.
- Runtime store cleans models up on pane close and starts loads for newly created/restored preview panes.
- External adapters support copy path, copy selected text, reveal in Finder, and open externally with explicit failure results.
- Explicit non-goal: no file watching, automatic refresh, search indexing, remote filesystem reads, or file mutation.

**Required Evidence:**

- Before implementation, `just focused-test IbudoComponentTests IbudoComponentTests/FilePreviewLocalServiceTests` is expected to fail because the test file/service does not exist.
- After implementation, `just focused-test IbudoComponentTests IbudoComponentTests/FilePreviewLocalServiceTests` passes.
- After implementation, `just focused-test IbudoComponentTests IbudoComponentTests/FilePreviewRuntimeModelTests` passes.
- After implementation, trace evidence in tests proves stale results produce `file.preview.stale_result_discarded`.
- Preferred selectors are adaptable to actual XCTest class names created during execution.

**Implementation Guidance:**

- Keep concrete `FileManager`, image decoding, Quick Look URL validation, pasteboard, Finder, and external-open code in `Ibudo`, not `IbudoCore` or `IbudoCommands`.
- Use small injectable protocols so tests can exercise failure paths without relying on platform permissions.
- Prefer generation checks over cancellation as the correctness boundary; cancellation may be added as an optimization.

**Allowed Freedom:**

- The runtime model may be an `@Observable`, actor, or main-actor class if it preserves generation safety and UI update behavior.
- Native preview readiness may be represented as a local URL plus metadata if AppKit host ownership lives in the view layer.

**Do Not Change:**

- Do not create a new `IbudoServices` target for this task.
- Do not store file bytes in session payloads, Activity Events, traces, or long-lived app state beyond the active preview model.
- Do not launch terminal, SSH, browser, Git, or helper runtimes for restored previews.

**Replan If:**

- AppKit/Quick Look hosting requires a separate target dependency not already available.
- File permission behavior cannot be tested deterministically with temporary files on macOS.
- Bounded reads cannot satisfy visible text selection/copy without holding more content than the cap.

## Task 5: Preview Pane Rendering

**Goal:** Render file preview panes with real text, image, native, and explicit-state UI while preserving existing non-preview pane behavior.

**Files / Ownership:**

- Create: `IbudoAppShell/FilePreview/FilePreviewPaneView.swift`
- Create: `IbudoAppShell/FilePreview/FilePreviewTextView.swift`
- Create: `IbudoAppShell/FilePreview/FilePreviewImageView.swift`
- Create: `IbudoAppShell/FilePreview/FilePreviewNativeHost.swift`
- Modify: `IbudoAppShell/AppChrome/PaneContentRenderer.swift`
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- Modify: related `BonsplitWorkspaceTabSurface+*.swift` render call sites if needed
- Test: `IbudoTests/PaneContentRendererTests.swift`
- Test: `IbudoTests/FilePreviewPaneViewTests.swift`

**Contract Delta:**

- Widen `PaneContentRenderRequest` so preview rendering can access typed pane context or the full `PaneContentRecord`.
- Route `.terminal` and `.sshTerminal` through the existing terminal renderer.
- Route `.filePreview` through an injected file preview renderer.
- Preserve placeholder rendering for unrelated non-terminal panes unless an existing renderer already owns them.
- Text preview is read-only, shows line numbers, supports native selection and copy where practical, uses app monospace defaults, and shows truncation/oversized messaging.
- Image preview fits to pane by default and supports actual-size, zoom in/out/reset, and pan when zoomed.
- Native/Quick Look preview owns host lifetime outside SwiftUI churn, releases sessions on pane close, and degrades to metadata state when host loading fails.
- Explicit states remain visible and keep copy-path/open-externally actions when valid for the local path.
- UI controls dispatch `ActionRequest`s through injected dispatcher closures; production views do not mutate session or loader state directly except local view interaction state like zoom/pan.
- Explicit non-goal: no find, edit, save, syntax highlighting, diagnostics, minimap, LSP, annotation, rich PDF/media controls, or Files sidebar/tree UI.

**Required Evidence:**

- Before implementation, `just focused-test IbudoUnitTests IbudoUnitTests/PaneContentRendererTests` is expected to fail after adding the new file-preview expectation.
- After implementation, `just focused-test IbudoUnitTests IbudoUnitTests/PaneContentRendererTests` passes.
- After implementation, `just focused-test IbudoUnitTests IbudoUnitTests/FilePreviewPaneViewTests` passes.
- Runtime/manual evidence later verifies visual fit, selection/copy, image zoom, native fallback, and explicit states; user-owned UI signoff remains separate from automated test success.
- Preferred selectors are adaptable to actual XCTest class names created during execution.

**Implementation Guidance:**

- Keep AppShell views dense and utilitarian, matching the existing desktop tool surface.
- Use existing icon/button conventions and tooltips for preview actions.
- Keep text inside controls from clipping at narrow pane widths.

**Allowed Freedom:**

- The text surface may use SwiftUI text rendering or an AppKit representable if selection/scroll behavior needs AppKit.
- Quick Look support may be limited to host-accepted local URLs, with metadata fallback for refused files.

**Do Not Change:**

- Do not alter terminal host rendering except to preserve widened render-request compatibility.
- Do not add a landing page, marketing UI, or explanatory feature text.
- Do not put file preview controls in the Files sidebar.

**Replan If:**

- Widening `PaneContentRenderRequest` breaks existing Bonsplit or terminal renderer assumptions beyond local call-site adaptation.
- Reliable text selection/copy cannot be implemented without a focused AppKit text view.
- Quick Look hosting has lifecycle issues that would destabilize pane close/restore behavior.

## Task 6: Chooser, Runtime Wiring, And Action Dispatch

**Goal:** Wire the user-facing chooser, action handlers, pane mutation, runtime loading, command palette route, and session write observation through production runtime assembly.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Modify: `Ibudo/AppSessionRestoreBootstrap.swift` if restore warnings need activity mapping
- Test: `IbudoTests/RuntimeLaunchBootstrapFilePreviewTests.swift`
- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapTests+CommandPalette.swift`
- Modify/Test: `IbudoTests/IbudoAppDispatchSupportSessionPersistenceTests.swift`
- Modify/Test: `IbudoTests/PaneRuntime/WorkspaceTabActionContextTests.swift`

**Contract Delta:**

- `file_preview.choose_local_file` presents `NSOpenPanel` for files only, seeded from last local terminal-like cwd when available and otherwise default cwd.
- Chooser cancellation performs no action dispatch and no session mutation.
- Chooser selection dispatches `file_preview.open` through `ActionDispatcher` with the selected normalized absolute path.
- `file_preview.open` and `file_tree.open_preview` create or focus preview panes for accepted local file payloads through the runtime/store path and start preview loading.
- Direct directory payloads return unavailable and create no preview pane.
- Opening an existing matching preview focuses it and emits `file.preview.focus_existing`; it does not duplicate the pane.
- Preview action failures and results flow through `ActionDispatcher` and existing action tracing.
- Session persistence observes successful `.mutatesSession` preview opens as session-mutating dispatches up to the pre-payload seam. Typed preview-context storage is Task 7 evidence.
- Focusing preview panes does not change `lastFocusedTerminalLikePaneContentID`.
- Terminal focus changes after opening a preview do not change the preview pane context.
- Explicit non-goal: no Files sidebar panel route, no tree browsing, no automatic refresh, no external editor routing.

**Required Evidence:**

- Before implementation, `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests` is expected to fail because runtime wiring does not exist.
- After implementation, `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests` passes.
- After implementation, `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testCommandPaletteIncludesOpenLocalFilePreview` passes if this selector is created; otherwise run the nearest command-palette focused selector covering the row.
- After implementation, `just focused-test IbudoComponentTests IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests` passes for dispatch/session-mutation observation before typed payload assertions.
- After implementation, `just focused-test IbudoComponentTests IbudoComponentTests/WorkspaceTabActionContextTests` passes.
- Preferred selectors are adaptable to actual XCTest method names created during execution.

**Implementation Guidance:**

- Follow the existing runtime-backed action assembly pattern used by SSH and snippets.
- Keep `NSOpenPanel` behind a chooser adapter so tests can inject selected/cancelled results.
- Use selected workspace tab context from `WorkspaceRuntimeAccess`; do not let the chooser write store state directly.

**Allowed Freedom:**

- The chooser may live in `Ibudo` or a narrow AppShell adapter if production wiring still dispatches through `ActionDispatcher`.
- The initial directory fallback may use current default terminal cwd when no last local terminal-like cwd exists.

**Do Not Change:**

- Do not make command palette rows open files directly without `ActionDispatcher`.
- Do not expose `file_tree.open_preview` as a generic command palette row without payload.
- Do not create a Files sidebar button, tree panel, or file search source.

**Replan If:**

- Command palette cannot represent the chooser route without conflicting with existing action row filtering.
- Existing runtime assembly cannot retain preview runtime models without lifecycle leaks.
- Session persistence cannot observe preview opens as `.mutatesSession` dispatches.

## Task 7: Session Persistence And Restore

**Goal:** Persist local preview context without file contents and restore preview panes from captured paths with explicit unavailable states.

**Files / Ownership:**

- Modify: `Ibudo/SessionPayloads.swift`
- Modify: `Ibudo/SessionSnapshotProjection.swift`
- Modify: `Ibudo/SessionRestorePlanner.swift`
- Modify: `Ibudo/SessionRestorePlan.swift` if runtime restore loading needs explicit IDs
- Modify: `Ibudo/AppSessionRestoreBootstrap.swift`
- Test: `IbudoTests/SessionSnapshotProjectionTests.swift`
- Test: `IbudoTests/SessionRestorePlannerTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift`
- Modify: `IbudoTests/TestSupport/SessionRestoreFixture.swift`

**Contract Delta:**

- Replace empty `SessionPanePayloadV1.filePreviewContext` with typed local preview context.
- Persist pane kind `.filePreview`, normalized local path, optional root path, selected preview mode, scroll position, lightweight selection range, last detected type, and bounded metadata.
- Omit file contents, binary data, image data, native viewer objects, in-flight request IDs, runtime load tasks, stale errors, and external editor state.
- Restore valid local `.filePreview` payloads as `.filePreview` pane records with typed context.
- Invalid, remote, malformed, or missing required context is pruned or restored unavailable according to existing restore diagnostics policy.
- Missing, unreadable, binary, unsupported, oversized, and path-known directory restored contexts keep the pane open with explicit state when enough context exists to identify the local path.
- Restored preview panes start a load of current local file state after app startup.
- Restored preview panes do not launch terminal, SSH, browser, Git, or remote helper runtime.
- Local terminal panes whose command/title references a file path are not upgraded into preview panes.
- Explicit non-goal: no schema migration unless JSON payload evolution fails.

**Required Evidence:**

- Before implementation, focused restore/snapshot tests for file preview are expected to fail because payload restore is unsupported.
- After implementation, `just focused-test IbudoComponentTests IbudoComponentTests/SessionSnapshotProjectionTests` passes.
- Preview-context persistence evidence lives here: snapshots include normalized path, mode, scroll/selection, detected type, and bounded metadata while excluding stale errors and file contents.
- After implementation, `just focused-test IbudoComponentTests IbudoComponentTests/SessionRestorePlannerTests` passes.
- After implementation, `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests` passes.
- Add a source-level assertion in tests that serialized pane payload JSON for preview files does not contain loaded file text from the fixture.

**Implementation Guidance:**

- Mirror SSH restore’s first-class context approach, but do not add terminal launch candidates for file previews.
- Keep restore warnings specific enough for `file.preview.restore_unavailable` trace/activity mapping.
- Preserve valid layout/focus recovery behavior when invalid preview panes are pruned.

**Allowed Freedom:**

- If app startup loading can discover restored preview panes from workspace state, `SessionRestorePlan` does not need a new restored preview ID list.
- If restore policy is clearer by keeping invalid-but-path-known panes with explicit state, use that path and test it.

**Do Not Change:**

- Do not add database columns or migrations unless required by current storage mechanics.
- Do not persist file contents as a convenience for restore.
- Do not restore Quick Look/native host objects.

**Replan If:**

- Existing JSON payload compatibility cannot evolve from empty placeholder to typed context safely.
- Restore policy cannot both preserve explicit missing-file state and prune malformed context without broader restore changes.
- Session payload changes require a schema migration.

## Task 8: Diagnostics, Activity, And Final Integration

**Goal:** Complete trace/activity behavior, project membership, and focused verification across the preview workflow.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/AppSessionRestoreBootstrap.swift`
- Modify: `Ibudo/ActivityLaunchRecorder.swift` only if current action/activity mapping needs explicit file-tree handling
- Modify: `project.yml`
- Generated: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/RuntimeLaunchBootstrapFilePreviewTests.swift`
- Test: `IbudoTests/ActivityLaunchRecorderTests.swift` if activity mapping changes

**Contract Delta:**

- Emit required runtime traces with redacted attributes.
- Record Activity Events for user-invoked failed open/read/refresh/reveal/open-external operations.
- Record restore warnings for invalid or unavailable preview contexts where useful.
- Do not record routine successful reads as Activity Events.
- Ensure diagnostics never include file contents, selected text, binary payloads, unbounded snippets, credential-like paths from command text, or Quick Look payloads.
- Add any new component tests to `project.yml` and regenerate the project.
- Explicit non-goal: no diagnostics UI, new Activity panel behavior, event stream, CLI diagnostics, or Activity schema change.

**Required Evidence:**

- After membership edits, `just generate` succeeds.
- After implementation, `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests` passes.
- If activity mapping changes, `just focused-test IbudoComponentTests IbudoComponentTests/ActivityLaunchRecorderTests` passes.
- Diff-scoped diagnostics scan results for `fileContents`, `loadedText`, `selectedText`, `binaryPayload`, and `quickLookPayload` do not show added preview diagnostics or payload persistence storing file contents or selected text. Existing unrelated workspace, pane, snippet, keymap, and theme hits do not block.

**Implementation Guidance:**

- Prefer existing trace recorder and Activity Event redaction helpers.
- Keep trace names exact because the spec lists them as completion evidence.
- Make activity events low volume and failure-focused.

**Allowed Freedom:**

- Activity mapping can remain in existing action dispatch paths if tests prove the required file preview failures are recorded with `file_tree` category.
- Runtime traces can be emitted from service, model, or runtime bootstrap as long as attributes are redacted and correlated.

**Do Not Change:**

- Do not add a separate preview diagnostics category unless it already exists before execution.
- Do not create diagnostics panels or settings surfaces.
- Do not record successful routine reads as durable Activity Events.

**Replan If:**

- Existing Activity Event redaction cannot safely represent local paths for file-preview failures.
- Trace recording requires broader diagnostics infrastructure changes outside file-preview scope.

## Final Verification

Run the smallest focused checks while iterating, then run this completion set:

```sh
swift test --filter FilePreviewContractSwiftPMTests
swift test --filter FilePreviewPolicySwiftPMTests
swift test --filter FilePreviewActionSwiftPMTests
swift test --filter WorkspaceTabStoreFilePreviewSwiftPMTests
just generate
just focused-test IbudoUnitTests IbudoUnitTests/PaneContentRendererTests
just focused-test IbudoUnitTests IbudoUnitTests/FilePreviewPaneViewTests
just focused-test IbudoComponentTests IbudoComponentTests/FilePreviewLocalServiceTests
just focused-test IbudoComponentTests IbudoComponentTests/FilePreviewRuntimeModelTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests
just focused-test IbudoComponentTests IbudoComponentTests/SessionSnapshotProjectionTests
just focused-test IbudoComponentTests IbudoComponentTests/SessionRestorePlannerTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests
just focused-test IbudoComponentTests IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests
just focused-test IbudoComponentTests IbudoComponentTests/WorkspaceTabActionContextTests
```

Selectors for newly created tests are preferred shapes and may adapt to actual class/suite names. Keep `-enableCodeCoverage NO` through repo `just` recipes for Xcode tests.

Run broader checks after focused evidence is green:

```sh
just swiftpm-test
just unit-test
just component-test
```

Manual/runtime acceptance:

- Use `Open Local File Preview...`, choose a local file, and verify a preview pane opens without the Files sidebar/tree.
- Open the same local path twice and verify the existing matching preview pane is focused instead of duplicated.
- Open a local text file, select text, and verify `file_preview.copy_selection` copies only the selected text.
- Open a local image and verify fit, actual size, zoom, reset, and pan behavior.
- Open missing, binary, oversized, unreadable, unsupported, and failed fixtures and verify explicit states remain visible. Verify `directoryUnsupported` through an already-created stale/restored/path-known context or runtime service fixture, not manual direct open.
- Change terminal/SSH focus after opening a preview and verify the preview remains tied to its captured path.
- Relaunch with an open local preview pane and verify it restores from the captured path and reads current file state.

Scope scans:

```sh
git status --short
changed_files=$(git ls-files --modified --others --exclude-standard -- ':!docs/**')
test -z "$changed_files" || rg -ni '(FileTreePanel|DirectoryTree|FileWatcher|Watcher|FileSearchIndex|SearchIndex|SFTP|RemoteFilePreview|remotePreview|remote preview|nvim|OpenInEditor|open_in_editor|rename|delete|save file|saveFile|GitBadge|gitBadge)' $changed_files
test -z "$changed_files" || rg -n '(fileContents|loadedText|selectedText|binaryPayload|quickLookPayload)' $changed_files
git diff --check
for file in $(git ls-files --others --exclude-standard -- docs/plans docs/specs Ibudo IbudoCore IbudoCommands IbudoAppShell IbudoPaneRuntime IbudoTests SwiftPMTests project.yml); do
  git diff --no-index --check /dev/null "$file"
done
```

Review `git status --short` before scan triage. Every changed path outside the plan's ownership map must be clearly justified as required implementation, test, config, generated project, or vendor support, or the work must stop for a replan. The scan set intentionally covers all modified/untracked non-doc paths, including changed `Ibudo*` target folders, `SwiftPMTests`, `Package.swift`, `project.yml`, `justfile`, generated project files, `vendor` only when changed, and any newly added target directories. Do not include docs/spec/plan text in `changed_files`; those files can contain expected excluded-scope terms.

Review hits from the changed-file scans. Existing unrelated workspace, pane, snippet, keymap, and theme hits in untouched files do not block; when a tracked-file hit needs triage, use the diff to confirm whether the matched line is newly changed. The first scope scan must not reveal new production implementation of excluded Files tree, watcher, search/index, remote, nvim/editor, mutating file, or Git-badge behavior. Expected references in test names or negative assertions are acceptable when they prove exclusion. The second scan must not show file contents or selected text being persisted or recorded in diagnostics; fixture strings and copy-selection API names are acceptable only when asserted absent from serialized payloads/events.

Completion evidence must show:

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
