# Ibudo Focus Transition Coordinator Design

Date: 2026-07-06

## Purpose

Define one app-owned coordination layer for focus transitions.

Ibudo currently has several correct local focus mechanisms that can disagree:

- Bonsplit visual pane focus.
- `WorkspaceTabStore` pane focus state.
- `TerminalRuntimeRegistry` terminal first-responder focus.
- AppKit `NSWindow.firstResponder`.
- Command palette transient focus.
- Future composer/native-input focus.
- Shortcut route ownership.

The focus coordinator makes these transitions explicit. It does not replace
pane focus state, shortcut routing, or composer target resolution.

## Decision

Add a window-scoped `FocusTransitionCoordinator`.

The coordinator owns focus transitions, focus-owner classification, captured
restore targets, and route-context synthesis. It does not own persisted pane
focus.

`WorkspaceTabStore` and `PaneFocusReducer` remain the durable source of
workspace-tab pane focus. `ShortcutRouter` remains the pure shortcut decision
engine. Composer target resolution continues to use the last valid terminal-like
pane, not AppKit first responder.

## Inputs Reviewed

- `IbudoAppShell/CommandPalette/CommandPaletteController.swift`
- `IbudoAppShell/CommandPalette/CommandPaletteSearchField.swift`
- `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`
- `IbudoCommands/ShortcutRouter.swift`
- `IbudoAppShell/AppChrome/AppShellView.swift`
- `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+PaneOperations.swift`
- `IbudoPaneRuntime/WorkspaceTabs/PaneFocusReducer.swift`
- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- `IbudoPaneRuntime/WorkspaceTabs/ComposerTargetResolver.swift`
- `Ibudo/Input/InputKeyDeliveryService.swift`
- `Ibudo/RuntimeLaunchBootstrap.swift`
- `docs/architecture-decisions/12-keymaps-and-shortcut-routing-architecture.md`
- `docs/architecture-decisions/17-composer-and-bottom-drawer-architecture.md`
- `docs/specs/2026-07-06-ibudo-input-send-key-design.md`
- Apple Event Architecture:
  `https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/EventOverview/EventArchitecture/EventArchitecture.html`
- Apple `NSWindow.makeFirstResponder(_:)`:
  `https://developer.apple.com/documentation/appkit/nswindow/makefirstresponder%28_%3A%29`
- Apple SwiftUI focus sessions:
  `https://developer.apple.com/videos/play/wwdc2021/10023/`
  `https://developer.apple.com/videos/play/wwdc2023/10162/`
- Apple SwiftUI/AppKit interop session:
  `https://developer.apple.com/videos/play/wwdc2022/10075/`
- Apple `NSTextInputClient`:
  `https://developer.apple.com/documentation/appkit/nstextinputclient`

## Platform Facts

- Keyboard events are routed from the key window to the first responder, then up
  the responder chain when unhandled.
- Mouse focus and keyboard focus are not the same path.
- `NSWindow.makeFirstResponder(_:)` is the correct programmatic AppKit focus
  boundary, and its return value matters.
- Main window and key window can differ.
- SwiftUI `@FocusState` is scene/window-local. It is not app-global truth.
- `FocusedValue`/`FocusedBinding` are contextual command data from the focused
  hierarchy, not durable product focus.
- Text input and IME marked text must not be stolen by app shortcut routing.
- `NSViewRepresentable` lifecycle can recreate/update bridges; representable
  coordinators must not become a second hidden focus architecture.

## Current Problems

Palette restore and sidebar restore duplicate similar ideas with different
paths. The palette currently restores terminal focus directly through
`TerminalRuntimeRegistry`, while the sidebar restores by dispatching
`pane.focus`.

Shortcut routing derives `terminalFocused` from `ActionContextSnapshot` and
native text input from AppKit `firstResponder`. During palette, composer, or
native-control interactions those sources can disagree.

Bonsplit visual focus, workspace-tab focus state, and terminal runtime focus are
kept aligned by callbacks and actions, not by one transition boundary.

Composer targeting already intentionally distinguishes UI focus from delivery
target. The coordinator must preserve that distinction.

