# Ibudo Focus Transition Coordinator Phase 7: Remaining Pane Focus Entrypoints

> **For agentic workers:** Execute this plan task-by-task. Keep each task compiling and tested before moving to the next one.

**Goal:** Route every remaining app-level pane keyboard-focus claim through the `FocusTransitionCoordinator`, while preserving selected/current pane state, stable pane action IDs, Bonsplit behavior, and terminal runtime focus plumbing.

**Architecture:** Phase 7 separates pane selection from pane keyboard ownership. Store and Bonsplit state may still record the selected/current pane, but any path that makes a pane the keyboard focus owner must enter through the coordinator, which then performs the lower-level Bonsplit/store/terminal focus work and records the resulting owner.

**Tech Stack:** Swift 6, AppKit, SwiftUI, XCTest, SwiftPM tests, XcodeGen, Bonsplit, IbudoAppShell, IbudoCommands, IbudoPaneRuntime, IbudoTerminalRuntime, IbudoDiagnostics, `just`.

**Source Spec:** `docs/specs/2026-07-06-ibudo-focus-transition-coordinator-design.md`

**Starting Checkpoint:** `eb422afc refactor(focus): clarify keyboard ownership contracts`

---

## Scope

In scope:

- `pane.focus`
- `pane.focus_in_slot`
- `pane.focus_left`
- `pane.focus_right`
- `pane.focus_up`
- `pane.focus_down`
- Bonsplit user-focus callbacks
- pane creation, append, close, replacement, and shell-exit paths that currently make a pane visually or terminal-runtime focused
- direct app-level `TerminalRuntimeRegistry.focus(...)` calls that are not downstream of a coordinator-approved pane keyboard-owner claim
- ambiguous pane-runtime APIs such as `WorkspaceTabStore.focusPaneContent` and `PaneFocusReducer.focus` where they only select/current a pane
- diagnostics proving the same owner path updated Bonsplit presentation, AppKit/terminal runtime focus, route facts, and trace fields

Out of scope:

- Do not rename stable user-facing action IDs or local-control allowlist entries.
- Do not remove decode-only legacy session payload keys.
- Do not implement future composer/surface registration. Phase 8 owns that.
- Do not change shortcut bindings or local-control envelope wire formats.
- Do not change pure terminal runtime internals that route focus only because a render request already says `isKeyboardFocused == true`.
- Do not redesign Bonsplit layout or tab selection behavior.

## Hard Invariants

- One focus-capable window has at most one keyboard focus owner.
- The Bonsplit red bar means a pane owns keyboard focus.
- A selected/current pane is not a fallback focus owner.
- `keyboardOwnerPane` is set only after a pane focus claim succeeds.
- `selectedPane` and `deliveryTargetPane` remain available even when `keyboardOwnerPane` is nil.
- `input.send_key` remains active-owner based.
- A terminal-like pane focus claim must update pane presentation and then terminal runtime focus through the same successful coordinator path.
- Failed or stale pane focus claims must not leave Bonsplit presentation painted as focused.
- Stable action IDs containing `focus` remain as external command identifiers only; their implementation must route into the coordinator.

## Local Command Policy

- Do not commit unless explicitly asked.
- Run Xcode tests through `just focused-test ...`; the recipe carries shared DerivedData, serial flags, and `-enableCodeCoverage NO`.
- Use SwiftPM filters for pure package tests.
- Run full split verification before claiming Phase 7 complete:
  - `just swiftpm-test`
  - `just unit-test`
  - `just component-test`
  - `just integration-test`
  - `git diff --check`
- If adding, moving, or deleting Xcode target files, update `project.yml` and run `just generate`.
- Do not leave disposable build artifacts under `/private/tmp`.

## Repo Reconciliation

Current repo facts verified before writing this plan:

