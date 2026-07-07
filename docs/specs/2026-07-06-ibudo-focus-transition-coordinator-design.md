# Ibudo Focus Transition Coordinator Design

Date: 2026-07-06

## Purpose

Define one app-owned coordination layer for singular keyboard focus transitions
per window.

Ibudo currently has several correct local focus mechanisms that can disagree:

- Bonsplit visual pane focus.
- `WorkspaceTabStore` pane focus state.
- `TerminalRuntimeRegistry` terminal first-responder focus.
- AppKit `NSWindow.firstResponder`.
- Command palette transient focus.
- Future composer/native-input focus.
- Shortcut route ownership.

The focus coordinator makes these transitions explicit and removes the current
ambiguity between keyboard focus, selected/current pane, and command delivery
target. It does not replace pane selection state, shortcut routing, or composer
target resolution.

The hard product rule is:

```text
One window has at most one keyboard focus owner.
```

Ibudo cannot pretend that a pane remains focused after an input takes keyboard
focus. The red pane bar means focus. If any other surface owns keyboard focus,
the red bar must disappear.

## Decision

Add a window-scoped `FocusTransitionCoordinator`.

The coordinator owns focus transitions, singular focus-owner classification,
captured restore targets, and route-context synthesis. It does not own persisted
pane selection or command delivery policy.

`WorkspaceTabStore` and `PaneFocusReducer` remain the durable source of the
workspace tab's selected/current pane. `ShortcutRouter` remains the pure shortcut
decision engine. Composer target resolution continues to use the last valid
terminal-like pane, not AppKit first responder.

Pane visual focus, including the red bar, must derive only from actual keyboard
focus ownership. A selected/current pane may remain the command target while an
input, palette, composer, modal, or future surface owns keyboard focus, but it
must not visually claim focus.

Names containing "focus" must mean keyboard ownership unless they are stable
external action IDs, legacy decode-only payload keys, or trace fields explicitly
documented as pane keyboard-owner facts. Selected/current pane and command
delivery target paths must use explicit selected or delivery vocabulary.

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
  hierarchy, not durable product state.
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

Bonsplit visual focus, legacy workspace-tab focus state, and terminal runtime
focus are kept aligned by callbacks and actions, not by one transition boundary.

Composer targeting already intentionally distinguishes UI focus from delivery
target. The coordinator must preserve that distinction.

The underlying problem is generic. Any present or future native input, composer,
palette, modal, inspector, sidebar, or pane surface can claim keyboard focus. A
pane being selected, current, or command-addressable must not keep pane-focused
route state true and must not keep pane visual focus visible.

## Terminology

`FocusTransitionCoordinator`
: Window-scoped object that coordinates focus changes and classifies the current
focus owner.

`FocusOwner`
: The singular current keyboard focus owner in one window.

`FocusSnapshot`
: A restorable capture of keyboard focus owner plus relevant action and delivery
context.

`Keyboard focus`
: The surface that receives keyboard input now. It is platform-backed by AppKit
first responder when possible, or by an explicit app-owned focus claim for
surfaces that need abstraction.

`Pane visual focus`
: The red pane bar. It is visible only when the singular focus owner is
`.pane(contentID)`. It is not derived from selected/current pane or delivery
target.

`Selected/current pane`
: Durable workspace-tab pane state used for pane navigation, default command
targets, and workspace context. Existing `WorkspaceTabStore` focus naming may
represent this concept during migration.

`Platform focus`
: AppKit first responder/key-window state.

`Delivery target`
: Surface that receives a command payload. It may differ from UI focus, as with
the composer targeting the last valid terminal-like pane.

`Action target`
: Surface selected by command context for an operation. It may be the
selected/current pane even when another surface owns keyboard focus.

## Ownership Model

Focus ownership is window-scoped and singular. At any moment, classification
must produce one result for a focus-capable window, with at most one active
keyboard owner:

- a pane owns keyboard focus, or
- a non-pane surface owns keyboard focus, or
- no Ibudo focus owner is active.

A selected/current pane is not a fallback focus owner. If AppKit first responder
is a sidebar search field, palette search field, composer input, modal control,
or other native text input, pane focus is absent even if the selected pane is a
terminal.

Initial owner model:

```swift
enum FocusOwner: Equatable {
  case pane(PaneContentID)
  case commandPalette
  case composer
  case modal(String)
  case nativeTextInput
  case surface(String)
  case appKit
  case none
}
```

Initial restorable snapshot:

```swift
enum DeliveryTargetSnapshot: Equatable {
  case pane(PaneContentID)
  case lastTerminalLikePane(PaneContentID)
  case surface(String)
  case none
}

struct FocusSnapshot: Equatable {
  var owner: FocusOwner
  var actionContext: ActionContextSnapshot
  var deliveryTarget: DeliveryTargetSnapshot
  var focusedWindowID: String?
}
```

The snapshot can carry more platform metadata later, such as a weak responder
anchor. Do not persist it.

`ActionContextSnapshot` remains useful, but pane facts must stay explicit:
`keyboardOwnerPane` records the actual pane keyboard owner, `selectedPane`
records the selected/current pane, and `deliveryTargetPane` records the command
delivery target. None of these facts should be inferred from another axis by the
snapshot initializer.

## Coordinator Contract

The coordinator should expose a narrow API:

```swift
@MainActor
final class FocusTransitionCoordinator {
  func captureCurrentFocus(window: NSWindow?) -> FocusSnapshot
  func restore(_ snapshot: FocusSnapshot, reason: FocusTransitionReason)
  func currentFocusOwner(window: NSWindow?) -> FocusOwner
  func focusPane(
    _ paneID: PaneContentID,
    context: ActionContextSnapshot,
    reason: FocusTransitionReason
  )
  func routeContext(for event: NSEvent) -> ShortcutRouteContext
}
```

`focusPane` means "make this pane the keyboard focus owner." Paths that only
change selection/current pane should use a differently named command or be
renamed during migration.

`routeContext(for:)` must synthesize focus from the singular focus owner:

- `nativeInputActive` is true when a non-pane native input owns keyboard focus.
- Marked text can still force input-protection regardless of focus owner.
- `terminalFocused` is true only when the focus owner is a terminal-like pane.
- `terminalFocused` is false when a terminal-like pane is selected but another
  surface owns keyboard focus.
