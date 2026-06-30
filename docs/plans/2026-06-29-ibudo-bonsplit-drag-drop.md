# Ibudo Bonsplit Drag Drop Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Wire same-workspace-tab Bonsplit local tab drag/drop gestures into Ibudo's existing pane arrangement actions without enabling URL/file drops, cross-controller drops, or direct Bonsplit layout mutation.

**Architecture:** Bonsplit gains a host-handled local tab-drop request hook that runs before its built-in local mutation checks. Ibudo installs that hook on each `BonsplitWorkspaceTabSurface`, resolves Bonsplit `TabID`/`PaneID` values to Ibudo `PaneContentID`/`PaneSlotID`, and dispatches `pane.reorder_in_slot`, `pane.move_to_slot`, or `pane.split_with_pane`. The existing action handlers remain the only path that mutates Ibudo pane state, Bonsplit layout state, focus, diagnostics, and session persistence.

**Tech Stack:** Swift 6, SwiftUI, Bonsplit Swift package, SwiftPM, XCTest, XcodeGen, `just`, macOS unified logs/runtime trace files.

**Source Spec:** `docs/specs/2026-06-29-ibudo-bonsplit-drag-drop-design.md`

---

## Constraints

- Do not commit unless explicitly requested.
- Keep implementation inside the spec boundary: same-workspace-tab local tab drag/drop only.
- Do not implement cross-controller drops, workspace-tab-to-workspace-tab drops, window-to-window drops, URL drops, file drops, new tab creation from drops, Bonsplit context-menu actions, arbitrary move picker UI, pin/unread/reload/duplicate behavior, new pane types, runtime launch policy changes, persistence model changes, or visual redesign.
- Preserve Ibudo's existing pane action ownership: `IbudoCommands` describes actions, `Ibudo` runtime dispatch performs action handling, `IbudoAppShell` bridges visible Bonsplit surfaces, and Bonsplit owns view-level drag/drop mechanics.
- Preserve Bonsplit `PaneID`/`TabID` as view identities only. They must not become Ibudo product identity.
- Keep Ibudo Bonsplit configuration with `allowTabReordering: false` and `allowCrossPaneTabMove: false`.
- Keep Bonsplit split buttons and context menus hidden in Ibudo.
- Do not add a separate persistence path from Bonsplit delegates. Session writes remain a consequence of successful session-mutating Ibudo action dispatch and reconciliation.
- Rejected drag/drop dispatch must leave Bonsplit layout, Ibudo layout, pane content identity, runtime handles, focus state, display index, and title state unchanged.
- Swift/Xcode/`just` commands should use elevated permissions when the executor environment supports explicit escalation. Use repo `just` recipes, `-enableCodeCoverage NO`, and the shared DerivedData path baked into `justfile`.
- Tests may take at least two minutes. Prefer focused tests while iterating.
- Do not leave large build/test artifacts in `/private/tmp`.
- Preserve unrelated dirty worktree changes. The source spec is an input; this plan does not require modifying it.

## Repo Reconciliation