- `FocusTransitionCoordinator` already owns `focusPane(_:context:reason:)`, route-context synthesis, restore, and context-aware focus presentation updates.
- `FocusTransitionCoordinator` currently receives a `dispatchPaneFocus` closure from `RuntimeLaunchBootstrap`.
- Runtime wiring currently implements that coordinator dispatcher by dispatching the public `pane.focus` action. Phase 7 must remove that recursion risk before public pane actions call the coordinator.
- `PaneActionRuntimeDispatch.dispatchFocus`, `dispatchFocusInSlot`, and `dispatchFocusAdjacent` currently call Bonsplit surface focus operations and then directly focus terminal runtime when needed.
- `BonsplitWorkspaceTabSurface.performFocus`, `performFocusInSlot`, and `performFocusAdjacent` currently mutate Bonsplit selection and call `focusPaneContent`.
- `BonsplitWorkspaceTabSurface.splitTabBar(_:didFocusPane:)` currently writes selected pane state through `focusPaneContent(for:)` without entering the coordinator.
- `WorkspaceTabActionContextProjection` currently wires `focusPaneContent` directly to `WorkspaceTabStore.focusPaneContent`.
- `WorkspaceTabStore.focusPaneContent` and `PaneFocusReducer.focus` write `selectedPaneContentID`; they do not prove AppKit keyboard focus.
- App-level direct terminal runtime focus calls remain in `PaneActionRuntimeDispatch`, `RuntimeLaunchBootstrap`, `TerminalExitRouter`, `WorkspaceTabActionRuntimeHandlers`, and `ToolPaneNavigationBroker` wiring.
- `TerminalRuntimeBootstrap.routeFocusIfNeeded` calls `registry.focus` only when its render request says `isKeyboardFocused`; this is terminal runtime plumbing and should remain unless Phase 7 evidence shows it can create an owner mismatch.
- `BonsplitWorkspaceTabSurface.setKeyboardFocusedPaneContentID(_:)` is the red-bar presentation boundary.

## File / Ownership Map

- Modify: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
  Owns pane keyboard-owner claims, owner classification, focus presentation updates, and trace fields.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Owns runtime coordinator wiring, low-level pane focus execution, and remaining runtime-created pane focus paths.
- Modify: `Ibudo/PaneActionRuntimeHandlers.swift`
  Owns action handler routing for stable pane focus action IDs.
- Modify: `Ibudo/PaneActionRuntimeDispatch.swift`
  Owns low-level pane focus operation helpers and terminal runtime focus after successful pane claims.
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
  Owns Bonsplit pane presentation and callback wiring.
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+Delegate.swift`
  Owns user-originated Bonsplit focus callbacks.
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+PaneOperations.swift`
  Owns surface operations that currently perform focus, focus-in-slot, adjacent focus, append, move, close, and replacement presentation.
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+LayoutSync.swift`
  Owns layout reconciliation and direct focus callback bridging.
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
  Owns projection wiring between Bonsplit surface callbacks and workspace-tab store.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
  Owns selected/current pane mutation API.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/PaneFocusReducer.swift`
  Owns selected/current pane reducer naming if renamed in this phase.
- Modify: `Ibudo/TerminalExitRouter.swift`
  Owns shell-exit replacement and survivor focus after close.
- Modify: `Ibudo/WorkspaceTabActionRuntimeHandlers.swift`
  Owns workspace-tab navigation focus restoration.
- Modify: `Ibudo/Navigation/ToolPaneNavigationBroker.swift`
  Owns tool-pane edge navigation handoff into Ibudo pane focus.
- Test: `IbudoTests/FocusTransitionCoordinatorTests.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapNavigationTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests+PaneActions.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests+PaneOperations.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests+RuntimeSetup.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`
- Test: `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`
- Test: `IbudoTests/PaneContentRendererTests.swift`
- Test: `IbudoTests/TerminalRuntimeBootstrapTests.swift`
- Test: `IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift`
- Test: SwiftPM pane-runtime tests under `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/`
- Test: SwiftPM command/router tests under `SwiftPMTests/IbudoCommandsSwiftPMTests/`

## Task 1: Add A Pane Focus Entrypoint Inventory And Regression Tests

**Goal:** Make the remaining focus-entrypoint surface visible and pin current expected behavior before rewiring.

**Files / Ownership:**

- Modify: `IbudoTests/FocusTransitionCoordinatorTests.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapNavigationTests.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapTests+PaneActions.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`
- Modify: `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`
- Discovery: production hits from:

```sh
rg -n --glob '*.swift' 'terminalRuntimeRegistry\.focus|registry\.focus\(|focusPaneContent\(|performFocus\(|performFocusAdjacent|performFocusInSlot|setKeyboardFocusedPaneContentID|splitTabBar\(.*didFocusPane|focusCurrentRuntimeTerminal|focusSelectedTerminal' Ibudo IbudoAppShell IbudoPaneRuntime
```

**Contract Delta:**

