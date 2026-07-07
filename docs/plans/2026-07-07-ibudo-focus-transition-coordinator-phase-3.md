# Ibudo Focus Transition Coordinator Phase 3: Separate Focus From Selection And Delivery Target Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Make Ibudo represent one real keyboard focus owner per window while preserving pane selection and command delivery targets.

**Architecture:** Phase 3 separates three concepts that are currently conflated: keyboard focus owner, selected/action pane, and delivery target. The focus coordinator becomes the singular source for route ownership and pane focus visuals; existing pane-selection state remains available for actions that need a target even when a native input or future surface owns keyboard focus.

**Tech Stack:** Swift 6, AppKit, SwiftUI, XCTest, SwiftPM tests, XcodeGen, Bonsplit, IbudoAppShell, IbudoCommands, IbudoPaneRuntime, IbudoDiagnostics, Ibudo runtime, `just`.

**Source Spec:** `docs/specs/2026-07-06-ibudo-focus-transition-coordinator-design.md`

---

## Hard Invariant

- Only one thing can have keyboard focus per window.
- If an input, palette, composer, modal, or future focus-owning surface owns keyboard focus, no pane may visually claim focus.
- In Ibudo, the red bar means focus. It must render only for the pane that owns keyboard focus.
- Pane selection and command delivery targets may remain available, but they must not use focus styling or focus terminology unless that pane owns keyboard focus.
- This must be generic across all pane kinds and future focus-owning surfaces. Do not add a snippets-specific or terminal-specific exception.

## Local Command Policy

- Do not commit unless the user explicitly asks.
- Do not edit the source spec.
- Use focused verification only unless a focused check cannot prove the behavior.
- Use `just focused-test IbudoUnitTests IbudoUnitTests/TestClassName` style commands for Xcode tests. The recipe already sets `-enableCodeCoverage NO`, the shared DerivedData path, and serial test flags.
- Use SwiftPM focused filters for pure module tests when those are the narrowest check.
- If adding, moving, or deleting Xcode source/test files, update `project.yml` and run `just generate`.
- Do not leave large build/test artifacts in `/private/tmp`.

## Repo Reconciliation

- `IbudoAppShell/Focus/FocusTransitionCoordinator.swift` exists and currently classifies owners as `command_palette`, `composer`, `native_text_input`, `terminal`, `pane`, `modal`, and `none`.
- `FocusTransitionCoordinator.routeContext` currently sets `terminalFocused` from `actionContext.focusedPane?.kind.isTerminalLike`.
- `AppShellRouteContextProvider` records route diagnostics and delegates to the coordinator when installed.
- `IbudoCommands/ActionContextSnapshot.swift` contains `focusedPane` and `lastTerminalLikePane`, but no separate selected pane or delivery target field.
- `Ibudo/WorkspaceTabActionContextProjection.swift` populates `ActionContextSnapshot.focusedPane` from `WorkspaceTabFocusState.focusedPaneContentID`.
- `WorkspaceTabFocusState` stores `focusedPaneContentID`, `lastFocusedTerminalLikePaneContentID`, and `focusHistory`.
- `BonsplitWorkspaceTabSurface.renderRequest` sets `PaneContentRenderRequest.isFocused` from `controller.isInteractive && controller.focusedPaneId == paneID && selectedTabID == tabID`.
- Vendored Bonsplit `PaneContainerView`, `TabBarView`, and `TabItemView` use `focusedPaneId` / `isFocused` for tab-bar saturation, shortcut hints, and selected-tab red accent.
- `AppShellRightSidebarFocusRestorer` already routes sidebar close restoration through `FocusTransitionCoordinator.focusPane` when present.

## File / Ownership Map

- Modify: `IbudoAppShell/Focus/FocusSnapshot.swift`
  Owns captured focus-owner identity. It should carry pane identity only when the actual owner is a pane.
- Modify: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
  Owns current focus owner classification, owner updates, route synthesis, and focus trace attributes.
- Modify: `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`
  Delegates route booleans and diagnostics to the singular focus-owner path.
