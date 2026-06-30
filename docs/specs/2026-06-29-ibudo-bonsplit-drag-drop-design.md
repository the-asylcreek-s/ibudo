# Ibudo Bonsplit Drag And Drop Wiring Design

Date: 2026-06-29

Status: draft

## Purpose

Ibudo already has action-backed pane operations and Bonsplit surface adapters for pane
reorder, move-to-slot, and split-with-pane behavior. The missing product behavior is
the final wiring from Bonsplit's local drag/drop gestures into Ibudo actions.

This design enables same-workspace-tab Bonsplit drag/drop for pane content while
preserving the existing architecture:

- Bonsplit owns layout mechanics.
- Ibudo owns pane content identity, runtime lifecycle, action routing,
  diagnostics, persistence policy, and close/focus semantics.
- Bonsplit `PaneID` and `TabID` never become product identity.
- Every user-visible mutating gesture either dispatches a registered Ibudo action
  before mutation or remains disabled/deferred.

## Context

The existing `panes-layout.04` work completed the action layer and adapter layer but
left user drag/drop disabled through Ibudo's Bonsplit configuration.

Current state:

- `pane.reorder_in_slot`, `pane.move_to_slot`, and `pane.split_with_pane` are
  registered actions with required payload schemas.
- The actions are marked session-mutating.
- `BonsplitWorkspaceTabSurface` exposes operation methods for reorder, move, and
  edge-split.
- The Bonsplit view layer still has internal drop delegates that either mutate
  Bonsplit directly or are blocked by Ibudo's disabled `allowTabReordering` and
  `allowCrossPaneTabMove` settings.
- Ibudo currently hides Bonsplit split buttons and context menus and renders
  Ibudo-owned split controls.

Relevant existing files:

- `vendor/bonsplit/Sources/Bonsplit/Internal/Views/TabBarView.swift`
- `vendor/bonsplit/Sources/Bonsplit/Internal/Views/PaneContainerView.swift`
- `vendor/bonsplit/Sources/Bonsplit/Public/BonsplitController.swift`
- `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+Configuration.swift`
- `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+ActionRequests.swift`
- `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+PaneOperations.swift`
- `Ibudo/PaneActionRuntimeDispatch.swift`
- `IbudoCommands/BuiltInActions.swift`

## Scope

In scope:

- Same-workspace-tab local tab drag/drop inside one `BonsplitController`.
- Reorder a pane content within the same pane slot.
- Move a pane content from one pane slot to another pane slot.
- Move a pane content into a target pane slot by center drop.
- Split a target pane slot and move the dragged pane content into the new slot
  by edge drop.
- Preserve pane content identity, display index, title state, runtime handle,
  focus state, and session persistence behavior.
- Keep divider resize as the existing Bonsplit-owned geometry path.
- Tests that prove the gesture path dispatches registered actions and does not
  mutate when dispatch rejects.

Out of scope:

- Cross-controller drops, including dragging between workspace tabs or windows.
- URL drops.
- File drops.
- New terminal/browser tab creation from drop zones.
- Bonsplit bundled context menu actions.
- Arbitrary move picker UI.
- Close-left, close-right, close-others, pin, unread, reload, duplicate, and
  other Bonsplit tab-context actions.
- New pane types or runtime launch policy changes.
- Persistence model changes beyond existing session-mutating action handling.
- Visual redesign of tab strips, overlays, or drop previews.

## Bonsplit Affordance Audit

