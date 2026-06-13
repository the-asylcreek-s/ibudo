# Ibudo Panes Layout 04 Design

Date: 2026-06-11

## Purpose

This document defines the design for `panes-layout.04: Pane Operations`.

The task turns the pane runtime from a mostly internal split/focus foundation into user-facing pane operations. Split, close, move, focus, rename, maximize, and workspace-tab navigation should be available through the same command system used by shortcuts, palette, menus, and visible controls.

No product questions remain after reviewing the project docs, completion tracker, current code, and local references.

## Reference Contracts

This design cites:

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `panes-layout.04` purpose, dependencies, exit criteria, and downstream tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed dependencies and current task status.
- `docs/specs/2026-06-05-ibudo-panes-layout-01-design.md` and completion evidence for workspace-tab state and workspace-tab action dispatch.
- `docs/specs/2026-06-06-ibudo-panes-layout-02-design.md` and completion evidence for Bonsplit-backed split state, stable IDs, and layout snapshots.
- `docs/specs/2026-06-11-ibudo-panes-layout-03-design.md` and completion evidence for focused pane, last terminal-like pane, close, replace, move, lifecycle traces, and action-context projection.
- `docs/specs/2026-06-04-ibudo-command-system-03-design.md` and completion evidence for Root Search, context capture, shortcut labels, action dispatch, and recent usage.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md` for pane ownership, capture, focus, retargeting, creation, degraded states, and restore rules.
- `docs/architecture-decisions/02-bonsplit-integration.md`, `04-pane-content-lifecycle.md`, `05-command-and-action-registry.md`, `12-keymaps-and-shortcut-routing-architecture.md`, `15-workspace-tab-and-pane-operations-architecture.md`, and `18-pane-identity-titles-indexes-and-terminal-metadata.md`.

Local references reviewed:

- Muxy: split/focus shortcuts, temporary maximize, tab rename/pin/color scope, drag-to-move or edge-split behavior, and per-worktree split ownership.
- cmux: stable surface identity across move/reorder/split-off, command parity for focus/close/move, close batching, and layout commands that are explicit about focus.
- Macterm: stable pane UUIDs, explicit surface destruction, focus restoration, transient zoom, and title provenance.
- Zed: command-backed pane operations and compact disambiguation without importing editor item semantics.
- Warp and T3Code: keep key routing and contract boundaries simple rather than adding broad command predicates.

## Decision

Implement `panes-layout.04` as a command-backed pane operation layer over the completed pane runtime and Bonsplit adapter.

Every user-facing pane operation should dispatch an `ActionRequest`. Shell buttons, context menus, View menu items, shortcuts, and Root Search rows must call the same action IDs and handlers. The handlers should mutate `WorkspaceTabStore` and the selected tab's `BonsplitWorkspaceTabSurface` through narrow operation closures; views must not directly edit pane state.

Bonsplit remains the split/tab layout engine. Ibudo remains the source of truth for pane content identity, pane titles, focus, lifecycle, close policy results, and action-context projection.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Command-backed operation layer over existing runtime and Bonsplit adapter | Selected | Satisfies `.04`, reuses completed `.01-.03` work, and keeps every entrypoint on the same dispatcher path. |
| Add pane controls directly inside `BonsplitWorkspaceTabSurface` | Rejected | Would bypass action metadata, palette/search, shortcut availability, and confirmation policy. |
| Build full drag/drop, multi-pane tab management, and persisted restore now | Rejected | Crosses into storage restore and later surface tasks. `.04` should make the first operation layer coherent, not complete every future pane workflow. |

## Scope

Included:

- Register available pane operation actions and handlers.
- Split focused pane right and down through the action dispatcher.
- Close focused pane or targeted pane through close policy and Bonsplit delegate acceptance.
- Focus adjacent panes in four directions.
- Focus pane by pane content ID from Root Search pane rows.
- Move focused pane content to a Bonsplit-adjacent pane slot while preserving pane content ID and lifecycle state.
- Route Bonsplit tab drag/drop reorder, cross-pane move, and edge-drop split creation through registered actions before Bonsplit mutates layout.
- Rename focused or targeted pane by setting `PaneContentRecord.titleOverride`.
- Clear pane title override.
- Toggle per-workspace-tab maximize for focused pane.
- Navigate workspace tabs: next, previous, first, last.
- Expose operation entrypoints through default shortcuts, Root Search/palette rows, the native View menu, pane context menus, and compact pane chrome controls.
- Keep pane titles and indexes clear enough to distinguish duplicate titles.
- Add trace/diagnostic evidence for user-facing operation success and rejection.

Excluded:

- Real terminal, SSH, browser, file preview, Changes, or activity pane runtime behavior.
- Process-aware terminal close confirmations. The operation layer must be ready for dispatcher confirmations, but current placeholder panes do not require confirmation.
- SQLite session persistence and restore writes.
- User-managed workspaces.
- Undo close, pane pinning, pane colors, close others, close left/right, and tab history.
- Full drag/drop polish beyond routing already-supported Bonsplit tab move/reorder/split-drop hooks through Ibudo close/move/focus handlers.
- Multi-window command palette/runtime changes.
- Browser-specific key routing and web responder handling.

## Module Boundary

| Target | Responsibility |
| --- | --- |
| `IbudoCore` | Neutral operation value types for pane focus direction and move destination when commands and runtime both need them. |
| `IbudoPaneRuntime` | Pure pane operation reducers, title override mutation, maximize state, adjacent slot selection helpers, and operation result enums. No SwiftUI, AppKit, Bonsplit, storage, or command dependency. |
| `IbudoCommands` | Pane operation action descriptors, payload schemas, availability rules, default shortcut labels, Root Search pane result support, and dispatch-result formatting. |
| `IbudoAppShell` | Visible pane controls, pane context menus, native menu commands, Bonsplit operation adapter, focus indicators, maximized rendering state, and failure display. |
| `IbudoDiagnostics` | Existing pane lifecycle/layout trace recorders, extended only with operation names and diagnostic codes where useful. |
| `Ibudo` | Runtime assembly for pane operation handlers, menu command wiring, shortcut map refresh, and post-dispatch shell projection refresh. |

## Operation Model

Pane operations target one workspace tab and one pane content unless the action is tab-level.

Default target resolution:

1. payload `workspace_tab_id` and `pane_id`, when supplied
2. captured `ActionContextSnapshot.focusedPane`
3. selected workspace tab's focused pane

Action context captured by the command palette remains authoritative for palette dispatch. If focus changes while the palette is open, the selected command still applies to the captured pane unless the action's payload explicitly names another pane.

Operations:

| Action ID | Scope | Rule |
| --- | --- | --- |
| `pane.split_right` | Focused/targeted pane | Split the target slot right, create one placeholder terminal pane, focus it, and update layout/focus snapshots. |
| `pane.split_down` | Focused/targeted pane | Same as split right, using a down split. |
| `pane.close` | Focused/targeted pane | Ask close policy, close through Bonsplit/Ibudo lifecycle, then restore focus deterministically. |
| `pane.focus` | Targeted pane | Focus a pane by stable pane content ID. |
| `pane.focus_left` / `pane.focus_right` / `pane.focus_up` / `pane.focus_down` | Focused pane | Use Bonsplit adjacent navigation, then reconcile focus into `WorkspaceTabStore`. |
| `pane.move_left` / `pane.move_right` / `pane.move_up` / `pane.move_down` | Focused pane | Resolve the adjacent Bonsplit pane and move the focused pane content there with `moveTab`; preserve pane ID/runtime state and focus the moved pane. |
| `pane.reorder_in_slot` | Targeted pane | Reorder a pane content within its current Bonsplit pane slot. This is for Bonsplit tab-strip drag/drop, not normal palette search. |
| `pane.move_to_slot` | Targeted pane | Move a pane content to a target Bonsplit pane slot and optional target index. This is for Bonsplit center-drop and adjacent move handlers. |
| `pane.split_with_pane` | Targeted pane | Split a target pane slot and move an existing pane content into the newly created slot. This is for Bonsplit edge-drop, not a user-facing command row. |
| `pane.rename` | Focused/targeted pane | Set non-empty user title override. |
| `pane.clear_title` | Focused/targeted pane | Clear user title override and reveal metadata/fallback title. |
| `pane.toggle_maximize` | Focused pane | Toggle session-only maximize for the selected workspace tab. |
| `workspace_tab.next` / `workspace_tab.previous` / `workspace_tab.first` / `workspace_tab.last` | Workspace tab set | Select the corresponding existing workspace tab. |

`pane.move_*` is slot movement, not split creation. If Bonsplit cannot resolve an adjacent pane in that direction, the action is unavailable or returns a local no-target failure. Edge-split drag behavior is deferred except for existing Bonsplit drag/drop paths that can be mediated through the same action handlers.

## Bonsplit API Fit

The initial command set should stay inside Bonsplit operations that already exist in `BonsplitController` or can be mediated by its delegate/request hooks.

| Ibudo action | Bonsplit API path | Include in `.04` |
| --- | --- | --- |
| `pane.split_right` / `pane.split_down` | `splitPane(_:orientation:withTab:)` | Yes |
| `pane.close` | `closeTab(_:inPane:)` for selected pane content; `closePane(_:)` only when closing a whole empty pane is already Bonsplit-owned | Yes |
| `pane.focus` | `selectTab(_:)` and/or `focusPane(_:)` | Yes |
| `pane.focus_left/right/up/down` | `navigateFocus(direction:)` and `adjacentPane(to:direction:)` | Yes |
| `pane.move_left/right/up/down` | `adjacentPane(to:direction:)` plus `moveTab(_:toPane:atIndex:)` | Yes |
| `pane.reorder_in_slot` | `reorderTab(_:toIndex:)` or `moveTab(_:toPane:atIndex:)` when source and target pane match | Yes, drag/drop only |
| `pane.move_to_slot` | `moveTab(_:toPane:atIndex:)` | Yes, drag/drop and adjacent move |
| `pane.split_with_pane` | `splitPane(_:orientation:movingTab:insertFirst:)` | Yes, edge-drop only |
| `pane.rename` / `pane.clear_title` | `updateTab(_:title:hasCustomTitle:)` after `WorkspaceTabStore` title mutation | Yes |
| `pane.toggle_maximize` | `togglePaneZoom(inPane:)` / `clearPaneZoom()` | Yes |
| `workspace_tab.next/previous/first/last` | Existing workspace-tab store/native titlebar-tab bridge, not Bonsplit | Yes, but keep separate from Bonsplit adapter work |
| close others, close left/right, pin, colors, arbitrary move picker | Partial context-menu internals only | No |

Do not add commands that require reconstructing Bonsplit internals or inventing a parallel split tree operation. If an operation cannot be expressed through the table above, defer it.

## Bonsplit Affordance Audit

Every visible Bonsplit affordance that can mutate pane, tab, focus, or tab metadata must either dispatch a registered Ibudo action first or be hidden/disabled in Ibudo.

| Bonsplit affordance | Current Bonsplit hook | `.04` requirement |
| --- | --- | --- |
| Click tab item | `pane.selectTab(...)` plus `controller.focusPane(...)` | Dispatch `pane.focus` for the clicked pane content. |
| Click pane content background | `controller.focusPane(...)` | Dispatch `pane.focus` for the selected pane content in that slot. |
| Close button / middle-click close | `onTabCloseRequest`, then `closeTab(_:inPane:)` | Dispatch `pane.close`; do not directly close the tab from the view. |
| Zoom indicator button | `togglePaneZoom(...)` | Dispatch `pane.toggle_maximize`. |
| Tab-row split right/down icons | `splitPane(... horizontal/vertical ...)` | Dispatch `pane.split_right` / `pane.split_down`. |
| Tab-strip same-pane reorder drop | `pane.moveTab(from:to:)` or `reorderTab` | Dispatch `pane.reorder_in_slot`. |
| Tab-strip cross-pane drop | `moveTab(_:toPane:atIndex:)` | Dispatch `pane.move_to_slot`. |
| Pane center drop | `moveTab(_:toPane:atIndex:)` | Dispatch `pane.move_to_slot`. |
| Pane edge drop | `splitPane(_:orientation:movingTab:insertFirst:)` | Dispatch `pane.split_with_pane`. |
| External Bonsplit tab drop | `onExternalTabDrop` | Dispatch the same move/split action or reject the drop. |
| New Terminal/New Browser tab buttons and trailing tab-strip drop zone | `requestNewTab(kind:inPane:)` | Keep out of `.04`; do not mount Ibudo-visible affordances for these paths until their pane-type tasks define registered actions. |
| Bundled Bonsplit tab context menu | `didRequestTabContextAction` | Keep out of `.04`; hide it until Ibudo can expose a narrow action-backed menu without unsupported entries. |
| File/URL drop onto pane content | `onFileDrop` | Keep out of `.04`; do not enable file/URL drop handling until future file/browser actions define it. |
| Divider drag resize | NSSplitView geometry callbacks | Exception: this is continuous geometry input, not an action dispatch. It remains Bonsplit-owned but must reconcile through layout snapshot/trace paths. |

Because Bonsplit's bundled tab-row action cluster and tab context menu include unsupported actions alongside `.04` operations, Ibudo should hide those bundled affordances in `.04` and render Ibudo-owned controls for supported actions.

## Action Descriptors

Pane operation descriptors should live beside the current built-in pane descriptors and become available when pane operations are installed.

Payload schemas:

| Action | Payload |
| --- | --- |
| split, close, toggle maximize | optional `workspace_tab_id`, optional `pane_id` |
| focus | required `workspace_tab_id`, required `pane_id` |
| focus direction | optional `workspace_tab_id`, optional `pane_id` |
| move direction | optional `workspace_tab_id`, optional `pane_id` |
| reorder in slot | required `workspace_tab_id`, required `pane_id`, required `target_index` |
| move to slot | required `workspace_tab_id`, required `pane_id`, required `target_slot_id`, optional `target_index` |
| split with pane | required `workspace_tab_id`, required `pane_id`, required `target_slot_id`, required `edge` |
| rename | optional `workspace_tab_id`, optional `pane_id`, required `title` |
| clear title | optional `workspace_tab_id`, optional `pane_id` |
| tab navigation | none |

Availability rules:

- Pane operations require an installed pane runtime and a selected workspace tab.
- Focused-pane operations require a valid focused pane unless payload supplies a valid pane ID.
- Directional focus and move require a valid adjacent slot.
- Drag/drop actions require a valid dragged pane ID, source slot, target slot, and drop destination. Invalid or no-op drops return handled no-op results without mutating layout.
- `pane.close` is unavailable for the last remaining pane until a later task defines replacement or app/window close behavior.
- `pane.rename` requires a non-empty trimmed title at dispatch time. Keep rename out of the command palette until pane-row secondary actions and reusable text input are designed; `.04` supports rename through menus and direct dispatcher payloads.
- `pane.toggle_maximize` is unavailable when the selected tab has only one pane slot.
- Workspace-tab navigation is unavailable when there is no target tab in that direction.

Side effects:

- Split, close, move, drag/drop reorder, drag/drop move, drag/drop split, rename, clear title, maximize, and tab navigation use `.mutatesSession`.
- Focus actions can avoid `.mutatesSession` unless the existing command model expects focus to be recorded as session state. They should still emit trace evidence.
- No `.mutatesExternalState` actions are added in this task.

Drag/drop-only actions should be available to the dispatcher but hidden from normal command-palette action search unless invoked through a pane row secondary action or an explicit debug surface. They still need descriptors so drag/drop cannot bypass action validation, diagnostics, and future confirmation policy.

## Shortcuts And Menus

Default shortcuts should use the existing keymap path:

| Action | Default shortcut |
| --- | --- |
| `pane.split_right` | `cmd-d` |
| `pane.split_down` | `cmd-shift-d` |
| `pane.close` | `cmd-w` |
| `pane.focus_left/right/up/down` | `cmd-option-left/right/up/down` |
| `pane.move_left/right/up/down` | `ctrl-option-left/right/up/down` |
| `pane.toggle_maximize` | `cmd-option-return` |
| `workspace_tab.next` / `previous` | `ctrl-tab` / `ctrl-shift-tab`; add normalized Tab-key support in this task if the current shortcut adapter does not already support it |

Do not introduce a default shortcut for rename or clear title unless the existing keymap already reserves one. They should be available from menus and pane context menus.

Native menu placement:

- Put pane and workspace-tab navigation commands in the native `View` menu. Do not add a new top-level `Pane` menu in this task.
- Keep existing app/window/tab creation commands in their current menus.
- Order the `View` menu pane group as:

```text
Focus Pane
  Focus Left
  Focus Right
  Focus Up
  Focus Down