- Modify: `IbudoCommands/ActionContextSnapshot.swift`
  Adds explicit selected/action/delivery target context while preserving compatibility for existing dispatch.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionContextSnapshotSwiftPMTests.swift`
  Proves new context fields and equality.
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
  Populates selected/action pane and delivery target from workspace-tab state.
- Discovery/possible modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`, `IbudoPaneRuntime/WorkspaceTabs/PaneFocusReducer.swift`, `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
  Rename or add selected-pane naming only if needed to keep product state truthful without destabilizing runtime behavior.
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
  Passes actual pane focus from the coordinator into pane content rendering.
- Modify: `IbudoAppShell/AppChrome/PaneContentRenderer.swift`
  Separates actual keyboard focus from selected/action state in render requests.
- Modify: `vendor/bonsplit/Sources/Bonsplit/Public/BonsplitController.swift`
  Preferred home for a public focus-presentation override or keyboard-focused pane ID if Bonsplit chrome needs external focus truth.
- Modify: `vendor/bonsplit/Sources/Bonsplit/Internal/Controllers/SplitViewController.swift`
  Preferred internal storage for pane focus presentation separate from operation target.
- Modify: `vendor/bonsplit/Sources/Bonsplit/Internal/Views/PaneContainerView.swift`
  Derives pane chrome focus visuals from actual keyboard focus, not operation target.
- Modify: `vendor/bonsplit/Sources/Bonsplit/Internal/Views/TabBarView.swift`
  Uses actual keyboard focus for tab-bar saturation and shortcut hints.
- Modify: `vendor/bonsplit/Sources/Bonsplit/Internal/Views/TabItemView.swift`
  Ensures the red selected-tab accent appears only when the containing pane owns keyboard focus.
- Test: `vendor/bonsplit/Tests/BonsplitTests/`
  Add or extend focused Bonsplit tests if the visual focus contract is implemented in Bonsplit.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Wires coordinator owner updates and preserves dispatch delivery context.
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
  Updates sidebar/native-input focus ownership and app-shell context wiring.
- Modify: `IbudoAppShell/AppChrome/AppShellRightSidebarFocusRestorer.swift`
  Only if sidebar restoration must distinguish selected pane from actual focus owner.
- Test: `IbudoTests/FocusTransitionCoordinatorTests.swift`
  Covers singular owner classification and route booleans.
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift`
  Covers native input versus selected terminal action target.
- Test: `IbudoTests/AppShellRightSidebarFocusRestorerTests.swift`
  Covers target preservation through coordinator-owned pane focus.
- Test: existing app-shell surface/render tests, preferably `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift` if available in the worktree.
- Discovery: `Ibudo/PaneActionRuntimeDispatch.swift`, `Ibudo/PaneActionRuntimeAvailability.swift`, `Ibudo/WorkspaceTabActionRuntimeHandlers.swift`, `Ibudo/LocalControl/LocalControlTargetResolver.swift`, `Ibudo/Navigation/ToolPaneNavigationBroker.swift`
  Audit action dispatch call sites that use `context.focusedPane` as target.
- Generated/config: `project.yml`
  Update only if target membership changes.

## Terminology Contract

Use these meanings consistently:

- **Focus owner:** The one surface in a window that owns keyboard focus now. This may be a pane, native text input, command palette, composer, modal, or future registered surface.
- **Selected pane:** The pane selected in the workspace layout for navigation, tab operations, and user-visible selection context.
- **Delivery target:** The pane or surface that receives a command payload. It may differ from focus owner.
- **Terminal-focused route:** A derived route boolean that is true only when the actual focus owner is a terminal-like pane.
- **Native-text-input route:** A derived route boolean that is true only when the actual focus owner is a native text input.

Preferred shape; adapt to local conventions:

```swift
enum FocusOwnerIdentity: Equatable, Sendable {
  case pane(PaneContentID, PaneKind)
  case nativeTextInput
  case commandPalette
  case composer
  case modal(String?)
  case surface(String)
  case none
}
```

The important contract is identity and exclusivity, not the exact type name.

## Compatibility Contract

- Do not break existing action delivery by changing every `focusedPane` user to actual keyboard focus in one pass.
- Add or rename fields so command dispatch can ask for selected/action/delivery target without pretending it is focused.
- During migration, `ActionContextSnapshot.focusedPane` may remain as a compatibility field only if route synthesis, diagnostics, and visuals stop treating it as actual keyboard focus.
- Any command that currently targets the selected pane must keep targeting that pane when a sidebar input owns keyboard focus.
- `lastTerminalLikePane` remains a delivery/context hint, not UI focus.
- Composer target resolution remains last valid terminal-like pane unless a separate composer delivery adapter is explicitly introduced.
- `input.send_key` must continue to target the active focused context, not `lastTerminalLikePane`.

