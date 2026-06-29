# Ibudo Snippets 02 Design

Date: 2026-06-27

## Purpose

This document defines the design for `snippets.02: Snippets Panel And Palette Source`.

No user-facing clarifying questions remain after reviewing the catalog, completion tracker, completed snippet store work, command palette foundation, terminal key/paste evidence, current code seams, and local references. This spec fixes the remaining implementation choices so planning can proceed without expanding the task.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for the `snippets.02` purpose, dependencies, exit criteria, and `composer.03` boundary.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed `snippets.01`, `command-system.03`, terminal, workspace, and restore dependencies.
- `docs/specs/2026-06-27-ibudo-snippets-01-design.md`, completion evidence, and implementation for `Snippet`, `SnippetDraft`, and `SnippetStore`.
- `docs/specs/2026-06-04-ibudo-command-system-03-design.md` and completion evidence for Root Search, captured action context, action dispatch, usage recording, and current action-panel deferral.
- `docs/architecture-decisions/05-command-and-action-registry.md` for action ownership and Root Search source behavior.
- `docs/architecture-decisions/10-composer-and-paste-targeting-architecture.md` for the deferred composer paste target service.
- `docs/architecture-decisions/14-app-shell-and-navigation-architecture.md` and `docs/architecture-decisions/16-right-sidebar-panel-architecture.md` for right-sidebar mode ownership.
- `docs/specs/2026-06-18-ibudo-terminal-04-completion.md` and `docs/specs/2026-06-17-host-shortcut-policy-design.md` for terminal copy/paste and host shortcut behavior.
- Current code in `IbudoCommands/RootSearch`, `IbudoAppShell/CommandPalette`, `IbudoAppShell/AppChrome`, `IbudoStorage/Snippets`, `Ibudo/RuntimeLaunchBootstrap.swift`, and `IbudoTerminalRuntime`.
- Local references under `Documents/{zed,warp,muxy,cmux,macterm,t3code}`. `/Users/asyl/Documents/ghostty` was not present. The vendored `vendor/libghostty-spm` public input API was also inspected.

## Decision

Implement `snippets.02` as an app-global snippets panel plus a pure Root Search snippet source backed by the existing `SnippetStore`.

The panel is the management surface: list, filter, create, edit, delete, copy, and paste snippets. Root Search gets one snippet row per snippet with Paste as the primary action and stable Copy/Edit secondary action metadata. Copy, create, edit, update, and delete are real registered actions. Panel controls dispatch those actions through the same dispatcher path as palette rows; the command palette's selected-row action panel remains deferred, so secondary metadata is exposed and tested but not executable from the palette in this task.

Snippet paste targets only the focused local terminal from action context. If no focused local terminal is captured, paste returns unavailable. This keeps `snippets.02` inside the focused-terminal exit criterion and leaves broader paste-target memory to `composer.03`.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Panel plus one Root Search row per snippet | Selected | Meets the catalog exit criteria and fits the existing palette/controller seams without building the full action panel. |
| Full snippet action panel in the command palette | Rejected | Crosses into command-palette child/action-panel work that `command-system.03` explicitly deferred. |
| General paste-target service for terminal, SSH, composer, native inputs, and browser inputs | Rejected | This is `composer.03`; `snippets.02` only needs focused local terminal paste. |

## Scope

In scope:

- Replace the inert Snippets right-sidebar placeholder with a real app-global snippets panel.
- Route snippets sidebar visibility/mode through the selected tab's existing `RightSidebarTabState` where the current app-shell wiring still uses local placeholder state.
- Add the minimal user-visible, action-backed Snippets right-sidebar entrypoint needed to open and close the real panel.
- List app-global snippets loaded from `SnippetStore` by runtime wiring.
- Filter snippets in the panel by title and body.
- Create, edit, and delete snippets through registered actions that persist through `SnippetStore`.
- Copy snippet body text to the system pasteboard.
- Paste snippet body text into the focused local terminal target resolved from action context.
- Add a pure `SnippetRootSearchSource` that returns snippet rows for Root Search.
- Add snippet action descriptors and handlers for `snippet.paste`, `snippet.copy`, `snippet.create`, `snippet.edit`, `snippet.update`, and `snippet.delete`.
- Add the smallest terminal paste-delivery seam needed for snippet paste.
- Refresh panel and palette snippet rows after snippet mutations.

Out of scope:

- Composer insertion or composer draft mutation.
- The general `PasteTarget` model from `composer.03`.
- SSH snippet paste.
- Browser/native text-input paste targets.
- Large-paste confirmation, target pinning, target chooser UI, automatic Return, clear-before-paste, or paste preview.
- A full command-palette selected-row action panel.
- Snippet tags, folders, aliases, favorites, scopes, placeholders, tab stops, import/export, sync, hand-editable snippet files, executable saved commands, workflow arguments, cwd capture, environment variables, or startup-command templates.
- Migrations or schema changes.

## Module Boundary

| Target | Responsibility |
| --- | --- |
| `IbudoCore` | Existing snippet contracts and action payload primitives. No schema change. |
| `IbudoStorage` | Existing `SnippetStore` CRUD. No UI or action imports. |
| `IbudoCommands` | Snippet action descriptors, `ActionCategory.snippets`, `SnippetActionHandlers`, pure snippet Root Search source, payload validation helpers. |
| `IbudoTerminalRuntime` | Narrow terminal paste-delivery API for delivery-capable local terminal panes. |
| `IbudoPaneRuntime` | Narrow `WorkspaceTabStore` sidebar visibility/toggle mutation for selected-tab right-sidebar state. No UI, storage, or snippet-store imports. |
| `IbudoAppShell` | Snippets panel view/model state, injected list/filter/editor rendering, and panel control dispatch. No `IbudoStorage` import. |
| `Ibudo` | Runtime wiring: retain `SnippetStore`, create snippet handlers, own snippet snapshots/load state, provide pasteboard/terminal closures, merge action and snippet Root Search rows, refresh panel/palette after mutations. |

Views must not write SQLite directly. Production panel controls dispatch snippet `ActionRequest`s through `ActionDispatcher`, using the same validation, availability, confirmation, and failure paths as palette rows. Panel models may expose injected dispatch closures for tests, but they must not call `SnippetActionHandlers` directly in production.

`IbudoAppShell` must not import `IbudoStorage` or retain `SnippetStore`. It receives snippet snapshots, load state, dispatch closures, and refresh callbacks from `Ibudo`; `Ibudo` and snippet handlers own all `SnippetStore` reads and writes.

## Snippet Actions

Add `ActionCategory.snippets = "Snippets"` and map it in `ActionRootSearchSource.searchCategory` as `Snippets`. All snippet descriptors use that category.

Add these action IDs:

| Action ID | Payload | Descriptor context | Behavior |
| --- | --- | --- | --- |
| `snippet.paste` | `snippet_id` | `.workspace` | Read snippet body and deliver it to the resolved focused local terminal target. |
| `snippet.copy` | `snippet_id` | `.workspace` | Copy snippet body to pasteboard. |
| `snippet.create` | `title`, `body` | `.snippetsPanel` | Create a snippet with a generated ID and current timestamp. |
| `snippet.edit` | `snippet_id` | `.workspace` | Open the snippets panel editor prefilled for an existing snippet. |
| `snippet.update` | `snippet_id`, `title`, `body` | `.snippetsPanel` | Update an existing snippet. |
| `snippet.delete` | `snippet_id` | `.snippetsPanel` | Delete a snippet after dispatcher confirmation. |

All snippet actions use required payload fields. That keeps incomplete actions hidden from the generic `ActionRootSearchSource`; snippet rows and panel controls supply payloads explicitly.

Do not change `ActionDescriptor` to support multiple contexts. Snippet panel controls and `SnippetRootSearchSource` dispatch these single-context descriptors with captured `ActionContextSnapshot`; handler availability decides whether the captured context is usable.

`snippet.delete` is destructive and must use dispatcher confirmation. Failed validation, missing snippets, missing terminal target, stale IDs, and storage errors return `ActionDispatchResult` failures or unavailable results with concise reasons.

The `snippet.delete` descriptor must set `requiresConfirmation` and provide a confirmation prompt with a stable non-empty confirmation ID. Delete handlers should receive only dispatcher-approved confirmed requests, reject any confirmation other than `.confirmed(<snippet.delete confirmation ID>)`, and never prompt directly; handler-level confirmation closures are not part of this task.

The Snippets sidebar entrypoint uses a narrow registered action:

| Action ID | Payload | Descriptor context | Behavior |
| --- | --- | --- | --- |
| `workspace_tab.toggle_snippets_sidebar` | none | `.workspaceTab`, side effects `.mutatesSession` | Toggle the selected tab's right sidebar between visible `.snippets` and hidden. |

## Root Search Source

Add `SnippetRootSearchSource` in `IbudoCommands`.

Inputs:

```text
snippets: [Snippet]
context: RootSearchContext
```

Row rules:

- One row per snippet.
- Row ID: `snippet:<snippet_id>`.
- Kind: `.snippet`.
- Type label: `Snippet`.
- Title: snippet title.
- Subtitle: a single-line body preview, truncated to a bounded length.
- Search corpus: full snippet title and full snippet body, independent of the bounded displayed subtitle. Add a narrow searchable text/terms field to `RootSearchRow` if needed; do not overload the visible subtitle with the full body.
- Category: `Snippets`.
- Row scoring context: `.workspace` by default, `.snippetsPanel` when the panel is active. This does not change the single descriptor context for `snippet.paste`.
- Row-level `actionID`: `nil`, so snippet rows do not all match action words such as `snippet`, `paste`, `copy`, or `edit`.
- Primary action: `snippet.paste` with `snippet_id`.
- Secondary action metadata must include Copy and Edit entries with stable action IDs and `snippet_id` payloads.
- Edit metadata uses `snippet.edit`, not `snippet.update`; `snippet.update` is the editor Save action that carries `title` and `body`.
- Do not expose Delete as palette secondary metadata in `snippets.02`; Delete is panel-only until the command-palette action panel has destructive-action affordances.

Runtime owns a snippet snapshot cache loaded from `SnippetStore` and refreshed after create/update/delete. Synchronous palette search builds `SnippetRootSearchSource` rows from the latest cached snapshot, appends them to action rows, and passes the combined rows to `RootSearchEngine`. The engine should not need a rewrite.

Command-palette secondary-action execution is not part of this task. The palette source still has to expose Copy/Edit metadata so the later action-panel work can execute the already-registered snippet actions without changing the source contract.

Palette search failures from snippet loading should not crash or blank action rows. If snippet rows cannot load, show action rows and record or surface a concise palette failure path through existing diagnostics patterns.

## Snippets Panel

The `.snippets` right-sidebar mode becomes a real panel.

Before panel behavior is added, the shell should stop treating right-sidebar mode
and visibility as isolated placeholder state when the selected workspace tab
already owns `RightSidebarTabState`. Use the existing selected-tab projection and
`WorkspaceTabStore.updateSidebarMode` path where possible, but add a narrow
selected-tab sidebar visibility mutation such as `updateSidebarVisibility` or
`toggleSidebarMode` because `updateSidebarMode` does not change `isVisible`.
Keep this narrow: wire the selected tab's right-sidebar state far enough for the
snippets mode to open, close, persist its selected mode, and provide action
context; do not build the future generic panel-placement system.

The minimal user-visible entrypoint should select the selected tab's right
sidebar mode. Selecting Snippets sets the sidebar visible with active mode
`.snippets`; selecting Snippets again while it is the visible active mode hides
the sidebar. Other sidebar modes may remain placeholders.
Do not redefine the existing `RightSidebarTabState` default in this task. The
Snippets toggle sets the selected tab visible with `.snippets` or hides it when
already active; restored snapshots keep their stored visibility.
`ActionContextSnapshot.activePanelMode` must be `nil` when
`sidebarState.isVisible == false`.

Add a narrow registered action, `workspace_tab.toggle_snippets_sidebar`, whose
handler mutates the selected tab's `RightSidebarTabState` visibility and active
mode through the selected-tab store path. The status-bar Snippets entrypoint
must dispatch this action through `ActionDispatcher`; production views must not
call `WorkspaceTabStore.updateSidebarMode` or the new visibility mutation
directly.

`workspace_tab.toggle_snippets_sidebar` must participate in the durable session
write path, either by being included in `DurableSessionActionPolicy` or by
emitting the existing persistent workspace-tab/sidebar mutation that the
session persistence coordinator observes.

Panel state:

| State | Persistence |
| --- | --- |
| Filter text | App/session only; app-wide for the snippets panel. |
| Selected snippet ID | Action context only; app/session only. |
| Draft title/body while editing | Unsaved UI state only. |
| Snippet rows | Injected snapshots loaded from `SnippetStore` by runtime wiring. |

Panel behavior:

- Shows injected snippets in the order returned by runtime `SnippetStore.listSnippets()` loading.
- Filters locally by case-insensitive title/body contains matching.
- Shows a compact empty state with a create affordance when no snippets exist.
- Supports create and edit with title/body fields and Save/Cancel.
- Preserves invalid draft text on validation failure and displays the validation reason near the editor.
- Provides row actions for Paste, Copy, Edit, and Delete.
- Updates `activePanelMode` to `.snippets` and `selectedPanelItemID` with the selected snippet ID where the existing action-context path allows it. The action-context projection should expose `.snippets` only when the selected tab's right sidebar is visible and its active mode is `.snippets`; hidden sidebars project no active snippets panel.
- Refreshes immediately after create/update/delete and after successful deletion clears stale selection/editing state.