- Add regression coverage for:
  - `pane.focus` claims keyboard ownership through the coordinator.
  - `pane.focus_in_slot` claims keyboard ownership for the resolved target pane.
  - adjacent pane focus claims keyboard ownership for the resolved target pane.
  - Bonsplit user focus callback claims keyboard ownership through the coordinator.
  - a non-terminal pane body focus produces `paneKeyboardFocused == true`, `terminalFocused == false`, and a visible red bar.
  - failed focus does not leave `setKeyboardFocusedPaneContentID` set to a pane.
- No production behavior changes in this task unless a tiny test seam is needed.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests
just focused-test IbudoUnitTests IbudoUnitTests/AppShellBonsplitLayoutAdapterTests
```

Expected red evidence is acceptable for newly covered missing coordinator paths. Existing unrelated tests must remain green.

**Implementation Guidance:**

- Prefer fake coordinator dispatchers and presentation updaters for unit tests.
- Use component runtime tests where the evidence requires action dispatch, Bonsplit surface, and terminal runtime registry together.
- Keep tests generic across pane kinds; do not make this a terminal-only or snippets-only phase.

**Do Not Change:**

- Do not rename action IDs.
- Do not change production focus behavior before tests identify the expected transition.

**Replan If:**

- Current Bonsplit delegate callbacks cannot expose whether a focus event was user-originated versus programmatic. Add the smallest explicit callback reason before broader rewiring.

## Task 2: Split Selected Pane Mutation From Keyboard Focus Claim

**Goal:** Remove the misleading store-level "focus" entrypoint for selected/current pane mutation so Phase 7 can route keyboard focus through the coordinator without confusing it with durable pane selection.

**Files / Ownership:**

- Modify: `IbudoPaneRuntime/WorkspaceTabs/PaneFocusReducer.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Modify: pane-runtime SwiftPM tests that call `focusPaneContent` or `PaneFocusReducer.focus`
- Modify: projection and surface call sites that only need selected/current pane writes

**Contract Delta:**

- Preferred shape; adapt to existing conventions if the blast radius argues for a narrower name:
  - `PaneFocusReducer` becomes `PaneSelectionReducer`, or its selecting operation is renamed.
  - `WorkspaceTabStore.focusPaneContent` becomes `selectPaneContent`.
  - `PaneFocusResult` becomes a selected-pane result type, or its cases are renamed only if needed to avoid ambiguity.
- The renamed API still updates:
  - `selectedPaneContentID`
  - `lastFocusedTerminalLikePaneContentID`
  - `focusHistory`
  - layout selection synchronization
  - lifecycle/trace records currently produced by store selection
- The renamed API does not imply AppKit first responder ownership or red-bar presentation.

**Required Evidence:**

```sh
swift test --filter IbudoPaneRuntimeSwiftPMTests.PaneFocusReducerSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceTabStoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.PaneOperationSwiftPMTests
git diff --check
```

**Implementation Guidance:**

- This task is a semantics-preserving rename unless tests reveal a real focus bug.
- If a full type rename creates too much churn, first rename the public store method and local variables, then leave reducer type renaming for a follow-up only if no production ambiguity remains.
- Keep decode-only legacy names out of this task.

**Do Not Change:**

- Do not alter focus history order.
- Do not alter pane close fallback order.
- Do not update Bonsplit red-bar presentation in this task.

**Replan If:**

- The store method is part of an external public API consumed outside this repository. If so, keep a deprecated adapter at the boundary and route internal code through selected/current vocabulary.

## Task 3: Introduce A Non-Recursive Coordinator Pane Focus Executor

**Goal:** Let public pane focus actions call the coordinator without the coordinator dispatching those same public actions back into itself.

**Files / Ownership:**

- Modify: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/PaneActionRuntimeDispatch.swift`
- Modify: `Ibudo/PaneActionRuntimeHandlers.swift`
- Test: `IbudoTests/FocusTransitionCoordinatorTests.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift`

**Contract Delta:**

- Replace the current runtime wiring where coordinator `dispatchPaneFocus` dispatches public `pane.focus`.
- Add or extract a low-level pane focus executor that:
  - selects the requested tab/content in Bonsplit
  - writes selected/current pane state through the selected-pane store API
  - updates terminal runtime focus only for terminal-like panes
  - returns success/failure and the applied pane ID
- Coordinator `focusPane` remains the public internal focus-owner boundary and records:
  - restored/applied owner
  - `pane.focused.*`
  - `route.pane_keyboard_focused`
  - `route.terminal_focused`
  - diagnostic code on failure
- Public action handlers can call coordinator without recursion.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests
```

**Implementation Guidance:**