## Explicit Non-Goals

- Do not create a snippets-specific focus exception.
- Do not restrict this to terminal panes.
- Do not replace `WorkspaceTabStore` as durable pane selection state.
- Do not rewrite `ShortcutRouter`.
- Do not change keymap definitions unless tests prove a route-context contract requires it.
- Do not change pane layout, close, move, split, reorder, title, maximize, tmux, nvim, or local-control behavior except where required to preserve target delivery under the new names.
- Do not add broad UI automation unless focused runtime evidence cannot prove the red-bar invariant.

## Task 1: Add Baseline Failing Evidence For The Invariant

**Goal:** Capture the current bug as focused tests before production edits.

**Files / Ownership:**

- Modify: `IbudoTests/FocusTransitionCoordinatorTests.swift`
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift`
- Modify or add focused app-shell surface/render tests only if an existing test seam can inspect pane render requests or Bonsplit chrome state.

**Contract Delta:**

- Add a route-context test where:
  - `ActionContextSnapshot` still has a selected/action terminal pane.
  - AppKit first responder is a native text input.
  - route context reports `nativeTextInputFocused == true`.
  - route context reports `terminalFocused == false`.
  - action context still preserves the selected/action terminal pane for dispatch.
- Add a coordinator test where current owner is native text input and no pane owner is reported.
- Add a render/surface test where a selected terminal pane does not receive `isFocused` / focus chrome when the focus owner is a native input or future non-pane surface.

**Required Evidence:**

Before implementation, the route or render test should fail against current behavior. After implementation:

```sh
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
just focused-test IbudoUnitTests IbudoUnitTests/CommandRoutingLaunchBootstrapTests
```

If a new focused render test is added in a different class, run that exact test class or method selector using the same `just focused-test IbudoUnitTests IbudoUnitTests/TestClassName` form.

**Implementation Guidance:**

- Keep fixtures generic: use a terminal-like pane only to prove route booleans do not follow selected/action pane.
- Add a second non-terminal pane fixture if needed to prove pane focus is not terminal-special.
- Prefer testing render request state before heavier visual automation.

**Do Not Change:**

- Do not edit production code in this task except test-only helpers.
- Do not assert snippets-specific behavior.

**Replan If:**

- Existing test seams cannot observe render focus state without broad UI hosting. Add a smaller app-shell seam first, then test it.
- The current app cannot represent native input first responder in a unit test. Move only that evidence to the narrowest component test.

## Task 2: Add Explicit Selected And Delivery Target Context

**Goal:** Preserve command targets without using focus terminology for selected/action pane state.

**Files / Ownership:**

- Modify: `IbudoCommands/ActionContextSnapshot.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionContextSnapshotSwiftPMTests.swift`
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Discovery/possible modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`

**Contract Delta:**

- Add explicit context for selected/action pane and delivery target.
- Populate selected/action pane from current workspace-tab selection state.
- Preserve existing dispatch behavior by keeping target context available even when actual focus owner is native input, palette, composer, modal, or future surface.
- Keep `lastTerminalLikePane` as a terminal-like delivery/context hint.
- If `focusedPane` remains, treat it as deprecated compatibility data in implementation notes and tests. New focus-owner code must not use it as actual keyboard focus.

**Required Evidence:**

```sh
swift test --filter IbudoCommandsSwiftPMTests.ActionContextSnapshotSwiftPMTests
just focused-test IbudoUnitTests IbudoUnitTests/RuntimeLaunchBootstrapTests
```

Use the narrower `RuntimeLaunchBootstrapTests` selector that covers `currentActionContext` if one exists after adding tests.

**Implementation Guidance:**

- Preferred field names: `selectedPane`, `targetPane`, or `deliveryTargetPane`. Pick names that match existing command-layer language.
- Keep initializer defaults source-compatible where practical.
- Update `ShellActionContextFormatter` or copy-context output only if it would otherwise label selected/target panes as focused.
- Do not rename `WorkspaceTabFocusState.focusedPaneContentID` in this task unless the rename is mechanical, well-tested, and clearly lower risk than adding a compatibility layer.

**Do Not Change:**

- Do not change which pane existing pane actions target.
- Do not change session persistence fields in this task unless a rename is unavoidable.
- Do not change composer target policy.

**Replan If:**

