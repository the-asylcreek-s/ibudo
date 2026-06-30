# Command Palette Secondary Actions Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Add a focused command-palette child action list that executes supported primary and secondary actions for the selected row.

**Architecture:** Keep action identity and dispatch on the existing `RootSearchRow` and `ActionDispatcher` path. Add child action-list state and rendering in `IbudoAppShell`, with a dedicated AppKit-backed search field for action-list keyboard ownership. Do not change snippet source contracts; snippet rows already expose Paste, Copy, and Edit metadata.

**Tech Stack:** Swift, SwiftUI, AppKit `NSTextField`/field editor, XCTest, XcodeGen `project.yml`, Ibudo `just` recipes.

**Source Spec:** `docs/specs/2026-06-30-command-palette-secondary-actions-design.md`

---

## Repo Reconciliation

- Verified: `RootSearchRow` in `IbudoCommands/RootSearch/RootSearchModels.swift` already carries `primaryAction` and `secondaryActions`.
- Verified: `SnippetRootSearchSource` in `IbudoCommands/RootSearch/SnippetRootSearchSource.swift` already emits Paste as primary and Copy/Edit as enabled secondary actions with `snippet_id` payloads.
- Verified: `ActionRootSearchSource` emits a disabled placeholder secondary action for normal action rows.
- Verified: `CommandPaletteController` currently runs only the selected row's primary action and `showActionPanelUnavailable()` only sets feedback.
- Verified: `CommandPaletteSearchField` already uses `NSControlTextEditingDelegate.control(_:textView:doCommandBy:)` for Return, Escape, and normal arrows, and `performKeyEquivalent(with:)` for `cmd+k`.
- Verified: `CommandPaletteOverlay` renders the main palette as a same-window SwiftUI overlay.
- Verified: `IbudoAppShell` source membership is folder-based in `project.yml`; creating a new Swift file under `IbudoAppShell` does not require a target-membership edit, but generated project verification still goes through `just` recipes.
- Verified: `CommandPaletteControllerTests`, `CommandPaletteOverlayTests`, and `RuntimeLaunchBootstrapSnippetsTests` are existing focused test seams.

## Local Command Policy

- Use repo `just` recipes for Xcode workflows so shared DerivedData, serial test settings, and `-enableCodeCoverage NO` stay intact.
- Repo instructions require Swift/Xcode/just commands to run with elevated permissions in environments that support that workflow.
- Do not put reusable build state in `/private/tmp`.
- Do not commit unless explicitly requested.
- Do not run broad test suites unless focused evidence is insufficient; tests are expected to take at least two minutes.

## File / Ownership Map

- Modify: `IbudoAppShell/CommandPalette/CommandPaletteController.swift`
  Owns action-list state, action derivation, action-list query/selection, close behavior, and dispatch through the existing captured context.
- Modify: `IbudoAppShell/CommandPalette/CommandPaletteOverlay.swift`
  Owns child action-list render model use, same-window layering, inert parent hit behavior, outside-click dismissal, and action rows.
- Modify: `IbudoAppShell/CommandPalette/CommandPaletteSearchField.swift`
  Owns the dedicated action-list search field or shared AppKit key-handling helpers.
- Test: `IbudoTests/CommandPaletteControllerTests.swift`
  Proves state transitions, action derivation, filtering, frozen parent selection, dispatch, confirmation reuse, and focus restoration hooks.
- Test: `IbudoTests/CommandPaletteOverlayTests.swift`
  Proves render-model/action-list UI contracts and AppKit keyboard adapter behavior for normal and modified arrows.
- Test: `IbudoTests/RuntimeLaunchBootstrapSnippetsTests.swift`
  Proves runtime snippet rows expose and dispatch Paste, Copy, and Edit through the palette action list with original payloads.
- Generated/config: `project.yml`
  Change only if the implementation requires explicit target membership or scheme changes. The default plan does not.

## External Implementation Notes

- Raycast behavior to mirror: `cmd+k` opens an item-contextual action panel; the panel has its own action search; Return runs the selected action; Escape closes or backs out.
- AppKit constraint: `NSTextField` editing uses the shared field editor, so use `control(_:textView:doCommandBy:)` for text-system commands rather than relying on `NSTextField.keyDown(with:)`.
- Modified arrow constraint: command-modified arrows may route through key-equivalent handling. Add a narrow `performKeyEquivalent(with:)` path for modified up/down only if the delegate path does not receive them.
- Overlay constraint: use a same-window SwiftUI overlay first. Avoid `NSPopover`, SwiftUI `.popover`, or child windows unless runtime evidence shows the same-window overlay cannot satisfy focus or z-order.