| Bonsplit affordance | Bonsplit path | Ibudo behavior |
| --- | --- | --- |
| Tab-strip same-pane drop | `TabDropDelegate.performDrop`, same `PaneID` | Dispatch `pane.reorder_in_slot`. |
| Tab-strip cross-pane drop | `TabDropDelegate.performDrop`, different `PaneID` | Dispatch `pane.move_to_slot`. |
| Drop after last tab | `TabDropDelegate.performDrop` with target index equal to tab count | Dispatch same as tab-strip drop. |
| Drop in empty trailing tab-strip space | `TabDropDelegate.performDrop` with target index equal to tab count | Dispatch same as tab-strip drop. |
| Pane center drop | `UnifiedPaneDropDelegate.performDrop`, `.center` | Dispatch `pane.move_to_slot`. |
| Pane left edge drop | `UnifiedPaneDropDelegate.performDrop`, `.left` | Dispatch `pane.split_with_pane` with `edge: "left"`. |
| Pane right edge drop | `UnifiedPaneDropDelegate.performDrop`, `.right` | Dispatch `pane.split_with_pane` with `edge: "right"`. |
| Pane top edge drop | `UnifiedPaneDropDelegate.performDrop`, `.top` | Dispatch `pane.split_with_pane` with `edge: "up"`. |
| Pane bottom edge drop | `UnifiedPaneDropDelegate.performDrop`, `.bottom` | Dispatch `pane.split_with_pane` with `edge: "down"`. |
| Drop between adjacent panes near shared edge | Bonsplit adjusts edge zone to center for terminal tabs | Preserve Bonsplit's zone resolution, then dispatch `pane.move_to_slot`. |
| Drop from another Bonsplit controller | `onExternalTabDrop` | Reject. |
| Finder URL/file drop | public `onFileDrop` hook | Deferred; not mounted by Ibudo for this work. |
| Split divider drag | `didChangeGeometry` / divider callbacks | Bonsplit-owned geometry reconcile, unchanged. |

## Design Decision

Add host-handled Bonsplit local drop request hooks and install Ibudo handlers on
`BonsplitWorkspaceTabSurface`.

The hook must fire before Bonsplit's default local drag/drop mutation. When the
host handles the request, Bonsplit must clear drag UI state and return without
performing default mutation. Ibudo's existing action handler performs the actual
Bonsplit operation through `BonsplitWorkspaceTabSurface`.

This keeps one mutation path:

```text
gesture -> Bonsplit request hook -> Ibudo ActionRequest -> action handler
  -> BonsplitWorkspaceTabSurface operation -> Bonsplit mutation
  -> layout/focus reconciliation -> session persistence observer
```

Rejected alternatives:

| Approach | Reason rejected |
| --- | --- |
| Let Bonsplit mutate first and reconcile after callbacks | Bypasses action availability, diagnostics, failure semantics, and persistence policy. |
| Enable Bonsplit `allowTabReordering` and `allowCrossPaneTabMove` as fallback behavior | Creates two mutation paths and makes rejected Ibudo dispatch impossible to enforce. |
| Replace Bonsplit drag/drop with a custom Ibudo overlay | Larger UI and hit-testing risk; Bonsplit already owns previews, zones, inactive-surface rejection, and drag cleanup. |

## Bonsplit API Changes

Add a public local drop request model to `BonsplitController`.

```swift
public struct LocalTabDropRequest {
  public enum Destination {
    case insert(targetPane: PaneID, targetIndex: Int?)
    case split(targetPane: PaneID, edge: LocalTabDropEdge)
  }

  public let tabId: TabID
  public let sourcePaneId: PaneID
  public let destination: Destination
}

public enum LocalTabDropEdge: String, Sendable {
  case left
  case right
  case up
  case down
}
```

Add a request hook:

```swift
@ObservationIgnored public var onLocalTabDrop: ((LocalTabDropRequest) -> Bool)?
```

Rules:

- The hook is for local in-controller drag/drop only.
- The hook returns `true` when the host handled the drop.
- A handled drop must not run Bonsplit's default drop mutation.
- A handled drop must clear observable and non-observable drag state.
- An unhandled drop may continue to existing Bonsplit behavior for non-Ibudo
  consumers.
- Ibudo will always install this hook and will keep Bonsplit fallback mutation
  disabled in its configuration.
- `ExternalTabDropRequest` remains separate and is rejected by Ibudo.

`DropZone` maps to `LocalTabDropEdge` as:

| `DropZone` | `LocalTabDropEdge` |
| --- | --- |
| `.left` | `.left` |
| `.right` | `.right` |
| `.top` | `.up` |
| `.bottom` | `.down` |

