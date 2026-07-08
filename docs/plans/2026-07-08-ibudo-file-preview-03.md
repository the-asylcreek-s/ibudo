# Ibudo File Preview 03 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Implement `file-preview.03` as the local Files right-sidebar foundation that follows the selected workspace tab's last focused terminal-like local cwd, lazily renders bounded local directory listings, and routes file-tree actions through the existing action registry.

**Architecture:** Add pure file-tree contracts and policy in shared targets, add a local-only directory listing/runtime layer, then render `PanelModeID.files` inside the existing right sidebar slot. Root resolution comes from `ActionContextSnapshot.lastTerminalLikePane.resolvedTerminalContext`; opening files delegates to the existing read-only file preview path while tree-only actions remain local, bounded, and non-mutating.

**Tech Stack:** Swift 6, SwiftUI, AppKit adapters for pasteboard/Finder/system-open, `IbudoCore`, `IbudoServices`, `IbudoCommands`, `IbudoAppShell`, `Ibudo`, SwiftPM tests, XCTest component tests, XcodeGen `project.yml`, `just`.

**Source Spec:** `docs/specs/2026-07-08-ibudo-file-preview-03-design.md`

---

## Repo Reconciliation

- Verified: `docs/specs/2026-06-02-ibudo-task-completion.md` marks `file-preview.01` and `file-preview.02` complete and `file-preview.03` not started.
- Verified: `PanelModeID.files`, `RightSidebarTabState`, and `SessionRightSidebarPayloadV1` already support per-workspace-tab active mode, visibility, and mode widths.
- Verified: `PaneKind.filePreview`, `.browser`, `.changes`, and `.capturedPanel` are non-terminal-like; only `.terminal` and `.sshTerminal` update terminal-like focus semantics.
- Verified: `ActionContextSnapshot.lastTerminalLikePane` exists and can carry `resolvedTerminalContext`, `localCWD`, and `remoteCWD`.
- Verified: `WorkspaceTabActionContextProjection` derives context from the selected workspace tab and resolves the last terminal-like pane through `TerminalContextResolver`.
- Verified: `ActionContextDeriver` maps visible `.files` sidebar mode to `.fileTreePanel`.
- Verified: `ActionCategory.fileTree`, `ActivityEventCategory.fileTree`, and `DiagnosticDomain.fileTree` already exist.
- Verified: `file_tree.open_preview` already exists in `BuiltInActions` and delegates to `FilePreviewActionHandlers.open` with `path` and optional `root_path`.
- Verified: `file_preview.open` and `file_tree.open_preview` create or focus read-only local file preview panes through existing `.02` runtime.
- Verified: `RightSidebarView` currently renders the Snippets panel only; non-snippet modes, including Files, show the mode's unavailable placeholder.
- Verified: production targets in `Package.swift` and `project.yml` include source directories recursively. New source files under existing target directories do not require project membership changes.
- Verified: SwiftPM test targets are path-based in `Package.swift`.
- Verified: `IbudoComponentTests` has an explicit source list in `project.yml`. New component test files under `IbudoTests` must be added to `IbudoComponentTests`, excluded from `IbudoUnitTests` when needed, and followed by `just generate`.

## Local Command Policy

- Do not commit unless explicitly requested.
- Prefer SwiftPM tests for pure `IbudoCore`, `IbudoServices`, `IbudoPaneRuntime`, and `IbudoCommands` behavior.
- Use repo `just` recipes for Xcode checks so shared DerivedData, serial execution, and `-enableCodeCoverage NO` are preserved.
- Use `just focused-test <scheme> <test-selector>` for app-shell, runtime bootstrap, session, and UI-facing component checks.
- Run `just generate` only when `project.yml` changes.
- Run `git diff --check` before completion.
- Tests can take at least two minutes; keep focused selectors while iterating.
- Do not put reusable build state under `/private/tmp`; remove disposable `/private/tmp/ibudo-*` artifacts created during verification.

## File / Ownership Map

- Create: `IbudoCore/FileTree/FileTreeContracts.swift`
  Owns root context, entry identity, entry metadata, directory state, filters, panel state, request identity, and explicit unavailable/failure reasons.