- Preferred adaptable shape: introduce a runtime-local `PaneFocusExecutor` or closure instead of putting Bonsplit registry knowledge into `FocusTransitionCoordinator`.
- Keep coordinator ignorant of Bonsplit internals; it should know only that a pane focus claim succeeded or failed.
- Preserve `ActionDispatchReceipt(actionID:)` values for stable public actions.

**Do Not Change:**

- Do not remove `pane.focus` or adjacent action IDs.
- Do not move generic pane operation code into the coordinator.
- Do not let coordinator call `ActionDispatcher.dispatch("pane.focus")` after public actions are routed into coordinator.

**Replan If:**

- Dependency order makes coordinator injection into pane action handlers cyclical. Break the cycle with a provider closure or a small protocol instead of using global mutable state.

## Task 4: Route Public Pane Focus Actions Through The Coordinator

**Goal:** Stable pane focus action IDs become coordinator-owned keyboard-focus claims.

**Files / Ownership:**

- Modify: `Ibudo/PaneActionRuntimeHandlers.swift`
- Modify: `Ibudo/PaneActionRuntimeDispatch.swift`
- Modify: `Ibudo/PaneActionRuntimeAvailability.swift`
- Modify: `Ibudo/Navigation/ToolPaneNavigationBroker.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapNavigationTests.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+ViewMenu.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ShortcutRouterSwiftPMTests.swift`

**Contract Delta:**

- `pane.focus` resolves its target from payload/context exactly as before, then claims focus via coordinator.
- `pane.focus_in_slot` resolves the target pane without painting focus first, then claims focus via coordinator.
- Adjacent focus actions resolve the target pane or tool-pane navigation outcome, then claim focus via coordinator when the result is an Ibudo pane.
- Availability remains based on selected/current/delivery target facts and surface reachability, not native-input keyboard ownership, unless the shortcut router has already blocked pane keymap contexts.
- A native input over a selected pane still prevents pane-keymap shortcut routing.
- Explicit menu/local-control actions may still target selected/delivery panes, but successful focus actions must make the target pane the keyboard owner.

**Required Evidence:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/CommandRoutingLaunchBootstrapTests
swift test --filter IbudoCommandsSwiftPMTests.ShortcutRouterSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.PaneActionSwiftPMTests
```

Expected coverage:

- Focus action under pane keyboard owner dispatches and updates route facts.
- Focus action from explicit menu/local-control target dispatches and updates route facts.
- Native input focused over selected pane still blocks pane keymap shortcuts.
- Adjacent focus at edge reports the same unavailable/edge diagnostics as before.

**Implementation Guidance:**

- Add target-resolution helpers to `BonsplitWorkspaceTabSurface` if needed, for example to resolve slot or adjacent target before mutation.
- Preserve tool-pane navigation broker behavior for nvim/tmux in-pane moves; only the handoff back into an Ibudo pane should claim Ibudo pane focus.
- Keep action result IDs stable even if the underlying coordinator records a different focus reason.

**Do Not Change:**

- Do not change shortcut default bindings.
- Do not change local-control allowlist behavior.
- Do not let selected/current pane become keyboard owner merely because a pane action is available.

**Replan If:**

- Focus-in-slot or adjacent target resolution cannot be separated from mutation with current Bonsplit APIs. In that case, add a surface method that returns the applied target and let the coordinator wrap that mutation exactly once.

## Task 5: Route Bonsplit User Focus And Surface Operations Through The Coordinator

**Goal:** Mouse/user focus inside Bonsplit and focus-producing pane surface operations claim keyboard ownership through the same coordinator path as actions.

**Files / Ownership:**

- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+Delegate.swift`
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+PaneOperations.swift`
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+LayoutSync.swift`
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Test: `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`
- Test: `IbudoTests/PaneContentRendererTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`

**Contract Delta:**

