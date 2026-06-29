# Ibudo Snippets 02 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Add the `snippets.02` snippets panel, Root Search snippet source, and focused local-terminal snippet paste workflow without expanding into `composer.03`.

**Architecture:** Keep snippet data app-global and store-backed through the existing `SnippetStore`. Add snippet actions and pure search rows in `IbudoCommands`, keep app-shell views storage-free through injected snapshots and dispatch closures, and wire storage, pasteboard, terminal paste, panel refresh, and palette refresh from `Ibudo`. Terminal paste is a narrow local-terminal seam that uses the current clipboard-backed Ghostty paste binding with pasteboard preservation.

**Tech Stack:** Swift 6, SwiftUI, AppKit, SwiftPM, Swift Testing, XCTest, GRDB, XcodeGen, `just`.

**Source Spec:** `docs/specs/2026-06-27-ibudo-snippets-02-design.md`

---

## Constraints

- Do not commit unless explicitly requested.
- Keep the work inside `snippets.02: Snippets Panel And Palette Source`.
- Satisfy the catalog exit criteria:
  - Snippets panel lists app-global snippets.
  - Palette can find snippets.
  - Snippet paste targets the focused terminal according to action context.
  - Snippet create/edit/delete actions persist changes.
- Preserve the `composer.03` boundary. Do not add composer insertion, composer draft mutation, general paste-target memory, target chooser UI, SSH paste, browser/native input paste, or composer send behavior.
- Do not add snippet tags, folders, aliases, favorites, scopes, placeholders, tab stops, import/export, sync, hand-editable snippet files, executable saved commands, workflow arguments, cwd capture, environment variables, startup-command templates, large-paste confirmation, paste preview, automatic Return, or clear-before-paste.
- Do not add migrations or change the existing `snippets` schema.
- `IbudoAppShell` must not import `IbudoStorage` or retain `SnippetStore`.
- `IbudoCommands` must not import `IbudoStorage`; command handlers use injected closures for store-backed work.
- `IbudoCommands` must not import `IbudoTerminalRuntime`; terminal-runtime paste result types stay behind `Ibudo` runtime wiring.
- Production panel controls dispatch `ActionRequest`s through `ActionDispatcher`; they do not call `SnippetActionHandlers` or `WorkspaceTabStore` mutations directly.
- The command-palette action panel remains unavailable in this task. Snippet rows expose Copy/Edit secondary metadata only.
- Code should be self-documenting. Do not add explanatory comments instead of clearer names and structure.
- Run Swift/Xcode/`just` commands with elevated permissions when the executor environment supports explicit escalation.
- Use `-enableCodeCoverage NO` for Xcode tests, the shared DerivedData path from `justfile`, and repo `just` recipes.
- Tests may take at least two minutes. Prefer focused checks while iterating, then run the final commands listed below.
- Do not leave build/test artifacts in `/private/tmp`.
- Leave unrelated dirty or untracked files untouched. The untracked source spec is an input, not something this plan modifies.

## Repo Reconciliation

- Verified source spec: `docs/specs/2026-06-27-ibudo-snippets-02-design.md`.
- Verified catalog entry: `docs/specs/2026-06-02-ibudo-task-catalog.md` defines `snippets.02` as the snippets panel and command palette source for paste/copy/edit actions.
- Verified dependency tracker state: `snippets.01`, `command-system.03`, `terminal.04`, `storage-restore.02`, `workspace.03`, and `storage-restore.03` are complete; `snippets.02` is not started.
- Verified `SnippetID`, `Snippet`, `SnippetDraft`, `SnippetValidationError`, and `SnippetStore` already exist from `snippets.01`.
- Verified `SnippetStore` owns CRUD over `snippets (id, title, body, created_at, updated_at)` and list ordering; `snippets.02` should consume it, not rebuild storage.
- Verified `ActionCategory` has no `.snippets` case yet.
- Verified `RootSearchResultKind` already has `.snippet`; `RootSearchRow` already carries primary and secondary action metadata.
- Verified current `RootSearchRow` searchable text is derived from title, subtitle, and action ID only. Full-body snippet search requires a narrow searchable-corpus extension.
- Verified `ActionRootSearchSource` hides actions with required payloads. Parameterized `snippet.*` actions will not appear as generic action rows.
- Verified `CommandPaletteController.runSelected()` dispatches `selectedRow.primaryAction` with payload and keeps the action panel unavailable.
- Verified `WorkspaceTabActionHandlers` currently covers create/select/rename/close only.
- Verified `RightSidebarTabState` already stores active mode, visibility, and widths, and session payloads already round-trip those fields.
- Verified `WorkspaceTabStore.updateSidebarMode` changes only active mode, not visibility.
- Verified current action context projection exposes `activePanelMode` from `sidebarState.activeMode` without checking `sidebarState.isVisible`; `snippets.02` must fix this for hidden sidebars.
- Verified `AppShellView` owns sidebar visibility and active mode in local state today; the snippets path must move that wiring to selected-tab state.
- Verified `SessionPersistenceCoordinator` durable session writes use `DurableSessionActionPolicy`; `workspace_tab.toggle_snippets_sidebar` must be added there and marked `.mutatesSession`.
- Verified `TerminalRuntimeRegistry` has running-state checks but no paste delivery API.
- Verified Ghostty AppKit terminal views can invoke `performBindingAction("paste_from_clipboard")`; snippet paste must use that path with pasteboard preservation and must not use direct `sendText`.
- Verified `IbudoCommands` depends on `IbudoCore` only in `Package.swift` and `project.yml`; do not add or imply an `IbudoCommands` dependency on `IbudoTerminalRuntime`.
- Verified `Package.swift` includes SwiftPM targets for `IbudoCore`, `IbudoCommands`, `IbudoPaneRuntime`, `IbudoStorage`, and `IbudoTerminalRuntime`; new SwiftPM files under existing paths should not require package changes.
- Verified `project.yml` explicitly lists component-test source files; new component test files need target membership updates and `just generate`.

