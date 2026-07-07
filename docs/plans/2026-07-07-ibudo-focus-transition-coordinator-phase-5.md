# Ibudo Focus Transition Coordinator Phase 5: Context Naming And Target Audit

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Remove the remaining ambiguity around "focus" names after Phase 4, without changing the Phase 3/4 runtime behavior: one real focus owner, pane red bar only for pane ownership, and selected/delivery targets kept separate from keyboard focus.

**Architecture:** Phase 5 is a contract and naming migration. It should make every remaining "focus" field either explicitly keyboard-owner based or explicitly compatibility/selection/target based. It should not rewire pane focus entrypoints through the coordinator; that is Phase 6.

**Tech Stack:** Swift 6, AppKit, SwiftUI, XCTest, SwiftPM tests, XcodeGen, Bonsplit, IbudoAppShell, IbudoCommands, IbudoPaneRuntime, IbudoDiagnostics, `just`.

**Source Spec:** `docs/specs/2026-07-06-ibudo-focus-transition-coordinator-design.md`

---

## Phase 5 Scope

Phase 5 is limited to naming, projections, diagnostics contract cleanup, and tests that prove the names mean what they say.

In scope:

- `ActionContextSnapshot.focusedPane`
- `ActionContextSnapshot.selectedPane`
- `ActionContextSnapshot.deliveryTargetPane`
- `ActionContextSnapshot.lastTerminalLikePane`
- `WorkspaceTabFocusState.focusedPaneContentID`
- route flags such as `terminalFocused` and `nativeTextInputFocused`
- trace fields such as `pane.focused.*`, `pane.selected.*`, and `pane.delivery_target.*`
- renderer or view inputs whose names imply focus
- command/action code that uses `focusedPane` when it really means selected pane, delivery target, restore target, or last terminal-like pane

Out of scope:

- Do not change the red-bar visual behavior.
- Do not rewrite remaining pane focus commands through the coordinator.
- Do not change command-palette or right-sidebar restore behavior.
- Do not change terminal runtime focus dispatch.
- Do not implement composer UI focus registration.
- Do not remove public compatibility fields until all internal call sites have migrated and tests prove no behavior change.

## Hard Invariants

- A focus-capable window still has at most one keyboard focus owner.
- `pane.focused.*` diagnostics mean real pane keyboard ownership, not selected pane.
- Selected/current pane and delivery target remain available even when a non-pane surface owns keyboard focus.
- `terminalFocused` remains an active keyboard-owner route fact, not a last-terminal or selected-pane fact.
- `input.send_key` remains active-owner based.
- Existing action payloads and user shortcuts continue to work during this phase.
- Any compatibility field that remains must be documented as compatibility, not silently overloaded.

## Local Command Policy

- Do not commit unless explicitly asked.
- Run Xcode tests through `just focused-test ...`; the recipe carries shared DerivedData, serial flags, and `-enableCodeCoverage NO`.
- Use SwiftPM filters for pure package tests.
- If adding, moving, or deleting Xcode target files, update `project.yml` and run `just generate`.
- Keep tests focused. Prefer pure SwiftPM tests for data-contract changes.
- Do not leave disposable build artifacts under `/private/tmp`.

## Repo Reconciliation

Current repo facts verified before writing this plan:

- `ActionContextSnapshot` currently stores `focusedPane`, `selectedPane`, `deliveryTargetPane`, and `lastTerminalLikePane`.
- `ActionContextSnapshot.init` defaults `selectedPane` to `focusedPane`, and `deliveryTargetPane` to `selectedPane ?? focusedPane`.
- `WorkspaceTabActionContextProjection` still projects `WorkspaceTabFocusState.focusedPaneContentID` into all three pane facts: `focusedPane`, `selectedPane`, and `deliveryTargetPane`.
- `WorkspaceTabFocusState` currently stores `focusedPaneContentID`, `lastFocusedTerminalLikePaneContentID`, and `focusHistory`.
- `AppShellRouteContextProvider` delegates route context to `FocusTransitionCoordinator` when installed, and the fallback path already blocks terminal focus when a native text input owns first responder.
- Phase 4 diagnostics already record separate `pane.focused.*`, `pane.selected.*`, `pane.delivery_target.*`, and `pane.last_terminal_like.*` fields.
- Phase 4 restore diagnostics now report applied restore owner and pane facts, not only captured owner facts.
- `pane.focus` and related commands still exist as action IDs; Phase 5 must not rename action IDs.

## File / Ownership Map

