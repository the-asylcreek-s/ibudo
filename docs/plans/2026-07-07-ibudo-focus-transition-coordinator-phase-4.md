# Ibudo Focus Transition Coordinator Phase 4: Restore Closure Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Make command-palette and right-sidebar close restore the last legitimate focus owner through the coordinator, without direct terminal focus or fake pane focus.

**Architecture:** Phase 4 does not redesign focus ownership. It hardens the restore paths that now depend on Phase 3's singular owner model and non-terminal pane focus anchor. Command palette and right sidebar must capture restore intent, validate the target at close time, claim a real focus holder, update Bonsplit focus presentation only after a successful claim, and emit enough trace data to prove skipped or fallback restores.

**Tech Stack:** Swift 6, AppKit, SwiftUI, XCTest, SwiftPM tests, XcodeGen, Bonsplit, IbudoAppShell, IbudoCommands, IbudoPaneRuntime, IbudoDiagnostics, `just`.

**Source Spec:** `docs/specs/2026-07-06-ibudo-focus-transition-coordinator-design.md`

---

## Phase 4 Scope

Phase 4 is limited to restore correctness after transient surfaces close:

- command palette open/close
- right sidebar close
- valid pane restore, including non-terminal panes
- valid terminal restore through pane focus before terminal runtime focus
- valid native text input restore when the captured responder is still usable
- stale native input fallback to the best previous pane target
- diagnostics for restore applied, skipped, stale, or failed paths

Do not broaden this phase into naming cleanup for every `focusedPane` call site. That belongs to a later migration unless a restore path cannot be made correct without a small local naming fix.

## Hard Invariants

- One window has at most one keyboard focus owner.
- The Bonsplit red bar means real focus.
- Palette restore and sidebar restore must not paint a pane as focused unless a real pane focus claim succeeded.
- Terminal-like restore must go through pane focus first, then terminal runtime focus through the existing dispatch path.
- Native input restore must only restore a still-valid responder in the original window.
- Stale or invalid native input restore must fall back to a valid pane target or no-op with diagnostics.
- Selected pane and delivery target may guide fallback, but they are not proof of current keyboard focus.

## Local Command Policy

- Do not commit unless explicitly asked.
- Run Xcode tests through `just focused-test ...`; the recipe carries shared DerivedData, serial flags, and `-enableCodeCoverage NO`.
- Use SwiftPM filters for pure package tests.
- If adding, moving, or deleting Xcode target files, update `project.yml` and run `just generate`.
- Keep tests focused. Do not add broad hosted UI automation unless traces and unit/component tests cannot prove the restore behavior.
- Do not leave disposable build artifacts under `/private/tmp`.

## Repo Reconciliation

- `FocusTransitionCoordinator` already owns `captureCurrentFocus`, `restore`, `focusPane`, `routeContext`, stale native-input fallback, and focus presentation updates.
- `CommandPaletteController` already captures `openedFocusSnapshot` on open and asks the coordinator to restore it on close when present.
- `AppShellRightSidebarFocusRestorer` currently restores `openedContext.focusedPane` through `FocusTransitionCoordinator.focusPane` when a coordinator is installed, and falls back to a `pane.focus` action otherwise.
- `ActionContextSnapshot` already carries `focusedPane`, `selectedPane`, `deliveryTargetPane`, and `lastTerminalLikePane`.
- Phase 3 added a non-terminal Bonsplit `PaneInteractionFocusView` anchor so file/preview pane body focus can become real AppKit first responder.
- `FocusTransitionCoordinator.fallbackPaneID` already considers `deliveryTargetPane`, `selectedPane`, `focusedPane`, then `lastTerminalLikePane`.
- `RuntimeLaunchBootstrap` wires `FocusTransitionCoordinator` and `focusPresentationUpdater`.

## File / Ownership Map

- Modify: `IbudoAppShell/Focus/FocusSnapshot.swift`
  Owns captured restore facts and whether a snapshot has enough information to restore or fallback.
- Modify: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
  Owns restore validation, fallback ordering, restored owner classification, focus presentation updates, and restore traces.
- Modify: `IbudoAppShell/CommandPalette/CommandPaletteController.swift`
  Owns palette open/close lifecycle and must not restore focus outside the coordinator when a snapshot exists.
- Modify: `IbudoAppShell/AppChrome/AppShellRightSidebarFocusRestorer.swift`
  Owns right-sidebar close restore target selection.
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
  Only if sidebar open/close needs a richer captured restore context than the current opened action context.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Only if restore needs context-scoped focus presentation updates instead of selected-tab global updates.
