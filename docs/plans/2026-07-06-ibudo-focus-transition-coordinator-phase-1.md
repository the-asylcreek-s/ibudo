# Ibudo Focus Transition Coordinator Phase 1 Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task
> passing before moving to the next one.

**Goal:** Add read-only diagnostics that expose focus divergence across Bonsplit
visual focus, `WorkspaceTabStore` product focus, terminal runtime focus, AppKit
first responder, command palette ownership, native text input, and shortcut
routing. Phase 1 must not change focus behavior.

**Architecture:** Reuse existing runtime trace infrastructure. Add a narrow
focus-transition trace surface that records enough evidence to prove where focus
ownership diverges before introducing `FocusTransitionCoordinator` behavior.

**Tech Stack:** Swift 6, Foundation, AppKit, Swift Testing, XCTest,
IbudoDiagnostics, IbudoAppShell, IbudoCommands, IbudoTerminalRuntime, Ibudo,
XcodeGen, `just`.

**Source Spec:**
`docs/specs/2026-07-06-ibudo-focus-transition-coordinator-design.md`

---

## Constraints

- Do not commit unless the user explicitly asks.
- Phase 1 is diagnostics only. Do not change focus routing, restore semantics, or
  first-responder behavior.
- Do not introduce `FocusTransitionCoordinator` behavior yet.
- Do not move product pane focus out of `WorkspaceTabStore`.
- Do not change composer target resolution.
- Do not change `input.send_key` target resolution.
- Do not weaken native text input or IME marked-text guards.
- Do not persist focus snapshots.
- Do not add broad UI tests unless focused tests cannot prove the trace contract.
- Add pure tests under `SwiftPMTests/<TargetName>SwiftPMTests/` when the code is
  pure or trace-contract-only.
- Use existing `just` recipes for Xcode checks and keep
  `-enableCodeCoverage NO`.
- Update `project.yml` and run `just generate` only if new Xcode test files need
  target membership.
- Leave unrelated dirty or untracked files untouched.

## Repo Reconciliation

- `RuntimeTraceRecorder` already records NDJSON spans through `startSpan`.
- `RuntimeTraceCategory` already includes `.diagnostics`, `.palette`,
  `.paneLifecycle`, and other categories.
- `PaneLifecycleTraceRecorder` already records `pane.lifecycle.focus`.
- `TerminalRuntimeRegistry` already emits `terminal.lifecycle.focus`.
- `CommandPaletteController` captures `openedContext` and calls an injected
  `restoreFocus` callback.
- `CommandPaletteSearchField` calls `window.makeFirstResponder`.
- `AppShellRouteContextProvider` derives route context from action context,
  command palette state, composer state, first responder, and marked text.
- `ShortcutRouter` already owns pure route precedence.
- Existing runtime/component tests already create in-memory trace sinks.

## File And Ownership Map

- Create or modify: `IbudoDiagnostics/FocusTransitionTraceRecorder.swift`
  - Preferred home for reusable focus diagnostic spans.
  - Use `.diagnostics` unless implementation finds a local convention that
    justifies a new runtime trace category.
- Test: `SwiftPMTests/IbudoDiagnosticsSwiftPMTests/FocusTransitionTraceRecorderSwiftPMTests.swift`
  - Proves event names, statuses, and required attributes.
- Modify: `IbudoAppShell/CommandPalette/CommandPaletteController.swift`
  - Emit palette open/close/action-complete focus diagnostics without changing
    state transitions.
- Modify: `IbudoAppShell/CommandPalette/CommandPaletteSearchField.swift`
  - Emit first-responder request diagnostics only if a narrow injection seam is
    practical without changing focus timing.
- Modify: `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`
  - Emit or expose route-context diagnostic attributes from current derived
    state. Do not change derivation.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  - Wire the focus diagnostic recorder into command palette and runtime focus
    paths.
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
  - Emit right-sidebar restore diagnostics around the existing restore path.
- Test: existing command palette, route context, and runtime bootstrap tests
  - Extend focused tests where ownership matches. Prefer existing files to avoid
    project churn.

## Diagnostic Contract

Use stable span names:

```text
focus.transition.capture
focus.transition.restore_requested
focus.transition.first_responder_request
focus.transition.route_context
focus.transition.divergence_detected
```