- Modify: `IbudoCommands/ActionContextSnapshot.swift`
  Owns action-context field vocabulary, compatibility documentation, and any additive semantic accessors.
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
  Owns projection from pane runtime state into action context facts.
- Modify: `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`
  Owns fallback route-context naming and route diagnostics.
- Modify: `IbudoAppShell/Focus/FocusSnapshot.swift`
  Owns focus-owner vocabulary and snapshot-facing compatibility naming.
- Modify: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
  Owns focus-owner derived route facts and trace attribute semantics.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
  Owns pane runtime state naming. Add compatibility aliases only if the migration can stay contained.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/PaneFocusReducer.swift`
  Only if adding explicit selected/current pane naming requires local reducer vocabulary changes.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
  Only where call sites need clearer selected/current pane vocabulary.
- Discovery/Modify: `Ibudo/PaneActionRuntimeAvailability.swift`
  Audit whether each `focusedPaneContentID` use means keyboard focus, selected pane, or action target.
- Discovery/Modify: command handlers under `IbudoCommands/`
  Audit `focusedPane` usage and migrate to selected/delivery/last-terminal facts where appropriate.
- Discovery/Modify: render request types and renderer tests under `IbudoAppShell/` and `IbudoTests/`
  Rename or document inputs that mean pane keyboard focus.
- Modify: `docs/specs/2026-07-06-ibudo-focus-transition-coordinator-design.md`
  Record the final Phase 5 vocabulary and compatibility decisions.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionContextSnapshotSwiftPMTests.swift`
  Proves action-context compatibility and explicit selected/delivery facts.
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift`
  Proves route diagnostics still separate focus owner from selected/delivery target.
- Test: `IbudoTests/AppShortcutMonitorTests.swift`
  Proves route flags remain keyboard-owner facts.
- Test: `IbudoTests/PaneContentRendererTests.swift`
  Proves renderer focused inputs mean pane keyboard owner.
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/PaneFocusReducerSwiftPMTests.swift`
  Run if pane runtime naming aliases or state semantics are touched.

## Task 1: Build The Focus/Target Classification Inventory

**Goal:** Produce a repo-grounded inventory that classifies every remaining ambiguous "focus" use before renaming anything.

**Files / Ownership:**

- Modify: `docs/specs/2026-07-06-ibudo-focus-transition-coordinator-design.md`
- Discovery: all Swift files matched by:

```sh
rg -n --glob '*.swift' 'focusedPane|focusedPaneContentID|terminalFocused|nativeTextInputFocused|pane\.focused|isFocused|focusedRender' Ibudo IbudoAppShell IbudoCommands IbudoPaneRuntime SwiftPMTests IbudoTests
```

**Contract Delta:**

- Add a Phase 5 vocabulary table to the spec or a linked subsection in the spec.
- Classify each concept as one of:
  - keyboard focus owner
  - pane keyboard focus owner
  - selected/current pane
  - command delivery target
  - action payload target
  - restore fallback target
  - historical last-terminal-like target
  - compatibility alias
- Record which names will remain for compatibility and which names must be migrated.

**Required Evidence:**

- The inventory includes at least these current names:
  - `FocusTransitionOwner`
  - `ActionContextSnapshot.focusedPane`
  - `ActionContextSnapshot.selectedPane`
  - `ActionContextSnapshot.deliveryTargetPane`
  - `ActionContextSnapshot.lastTerminalLikePane`
  - `WorkspaceTabFocusState.focusedPaneContentID`
  - `ShortcutRouteContext.terminalFocused`
  - `ShortcutRouteContext.nativeTextInputFocused`
  - `pane.focused.*`
  - renderer focused-pane inputs
- `git diff --check`

**Implementation Guidance:**

- Keep this task docs-only.
- Prefer exact vocabulary over broad prose.
- Do not claim a field means keyboard focus unless the coordinator or route owner proves it.

**Do Not Change:**

- No production code.
- No tests.
- No action IDs.

**Replan If:**

- The inventory shows a field is used with two incompatible runtime meanings in hot code paths that cannot be separated without behavior changes.

## Task 2: Make Action Context Compatibility Explicit

**Goal:** Make `ActionContextSnapshot` communicate that `focusedPane` is a compatibility field unless it is interpreted through the focus coordinator.

**Files / Ownership:**