- Create: `IbudoCore/FileTree/FileTreePolicy.swift`
  Owns pure path normalization, root-boundary checks, static-noise classification, default filters, sorting contracts, request staleness checks, and bounded listing decisions.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/FileTreeContractSwiftPMTests.swift`
  Proves Codable/equality defaults, entry identity stability, filter defaults, root context values, and explicit state values.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/FileTreePolicySwiftPMTests.swift`
  Proves local path validation, static-noise detection, dotfile/noise filtering, sort order, 2,000-entry cap decisions, and stale-result identity.
- Create: `IbudoServices/FileTree/LocalFileTreeService.swift`
  Preferred location for the pure Foundation local directory listing service. Owns async off-main listing, stat/symlink classification, readable/missing/unavailable results, root-boundary validation, sorting, filtering, and per-directory row caps.
- Create: `IbudoServices/FileTree/FileTreeDiagnostics.swift`
  Owns bounded trace payload construction for listing and root-resolution diagnostics without raw directory contents.
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/LocalFileTreeServiceSwiftPMTests.swift`
  Proves listing, classification, sorting, filters, unreadable/missing states, symlink containment, and large-directory limiting using disposable temporary directories.
- Create: `IbudoCommands/FileTree/FileTreeActionHandlers.swift`
  Owns file-tree action availability, payload extraction, active Files panel/root validation, toggle/refresh/open/copy/reveal/open-external dispatch result mapping, and explicit failure/unavailable reasons.
- Modify: `IbudoCommands/BuiltInActions.swift`
  Registers `file_tree.refresh`, `file_tree.copy_path`, `file_tree.copy_relative_path`, `file_tree.reveal_in_finder`, `file_tree.open_externally`, `file_tree.toggle_dotfiles`, and `file_tree.toggle_noise`. Keeps existing `file_tree.open_preview`.
- Modify only if needed: `IbudoCommands/ActionRegistry.swift`
  Adds a `fileTreeActions` injection point if existing built-in construction cannot accept a separate handler bundle.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/FileTreeActionSwiftPMTests.swift`
  Proves descriptor IDs, categories, contexts, payload schemas, side effects, availability, invalid-path failures, remote unavailable behavior, and toggle availability.
- Modify/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests.swift`
  Proves the file-tree action catalog shape and that `file_tree.open_preview` remains the existing preview opener.
- Create: `Ibudo/FileTree/FileTreeRuntimeModel.swift`
  Owns per-workspace-tab tree runtime state, root retargeting, request generation, selected/expanded paths, filters, directory states, and stale-result rejection.
- Create: `Ibudo/FileTree/FileTreeRuntimeStore.swift`
  Owns runtime models keyed by workspace tab, selected-tab reconciliation, root resolution from action context, load/refresh/toggle/action APIs, and cleanup for removed tabs.
- Create: `Ibudo/FileTree/FileTreeExternalActions.swift`
  Owns pasteboard copy, Finder reveal, and system-open adapters for local paths inside the active root.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Wires file-tree runtime store, action handlers, AppShell model closures, trace/activity recorders, command availability refresh, and selected-tab reconciliation.
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
  Refreshes projections when selected tab, sidebar mode, or terminal-like context changes if the file-tree runtime needs explicit notification.
- Test: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`
  Preferred component coverage location for runtime wiring, root retargeting, action dispatch, trace/activity behavior, and selected-tab behavior.
- Create: `IbudoAppShell/FileTree/FileTreePanelModels.swift`
  Owns view-facing immutable models for header, rows, body states, actions, filters, keyboard navigation, and context menus.
- Create: `IbudoAppShell/FileTree/FileTreePanelView.swift`
  Owns the dense Files panel UI for header, loading/unavailable/error/empty/limited states, hierarchy rows, selection, disclosure, filter controls, context menu, and keyboard basics.
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
  Passes file-tree model/action/refresh closures into the right sidebar and preserves existing sidebar presentation/focus behavior.
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
  Renders `FileTreePanelView` only when `sidebarPresentation` is visible and active mode is `.files`; keeps Snippets and other modes unchanged.
- Modify if view model needs it: `IbudoAppShell/Snippets/SnippetsPanelModels.swift`
  Extracts or generalizes `RightSidebarPresentationState` helpers without changing snippets semantics.
- Test: `IbudoTests/FileTreePanelViewTests.swift`
  Preferred component/UI model coverage for root, loading, empty, failed, limited, unavailable, row interaction, keyboard actions, and no layout-breaking model output.
- Modify: `project.yml`
  Required only if new component test files are added.
- Generated: `Ibudo.xcodeproj/project.pbxproj`
  May change after `just generate` if `project.yml` changes.
