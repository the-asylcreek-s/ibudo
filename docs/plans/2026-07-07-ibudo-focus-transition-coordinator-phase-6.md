# Ibudo Focus Transition Coordinator Phase 6: Remove Compatibility Focus Vocabulary

> **For agentic workers:** Execute this plan task-by-task. Keep each task compiling and tested before moving to the next one.

**Goal:** Delete the Phase 5 compatibility focus vocabulary before Phase 7 rewires remaining pane-focus entrypoints. After this phase, internal contracts should not expose ambiguous `focusedPane`, `focusedPaneContentID`, `compatibilityFocusedPane`, or renderer `isFocused` aliases. A name containing "focus" should mean real keyboard ownership.

**Architecture:** Phase 6 is a contract cleanup and rename/migration phase. It should preserve Phase 5 behavior: one keyboard owner, pane keymap contexts route only when `paneKeyboardFocused` is true, selected/current pane and command delivery target remain separate from keyboard focus, and `input.send_key` stays active-owner based.

**Source Spec:** `docs/specs/2026-07-06-ibudo-focus-transition-coordinator-design.md`

**Starting Checkpoint:** `58c82f6a refactor(focus): clarify focus target vocabulary`

---

## Scope

In scope:

- Remove internal `ActionContextSnapshot.focusedPane`.
- Remove `ActionContextSnapshot.compatibilityFocusedPane`.
- Replace pane keyboard-owner identity reads with an explicit name, preferred: `keyboardOwnerPane`.
- Rename `WorkspaceTabFocusState.focusedPaneContentID` to `selectedPaneContentID`.
- Remove `PaneContentRenderRequest.isFocused`; keep `isKeyboardFocused`.
- Rename internal variables, tests, diagnostics helpers, and payload structs that say focused when they mean selected/current, delivery target, or fallback.
- Keep route booleans:
  - `paneKeyboardFocused`
  - `terminalFocused`
  - `nativeTextInputFocused`
- Keep `pane.focused.*` trace fields only because they describe the actual pane keyboard owner.
- Preserve user-facing action IDs such as `pane.focus` only as stable command identifiers.

Out of scope:

- Do not rewire remaining pane focus entrypoints through the coordinator. Phase 7 owns that.
- Do not change pane selection, focus history, restore, terminal runtime focus, or red-bar behavior except where names are corrected.
- Do not remove stable user shortcuts or action IDs.
- Do not implement composer UI focus registration.
- Do not broaden test suites beyond the touched contracts.

## Hard Invariants

- A focus-capable window has at most one keyboard focus owner.
- `keyboardOwnerPane` is nil when native input, palette, composer, modal, or no owner owns keyboard focus.
- `selectedPane` and `deliveryTargetPane` may remain populated while `keyboardOwnerPane` is nil.
- `paneKeyboardFocused == true` means a pane, terminal or non-terminal, owns keyboard focus.
- `terminalFocused == true` means a terminal-like pane owns keyboard focus.
- `input.send_key` must use the keyboard-owner pane, not selected/delivery/last-terminal fallback.
- `ActionContextDeriver.activeContexts(for:)` may derive command/search contexts from selected/current pane, but shortcut routing must continue to filter pane keymap contexts when `paneKeyboardFocused` is false.

## Repo Reconciliation

Current repo facts verified before writing this plan:

- `ActionContextSnapshot` currently stores `focusedPane`, `selectedPane`, `deliveryTargetPane`, and `lastTerminalLikePane`.
- `ActionContextSnapshot` currently exposes computed aliases `compatibilityFocusedPane`, `selectedOrCurrentPane`, and `commandDeliveryTargetPane`.
- `WorkspaceTabActionContextProjection` still passes the same pane context into `focusedPane`, `selectedPane`, and `deliveryTargetPane`.
- `FocusTransitionCoordinator`, `CommandPaletteController`, and `AppShellRouteContextProvider` still read `compatibilityFocusedPane` to infer pane ownership or diagnostics.
- `ShortcutRouteContext` now has the generic route fact `paneKeyboardFocused`.
- `WorkspaceTabFocusState` stores `focusedPaneContentID` and exposes `selectedPaneContentID` as an alias.
- `SessionWorkspaceTabPayloadV1` and restore paths still contain `focusedPaneContentID` persistence vocabulary.
- `PaneContentRenderRequest` still stores `isFocused` and exposes `isKeyboardFocused` as an alias.
- Many tests still construct `ActionContextSnapshot(focusedPane:)` or assert `focusState.focusedPaneContentID`.