- Modify: `IbudoCommands/ActionContextSnapshot.swift`
- Modify: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionContextSnapshotSwiftPMTests.swift`
- Modify: `docs/specs/2026-07-06-ibudo-focus-transition-coordinator-design.md`

**Contract Delta:**

- Preserve the stored `focusedPane` property for compatibility.
- Preserve initializer behavior where `selectedPane` defaults to `focusedPane` and `deliveryTargetPane` defaults to `selectedPane ?? focusedPane`.
- Add the smallest explicit contract surface needed so future code can ask for selected/current pane and delivery target without reaching for `focusedPane`.
- Document `focusedPane` as a compatibility pane fact, not proof of keyboard focus.
- Do not make `focusedPane` drive route booleans.

**Required Evidence:**

```sh
swift test --filter IbudoCommandsSwiftPMTests.ActionContextSnapshotSwiftPMTests
```

Expected test coverage:

- Existing defaulting behavior remains intact.
- Selected and delivery target panes remain independently representable.
- A context can preserve selected/delivery pane facts while keyboard focus is elsewhere through route context.

**Implementation Guidance:**

- Prefer additive doc comments or small computed helpers over a broad stored-property rename in this task.
- If using deprecation annotations would create excessive warnings across the repo, do not add them yet. Record the reason in the spec instead.
- Use naming that distinguishes compatibility from semantics, for example "compatibility focused pane" in docs/tests.

**Allowed Freedom:**

- The implementer may choose doc comments, computed aliases, or local helper methods, as long as call sites can stop treating `focusedPane` as proof of keyboard focus.

**Do Not Change:**

- Do not remove `focusedPane`.
- Do not change serialized command/action payload formats.
- Do not change `ActionContextSnapshot` equality behavior.

**Replan If:**

- The only clean solution requires renaming the stored property and touching a large fraction of command tests.

## Task 3: Clarify Workspace Tab Pane State Vocabulary

**Goal:** Decide whether `WorkspaceTabFocusState.focusedPaneContentID` should be renamed now, wrapped now, or documented as pane-selection compatibility until Phase 6.

**Files / Ownership:**

- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/PaneFocusReducer.swift` only if local naming can be improved without behavior changes.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift` only for local variable names or additive aliases.
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/PaneFocusReducerSwiftPMTests.swift`
- Test: impacted `WorkspaceTabStoreSwiftPMTests` only if state property names or aliases change.

**Contract Delta:**

- Runtime state remains behaviorally unchanged.
- The current pane chosen by pane operations remains available.
- Last terminal-like pane and focus history semantics remain unchanged.
- New or documented vocabulary must make clear whether the field means:
  - real keyboard focus
  - Bonsplit-selected/current pane
  - operation target
  - historical fallback
- If the stored property remains named `focusedPaneContentID`, it must be marked as compatibility vocabulary in docs or source comments.

**Required Evidence:**

Run if code changes touch pane runtime state:

```sh
swift test --filter IbudoPaneRuntimeSwiftPMTests.PaneFocusReducerSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceTabStoreSwiftPMTests
```

**Implementation Guidance:**

- Prefer additive aliases or local variable renames if a full model rename would create broad churn.
- Keep behavior identical; this phase is not allowed to change pane selection, focus history, or restoration semantics.
- If adding aliases, use names that survive Phase 6, such as selected/current pane or operation target, not another vague focus term.

**Do Not Change:**

- Do not alter reducer behavior.
- Do not change persistence shape unless the repo already treats these models as non-persisted internal values.
- Do not update Bonsplit focus entrypoints; Phase 6 owns that.

**Replan If:**

- Renaming the stored field requires migration or persistence changes.
- Tests reveal `focusedPaneContentID` is used as both selected pane and keyboard focus in the same API boundary.

## Task 4: Migrate Action/Command Call Sites Away From Ambiguous Focus Reads

**Goal:** Update command and action code to read the pane fact that matches its actual purpose.

**Files / Ownership:**

- Discovery/Modify: `Ibudo/PaneActionRuntimeAvailability.swift`
- Discovery/Modify: command handlers under `IbudoCommands/`
- Discovery/Modify: local-control or shell action surfaces under `IbudoCommands/`
- Test: relevant SwiftPM command tests under `SwiftPMTests/IbudoCommandsSwiftPMTests/`

**Contract Delta:**

- Code that needs the currently selected/current pane should use selected/current vocabulary.
- Code that needs a command delivery pane should use `deliveryTargetPane`.
- Code that needs a terminal-like fallback should use `lastTerminalLikePane`.
- Code that needs real keyboard focus must go through route context or `FocusTransitionOwner`, not `ActionContextSnapshot.focusedPane`.
- Existing command behavior must remain unchanged unless the old behavior was provably reading the wrong axis.