Required attributes where available:

```text
focus.reason
focus.owner.current
focus.owner.captured
focus.owner.restored
window.id
appkit.first_responder.class
appkit.first_responder.is_text_input
appkit.first_responder.has_marked_text
pane.focused.id
pane.focused.kind
pane.last_terminal_like.id
terminal_runtime.focused_pane.id
route.command_palette_open
route.composer_focused
route.native_text_input_focused
route.terminal_focused
route.modal_active
diagnostic.code
```

Use `.null` for explicitly unavailable data. Do not log user text, query text,
composer body, file contents, shell command text, or paths unless the existing
trace contract already records that field for the same operation.

## Task 1 - Baseline Evidence And Exact Seam Selection

**Goal:** Confirm the current focus paths and choose exact test placements before
editing code.

**Files / Ownership:** No production edits.

**Contract Delta:** None.

**Required Evidence:**

- `git status --short`
- Search output for current focus paths:
  - `restoreFocus`
  - `makeFirstResponder`
  - `isComposerFocused`
  - `nativeTextInputFocused`
  - `terminal.lifecycle.focus`
  - `pane.lifecycle.focus`
- Short implementation note naming the files that will receive trace hooks.

**Implementation Guidance:**

- Use `rg`.
- Prefer existing trace and runtime bootstrap seams over new global state.
- Confirm whether new Xcode test files need `project.yml` membership before
  creating them.

**Allowed Freedom:**

- Move a planned trace hook to a nearby existing seam if that preserves behavior
  and reduces test cost.

**Do Not Change:**

- No source edits in this task.

**Replan If:**

- Existing focus diagnostics already cover the required attributes.
- The practical hook point would require changing focus behavior.

## Task 2 - Add Pure Focus Trace Recorder

**Goal:** Add a small diagnostics recorder that can emit focus-transition spans
without depending on AppKit.

**Files / Ownership:**

- Create: `IbudoDiagnostics/FocusTransitionTraceRecorder.swift`
- Test: `SwiftPMTests/IbudoDiagnosticsSwiftPMTests/FocusTransitionTraceRecorderSwiftPMTests.swift`
- Modify: `Package.swift` only if target membership requires it.

**Contract Delta:**

- Add a recorder that accepts already-derived attributes and writes completed
  `RuntimeTraceRecorder` spans.
- Support at least:
  - capture
  - restore requested
  - first responder request
  - route context
  - divergence detected
- Preserve redaction through existing runtime trace infrastructure.

**Required Evidence:**

- Focused SwiftPM diagnostics test:
  - `swift test --filter IbudoDiagnosticsSwiftPMTests/FocusTransitionTraceRecorderSwiftPMTests`
- If the selector format is not accepted locally, run:
  - `swift test --filter IbudoDiagnosticsSwiftPMTests`

**Implementation Guidance:**

- Follow `PaneLifecycleTraceRecorder`.
- Prefer `.diagnostics` category for all Phase 1 spans.
- Keep the API value-oriented and AppKit-free. AppKit classification belongs at
  call sites.

**Allowed Freedom:**

- Use one generic `record(_ name:attributes:)` helper internally if it keeps the
  public API small.

**Do Not Change:**

- Do not modify `RuntimeTraceRecorder` unless the existing API cannot express
  these spans.
- Do not add persistence or user-facing activity events.

**Replan If:**

- Diagnostics target membership or module boundaries make a new recorder
  impractical.

## Task 3 - Instrument Route Context Derivation

**Goal:** Record route ownership facts at the current route-context seam without
changing shortcut decisions.

**Files / Ownership:**

- Modify: `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`
- Modify or create focused tests near existing command routing tests.

**Contract Delta:**

- Emit `focus.transition.route_context` for derived route contexts when a
  recorder is installed.
- Include modal, palette, composer, native input, marked text, terminal, window,
  and focused-pane attributes.
- Keep `ShortcutRouteContext` values unchanged.

**Required Evidence:**

- A focused test proving the recorded attributes match a route context where:
  - command palette is open
  - native text input is focused
  - terminal focus is false
  - marked text is represented
- Focused Xcode test command, adapted to final test ownership:
  - `just focused-test IbudoUnitTests IbudoTests/CommandRoutingLaunchBootstrapTests`