## File And Ownership Map

- Modify: `IbudoCommands/ActionDescriptor.swift`
  Owns `ActionCategory.snippets`.
- Modify: `IbudoCommands/BuiltInActions.swift`
  Owns registration of `snippet.*` descriptors and `workspace_tab.toggle_snippets_sidebar`.
- Create: `IbudoCommands/Snippets/SnippetActionHandlers.swift`
  Owns injected snippet action handler closures, payload extraction, delete confirmation validation, paste-target resolution, command-layer paste outcome mapping, and command-result mapping.
- Create: `IbudoCommands/RootSearch/SnippetRootSearchSource.swift`
  Owns pure snippet-to-Root-Search-row mapping.
- Modify: `IbudoCommands/RootSearch/RootSearchModels.swift`
  Owns the narrow searchable-corpus addition needed for full snippet-body search.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/SnippetActionSwiftPMTests.swift`
  Proves snippet descriptors, handler behavior, payload validation, delete confirmation, and focused local-terminal paste targeting.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/SnippetRootSearchSourceSwiftPMTests.swift`
  Proves snippet row IDs, primary/secondary action metadata, preview text, category, context, and full-body search.
- Modify/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionRootSearchSourceSwiftPMTests.swift`
  Proves generic action search still hides required-payload snippet actions.
- Modify/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/RootSearchEngineSwiftPMTests.swift`
  Proves the searchable-corpus addition does not regress existing ranking.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
  Owns any small result type needed for sidebar visibility/toggle mutation.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
  Owns selected-tab sidebar visibility and toggle mutations.
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+TabLifecycle.swift`
  Proves sidebar mode/visibility toggle behavior and tab-local preservation.
- Modify: `Ibudo/WorkspaceTabActionRuntimeHandlers.swift`
  Owns runtime-backed handler for `workspace_tab.toggle_snippets_sidebar`.
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
  Owns hidden-sidebar active-panel projection.
- Modify: `Ibudo/SessionPersistenceCoordinator.swift`
  Owns durable session policy entry for the snippets sidebar toggle.
- Modify/Test: `IbudoTests/PaneRuntime/WorkspaceTabActionContextTests.swift`
  Proves hidden sidebars project no active snippets panel and visible snippets sidebars do.
- Modify/Test: `IbudoTests/IbudoAppDispatchSupportSessionPersistenceTests.swift`
  Proves snippets sidebar toggle writes session state once through dispatch.
- Modify: `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`
  Owns paste delivery result/protocol contracts.
- Modify: `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
  Owns delivery-capable state checks and typed paste dispatch.
- Modify: `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
  Owns production clipboard-backed Ghostty paste binding.
- Modify: `IbudoTerminalRuntime/Adapters/HeadlessTerminalRuntimeAdapter.swift`
  Owns test-capable paste recording if the implementation uses the existing headless adapter for paste tests.
- Modify: `IbudoTerminalRuntime/Adapters/UnavailableTerminalRuntimeAdapter.swift`
  Owns unavailable paste result if the adapter adopts the new protocol.
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalRuntimeRegistrySwiftPMTests.swift`
  Proves paste delivery succeeds only for live local terminals and preserves authored text.
- Create: `IbudoAppShell/Snippets/SnippetsPanelModels.swift`
  Owns storage-free panel state, filtering, draft validation display state, selection/editing state, and action request construction.
- Create: `IbudoAppShell/Snippets/SnippetsPanelView.swift`
  Owns the dense right-sidebar snippets panel view.
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
  Owns injected snippet panel state, selected-tab sidebar presentation, and right-sidebar content routing.
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
  Owns right-sidebar rendering changes needed to host the real snippets panel.
- Modify: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
  Owns replacing stale Snippets placeholder copy with real panel metadata if needed.
- Test: `IbudoTests/AppShellSnippetsPanelTests.swift`
  Proves panel model filtering, drafts, validation display, and dispatched action requests.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Owns `SnippetStore` retention, snippet cache/load state, snippet action handler construction, palette row merging, and refresh callbacks.
- Modify: `Ibudo/IbudoApp.swift`
  Owns passing snippet panel state and dispatch closures into the main window.
- Modify: `Ibudo/IbudoAppDispatchSupport.swift`
  Owns projection/session refresh hooks if snippet actions need to refresh app-shell state after dispatch.
- Create: `IbudoTests/RuntimeLaunchBootstrapSnippetsTests.swift`
  Owns component evidence for runtime wiring, palette rows, panel persistence flows, copy/paste closures, and refresh behavior.
- Modify: `project.yml`
  Add any new Xcode component test files and exclude them from `IbudoUnitTests` when they require the component test target.