## Ibudo Action Mapping

`BonsplitWorkspaceTabSurface` installs the hook and maps Bonsplit IDs to Ibudo
IDs.

Common payload fields:

| Field | Value |
| --- | --- |
| `workspace_tab_id` | `surface.workspaceTabID.rawValue` |
| `pane_id` | Source Ibudo `PaneContentID` resolved from dragged Bonsplit `TabID` |

Action-specific payloads:

| Action | Additional payload |
| --- | --- |
| `pane.reorder_in_slot` | `target_index` |
| `pane.move_to_slot` | `target_slot_id`, optional `target_index` |
| `pane.split_with_pane` | `target_slot_id`, `edge` |

Detailed mapping:

| Drop request | Resolution | Action |
| --- | --- | --- |
| `.insert` where source pane maps to target slot | Source `TabID` -> source pane content, target index preserved | `pane.reorder_in_slot` |
| `.insert` where source pane differs from target pane | Target `PaneID` -> target slot, target index preserved | `pane.move_to_slot` |
| `.insert` from pane center drop | Target `PaneID` -> target slot, no target index | `pane.move_to_slot` |
| `.split` | Target `PaneID` -> target slot, edge preserved | `pane.split_with_pane` |

Failure rules:

- Missing source `TabID` mapping rejects the drop.
- Missing target `PaneID` mapping rejects the drop.
- Missing source pane mapping rejects the drop.
- Missing dispatch callback rejects the drop.
- `.succeeded` means handled.
- `.unavailable`, `.requiresConfirmation`, and `.failed` mean not accepted and
  must leave layout unchanged.
- No confirmation UI is introduced for drag/drop in this design. If a future
  action requires confirmation, the drag/drop request should reject unless that
  specific confirmation UX is designed.

No-op rules:

- Dropping a tab onto itself or immediately after itself is handled as a no-op.
- The no-op path must not mutate Bonsplit or Ibudo state.
- The no-op path may avoid dispatch if Bonsplit can identify it before request
  creation.
- If dispatch is used for no-op, the action handler's existing no-op result is
  acceptable as long as the layout stays unchanged.

## Runtime And Focus Behavior

Successful drag/drop must preserve pane content identity and runtime ownership.

For terminal pane content:

- The `PaneContentID` does not change.
- The terminal runtime handle remains keyed by the same `PaneContentID`.
- `TerminalRuntimeRegistry` must not prepare a new runtime for moved content.
- The moved content becomes the focused pane content unless the existing action
  handler explicitly preserves a more specific focus rule.
- Runtime focus should be reasserted through existing action/focus callbacks.

For all pane content:

- Display index remains unchanged.
- Title override remains unchanged.
- Metadata-derived title remains attached to the same pane content.
- Selected tab state inside the target slot follows the moved content.
- If a source slot becomes empty, Bonsplit may collapse that slot through the
  existing adapter operation path and layout reconciliation.

## Configuration Policy

Ibudo should keep these settings:

```swift
allowTabReordering: false
allowCrossPaneTabMove: false
```

The local drop request hook must run before these settings block the gesture.
Those settings remain disabled to prevent a direct Bonsplit fallback mutation
from becoming a second product behavior path.

Ibudo also keeps:

- Bonsplit split buttons hidden.
- Bonsplit context menus hidden.
- URL/file drop behavior deferred.
- Cross-controller drop behavior rejected.

## Persistence And Diagnostics

Drag/drop actions are already session-mutating and should flow through existing
dispatch/session persistence observers.

Expected trace spans already exist:

| Action | Span |
| --- | --- |
| `pane.reorder_in_slot` | `pane.operation.reorder_in_slot` |
| `pane.move_to_slot` | `pane.operation.move_to_slot` |
| `pane.split_with_pane` | `pane.operation.split_with_pane` |

This work should not add a separate persistence path from Bonsplit delegates.
Layout writes must still be a consequence of successful Ibudo action dispatch and
layout reconciliation, not raw view-layer drag/drop callbacks.

## Error Handling