- Do not modify: storage schema, session migrations, remote helper code, SSH/SFTP filesystem code, Git repository services, composer contracts, terminal Cmd-click/link routing, file preview read behavior, or file mutation workflows.

## Explicit Non-Goals

- Do not add file watching, FSEvents, coalesced automatic refresh, or watcher subscriptions. That is `file-preview.04`.
- Do not add local search, full file indexing, fuzzy file lookup, path search, content search, or search-result persistence. That is `file-preview.05`.
- Do not add remote file tree, SFTP reads, remote preview, remote helper RPC, or remote filesystem capability. That is `ssh.04` and `file-preview.06`.
- Do not add create, mkdir, rename, delete, trash, move, copy files, cut, paste, duplicate, drag/drop, or destructive confirmations.
- Do not add Git badges, ignored-file truth from Git, changed-only filtering, diffs, staging, or Git-aware context actions.
- Do not add composer chips, selected-line chips, file attachments, or composer targeting changes.
- Do not add terminal Cmd-click path detection, OSC hyperlink routing, path-under-cursor parsing, or terminal output linkification.
- Do not add "open terminal here" until a command-backed terminal creation route exists.
- Do not add editing, saving, formatting, conflict resolution, code intelligence, LSP state, or external editor preference UI.
- Do not persist directory entries, stat results, file contents, expanded paths, selected path, filters, in-flight requests, or listing tasks.
- Do not change `file_preview.open`, preview loading limits, Quick Look behavior, or read-only preview pane semantics except where `file_tree.open_preview` supplies `root_path`.

## Contract Values

Root resolution:

- Classify the last terminal-like pane's resolved terminal context before resolving any local cwd.
- If the resolved terminal context is SSH/remote, show remote unavailable and do not call local directory listing, even if a local fallback path is present.
- Only local terminal-like resolved contexts may list files, and only when `context.lastTerminalLikePane.resolvedTerminalContext.localCWD` is an absolute readable local directory.
- Preserve plain `ssh` command behavior inside a local terminal: if `TerminalContextResolver` still reports a local terminal context with a valid local cwd, the Files panel remains local.
- If no valid last terminal-like pane exists, show no terminal context.
- If the local cwd is missing, not a directory, or unreadable, show an explicit unavailable state with home-relative/redacted path display.
- Retarget only when selected workspace tab, source terminal-like pane, resolved local cwd, or context generation changes.
- Do not retarget when focus changes to browser, file preview, Changes, captured panel, snippets, command palette, composer, or the sidebar itself.

Directory loading:

- Load the root directory initially.
- Load children only when a directory expands or refreshes.
- Run listing/stat/symlink work off the main actor.
- Validate action targets and listed children are inside the active local root where root containment matters.
- Sort directories before files, then by localized standard name comparison.
- Hide dotfiles and static-noise entries by default.
- Static-noise entries are `.git`, `node_modules`, `vendor`, `dist`, `build`, `target`, `.next`, `.svelte-kit`, `.cache`, and `.DS_Store`.
- Cap each directory listing at 2,000 returned rows and surface a visible limited state.
- Preserve expanded and selected paths on refresh or same-root retarget when the paths still exist; otherwise fall back to the nearest still-valid ancestor.

Action descriptors:

| Action ID | Context | Payload | Side effects | Behavior |
| --- | --- | --- | --- | --- |
| `file_tree.open_preview` | `.fileTreePanel` | `path`, optional `root_path` | `.mutatesSession` | Existing action; opens/focuses a local preview pane for files only. Directories expand/collapse. |
| `file_tree.refresh` | `.fileTreePanel` | optional `path` | none | Refreshes root or target directory listing. |
| `file_tree.copy_path` | `.fileTreePanel` | `path` | `.mutatesExternalState` | Copies the plain absolute local path. |
| `file_tree.copy_relative_path` | `.fileTreePanel` | `path`, `root_path` | `.mutatesExternalState` | Copies the plain path relative to the active root. |
| `file_tree.reveal_in_finder` | `.fileTreePanel` | `path` | `.mutatesExternalState` | Reveals a local path through Finder. |
| `file_tree.open_externally` | `.fileTreePanel` | `path` | `.mutatesExternalState` | Opens a local path through the system opener. |
| `file_tree.toggle_dotfiles` | `.fileTreePanel` | empty | none | Toggles hidden dotfile visibility for runtime Files state. |
| `file_tree.toggle_noise` | `.fileTreePanel` | empty | none | Toggles static-noise visibility for runtime Files state. |