- Generated: `Ibudo.xcodeproj/project.pbxproj`
  May change after `just generate`.
- Do not modify: `IbudoStorage/Snippets/SnippetStore.swift`, `IbudoStorage/InitialSchemaMigration.swift`, `IbudoStorage/DatabaseMigration.swift`, or schema/migration files unless repo evidence contradicts the verified contract. If that happens, stop and replan.

## Contract Shapes

Preferred shape; adapt names to existing local style while preserving behavior:

```swift
public struct SnippetActionHandlers: Sendable {
  public static let deleteConfirmationID: ActionConfirmationID = "snippet-delete"
}
```

Preferred shape for injected snippet operations:

```swift
@Sendable (SnippetID) throws -> Snippet?
@Sendable (SnippetDraft) throws -> Snippet
@Sendable (SnippetID, SnippetDraft) throws -> Snippet?
@Sendable (SnippetID) throws -> Bool
@Sendable (String) -> Void
@Sendable (String, PaneContentID) -> SnippetPasteDeliveryOutcome
@Sendable (SnippetID) -> ActionDispatchResult
@Sendable () -> Void
```

Preferred shape for command-layer paste outcome; keep it owned by `IbudoCommands`
or `IbudoCore`, not `IbudoTerminalRuntime`:

```swift
public enum SnippetPasteDeliveryOutcome: Equatable, Sendable {
  case delivered(PaneContentID)
  case unavailable(PaneContentID, reason: String, diagnosticCode: String)
  case failed(PaneContentID, message: String, diagnosticCode: String)
}
```

Preferred shape for Root Search rows; the exact initializer name may adapt:

```swift
RootSearchRow(
  ...,
  searchableText: "\(snippet.title) \(snippet.body)"
)
```

Preferred shape for terminal paste delivery:

```swift
public enum TerminalPasteDeliveryResult: Equatable, Sendable {
  case delivered(PaneContentID)
  case unavailable(PaneContentID, reason: String, diagnosticCode: String)
  case failed(PaneContentID, message: String, diagnosticCode: String)
}

@MainActor
public protocol TerminalClipboardPasteDeliveringAdapter: AnyObject {
  func pasteFromClipboard(to paneContentID: PaneContentID) -> Bool
}
```

The implementation may use a small pasteboard abstraction for testability. The production behavior is contractual: snapshot the general pasteboard, write snippet text, invoke Ghostty `paste_from_clipboard`, then restore the pasteboard.

`TerminalPasteDeliveryResult` remains an `IbudoTerminalRuntime` contract. `Ibudo`
runtime wiring translates it into the command-layer paste outcome before invoking
`SnippetActionHandlers`.

## Dangerous Operations

- `snippet.delete` is destructive user-data deletion.
- `snippet.delete` must require dispatcher confirmation with a stable non-empty confirmation ID.
- The delete handler must reject `.none`, empty confirmation IDs, and wrong confirmation IDs without deleting.
- Delete must target exactly one snippet ID. It must not delete by title, body, index, search query, workspace, cwd, repo, pane, terminal, or broad table predicate.
- Delete cancellation, unavailable dispatch, stale snippet ID, wrong confirmation ID, and storage failure leave existing rows unchanged.
- Tests must seed at least two snippets and prove deleting one does not delete the other.
- Terminal paste temporarily writes snippet text to the general pasteboard. It must first snapshot restorable pasteboard contents, refuse or fail before delivery if preservation cannot be established, restore after delivery, and never fallback to leaving snippet text on the pasteboard.
- Terminal paste must return unavailable when the focused pane is missing, non-terminal, SSH terminal, not running, destroyed, closing, failed, waiting for window, waiting for size, pending surface, or recorded only.
- No schema deletion, migration rollback, table reset, filesystem cleanup, process shutdown, external service write, or app reset is part of this task.

## Observability

- Activity logging is not required for successful snippet create/update/delete/copy/paste.
- Existing dispatch tracing and unavailable/failure result paths cover action failures.
- Runtime snippet loading failures must not crash palette search or blank generic action rows. Surface a concise panel failure state and, where current runtime patterns make it natural, record a concise trace diagnostic for snippet loading failure.
- Terminal paste delivery should return typed diagnostic codes for unavailable and failed paths so action handlers and tests can map them into `ActionDispatchResult`.

## Task 1: Command Contracts And Snippet Root Search

**Goal:** Add snippet action descriptors and pure snippet search rows without runtime storage wiring.

**Files / Ownership:**

