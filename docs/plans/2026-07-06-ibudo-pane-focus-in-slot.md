# Ibudo Pane Focus In Slot Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Add `Ctrl-1` through `Ctrl-9` keybindings that select pane contents by visible tab position inside the focused Bonsplit slot.

**Architecture:** Register a new `WorkspaceTab` action, `pane.focus_in_slot`, with an indexed payload. Route it through the existing action dispatcher into a small Bonsplit app-shell adapter method, then reuse `performFocus(paneContentID:)` so Bonsplit selection, `WorkspaceTabStore` focus, runtime focus, and layout reconciliation stay aligned.

**Tech Stack:** Swift 6, SwiftPM module tests, XCTest, XcodeGen `project.yml`, Bonsplit, `IbudoCommands`, `IbudoStorage`, `IbudoAppShell`, `IbudoPaneRuntime`, `Ibudo` runtime dispatch.

**Source Spec:** `docs/specs/2026-07-06-ibudo-pane-focus-in-slot-design.md`

---

## Repo Reconciliation

- Verified: `IbudoCommands/ShortcutResolution.swift` resolves shortcuts from specific to broad contexts, so a `WorkspaceTab` binding is available under pane contexts without duplicate pane-kind defaults.
- Verified: `IbudoStorage/Configuration/IbudoKeymap.swift` already owns default shortcut bindings, including `cmd-1...cmd-9/cmd-0` for `workspace_tab.goto` and pane operation shortcuts under pane contexts.
- Verified: `IbudoCommands/BuiltInActions.swift` already registers pane focus, movement, arrangement, title, maximize, and workspace-tab navigation descriptors.
- Verified: `IbudoCommands/PaneActionHandlers.swift` is the command-layer handler surface that must grow one availability/handler pair.
- Verified: `Ibudo/PaneActionRuntimeHandlers.swift` wires store-backed pane handlers and traces pane operations.
- Verified: `Ibudo/PaneActionRuntimeAvailability.swift` contains shared focused-pane target resolution using optional `workspace_tab_id` and `pane_id` payloads.
- Verified: `Ibudo/PaneActionRuntimeDispatch.swift` already dispatches `pane.focus` by calling `BonsplitWorkspaceTabSurface.performFocus(paneContentID:)` and then focusing the terminal runtime when needed.
- Verified: `BonsplitWorkspaceTabSurface` owns `paneIDMap`, `tabIDMap`, and known slot records.
- Verified: `BonsplitWorkspaceTabSurface.performFocus(paneContentID:)` already selects the Bonsplit tab, focuses the pane, calls the store focus callback, and reconciles.
- Verified by subagent exploration: vendored Bonsplit already exposes `focusedPaneId`, `tabs(inPane:)`, `selectedTab(inPane:)`, and `selectTab(_:)`; no vendored Bonsplit change is needed.
- Verified by subagent exploration: Bonsplit's private digit shortcut hint treats `9` as "last"; this implementation must not reuse that behavior.
- Verified: `SessionPersistenceCoordinator` has a durable action policy that includes existing focus and pane operation actions.
- Verified: adding new Xcode test files requires `project.yml` plus `just generate`; extending existing test files avoids project regeneration.

## Local Command Policy

- Do not commit unless the user explicitly asks.
- Use TDD for each task where practical: add focused failing evidence, implement the narrow change, rerun the focused evidence.
- Use SwiftPM tests for pure command/keymap coverage.
- Use `just focused-test <scheme> <test-selector>` for Xcode tests so the shared DerivedData path, serial flags, and `-enableCodeCoverage NO` stay consistent.
- If new Xcode test files are added, update `project.yml` and run `just generate`.
- Do not leave disposable `/private/tmp/ibudo-*` artifacts after verification.

## File / Ownership Map

- Modify: `IbudoCommands/PaneActionHandlers.swift`
  Adds `pane.focus_in_slot` availability and handler slots to the command handler surface.
- Modify: `IbudoCommands/BuiltInActions.swift`
  Registers the `pane.focus_in_slot` descriptor with `WorkspaceTab` context, indexed payload validation, and `sideEffects: [.mutatesSession]`.