**Implementation Guidance:**

- Prefer an optional static recorder closure beside the existing provider hooks
  only for Phase 1 diagnostics.
- Reset global hooks in tests with `defer`, matching current test style.
- If exposing trace attributes from this provider creates too much global state,
  replan toward a small `RouteContextDiagnostics` pure helper and test that
  helper directly.

**Allowed Freedom:**

- Keep recording disabled by default unless wired from app runtime.

**Do Not Change:**

- Do not alter active context derivation.
- Do not alter shortcut route precedence.
- Do not suppress or consume events.

**Replan If:**

- Recording from the provider creates recursion or lifecycle coupling with
  runtime bootstrap.

## Task 4 - Instrument Command Palette Capture And Restore

**Goal:** Record palette focus capture and restore requests around existing
palette behavior.

**Files / Ownership:**

- Modify: `IbudoAppShell/CommandPalette/CommandPaletteController.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: existing `CommandPaletteControllerTests` and/or
  `RuntimeLaunchBootstrapTests+CommandPalette.swift`

**Contract Delta:**

- On open, record `focus.transition.capture` with captured owner attributes from
  `openedContext`.
- On close and action completion, record `focus.transition.restore_requested`
  before the existing restore callback runs.
- Preserve every existing open, close, feedback, confirmation, and restore path.

**Required Evidence:**

- Unit/controller test proves open and close emit capture/restore spans.
- Runtime test proves palette close still calls the existing restore callback.
- Focused commands, adapted to final selectors:
  - `just focused-test IbudoUnitTests IbudoTests/CommandPaletteControllerTests`
  - `just focused-test IbudoUnitTests IbudoTests/RuntimeLaunchBootstrapTests/testClosingCommandPaletteRestoresFocusedTerminalPane`

**Implementation Guidance:**

- Inject diagnostics as an optional closure or recorder dependency with a default
  no-op to avoid test churn.
- Use `ActionContextSnapshot` attributes; do not inspect AppKit here.
- Keep direct terminal restore behavior unchanged in Phase 1. The trace should
  make that behavior visible, not fix it.

**Allowed Freedom:**

- If controller-level injection is too noisy, record in
  `RuntimeLaunchBootstrap.commandPaletteController(...)` wrappers while keeping
  controller tests focused on behavior.

**Do Not Change:**

- Do not route palette restore through pane focus yet.
- Do not change palette first-responder retry behavior.
- Do not add user-facing palette UI.

**Replan If:**

- Existing tests depend on exact initializer shape and the injection creates
  broad mechanical churn.

## Task 5 - Instrument AppKit First Responder Requests

**Goal:** Record whether palette/native focus requests are accepted by AppKit,
without changing timing or retries.

**Files / Ownership:**

- Modify: `IbudoAppShell/CommandPalette/CommandPaletteSearchField.swift`
- Test: existing `CommandPaletteOverlayTests` if practical.

**Contract Delta:**

- Record `focus.transition.first_responder_request` around
  `window.makeFirstResponder`.
- Include:
  - owner being requested
  - responder class
  - window id when available
  - accepted/rejected result
  - attempts remaining
- Preserve current retry behavior.

**Required Evidence:**

- Existing overlay tests still pass.
- Add or extend a focused test that proves accepted and rejected
  `makeFirstResponder` results are recorded if the current fake window seam can
  support it:
  - `just focused-test IbudoUnitTests IbudoTests/CommandPaletteOverlayTests`

**Implementation Guidance:**

- Keep the recorder optional and no-op by default.
- Do not retain the `NSWindow`, field editor, text field, or responder in the
  recorder.
- If this creates an awkward dependency from `IbudoAppShell` to diagnostics,
  replan to record only at a higher AppKit bridge seam in Phase 1 and leave this
  as Phase 2.

**Allowed Freedom:**

- Record only class names and booleans. Avoid object addresses unless tests show
  identity is needed.

**Do Not Change:**

- Do not change async retry counts.
- Do not call `makeFirstResponder` more often.
- Do not call `becomeFirstResponder` directly.

**Replan If:**

- The trace hook itself changes first-responder timing or field-editor behavior.

## Task 6 - Instrument Runtime Restore And Divergence Detection

**Goal:** Record when current focus states disagree at key runtime boundaries.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
- Test: existing runtime command palette/sidebar tests where available.

**Contract Delta:**

- Record `focus.transition.restore_requested` for right-sidebar restore.
- Record `focus.transition.divergence_detected` when available facts disagree,
  such as:
  - route says terminal focused but AppKit first responder is native text input
  - palette restore targets terminal runtime directly
  - product focused pane differs from terminal runtime focused pane
- Phase 1 may initially record divergence only where both facts are already
  available at the same seam.

**Required Evidence:**

- Focused tests prove divergence records include `diagnostic.code`.
- Existing runtime command palette restore behavior remains unchanged:
  - `just focused-test IbudoUnitTests IbudoTests/RuntimeLaunchBootstrapTests/testClosingCommandPaletteRestoresFocusedTerminalPane`

**Implementation Guidance:**

- Start with explicit diagnostic codes:
  - `focus_palette_restore_direct_terminal`
  - `focus_route_platform_disagreement`
  - `focus_product_terminal_runtime_disagreement`
- Do not force all divergence types into Phase 1 if a seam lacks evidence.
  Record only directly observable facts.

**Allowed Freedom:**

- Add a small pure attribute builder to keep runtime code readable.

**Do Not Change:**

- Do not change sidebar restore behavior.
- Do not change terminal runtime focus behavior.
- Do not introduce coordinator restore behavior.

**Replan If:**

- Detecting a divergence requires adding new runtime state or changing focus
  ordering.

## Task 7 - Manual Evidence Pass

**Goal:** Produce runtime evidence that the traces expose the known problem class.

**Files / Ownership:** No new source ownership unless a missed trace field is
found.

**Contract Delta:** None, except minor trace-field additions if evidence shows a
field is missing.

**Required Evidence:**

- Run the app or a focused runtime harness and capture NDJSON trace lines for:
  - open palette from a terminal pane
  - close palette
  - open palette from a non-terminal pane if currently available
  - focus a native text input while route context is derived
- Confirm trace lines show:
  - captured owner
  - route owner facts
  - first-responder class
  - restore request
  - divergence diagnostic where expected

**Implementation Guidance:**

- Prefer existing runtime trace file output if available.
- If manual app launch is too costly, use the smallest hosted/runtime test that
  exercises the trace path.

**Allowed Freedom:**

- Record the evidence in the completion note instead of adding a docs artifact,
  unless the implementer needs a temporary scratch file.

**Do Not Change:**

- Do not tune behavior to make traces look cleaner.

**Replan If:**

- Trace lines cannot be produced without behavior changes.

## Final Verification

Run the smallest relevant checks first:

```sh
swift test --filter IbudoDiagnosticsSwiftPMTests/FocusTransitionTraceRecorderSwiftPMTests
```

If selector support differs locally:

```sh
swift test --filter IbudoDiagnosticsSwiftPMTests
```

Run focused Xcode checks for whichever existing tests were extended:

```sh
just focused-test IbudoUnitTests IbudoTests/CommandRoutingLaunchBootstrapTests
```

Use `IbudoComponentTests` instead of `IbudoUnitTests` only if the final test file
belongs to the component target.

Inspect trace evidence manually or through tests. Completion requires at least
one trace line each for:

- `focus.transition.capture`
- `focus.transition.restore_requested`
- `focus.transition.route_context`
- `focus.transition.first_responder_request` if Task 5 remains in scope
- `focus.transition.divergence_detected` for one directly observable divergence

Source-scan exclusions:

```sh
rg -n "\\bFocusTransitionCoordinator\\b|\\bFocusSnapshot\\b|\\bFocusTransitionReason\\b" Ibudo IbudoAppShell IbudoCommands IbudoPaneRuntime IbudoTerminalRuntime
```

Expected result for Phase 1: no behavior-owning coordinator implementation.
Trace helper names may appear only if the final implementation uses that type
name for diagnostics; behavior migration must not appear.

## Completion Criteria

- Focus diagnostics are recorded through existing trace infrastructure.
- Focus behavior is unchanged.
- Palette and sidebar restore paths are observable.
- Route-context ownership facts are observable.
- AppKit first-responder request results are observable, or the plan records why
  that hook must wait.
- At least one divergence class is observable in tests or runtime trace evidence.
- Focused tests pass.