- Adding new fields causes large source churn across unrelated modules. Use compatibility accessors first and schedule deeper renaming as a later phase.
- A command truly needs actual keyboard focus rather than selected/action target. Move that command to Task 5 and cover it with a focused test.

## Task 3: Make The Coordinator Own Singular Route Focus

**Goal:** Route booleans derive from one focus owner, not from selected/action pane.

**Files / Ownership:**

- Modify: `IbudoAppShell/Focus/FocusSnapshot.swift`
- Modify: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
- Modify: `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/FocusTransitionCoordinatorTests.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift`

**Contract Delta:**

- Coordinator exposes or computes one current focus owner for each window.
- `terminalFocused` is true only when the focus owner is a terminal-like pane.
- `nativeTextInputFocused` is true when AppKit first responder/native text input owns focus, even if selected/action pane is terminal-like.
- `commandPaletteOpen`, `composerFocused`, and `modalState` remain higher-priority owners according to existing router precedence.
- `ShortcutRouteContext.actionContext` still carries selected/action/delivery target information for handlers.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
just focused-test IbudoUnitTests IbudoUnitTests/CommandRoutingLaunchBootstrapTests
```

Expected route assertion for non-pane keyboard ownership:

```text
nativeTextInputFocused == true
terminalFocused == false
selected/action pane still present in actionContext
```

**Implementation Guidance:**

- Keep `ShortcutRouter` pure and unchanged unless focused route tests prove the data shape is insufficient.
- Prefer coordinator helpers such as `currentOwner(...)` over duplicating owner precedence in `AppShellRouteContextProvider`.
- Treat AppKit field editors as native input ownership through the existing Phase 2 restore-target logic.
- Pane kind should derive terminal-like route state only after ownership is known to be a pane.

**Do Not Change:**

- Do not derive route booleans from selected/action pane.
- Do not bypass marked-text or IME protections.
- Do not change action context target preservation.

**Replan If:**

- Route context needs an explicit owner field in `ShortcutRouteContext` to avoid ambiguous booleans. Add that as a compatibility extension while keeping existing booleans for `ShortcutRouter`.
- AppKit first responder evidence is unavailable at the route seam for non-palette native inputs. Add a narrow window-scoped owner update path before changing route behavior.

## Task 4: Make Pane Visual Focus Render From Actual Focus Owner

**Goal:** The red pane bar and pane focus styling disappear whenever another surface owns keyboard focus.

**Files / Ownership:**

- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- Modify: `IbudoAppShell/AppChrome/PaneContentRenderer.swift`
- Modify: `vendor/bonsplit/Sources/Bonsplit/Public/BonsplitController.swift`
- Modify: `vendor/bonsplit/Sources/Bonsplit/Internal/Controllers/SplitViewController.swift`
- Modify: `vendor/bonsplit/Sources/Bonsplit/Internal/Views/PaneContainerView.swift`
- Modify: `vendor/bonsplit/Sources/Bonsplit/Internal/Views/TabBarView.swift`
- Modify: `vendor/bonsplit/Sources/Bonsplit/Internal/Views/TabItemView.swift`
- Test: focused app-shell surface/render tests.
- Test: focused Bonsplit tests if Bonsplit owns the presentation state.

**Contract Delta:**

- Bonsplit operation target/selected pane can remain as-is for commands.
- Add a separate focus-presentation input for actual keyboard-focused pane.
- `PaneContentRenderRequest` distinguishes actual keyboard focus from selected/action state.
- `TabBarView` full saturation and shortcut hints use actual keyboard focus.
- The selected-tab red accent renders only when the containing pane owns keyboard focus.
- When focus owner is native input, command palette, composer, modal, none, or a future non-pane surface, all panes render as not keyboard focused.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/AppShellBonsplitLayoutAdapterTests
just focused-test IbudoUnitTests IbudoUnitTests/PaneContentRendererTests
```

If Bonsplit tests are changed:

```sh
swift test --filter BonsplitTests
```

Use a narrower Bonsplit test filter if the implementation adds a specific test case.

**Implementation Guidance:**

- Preferred Bonsplit shape: keep `focusedPaneId` as the operation target for source compatibility and add a separate `keyboardFocusedPaneId` or `visualFocusedPaneId` for focus chrome.
- Use actual focus owner from `FocusTransitionCoordinator` to set the visual pane ID in Ibudo.
- Selection/target can have no extra styling in Phase 3. If a separate selected visual state is needed, it must be visually distinct from the red focus bar.
- Keep drag-source and drop-zone visuals independent of keyboard focus.