- command/action targets remain available as separate context.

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
  case nativeInputFocused
  case surfaceFocused
}
```

## Required Invariants

- There is one coordinator per focus-capable window.
- There is at most one keyboard focus owner per focus-capable window.
- Pane visual focus/red bar is visible only when the focus owner is that pane.
- If a native input, palette, composer, modal, sidebar, or future surface owns
  keyboard focus, no pane may visually claim focus.
- Selected/current pane and delivery target may outlive pane keyboard focus, but
  they must be named and rendered as non-focus concepts.
- While the command palette is open, palette input owns platform focus.
- Closing the palette restores the captured owner when still valid.
- Palette restore must not call terminal runtime focus directly.
- Pane focus must flow through the existing pane focus path before terminal
  runtime focus is applied.
- `WorkspaceTabStore` remains the source of selected/current pane state unless a
  later migration renames or splits its focus fields.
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
2. Select/current through Bonsplit app-shell surface as needed.
3. Mutate `WorkspaceTabStore` via the existing reducer.
4. Claim keyboard focus owner as `.pane(paneID)`.
5. If terminal-like, focus terminal runtime.
6. Render pane visual focus/red bar only for that pane.
7. Emit diagnostics containing selected/current pane, focus owner, terminal
   runtime focus, and platform focus.

Paths that only need to change the current pane for command targeting must not
use this flow unless they also intend to move keyboard focus.

### Non-Pane Surface Focus

1. Surface requests keyboard focus through AppKit or a registered focus anchor.
2. Coordinator classifies the owner as the specific non-pane surface.
3. Any existing pane visual focus/red bar is cleared.
4. Selected/current pane and delivery target remain available as context.
5. Route context reports the non-pane focus owner, not terminal focus derived
   from the selected pane.

This flow is not terminal-specific and must work the same way for future panes,
sidebars, inspectors, composer inputs, and native controls.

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

When native text input owns keyboard focus, pane visual focus is absent. The
selected/current pane may remain the action target, but `terminalFocused` and
pane red bar state must be false unless the text input belongs to the focused
pane's own keyboard surface.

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
- Derive keyboard focus from selected/current pane alone.
- Derive pane visual focus/red bar from action target or delivery target.
- Infer composer delivery target from first responder.
- Persist focus snapshots.
- Bypass IME/marked-text guards.
- Store long-lived strong `NSWindow` or `NSResponder` references without a
  narrow lifecycle reason.

Rendering code must consume the singular focus owner for focused visual state.
It may consume selected/current pane for selection affordances only if those
affordances are visually distinct from the red focus bar.

## Migration Plan

### Phase 1: Diagnostics

Add read-only tracing around current focus transitions:

- transition reason
- key window number
- first responder class
- selected/current pane ID
- legacy focused pane ID fields
- terminal runtime focused pane ID when available
- route owner flags
- marked-text state

This phase should prove the divergence before changing behavior.

### Phase 2: Coordinator Skeleton

Add `FocusTransitionCoordinator` with:

- `captureCurrentFocus`
- `restore`
- `currentFocusOwner`
- `focusPane`
- `routeContext`

Initially delegate to existing mechanisms. Keep behavior mostly unchanged.

### Phase 3: Singular Focus Semantics And Pane Anchors

Make the coordinator's owner classification the source of truth for keyboard
focus, pane red-bar presentation, and route focus flags.

Phase 3 establishes these invariants:

- A focus-capable window has one current focus owner.
- A pane may render the red focus bar only when that pane is the current focus
  owner.
- When AppKit first responder is a native input or other non-pane owner, every
  pane red bar is cleared.
- `terminalFocused` is true only when the current focus owner is a terminal-like
  pane.
- Selected/current pane and command delivery target remain intact as separate
  context; they do not imply keyboard focus.
- Route-context focus booleans are synthesized from the coordinator owner, not
  from selected/current pane state.
- Every non-pane owner passes through the same generic classification path; the
  model is not built around snippets, terminals, or any one sidebar.
- Bonsplit pane focus presentation is fed explicitly from keyboard focus state,
  not inferred from pane selection.
- Non-terminal panes that have no intrinsic text responder still get a real
  responder anchor before requesting focus, so clicking a file/preview pane body
  can make that pane the true focus owner.
- Terminal panes continue to use terminal runtime focus after pane focus has
  been claimed; terminal focus must not bypass pane ownership.
- Pane-kind metadata must be available at the focus boundary so terminal panes
  and non-terminal panes choose the correct anchor path.

Phase 3 also codifies that a pane body, pane handle, native input, palette,
composer, or future tool surface cannot "pretend" to have focus. If it presents
focus, it must be the coordinator's current owner.

### Phase 4: Restore Closure And Stale Owner Hardening

Harden command-palette and right-sidebar close restore now that visual focus is
coordinator-owned.

Phase 4 should not reintroduce direct terminal focus or selected-pane-derived
red bars. It should close the remaining restore gaps:

- Capture the owner that existed before the transient surface opened.
- Restore through the coordinator for pane, terminal-like pane, native input,
  and registered non-pane owners.
- Route terminal-like restore through pane focus first, then terminal runtime.
- Restore non-terminal panes through their responder anchor.
- Restore native-input or tool-surface owners only when a valid registered
  anchor still exists.
- If a captured native input or tool-surface owner is stale, fall back to the
  last legitimate pane target in this order: explicit delivery target, selected
  pane, compatibility focused-pane fact when it still denotes a valid pane, then
  last terminal-like pane.
- If no valid owner or fallback exists, no-op with diagnostics instead of
  manufacturing focus.
- Keep command-palette close and right-sidebar close on the same restore
  semantics.
- Scope focus-presentation updates to the affected tab/window so delayed restore
  work cannot clear or reapply red bars in the wrong context.

### Phase 5: Context Naming And Target Audit

Audit the APIs and route fields that still contain overloaded "focus" language.

Phase 5 starts after route focus booleans are already coordinator-derived. Its
job is to remove ambiguity from the remaining contracts:

- Classify each use of `WorkspaceTabFocusState.focusedPaneContentID`,
  `ActionContextSnapshot.focusedPane`, `pane.focus.*`, renderer focused-pane
  inputs, and route fields such as `terminalFocused`.
- Keep fields that mean keyboard focus tied to `FocusOwner`.
- Rename, split, or document fields that actually mean selected/current pane,
  action target, delivery target, or last terminal-like target.
- Preserve compatibility wrappers only when needed by the existing router, and
  make their source explicit.
- Keep `input.send_key` active-owner based; it must not silently redirect to the
  last terminal-like target when another owner has focus.
- Keep command delivery facts available for commands that intentionally target a
  selected pane while keyboard focus is elsewhere.

Each remaining use must be classified as keyboard focus, selected/current pane,
action target, delivery target, restore target, or historical fallback.

Phase 5 vocabulary after Phase 6 cleanup:

| Name | Classification | Phase 5 decision |
| --- | --- | --- |
| `FocusTransitionOwner` | keyboard focus owner | Canonical route/trace owner vocabulary. |
| `ActionContextSnapshot.focusedPane` | removed compatibility alias | Removed in Phase 6. Use `keyboardOwnerPane`, `selectedOrCurrentPane`, or `commandDeliveryTargetPane` according to purpose. |
| `ActionContextSnapshot.compatibilityFocusedPane` | removed compatibility alias | Removed in Phase 6. |
| `ActionContextSnapshot.keyboardOwnerPane` | pane keyboard focus owner | Explicit pane identity only when a pane owns keyboard focus; nil for native input, palette, composer, modal, and no owner. |
| `ActionContextSnapshot.selectedPane` / `selectedOrCurrentPane` | selected/current pane | Current workspace-tab pane fact for pane operations and active action contexts. |
| `ActionContextSnapshot.deliveryTargetPane` / `commandDeliveryTargetPane` | command delivery target | Command payload target; may remain populated while native input, palette, composer, modal, or no owner has keyboard focus. |
| `ActionContextSnapshot.lastTerminalLikePane` | historical last-terminal-like target | Fallback for composer, tmux/nvim context, and restore paths that intentionally target the last terminal-like pane. |
| `WorkspaceTabFocusState.focusedPaneContentID` | removed compatibility storage | Removed from internal model code in Phase 6. Decode-only legacy session payload keys may still accept this spelling at persistence boundaries. |
| `WorkspaceTabFocusState.selectedPaneContentID` | selected/current pane | Stored pane-runtime vocabulary for durable current pane state until Phase 7 rewires entrypoints. |
| `ShortcutRouteContext.terminalFocused` | keyboard focus owner route flag | True only when the active owner is a terminal-like pane. |
| `ShortcutRouteContext.nativeTextInputFocused` | keyboard focus owner route flag | True only when native text input owns keyboard focus. |
| `pane.focused.*` trace fields | pane keyboard focus owner | Emitted only for active/restored pane or terminal owners; null for palette, native input, composer, modal, and no owner. |
| `pane.selected.*` trace fields | selected/current pane | Selected/current pane fact, independent from keyboard owner. |
| `pane.delivery_target.*` trace fields | command delivery target | Delivery target fact, independent from keyboard owner. |
| `PaneContentRenderRequest.isFocused` | removed compatibility render input | Removed in Phase 6. |
| `PaneContentRenderRequest.isKeyboardFocused` | pane keyboard focus presentation | Renderer input for focused rendering/red-bar presentation. |
| `pane.focus`, `pane.focus_in_slot`, adjacent pane focus action IDs | action payload target and stable action IDs | Names remain stable for user shortcuts and local-control envelopes; Phase 7 owns entrypoint rewiring. |
| `input.send_key` focused-pane reads | keyboard focus owner | Intentionally active-owner based; it must not fall back to selected or last terminal-like panes. |

Phase 6 removed compatibility focus vocabulary from internal action-context,
workspace-tab, persistence encoding, and renderer contracts. Remaining
`focused*` production hits are limited to stable action IDs, pane keyboard-owner
trace fields, decode-only legacy payload keys, true terminal runtime focus
state, or Phase 7 pane-focus entrypoints.

### Phase 6: Remove Compatibility Focus Vocabulary

Remove the compatibility focus vocabulary before rewiring the remaining focus
entrypoints. The goal is a stable contract where every remaining "focus" name
means real keyboard ownership, and every selected/current or delivery-target
name says so directly.

This phase covers:

- Remove `ActionContextSnapshot.focusedPane` as an internal semantic field.
- Remove `ActionContextSnapshot.compatibilityFocusedPane`.
- Keep explicit action-context facts only:
  - `selectedPane` / `selectedOrCurrentPane`
  - `deliveryTargetPane` / `commandDeliveryTargetPane`
  - `lastTerminalLikePane`
  - an explicit pane keyboard-owner fact only if a caller truly needs that pane
    identity outside route context.
- Rename `WorkspaceTabFocusState.focusedPaneContentID` to
  `selectedPaneContentID`, including persistence payloads and restore planners
  if those fields are not intentionally external compatibility contracts.
- Remove `PaneContentRenderRequest.isFocused`; keep `isKeyboardFocused`.
- Rename internal variables, traces, diagnostics, and tests that still use
  "focused" when they mean selected/current pane, delivery target, or fallback.
- Keep real focus names only where they are accurate:
  - `FocusTransitionOwner`
  - `ShortcutRouteContext.paneKeyboardFocused`
  - `ShortcutRouteContext.terminalFocused`
  - `pane.focused.*` trace fields, because they mean actual pane keyboard owner.
- Preserve user-facing action IDs and local-control envelope names only when
  changing them would break external contracts. Any retained external legacy
  name must terminate at an adapter that maps into the explicit internal model.

The outcome should be that Phase 7 rewiring work cannot accidentally call a
compatibility focus field. Rewiring should target explicit selected/current,
delivery-target, and keyboard-owner facts from the start.

### Phase 7: Remaining Pane Focus Entrypoints

Move any remaining direct pane-focus entrypoints through coordinator-owned
commands while preserving existing store and Bonsplit behavior.

This phase covers:

- `pane.focus`
- `pane.focus_in_slot`
- adjacent focus movement
- Bonsplit user-focus callbacks
- pane creation, removal, and replacement flows that currently write selected
  pane or focused pane state directly
- any direct terminal runtime focus calls that are not preceded by coordinator
  pane ownership

The outcome should be that pane selection, operation target, Bonsplit
presentation, AppKit first responder, terminal runtime focus, route context, and
diagnostics are all updated from the same coordinator path.

### Phase 8: Future Focus Surface Registration

Register composer UI and any future focus-capable surfaces with the coordinator.

Every new focus-capable surface must define:

- stable owner identity
- focus claim path
- optional restore anchor
- route policy while it owns focus
- delivery-target policy when it sends commands elsewhere
- diagnostics attributes that identify the owner without relying on AppKit
  private field-editor class names

Composer UI focus must not change composer delivery target policy. Other future
surfaces, such as browser address fields, inspector inputs, sidebar tools, and
embedded editors, follow the same rule: if the surface owns keyboard focus, no
pane may render the focus bar; if it cannot own keyboard focus, it must use a
non-focus affordance.

## Testing

Focused tests should cover:

- Snippets sidebar filter input owns AppKit first responder and no pane renders
  the red focus bar.
- Native text inputs outside snippets use the same generic non-pane focus path.
- A selected terminal pane does not make `terminalFocused` true while another
  surface owns keyboard focus.
- A selected/action pane remains available for commands while pane keyboard
  focus is false.
- Clicking a non-terminal pane body claims a real responder anchor and keeps the
  pane red bar stable.
- Clicking a non-terminal pane handle and body converge on the same focus owner.
- Generic non-pane focus owners clear pane visual focus, not only snippets
  filter or terminal cases.
- Palette opens from terminal pane and restores the same terminal pane.
- Palette opens from non-terminal pane and restores that pane.
- Palette opens from composer/native input and restores the captured owner only
  when still valid.
- Palette or sidebar close falls back to the last legitimate pane target when a
  captured native input or tool-surface owner is stale.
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
- Text-only or preview panes can lack an intrinsic first responder; they need a
  pane-level anchor or they cannot legitimately own focus.
- Programmatic Bonsplit focus can suppress callbacks; tests must assert final
  Bonsplit, store, focus owner, terminal runtime, and route-context state.
- Composer UI work could accidentally conflate UI focus with delivery target.
- Existing API names that include "focus" may hide selected/current pane or
  target semantics. Renaming too early risks churn; not renaming risks more false
  focus behavior.
- Clearing pane red bars when a non-pane surface owns focus may expose places
  that used the red bar as a generic "current pane" affordance.
- Restore fallback can focus the wrong pane if captured owner, selected pane,
  delivery target, and historical owner are not recorded with tab/window scope.

## Acceptance Criteria

- There is one explicit coordinator for transient focus restoration.
- There is at most one keyboard focus owner per focus-capable window.
- Pane red bar is rendered only for the pane that owns keyboard focus.
- Non-terminal panes without text input can still become the real focus owner
  through a pane-level responder anchor.
- When a native input or other non-pane surface owns keyboard focus, no pane
  visually claims focus.
- Selected/current pane and delivery target survive as separate concepts from
  keyboard focus.
- `terminalFocused` is not derived from selected/current pane alone.
- Palette and right-sidebar restoration use the same coordinator path and do not
  bypass pane ownership.
- Route context is synthesized from one focus-owner classification path.
- Selected/current pane state remains in `WorkspaceTabStore` unless explicitly
  renamed or split.
- Composer target policy remains last-terminal-like.
- Native text input and IME protections are preserved.
- Diagnostics can show when visual focus, selected/current pane, delivery
  target, and first responder diverge.