## Task 1: Add Action-List State And Derivation

**Goal:** The controller can open and close a child action-list state for the currently selected row without dispatching anything.

**Files / Ownership:**

- Modify: `IbudoAppShell/CommandPalette/CommandPaletteController.swift`
- Test: `IbudoTests/CommandPaletteControllerTests.swift`

**Contract Delta:**

- Add controller state for:
  - captured row
  - action-list query
  - action-list selected index
  - derived executable actions
- Executable actions are:
  - selected row primary action first when `enabled == true` and `actionID != nil`
  - selected row secondary actions in source order when `enabled == true` and `actionID != nil`
- Disabled actions and nil-action placeholders are omitted.
- `cmd+k` behavior opens the action list when executable actions exist.
- If no executable actions exist, preserve the current unavailable feedback behavior.
- Opening the action list clears action-list query and resets action-list selection to the first executable action.
- Closing the action list clears child state and leaves the main query/results intact.

**Required Evidence:**

- Add failing tests before implementation where practical:
  - action row with only disabled placeholder keeps unavailable feedback
  - snippet-like row derives primary, Copy, and Edit in order
  - opening captures the selected row and does not mutate main query/results
  - closing clears only action-list state
- Passing focused check after implementation:

```sh
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteControllerTests
```

**Implementation Guidance:**

- Preferred shape; adapt to existing naming if a smaller local shape is clearer:
  - `isActionListOpen`
  - `actionListQuery`
  - `actionListSelectedIndex`
  - `actionListActions`
  - `openActionList()`
  - `closeActionList(restoringMainFocus:)`
- Keep action derivation in `IbudoAppShell` unless moving it to `IbudoCommands` removes real duplication.
- Do not change `RootSearchRow`, `RootSearchAction`, or snippet source contracts unless current code makes the controller implementation impossible.

**Allowed Freedom:**

- The child action row value may be a lightweight render model that wraps `RootSearchAction` with a stable local ID.
- Filtering may be simple case-insensitive title matching unless the existing root-search fuzzy matcher can be reused without expanding scope.

**Do Not Change:**

- Do not add Delete to snippet secondary actions.
- Do not add disabled action display or unavailable reasons.
- Do not add aliases, favorites, reset ranking, or deeplinks.
- Do not change main palette search ranking or Root Search source behavior.

**Replan If:**

- Executable action derivation requires action availability checks not present in `RootSearchAction`.
- The controller cannot keep child state without changing public root-search models.

## Task 2: Dispatch Selected Action-List Entries

**Goal:** Return from the child action list dispatches the selected child action through the existing command-palette dispatch path.

**Files / Ownership:**

- Modify: `IbudoAppShell/CommandPalette/CommandPaletteController.swift`
- Test: `IbudoTests/CommandPaletteControllerTests.swift`

**Contract Delta:**

- Running a selected action-list entry builds `ActionRequest` from that `RootSearchAction`'s `actionID` and payload.
- Dispatch uses the original `openedContext`, not live focus.
- Successful dispatch records usage from the dispatch receipt and restores focus through the existing `restoreFocus` hook.
- Failed or unavailable dispatch restores the palette to an open state with feedback, matching current primary-action behavior.
- Confirmation-required actions reuse the existing confirmation callback and retry flow.
- Cancelled confirmation leaves the palette closed, matching current primary-action behavior.

**Required Evidence:**

- Add focused controller tests proving:
  - Copy/Edit style child actions dispatch with their payload.
  - Dispatch receives the originally captured context.
  - Usage records the receipt action ID.
  - Unavailable or failed child dispatch reopens palette with feedback.
  - Confirmation-required child action retries with `.confirmed(prompt.id)`.
- Passing focused check:

```sh
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteControllerTests
```

**Implementation Guidance:**

- Extract shared dispatch code from `runSelected()` into a helper that accepts a `RootSearchAction`.
- Keep the primary action path behavior unchanged by making `runSelected()` call the helper with the selected row primary action.
- Close the child action list before dispatch. Restore open state only for failure/unavailable paths that currently restore the main palette.

**Allowed Freedom:**

- If the helper needs a small internal enum to distinguish primary versus child dispatch for restoration, keep it private to the controller.

**Do Not Change:**