- Test: `IbudoTests/FocusTransitionCoordinatorTests.swift`
  Proves restore owner, fallback, stale native responder, non-terminal pane, and trace behavior.
- Test: `IbudoTests/CommandPaletteControllerTests.swift`
  Proves palette delegates restore exactly once and clears focus presentation while open.
- Test: `IbudoTests/AppShellRightSidebarFocusRestorerTests.swift`
  Proves sidebar close restores the right pane target and skips stale tab contexts.
- Test: `IbudoTests/AppShortcutMonitorTests.swift`
  Run if route-context assertions are touched.
- Test: `IbudoTests/PaneContentRendererTests.swift` and `vendor/bonsplit/Tests/BonsplitTests/BonsplitTests.swift`
  Run if pane focus anchor or Bonsplit presentation behavior changes.

## Task 1: Add Restore Matrix Tests

**Goal:** Capture the expected restore behavior before production edits.

**Files / Ownership:**

- Modify: `IbudoTests/FocusTransitionCoordinatorTests.swift`
- Modify: `IbudoTests/CommandPaletteControllerTests.swift`
- Modify: `IbudoTests/AppShellRightSidebarFocusRestorerTests.swift`

**Contract Delta:**

- Palette close from a terminal pane dispatches pane focus for that terminal pane and records restored owner `terminal`.
- Palette close from a file/preview pane dispatches pane focus for that non-terminal pane and records restored owner `pane`.
- Palette close from a valid native text input restores the captured responder and clears pane presentation.
- Palette close from a stale native text input falls back to `deliveryTargetPane`, then `selectedPane`, then compatibility `focusedPane`, then `lastTerminalLikePane`.
- Right-sidebar close uses the best opened pane target, not only `openedContext.focusedPane`.
- Right-sidebar close skips restore when the opened workspace tab no longer matches the current workspace tab.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteControllerTests
just focused-test IbudoUnitTests IbudoUnitTests/AppShellRightSidebarFocusRestorerTests
```

Expected red evidence before implementation is acceptable if a missing behavior is being covered for the first time. Existing passing behavior must stay passing.

**Implementation Guidance:**

- Prefer recording dispatcher calls and presentation updates over hosting a full window when possible.
- For native text input restore, use an AppKit window and responder only where coordinator validation depends on real `NSWindow.makeFirstResponder`.
- Keep right-sidebar tests action-context based; do not introduce UI hosting unless `AppShellView` open/close capture changes.

**Do Not Change:**

- Do not change production code in this task except test helpers.
- Do not assert snippets-specific behavior.

**Replan If:**

- A restore expectation cannot be represented without a stable pane focus anchor. Add the smallest focused seam to observe the pane focus claim before writing broader tests.

## Task 2: Make Sidebar Restore Use Restore Targets, Not Compatibility Focus Only

**Goal:** Closing the right sidebar restores the pane that was a legitimate opened target even when `focusedPane` is nil because an input owned keyboard focus.

**Files / Ownership:**

- Modify: `IbudoAppShell/AppChrome/AppShellRightSidebarFocusRestorer.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift` only if capture timing needs adjustment.
- Test: `IbudoTests/AppShellRightSidebarFocusRestorerTests.swift`

**Contract Delta:**

- The restore candidate order for sidebar close is:
  1. `openedContext.deliveryTargetPane`
  2. `openedContext.selectedPane`
  3. `openedContext.focusedPane`
  4. `openedContext.lastTerminalLikePane`
- Restore only if the opened and current workspace tab IDs still match.
- If the chosen pane no longer exists or dispatch rejects focus, the coordinator records failed pane restore and Bonsplit focus presentation is cleared or left unchanged according to the existing coordinator failure behavior.
- The fallback non-coordinator path should dispatch `pane.focus` for the same chosen pane when possible.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/AppShellRightSidebarFocusRestorerTests
```

Add assertions for:

- focused pane restore remains supported
- selected/delivery pane restore works when `focusedPane == nil`
- tab mismatch still skips restore

**Implementation Guidance:**

- Add a small private target-selection helper on `AppShellRightSidebarFocusRestorer`.
- Keep all restore requests flowing through `FocusTransitionCoordinator.focusPane` when a coordinator exists.
- Use `PaneActionContext.id` for pane requests. Do not infer pane kind from IDs.

**Do Not Change:**

- Do not change sidebar presentation, sizing, or snippets panel state.
- Do not make sidebar close restore if the user changed workspace tab while the sidebar was open.

**Replan If:**

- The opened context lacks selected/delivery target in real runtime. Fix `currentActionContext` projection in a separate small slice before changing sidebar restore semantics.

## Task 3: Harden Palette Restore Around Native Inputs And Non-Terminal Panes