When the Ibudo handler rejects a drop:

- Drop overlays and tab-strip indicators clear.
- Bonsplit drag state clears.
- Bonsplit layout remains unchanged.
- Ibudo layout remains unchanged.
- The dragged content remains in its source slot and source index.
- The UI does not show a blocking alert.
- Diagnostics are available through the action dispatch result and trace path.

When Bonsplit cannot produce a valid request:

- The drop returns false.
- Layout remains unchanged.
- Drag state still clears if the drag session ended on an Ibudo surface.

When the target surface is inactive:

- Existing Bonsplit inactive-surface validation continues to reject the drop.
- Ibudo does not dispatch an action for inactive surfaces.

## Testing Plan

Use focused tests; do not add broad UI automation unless runtime evidence shows
the pure/AppKit tests cannot cover the behavior.

### Bonsplit Tests

Add Bonsplit tests around the local drop request hook:

- local same-pane tab-strip drop calls `onLocalTabDrop` with `.insert`.
- local cross-pane tab-strip drop calls `onLocalTabDrop` with `.insert`.
- pane center drop calls `onLocalTabDrop` with `.insert(targetIndex: nil)`.
- pane left/right/top/bottom edge drops call `onLocalTabDrop` with `.split`.
- when the hook returns true, default Bonsplit mutation does not run.
- when the hook returns false for non-Ibudo consumers, existing behavior remains.
- inactive controllers still reject validation before dispatch.
- external transfer payloads do not use `onLocalTabDrop`.

### App Shell Adapter Tests

Add tests in `AppShellBonsplitLayoutAdapterTests` or adjacent harness coverage:

- same-slot local drop dispatches `pane.reorder_in_slot` with
  `workspace_tab_id`, `pane_id`, and `target_index`.
- cross-slot tab-strip drop dispatches `pane.move_to_slot` with
  `target_slot_id` and `target_index`.
- pane center drop dispatches `pane.move_to_slot` with `target_slot_id` and no
  `target_index`.
- pane edge drops dispatch `pane.split_with_pane` with the expected edge string.
- rejected dispatch leaves `mappedTabCount`, `ibudoPaneCount`, controller tabs,
  and controller panes unchanged.
- invalid Bonsplit IDs reject without dispatch.
- `onExternalTabDrop` is rejected by Ibudo.

### Runtime Tests

Add or extend runtime tests where needed:

- drag/drop action dispatch updates `WorkspaceTabStore` through existing action
  handlers.
- moved terminal pane content keeps the same `PaneContentID`.
- moved terminal pane content does not create a duplicate runtime.
- focus follows the moved pane content.
- session persistence observes one successful action dispatch for representative
  reorder, move-to-slot, and split-with-pane paths.

### Verification Commands

Prefer repo recipes:

```sh
just swiftpm-test
just focused-test IbudoUnitTests IbudoTests/AppShellBonsplitLayoutAdapterTests
just focused-test IbudoUnitTests IbudoTests/RuntimeLaunchBootstrapTests
git diff --check
```

If Bonsplit package tests need to be run directly, use the repo's elevated Swift
command policy and avoid reusable build state in `/private/tmp`.

## Acceptance Criteria

This work is accepted when:

- Same-workspace-tab tab-strip reorder routes through `pane.reorder_in_slot`.
- Same-workspace-tab tab-strip cross-slot move routes through `pane.move_to_slot`.
- Pane center drop routes through `pane.move_to_slot`.
- Pane left/right/top/bottom edge drop routes through `pane.split_with_pane`.
- Rejected dispatch does not mutate Bonsplit or Ibudo state.
- Cross-controller drops are rejected.
- URL/file drops remain deferred and unmounted/unhandled by Ibudo.
- Divider resize remains Bonsplit-owned and continues to reconcile geometry.
- Pane content ID, display index, title state, selected state, and runtime
  identity survive moves and edge splits.
- Inactive workspace-tab surfaces do not dispatch drag/drop actions.
- Existing split, focus, close, move, maximize, menu, shortcut, and persistence
  tests still pass.