## Terminology

`FocusTransitionCoordinator`
: Window-scoped object that coordinates focus changes and classifies the current
focus owner.

`FocusOwner`
: The current UI owner of keyboard focus in one window.

`FocusSnapshot`
: A restorable capture of focus owner plus relevant action context.

`Product pane focus`
: Durable workspace-tab focus in `WorkspaceTabStore`.

`Platform focus`
: AppKit first responder/key-window state.

`Delivery target`
: Surface that receives a command payload. It may differ from UI focus, as with
the composer targeting the last valid terminal-like pane.

## Ownership Model

Initial owner model:

```swift
enum FocusOwner: Equatable {
  case pane(PaneContentID)
  case commandPalette
  case composer
  case modal(String)
  case nativeTextInput
  case appKit
  case none
}
```

Initial restorable snapshot:

```swift
struct FocusSnapshot: Equatable {
  var owner: FocusOwner
  var actionContext: ActionContextSnapshot
  var focusedWindowID: String?
}
```

The snapshot can carry more platform metadata later, such as a weak responder
anchor. Do not persist it.

## Coordinator Contract

The first implementation should expose a narrow API:

```swift
@MainActor
final class FocusTransitionCoordinator {
  func captureCurrentFocus(window: NSWindow?) -> FocusSnapshot
  func restore(_ snapshot: FocusSnapshot, reason: FocusTransitionReason)
  func focusPane(
    _ paneID: PaneContentID,
    context: ActionContextSnapshot,
    reason: FocusTransitionReason
  )
  func routeContext(for event: NSEvent) -> ShortcutRouteContext
}
```

`FocusTransitionReason` should be diagnostic-only:

```swift
enum FocusTransitionReason: String {
  case commandPaletteOpened
  case commandPaletteClosed
  case commandPaletteActionCompleted
  case rightSidebarClosed
  case paneAction
  case bonsplitUserFocus
  case composerOpened
  case composerClosed
}
```

## Required Invariants

- There is one coordinator per focus-capable window.
- While the command palette is open, palette input owns platform focus.
- Closing the palette restores the captured owner when still valid.
- Palette restore must not call terminal runtime focus directly.
- Pane focus must flow through the existing pane focus path before terminal
  runtime focus is applied.
- `WorkspaceTabStore` remains the source of product pane focus.
- `ShortcutRouter` receives one coherent `ShortcutRouteContext`.
- Native text input and IME marked text keep priority.
- Composer UI focus does not change composer delivery target policy.
- `input.send_key` targets the active focused context, not
  `lastFocusedTerminalLikePaneContentID`.
- Right sidebar and composer may follow last terminal-like pane for context, but
  that is not the same as UI focus ownership.

## Transition Flows

### Command Palette Open

1. Capture current focus through the coordinator.
2. Open the palette with the captured action context.
3. Mark current owner as `.commandPalette`.
4. Let the palette search field request AppKit focus.
5. Route keys as command-palette owned until it closes.

### Command Palette Close

1. Close palette state.
2. Ask the coordinator to restore the captured snapshot.
3. If the snapshot is a valid pane, dispatch/follow the existing pane focus path.
4. If it is a future native-input/composer owner and still valid, restore through
   that registered focus anchor.
5. If invalid, do nothing and log the reason.

### Pane Focus

1. Resolve target pane.
2. Select/focus through Bonsplit app-shell surface.
3. Mutate `WorkspaceTabStore` via existing focus reducer.
4. If terminal-like, focus terminal runtime.
5. Emit diagnostics containing final product focus and platform focus.

### Composer Focus

Composer may own UI focus while open, but it must not retarget delivery to
itself unless a future explicit composer input adapter is added.

Composer send target remains:

```text
last valid terminal-like pane in current workspace tab
```

When a terminal-like pane gains focus while composer is open, composer target
may retarget according to the existing architecture decision. Focusing
non-terminal panes or native controls must not retarget composer delivery.

