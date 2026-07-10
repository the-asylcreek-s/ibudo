# Command Palette List Navigation Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Give the command palette and secondary actions list identical cyclic single-row navigation, bounded modified-arrow jumps, and selection-following minimal scroll.

**Architecture:** Replace integer movement deltas with a shared navigation intent and pure index resolver used by both controller paths. Decode exact plain, Option, and Command arrow inputs at the AppKit search-field seams, publish enough render state for deterministic scroll motion, and let each SwiftUI list minimally reveal its selected row.

**Tech Stack:** Swift 6, SwiftUI, AppKit interop, Observation, XCTest, XcodeGen.

**Source Spec:** `docs/specs/2026-07-10-command-palette-list-navigation-design.md`

---

## Constraints

- Keep the change inside the command palette and secondary actions list.
- Preserve filtering, ranking, dispatch, mouse activation, action-list capture, and focus restoration.
- Do not add Fn-Up or Fn-Down handling.
- Do not consume mixed-modifier arrow combinations.
- Do not add section-jump behavior or independent viewport scrolling.
- Run Swift/Xcode commands through the repo `just` recipes so they use the shared DerivedData path, serial test workers, and `-enableCodeCoverage NO`.
- Do not commit unless the user explicitly requests it.

## File And Ownership Map

- Modify: `IbudoAppShell/CommandPalette/CommandPaletteController.swift`
  Owns main and child selection state, shared navigation resolution, page-step application, and scroll-motion state.
- Modify: `IbudoAppShell/CommandPalette/CommandPaletteSearchField.swift`
  Owns exact AppKit key-event and field-editor-selector decoding into navigation intents.
- Modify: `IbudoAppShell/CommandPalette/CommandPaletteOverlay.swift`
  Owns list layout constants, selected-row scroll targets, and minimal-reveal presentation for both lists.
- Test: `IbudoTests/CommandPaletteControllerTests.swift`
  Proves navigation semantics and parent-selection freezing.
- Test: `IbudoTests/CommandPaletteOverlayTests.swift`
  Proves render-state exposure, page-step derivation, modifier decoding, and non-consumption boundaries.

## Task 1: Shared Selection Navigation Contract

**Goal:** Both lists resolve the same navigation intents into valid selected indexes.

**Files / Ownership:**

- Modify: `IbudoAppShell/CommandPalette/CommandPaletteController.swift`.
- Test: `IbudoTests/CommandPaletteControllerTests.swift`.

**Contract Delta:**

- Replace the main and child integer-delta movement APIs with a shared intent representing previous, next, page up, page down, first, and last.
- Previous and next move one row and wrap across first and last.
- Page movement subtracts or adds the caller's page step and clamps to a boundary.
- First and last select their corresponding boundary without wrapping.
- Empty lists remain at index zero; single-row lists remain on their only row.
- Query changes continue resetting the relevant selection to zero.
- Main-list navigation remains ignored while the secondary actions list is open.
- Mouse selection continues selecting an explicit valid index and does not acquire cyclic semantics.

**Required Evidence:**

1. Add failing controller tests for both lists covering forward and backward wrap, page clamping, first/last, empty rows, one row, and frozen main selection while the child is open.
2. Run:

   ```sh
   just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteControllerTests
   ```

3. Implement the smallest shared resolver and controller API change, then rerun the focused suite until it passes.

**Implementation Guidance:**

- Preferred shape: a command-palette-local `CommandPaletteNavigationIntent` plus a pure resolver accepting current index, row count, page step, and intent. Adapt the symbol names if an existing local convention is clearer.
- Keep page-step ownership at the caller/layout boundary; the pure resolver must not know SwiftUI dimensions.
- Preserve `selectedIndex` and `actionListSelectedIndex` as the execution source of truth.

**Allowed Freedom:**

- The intent and resolver may remain in `CommandPaletteController.swift` or move to a focused command-palette source file if that produces a clearer ownership boundary. A new source file is automatically covered by the existing `IbudoAppShell` directory source membership; do not edit `project.yml` unless that assumption proves false.

**Do Not Change:**

- Search-result identity, action derivation, dispatch context, focus claims, or action-list lifecycle.

**Replan If:**

- A valid selected index is not sufficient to represent current execution state, or filtering can mutate rows without resetting/reconciling the index as currently assumed.

## Task 2: Exact Arrow And Modifier Decoding

**Goal:** Both native search fields translate only the approved key combinations into navigation intents.

**Files / Ownership:**

- Modify: `IbudoAppShell/CommandPalette/CommandPaletteSearchField.swift`.
- Modify: `IbudoAppShell/CommandPalette/CommandPaletteOverlay.swift` only for callback wiring.
- Test: `IbudoTests/CommandPaletteOverlayTests.swift`.

**Contract Delta:**

- Plain Up and Down emit previous and next through the existing field-editor command path.
- Option-Up and Option-Down emit page up and page down.
- Command-Up and Command-Down emit first and last.
- Main and child fields use the same decoder and intent callback type.
- Mixed modifiers such as Command-Option, Shift-Option, Control-Option, or Shift-Command are not consumed as palette navigation.
- Fn-Up and Fn-Down receive no palette-specific mapping; page selectors that do not correspond to an approved intent return `false` from the coordinator path.
- Escape, Return, Command-K, and ordinary text editing retain current behavior.

**Required Evidence:**