The panel should remain a dense work surface, not a landing page. It should use existing app-shell typography, spacing, icons, and sidebar width bounds.

## Paste Target Resolution

`snippet.paste` resolves a local terminal target from the captured action context:

1. Use `context.focusedPane` when it is a local terminal pane.
2. If `context.focusedPane` exists and is not a local terminal pane, return unavailable.
3. Otherwise return unavailable with a reason such as `Focus a terminal to paste a snippet.`

Do not silently target non-terminal panes, browser panes, native text inputs, composer drafts, Git/file panels, or SSH panes without a matching runtime delivery path.

Successful paste preserves authored snippet text through the current terminal paste path. It must not add a trailing newline, press Enter, or clear pending input. Authored newlines remain authored content.

After a successful panel paste, restoring focus to the target terminal is acceptable so continued typing goes to the terminal. Palette paste should use the palette's captured context and existing focus restoration flow.

## Terminal Paste Delivery

Add a narrow terminal runtime seam for snippet paste. Preferred shape:

```text
TerminalRuntimeRegistry.pasteText(_:to:) -> TerminalPasteDeliveryResult
```

Expected behavior:

- Delivers text only to delivery-capable local terminal handles.
- For the current Ghostty runtime, delivery requires `.running`; recorded, pending-surface, waiting-for-window, waiting-for-size, closing, destroyed, and failed handles return unavailable.
- Uses the existing `terminal.04` paste path behind a narrow runtime closure.
- Clipboard-backed snippet paste must snapshot the general pasteboard before writing snippet text, restore it after delivery completes, and return unavailable or failed without mutating the pasteboard if preservation cannot be performed.
- Do not use raw Ghostty input injection such as `AppTerminalView.sendText(_:)` for snippet bodies.
- Until a true terminal paste API exists, deliver snippets through the existing `paste_from_clipboard` path with mandatory temporary pasteboard preservation/restoration.
- Defer direct Ghostty send/paste encoding, bracketed-paste negotiation, control-byte sanitization policy, and large/unsafe paste confirmation to `composer.03` or a later paste-target task.
- Returns a typed success/unavailable/failure result for tests and action mapping.
- Headless test adapter records the snippet text submitted to the terminal paste closure.
- Unavailable adapter returns unavailable.

This is not the general composer paste adapter. It does not add large-paste limits, target chooser UI, target capability negotiation, SSH adapters, native text inputs, or browser inputs.

## Runtime Wiring

`RuntimeLaunchBootstrap` should retain a `SnippetStore` beside `CommandUsageStore`.

Runtime responsibilities:

- Build `SnippetActionHandlers` with closures for store CRUD, pasteboard copy, terminal delivery, editor opening, and refresh callbacks.
- Register snippet actions with `ActionRegistry.builtIns(...)`.
- Provide `SnippetRootSearchSource` with the latest snippets when the palette searches.
- Refresh the snippets panel and open palette results after create/update/delete.
- Keep command usage recording scoped to successful palette primary dispatch where current palette behavior already records usage.

If loading snippets during app launch fails, the snippets panel should show a failure state and snippet rows should be absent from the palette; other command palette rows must remain usable.

## Error Handling

| Failure | Behavior |
| --- | --- |
| Invalid title/body | Keep draft open and show validation reason. |
| Missing snippet ID | Return action failure or unavailable; refresh visible rows. |
| Missing terminal target | Return unavailable with a concise reason. |
| Terminal target not live | Return unavailable; do not fallback to clipboard. |
| Storage write failure | Preserve draft, show concise failure, and keep previous rows. |
| Delete cancelled | No mutation. |

Activity logging is not required for successful snippet CRUD or paste in this task. Existing action dispatch diagnostics should cover failed dispatch paths. Add explicit activity events only if the current runtime pattern already requires action failures to be recorded.

## Testing And Evidence

SwiftPM command tests should cover:

- Snippet action descriptors exist with required payload schemas.
- Snippet action descriptors use `ActionCategory.snippets` and the expected single descriptor contexts.
- `workspace_tab.toggle_snippets_sidebar` exists as a registered `.workspaceTab` action, has `.mutatesSession`, and does not require snippet payloads.
- Generic `ActionRootSearchSource` does not surface incomplete snippet actions.
- `SnippetRootSearchSource` maps snippets to `.snippet` rows with stable IDs, payloads, type labels, body previews, and primary paste actions.
- Root Search can find snippet rows by title, visible body preview, and full body text beyond the visible preview.
- Root Search does not match every snippet for hidden action words or action IDs such as `snippet`, `paste`, `copy`, and `edit`.
- Snippet rows combine with action rows without changing engine behavior.
- Paste target resolver chooses only the focused local terminal and returns unavailable for focused SSH terminal panes, browser/file/non-terminal panes, and missing focus.