- Modify: `IbudoStorage/Configuration/IbudoKeymap.swift`
  Adds default `WorkspaceTab` bindings for `ctrl-1` through `ctrl-9`.
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+PaneOperations.swift`
  Adds the same-slot indexed selection adapter and funnels successful targets through `performFocus(paneContentID:)`.
- Modify: `Ibudo/PaneActionRuntimeAvailability.swift`
  Adds strict index availability and preserves existing focused-pane target resolution.
- Modify: `Ibudo/PaneActionRuntimeDispatch.swift`
  Dispatches the indexed action through the app-shell surface and preserves runtime focus behavior.
- Modify: `Ibudo/PaneActionRuntimeHandlers.swift`
  Wires runtime availability, handler, and trace attributes into `PaneActionHandlers.storeBacked`.
- Modify: `Ibudo/SessionPersistenceCoordinator.swift`
  Adds `pane.focus_in_slot` to the durable session action policy.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/PaneActionSwiftPMTests.swift`
  Proves descriptor context, side effects, payload schema, and action catalog coverage.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/EffectiveShortcutMapSwiftPMTests.swift`
  Proves default shortcuts and context precedence behavior.
- Test: `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`
  Proves Bonsplit adapter selection, same-slot visible order, unavailable indexes, and `9` as ninth only.
- Test: `IbudoTests/RuntimeLaunchBootstrapTests+PaneOperations.swift`
  Proves runtime dispatch updates focus across terminal and non-terminal pane contents.
- Test: `IbudoTests/IbudoAppDispatchSupportSessionPersistenceTests.swift`
  Proves session mutation observation records the new action consistently.
- Discovery only: `IbudoCommands/LocalControl/LocalControlAllowlist.swift` and `Ibudo/LocalControl/LocalControlDispatchBridge.swift`
  Check only if implementation accidentally exposes or requires local-control support. Do not add local-control exposure unless evidence shows it is necessary.

## Explicit Non-Goals

- Do not change vendored Bonsplit.
- Do not add `ctrl-0`.
- Do not treat `9` as "last".
- Do not change `cmd-1...cmd-9/cmd-0` workspace-tab navigation.
- Do not implement directional navigation across Bonsplit slots.
- Do not change tmux or nvim navigation behavior.
- Do not change pane move, reorder, split, drag/drop, close, title, or maximize behavior except where tests need setup.
- Do not add keybinding editor UI.
- Do not add local-control exposure unless implementation proves the existing action policy requires it.
- Do not update the central task catalog or completion tracker unless the work is later assigned a tracked catalog task.

## Contract Values

Action ID:

```text
pane.focus_in_slot
```

Action context:

```text
WorkspaceTab
```

Payload:

```text
index: number, required, integer 1 through 9
workspace_tab_id: string, optional
pane_id: string, optional
```

Descriptor side effects:

```text
mutatesSession
```

Default bindings:

```text
ctrl-1 -> pane.focus_in_slot index 1
ctrl-2 -> pane.focus_in_slot index 2
ctrl-3 -> pane.focus_in_slot index 3
ctrl-4 -> pane.focus_in_slot index 4
ctrl-5 -> pane.focus_in_slot index 5
ctrl-6 -> pane.focus_in_slot index 6
ctrl-7 -> pane.focus_in_slot index 7
ctrl-8 -> pane.focus_in_slot index 8
ctrl-9 -> pane.focus_in_slot index 9
```

Unavailable diagnostic codes should stay stable enough for tests:

```text
invalid_pane_slot_index
missing_workspace_tab
missing_focused_pane
missing_pane_surface
pane_not_found
pane_slot_index_not_found
pane_tab_not_found
```

Use existing diagnostic codes when they already describe the failure.

## Dangerous Operations

This feature has no destructive filesystem, database migration, external service,
or process-control operation.

State mutation is limited to selected pane content and focus state inside the
selected workspace tab. Invalid or unavailable dispatch must leave Bonsplit
selection, `WorkspaceTabStore` focus state, runtime focus, and persisted session
state unchanged.

## Observability

Route the handler through existing pane operation tracing in
`PaneActionRuntimeHandlers`. Add bounded trace attributes for the requested
index and, if available after successful resolution, the selected pane content
ID. Do not add new logging infrastructure.

## Task 1: Register The Action And Default Keybindings

**Goal:** `pane.focus_in_slot` exists in the action registry, accepts the correct payload shape, and default shortcuts resolve from `WorkspaceTab`.

**Files / Ownership:**

- Modify: `IbudoCommands/PaneActionHandlers.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Modify: `IbudoStorage/Configuration/IbudoKeymap.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/PaneActionSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/EffectiveShortcutMapSwiftPMTests.swift`