- Do not add new dispatcher APIs.
- Do not bypass confirmation policy.
- Do not special-case snippets in the controller.

**Replan If:**

- Existing confirmation behavior cannot be preserved when dispatching a child action.

## Task 3: Add Dedicated Action-List Keyboard Input

**Goal:** The child action list owns typing, Return, Escape, and arrow navigation while it is open.

**Files / Ownership:**

- Modify: `IbudoAppShell/CommandPalette/CommandPaletteSearchField.swift`
- Test: `IbudoTests/CommandPaletteOverlayTests.swift`

**Contract Delta:**

- Add a dedicated AppKit-backed action-list text field, or factor the existing search field so the child action list can use the same field-editor handling.
- The child field receives focus when the action list opens.
- Normal text input mutates only the action-list query.
- Return runs the selected action-list entry.
- Escape closes the action list and returns focus to the main palette.
- Up/down arrows move action-list selection.
- Up/down arrows still move action-list selection when option or command modifiers are held.
- Ordinary text input must remain text input; do not consume text keys broadly.

**Required Evidence:**

- Add focused tests in `CommandPaletteOverlayTests` proving:
  - delegate command selectors call child submit, escape, and normal arrow callbacks
  - modified up/down key equivalents are handled by the child field
  - unrelated key equivalents are not consumed
  - text-change callback mutates only the action-list query path
- Passing focused check:

```sh
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteOverlayTests
```

**Implementation Guidance:**

- Follow the existing `CommandPaletteSearchField` pattern.
- Use `control(_:textView:doCommandBy:)` as the primary path.
- For modified arrows, inspect the current/raw `NSEvent` where available and match up/down special keys, or add a narrow `performKeyEquivalent(with:)` override for command/option up/down.
- Do not add global or local event monitors unless runtime evidence shows responder-chain handling cannot catch required keys.

**Allowed Freedom:**

- The child field may share a reusable private text-field subclass with the main search field if that reduces duplication without changing main behavior.

**Do Not Change:**

- Do not change the main palette's `cmd+k`, Return, Escape, or normal arrow behavior except to guard it while the child action list is open.
- Do not intercept IME, marked text, accents, or ordinary editing commands outside the required action-list navigation keys.

**Replan If:**

- Modified arrow events are not observable in the field delegate or key-equivalent override during runtime verification.

## Task 4: Render Same-Window Child Overlay

**Goal:** The action list appears as a child overlay above the existing palette, with the parent visible but inert.

**Files / Ownership:**

- Modify: `IbudoAppShell/CommandPalette/CommandPaletteOverlay.swift`
- Modify as needed: `IbudoAppShell/CommandPalette/CommandPaletteController.swift`
- Test: `IbudoTests/CommandPaletteOverlayTests.swift`

**Contract Delta:**

- Render a child action-list overlay when controller action-list state is open.
- Main palette remains visible.
- Parent palette hit testing is disabled or guarded while the child is open.
- A transparent same-window dismissal target closes the child action list when clicking outside it.
- Clicking inside the child action list does not close it.
- The child overlay shows:
  - captured row title
  - filtered executable action rows
  - focused action search input
- Parent main selection cannot change while the child list is open.
- Bottom bar can keep showing the main selected row affordances; the child overlay owns active keyboard behavior.

**Required Evidence:**

- Add or update render-model tests proving:
  - action-list rows expose stable IDs and selected state
  - filtering changes only action-list rows
  - main selected row stays the captured row while action list is open
  - outside-dismiss callback closes action-list state without closing the main palette
- Passing focused check:

```sh
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteOverlayTests
```

**Implementation Guidance:**

- Use same-window SwiftUI layering with `ZStack` or `.overlay` and explicit z-order.
- Prefer a transparent full-window hit target for outside dismissal.
- Avoid `.popover`, `NSPopover`, or child windows unless same-window rendering fails under runtime evidence.
- Keep layout dense and consistent with the existing command palette; do not introduce card-heavy UI.
- Do not add visible explanatory text about keyboard shortcuts or feature behavior beyond normal labels.

**Allowed Freedom:**

- The child list may be anchored to a stable panel position first if precise selected-row anchoring would require fragile geometry. Revisit anchoring only if the resulting UI is clearly wrong in runtime evidence.
- If exact selected-row anchoring is straightforward with existing row IDs or anchor preferences, use it.

**Do Not Change:**

- Do not redesign the main command palette.
- Do not introduce a separate window or system popover by default.
- Do not add Raycast-only actions such as Favorites or Reset Ranking.