SwiftPM terminal runtime tests should cover:

- Registry paste delivery succeeds for delivery-capable headless/local terminal handles.
- Delivery is unavailable for missing, recorded, pending-surface, waiting-for-window, waiting-for-size, closing, destroyed, or failed handles.
- Delivery preserves authored text submitted to the terminal paste closure, including leading/trailing whitespace and authored newlines.
- Clipboard-backed paste tests prove pasteboard snapshot/restoration and failure without mutation when preservation cannot be performed; they do not add direct Ghostty paste encoding policy.

Storage/app-shell/component tests should cover:

- Runtime-wired panel rows reflect snippets loaded from `SnippetStore` through injected snapshots/load state.
- The Snippets entrypoint sets the selected tab's sidebar visible with active mode `.snippets`.
- Clicking the active visible Snippets entrypoint hides the selected tab's sidebar.
- The Snippets entrypoint dispatches `workspace_tab.toggle_snippets_sidebar` through `ActionDispatcher`; production views do not mutate sidebar state directly.
- Snippets sidebar active mode and visibility survive session snapshot persistence/restore.
- Snippets toggle behavior does not redefine the existing `RightSidebarTabState` default; hidden-state projection is covered with explicit hidden sidebar state, and restored snapshots preserve stored visibility.
- Hidden right sidebars project no active snippets panel action context.
- Visible snippets panel plus a focused browser/file/non-terminal pane returns unavailable instead of pasting elsewhere.
- Panel filtering matches title and body.
- Create/update/delete panel flows persist changes only through dispatcher-approved `snippet.create`, `snippet.update`, and `snippet.delete` results.
- Edit panel flows dispatch `snippet.edit` to open a prefilled editor; Save dispatches `snippet.update` with `title` and `body`.
- Delete mutates only after dispatcher confirmation succeeds with the expected non-empty confirmation ID; wrong or empty confirmation IDs do not delete.
- Invalid create/update preserves drafts and does not write rows.
- Copy action writes snippet body to pasteboard through an injectable test closure.
- Paste action calls terminal delivery with the expected snippet body and target pane.
- Panel and palette Paste controls both dispatch `snippet.paste` with only `snippet_id`; neither uses fallback target memory.
- Palette snippet rows expose Paste as primary action and Copy/Edit as secondary action metadata with `snippet_id` payloads; Edit uses `snippet.edit`.
- Palette search includes snippet rows after snippets are inserted.
- Create/update/delete refreshes the open palette or next search results.

Focused verification should run:

```text
just swiftpm-test
just generate
just focused-test IbudoComponentTests <snippet runtime/panel selectors>
git diff --check
```

If implementation touches only SwiftPM-covered command/terminal/storage seams and no Xcode-only app-shell runtime, the focused Xcode check may be narrowed accordingly. Swift/Xcode/`just` commands should follow the repo's shared DerivedData and `-enableCodeCoverage NO` rules.

## Completion Evidence

`snippets.02` is complete when:

```text
Snippets panel lists app-global snippets loaded from SnippetStore by runtime wiring.
Panel can create, edit, delete, copy, and paste snippets through registered actions.
Palette can find app-global snippets.
Snippet palette rows dispatch snippet.paste with stable snippet IDs.
Snippet palette rows expose snippet.copy and snippet.edit secondary metadata with stable snippet IDs.
Snippet paste targets the focused local terminal according to captured action context.
Snippet edit actions open the prefilled editor with stable snippet IDs.
Snippet create/update/delete actions persist changes through dispatcher-routed registered actions.
The catalog's edit persistence criterion is satisfied by `snippet.edit` opening the prefilled editor and Save dispatching `snippet.update`; `snippet.edit` alone is not a persisted edit.
No composer insertion, general paste-target service, SSH paste, placeholder expansion, tags/folders/scopes, import/export/sync, saved command execution, or schema migration is added.
Focused command, storage, terminal-runtime, app-shell/runtime tests pass.
```

User-owned visual verification is not claimed by this task unless the user explicitly performs it.

## Explicit Exclusions

This task does not implement:

- composer draft insertion
- composer send behavior
- browser or native text-input snippet paste
- SSH-specific paste delivery
- large-paste confirmation or paste preview
- command-palette action panel execution
- snippet placeholders, variables, tab stops, language scopes, tags, folders, aliases, favorites, import/export, sync, or hand-editable snippet files
- executable saved commands, workflow arguments, environment variables, cwd capture, or startup-command templates
- database migrations or schema changes