**Contract Delta:**

- Add one action descriptor: `pane.focus_in_slot`.
- Descriptor category should remain pane-oriented, but context must be `WorkspaceTab`.
- Descriptor side effects must include `sideEffects: [.mutatesSession]`.
- Descriptor payload schema must require numeric `index`; optional `workspace_tab_id` and `pane_id` should match existing pane-target payload conventions.
- Default keymap must add `WorkspaceTab` bindings for `ctrl-1` through `ctrl-9`.
- `Workspace` `cmd-1...cmd-9/cmd-0` bindings remain unchanged.
- `TerminalPane`, `SshPane`, `FilePreviewPane`, and other pane-specific contexts may inherit the `WorkspaceTab` binding through existing shortcut lookup order.

**Required Evidence:**

- Red: descriptor/keymap tests fail before implementation.
- Green:

```bash
swift test --filter PaneActionSwiftPMTests
swift test --filter EffectiveShortcutMapSwiftPMTests
```

Expected passing evidence:

- The action catalog contains `pane.focus_in_slot`.
- The action descriptor reports `.mutatesSession` side effects.
- Non-numeric `index` is rejected by action request validation.
- `ctrl-1...ctrl-9` resolve to `pane.focus_in_slot` with payload indexes `1...9`.
- Lookup from a pane-specific active context finds the `WorkspaceTab` binding.
- A pane-specific binding for the same chord remains a conflict under the current shortcut policy.

**Implementation Guidance:**

- Follow the existing `workspace_tab.goto` payload shortcut pattern, but do not copy its `0 == last` behavior.
- Keep index range validation in runtime availability/dispatch; action schema can enforce numeric payload type.
- Extend `PaneActionHandlers.init`, `.unavailable`, and `init(handler:)` consistently.

**Allowed Freedom:**

- If the existing descriptor helper shape makes a separate payload schema cleaner, add one near the existing pane/workspace-tab schemas.

**Do Not Change:**

- Do not remap existing `cmd-*` shortcuts.
- Do not add `ctrl-0`.
- Do not add pane-specific default bindings for this action.

**Replan If:**

- `WorkspaceTab` bindings do not resolve under the pane contexts needed for this behavior.
- Adding the descriptor requires broad action registry or keymap format changes.

## Task 2: Add Same-Slot Bonsplit Adapter Selection

**Goal:** The app-shell surface can select pane content by one-based visible tab index inside the focused Bonsplit slot, without direct store mutation.

**Files / Ownership:**

- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+PaneOperations.swift`
- Test: `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`

**Contract Delta:**

- Add a small adapter method, preferred shape:

```swift
performFocusInSlot(index: Int, from paneContentID: PaneContentID) -> PaneSurfaceOperationResult
```

Preferred shape; adapt to existing naming if a clearer local convention exists.

- Resolve the source Bonsplit pane from `paneContentID`.
- Use `controller.tabs(inPane:)` as the authoritative visible order.
- Convert one-based `index` to zero-based array access.
- Return unavailable without mutation when the index does not exist.
- Map the selected Bonsplit `TabID` through `tabIDMap`.
- Return unavailable without mutation when the selected Bonsplit tab cannot be mapped to a `PaneContentID`.
- Reuse `performFocus(paneContentID:)` for the actual focus transition.

**Required Evidence:**

- Red: adapter tests fail before implementation.
- Green:

```bash
just focused-test IbudoUnitTests IbudoUnitTests/AppShellBonsplitLayoutAdapterTests
```

Expected passing evidence:

- Selecting index `2` in a same-slot stack focuses the second visible tab.
- Selecting index `1` after a same-slot reorder follows Bonsplit visible order, not stale slot-record order.
- Selecting index `9` with fewer than nine pane contents returns unavailable and leaves selection unchanged.
- Selecting index `9` with nine pane contents selects the ninth pane content, not the last by special case.
- A missing `tabIDMap` entry for the selected Bonsplit tab returns unavailable and leaves selection unchanged.

**Implementation Guidance:**

- Build same-slot test stacks with existing harness helpers where possible.
- Do not use Bonsplit private shortcut-hint code.
- Do not call public `focusPane(_:)` after `performFocus`; the existing focus path already handles focus and reconciliation.

**Allowed Freedom:**

- If test setup for nine pane contents is expensive through public split helpers, create a narrow harness helper that appends same-slot pane contents through existing surface APIs.

**Do Not Change:**

- Do not edit `vendor/bonsplit`.
- Do not update `selectedSlotID` or `selectedContentID` directly.
- Do not bypass `reconcile()`.

**Replan If:**

- Bonsplit visible tab order cannot be observed through `tabs(inPane:)`.
- `performFocus(paneContentID:)` cannot safely handle same-slot selection without changing unrelated focus behavior.

## Task 3: Wire Runtime Dispatch, Availability, And Session Mutation

**Goal:** Dispatching `pane.focus_in_slot` through the app action dispatcher updates focused pane content and records the session mutation consistently.

**Files / Ownership:**

- Modify: `Ibudo/PaneActionRuntimeAvailability.swift`
- Modify: `Ibudo/PaneActionRuntimeDispatch.swift`
- Modify: `Ibudo/PaneActionRuntimeHandlers.swift`
- Modify: `Ibudo/SessionPersistenceCoordinator.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests+PaneOperations.swift`
- Test: `IbudoTests/IbudoAppDispatchSupportSessionPersistenceTests.swift`

**Contract Delta:**

- Add strict index extraction for integer values `1...9`.
- Availability must reject missing, fractional, infinite, out-of-range, or absent indexes with `invalid_pane_slot_index`.
- Availability must preserve existing focused-pane target failures: missing workspace tab, missing focused pane, missing pane surface, and missing pane.
- Dispatch must call the new app-shell adapter method.
- Successful dispatch must focus the runtime terminal only when the selected target pane content is terminal-like, following existing `pane.focus` behavior.
- Add `pane.focus_in_slot` to durable session action policy.

**Required Evidence:**

- Red: runtime tests fail before implementation.
- Green:

```bash
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just focused-test IbudoUnitTests IbudoUnitTests/IbudoAppDispatchSupportSessionPersistenceTests
```

Expected passing evidence:

- Dispatching index `2` focuses the second same-slot terminal pane content.
- Dispatching index `2` can focus a non-terminal pane content in the same slot.
- Invalid index payloads are unavailable and do not mutate focused pane content.
- Index `9` is unavailable with fewer than nine same-slot pane contents.
- Session persistence observes `pane.focus_in_slot` as a durable action.

**Implementation Guidance:**

- Mirror `dispatchFocus` rather than `dispatchFocusAdjacent`; this is same-slot selection, not directional navigation.
- Add trace attributes through the existing traced pane handler pattern, including the requested index.
- Keep local-control allowlist unchanged unless tests prove the action is already reachable through a policy that requires explicit handling.

**Allowed Freedom:**

- If runtime terminal focus currently depends on the source pane rather than the target pane, adjust only the narrow helper needed to focus the newly selected terminal-like pane.

**Do Not Change:**

- Do not route through the tool pane navigation broker.
- Do not add `pane.focus_in_slot` to local-control allowlists without evidence and a focused test.
- Do not mutate `WorkspaceTabStore` directly from dispatch.

**Replan If:**

- Runtime dispatch cannot identify the selected target pane after the app-shell adapter succeeds.
- Non-terminal pane focusing requires new pane-kind runtime lifecycle behavior outside this feature.

## Task 4: Verify Cross-Context Shortcut Behavior

**Goal:** The shortcut behaves as a workspace-tab-level pane operation across pane kinds without adding pane-specific override behavior.

**Files / Ownership:**

- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/EffectiveShortcutMapSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ShortcutRouterSwiftPMTests.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift` if runtime shortcut dispatch needs component coverage.