**Required Evidence:**

Run tests matching touched command surfaces. Expected minimum:

```sh
swift test --filter IbudoCommandsSwiftPMTests.ActionContextSnapshotSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.ShortcutRouterSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.PaneActionSwiftPMTests
```

If tmux/local-control command handlers are touched:

```sh
swift test --filter IbudoCommandsSwiftPMTests.TmuxActionSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.LocalControlAllowlistSwiftPMTests
```

**Implementation Guidance:**

- Start with low-risk local variable renames and helper extraction.
- Do not rename action IDs such as `pane.focus`, `pane.focus_in_slot`, or adjacent focus actions.
- Keep payload compatibility intact.
- When a call site still needs `focusedPane` for compatibility, leave a clear compatibility boundary in code or docs.

**Do Not Change:**

- Do not change shortcut dispatch behavior.
- Do not change action availability results unless tests prove they were axis-confused.
- Do not change local-control JSON envelopes.

**Replan If:**

- A command currently needs selected pane and keyboard focus in one field, and splitting that field changes user-visible behavior.

## Task 5: Lock Route Context And Diagnostics Naming

**Goal:** Ensure route flags and trace fields are unambiguous and tested as active focus-owner facts.

**Files / Ownership:**

- Modify: `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`
- Modify: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
- Modify: `IbudoAppShell/Focus/FocusSnapshot.swift` only if owner naming or snapshot docs need tightening.
- Test: `IbudoTests/AppShortcutMonitorTests.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift`
- Test: `SwiftPMTests/IbudoDiagnosticsSwiftPMTests/FocusTransitionTraceRecorderSwiftPMTests.swift` only if trace attribute shape changes.

**Contract Delta:**