**Do Not Change:**

- Do not remove pane selection or tab selection.
- Do not change split, move, close, drag/drop, or tab operation behavior.
- Do not make terminal panes special. The visual contract applies to every pane kind.

**Replan If:**

- Vendored Bonsplit cannot cleanly separate target from focus presentation without broad churn. Add an Ibudo-side wrapper/presentation overlay first, then schedule Bonsplit internals as a later slice.
- The red bar is produced by selected-tab chrome rather than pane focus chrome. Move the selected-tab indicator behind the same actual-focus gate.

## Task 5: Preserve Action Dispatch And Delivery Targets

**Goal:** Existing commands continue to target the selected/action pane even when actual keyboard focus belongs elsewhere.

**Files / Ownership:**

- Modify: `Ibudo/PaneActionRuntimeDispatch.swift` only where selected/action target naming requires it.
- Modify: `Ibudo/PaneActionRuntimeAvailability.swift` only where selected/action target naming requires it.
- Modify: `Ibudo/WorkspaceTabActionRuntimeHandlers.swift` only where selected/action target naming requires it.
- Modify: `Ibudo/LocalControl/LocalControlTargetResolver.swift` only if local-control target naming would otherwise break.
- Modify: `Ibudo/Navigation/ToolPaneNavigationBroker.swift` only if navigation target naming would otherwise break.
- Test: existing pane operation, runtime bootstrap, navigation, and local-control tests that cover touched paths.

**Contract Delta:**

- Commands that historically used `focusedPane` as selected/action target keep the same target.
- Commands that need actual keyboard focus must explicitly read focus-owner state and have focused tests.
- `pane.focus` is a focus transition: it updates selected/action pane and actual focus owner when it succeeds.
- Native input focus does not retarget pane actions unless the command explicitly uses actual focus.

**Required Evidence:**

Run focused selectors for touched paths, for example:

```sh
just focused-test IbudoUnitTests IbudoUnitTests/RuntimeLaunchBootstrapNavigationTests
just focused-test IbudoUnitTests IbudoUnitTests/RuntimeLaunchBootstrapTests
```

If local-control code is touched, run the narrowest existing local-control selector with `just focused-test`.

**Implementation Guidance:**

- Replace ambiguous reads with selected/target field reads where behavior is target delivery.
- Leave action request payload overrides (`workspace_tab_id`, `pane_id`) authoritative.
- Keep `lastTerminalLikePane` usage for cwd/composer-style target context where that is already the product contract.

**Do Not Change:**

- Do not convert every action to actual focus ownership.
- Do not change tmux/nvim edge navigation semantics.
- Do not change file preview, snippets, SSH picker, or local-control delivery behavior beyond naming clarity.

**Replan If:**

- A command's current use of `focusedPane` is ambiguous and user-visible. Add a test that documents current behavior before choosing target versus actual focus.
- Target-preservation changes require broad handler rewrites. Split handler migration into a separate plan.

## Task 6: Rename Diagnostics So "Focused Pane" Means Actual Focus

**Goal:** Runtime traces do not call a pane focused unless that pane owns keyboard focus.

**Files / Ownership:**

- Modify: `IbudoDiagnostics/FocusTransitionTraceRecorder.swift` only if recorder helpers need new event/attribute support.
- Modify: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
- Modify: `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`
- Modify: `IbudoAppShell/CommandPalette/CommandPaletteController.swift` only if palette diagnostics still emit ambiguous pane focus fields.
- Modify: `IbudoAppShell/CommandPalette/CommandPaletteSearchField.swift` only if first-responder diagnostics still emit ambiguous pane focus fields.
- Test: `IbudoTests/FocusTransitionCoordinatorTests.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift`
- Test: `SwiftPMTests/IbudoDiagnosticsSwiftPMTests/FocusTransitionTraceRecorderSwiftPMTests.swift` if recorder contract changes.

**Contract Delta:**

- Add explicit trace fields for selected/action/delivery target, preferred names:
  - `pane.selected.id`
  - `pane.selected.kind`
  - `pane.delivery_target.id`
  - `pane.delivery_target.kind`
  - `focus.owner.kind`
  - `focus.owner.pane.id`
  - `focus.owner.pane.kind`