- Modify: `IbudoCommands/ActionDescriptor.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Create: `IbudoCommands/Snippets/SnippetActionHandlers.swift`
- Create: `IbudoCommands/RootSearch/SnippetRootSearchSource.swift`
- Modify: `IbudoCommands/RootSearch/RootSearchModels.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/SnippetActionSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/SnippetRootSearchSourceSwiftPMTests.swift`
- Modify/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionRootSearchSourceSwiftPMTests.swift`
- Modify/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/RootSearchEngineSwiftPMTests.swift`

**Contract Delta:**

- Add `ActionCategory.snippets = "Snippets"`.
- Add `snippet.paste`, `snippet.copy`, `snippet.create`, `snippet.edit`, `snippet.update`, and `snippet.delete` descriptors.
- Add required payload schemas:
  - `snippet.paste`: `snippet_id`
  - `snippet.copy`: `snippet_id`
  - `snippet.create`: `title`, `body`
  - `snippet.edit`: `snippet_id`
  - `snippet.update`: `snippet_id`, `title`, `body`
  - `snippet.delete`: `snippet_id`
- Use descriptor contexts from the spec:
  - Paste, copy, edit: `.workspace`
  - Create, update, delete: `.snippetsPanel`
- Add `workspace_tab.toggle_snippets_sidebar` descriptor with no payload, context `.workspaceTab`, and `.mutatesSession`.
- Add `snippet.delete` confirmation prompt with a stable non-empty confirmation ID and destructive prompt.
- Add `SnippetActionHandlers` with injected closures so `IbudoCommands` has no storage import.
- Add paste-target resolution inside command logic: only `context.focusedPane` with `kind == .terminal` can paste.
- Return unavailable for missing focus, non-terminal focus, SSH terminal focus, stale IDs, missing snippets, and terminal delivery unavailable paths.
- Return failures for invalid payloads, validation failures surfaced from `SnippetDraft`, storage errors, copy errors if represented by injected copy closure, and terminal delivery failures.
- Keep terminal-runtime result types out of this API; injected terminal paste closures return the command-layer paste outcome.
- Keep `snippet.*` descriptors out of generic action rows because each has required payload fields.
- Add `SnippetRootSearchSource` that maps each snippet to one `.snippet` row:
  - Row ID `snippet:<snippet_id>`
  - Type label `Snippet`
  - Category `Snippets`
  - Title from snippet title
  - Subtitle is a bounded single-line body preview
  - Search corpus includes full title and full body
  - Row-level `actionID == nil`
  - Primary action `snippet.paste` with `snippet_id`
  - Secondary actions include Copy and Edit with `snippet_id`
  - No Delete secondary metadata
- Row context is `.snippetsPanel` when `context.capturedActionContext.activePanelMode == .snippets`; otherwise `.workspace`.
- `ActionRootSearchSource.searchCategory(for:)` maps `.snippets` to `Snippets`.

**Required Evidence:**

- Before implementation, `swift test --filter SnippetActionSwiftPMTests` and `swift test --filter SnippetRootSearchSourceSwiftPMTests` fail because the tests reference missing snippet action/search types.
- After implementation:

```text
swift test --filter SnippetActionSwiftPMTests
swift test --filter SnippetRootSearchSourceSwiftPMTests
swift test --filter ActionRootSearchSourceSwiftPMTests
swift test --filter RootSearchEngineSwiftPMTests
```

- Passing evidence must include:
  - All snippet descriptors exist with expected category, context, required payload schemas, and confirmation rules.
  - `workspace_tab.toggle_snippets_sidebar` exists, has no payload, has `.workspaceTab` context, and has `.mutatesSession`.
  - Generic `ActionRootSearchSource` does not produce rows for incomplete `snippet.*` actions.
  - Snippet search rows can be found by title, visible preview, and body text beyond the preview.
  - Query terms `snippet`, `paste`, `copy`, and `edit` do not match every snippet row by hidden action ID.
  - Root Search can rank combined action rows and snippet rows without changing existing action-row behavior.
  - Paste availability accepts focused local terminal and rejects missing, SSH, browser, file preview, changes, captured panel, and snippets-panel-only contexts.

**Implementation Guidance:**

- Keep action payload extraction close to `SnippetActionHandlers`.
- Use existing `ActionDispatchResult` failure/unavailable shapes and concise diagnostic codes.
- Prefer a small extra `RootSearchRow` initializer parameter over making the visible subtitle contain the full snippet body.
- Keep `SnippetRootSearchSource` pure and synchronous.
- Do not import `IbudoTerminalRuntime` from `IbudoCommands`; adapt names around a command-owned or core-owned paste outcome shape.

**Allowed Freedom:**

- File names may adapt if the repo has a stronger local command organization, but keep command code inside `IbudoCommands`.
- Handler closure grouping may adapt as long as `IbudoCommands` remains storage-free and tests can inject deterministic behavior.

**Do Not Change:**

- Do not execute command-palette secondary actions.
- Do not add action aliases, user keywords, external fuzzy search dependencies, or palette action-panel UI.
- Do not change `ActionDescriptor` to support multiple contexts.
- Do not change `SnippetStore`.

**Replan If:**

- Existing action registration cannot accept snippet handlers without a broader `ActionRegistry.builtIns` signature change than this task justifies.
- Root Search full-body matching requires changing ranking semantics beyond adding explicit searchable corpus.

## Task 2: Selected-Tab Snippets Sidebar State

**Goal:** Make the Snippets entrypoint mutate selected-tab right-sidebar state through registered action dispatch.

**Files / Ownership:**

- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Modify: `Ibudo/WorkspaceTabActionRuntimeHandlers.swift`
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Modify: `Ibudo/SessionPersistenceCoordinator.swift`
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+TabLifecycle.swift`
- Modify/Test: `IbudoTests/PaneRuntime/WorkspaceTabActionContextTests.swift`
- Modify/Test: `IbudoTests/IbudoAppDispatchSupportSessionPersistenceTests.swift`

**Contract Delta:**

- Add a narrow selected-tab sidebar mutation, preferred shape adaptable:

```swift
public func toggleSidebarMode(_ mode: PanelModeID, for id: WorkspaceTabID, now: Date = Date())
```

- Selecting Snippets when the selected tab's sidebar is hidden or active on another mode sets `isVisible = true` and `activeMode = .snippets`.
- Selecting Snippets again when visible and active on `.snippets` sets `isVisible = false` and preserves `activeMode = .snippets`.
- Do not redefine `RightSidebarTabState` default values.
- Existing restored `isVisible` values remain authoritative until the user toggles.
- `ActionContextSnapshot.activePanelMode` is `nil` when the selected tab's sidebar is hidden.
- `ActionContextSnapshot.activePanelMode` is `.snippets` only when the sidebar is visible and active on snippets.
- When selected snippet state is available to the existing action-context path, `ActionContextSnapshot.selectedPanelItemID` carries the selected snippet ID.
- If selected snippet state cannot reach action context without broader panel-placement infrastructure, keep `activePanelMode` correct and record a repo-evidence-based deferral.
- `workspace_tab.toggle_snippets_sidebar` handler mutates only the selected workspace's selected tab store.
- `workspace_tab.toggle_snippets_sidebar` participates in durable session writes by being in `DurableSessionActionPolicy` and by keeping `.mutatesSession`.

**Required Evidence:**

- Before implementation, focused tests for toggle visibility and hidden-sidebar action context fail.
- After implementation:

```text
swift test --filter WorkspaceTabStoreSwiftPMTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/WorkspaceTabActionContextTests
just focused-test IbudoComponentTests IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests
```

- Passing evidence must include:
  - Toggling snippets on a hidden selected tab opens `.snippets`.
  - Toggling snippets while visible and active hides the sidebar.
  - Toggling snippets on one tab does not mutate another tab's sidebar state.
  - Hidden sidebars project no active panel context.
  - Visible snippets sidebars project `.snippets`.
  - Selected snippet row state reaches `ActionContextSnapshot.selectedPanelItemID`, or repo evidence proves why this is deferred inside `snippets.02`.
  - Restored hidden `.snippets` sidebar state remains hidden while preserving active mode.
  - Diff evidence shows `RightSidebarTabState` defaults are not redefined.
  - The snippets toggle dispatch writes one durable session snapshot and suppresses action-mediated duplicate writes.

**Implementation Guidance:**

- Follow existing `WorkspaceTabStore` result-style tests where a result type adds useful evidence; otherwise keep the mutation minimal.
- Extend `WorkspaceTabActionHandlers.storeBacked` rather than dispatching directly from SwiftUI.
- Keep the action context projection change small and specific to `sidebarState.isVisible`.

**Allowed Freedom:**

- The toggle mutation may be named differently if it reads better with current store APIs.
- If the implementation uses separate `updateSidebarVisibility` plus `updateSidebarMode`, tests must still prove the same toggle behavior.

**Do Not Change:**

- Do not build a generic panel-placement system.
- Do not change sidebar modes other than the Snippets toggle path.
- Do not change session payload schemas.

**Replan If:**

- The selected-tab store is not sufficient to persist snippets sidebar visibility through existing session snapshot code.
- The toggle action requires changing workspace selection semantics.

## Task 3: Terminal Snippet Paste Delivery

**Goal:** Add a narrow local-terminal paste delivery seam that preserves the pasteboard and uses Ghostty clipboard paste.

**Files / Ownership:**

- Modify: `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`
- Modify: `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
- Modify: `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- Modify: `IbudoTerminalRuntime/Adapters/HeadlessTerminalRuntimeAdapter.swift`
- Modify: `IbudoTerminalRuntime/Adapters/UnavailableTerminalRuntimeAdapter.swift`
- Test: `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalRuntimeRegistrySwiftPMTests.swift`

**Contract Delta:**

- Add `TerminalRuntimeRegistry.pasteText(_:to:)` or equivalent typed method.
- Delivery succeeds only when the registry entry exists and state is `.running`.
- Delivery returns unavailable for `.recorded`, `.pendingSurface`, `.waitingForWindow`, `.waitingForSize`, `.closing`, `.destroyed`, `.failed`, and missing entries.
- Production Ghostty delivery uses `performBindingAction("paste_from_clipboard")`.
- Production Ghostty delivery does not use `sendText`.
- Clipboard-backed delivery snapshots the general pasteboard, writes snippet text, invokes the binding, and restores the pasteboard.
- If snapshot, write, paste binding, or restoration fails, return typed failure or unavailable with diagnostic code.
- Delivery preserves authored text exactly, including leading/trailing whitespace and authored newlines.
- Delivery must not add a trailing newline, press Enter, or clear pending terminal input.
- Headless or test adapters must expose deterministic recording of delivered text for tests.

**Required Evidence:**

- Before implementation, focused paste-delivery tests fail because the registry method/result does not exist.
- After implementation:

```text
swift test --filter TerminalRuntimeRegistryTests
```

- Passing evidence must include:
  - Running local terminal delivery records exact text.
  - Missing and non-running handles return unavailable and record no paste.
  - Delivery unavailable states cover recorded, pending surface, waiting for window, waiting for size, closing, destroyed, and failed.
  - Ghostty adapter paste path calls `paste_from_clipboard` through a test seam or wrapper.
  - Pasteboard snapshot/restoration is proven on success and on failure.
  - A scoped diff/source scan shows the snippet paste path does not call direct Ghostty text injection:

```text
git diff -- IbudoTerminalRuntime Ibudo | rg "sendText\\("
```

Expected result: no matches in snippet paste implementation.

**Implementation Guidance:**

- Keep pasteboard manipulation in `IbudoTerminalRuntime`, where AppKit is already available.
- Prefer an injectable pasteboard helper for tests over global pasteboard assertions when possible.
- Map `TerminalPasteDeliveryResult` to the command-layer paste outcome in `Ibudo` runtime wiring before invoking `SnippetActionHandlers`. `SnippetActionHandlers` maps only command-layer outcomes to `ActionDispatchResult`.

**Allowed Freedom:**

- The adapter protocol may accept text directly if the Ghostty implementation still uses pasteboard preservation internally.
- The headless adapter may record via a dedicated test adapter if changing production headless behavior would be misleading.

**Do Not Change:**

- Do not add SSH paste.
- Do not add composer paste target abstractions.
- Do not add bracketed-paste negotiation, control-byte sanitization policy, large-paste confirmation, target chooser UI, or direct terminal send encoding.

**Replan If:**

- Ghostty `performBindingAction("paste_from_clipboard")` cannot be invoked from the adapter without changing vendored Ghostty APIs.
- Reliable pasteboard restoration cannot be tested without an unsafe global side effect.

## Task 4: Storage-Free Snippets Panel

**Goal:** Replace the inert Snippets placeholder with a real app-global right-sidebar panel that dispatches snippet actions.

**Files / Ownership:**

- Create: `IbudoAppShell/Snippets/SnippetsPanelModels.swift`
- Create: `IbudoAppShell/Snippets/SnippetsPanelView.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellRegions.swift`
- Modify: `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`
- Test: `IbudoTests/AppShellSnippetsPanelTests.swift`

**Contract Delta:**

- `AppShellView` receives injected snippets, load state, selected/editing state, draft state, dispatch closures, and refresh callbacks.
- `RightSidebarView` renders the snippets panel when selected-tab sidebar state is visible and active on `.snippets`.
- The status-bar or sidebar entrypoint dispatches `workspace_tab.toggle_snippets_sidebar`.
- App-shell production views do not mutate `WorkspaceTabStore` directly.
- The panel lists injected app-global snippets in the order provided by runtime.
- Local filtering is case-insensitive over title and body.
- Empty state is compact and includes a create affordance.
- Create/edit uses title/body fields with Save and Cancel.
- Invalid create/update preserves the draft and displays the validation reason near the editor.
- Row actions dispatch:
  - Paste: `snippet.paste` with `snippet_id`
  - Copy: `snippet.copy` with `snippet_id`
  - Edit: `snippet.edit` with `snippet_id`
  - Delete: `snippet.delete` with `snippet_id` and dispatcher confirmation
- Edit action opens a prefilled editor; Save dispatches `snippet.update` with `snippet_id`, `title`, and `body`.
- Selecting or acting on a row updates selected snippet state with that row's `snippet_id`; the state remains app/session-only and storage-free.
- The selected snippet state is exposed to action-context wiring where the existing shell path supports `selectedPanelItemID`.
- Successful create/update/delete triggers refresh callback.
- Successful delete clears stale selection and editing state.
- The panel does not import `IbudoStorage`.
- The panel remains a dense work surface using existing app-shell type, spacing, icons, and sidebar width constraints.

**Required Evidence:**

- Before implementation, `just focused-test IbudoUnitTests IbudoUnitTests/AppShellSnippetsPanelTests` fails because the test file/types do not exist.
- After implementation:

```text
just focused-test IbudoUnitTests IbudoUnitTests/AppShellSnippetsPanelTests
```

- Passing evidence must include:
  - Filter matches title and body case-insensitively.
  - No snippets shows a compact create state.
  - Create Save dispatches `snippet.create` with title/body.
  - Edit row dispatches `snippet.edit`; a successful edit opens a prefilled editor.
  - Save from edit dispatches `snippet.update` with `snippet_id`, title, and body.
  - Delete dispatches `snippet.delete`; mutation requires confirmation through dispatcher result flow.
  - Invalid draft failures preserve entered title/body.
  - Injected failing create/update dispatch results preserve entered title/body, show a concise failure, and leave injected rows unchanged.
  - Injected failing delete dispatch result leaves injected rows unchanged.
  - Paste and Copy row controls dispatch only `snippet_id`.
  - Row selection records the selected snippet ID for action-context wiring without adding storage dependencies.
  - The Snippets entrypoint dispatches `workspace_tab.toggle_snippets_sidebar`.

**Implementation Guidance:**

- Keep panel model logic testable without rendering screenshots.
- Use existing SF Symbols from descriptors for visible buttons.
- Prefer small model methods that return `ActionRequest`s over embedding payload assembly in view button bodies.
- UI visual acceptance remains user-owned unless the user explicitly asks for assistant-side visual signoff.

**Allowed Freedom:**

- The panel can be split into additional small files if that keeps SwiftUI readable.
- Button labels and layout can adapt to existing app-shell style as long as behavior and density remain.

**Do Not Change:**

- Do not make a landing page or explanatory feature text.
- Do not add tags/folders/import/export/sync/scopes/placeholders.
- Do not write SQLite from the app shell.