- `ShortcutRouteContext.terminalFocused` means the active keyboard owner is a terminal-like pane.
- `ShortcutRouteContext.nativeTextInputFocused` means the active keyboard owner is a native text input.
- `pane.focused.*` is emitted only when the active/restored owner is a pane or terminal-like pane.
- `pane.selected.*`, `pane.delivery_target.*`, and `pane.last_terminal_like.*` remain available alongside focus facts.
- No trace row may imply a pane is focused while command palette, native input, composer, modal, or no owner owns keyboard focus.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/AppShortcutMonitorTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
```

If trace schema changes:

```sh
swift test --filter IbudoDiagnosticsSwiftPMTests.FocusTransitionTraceRecorderSwiftPMTests
```

Runtime trace inspection after manual interaction is useful but not required unless route diagnostics code changes behavior:

```sh
jq -r 'select(.name | startswith("focus.transition")) | [.endedAt, .name, .attributes["focus.owner.current"], .attributes["focus.owner.restored"], .attributes["pane.focused.id"], .attributes["pane.selected.id"], .attributes["pane.delivery_target.id"], .attributes["route.native_text_input_focused"], .attributes["route.terminal_focused"], .attributes["diagnostic.code"]] | @tsv' ~/Library/Logs/IbudoDebug/runtime.trace.ndjson
```

**Implementation Guidance:**

- Prefer test names and local helper names that say "keyboard owner" or "route owner".
- Keep existing trace attribute names unless changing them is necessary; additive explicit attributes are safer than churn.
- If compatibility trace fields remain, keep them null-safe and document their source.

**Do Not Change:**

- Do not change route priority or shortcut handling semantics.
- Do not make selected/current pane imply `terminalFocused`.

**Replan If:**

- External trace consumers require old ambiguous meanings for `pane.focused.*`.

## Task 6: Clarify Renderer Focus Inputs

**Goal:** Make renderer/view inputs say whether they mean keyboard focus presentation or selected/current pane.

**Files / Ownership:**

- Discovery/Modify: pane renderer request types under `IbudoAppShell/`
- Discovery/Modify: Bonsplit surface adapter code under `IbudoAppShell/AppChrome/`
- Test: `IbudoTests/PaneContentRendererTests.swift`
- Test: Bonsplit tests only if vendor API naming or behavior changes.

**Contract Delta:**

- Renderer input that controls focused rendering must mean pane keyboard owner.
- Selected/current pane styling must use separate vocabulary or remain out of renderer focus inputs.
- Native input, command palette, modal, and composer ownership continue to render no pane as focused.

**Required Evidence:**

```sh
just focused-test IbudoUnitTests IbudoUnitTests/PaneContentRendererTests
```

If Bonsplit API names or adapter behavior changes:

```sh
swift test --package-path vendor/bonsplit --filter BonsplitTests.testPaneBodyClickClaimsResponderAnchorBeforeRequestingFocus
```

**Implementation Guidance:**

- Prefer local naming cleanup and tests over broad view refactors.
- Keep visual behavior unchanged.
- Do not introduce new design affordances for selected-but-not-focused panes in this phase.

**Do Not Change:**

- Do not alter red bar styling.
- Do not change pane-body responder anchor behavior from Phase 3.

**Replan If:**

- Renderer code cannot express selected pane separately from focus without a Bonsplit API change.

## Task 7: Final Audit And Phase 6 Handoff

**Goal:** Leave the repo with a clear list of remaining focus entrypoints for Phase 6, and no undocumented ambiguous focus vocabulary in Phase 5 scope.

**Files / Ownership:**

- Modify: `docs/specs/2026-07-06-ibudo-focus-transition-coordinator-design.md`
- Create or Modify: `docs/plans/2026-07-07-ibudo-focus-transition-coordinator-phase-6.md` only if explicitly requested after Phase 5.

**Contract Delta:**

- Remaining `focused*` uses are either:
  - true focus-owner facts
  - compatibility fields documented in the spec
  - action IDs that intentionally remain stable
  - historical data names deferred to Phase 6 with a clear reason
- Phase 6 entrypoint work is not mixed into Phase 5.

**Required Evidence:**

Run an audit command and include the summary in the implementer's report:

```sh
rg -n --glob '*.swift' 'focusedPane|focusedPaneContentID|terminalFocused|nativeTextInputFocused|pane\.focused|isFocused|focusedRender' Ibudo IbudoAppShell IbudoCommands IbudoPaneRuntime SwiftPMTests IbudoTests
```

Each remaining production hit must be classified in the spec or be an intentional stable action/route name.

**Implementation Guidance:**

- Do not force a zero-hit audit; stable names like action IDs and compatibility fields may remain.
- The important outcome is that no remaining use can be mistaken for another focus axis.

**Do Not Change:**

- Do not start Phase 6 implementation.
- Do not commit unless explicitly asked.

**Replan If:**

- The audit shows Phase 6 cannot be planned independently because naming cleanup requires entrypoint rewiring first.

## Final Verification

Run before claiming Phase 5 complete:

```sh
git diff --check
swift test --filter IbudoCommandsSwiftPMTests.ActionContextSnapshotSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.ShortcutRouterSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.PaneActionSwiftPMTests
just focused-test IbudoUnitTests IbudoUnitTests/AppShortcutMonitorTests
just focused-test IbudoUnitTests IbudoUnitTests/PaneContentRendererTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
```

Add these if corresponding files are touched:

```sh
swift test --filter IbudoPaneRuntimeSwiftPMTests.PaneFocusReducerSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceTabStoreSwiftPMTests
swift test --filter IbudoDiagnosticsSwiftPMTests.FocusTransitionTraceRecorderSwiftPMTests
swift test --package-path vendor/bonsplit --filter BonsplitTests.testPaneBodyClickClaimsResponderAnchorBeforeRequestingFocus
```

Manual runtime check is optional for Phase 5 unless diagnostics behavior changes. If run, verify:

1. Focus terminal pane.
2. Open command palette.
3. Close command palette.
4. Focus snippets filter.
5. Open/close command palette from the filter.
6. Inspect `~/Library/Logs/IbudoDebug/runtime.trace.ndjson`.

Expected trace facts:

- native input ownership has `pane.focused.id = null`
- terminal/pane ownership has `pane.focused.id` set only for the owner pane
- selected/delivery target fields remain populated when useful
- `route.terminal_focused` is never true while native input, command palette, composer, modal, or no owner owns keyboard focus

## Completion Criteria

- The spec contains the Phase 5 vocabulary/classification table.
- `ActionContextSnapshot.focusedPane` is clearly compatibility vocabulary or replaced at internal call sites where practical.
- Selected/current pane, delivery target, restore fallback target, and last-terminal-like target are explicitly named in code paths touched by Phase 5.
- Route flags remain active keyboard-owner facts.
- Trace fields remain coherent with the one-focus-owner paradigm.
- Renderer focused inputs mean pane keyboard focus, not selected/current pane.
- Remaining ambiguous names are documented and deliberately deferred to Phase 6 or compatibility cleanup.