Phase 2.1 defers production composer restore because the current app-shell
composer drawer does not expose a focusable input or focus requester. The
coordinator keeps the injected composer focus hook and unit coverage so this can
be wired when the composer owns a real input surface.

### Native Text Input

Native text input is initially classified from `NSWindow.firstResponder` and
`NSTextInputClient`.

The coordinator should classify native text input for routing, but should not
attempt durable restoration until surfaces register stable focus anchors.

## Architecture Boundaries

The coordinator should live at the app-shell/runtime boundary, where it can see
AppKit windows and still call existing runtime focus paths. It should be wired
from main-window resolution, not created inside individual views.

The coordinator may call:

- Existing pane focus action/surface path.
- `TerminalRuntimeRegistry.focus` after pane focus has been reconciled.
- Command palette controller open/close hooks.
- App-shell context providers.
- Diagnostic recorders.

The coordinator must not:

- Replace `WorkspaceTabStore`.
- Replace `PaneFocusReducer`.
- Replace `ShortcutRouter`.
- Infer composer delivery target from first responder.
- Persist focus snapshots.
- Bypass IME/marked-text guards.
- Store long-lived strong `NSWindow` or `NSResponder` references without a
  narrow lifecycle reason.

## Migration Plan

### Phase 1: Diagnostics

Add read-only tracing around current focus transitions:

- transition reason
- key window number
- first responder class
- focused pane ID
- terminal runtime focused pane ID when available
- route owner flags
- marked-text state

This phase should prove the divergence before changing behavior.

### Phase 2: Coordinator Skeleton

Add `FocusTransitionCoordinator` with:

- `captureCurrentFocus`
- `restore`
- `focusPane`
- `routeContext`

Initially delegate to existing mechanisms. Keep behavior mostly unchanged.

### Phase 3: Palette And Sidebar Restore

Move command-palette restore and right-sidebar restore through the coordinator.

Terminal-like restore must go through pane focus first, then terminal runtime.

### Phase 4: Route Context Synthesis

Move `AppShellRouteContextProvider` ownership derivation behind the coordinator.

The pure router should still receive the same data shape at first. Later, the
boolean route context can be collapsed into an explicit route owner if useful.

### Phase 5: Pane Focus Entrypoints

Move `pane.focus`, `pane.focus_in_slot`, adjacent focus, and Bonsplit
user-focus callbacks through the coordinator. Preserve the existing store and
Bonsplit behavior.

### Phase 6: Composer UI Integration

When composer UI lands, register composer as a focus owner. Keep delivery target
resolution separate and covered by tests.

## Testing

Focused tests should cover:

- Palette opens from terminal pane and restores the same terminal pane.
- Palette opens from non-terminal pane and restores that pane.
- Palette opens from composer/native input and restores the captured owner when
  still valid.
- Palette restore does not bypass pane focus synchronization.
- Right-sidebar close and palette close share the same restore semantics.
- `ShortcutRouteContext` reports command palette ownership while palette is open.
- Native text input and marked text still block app shortcut routing.
- Composer UI focus does not change composer delivery target.
- `input.send_key` remains active-context based.
- Closing the captured pane before restore produces a no-op with diagnostics.

Prefer focused component tests around the coordinator and existing command
routing tests. Use runtime evidence before broad Xcode suites.

## Risks

- Palette behavior may shift because direct terminal focus currently bypasses
  `pane.focus`.
- AppKit first responder can be nil or a field editor, not the user-visible
  view. Classification needs careful diagnostics.
- Native text inputs do not have stable restore identity yet.
- Programmatic Bonsplit focus can suppress callbacks; tests must assert final
  Bonsplit, store, terminal runtime, and route-context state.
- Composer UI work could accidentally conflate UI focus with delivery target.

## Acceptance Criteria

- There is one explicit coordinator for transient focus restoration.
- Palette and right-sidebar restoration use the same path.
- Route context is synthesized from one focus-owner classification path.
- Product pane focus remains in `WorkspaceTabStore`.
- Composer target policy remains last-terminal-like.
- Native text input and IME protections are preserved.
- Diagnostics can show when visual focus, product focus, and first responder
  diverge.
