# Ibudo Focus Transition Coordinator Phase 2 Implementation Plan

## Goal

Introduce the first behavior-owning `FocusTransitionCoordinator` slice.

Phase 2 moves command-palette focus capture and restoration out of ad hoc palette/runtime closures and into a single coordinator-owned path. After this phase, the palette must no longer restore focus by calling terminal runtime directly. It must restore the captured owner through the coordinator, which then chooses the correct platform or product focus path.

## Phase 1 Evidence

Fresh runtime trace evidence from `/Users/asyl/Library/Logs/IbudoDebug/runtime.trace.ndjson` shows:

- Product focus, AppKit first responder, and terminal runtime focus can diverge.
- `2026-07-06T21:37:49.058Z`: palette restore captured product pane `pane-10`, while terminal runtime still reported `pane-8`.
- `2026-07-06T21:37:53.014Z` and `2026-07-06T21:37:54.281Z`: palette open, product focus reported terminal `pane-8`, AppKit first responder was `NSTextView`, and the trace recorded `focus_route_platform_disagreement`.
- Phase 1 currently emits `focus_palette_restore_direct_terminal`; Phase 2 must eliminate this as a normal palette close path.

## Scope

Phase 2 includes:

- Add a coordinator-owned focus snapshot and restore path.
- Route command-palette open/close/action-complete restoration through the coordinator.
- Preserve route-context behavior while moving ownership classification toward the coordinator.
- Support terminal pane, non-terminal pane, composer/native text input, modal, and none/unknown ownership classifications.
- Preserve Phase 1 diagnostics and add restore-applied evidence.

Phase 2 excludes:

- Replacing `WorkspaceTabStore` as durable product pane focus.
- Changing `input.send_key` target policy.
- Rewriting `ShortcutRouter`.
- Persisting focus snapshots across launches.
- Migrating every terminal-runtime observed-focus callback.
- Broad cleanup of unrelated focus-adjacent code.

## Constraints

- Do not commit unless explicitly requested.
- Keep changes small and reversible.
- Do not log user text, command text, file contents, query text, or arbitrary paths.
- Do not restore stale AppKit responders across windows.
- Do not treat `lastTerminalLikePane` as UI focus.
- Do not bypass IME/native text guards.
- Xcode commands must use `-enableCodeCoverage NO` and the shared DerivedData path from `justfile`.
- Use `just focused-test ...` for Xcode selectors.
- Pure module tests live under `SwiftPMTests/...`; AppKit/runtime-hosted tests stay in Xcode targets.
- If adding Xcode source files, update `project.yml` and run `just generate`.

## Repo Reconciliation

Current relevant facts:

- `CommandPaletteController` records capture/restore diagnostics and receives a `restoreFocus` closure.
- `CommandPaletteSearchField` performs the low-level AppKit `makeFirstResponder` request and now records actual `NSTextView` first responder evidence.
- `AppShellRouteContextProvider` derives `ShortcutRouteContext` and emits route-context diagnostics.
- `RuntimeLaunchBootstrap` currently wraps palette restore and records `focus_palette_restore_direct_terminal` before calling terminal runtime restoration.
- `TerminalRuntimeRegistry` now exposes `focusedPaneID`.
- `AppShellView` right-sidebar close already restores by dispatching `pane.focus`.
- No production `FocusTransitionCoordinator`, `FocusSnapshot`, or `FocusTransitionReason` exists yet.

## File / Ownership Map

- Create: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
  Owns capture, owner classification, restore decision, and restore trace emission.
- Create or modify: `IbudoAppShell/Focus/FocusSnapshot.swift`
  Owns transient snapshot data. Keep this in AppShell unless a pure subset is needed elsewhere.
- Modify: `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`
  Delegates owner classification and route diagnostics to the coordinator path without changing router semantics.
- Modify: `IbudoAppShell/CommandPalette/CommandPaletteController.swift`
  Stores a coordinator-owned focus snapshot while open and requests coordinator restore on close/action completion.