**Goal:** Palette close restores the captured owner when valid and falls back predictably when invalid, including non-terminal panes.

**Files / Ownership:**

- Modify: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
- Modify: `IbudoAppShell/Focus/FocusSnapshot.swift` only if the snapshot needs a clearer fallback helper.
- Test: `IbudoTests/FocusTransitionCoordinatorTests.swift`
- Test: `IbudoTests/CommandPaletteControllerTests.swift`

**Contract Delta:**

- `FocusTransitionCoordinator.restore` remains the only restore path for palette snapshots.
- Native input restore succeeds only when the captured responder or field-editor owner is still in the original window and `makeFirstResponder` accepts it.
- Stale or rejected native input restore falls back to the best pane target and claims real pane focus through `dispatchPaneFocus`.
- Non-terminal pane restore must be classified as `.pane` and update focus presentation to that pane only after dispatch succeeds.
- Terminal pane restore must be classified as `.terminal` and use the same pane dispatch path that later focuses terminal runtime.
- Restore skipped states must emit a diagnostic code.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteControllerTests
```

Expected trace attributes in tests:

- `focus.owner.restored = native_text_input` with `pane.focused.id = null` for valid native restore
- `focus.owner.restored = pane` for non-terminal pane restore
- `focus.owner.restored = terminal` for terminal restore
- stale native input fallback records the stale/rejected reason or a pane restore failure reason

**Implementation Guidance:**

- Prefer extracting fallback selection into one helper shared by native stale fallback and pane restore.
- Do not add strong long-lived responder references beyond the existing snapshot lifecycle.
- If first responder is a field editor, preserve the existing field-editor owner targeting behavior.

**Do Not Change:**

- Do not reintroduce direct terminal runtime restore from `CommandPaletteController`.
- Do not update Bonsplit presentation before focus dispatch succeeds.
- Do not let palette close restore focus while the palette remains open.

**Replan If:**

- Valid native input restore cannot be proven with the current snapshot because SwiftUI recreates the field owner. In that case, keep native restore best-effort and make stale fallback explicit with diagnostics.

## Task 4: Scope Focus Presentation Updates To The Restore Context

**Goal:** Restore should update the Bonsplit surface for the restored context, not whichever tab happens to be globally selected at callback time.

**Files / Ownership:**

- Modify: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/FocusTransitionCoordinatorTests.swift`
- Test: component runtime tests only if the runtime wiring changes require hosted registry evidence.

**Contract Delta:**

- Focus presentation updates caused by restore carry enough context to resolve the intended workspace tab surface.
- Updating pane presentation for a restored pane should not accidentally target a different selected tab.
- Clearing pane presentation for native input, command palette, composer, modal, or none should still apply to the active surface for the relevant window/tab.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
```

Add a focused unit test if the updater signature changes, proving the coordinator passes the action context or workspace tab ID alongside the pane ID.

**Implementation Guidance:**

- Preferred adaptable shape: change `FocusPresentationUpdater` from `(PaneContentID?) -> Void` to a context-aware callback such as `(PaneContentID?, ActionContextSnapshot) -> Void` or `(PaneContentID?, WorkspaceTabID?) -> Void`.
- Keep the public coordinator API narrow; do not leak Bonsplit registry details into coordinator logic.
- If the current selected-tab updater is proven safe for single-window Phase 4, document that in tests or comments and defer this task.

**Do Not Change:**

- Do not change Bonsplit pane IDs or pane-content ID mapping.
- Do not change tab selection as a side effect of clearing presentation.

**Replan If:**

- Runtime surface registry cannot resolve a surface from the restore context. Split context-scoped presentation wiring into its own phase and keep Phase 4 focused on restore correctness.

## Task 5: Tighten Restore Diagnostics

**Goal:** Runtime traces explain why restore applied, fell back, skipped, or failed.

**Files / Ownership:**

- Modify: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
- Modify: `IbudoDiagnostics/FocusTransitionTraceRecorder.swift` only if recorder tests require new helpers.
- Test: `IbudoTests/FocusTransitionCoordinatorTests.swift`
- Test: `SwiftPMTests/IbudoDiagnosticsSwiftPMTests/FocusTransitionTraceRecorderSwiftPMTests.swift` only if recorder contract changes.

**Contract Delta:**

- Restore requested/applied traces include:
  - `focus.reason`
  - `focus.owner.captured`
  - `focus.owner.restored`
  - `appkit.first_responder.class`
  - `pane.focused.id` only when restored owner is pane/terminal
  - `pane.selected.id`
  - `pane.delivery_target.id`
  - diagnostic code for stale, rejected, skipped, missing, or failed restore
- No trace row may imply a pane is focused while the restored/current owner is native input, command palette, composer, modal, or none.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
```