UI states:

- Header: root basename, home-relative full path tooltip, source pane title/index when available, refresh, and filter controls.
- Body: no terminal context, remote unavailable, loading root, failed root, empty directory, limited directory, and normal tree.
- Rows: disclosure for directories, SF Symbol file/folder icons, basename, subtle metadata where available, selected state, and hover/context actions where practical.
- Interaction: single click selects; double click or Return opens preview for a file; double click or Return expands/collapses a directory.
- Keyboard basics: Up/Down selection, Left collapse or parent, Right expand, Return primary action, and Command-R refresh when focus is in the tree and existing routing allows it.

Persistence:

- Persist only existing sidebar mode, visibility, and mode width state through `RightSidebarTabState`.
- Keep tree filters, expanded paths, selected path, cached entries, load states, and request generations as session-runtime state only.
- On restore, resolve from restored last terminal-like context and reload visible root data from the live local filesystem.

## Dangerous Operations

- Directory listing and stat operations are non-mutating, bounded, and discardable by request generation. Stale results must leave current runtime state unchanged.
- Copy actions write only plain path strings to the pasteboard. Pasteboard failures must return explicit failed action results and leave session/filesystem state unchanged.
- Finder reveal and system-open are externally visible local actions. They must validate the target is local, exists where required, and is inside the active root before invoking AppKit/NSWorkspace.
- Invalid paths, paths outside the active root, missing targets, remote contexts, inactive Files panel, and unavailable runtime state must return explicit unavailable or failed results.
- No file creation, deletion, rename, movement, watcher setup, indexing, migration, app reset, process shutdown, or external service write is part of this task.

## Observability

- Runtime traces must cover root resolved, retargeted, no-context, unavailable, and remote-unavailable states.
- Runtime traces must cover directory load started, completed, failed, limited, and stale-discarded states.
- Runtime traces must cover file-tree action dispatch result paths, including unavailable and failed outcomes.
- Activity Events should record user-visible failures such as unreadable root, repeated listing failure, reveal failure, open-external failure, and pasteboard copy failure.
- Do not record routine successful directory listings as Activity Events.
- Diagnostics may include workspace ID, workspace tab ID, panel mode, source pane ID, request ID, generation, entry kind, row count, cap, duration, and redacted/home-relative path.
- Diagnostics must not include file contents, directory contents, terminal output, raw provider payloads, credentials, unbounded paths, or symlink-expanded secret paths.

## Task 1: Core File Tree Contracts And Policy

**Goal:** Define the shared file-tree contracts and pure policy needed by services, actions, runtime, and UI.

**Files / Ownership:**

- Create: `IbudoCore/FileTree/FileTreeContracts.swift`
- Create: `IbudoCore/FileTree/FileTreePolicy.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/FileTreeContractSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/FileTreePolicySwiftPMTests.swift`

**Contract Delta:**

- Add `FileTreeRootContext`, `FileTreeEntry`, `FileTreeDirectoryState`, `FileTreePanelState`, filter state, request identity, and explicit unavailable/failure reason types.
- Entry IDs are stable within a root and derive from normalized path identity, not row position.
- Request identity includes workspace ID, workspace tab ID, panel mode, root path, directory path, source pane content ID, context generation, and request ID.
- Add pure policy for dotfile/static-noise filtering, directory-first sorting, 2,000-row limiting, local absolute path validation, root containment, and stale-result checks.
- Preserve the existing `LocalFileLocation` and `file_tree.open_preview` preview contract.
- Explicit non-goal: no filesystem access, UI, action descriptors, runtime store, persistence, watcher, search, remote tree, Git, or file mutation behavior.

**Required Evidence:**

- Before implementation, `swift test --filter FileTreeContractSwiftPMTests` is expected to fail because the contract types do not exist.
- After implementation, `swift test --filter FileTreeContractSwiftPMTests` passes.
- After implementation, `swift test --filter FileTreePolicySwiftPMTests` passes.
- Preferred selectors are adaptable to actual suite names created during execution.

**Implementation Guidance:**

- Keep value types `Sendable`, `Equatable`, and `Codable` where they cross runtime, action, or test boundaries.
- Reuse `WorkspaceID`, `WorkspaceTabID`, `PaneContentID`, and `PanelModeID` rather than string-only identifiers in core contracts where possible.
- Keep path policy lexical in core. Resolved symlink checks that touch the filesystem belong in the local listing service.