Move Pane
  Move Left
  Move Right
  Move Up
  Move Down
Split Right
Split Down
Toggle Maximize
Rename Pane...
Clear Pane Title
Close Pane
-
Workspace Tab
  Previous Tab
  Next Tab
  First Tab
  Last Tab
```

- Menu items dispatch action requests and reflect dispatcher availability.

## Root Search And Pane Rows

The command palette already exposes available actions. `.04` should make payload-free pane actions appear as normal available actions when their context is valid. Rename remains intentionally excluded from palette rows until secondary actions and text input are designed.

Add a Root Search pane source with one row per pane in the selected workspace tab:

```text
Pane 1: Terminal 1
Pane 2: server
Pane 3: Terminal 3
```

Each pane row's primary action dispatches `pane.focus` with stable workspace tab and pane IDs. Secondary actions are deferred; do not expose Rename from pane rows until the action-panel model can collect a title and dispatch registered secondary actions.

Pane rows must include visible pane index and effective title to disambiguate duplicates. Stable IDs remain hidden except in diagnostics or copy-action-context output.

## Visible Controls

Visible controls should stay compact:

- Focused placeholder pane chrome shows Split Right, Split Down, Close, Toggle Maximize, and a context menu affordance.
- Pane title or context menu offers Rename and Clear Title.
- Maximize mode replaces the split view with the focused pane content while keeping the underlying split tree and pane content records intact.
- Restore control appears only while maximized.
- Placeholder split buttons introduced in `.02` should be converted to dispatch registered actions instead of calling the adapter directly.
- Bonsplit's tab-row split icons for split right/down must also dispatch `pane.split_right` and `pane.split_down` before any split occurs. The current direct `controller.splitPane(...)` path is not acceptable for Ibudo because it bypasses action availability, shortcut/palette parity, diagnostics, and future confirmation policy.
- Bonsplit tab drag/drop reorder, center-drop move, and edge-drop split creation must dispatch `pane.reorder_in_slot`, `pane.move_to_slot`, or `pane.split_with_pane` before Bonsplit mutates tab or split state.

Visible controls are an entrypoint, not a second operation model. They should display concise local failure feedback when dispatch returns unavailable or failed.

## Bonsplit Adapter Changes

`BonsplitWorkspaceTabSurface` should expose narrow methods for action handlers:

```text
split(edge, targetPaneID)
close(paneID)
focus(paneID)
focusAdjacent(direction, fromPaneID)
move(paneID, direction)
toggleMaximize(paneID)
reconcile()
```

The adapter may use Bonsplit APIs for splitting, focusing, closing, moving, reordering, and zooming. After every accepted operation it must reconcile Bonsplit tree/layout snapshots back into `WorkspaceTabStore`.

Split button routing:

- Do not use `shouldSplitPane` as the action-registry entrypoint; action handlers call Bonsplit split APIs themselves, so using the veto callback as the primary dispatch hook would risk recursion and stale partial state.
- Add or use a Bonsplit request hook for tab-row split buttons, or hide Bonsplit's built-in split buttons and render Ibudo-owned action-backed controls in the tab row.
- The accepted implementation must prove that clicking Bonsplit-visible split right/down icons dispatches `ActionRequest(id: "pane.split_right")` or `ActionRequest(id: "pane.split_down")` before invoking `splitPane`.

Selection, close, zoom, and context-menu routing:

- Tab item clicks and pane-background focus taps must dispatch `pane.focus` before calling Bonsplit selection/focus APIs.
- Tab close buttons and middle-click close must dispatch `pane.close`; `onTabCloseRequest` can be used as the handoff point, but the view must not call `closeTab` after a rejected dispatch.
- Tab zoom buttons must dispatch `pane.toggle_maximize`.
- Bonsplit's bundled tab context menu must be hidden in `.04`; Ibudo-owned pane context entries can expose Rename, Clear Title, Move, and Toggle Maximize through registered actions.
- Bonsplit `didRequestNewTab` and `onFileDrop` are not part of `.04`; do not enable their Ibudo-visible affordances until a later task adds registered actions for those behaviors.

Drag/drop routing:

- `TabDropDelegate.performDrop` currently supports same-pane reorder and cross-pane move. In Ibudo it must create and dispatch `pane.reorder_in_slot` or `pane.move_to_slot` instead of directly calling `pane.moveTab(...)`, `reorderTab(...)`, or `moveTab(...)`.
- `UnifiedPaneDropDelegate.performDrop` currently supports center-drop move and edge-drop split creation. In Ibudo it must dispatch `pane.move_to_slot` for center drops and `pane.split_with_pane` for edge drops before calling Bonsplit move or split APIs.
- `onExternalTabDrop` should follow the same action path for cross-controller drops when Ibudo enables them; if the destination cannot be expressed as a valid action payload, reject the drop.
- No-op same-pane drops should still be handled without mutating state, but should be observable as a no-op action result or trace when useful.
- Drag/drop action payloads use Ibudo workspace tab, pane content, pane slot, target index, and edge values. Bonsplit `PaneID` and `TabID` are resolved inside the adapter and must not leak into action context or diagnostics as product identity.

Rules:

- Bonsplit IDs stay inside the adapter.
- Accepted operations update `WorkspaceTabStore` before shell projection is considered current.
- Rejected Bonsplit or store operations roll back any temporary mapping created by the adapter.
- Moving pane content preserves `PaneContentID`, lifecycle state, title override, and display index.
- Reordering pane content preserves `PaneContentID`, lifecycle state, title override, display index, selected state, and runtime handle.
- Edge-drop split creation preserves the moved pane content ID and creates only a new pane slot; it must not create a replacement placeholder unless Bonsplit would otherwise leave an invalid empty source slot, and that recovery must be reconciled into Ibudo state.
- Maximize is session-only per workspace tab and must not alter serialized split topology.
- Hidden or inactive workspace-tab surfaces must not receive operation dispatch.

The Bonsplit configuration can enable close tabs, tab reordering, and cross-pane tab move only after delegate paths route through Ibudo lifecycle and operation handlers. If a Bonsplit affordance cannot be mediated through the action registry or lifecycle adapter, keep it disabled and expose the operation through Ibudo controls instead.

## Titles And Indexes

Pane title priority remains:

1. user title override
2. program-set terminal/SSH title, when future terminal metadata exists
3. cwd/process-derived fallback, when future terminal metadata exists
4. pane type fallback

This task implements only user override and fallback title behavior.

Rules:

- Rename trims whitespace and rejects empty titles.
- Clear title removes only the user override.
- Pane display indexes are session display metadata and do not change on rename, focus, move, or maximize.
- Closing a pane retires its display index for the session.
- Duplicate titles are acceptable because UI and palette rows include pane indexes.

## Close And Confirmation Policy

The dispatcher remains the confirmation boundary.

For current placeholder panes:

- close is allowed except for the last remaining pane
- close failures return stable diagnostic codes
- no destructive confirmation is required

For future real panes:

- terminal/SSH close policy can mark `pane.close` as requiring confirmation when a risky process is attached
- close-many batching remains deferred
- shortcuts, menus, palette, visible controls, and debug commands must not bypass dispatcher confirmation

## Error Handling

Errors should be result values, not thrown view failures.

| Case | Result |
| --- | --- |
| Missing workspace tab | No mutation; `workspace_tab_not_found`. |
| Missing pane | No mutation; `pane_not_found`. |
| No focused pane | No mutation; `missing_focused_pane`. |
| Close last pane | No mutation; `last_pane_rejected`. |
| No adjacent pane for focus/move | No mutation; `pane_adjacent_target_missing`. |
| Rename empty title | No mutation; `invalid_pane_title`. |
| Maximize single pane | No mutation; `pane_maximize_unavailable`. |
| Bonsplit operation rejected | Roll back any adapter mapping created for the rejected operation; `pane_operation_rejected`. |

Failure feedback should be local and concise. Activity Events remain reserved for meaningful failures; routine operation success is trace-only.

## Diagnostics

Trace operation attempts and accepted transitions when useful:

| Event | Span |
| --- | --- |
| Split right/down | `pane.operation.split_right` / `pane.operation.split_down` |
| Close pane | `pane.operation.close` |
| Focus pane | `pane.operation.focus` |
| Move pane | `pane.operation.move` |
| Reorder pane in slot | `pane.operation.reorder_in_slot` |
| Move pane to slot | `pane.operation.move_to_slot` |
| Split with existing pane | `pane.operation.split_with_pane` |
| Rename/clear title | `pane.operation.rename` / `pane.operation.clear_title` |
| Toggle maximize | `pane.operation.toggle_maximize` |
| Tab navigation | `workspace_tab.operation.navigate` |
| Rejected operation | `pane.operation.failed` |

Trace attributes should include workspace tab ID, pane content ID, pane index, pane kind, source action ID, target direction when relevant, selected slot ID, previous focused pane ID, and diagnostic code for failures.

Drag/drop traces should also include source slot ID, target slot ID, target index when available, drop edge when relevant, and whether the result was a no-op.

## Testing

Unit tests should cover:

- pane operation actions are registered and available with valid pane context
- default keymap validates new pane operation action IDs
- split-right and split-down action handlers route through dispatcher and focus the new pane
- pane close action rejects the last pane and closes non-last panes
- close restores focus through existing `.03` focus rules
- focus-by-ID action updates focused pane and action context
- directional focus uses adjacent layout and leaves focus unchanged when no target exists
- move direction preserves pane content ID, display index, title override, and lifecycle state
- reorder-in-slot preserves pane content ID, display index, title override, lifecycle state, and selected state
- move-to-slot preserves pane content ID and updates slot ownership through the dispatcher
- split-with-pane creates a new slot while preserving the moved pane content ID
- no-op same-pane drag/drop returns a handled no-op without mutating layout
- rename trims and stores title override
- empty rename is rejected
- clear title removes only title override
- duplicate pane titles remain disambiguated by indexes in projection/search rows
- toggle maximize is session-only and does not mutate serialized split topology
- workspace-tab next/previous/first/last navigation selects the expected tab
- dispatcher result codes are stable for missing tab, missing pane, no adjacent target, invalid title, and last pane
- operation trace spans include action ID and pane context

App-shell tests should cover:

- Bonsplit tab item click and pane background click dispatch `pane.focus` before Bonsplit focus/selection changes
- Bonsplit tab close button and middle-click close dispatch `pane.close` and do not call `closeTab` after rejected dispatch
- Bonsplit zoom button dispatches `pane.toggle_maximize`
- placeholder split controls dispatch `pane.split_right` / `pane.split_down`
- Bonsplit tab-row split icons dispatch `pane.split_right` / `pane.split_down` through the action registry before `splitPane`
- Bonsplit tab-strip reorder dispatches `pane.reorder_in_slot` through the action registry before reorder
- Bonsplit center-drop cross-pane move dispatches `pane.move_to_slot` through the action registry before `moveTab`
- Bonsplit edge-drop split creation dispatches `pane.split_with_pane` through the action registry before `splitPane(_:orientation:movingTab:insertFirst:)`
- rejected drag/drop action dispatch leaves Bonsplit and Ibudo mappings unchanged
- View menu commands are ordered in the Focus, Move, Split, Maximize, Rename, Close, and Workspace Tab groups
- native View menu commands dispatch registered pane actions
- Bonsplit bundled context menu is hidden, while Ibudo-owned pane context entries dispatch registered actions
- command palette shows available pane actions with shortcut labels
- pane rows include pane index and effective title
- visible focus indicators and title labels update after focus, move, rename, close, and maximize restore
- inactive workspace-tab surfaces do not receive operation dispatch
- existing workspace-tab, split-layout, pane-focus, command-palette, shortcut-routing, diagnostics, and app-shell tests continue to pass

Runtime evidence should include:

```sh
just test
```

If `just test` still needs task-specific Xcode flags, record the exact focused `xcodebuild test` command in completion evidence. Visual evidence should include at least one desktop screenshot with nested panes, a renamed pane, and maximized/restore state checked for overlap.

## Completion Evidence

`panes-layout.04` is complete when:

- split, close, move, focus, maximize, and workspace-tab navigation work from dispatcher-backed shortcuts, palette/menu routes, and visible controls; rename works from menus/direct dispatcher payloads and is intentionally kept out of palette until secondary actions are designed
- Bonsplit-visible split right/down icons route through the action registry instead of calling split APIs directly
- Bonsplit drag/drop reorder, cross-pane move, and edge-drop split creation route through the action registry before Bonsplit mutates layout
- Bonsplit tab selection, pane focus tap, close, and zoom hooks are action-backed
- View menu placement and grouping match the spec
- dispatcher confirmations and rejection results are used consistently where close policy requires them
- pane titles and indexes are clear enough to disambiguate duplicates in pane chrome and palette/search rows
- operation state routes through completed workspace-tab, split-tree, pane-focus/lifecycle, and command-palette foundations
- tests and runtime evidence verify operation behavior without adding real terminal/browser/file runtimes or persistence work