## File / Ownership Map

- Modify: `IbudoCommands/ActionContextSnapshot.swift`
  Owns action-context pane facts and constructor contract.
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
  Owns projection from workspace tab state into action-context selected, delivery, and keyboard-owner pane facts.
- Modify: `IbudoAppShell/Focus/FocusSnapshot.swift`
  Owns captured pane keyboard-owner identity. Rename `focusedPane` if needed to avoid reintroducing ambiguity.
- Modify: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
  Owns owner classification, restore fallback, route facts, and trace attributes.
- Modify: `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`
  Owns fallback route context and route diagnostics.
- Modify: `IbudoAppShell/CommandPalette/CommandPaletteController.swift`
  Owns palette fallback diagnostics when the coordinator is unavailable.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
  Owns stored selected/current pane state vocabulary.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/PaneFocusReducer.swift`
  Owns selected pane reducer reads/writes.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
  Owns workspace-tab state transitions and selected pane persistence into layout/session.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/PaneContentLifecycleModels.swift`
  Owns pane close result vocabulary.
- Modify: `Ibudo/SessionPayloads.swift` and `Ibudo/SessionRestorePlanner.swift`
  Own persistence schema vocabulary and backwards compatibility, if retained.
- Modify: `IbudoAppShell/AppChrome/PaneContentRenderer.swift`
  Owns render request focus presentation input.
- Modify: command/action/local-control/runtime files found by the audit:
  `Ibudo/`, `IbudoCommands/`, `IbudoAppShell/`, `IbudoPaneRuntime/`.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionContextSnapshotSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ShortcutRouterSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/PaneFocusReducerSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests*`
- Test: focused Xcode tests that currently assert old focus vocabulary.

## Task 1: Build The Removal Inventory

**Goal:** Classify every remaining `focused*` / `isFocused` hit before deleting fields.

**Files / Ownership:**

- Discovery: all Swift files matched by:

```sh
rg -n --glob '*.swift' 'compatibilityFocusedPane|focusedPaneContentID|focusedPane\b|isFocused\b' Ibudo IbudoAppShell IbudoCommands IbudoPaneRuntime SwiftPMTests IbudoTests
```

**Contract Delta:**

- Produce a local checklist, in the implementation notes or commit message, that classifies each remaining hit as:
  - remove/rename now
  - real keyboard focus name that may remain
  - stable external action ID or trace field
  - external persistence/local-control adapter that needs a compatibility decode boundary
- No production behavior changes in this task.

**Required Evidence:**

- `git diff --check`
- The final audit after all tasks has no unclassified `compatibilityFocusedPane`, `focusedPaneContentID`, `focusedPane\b`, or render-request `isFocused` hits.

**Replan If:**

- A compatibility name is part of a documented external API whose removal would break active clients without a migration path.

## Task 2: Replace ActionContextSnapshot Focused Pane Vocabulary

**Goal:** Make action context carry explicit facts only.

**Files / Ownership:**

- Modify: `IbudoCommands/ActionContextSnapshot.swift`
- Modify: all production and test call sites constructing or reading `ActionContextSnapshot.focusedPane`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionContextSnapshotSwiftPMTests.swift`

**Contract Delta:**

- Remove stored `focusedPane`.
- Remove computed `compatibilityFocusedPane`.
- Add an explicit pane keyboard-owner identity only if needed. Preferred shape:

```swift
public var keyboardOwnerPane: PaneActionContext?
```

- Keep:
  - `selectedPane`
  - `selectedOrCurrentPane`
  - `deliveryTargetPane`
  - `commandDeliveryTargetPane`
  - `lastTerminalLikePane`
- Do not silently use selected or delivery target as keyboard owner.
- Do not silently use keyboard owner as selected or delivery target unless a call site explicitly passes the same pane for both concepts.

**Required Evidence:**

```sh
swift test --filter IbudoCommandsSwiftPMTests.ActionContextSnapshotSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.ShortcutRouterSwiftPMTests
```

Expected coverage:

- A context can have `keyboardOwnerPane == nil` while selected and delivery panes are populated.
- A context can have a non-terminal `keyboardOwnerPane`, `paneKeyboardFocused == true`, and `terminalFocused == false`.
- `input.send_key` and terminal passthrough still require a terminal-like keyboard-owner pane.