**Contract Delta:**

- `WorkspaceTab` `ctrl-1...ctrl-9` bindings should be found when active contexts include a pane-specific context plus `WorkspaceTab`.
- A pane-specific user binding for the same shortcut should remain a conflict with the `WorkspaceTab` binding until a broader override policy is designed.
- Claimed app shortcuts should not fall through to terminal input.

**Required Evidence:**

- Green:

```bash
swift test --filter EffectiveShortcutMapSwiftPMTests
swift test --filter ShortcutRouterSwiftPMTests
```

Add component keyboard-dispatch evidence only if SwiftPM router coverage does not prove terminal passthrough prevention.

**Implementation Guidance:**

- This task should mostly be tests. Existing resolver behavior should already provide the needed precedence.
- If implementation is needed, keep it inside shortcut resolution/routing; do not special-case `pane.focus_in_slot` in views.

**Allowed Freedom:**

- It is acceptable to keep this as a no-production-code task if Task 1 and Task 3 already produce sufficient coverage.

**Do Not Change:**

- Do not reverse context precedence.
- Do not add special conflict exceptions for pane-specific same-chord bindings.

**Replan If:**

- Existing shortcut routing cannot dispatch `WorkspaceTab` bindings while terminal focus is active.
- Hosted non-terminal panes require surface-specific key interception that is outside the current shortcut router.

## Task 5: Final Verification And Scope Audit

**Goal:** The implementation satisfies the source spec without dragging in unrelated pane, keymap, local-control, or Bonsplit changes.

**Files / Ownership:**

- Verification: production, test, and docs diffs.
- No required source modifications unless earlier tasks reveal a gap.

**Contract Delta:**

- All acceptance-critical checks are green.
- Excluded work remains excluded.
- Dirty files are scoped to the implementation and tests.

**Required Evidence:**

Run:

```bash
swift test --filter PaneActionSwiftPMTests
swift test --filter EffectiveShortcutMapSwiftPMTests
swift test --filter ShortcutRouterSwiftPMTests
just focused-test IbudoUnitTests IbudoUnitTests/AppShellBonsplitLayoutAdapterTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just focused-test IbudoUnitTests IbudoUnitTests/IbudoAppDispatchSupportSessionPersistenceTests
git diff --check
```

Run local-control checks only if the implementation exposes the action through
local control:

```bash
swift test --filter LocalControlAllowlistSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
```

Inspect:

```bash
git status --short
git diff --stat
```

Expected scope audit:

- No files under `vendor/bonsplit` changed.
- No `ctrl-0` binding added.
- No default `TerminalPane`, `SshPane`, `FilePreviewPane`, or other pane-specific binding added for `pane.focus_in_slot`.
- No tmux or nvim navigation files changed.
- No central task catalog or completion tracker changed unless separately requested.

**Implementation Guidance:**

- If a focused command is too broad or slow during iteration, run narrower selectors first, then run the full final list before claiming completion.
- Keep any test helper additions local to existing test files unless a new file is clearly cleaner; if adding new Xcode test files, regenerate the project.

**Allowed Freedom:**

- Add one extra focused test command if implementation touches an unexpected but relevant seam.

**Do Not Change:**

- Do not commit.
- Do not push.
- Do not perform broad format-only changes.

**Replan If:**

- Final verification needs a broad build-system, project membership, or hosted-surface change not anticipated by this plan.
- User visual/runtime acceptance shows the shortcut feels wrong even though tests pass.