- Bonsplit user focus callback resolves the pane content ID and asks the coordinator to claim pane focus with reason `.bonsplitUserFocus` or the existing equivalent.
- Programmatic focus performed as part of coordinator execution must not recursively re-enter user-focus handling.
- Split/append/replace/close flows that make a pane the active keyboard owner must use the coordinator path.
- Layout reconciliation may update selected/current pane state, but it must not paint keyboard focus unless the coordinator has approved a pane owner.
- `renderRequest.isKeyboardFocused` remains true only when the coordinator-updated Bonsplit `keyboardFocusedPaneId` matches the rendered pane/tab.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/AppShellBonsplitLayoutAdapterTests
just focused-test IbudoUnitTests IbudoUnitTests/PaneContentRendererTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
```

Manual runtime evidence after implementation:

1. Build and launch `IbudoDebug`.
2. Focus a terminal pane.
3. Click a file-preview pane body.
4. Confirm the file-preview pane keeps the red focus bar.
5. Open snippets filter or command palette.
6. Confirm pane red bar clears while input owns focus.
7. Close the transient surface and confirm focus restores through the coordinator.

**Implementation Guidance:**

- Prefer injecting a coordinator focus-claim closure into `BonsplitWorkspaceTabSurface` rather than importing runtime objects into AppShell.
- Keep `isApplyingProgrammaticFocus` or an equivalent guard to avoid delegate loops.
- If a surface operation only changes selection/current pane for persistence, keep it on selected-pane store APIs and do not claim keyboard focus.

**Do Not Change:**

- Do not change Bonsplit layout conversion.
- Do not change pane split geometry suppression.
- Do not make every selection reconciliation a keyboard-focus claim.

**Replan If:**

- Runtime evidence shows Bonsplit emits user focus callbacks for layout reconciliation or tab selection changes that are not actual keyboard focus intent. Add an explicit origin/reason to those callbacks before proceeding.

## Task 6: Remove App-Level Direct Terminal Runtime Focus Bypasses

**Goal:** No app-level code should call `TerminalRuntimeRegistry.focus(...)` to create pane keyboard ownership unless the coordinator has just approved that pane owner.

**Files / Ownership:**

- Modify: `Ibudo/PaneActionRuntimeDispatch.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/TerminalExitRouter.swift`
- Modify: `Ibudo/WorkspaceTabActionRuntimeHandlers.swift`
- Modify: `Ibudo/Navigation/ToolPaneNavigationBroker.swift`
- Test: `IbudoTests/TerminalRuntimeBootstrapTests.swift`
- Test: `IbudoTests/TerminalRuntime/TerminalRuntimeClosePolicyTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests+RuntimeSetup.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests+PaneOperations.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTmuxTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapNvimTests.swift`

**Contract Delta:**

- Direct terminal runtime focus calls that currently follow pane action/surface selection should move behind the coordinator's successful pane focus executor.
- Shell-exit close, replacement, and survivor restore paths should claim focus through the coordinator when they intentionally restore pane keyboard ownership.
- SSH pane creation and file-preview/open-existing focus paths should claim focus through the coordinator when they put a new/existing pane in keyboard focus.
- Pure terminal runtime internals may keep `registry.focus` when driven by `PaneContentRenderRequest.isKeyboardFocused`.
- Any remaining production `registry.focus` or `terminalRuntimeRegistry.focus` call must be classified as:
  - terminal runtime internal sync from `isKeyboardFocused`
  - coordinator low-level executor
  - test-only/fake

**Required Evidence:**

```sh
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeClosePolicyTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNvimTests
```

Final source audit after this task:

```sh
rg -n --glob '*.swift' 'terminalRuntimeRegistry\.focus|registry\.focus\(' Ibudo IbudoAppShell IbudoPaneRuntime
```

Expected residuals must be only terminal runtime internal sync from `isKeyboardFocused`, coordinator executor code, or explicitly documented test seams. Production app-level bypasses should be gone.

**Implementation Guidance:**

- Treat shell-exit and replacement focus as restore/selection flows that need fresh action context. Build that context from the owning tab/store instead of using selected workspace fallback blindly.
- If a close/replace path cannot build a valid action context, skip keyboard-focus restore and record diagnostics rather than focusing terminal runtime directly.
- Keep terminal runtime blur behavior unchanged unless evidence shows a stale owner.

**Do Not Change:**

- Do not change terminal process exit policy.
- Do not change shell-exit replacement pane creation behavior.
- Do not focus last terminal-like panes when the product behavior is only to preserve delivery context.

**Replan If:**

- Some direct terminal focus call is required by Ghostty/AppKit host lifecycle before the coordinator can exist. Isolate it behind a documented terminal-runtime-internal path and prove it cannot paint Bonsplit focus independently.

## Task 7: Update Diagnostics, Source Audits, And Runtime Trace Evidence

**Goal:** Prove all focus axes now flow from the coordinator and traces explain the result.

**Files / Ownership:**

- Modify: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
- Modify: `IbudoDiagnostics` tests only if trace schema helpers need new expected fields.
- Modify: runtime/component tests that assert route and focus transition trace attributes.
- Modify: `docs/specs/2026-07-06-ibudo-focus-transition-coordinator-design.md`

**Contract Delta:**

- Trace events for pane focus actions and Bonsplit user focus should include:
  - `focus.reason`
  - `focus.owner.restored` or applied owner
  - `pane.focused.id`
  - `pane.focused.kind`
  - `pane.selected.id`
  - `pane.delivery_target.id`
  - `route.pane_keyboard_focused`
  - `route.terminal_focused`
  - `diagnostic.code`
- `pane.focused.*` must be null for native input, command palette, composer, modal, and no owner.
- Spec Phase 7 notes should record which residual focus names are intentionally stable external action IDs, terminal-runtime internals, or true keyboard-owner diagnostics.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
swift test --filter IbudoDiagnosticsSwiftPMTests.FocusTransitionTraceRecorderSwiftPMTests
git diff --check
```