- Verified source spec exists at `docs/specs/2026-06-29-ibudo-bonsplit-drag-drop-design.md`.
- Verified Bonsplit currently exposes `BonsplitController.ExternalTabDropRequest` and `onExternalTabDrop` in `vendor/bonsplit/Sources/Bonsplit/Public/BonsplitController.swift`.
- Verified Bonsplit does not currently expose `onLocalTabDrop`.
- Verified local tab-strip drops are handled by `TabDropDelegate.performDrop` in `vendor/bonsplit/Sources/Bonsplit/Internal/Views/TabBarView.swift`.
- Verified pane center/edge drops are handled by `UnifiedPaneDropDelegate.performDrop` in `vendor/bonsplit/Sources/Bonsplit/Internal/Views/PaneContainerView.swift`.
- Verified `UnifiedPaneDropDelegate.effectiveZone(for:)` already maps some adjacent-pane terminal edge drops to `.center`; this behavior must be preserved before Ibudo mapping.
- Verified `BonsplitConfiguration` has `allowTabReordering` and `allowCrossPaneTabMove`; Ibudo disables both in `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+Configuration.swift`.
- Verified `BonsplitWorkspaceTabSurface` keeps `paneIDMap`, `tabIDMap`, `contentByID`, `knownSlotRecordsByID`, and a `dispatchAction` closure in `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`.
- Verified `BonsplitWorkspaceTabSurface.installActionMediatedBonsplitRequests()` already installs action-mediated tab select, tab close, pane focus, and pane zoom hooks in `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+ActionRequests.swift`.
- Verified `BonsplitWorkspaceTabSurface` already has operation methods for `performReorderInSlot`, `performMoveToSlot`, and `performSplitWithPane` in `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+PaneOperations.swift`.
- Verified `pane.reorder_in_slot`, `pane.move_to_slot`, and `pane.split_with_pane` are registered action descriptors with session-mutating side effects in `IbudoCommands/BuiltInActions.swift`.
- Verified those action IDs are included in `DurableSessionActionPolicy` in `Ibudo/SessionPersistenceCoordinator.swift`.
- Verified runtime action dispatch maps the three pane arrangement actions to the current surface operation methods in `Ibudo/PaneActionRuntimeDispatch.swift`.
- Verified existing app-shell adapter coverage lives in `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`.
- Verified runtime pane-operation coverage lives in `IbudoTests/RuntimeLaunchBootstrapTests+PaneOperations.swift`, which belongs to the `IbudoComponentTests` scheme through `project.yml`.
- Verified `vendor/bonsplit/Package.swift` has `BonsplitTests` under `vendor/bonsplit/Tests/BonsplitTests`.
- Verified focused Xcode selectors should be target-qualified for this repo recipe, for example `just focused-test IbudoUnitTests IbudoUnitTests/AppShellBonsplitLayoutAdapterTests`.

## File And Ownership Map

- Modify: `vendor/bonsplit/Sources/Bonsplit/Public/BonsplitController.swift`
  Owns public local drop request model and host-handled local drop hook.
- Modify: `vendor/bonsplit/Sources/Bonsplit/Internal/Views/TabBarView.swift`
  Owns tab-strip local drop request creation, handled-drop cleanup, fallback preservation for non-Ibudo consumers, and default-mutation suppression when the host handles the drop.
- Modify: `vendor/bonsplit/Sources/Bonsplit/Internal/Views/PaneContainerView.swift`
  Owns pane center/edge local drop request creation, `DropZone` to local edge mapping, handled-drop cleanup, inactive-surface behavior, and default-mutation suppression when the host handles the drop.
- Test: `vendor/bonsplit/Tests/BonsplitTests/`
  Proves Bonsplit local drop request mapping and handled/unhandled behavior through focused package tests. Preferred file shape is adaptable to existing Bonsplit test style.
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+ActionRequests.swift`
  Owns installation of `onLocalTabDrop`, request mapping into `ActionRequest`s, dispatch-result acceptance rules, no-op handling, and `onExternalTabDrop` rejection.
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
  Owns any small helper visibility needed for local drop mapping without exposing Bonsplit IDs outside the app-shell surface.
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+PaneOperations.swift`
  Discovery/modification target only if existing no-op, focus, rollback, or target-index behavior contradicts the local drop contract.
- Test: `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`
  Proves Ibudo local drop mapping, payloads, rejection behavior, invalid-ID rejection, external-drop rejection, configuration policy, and unchanged mappings on failure.
- Test: `IbudoTests/RuntimeLaunchBootstrapTests+PaneOperations.swift`
  Extends representative runtime evidence for action dispatch, focus, runtime identity, and session persistence through existing pane arrangement actions if current coverage is insufficient.
- Discovery: `Ibudo/PaneActionRuntimeDispatch.swift`
  Confirm current action handlers continue to be the only mutation path; modify only if target-context resolution prevents the spec from being satisfied.
- Discovery: `Ibudo/SessionPersistenceCoordinator.swift`
  Confirm session-mutating policy remains correct; modify only if action IDs are missing.