**Allowed Freedom:**

- Names may adapt to existing style if behavior and test coverage stay equivalent.
- The implementer may split policy helpers across files if the ownership remains in `IbudoCore/FileTree`.

**Do Not Change:**

- `PaneKind.isTerminalLike`.
- File preview contracts or preview read limits.
- Session payloads.

**Replan If:**

- Existing core target dependency direction prevents file-tree contracts from importing required identifier types.
- Root containment cannot be represented without filesystem access in core policy.

## Task 2: Local Directory Listing Service

**Goal:** Add a local-only listing service that produces bounded, classified directory results off the main actor.

**Files / Ownership:**

- Create: `IbudoServices/FileTree/LocalFileTreeService.swift`
- Create: `IbudoServices/FileTree/FileTreeDiagnostics.swift`
- Test: `SwiftPMTests/IbudoServicesSwiftPMTests/LocalFileTreeServiceSwiftPMTests.swift`

**Contract Delta:**

- Add an async local directory listing API that accepts the Task 1 request identity and returns loaded, limited, unavailable, or failed directory state.
- Validate local roots and directory paths before listing.
- Reject remote-like, empty, NUL-containing, relative-without-root, missing, unreadable, non-directory, and outside-root paths with explicit states.
- Classify entries as directory, file, symlink, package, or unknown using bounded filesystem metadata.
- Resolve symlink containment where a root boundary matters for actions.
- Apply dotfile/noise filters and directory-first localized sorting.
- Cap each directory result at 2,000 returned rows and report the limited state without blocking UI.
- Explicit non-goal: no watcher, search index, remote listing, Git ignored status, Git badges, file content reads, or mutating file operations.

**Required Evidence:**

- Before implementation, `swift test --filter LocalFileTreeServiceSwiftPMTests` is expected to fail because the service does not exist.
- After implementation, `swift test --filter LocalFileTreeServiceSwiftPMTests` passes and covers:
  - regular file, directory, symlink, package, and unknown classification where available on macOS;
  - hidden and static-noise filtering;
  - directory-first localized sort order;
  - missing, unreadable, outside-root, and non-directory states;
  - 2,000-row limiting;
  - off-main async execution.

**Implementation Guidance:**

- Prefer `IbudoServices` for the pure Foundation service so SwiftPM can test it quickly.
- If the service needs AppKit-only APIs, move only the concrete adapter to `Ibudo/FileTree` and keep request/result contracts in `IbudoCore`.
- Use disposable temporary directories from tests and clean them up after each test.
- Emit bounded diagnostics through helper types; do not construct unbounded trace dictionaries inline throughout the service.

**Allowed Freedom:**

- The exact package-directory detection may be conservative as long as ordinary directories and files are correct and package behavior is tested on stable macOS fixtures.

**Do Not Change:**

- `LocalFilePreviewService`.
- Git services.
- SSH or remote helper services.

**Replan If:**

- macOS permissions make unreadable-directory behavior impossible to test reliably in the target environment; replace that assertion with an injected `FileManager`/filesystem adapter failure test.

## Task 3: Runtime Root Resolution And Tree State

**Goal:** Add per-workspace-tab Files runtime state that follows only the selected tab's last terminal-like local cwd and rejects stale listing results.

**Files / Ownership:**

- Create: `Ibudo/FileTree/FileTreeRuntimeModel.swift`
- Create: `Ibudo/FileTree/FileTreeRuntimeStore.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify if needed: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`
- Modify: `project.yml` if the test file is new

**Contract Delta:**

- Add runtime models keyed by workspace tab ID, not by focused pane.
- Resolve the terminal context kind first, then resolve roots only from local terminal-like `ActionContextSnapshot.lastTerminalLikePane.resolvedTerminalContext.localCWD`.
- SSH/remote resolved terminal context takes precedence over any local cwd fallback, shows remote unavailable, and does not call the local listing service.
- A plain `ssh` command running inside a local terminal remains local when `TerminalContextResolver` reports a local context with a valid local cwd.
- No terminal-like context shows no terminal context and does not call the local listing service.
- Missing, unreadable, non-directory, and outside-root cwd values produce explicit unavailable states.
- Retarget only when selected workspace tab, source terminal-like pane, resolved local cwd, or context generation changes.
- Discard stale listing results when root, source pane, generation, selected workspace tab, or directory path no longer matches.
- Preserve expanded and selected paths for same-root refresh when they still exist.
- Explicit non-goal: no durable persistence of file-tree UI state.