- Modify: `IbudoAppShell/CommandPalette/CommandPaletteSearchField.swift`
  Keeps low-level AppKit focus execution, but reports request results through coordinator-owned diagnostics instead of owning semantic focus.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Wires coordinator dependencies and removes normal palette direct-terminal restore.
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
  Routes right-sidebar restore through the coordinator or through a coordinator-owned pane-focus helper.
- Modify: `IbudoAppShell/Windowing/MainWindowView.swift`, `Ibudo/IbudoApp.swift`, `Ibudo/NativeWorkspaceTabWindowFactory.swift`
  Pass coordinator instances through existing window/app-shell construction seams.
- Test: `IbudoTests/FocusTransitionCoordinatorTests.swift`
  Covers coordinator capture/restore decisions and stale-window safety.
- Test: existing command palette, route context, and runtime bootstrap tests.
- Generated/config: `project.yml`
  Add new Xcode test/source files when needed.

## Coordinator Contract

Preferred shape; adapt names to existing conventions if needed:

```swift
@MainActor
final class FocusTransitionCoordinator {
  func captureCurrentFocus(
    window: NSWindow?,
    actionContext: ActionContextSnapshot,
    reason: FocusTransitionReason
  ) -> FocusSnapshot

  func restore(
    _ snapshot: FocusSnapshot,
    reason: FocusTransitionReason
  )

  func focusPane(
    _ paneID: PaneContentID,
    context: ActionContextSnapshot,
    reason: FocusTransitionReason
  )

  func routeContext(for event: NSEvent) -> ShortcutRouteContext
}
```

Snapshot requirements:

- Window identity.
- Captured owner.
- Product focused pane id/kind.
- Last terminal-like pane id for diagnostics only.
- Terminal runtime focused pane id when known.
- Weak AppKit first-responder target when the captured owner is native text input or composer-backed input.
- First-responder class and text-input/marked-text facts for diagnostics.
- Modal state.

Do not persist snapshots. Do not retain native responders strongly.

## Invariants

- Palette owns platform focus while open.
- Palette restore always goes through `FocusTransitionCoordinator.restore`.
- Coordinator restores pane ownership by dispatching the existing `pane.focus` path.
- Terminal runtime direct focus is not a palette restore dependency.
- Native text input restore uses `NSWindow.makeFirstResponder` only when the captured responder is still valid for the same window.
- Composer restore must use a composer-owned focus hook if one exists. If no such hook exists, replan instead of faking composer restore through terminal focus.
- Route context booleans remain backward compatible for `ShortcutRouter`.
- `terminal_runtime.focused_pane.id` is treated as optional evidence, not guaranteed state.

## Tasks

## Phase 2.1 Reconciliation

- Native `NSTextField` restore now needs to capture the durable owning control
  when AppKit reports the transient field editor as first responder.
- Production composer restore is deferred. `FocusTransitionCoordinator` still
  supports the injected `requestComposerFocus` hook, but the current app-shell
  composer drawer has no focusable input or production focus requester to wire.

### Task 1: Add Focus Coordinator Tests First

**Goal:** Capture current expected Phase 2 behavior before production wiring.

**Files / Ownership:**

- Create: `IbudoTests/FocusTransitionCoordinatorTests.swift`
- Modify: `project.yml` if the new test file is added to an Xcode target.

**Contract Delta:**

- Add tests proving:
  - Capturing from a terminal pane produces terminal/pane ownership.
  - Capturing from a non-terminal pane produces pane ownership, not terminal ownership.
  - Capturing while AppKit first responder is native text input records native platform ownership even when product focus still points at a pane.
  - Restore for pane ownership dispatches `pane.focus`.
  - Restore for valid native first responder calls `makeFirstResponder` on the original window.
  - Restore refuses a responder from a different/stale window and records a failed/skipped restore.
  - Palette close does not call direct terminal restore.

**Required Evidence:**

- Initial focused selector should fail before coordinator implementation.
- Passing focused selector after implementation:

```sh
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
```

**Replan If:**

- Coordinator tests require the app host. Move them to `IbudoComponentTests` and document why.

### Task 2: Implement Coordinator Skeleton and Snapshot Model

**Goal:** Add coordinator and snapshot types without changing runtime behavior yet.