**Replan If:**

- Existing app-shell inspector wiring cannot host selected-tab sidebar state without a broader shell layout rewrite.
- The required panel behavior needs a new storage dependency in `IbudoAppShell`.

## Task 5: Runtime Store, Palette, Panel, Copy, And Paste Wiring

**Goal:** Wire the existing `SnippetStore` into runtime snapshots, registered actions, panel refresh, and palette search.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `Ibudo/IbudoAppDispatchSupport.swift`
- Create: `IbudoTests/RuntimeLaunchBootstrapSnippetsTests.swift`
- Modify: `project.yml`
- Generated: `Ibudo.xcodeproj/project.pbxproj`

**Contract Delta:**

- `IbudoRuntime` retains `SnippetStore`.
- Runtime owns the latest snippet snapshot and load state.
- Runtime loads snippets at startup. If loading fails, the panel gets a failure state and palette still shows non-snippet action rows.
- Runtime builds `SnippetActionHandlers` with closures for:
  - create/update/delete through `SnippetStore`
  - read/list through `SnippetStore`
  - copy body text to pasteboard
  - paste body text to focused terminal through `TerminalRuntimeRegistry`, translating `TerminalPasteDeliveryResult` into the command-layer paste outcome before crossing into `IbudoCommands`
  - open snippet editor in panel state
  - refresh snippet snapshots and open palette results
- `ActionRegistry.builtIns` receives snippet handlers.
- Palette search combines action rows with `SnippetRootSearchSource` rows before calling `RootSearchEngine`.
- Create/update/delete refresh panel rows and open palette results.
- Copy writes only the snippet body to pasteboard.
- Paste uses the captured action context from panel or palette dispatch and targets only the focused local terminal.
- Panel-dispatched snippet actions capture selected snippet ID as `selectedPanelItemID` where the existing action-context path supports it.
- Palette primary Paste dispatches `snippet.paste` with stable snippet ID payload.
- Palette rows expose Copy/Edit secondary metadata but do not execute secondary actions.
- Command usage recording remains scoped to the existing successful palette primary dispatch path.
- Runtime-wired panel create/update/delete persists through `SnippetStore`.
- Component test membership is updated in `project.yml`, followed by `just generate`.

**Required Evidence:**

- Before implementation, `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSnippetsTests` fails because runtime snippet tests do not exist.
- After implementation:

```text
just generate
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSnippetsTests
```

- Passing evidence must include:
  - Runtime retains and loads snippets from `SnippetStore`.
  - Panel rows reflect snippets loaded from SQLite.
  - Palette search finds snippets by title and body after runtime load.
  - Palette action rows remain available when snippet loading fails.
  - Startup snippet-load failure reaches the injected panel load state or visible panel failure model.
  - Create action persists a new snippet and refreshes panel/palette.
  - Update action persists title/body changes and refreshes panel/palette.
  - Delete action requires confirmation, persists deletion only after correct confirmation, and refreshes panel/palette.
  - Injected failing create/update store closures preserve panel draft text, surface a concise failure, and keep the previous snippet snapshot rows.
  - Injected failing delete store closure surfaces a concise failure and leaves previous snapshot rows unchanged.
  - Wrong or empty delete confirmation ID does not delete.
  - Copy action writes exact body text through injected pasteboard closure.
  - Paste action calls terminal delivery with exact body text and focused local terminal pane ID.
  - Paste returns unavailable for focused browser/file/changes/captured-panel/SSH pane and missing focus.
  - Panel-selected snippet row state reaches `ActionContextSnapshot.selectedPanelItemID`, or completion evidence records the repo-based deferral.
  - Palette selected snippet row dispatches `snippet.paste` with only `snippet_id`.
  - `snippet.edit` opens the panel editor with the correct snippet ID and draft values.
  - Session restore preserves visible and hidden `.snippets` sidebar state after the toggle action.
  - Restored hidden sidebar state remains hidden with active mode preserved, and `RightSidebarTabState` defaults are not redefined.

**Implementation Guidance:**

- Initialize snippet storage beside `CommandUsageStore` in `RuntimeLaunchBootstrap.runtime`.
- Keep snippet snapshots as runtime-owned state that app-shell reads through injected closures or an observable app-shell model.
- Refresh the command palette through existing `CommandPaletteController.refreshResultsIfOpen()`.
- Use existing `observeRuntimePostDispatch` and projection refresh paths when snippet actions need app-shell state refresh.
- Keep storage failures concise and user-visible through panel feedback.

**Allowed Freedom:**

- Runtime snapshot/cache type names may adapt.
- If the cleanest wiring is a small app-shell `@Observable` controller constructed by runtime, keep its dependencies to `IbudoCore`/`IbudoCommands` data and injected closures.

**Do Not Change:**

- Do not make `RootSearchEngine` async.
- Do not add file/search index infrastructure.
- Do not change command usage semantics beyond successful primary palette dispatch.
- Do not import storage into app-shell view files.

**Replan If:**

- Runtime cannot own snippet state without introducing cyclic dependencies.
- App-shell injection requires moving storage types across module boundaries.

## Task 6: Completion Evidence And Tracker

**Goal:** Close `snippets.02` with focused evidence and update only the tracker row for this task.

**Files / Ownership:**