**Required Evidence:**

- Before implementation, `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests` is expected to fail if the new component test class/file is added first.
- After implementation, the focused component selector passes and proves:
  - Files root follows last focused local terminal-like pane;
  - focus changes to browser, file preview, Changes, captured panel, snippets, and sidebar do not retarget;
  - SSH/remote context takes precedence over local cwd resolution, surfaces remote unavailable, and does not call local listing;
  - a plain `ssh` command in a local terminal remains local when the resolver reports a local cwd;
  - stale listing results are discarded after retarget;
  - selected workspace tab switches use that tab's own Files runtime state.
- Run `just generate` before the focused test if `project.yml` changes.
- Preferred selector is adaptable if coverage is added to an existing component test class.

**Implementation Guidance:**

- Use existing `WorkspaceTabActionContextProjection` and runtime bootstrap refresh patterns rather than inspecting raw pane, tmux, nvim, shell, SSH, or provider state from the tree runtime.
- Keep tree runtime state on the main actor; delegate filesystem listing to the async service.
- Use monotonically increasing generation/request IDs for each root retarget and directory load.

**Allowed Freedom:**

- The runtime may eagerly load only the root on retarget; child loading should remain expansion-driven.
- The model may store entries by directory path or entry ID as long as selection, expansion, and stale rejection remain stable.

**Do Not Change:**

- Pane focus reducer semantics.
- Terminal context resolver ownership.
- Session restore planner or storage schema.
- Preview pane retargeting behavior.

**Replan If:**

- Existing runtime bootstrap cannot observe selected-tab/sidebar/context changes without creating a broader sidebar state owner.

## Task 4: File Tree Action Registry Wiring

**Goal:** Route all visible Files panel actions through `ActionRegistry` with local-root validation and explicit results.

**Files / Ownership:**

- Create: `IbudoCommands/FileTree/FileTreeActionHandlers.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Modify only if needed: `IbudoCommands/ActionRegistry.swift`
- Create: `Ibudo/FileTree/FileTreeExternalActions.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/FileTreeActionSwiftPMTests.swift`
- Modify/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`

**Contract Delta:**

- Keep `file_tree.open_preview` as the existing preview-opening action and ensure directories do not dispatch preview opens.
- Add refresh, copy absolute path, copy relative path, reveal in Finder, open externally, toggle dotfiles, and toggle static-noise descriptors.
- File-tree actions require an active Files panel with a local root, except filter toggles, which may run whenever a Files runtime model exists.
- Action targets must be selected or payload-targeted entries inside the active root.
- Copy actions copy plain strings, not shell-escaped strings.
- Reveal/open external actions are local-only and use app-owned external adapters.
- Invalid paths, outside-root paths, missing targets, remote contexts, inactive Files panel, and unavailable runtime state return explicit unavailable or failed results.
- Explicit non-goal: path insertion into terminals, terminal creation, mutation, Git-aware actions, remote actions, and destructive confirmations.

**Required Evidence:**

- `swift test --filter FileTreeActionSwiftPMTests` passes.
- `swift test --filter BuiltInActionCatalogSwiftPMTests` passes.
- Focused component coverage passes for runtime action dispatch, including:
  - `file_tree.open_preview` dispatches through the preview path with `root_path`;
  - refresh invokes directory reload;
  - copy path and copy relative path validate roots and write expected plain strings through an injected adapter;
  - reveal/open external validate local paths and report failures;
  - remote or inactive Files panel returns unavailable without external calls.

**Implementation Guidance:**

- Match existing action handler style from `FilePreviewActionHandlers`.
- Mark external actions with `.mutatesExternalState`; mark `file_tree.open_preview` with `.mutatesSession` through the existing descriptor.
- Keep path validation in handlers/runtime before invoking pasteboard/Finder/NSWorkspace adapters.

**Allowed Freedom:**

- File-tree handlers may be separate from or composed with `FilePreviewActionHandlers` as long as `file_tree.open_preview` remains the preview opener and new tree actions are tree-owned.

**Do Not Change:**