**Files / Ownership:**

- Create: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
- Create or modify: `IbudoAppShell/Focus/FocusSnapshot.swift`
- Modify: `project.yml`

**Contract Delta:**

- Add owner classification for:
  - `command_palette`
  - `composer`
  - `native_text_input`
  - `terminal`
  - `pane`
  - `modal`
  - `none`
- Add restore decision logic behind injected dependencies.
- Add trace emission for:
  - `focus.transition.capture`
  - `focus.transition.restore_requested`
  - `focus.transition.restore_applied`
  - `focus.transition.divergence_detected`

**Implementation Guidance:**

- Keep the coordinator `@MainActor`.
- Keep AppKit responder references weak.
- Prefer injected closures for pane focus, composer focus, terminal runtime focused pane lookup, and trace recording.
- Keep low-level `makeFirstResponder` execution isolated and testable through a tracking `NSWindow`.

**Do Not Change:**

- `ShortcutRouter` routing order.
- `WorkspaceTabStore` selected pane semantics.
- `input.send_key`.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
```

### Task 3: Route Palette Capture and Restore Through Coordinator

**Goal:** The command palette no longer owns focus restoration policy.

**Files / Ownership:**

- Modify: `IbudoAppShell/CommandPalette/CommandPaletteController.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `IbudoTests/CommandPaletteControllerTests.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapTests+CommandPalette.swift`

**Contract Delta:**

- On open, palette asks coordinator to capture focus before search-field focus is requested.
- On close/action-complete/cancelled confirmation, palette asks coordinator to restore the captured snapshot.
- Remove the normal `restoreFocus: terminalRuntimeRegistry.restoreCommandPaletteFocus` palette path.
- Existing command dispatch behavior and usage recording stay unchanged.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteControllerTests/testOpenAndCloseRecordFocusCaptureAndRestoreSpans
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testCommandPaletteFocusDiagnosticsUseRuntimeTraceRecorder
```

Add or update tests so they assert:

- Palette close calls coordinator restore.
- Direct terminal restore is not called.
- Restore dispatches `pane.focus` for captured pane ownership.

**Replan If:**

- `CommandPaletteController` cannot receive a coordinator without making tests depend on runtime bootstrap.

### Task 4: Move Route Ownership Classification Behind Coordinator

**Goal:** Route context keeps its current public shape, but owner classification and divergence detection come from one coordinator path.

**Files / Ownership:**

- Modify: `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift`

**Contract Delta:**

- Preserve existing `ShortcutRouteContext` fields.
- Preserve IME/marked-text behavior.
- Continue detecting `focus_route_platform_disagreement` when product focus and platform first responder disagree.
- Remove duplicated owner-classification logic from route context provider when practical.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests/testRouteContextDiagnosticsRecordNativeInputOwnershipFacts
```

Add/update a test that reproduces product terminal focus plus native `NSTextInputClient` first responder and expects `focus_route_platform_disagreement`.

**Do Not Change:**

- Shortcut matching precedence.
- Modal handling semantics.

### Task 5: Make Pane Restore Coordinator-Owned

**Goal:** Any transient UI surface that restores a pane uses one coordinator-owned pane focus path.

**Files / Ownership:**

- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
- Modify: `IbudoAppShell/Windowing/MainWindowView.swift`
- Modify: existing sidebar restore tests or add focused coverage if needed.

**Contract Delta:**

- Right-sidebar restore continues to dispatch `pane.focus`, but through coordinator-owned restore/focus-pane helper.
- Command-palette restore and right-sidebar restore share the same pane restoration invariant.

**Required Evidence:**

- Focused test proving right-sidebar close still dispatches `pane.focus`.
- Source scan:

```sh
rg -n "restoreCommandPaletteFocus|focus_palette_restore_direct_terminal" Ibudo IbudoAppShell IbudoTerminalRuntime IbudoTests
```

Expected: no normal production palette restore path uses either name. Test fixtures may mention the old diagnostic only when asserting it is absent.

### Task 6: Composer and Native Input Restore

**Goal:** Coordinator does not collapse composer/native input ownership into terminal focus.