- Generated/config: `project.yml` and `Ibudo.xcodeproj/project.pbxproj`
  No change is expected for tests added under existing included paths. Update `project.yml` and run `just generate` only if a new test file must join `IbudoComponentTests` or another explicitly enumerated target.
- Do not modify: storage schema/migrations, terminal runtime launch policy, snippet/composer files, URL/file drop hooks, Bonsplit context menus, or app visual design files except where necessary for local drag/drop hook wiring.

## Contract Shapes

Exact public Bonsplit API shape from the spec:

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

Exact Bonsplit hook shape from the spec:

```swift
@ObservationIgnored public var onLocalTabDrop: ((LocalTabDropRequest) -> Bool)?
```

Ibudo action payload contract:

```text
pane.reorder_in_slot:
  workspace_tab_id: String
  pane_id: String
  target_index: Number

pane.move_to_slot:
  workspace_tab_id: String
  pane_id: String
  target_slot_id: String
  target_index: Number? only when Bonsplit supplies a tab-strip insertion index

pane.split_with_pane:
  workspace_tab_id: String
  pane_id: String
  target_slot_id: String
  edge: "left" | "right" | "up" | "down"
```

Drop-zone edge mapping:

```text
DropZone.left   -> LocalTabDropEdge.left  -> edge "left"
DropZone.right  -> LocalTabDropEdge.right -> edge "right"
DropZone.top    -> LocalTabDropEdge.up    -> edge "up"
DropZone.bottom -> LocalTabDropEdge.down  -> edge "down"
DropZone.center -> LocalTabDropRequest.Destination.insert(targetIndex: nil)
```

Dispatch result acceptance:

```text
.succeeded            -> drop handled, default Bonsplit mutation suppressed
.unavailable          -> drop rejected, default Bonsplit mutation suppressed for Ibudo-installed hook
.failed               -> drop rejected, default Bonsplit mutation suppressed for Ibudo-installed hook
.requiresConfirmation -> drop rejected, default Bonsplit mutation suppressed for Ibudo-installed hook
```

For non-Ibudo Bonsplit consumers, returning `false` from `onLocalTabDrop` preserves existing Bonsplit fallback behavior where configuration allows it.

## Stateful Operations And Refusal Behavior

- Local drag/drop can mutate layout, selected tab, focus, terminal runtime focus, and durable session state. The only accepted mutation path is successful dispatch of the existing session-mutating pane arrangement actions.
- If Bonsplit cannot build a valid local request, drag/drop state clears at session end and layout remains unchanged.
- If Ibudo cannot resolve the dragged `TabID`, source `PaneID`, target `PaneID`, source `PaneContentID`, or target `PaneSlotID`, the hook returns handled/rejected behavior that leaves layout unchanged and prevents direct fallback mutation in Ibudo.
- If `dispatchAction` is unavailable or returns `.unavailable`, `.failed`, or `.requiresConfirmation`, Bonsplit layout, Ibudo layout, tab mappings, pane mappings, and runtime ownership remain unchanged.
- No confirmation UI is added. If a pane arrangement action ever requests confirmation, local drag/drop rejects it.
- No filesystem cleanup, schema migration, process shutdown, app reset, URL/file ingestion, or external service write is part of this plan.

## Observability

- Do not add a parallel logging or persistence pipeline for drag/drop.
- Successful representative drops should be observable through existing trace spans:
  - `action.dispatch` with `action.id` equal to `pane.reorder_in_slot`, `pane.move_to_slot`, or `pane.split_with_pane`.
  - `pane.operation.reorder_in_slot`, `pane.operation.move_to_slot`, or `pane.operation.split_with_pane`.
- Rejected dispatch should preserve the `ActionDispatchResult` diagnostic path and leave layout unchanged.
- Runtime trace inspection is a final acceptance aid, not a substitute for automated tests.

## Task 1: Bonsplit Local Drop Request Hook

**Goal:** Bonsplit can report local in-controller tab drops to a host hook before running its built-in local mutation logic.