- Existing `pane.focused.id` and `pane.focused.kind`, if retained for compatibility, are non-null only when the focus owner is a pane.
- `route.terminal_focused` is true only when actual owner is terminal-like pane.
- Divergence diagnostics should report selected/action pane and actual owner separately.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
just focused-test IbudoUnitTests IbudoUnitTests/CommandRoutingLaunchBootstrapTests
```

If recorder tests change:

```sh
swift test --filter IbudoDiagnosticsSwiftPMTests.FocusTransitionTraceRecorderSwiftPMTests
```

Source scan after implementation:

```sh
rg -n '"pane\.focused\.(id|kind)"' Ibudo IbudoAppShell IbudoDiagnostics IbudoTests SwiftPMTests
```

Every remaining production trace emission from that scan must be guarded by actual pane ownership or replaced with selected/target fields.

**Implementation Guidance:**

- Keep old fields temporarily only when downstream trace readers need compatibility.
- Prefer additive trace fields before deleting old ones.
- Do not log user text, query text, file contents, command text, or arbitrary paths.

**Do Not Change:**

- Do not change trace event names unless tests and readers are updated.
- Do not hide divergence. The trace should make selected/action pane versus actual focus owner obvious.

**Replan If:**

- Existing dashboards or tests depend on non-null `pane.focused.*` for selected/action pane. Keep fields but add explicit selected/target fields and document the compatibility window.

## Task 7: Runtime Evidence For Non-Pane Keyboard Ownership

**Goal:** Prove real behavior, not only code shape.

**Files / Ownership:**

- No required source ownership beyond fixes from earlier tasks.
- Runtime trace evidence from `/Users/asyl/Library/Logs/IbudoDebug/runtime.trace.ndjson`.

**Contract Delta:**

- Reproduce a selected/action pane while a non-pane surface owns keyboard focus.
- AppKit first responder is the snippets filter input or field editor.
- Route context reports native input focus and not terminal focus.
- The terminal pane does not render the red focus bar.
- Selected/action pane context remains available for commands.

**Required Evidence:**

```sh
just build-debug-app
```

Then run the focused manual scenario in `IbudoDebug.app` and inspect the latest trace lines:

```sh
tail -n 200 /Users/asyl/Library/Logs/IbudoDebug/runtime.trace.ndjson | rg 'focus.transition|route.native_text_input_focused|route.terminal_focused|focus.owner|pane.selected|pane.focused'
```

Expected trace facts:

```text
route.native_text_input_focused == true
route.terminal_focused == false
focus.owner.kind == native_text_input
pane.selected.id may be the terminal pane
pane.focused.id is null unless actual owner is that pane
```

Capture visual evidence showing the red bar is absent while the sidebar input has keyboard focus.

**Implementation Guidance:**

- Prefer trace evidence plus visual evidence because this is a UX/rendering bug.
- If runtime behavior differs from tests, treat tests as incomplete and add the missing focused test before changing more code.

**Do Not Change:**

- Do not clear local state or reset data as the first fix unless evidence shows stale local state is the cause.
- Do not add defensive special cases for snippets.

**Replan If:**

- Tests pass but the red bar remains visible in the real scenario.
- Trace reports native focus but route booleans or visuals disagree.
- The manual scenario reveals another focus-owning surface with the same conflation.

## Final Verification

Run focused checks only for touched areas:

```sh
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
just focused-test IbudoUnitTests IbudoUnitTests/CommandRoutingLaunchBootstrapTests
just focused-test IbudoUnitTests IbudoUnitTests/AppShellRightSidebarFocusRestorerTests
swift test --filter IbudoCommandsSwiftPMTests.ActionContextSnapshotSwiftPMTests
```

If Bonsplit internals changed:

```sh
swift test --filter BonsplitTests
```

If diagnostics recorder contract changed:

```sh
swift test --filter IbudoDiagnosticsSwiftPMTests.FocusTransitionTraceRecorderSwiftPMTests
```

Run this scan and inspect remaining matches:

```sh
rg -n '"pane\.focused\.(id|kind)"' Ibudo IbudoAppShell IbudoDiagnostics IbudoTests SwiftPMTests
```

Completion requires:

- One focus owner per window in route context.
- Red pane focus styling only when actual owner is that pane.
- Native text input focus clears pane focus styling, regardless of selected/action pane kind.
- Route booleans derive from actual owner.
- Selected/action/delivery target remains available for existing commands.
- Traces distinguish actual focus owner from selected/action/delivery target.
- No broad test suite was run unless a focused selector could not prove the acceptance contract.