- `file_preview.*` pane action behavior.
- Root Search inclusion rules beyond what the new descriptors require.
- Local-control allowlist behavior unless existing tests show new file-tree external actions need explicit allowlist decisions.

**Replan If:**

- Existing `ActionRegistry.builtIns` cannot accept a new handler bundle without a larger registry API change.

## Task 5: Files Panel UI

**Goal:** Replace the `.files` sidebar placeholder with a dense, utilitarian tree panel that renders runtime state and dispatches tree actions.

**Files / Ownership:**

- Create: `IbudoAppShell/FileTree/FileTreePanelModels.swift`
- Create: `IbudoAppShell/FileTree/FileTreePanelView.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
- Modify if needed: `IbudoAppShell/Snippets/SnippetsPanelModels.swift`
- Test: `IbudoTests/FileTreePanelViewTests.swift`
- Modify: `project.yml` if the test file is new

**Contract Delta:**

- Render Files only when the right sidebar is visible and active mode is `.files`.
- Render root header with basename, home-relative full path tooltip, source pane title/index when available, refresh action, and filter controls.
- Render no terminal context, remote unavailable, loading, failed, empty, limited, and normal tree states.
- Render hierarchy rows with disclosure controls for directories, SF Symbol icons, basename, optional subtle metadata, selection, and hover/context actions where practical.
- Single click selects; double click or Return opens preview for files and expands/collapses directories.
- Context menu includes Open Preview, Copy Path, Copy Relative Path, Reveal in Finder, Open Externally, and Refresh with action availability reflected.
- Keyboard basics cover Up/Down, Left, Right, Return, and Command-R while focus is in the tree if this does not conflict with existing routing.
- Every visible file-tree command in the Files panel emits a named `file_tree.*` `ActionRequest` through the action dispatcher/registry.
- Direct UI/runtime handling is limited to local row selection and directory expand/collapse state.
- Refresh, Open Preview, Copy Path, Copy Relative Path, Reveal in Finder, Open Externally, Toggle Dotfiles, and Toggle Noise dispatch through `ActionRegistry`; the view must not call runtime, pasteboard, Finder, system-open, or preview handlers directly.
- Sidebar interaction may take keyboard focus but must not update `lastFocusedTerminalLikePaneContentID`.
- Explicit non-goal: no editor UI, no search field, no Git badges, no inline mutation controls, no drag/drop, and no terminal path insertion.

**Required Evidence:**

- `just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests` passes if the test file is new.
- UI/model tests prove root, loading, empty, failed, limited, remote unavailable, no-context, row selection, action requests, filter toggles, and keyboard intents.
- `FileTreePanelViewTests` asserts exact action IDs for visible commands: `file_tree.refresh`, `file_tree.open_preview`, `file_tree.copy_path`, `file_tree.copy_relative_path`, `file_tree.reveal_in_finder`, `file_tree.open_externally`, `file_tree.toggle_dotfiles`, and `file_tree.toggle_noise`.
- UI/model tests assert selection and directory expand/collapse are the only visible interactions handled without an `ActionRequest`.
- Runtime component tests prove interacting with the sidebar does not retarget the Files root away from the last terminal-like pane.
- Run `just generate` first if `project.yml` changes.
- Preferred selectors are adaptable if coverage is added to an existing component test class.

**Implementation Guidance:**

- Follow existing AppShell sidebar styling: dense rows, restrained colors, SF Symbols, and small controls.
- Keep view state minimal and model-driven; runtime state stays in `Ibudo`.
- Use closures for action dispatch only; refresh, preview open, copy, reveal, external open, and filter toggles must all flow through named `file_tree.*` action requests instead of direct runtime imports into AppShell.
- Keep text within row/header bounds with truncation and tooltips rather than expanding the sidebar layout.

**Allowed Freedom:**

- Row virtualization is optional in `.03` if the 2,000-row cap keeps rendering acceptable.
- Metadata display may be limited to kind/size/date if available without layout noise.

**Do Not Change:**

- Snippets panel behavior.
- Status bar mode switching semantics.
- Right sidebar split-view sizing behavior except where Files needs existing width bounds.

**Replan If:**

- Rendering 2,000 rows causes unacceptable UI stalls even with lazy SwiftUI containers; add a bounded visible-row/windowing approach inside this task rather than expanding scope to search/indexing.

## Task 6: Persistence Boundary, Restore Behavior, And Diagnostics

**Goal:** Prove `.03` persists only existing sidebar state, reloads live tree data after restore, and emits bounded diagnostics/activity for failure paths.

**Files / Ownership:**

- Modify/Test: `IbudoTests/SessionSnapshotProjectionTests.swift`
- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift`
- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify if needed: `Ibudo/SessionPayloads.swift` only to preserve existing sidebar payload behavior, not to add file-tree payloads.