**Files / Ownership:**

- Modify: `vendor/bonsplit/Sources/Bonsplit/Public/BonsplitController.swift`
- Modify: `vendor/bonsplit/Sources/Bonsplit/Internal/Views/TabBarView.swift`
- Modify: `vendor/bonsplit/Sources/Bonsplit/Internal/Views/PaneContainerView.swift`
- Test: `vendor/bonsplit/Tests/BonsplitTests/`

**Contract Delta:**

- Add `LocalTabDropRequest`, `LocalTabDropRequest.Destination`, `LocalTabDropEdge`, and `onLocalTabDrop`.
- `TabDropDelegate.performDrop` creates `.insert(targetPane:targetIndex:)` for local tab-strip drops when `activeDragTab` or `draggingTab` is present.
- `UnifiedPaneDropDelegate.performDrop` creates `.insert(targetPane:targetIndex: nil)` for center drops and `.split(targetPane:edge:)` for edge drops.
- A hook result of `true` means the host handled the drop; Bonsplit must clear drag indicators and drag state, then return without default mutation.
- A hook result of `false` preserves existing Bonsplit local mutation behavior for non-Ibudo consumers, including configuration gates.
- External transfer payloads continue to use `onExternalTabDrop`, not `onLocalTabDrop`.
- Existing inactive-surface validation remains before host dispatch.
- Existing adjacent-pane zone resolution remains before request creation.

**Required Evidence:**

- Preferred failing evidence before implementation: focused Bonsplit tests showing `onLocalTabDrop` is absent or never called for local tab-strip and pane drops.
- Passing evidence after implementation:
  - `cd vendor/bonsplit && swift test --filter BonsplitTests`
  - Tests prove local same-pane tab-strip, local cross-pane tab-strip, pane center, and pane edge request mapping.
  - Tests prove handled local drops suppress default mutation and clear drag/drop state.
  - Tests prove unhandled local drops preserve existing behavior where configuration allows fallback.
  - Tests prove external transfer payloads still use `onExternalTabDrop`.

**Implementation Guidance:**

- Keep request-model code in the public controller file with the existing external request type.
- Prefer small internal helpers for request construction and drag-state cleanup if direct `DropDelegate` testing is awkward.
- Do not remove or bypass current main-thread synchronization in the delegates.
- Do not broaden file drop handling or external tab transfer behavior.

**Allowed Freedom:**

- The exact Bonsplit test helper shape may adapt to SwiftUI `DropInfo` testability constraints.
- Request construction may be factored into internal pure functions if that produces better tests without changing public API.

**Do Not Change:**

- `onFileDrop`.
- `onExternalTabDrop` semantics.
- `allowTabReordering`, `allowCrossPaneTabMove`, or default configuration values for non-Ibudo consumers.
- Visual drop preview geometry or zone thresholds.

**Replan If:**

- SwiftUI `DropDelegate` cannot be tested without introducing large UI automation and no extractable pure request seam exists.
- Bonsplit cannot distinguish local current-controller drags from external transfer payloads at the point where the hook must run.

## Task 2: Ibudo Surface Mapping And Dispatch

**Goal:** Each `BonsplitWorkspaceTabSurface` installs the local hook and maps Bonsplit local drop requests into existing Ibudo pane arrangement actions.

**Files / Ownership:**

- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+ActionRequests.swift`
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- Discovery/modification target: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+PaneOperations.swift`
- Test: `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`

**Contract Delta:**

- `installActionMediatedBonsplitRequests()` also installs `controller.onLocalTabDrop`.
- The hook resolves the dragged Bonsplit `TabID` through `tabIDMap`.
- The hook resolves target Bonsplit `PaneID` through `paneIDMap`.
- Same-slot `.insert` dispatches `pane.reorder_in_slot`.
- Cross-slot `.insert` dispatches `pane.move_to_slot`.
- Center pane drop is represented as `.insert(targetIndex: nil)` and dispatches `pane.move_to_slot` without `target_index`.
- Edge pane drop dispatches `pane.split_with_pane` with the mapped edge string.
- Missing mappings, missing dispatch, `.unavailable`, `.failed`, and `.requiresConfirmation` reject the drop and preserve state.
- `onExternalTabDrop` is rejected by Ibudo for this work.
- No-op same-slot drops onto the same index or immediately after the same source tab leave layout unchanged. They may skip dispatch or dispatch into the existing no-op action path, but the layout must not change.