**Replan If:**

- The same-window overlay cannot render above the existing palette or cannot preserve focus in the running app.

## Task 5: Prove Snippet Action-List Behavior In Runtime

**Goal:** Runtime snippet rows expose and execute Paste, Copy, and Edit through the command palette action list without snippet-specific palette code.

**Files / Ownership:**

- Test: `IbudoTests/RuntimeLaunchBootstrapSnippetsTests.swift`
- Modify only if needed: `IbudoAppShell/CommandPalette/CommandPaletteController.swift`

**Contract Delta:**

- A snippet palette row action list contains Paste, Copy, and Edit in that order.
- Running Paste from the action list dispatches `snippet.paste` with only `snippet_id`.
- Running Copy from the action list dispatches `snippet.copy` with only `snippet_id` and writes the exact snippet body through the injected pasteboard closure.
- Running Edit from the action list dispatches `snippet.edit` with only `snippet_id` and opens the prefilled editor intent.
- The captured context remains the palette-open context.

**Required Evidence:**

- Add focused component tests under `RuntimeLaunchBootstrapSnippetsTests`.
- Passing focused check:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSnippetsTests
```

**Implementation Guidance:**

- Reuse existing snippet runtime fixtures:
  - `migratedSnippetsDatabase()`
  - injected `copyToPasteboard`
  - injected `openSnippetEditor`
  - existing runtime helper
- Prefer controller-level action-list calls over UI event synthesis in this component test.

**Allowed Freedom:**

- If one test can prove action list derivation and dispatch for all three snippet actions clearly, keep it as one test.
- Split Paste, Copy, and Edit into separate tests if failure diagnostics become unclear.

**Do Not Change:**

- Do not add snippet Delete to the palette action list.
- Do not change snippet paste target rules.
- Do not implement composer paste-target memory.
- Do not change snippet source row metadata unless existing metadata is wrong.

**Replan If:**

- Runtime snippet action execution requires changes outside the palette controller, existing dispatcher, or existing snippet handlers.

## Task 6: Final Verification And Cleanup

**Goal:** Focused automated evidence proves the scoped behavior, and the worktree contains no unrelated generated or experimental changes.

**Files / Ownership:**

- Verification: command output
- Inspection: git diff/status

**Contract Delta:**

- No production code outside the scoped command palette paths changes unless earlier tasks produced a documented replan.
- No project file changes unless new files or target wiring required them.
- No large artifacts or temporary build directories remain.

**Required Evidence:**

Run the focused checks that match changed files:

```sh
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteControllerTests
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteOverlayTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSnippetsTests
```

If any implementation changes `IbudoCommands`, also run:

```sh
just swiftpm-test
```

Inspect the final diff:

```sh
git status --short
git diff --stat
git diff -- IbudoAppShell/CommandPalette IbudoTests/CommandPaletteControllerTests.swift IbudoTests/CommandPaletteOverlayTests.swift IbudoTests/RuntimeLaunchBootstrapSnippetsTests.swift
```

**Implementation Guidance:**

- Keep failures falsifiable. If keyboard behavior fails in runtime, instrument which AppKit hook receives the key before changing architecture.
- If focused Xcode checks are repeatedly slow without source changes, use `just build-for-testing` followed by `just test-without-building` with the relevant scheme.

**Do Not Change:**

- Do not commit unless explicitly requested.
- Do not run destructive cleanup commands.
- Do not change unrelated docs, task trackers, or completion records.

**Replan If:**

- Focused tests pass but runtime evidence shows the child overlay is visually or interactively wrong.
- AppKit modified-arrow handling cannot be proven with unit tests and needs a manual runtime instrumentation slice.

## Final Acceptance

The implementation is complete when:

- `cmd+k` opens a child action list for the selected command palette row.
- The child action list includes only executable actions, with primary first.
- The child action list owns typing, Return, Escape, and up/down navigation while open.
- Modified up/down arrows move action-list selection while open.
- Main palette selection and query remain unchanged while the child action list is open.
- Clicking outside the child action list closes only the child list.
- Return dispatches the selected action-list action through the existing dispatcher with the original captured context and payload.
- Snippet rows expose and dispatch Paste, Copy, and Edit through the action list.
- Excluded work remains absent: disabled action display, unavailable reasons, favorites, reset ranking, aliases, deeplinks, text-input flows, snippet Delete in palette, composer paste-target behavior, and new dispatcher APIs.