**Contract Delta:**

- Session snapshots continue to include only `RightSidebarTabState` for active mode, visibility, and mode widths.
- Snapshots do not include tree entries, stat results, file contents, expanded paths, selected path, filters, request IDs, generations, listing tasks, watcher subscriptions, or cached failures.
- Restore uses existing sidebar state, selected workspace tab, and restored last terminal-like context to reload live root data.
- Restore with remote/SSH last terminal-like context takes precedence over local cwd resolution, shows remote unavailable, and does not call local listing.
- Restore with missing/unreadable cwd shows explicit unavailable state and records bounded diagnostics if user-visible.
- Activity Events cover user-visible failures only; routine successful listings are trace-only.

**Required Evidence:**

- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests` passes for added restore assertions.
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests` passes for trace/activity assertions.
- `just focused-test IbudoComponentTests IbudoComponentTests/SessionSnapshotProjectionTests` passes if snapshot tests live in the component scheme; otherwise use the scheme where the existing selector is registered.
- Source inspection confirms no file-tree-specific durable payload was added beyond existing sidebar state.

**Implementation Guidance:**

- Prefer tests that inspect encoded session payloads for absence of file-tree keys.
- Use existing runtime trace recorder and Activity Event store patterns from preview and focus work.
- Redact or home-relativize paths before UI-facing diagnostics or activity messages.

**Allowed Freedom:**

- If an existing restore test file is already the right location, add focused cases there instead of creating a new file.

**Do Not Change:**

- Storage schema or migrations.
- File preview session payload shape.
- Terminal/SSH restore launch behavior.

**Replan If:**

- Existing sidebar state is insufficient to reopen the Files mode after restore, requiring a durable file-tree payload.

## Final Verification

Run these checks after all tasks are complete:

```sh
git diff --check
swift test --filter FileTreeContractSwiftPMTests
swift test --filter FileTreePolicySwiftPMTests
swift test --filter LocalFileTreeServiceSwiftPMTests
swift test --filter FileTreeActionSwiftPMTests
swift test --filter BuiltInActionCatalogSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests
just build-debug-app
```

Run `just generate` before focused Xcode checks if `project.yml` changed.

Run this scoped exclusion scan against implementation-owned paths:

```sh
rg -n "FSEvent|FileWatcher|DispatchSourceFileSystemObject|fs\\.list|SFTP|file_tree\\.(create|mkdir|rename|delete|move|copy_file|paste|insert_path|open_terminal)|git_status|composer_chip|OSC|cmd_click" \
  Ibudo/FileTree IbudoAppShell/FileTree IbudoCore/FileTree IbudoServices/FileTree IbudoCommands/FileTree \
  SwiftPMTests/IbudoCoreSwiftPMTests/FileTree* \
  SwiftPMTests/IbudoServicesSwiftPMTests/*FileTree* \
  SwiftPMTests/IbudoCommandsSwiftPMTests/*FileTree* \
  IbudoTests/*FileTree*
```

Expected result: no production implementation of excluded watcher, remote, mutating file, Git badge, composer chip, or terminal linkification scope. Test names or assertions may mention excluded terms only to prove they remain unavailable or absent.

`file-preview.03` is complete when evidence shows:

- The Files sidebar mode renders a local tree for the selected workspace tab's last focused terminal-like local cwd.
- Browser, file preview, Changes, captured panel, snippets, command palette, composer, and sidebar focus do not retarget the tree.
- Open preview, refresh, reveal/open external, copy, and filter toggle actions dispatch through the action registry with explicit unavailable/failure results.
- Directory loading is lazy, async, generation-checked, sorted, filtered, and visibly capped at 2,000 rows per directory.
- SSH/remote contexts take precedence over local cwd resolution, show explicit remote-unavailable state, and do not call local filesystem APIs.
- Plain `ssh` commands inside local terminals remain local only when the terminal context resolver reports a local cwd.
- Only existing sidebar state is persisted; file-tree entries and UI runtime state are not persisted.
- Focused pure, runtime, app-shell, restore, and build checks pass.