1. Replace the existing integer-direction assertions with failing intent assertions for both field coordinators and both native text-field key-equivalent paths.
2. Add explicit negative tests for mixed modifiers, unrelated keys, and Fn/page selectors.
3. Run:

   ```sh
   just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteOverlayTests
   ```

4. Implement shared exact-modifier decoding and rerun the focused suite until it passes.

**Implementation Guidance:**

- Normalize to device-independent modifier flags before exact comparison.
- Preserve both event paths because AppKit may surface modified arrows through `performKeyEquivalent` or the field editor's `doCommandBy` callback.
- Do not infer approved behavior from selectors alone when the current `NSEvent` is needed to distinguish modifiers.

**Do Not Change:**

- Shortcut normalization outside these fields, global shortcut routing, or text-system bindings elsewhere in the app.

**Replan If:**

- AppKit does not make the current key event available reliably for the main field; capture the intent at the native field boundary rather than broadening global routing.

## Task 3: Page Steps And Selection-Following Scroll

**Goal:** Keyboard selection remains visible in both lists without recentering rows that are already visible.

**Files / Ownership:**

- Modify: `IbudoAppShell/CommandPalette/CommandPaletteController.swift`.
- Modify: `IbudoAppShell/CommandPalette/CommandPaletteOverlay.swift`.
- Test: `IbudoTests/CommandPaletteOverlayTests.swift`.
- Test: `IbudoTests/CommandPaletteControllerTests.swift` where motion state is controller-owned.

**Contract Delta:**

- Centralize the current main row height and results viewport height as layout facts and derive the main page step as `max(1, floor(viewport height / row height) - 1)`, currently nine rows.
- Derive the secondary actions page step from its three-row viewport using the same rule, currently two rows.
- The child render model exposes its selected row ID just as the main render model already does.
- Both list views use a scroll reader and react to selected-row ID changes.
- Revealing a destination uses no explicit anchor so an already visible row does not move and an off-screen row moves only to the nearest edge.
- Adjacent non-wrapping previous/next movement uses the existing 0.12-second animation.
- Wrap, page, first, and last destinations reveal without animation.
- Return continues executing the row identified by the visible selection after every movement.

**Required Evidence:**

1. Add failing tests for the two derived page steps, the child selected-row ID, and render/controller motion policy for adjacent versus long-distance movement.
2. Run both focused suites:

   ```sh
   just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteControllerTests
   just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteOverlayTests
   ```

3. Implement page-step wiring and both scroll readers, remove the main list's center anchor, and rerun both suites until they pass.
4. Build the app to catch SwiftUI/AppKit integration errors:

   ```sh
   just build-debug-app
   ```

**Implementation Guidance:**

- Preferred shape: publish a small selection-scroll motion value with the render state or an equivalent monotonic selection-change state. Adapt the exact representation, but do not make the view reverse-engineer wrap/page movement from index distance.
- Keep section headers non-selectable and exclude them from page-step calculation as specified.
- Avoid adding geometry observation unless the current fixed layout facts cease to be authoritative.

**Do Not Change:**

- Palette dimensions, row styling, section rendering, child-panel placement, or glass treatment.

**Replan If:**

- Unanchored `ScrollViewProxy.scrollTo` does not minimally reveal on the supported macOS runtime, or selection changes are coalesced such that the destination ID hook does not fire reliably. Confirm this at runtime before introducing custom geometry tracking.

## Task 4: Regression And Runtime Verification

**Goal:** Prove the navigation contract without regressing palette execution or focus behavior.

**Required Evidence:**

Run in order:

```sh
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteControllerTests
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteOverlayTests
just unit-test
just build-debug-app
git diff --check
git diff --no-index --check /dev/null docs/specs/2026-07-10-command-palette-list-navigation-design.md
git diff --no-index --check /dev/null docs/plans/2026-07-10-command-palette-list-navigation.md
```

For each `git diff --no-index --check` command, exit status 1 with no diagnostics is the expected clean result for an untracked new file.

Expected automated evidence: both focused suites, the complete unit suite, and the debug build pass; the build reports `** BUILD SUCCEEDED **`; all diff checks emit no whitespace diagnostics.

Manual UI acceptance remains user-owned:

- plain Up and Down wrap first-to-last and last-to-first in both lists;
- Option arrows move nine rows in the main list and two rows in the secondary list, clamping at boundaries;
- Command arrows select the first and last rows in both lists;
- mixed modifiers and Fn arrows do not trigger palette navigation;
- visible adjacent movement does not recenter the list;
- crossing an edge minimally reveals the selected row;
- wrap and long-distance jumps reveal immediately;
- Return runs the visibly selected row after each navigation form.

**Do Not Change:**

- Tracker/completion state, focus-transition traces, unrelated tests, or approved command-palette behavior outside this source spec.

**Replan If:**

- Manual behavior contradicts model tests, minimal reveal cannot be confirmed in the actual palette, or runtime focus leaves the active search field during navigation.

## Final Verification

- Main and secondary lists share one navigation-intent contract.
- Plain arrows wrap; Option arrows page and clamp; Command arrows reach boundaries.
- Fn and mixed-modifier arrows have no palette-specific navigation behavior.
- Page steps remain derived from the current list layouts.
- Selection is always the Return execution target and is minimally revealed in both viewports.
- Existing filtering, action-list capture, mouse activation, dispatch, and focus restoration remain intact.
- Manual UI acceptance is explicitly left to the user.