**Implementation Guidance:**

- Prefer explicit constructor labels over defaulting across focus axes.
- Update helper/test factories instead of preserving ambiguous initializer convenience.
- If the public initializer churn is too large, add a named factory such as `paneOwned(...)` only for tests or narrow production seams. Do not preserve `focusedPane` as a parameter.

**Do Not Change:**

- Do not remove selected or delivery pane facts.
- Do not change `ActionContextSnapshot` equality semantics except for renamed fields.
- Do not change action IDs or shortcut binding IDs.

**Replan If:**

- Removing `focusedPane` forces Phase 7-style entrypoint rewiring instead of a contract rename.

## Task 3: Rename Workspace Tab Selected Pane Storage

**Goal:** Make durable pane state say selected/current pane, not focused pane.

**Files / Ownership:**

- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/PaneFocusReducer.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/PaneContentLifecycleModels.swift`
- Modify: tests under `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/` and impacted Xcode tests

**Contract Delta:**

- Replace stored `WorkspaceTabFocusState.focusedPaneContentID` with `selectedPaneContentID`.
- Remove the `selectedPaneContentID` alias implementation because it becomes the stored property.
- Rename result payloads such as `focusedPaneContentID` in close results when they mean selected/current pane.
- Preserve focus history and last terminal-like behavior.

**Required Evidence:**

```sh
swift test --filter IbudoPaneRuntimeSwiftPMTests.PaneFocusReducerSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceTabStoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.PaneOperationSwiftPMTests
```

**Implementation Guidance:**

- This is a rename unless tests reveal a behavior bug.
- Keep reducer behavior byte-for-byte equivalent in intent: focusing a pane updates selected/current pane, focus history, and last terminal-like pane as before.

**Do Not Change:**

- Do not alter layout selection behavior.
- Do not change pane close fallback order.
- Do not change Bonsplit callbacks.

**Replan If:**

- Persistence or session restore requires a schema migration larger than a decode/encode rename.

## Task 4: Migrate Persistence And External Adapters

**Goal:** Remove internal compatibility names while handling any real external compatibility at a boundary.

**Files / Ownership:**

- Modify: `Ibudo/SessionPayloads.swift`
- Modify: `Ibudo/SessionRestorePlanner.swift`
- Modify: local-control request/response code under `Ibudo/LocalControl/`
- Modify: tests under `IbudoTests/LocalControlEndpointTests.swift` and session restore tests if touched

**Contract Delta:**

- New persisted payload fields should use `selectedPaneContentID`.
- If old sessions must restore, decode old `focusedPaneContentID` as a legacy input only inside the persistence adapter.
- Encode the new selected/current name going forward.
- Local-control response bodies should prefer explicit names such as `keyboard_owner_pane`, `selected_pane`, and `delivery_target_pane`.
- If an external `focused_pane` field must be retained temporarily, it must be produced by a single adapter and marked as legacy in tests/docs. It must not leak into internal model names.

**Required Evidence:**

Run focused tests based on touched surfaces:

```sh
just focused-test IbudoUnitTests IbudoUnitTests/LocalControlEndpointTests
just focused-test IbudoUnitTests IbudoUnitTests/RuntimeLaunchBootstrapSessionRestoreTests
```

If full selectors are too broad for iteration, first run the smallest affected test methods, then run the whole focused class before finishing.

**Do Not Change:**

- Do not drop restore support for existing user sessions unless explicitly approved after runtime evidence.
- Do not change local-control request semantics beyond response/key vocabulary cleanup.

**Replan If:**

- A local-control or persistence consumer requires the old field name as a stable public contract.

## Task 5: Rename Renderer Focus Presentation Input

**Goal:** Renderer APIs should say keyboard focus explicitly.

**Files / Ownership:**

- Modify: `IbudoAppShell/AppChrome/PaneContentRenderer.swift`
- Modify: renderer call sites
- Test: `IbudoTests/PaneContentRendererTests.swift`
- Test: terminal runtime tests if render request construction changes there

**Contract Delta:**

- Remove `PaneContentRenderRequest.isFocused`.
- Store and read `PaneContentRenderRequest.isKeyboardFocused`.
- Keep semantics unchanged: this controls red-bar/focused rendering only when the pane owns keyboard focus.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/PaneContentRendererTests
```