Manual trace check after exercising terminal focus, file-preview focus, snippets input focus, and palette restore:

```sh
jq -r 'select(.name | startswith("focus.transition")) | [.endedAt, .name, .attributes["focus.reason"], .attributes["focus.owner.restored"], .attributes["pane.focused.id"], .attributes["pane.selected.id"], .attributes["pane.delivery_target.id"], .attributes["route.pane_keyboard_focused"], .attributes["route.terminal_focused"], .attributes["diagnostic.code"]] | @tsv' ~/Library/Logs/IbudoDebug/runtime.trace.ndjson
```

**Implementation Guidance:**

- Keep trace fields additive or semantically compatible unless tests prove a rename is already required by Phase 6 vocabulary cleanup.
- Prefer testing trace attributes with in-memory trace sinks before relying on manual logs.

**Do Not Change:**

- Do not remove legacy trace fields that external diagnostics still read unless the spec explicitly says Phase 7 owns that deletion.

**Replan If:**

- Trace consumers outside this repo require old semantics for `pane.focused.*`. In that case, add new fields and keep old fields deprecated with explicit null behavior when no pane owns focus.

## Final Verification

Run these before claiming Phase 7 complete:

```sh
git diff --check
swift test --filter IbudoCommandsSwiftPMTests.ShortcutRouterSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.PaneActionSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.PaneFocusReducerSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceTabStoreSwiftPMTests
swift test --filter IbudoDiagnosticsSwiftPMTests.FocusTransitionTraceRecorderSwiftPMTests
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
just focused-test IbudoUnitTests IbudoUnitTests/PaneContentRendererTests
just focused-test IbudoUnitTests IbudoUnitTests/AppShellBonsplitLayoutAdapterTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeClosePolicyTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNvimTests
just swiftpm-test
just unit-test
just component-test
just integration-test
```

Final source audits:

```sh
rg -n --glob '*.swift' 'terminalRuntimeRegistry\.focus|registry\.focus\(' Ibudo IbudoAppShell IbudoPaneRuntime
rg -n --glob '*.swift' 'focusPaneContent\(|PaneFocusReducer\.focus|performFocus\(|performFocusAdjacent|performFocusInSlot' Ibudo IbudoAppShell IbudoPaneRuntime
```

Expected residuals:

- stable external action IDs such as `pane.focus`
- true coordinator-owned pane focus entrypoints
- selected/current pane APIs with selected/current naming
- terminal-runtime-internal focus sync that is driven by `isKeyboardFocused`
- tests and fakes

Manual runtime verification:

1. Build and launch `IbudoDebug`.
2. Focus a terminal pane with the mouse.
3. Open snippets, click the filter, and type.
4. Confirm no pane red bar remains while the filter owns keyboard focus.
5. Close snippets and confirm focus restores through the coordinator.
6. Click a file-preview pane body and confirm the red bar stays on the file-preview pane.
7. Use `pane.focus_left/right/up/down` shortcuts from a pane owner and confirm the red bar moves only after the target pane owns focus.
8. Open and close command palette from terminal, file-preview, and native-input owners.
9. Inspect `~/Library/Logs/IbudoDebug/runtime.trace.ndjson` with the `jq` command from Task 7.

Completion criteria:

- Public pane focus actions route through the coordinator.
- Bonsplit user focus routes through the coordinator.
- App-level direct terminal runtime focus bypasses are removed or explicitly classified as terminal-runtime internal sync.
- Store-selected pane state and keyboard-owner state cannot be confused by API names or trace evidence.
- The red pane focus bar appears only for the singular pane keyboard owner.