**Files / Ownership:**

- Discovery: composer focus state and existing composer focus hooks.
- Modify: coordinator files and the smallest composer/app-shell seam required.
- Test: coordinator/native input restore tests; composer restore test if an existing hook is available.

**Contract Delta:**

- Native text input restore uses the captured weak first responder only when it is still attached to the captured window.
- Composer restore uses a composer-specific focus request hook.
- If composer has no existing focus hook, add a minimal hook owned by the composer/app-shell boundary.
- If a minimal hook cannot be added without broad composer rewrites, stop and replan.

**Required Evidence:**

- Focused native input restore test passes.
- Composer restore test passes or the replan condition is documented with exact missing seam.

**Replan Outcome:**

- Native text input restore is implemented in Phase 2.
- Composer restore remains a modeled coordinator path only. Production does not wire `requestComposerFocus` because the current composer drawer is placeholder chrome with no focusable text input, no `@FocusState`, and no composer-owned focus request hook.
- Do not treat this as a runtime-complete composer restore until a follow-up adds a real composer input seam, exposes composer focus state/request from the composer/app-shell boundary, wires `RuntimeLaunchBootstrap` to `requestComposerFocus`, and adds runtime/component evidence for palette close restoring composer focus.

**Do Not Change:**

- Composer target policy from architecture decision 17.
- Last-terminal-like retarget rules.

### Task 7: Runtime Evidence Pass

**Goal:** Verify real behavior, not just tests.

**Manual Scenario:**

1. Start IbudoDebug.
2. Focus a terminal pane, open palette, close palette.
3. Focus a different terminal pane, open palette, close palette.
4. Focus a non-terminal pane if available, open palette, close palette.
5. Focus composer/native input if available, open palette, close palette.

**Required Trace Evidence:**

Query:

```sh
jq -r 'select(.name | startswith("focus.transition.")) | [.startedAt, .name, .attributes["focus.reason"], .attributes["diagnostic.code"], .attributes["focus.owner.current"], .attributes["focus.owner.captured"], .attributes["focus.owner.restored"], .attributes["pane.focused.id"], .attributes["pane.focused.kind"], .attributes["terminal_runtime.focused_pane.id"], .attributes["appkit.first_responder.class"], .attributes["route.command_palette_open"], .attributes["route.native_text_input_focused"], .attributes["route.terminal_focused"]] | @tsv' ~/Library/Logs/IbudoDebug/runtime.trace.ndjson
```

Expected evidence:

- Palette open emits capture with the real captured owner.
- Palette close emits restore requested and restore applied.
- Fresh palette close does not emit `focus_palette_restore_direct_terminal`.
- Route divergence is still emitted when AppKit and product focus disagree.
- After restore, route context returns to the captured owner when the target is still valid.

## Final Verification

Run the smallest complete set:

```sh
swift test --filter FocusTransitionTraceRecorderSwiftPMTests
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteControllerTests/testOpenAndCloseRecordFocusCaptureAndRestoreSpans
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteOverlayTests/testSearchFieldRecordsAcceptedAndRejectedFirstResponderRequests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests/testRouteContextDiagnosticsRecordNativeInputOwnershipFacts
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testCommandPaletteFocusDiagnosticsUseRuntimeTraceRecorder
git diff --check
```

Run source scans:

```sh
rg -n "restoreCommandPaletteFocus|focus_palette_restore_direct_terminal" Ibudo IbudoAppShell IbudoTerminalRuntime IbudoTests
rg -n "FocusTransitionCoordinator|FocusSnapshot|FocusTransitionReason" Ibudo IbudoAppShell IbudoCommands IbudoPaneRuntime IbudoTerminalRuntime IbudoDiagnostics IbudoTests SwiftPMTests
```

Acceptance:

- Coordinator types exist in production.
- Palette restore goes through coordinator.
- No normal production palette close path records or calls direct terminal restore.
- Tests pass with nonzero selected test counts.
- Runtime trace proves restore requested/applied for palette close.
- Runtime trace proves route divergence detection still works.
- Composer restore is explicitly deferred until the composer has a real focusable input seam.