**Do Not Change:**

- Do not change visual styling.
- Do not change which panes render as keyboard-focused.

## Task 6: Update Focus Coordinator, Route Provider, And Diagnostics

**Goal:** Route and diagnostics use explicit keyboard-owner names end to end.

**Files / Ownership:**

- Modify: `IbudoAppShell/Focus/FocusSnapshot.swift`
- Modify: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
- Modify: `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`
- Modify: `IbudoAppShell/CommandPalette/CommandPaletteController.swift`
- Test: `IbudoTests/FocusTransitionCoordinatorTests.swift`
- Test: `IbudoTests/AppShortcutMonitorTests.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift`

**Contract Delta:**

- Replace compatibility pane reads with `keyboardOwnerPane`.
- If `FocusSnapshot.focusedPane` remains, it must be renamed to `keyboardOwnerPane` unless the implementation can prove no ambiguity remains.
- `route.pane_keyboard_focused` remains the generic pane-owner boolean.
- `route.terminal_focused` remains the terminal-like keyboard-owner boolean.
- `pane.focused.*` trace fields remain because they describe the actual pane keyboard owner.
- Palette fallback diagnostics should not read selected/current pane as keyboard owner.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/AppShortcutMonitorTests
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
```

**Do Not Change:**

- Do not change restore order.
- Do not change stale native-input fallback behavior.
- Do not change route behavior already covered in Phase 5.

## Task 7: Audit Commands, Runtime, Tests, And Spec

**Goal:** Finish the migration and leave Phase 7 with no compatibility focus vocabulary.

**Files / Ownership:**

- Modify: command/runtime call sites under `Ibudo/`, `IbudoCommands/`, `IbudoAppShell/`, `IbudoPaneRuntime/`
- Modify: affected tests
- Modify: `docs/specs/2026-07-06-ibudo-focus-transition-coordinator-design.md`

**Contract Delta:**

- Replace remaining `focusedPane` reads according to meaning:
  - `keyboardOwnerPane` for true keyboard owner
  - `selectedOrCurrentPane` for selected/current pane
  - `commandDeliveryTargetPane` for command delivery target
  - `lastTerminalLikePane` for historical terminal fallback
- Update spec vocabulary so Phase 5 compatibility rows are marked removed by Phase 6.
- Update Phase 7 text so it assumes no compatibility focus fields exist.

**Required Evidence:**

```sh
rg -n --glob '*.swift' 'compatibilityFocusedPane|focusedPaneContentID|focusedPane\b|isFocused\b' Ibudo IbudoAppShell IbudoCommands IbudoPaneRuntime SwiftPMTests IbudoTests
```

Allowed residual hits must be explicitly reviewed and limited to:

- stable action IDs such as `pane.focus`
- trace field names such as `pane.focused.*`
- real focus terminology that cannot be confused with selected/current pane
- documented external legacy decode-only adapters

Run final verification:

```sh
git diff --check
swift test --filter IbudoCommandsSwiftPMTests.ActionContextSnapshotSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.ShortcutRouterSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.BuiltInActionCatalogSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.PaneFocusReducerSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceTabStoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.PaneOperationSwiftPMTests
just focused-test IbudoUnitTests IbudoUnitTests/AppShortcutMonitorTests
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
just focused-test IbudoUnitTests IbudoUnitTests/PaneContentRendererTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
```

Add these if touched:

```sh
just focused-test IbudoUnitTests IbudoUnitTests/LocalControlEndpointTests
just focused-test IbudoUnitTests IbudoUnitTests/RuntimeLaunchBootstrapSessionRestoreTests
```

**Replan If:**

- The final audit still contains internal compatibility fields after reasonable targeted migration.
- Removing compatibility names requires behavior changes reserved for Phase 7.

## Completion Criteria

- `ActionContextSnapshot.focusedPane` is gone.
- `ActionContextSnapshot.compatibilityFocusedPane` is gone.
- `WorkspaceTabFocusState.focusedPaneContentID` is gone from internal model code.
- `PaneContentRenderRequest.isFocused` is gone.
- Route context uses `paneKeyboardFocused` and `terminalFocused` with no selected-pane inference.
- `input.send_key` reads the explicit keyboard-owner pane.
- Selected/current pane and command delivery target remain independently available.
- The spec states that Phase 6 removed compatibility vocabulary and Phase 7 starts from the explicit contract.