- Create: `docs/specs/2026-06-28-ibudo-snippets-02-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

**Contract Delta:**

- Completion evidence records the final verification commands and outcomes.
- Completion evidence records selected snippet `selectedPanelItemID` proof, or the repo-evidence-based deferral if unsupported by the existing action-context path.
- Completion evidence records visible and hidden snippets sidebar restore behavior and confirms no `RightSidebarTabState` default redefinition.
- Completion evidence records direct no-diff proof for excluded snippet storage/schema/migration files.
- The completion document states that user-owned visual verification is not claimed unless the user performs it.
- The tracker marks only `snippets.02` complete and links the source spec, plan, and completion evidence.
- `composer.03` remains not started.
- No other task status changes.

**Required Evidence:**

- Before tracker edit:

```text
rg -n "snippets\\.02|composer\\.03" docs/specs/2026-06-02-ibudo-task-completion.md
```

- After tracker edit:

```text
git diff -- docs/specs/2026-06-02-ibudo-task-completion.md docs/specs/2026-06-28-ibudo-snippets-02-completion.md
git diff -- IbudoStorage/Snippets/SnippetStore.swift IbudoStorage/InitialSchemaMigration.swift IbudoStorage/DatabaseMigration.swift
```

- Passing evidence must show:
  - Only the `snippets.02` tracker row changes.
  - Completion evidence links `docs/specs/2026-06-27-ibudo-snippets-02-design.md` and `docs/plans/2026-06-28-ibudo-snippets-02.md`.
  - The direct snippet storage/schema/migration diff check has no output.
  - `composer.03` remains not started.

**Implementation Guidance:**

- Keep completion evidence concise: implemented behavior, verification commands, scope exclusions, known residual risk.
- Include the final source-scan evidence for excluded work.

**Allowed Freedom:**

- If execution occurs on a later date, use the actual execution date for the completion evidence file and update the tracker link accordingly.

**Do Not Change:**

- Do not mark downstream tasks complete.
- Do not add speculative follow-up tasks to the tracker.

**Replan If:**

- Any final verification command fails for a product behavior reason.
- The implementation required changing scope beyond `snippets.02`.

## Final Verification

Run these checks after all implementation tasks and generated project updates:

```text
just swiftpm-test
just generate
just focused-test IbudoUnitTests IbudoUnitTests/AppShellSnippetsPanelTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/WorkspaceTabActionContextTests
just focused-test IbudoComponentTests IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSnippetsTests
git diff --check
git diff -- IbudoStorage/Snippets/SnippetStore.swift IbudoStorage/InitialSchemaMigration.swift IbudoStorage/DatabaseMigration.swift
```

Run these scoped exclusion scans from the repo root:

```text
rg -n "PasteTarget|snippet_fts|snippet_tags|snippet_folders|SnippetTag|SnippetFolder|startup_command|workflow_argument" Ibudo IbudoAppShell IbudoCommands IbudoCore IbudoPaneRuntime IbudoTerminalRuntime IbudoStorage Package.swift project.yml
rg -n "snippet\\.(ssh|insert|execute)|composer.*snippet|snippet.*composer|ssh.*snippet" Ibudo IbudoAppShell IbudoCommands IbudoCore IbudoPaneRuntime IbudoTerminalRuntime IbudoStorage Package.swift project.yml
git diff -- IbudoTerminalRuntime Ibudo | rg "sendText\\("
```

Expected scan results:

- No new production or config references to general paste targeting, snippet indexes/tags/folders, startup/workflow command behavior, composer snippet insertion, SSH snippet paste, or executable snippet behavior.
- SSH, non-terminal, and composer rejection behavior remains proved by the focused tests above; tests may mention those excluded targets.
- No diff output for `IbudoStorage/Snippets/SnippetStore.swift`, `IbudoStorage/InitialSchemaMigration.swift`, or `IbudoStorage/DatabaseMigration.swift`.
- No direct `sendText(` calls in snippet paste implementation.

`snippets.02` is complete when:

- The snippets panel lists app-global snippets loaded from `SnippetStore` by runtime wiring.
- The panel can create, edit, delete, copy, and paste snippets through registered actions.
- Palette search can find app-global snippets by title and body.
- Snippet palette rows dispatch `snippet.paste` with stable snippet IDs.
- Snippet palette rows expose `snippet.copy` and `snippet.edit` secondary metadata with stable snippet IDs.
- Snippet paste targets only the focused local terminal from captured action context.
- Selected snippets panel row state reaches `ActionContextSnapshot.selectedPanelItemID`, or completion evidence records the repo-based deferral.
- Snippet create/update/delete actions persist through dispatcher-routed registered actions.
- `snippet.edit` opens a prefilled editor, and Save dispatches `snippet.update`; edit persistence is not attributed to `snippet.edit` alone.
- The snippets sidebar entrypoint opens/closes selected-tab `.snippets` sidebar state through `workspace_tab.toggle_snippets_sidebar`.
- Hidden sidebars project no active panel context.
- Restored snippets sidebar state preserves stored visibility for both visible and hidden states without redefining `RightSidebarTabState` defaults.
- No composer insertion, general paste-target service, SSH paste, placeholder expansion, tags/folders/scopes, import/export/sync, saved command execution, or schema migration is added.
- SwiftPM, focused Xcode, generate, diff, and exclusion checks above pass.