Run this source scan and inspect every production match:

```sh
rg -n '"pane\.focused\.(id|kind)"' Ibudo IbudoAppShell IbudoDiagnostics
```

Every production emission of `pane.focused.*` must be guarded by actual pane or terminal ownership, or must be replaced by selected/delivery target fields.

**Implementation Guidance:**

- Prefer additive attributes over renaming event names.
- Keep diagnostics bounded and avoid logging user text, queries, file contents, command text, or arbitrary paths.

**Do Not Change:**

- Do not remove existing trace event names without updating recorder tests and known readers.

**Replan If:**

- Existing downstream trace consumers require current `pane.focused.*` behavior for selected pane. Keep compatibility fields null-safe and add explicit selected/delivery fields.

## Task 6: Manual Runtime Restore Evidence

**Goal:** Prove the restore behavior in `IbudoDebug`, not just unit tests.

**Files / Ownership:**

- No required source changes.
- Runtime trace: `/Users/asyl/Library/Logs/IbudoDebug/runtime.trace.ndjson`.

**Contract Delta:**

- Command palette closes from terminal and restores terminal focus.
- Command palette closes from file/preview pane and restores that pane focus anchor.
- Command palette closes from native input and restores that input when still valid.
- If the native input owner is stale, restore falls back to the selected/delivery pane with a diagnostic.
- Right-sidebar close from a native-input-owned sidebar restores the opened pane target when still in the same tab.

**Required Evidence:**

```sh
just build-debug-app
```

Manual scenario:

1. Launch `IbudoDebug`.
2. Focus a terminal pane, open and close command palette, confirm terminal receives typing.
3. Focus a file/preview pane body, open and close command palette, confirm the file/preview pane keeps the red focus bar.
4. Focus a snippets/native input, open and close command palette, confirm the input regains text focus if still present.
5. Focus a snippets/native input, close the sidebar, confirm focus returns to the opened pane target if the tab did not change.
6. Repeat a stale-input case if practical by closing/hiding the input surface before palette restore.

Trace query:

```sh
jq -R -r '
  fromjson?
  | select(type == "object")
  | select((.name // "") | startswith("focus.transition"))
  | [.endedAt,
     .name,
     .attributes["focus.reason"],
     .attributes["focus.owner.captured"],
     .attributes["focus.owner.restored"],
     .attributes["diagnostic.code"],
     .attributes["appkit.first_responder.class"],
     .attributes["pane.focused.id"],
     .attributes["pane.selected.id"],
     .attributes["pane.delivery_target.id"]]
  | @tsv
' /Users/asyl/Library/Logs/IbudoDebug/runtime.trace.ndjson | tail -n 160
```

**Do Not Change:**

- Do not clear local state or reset user data as part of proving this behavior.

**Replan If:**

- Tests pass but runtime traces show native input first responder with pane focus.
- File/preview pane restore paints the red bar without `PaneInteractionFocusView` or another real pane anchor becoming first responder.
- Sidebar close restore fights with palette restore or tab selection.

## Final Verification

Run these before claiming Phase 4 complete:

```sh
git diff --check
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteControllerTests
just focused-test IbudoUnitTests IbudoUnitTests/AppShellRightSidebarFocusRestorerTests
just focused-test IbudoUnitTests IbudoUnitTests/AppShortcutMonitorTests
just focused-test IbudoUnitTests IbudoUnitTests/PaneContentRendererTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
swift test --filter IbudoCommandsSwiftPMTests.ActionContextSnapshotSwiftPMTests
swift test --package-path vendor/bonsplit --filter BonsplitTests.testPaneBodyClickClaimsResponderAnchorBeforeRequestingFocus
just build-debug-app
```

If diagnostics recorder contract changes, also run:

```sh
swift test --filter IbudoDiagnosticsSwiftPMTests.FocusTransitionTraceRecorderSwiftPMTests
```

Manual runtime evidence is required for:

- palette restore from terminal
- palette restore from file/preview pane
- palette restore from native input
- right-sidebar close restore from native input
- stale native input fallback if practical

Completion criteria:

- Command palette and right-sidebar restore use coordinator-owned focus claims.
- Terminal restore goes through pane focus before terminal runtime focus.
- Non-terminal pane restore uses the pane focus anchor and keeps the red bar only after a real focus claim.
- Native input restore is valid-responder only, with fallback or no-op diagnostics otherwise.
- No restore trace reports `pane.focused.*` for a non-pane restored owner.
- Selected/delivery target remains available without pretending to be focus.