**Required Evidence:**

- Preferred failing evidence before implementation: app-shell tests showing no local-drop hook installed or no `pane.*` dispatch for local requests.
- Passing evidence after implementation:
  - `just focused-test IbudoUnitTests IbudoUnitTests/AppShellBonsplitLayoutAdapterTests`
  - Tests assert action IDs and payload fields for same-slot reorder, cross-slot tab-strip move, center move, and all four edge split directions.
  - Tests assert rejected dispatch leaves `mappedTabCount`, `ibudoPaneCount`, controller tab IDs, controller pane IDs, `tabIDMap`, and `paneIDMap` unchanged.
  - Tests assert invalid source `TabID`, invalid source `PaneID`, and invalid target `PaneID` reject without dispatch.
  - Tests assert `controller.onExternalTabDrop` either remains nil or returns false, and does not dispatch Ibudo actions.

**Implementation Guidance:**

- Add surface-level helpers that return `ActionRequest?` or a small internal result type for local drop mapping.
- Keep Bonsplit IDs contained inside `IbudoAppShell`; dispatch payloads use only Ibudo IDs and existing action schemas.
- Use `dispatchAction(request, .none)`; do not add confirmation UX.
- Treat `.succeeded` as accepted. Treat every other result as rejected while suppressing direct Bonsplit fallback in the Ibudo-installed hook.
- Prefer snapshot helpers in tests to compare before/after controller and mapping state.

**Allowed Freedom:**

- Helper names and exact internal result types may adapt to existing app-shell style.
- No-op handling may happen before dispatch or through the existing action handler if evidence proves state remains unchanged.

**Do Not Change:**

- Existing tab select, tab close, pane focus, pane zoom, visible split-right, or visible split-down action hooks.
- Existing surface operation methods unless tests expose a contract violation in no-op, rollback, or focus behavior.
- Bonsplit configuration disabling direct local mutation in Ibudo.

**Replan If:**

- The current `tabIDMap`/`paneIDMap` cannot resolve a request after valid local drag events.
- Existing action payload schemas cannot represent a required drop case without changing action contracts.

## Task 3: Runtime, Focus, Identity, And Persistence Evidence

**Goal:** Representative local drop dispatches use the existing runtime action path and preserve pane content/runtime identity, focus, and durable session behavior.

**Files / Ownership:**

- Test/modify if needed: `IbudoTests/RuntimeLaunchBootstrapTests+PaneOperations.swift`
- Discovery: `Ibudo/PaneActionRuntimeDispatch.swift`
- Discovery: `Ibudo/PaneActionRuntimeHandlers.swift`
- Discovery: `Ibudo/SessionPersistenceCoordinator.swift`
- Discovery: `Ibudo/TerminalRuntimeBootstrap.swift`
- Discovery: `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`

**Contract Delta:**

- Existing `pane.reorder_in_slot`, `pane.move_to_slot`, and `pane.split_with_pane` actions remain the only runtime mutation path.
- Successful move/split/reorder keeps the same `PaneContentID` for moved content.
- Terminal runtime handles remain keyed by the same `PaneContentID`; no duplicate terminal runtime is prepared for moved content.
- Focus follows the moved pane content according to the existing action handler behavior.
- Durable session observation continues to be driven by the three session-mutating actions.
- Divider resize remains Bonsplit-owned geometry reconcile behavior and is not routed through local drop actions.

**Required Evidence:**

- Passing evidence after implementation:
  - `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testRequiredPayloadPaneActionsDispatchThroughSurfaceMethods`
  - Add focused component tests only if existing coverage does not prove identity, runtime-handle, focus, and persistence expectations.
  - If new focused tests are added, run the target-qualified selector for those exact tests.
  - If runtime trace verification is needed after a manual debug run, inspect `~/Library/Logs/IbudoDebug/runtime.trace.ndjson` for the representative `action.dispatch` and `pane.operation.*` spans.

**Implementation Guidance:**

- Prefer extending existing runtime pane-operation tests instead of adding broad hosted UI tests.
- Use current test harness helpers that create split surfaces and record dispatch/session persistence.
- Do not alter runtime action handlers unless app-shell mapping exposes a concrete mismatch.
- If action handlers need adjustment, keep the public action IDs and payload schemas stable.

**Allowed Freedom:**

- The exact test selector may adapt to the final test method names.
- Runtime trace inspection may be skipped if automated component tests prove the dispatch and operation spans through existing tracing helpers.

**Do Not Change:**

- Terminal runtime lifecycle keys.
- Session schema or migration behavior.
- Terminal launch policy.
- Pane close, split-right, split-down, focus-adjacent, move-adjacent, maximize, menu, or shortcut behavior.

**Replan If:**

- Existing action handlers create a new pane content identity for moved content.
- Existing action handlers cannot preserve terminal runtime identity across move/split operations.
- Persistence writes occur from a Bonsplit delegate path instead of action dispatch.

## Task 4: Rejection, Inactive Surface, And Deferred-Work Guardrails

**Goal:** Failure and out-of-scope paths are explicitly blocked without accidental direct mutation or deferred feature creep.

**Files / Ownership:**

- Modify/test: `vendor/bonsplit/Sources/Bonsplit/Internal/Views/TabBarView.swift`
- Modify/test: `vendor/bonsplit/Sources/Bonsplit/Internal/Views/PaneContainerView.swift`
- Modify/test: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+ActionRequests.swift`
- Test: `vendor/bonsplit/Tests/BonsplitTests/`
- Test: `IbudoTests/AppShellBonsplitLayoutAdapterTests.swift`

**Contract Delta:**

- Inactive Bonsplit controllers reject drag validation or drop before Ibudo action dispatch.
- Rejected dispatch clears Bonsplit drag/drop UI state but leaves layout unchanged.
- External tab transfers are rejected by Ibudo.
- URL/file drops remain unmounted/unhandled by Ibudo for this work.
- Bonsplit bundled context menu actions remain hidden.
- Bonsplit direct local mutation remains blocked by Ibudo configuration.

**Required Evidence:**

- `cd vendor/bonsplit && swift test --filter BonsplitTests`
- `just focused-test IbudoUnitTests IbudoUnitTests/AppShellBonsplitLayoutAdapterTests`
- Scoped source scan for deferred work after implementation:

```sh
rg -n "onFileDrop|URL|public\\.file-url|fileURL|\\.file|\\.url|onExternalTabDrop|showContextMenus|allowTabReordering: true|allowCrossPaneTabMove: true" \
  Ibudo IbudoAppShell IbudoTests vendor/bonsplit/Sources/Bonsplit vendor/bonsplit/Tests/BonsplitTests
```

Expected scan interpretation:

- Existing Bonsplit `onFileDrop` declarations may remain.
- Existing `onExternalTabDrop` declarations may remain.
- Ibudo must not newly install URL/file drop handling for this plan.
- Ibudo configuration must still show `allowTabReordering: false`, `allowCrossPaneTabMove: false`, and hidden context menus.

**Implementation Guidance:**

- Keep source scans scoped to production/test/config paths so spec and plan exclusions do not create false positives.
- In tests, compare before/after controller tab/pane IDs and surface mappings for rejected paths.
- Do not add user-facing alerts for rejected drag/drop.

**Allowed Freedom:**

- The exact source scan may be narrowed if it produces unrelated third-party false positives, but it must still cover Ibudo production/test paths and the touched Bonsplit source/test paths.

**Do Not Change:**

- Deferred URL/file-drop hooks.
- Cross-controller drag behavior beyond explicit Ibudo rejection.
- Bonsplit context menu visibility in Ibudo.

**Replan If:**

- Bonsplit cannot clear drag UI state for rejected host-handled drops without also mutating layout.
- Inactive surface rejection cannot be tested without broad UI automation and no lower-level seam exists.

## Task 5: Final Integration Verification

**Goal:** The implementation is complete, coherent, and verifiably inside scope.

**Files / Ownership:**

- Generated/config: `Ibudo.xcodeproj/project.pbxproj` only if `project.yml` target membership changes.
- Discovery: all modified production and test files.

**Contract Delta:**

- All accepted same-workspace-tab local drag/drop behaviors route through Ibudo actions.
- All rejected and deferred behaviors remain non-mutating.
- Existing pane arrangement behavior continues to pass through the runtime/action surface.

**Required Evidence:**

Run the smallest complete set that proves the acceptance criteria:

```sh
cd vendor/bonsplit && swift test --filter BonsplitTests
just focused-test IbudoUnitTests IbudoUnitTests/AppShellBonsplitLayoutAdapterTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testRequiredPayloadPaneActionsDispatchThroughSurfaceMethods
git diff --check
```

If Task 3 adds or renames runtime tests, replace the runtime selector with the exact target-qualified selector for the added tests.

If `project.yml` changes:

```sh
just generate
git diff -- Ibudo.xcodeproj/project.pbxproj project.yml
```

Manual runtime evidence, when automated tests cannot exercise the SwiftUI gesture end-to-end:

```sh
rg '"action.id":"pane.reorder_in_slot"|"action.id":"pane.move_to_slot"|"action.id":"pane.split_with_pane"' \
  "$HOME/Library/Logs/IbudoDebug/runtime.trace.ndjson"
```

Expected final behavior:

- Same-slot tab-strip drop dispatches `pane.reorder_in_slot`.
- Cross-slot tab-strip drop dispatches `pane.move_to_slot`.
- Pane center drop dispatches `pane.move_to_slot`.
- Pane left/right/top/bottom edge drop dispatches `pane.split_with_pane`.
- Rejected dispatch leaves Bonsplit and Ibudo state unchanged.
- Cross-controller drops are rejected.
- URL/file drops remain deferred.
- Divider resize remains Bonsplit-owned geometry reconcile behavior.
- Pane content ID, display index, title state, selected state, runtime identity, and focus behavior survive accepted moves and edge splits.
- Inactive workspace-tab surfaces do not dispatch drag/drop actions.

**Implementation Guidance:**

- Before final reporting, inspect `git status --short` and separate pre-existing dirty files from files changed for this implementation.
- Do not commit unless explicitly requested.
- Remove disposable temporary artifacts created outside the repo.

**Allowed Freedom:**

- Broaden final verification to `just component-test` or `just unit-test` if focused failures suggest cross-suite risk.

**Do Not Change:**

- Deferred feature scope.
- Existing unrelated dirty files.
- Generated project files unless target membership requires regeneration.

**Replan If:**

- Any acceptance-critical behavior can only be proven through broad UI automation.
- Source scans show URL/file drops, cross-controller moves, context menus, or direct Bonsplit mutation were introduced into Ibudo.
- Focus/runtime identity behavior conflicts with existing action handler contracts.

## Final Verification Checklist

- `cd vendor/bonsplit && swift test --filter BonsplitTests` passes.
- `just focused-test IbudoUnitTests IbudoUnitTests/AppShellBonsplitLayoutAdapterTests` passes.
- Runtime pane-operation selector passes with the exact target-qualified test selector used by the implementation.
- `git diff --check` passes.
- If `project.yml` changes, `just generate` has been run and generated project diffs are reviewed.
- Source scan confirms Ibudo did not mount URL/file-drop behavior, did not enable direct Bonsplit local mutation, and did not expose Bonsplit bundled context menus.
- Representative accepted drops produce existing action dispatch and pane-operation trace evidence when manual runtime verification is required.
- `git status --short` is reviewed so unrelated dirty files are preserved and reported separately from this work.
