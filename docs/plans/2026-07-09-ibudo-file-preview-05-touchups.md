# Ibudo File Preview 05 Touchups Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Improve Files search styling and keyboard navigation, and add context-aware ordered actions to Root Search file rows.

**Architecture:** Keep file indexing and runtime ownership unchanged. Add transient search-result selection to the existing Files panel view state, use a narrow AppKit-backed search field for key interception and placeholder styling, and compose Root Search file actions from the captured action context using existing action IDs.

**Tech Stack:** Swift 6, SwiftUI, AppKit interop, Swift Testing, XCTest, XcodeGen.

**Source Spec:** `docs/specs/2026-07-09-ibudo-file-preview-05-touchups-design.md`

---

## Constraints

- Work on the existing `codex/file-preview-05` branch.
- Do not change index, storage, watcher, ranking, or query-policy behavior.
- Keep normal empty-query tree navigation intact.
- Preserve the existing Files-panel availability boundary for `file_tree.*`
  actions; this follow-up changes row composition, not global action scope.
- Do not persist search-result selection or file-row command usage.
- Run Swift/Xcode commands outside sandboxing with code coverage disabled and
  the shared DerivedData path through the repo `just` recipes.
- Do not commit unless the user explicitly requests it.

## File And Ownership Map

- Modify: `IbudoCommands/RootSearch/FileSearchRootSearchSource.swift`
  Owns ordered primary and secondary Root Search actions for file records.
- Modify: `SwiftPMTests/IbudoCommandsSwiftPMTests/FileSearchRootSearchSourceSwiftPMTests.swift`
  Proves action order, payloads, nvim targeting, and no-nvim fallback.
- Modify: `IbudoAppShell/FileTree/FileTreePanelModels.swift`
  Owns transient indexed-search selection and keyboard intent results.
- Modify: `IbudoAppShell/FileTree/FileTreePanelView.swift`
  Owns Files search input bridging, row layout, selection rendering, scrolling,
  and activation wiring.
- Modify: `IbudoTests/FileTreePanelViewTests.swift`
  Proves search selection behavior, layout contract values, query clearing, and
  preserved tree behavior.
- Modify if integration coverage requires it:
  `IbudoTests/RuntimeLaunchBootstrapTests+CommandPalette.swift`
  Proves captured nvim context reaches file-row action composition.
- Modify: `docs/specs/2026-07-09-ibudo-file-preview-05-touchups-design.md`
  Records approval state only; the approved behavioral contract remains fixed.

## Task 1: Context-Aware Root Search File Actions

**Goal:** File rows expose the approved ordered action list and choose nvim or
Preview as primary from the captured last terminal-like pane.

**Files / Ownership:**

- Modify: `IbudoCommands/RootSearch/FileSearchRootSearchSource.swift`.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/FileSearchRootSearchSourceSwiftPMTests.swift`.
- Test if necessary: `IbudoTests/RuntimeLaunchBootstrapTests+CommandPalette.swift`.

**Contract Delta:**

- Detect nvim only from
  `context.capturedActionContext.lastTerminalLikePane.resolvedTerminalContext.nvim.status == .available`.
- With nvim, primary is `tool.nvim.open_file` with current-window mode and the
  captured pane ID. Secondary order is vertical split, horizontal split, Open
  Preview, Copy Path, Copy Relative Path, Reveal in Finder, Open Externally.
- Without nvim, primary is Open Preview. Secondary order is Copy Path, Copy
  Relative Path, Reveal in Finder, Open Externally.
- Use existing `path`, `root_path`, `mode`, and `pane_id` payload contracts.
- Keep `actionID` on the row itself nil so file rows do not enter command-usage
  persistence.

**Required Evidence:**

1. Add failing Swift Testing cases for exact action titles, IDs, order, modes,
   pane targeting, and no-nvim fallback.
2. Run:

   ```sh
   swift test --filter FileSearchRootSearchSourceSwiftPMTests
   ```

3. Implement the smallest source change and rerun until all selected tests pass.
4. If runtime context construction needs coverage, run:

   ```sh
   just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testCommandPaletteIncludesCurrentRootFileRows
   ```

**Implementation Guidance:**

- Build the common Preview/copy/external actions once per record.
- Build the nvim action trio only when the captured context is available.
- Explicitly include `pane_id` rather than relying on dispatch-time focus.

**Do Not Change:**

- `RootSearchContext` shape, file candidate caching, ranking, result limits, or
  action handler availability.

**Replan If:**

- The captured context cannot distinguish available nvim without querying
  runtime state during search, or existing action payload schemas reject the
  approved payloads.

## Task 2: Transient Files Search Selection

**Goal:** Indexed Files results support palette-like Up/Down selection and
Return activation without changing lazy tree selection.

**Files / Ownership:**

- Modify: `IbudoAppShell/FileTree/FileTreePanelModels.swift`.
- Test: `IbudoTests/FileTreePanelViewTests.swift`.

**Contract Delta:**

- Add a transient selected search-result ID separate from `selectedEntryID`.
- Down selects the first visible result when none is selected; Up selects the
  last. Subsequent movement clamps at the list boundaries.
- Preserve selection when a compatible result refresh still contains the ID;
  otherwise select the first visible result.
- Clearing the query clears search selection and leaves tree selection intact.
- Return produces the existing `file_preview.open` request for the selected
  result.

**Required Evidence:**

1. Add failing XCTest cases for initial selection, both directions, boundary
   clamping, compatible refresh, missing-selection fallback, query clearing,
   Return payload, and tree-selection preservation.
2. Run:

   ```sh
   just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests
   ```

3. Implement state/model behavior and rerun until the focused suite passes.

**Implementation Guidance:**

- Keep selection transitions pure in `FileTreePanelViewState` so view code only
  forwards keyboard intents and dispatches returned requests.
- Prefer `FileSearchRecordID` for selection identity.

**Do Not Change:**

- Existing `FileTreePanelKeyboardIntent`, tree selection persistence, expanded
  directory state, or empty-query actions.

**Replan If:**

- Search-result identity cannot remain stable across compatible snapshots.

## Task 3: Search Field Bridge And Result Layout

**Goal:** The Files search field uses the approved placeholder tone and reliably
routes navigation keys while result rows gain approved internal and inter-row
spacing.

**Files / Ownership:**

- Modify: `IbudoAppShell/FileTree/FileTreePanelView.swift`.
- Test: `IbudoTests/FileTreePanelViewTests.swift`.

**Contract Delta:**

- Add a narrow `NSViewRepresentable`-backed field local to the Files panel.
- Style its placeholder with the AppKit equivalent of
  `AppChromeStyle.tertiaryText`; preserve current typed-text font and color.
- Intercept Up, Down, and Return while retaining field focus and ordinary text
  editing.
- Render 42-point result content, 3-point title/path spacing, and 4-point gaps
  between file rows.
- Highlight the selected result inside its row and scroll it into view when
  keyboard selection changes.
- Mouse activation selects the row before dispatching its existing primary
  action.

**Required Evidence:**

1. Add failing component assertions for exposed layout constants or render
   model values, placeholder styling configuration, and view-state callbacks.
2. Run:

   ```sh
   just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests
   ```

3. Implement the field and layout wiring, then rerun until the suite passes.
4. Run the integration guard:

   ```sh
   just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
   ```

**Implementation Guidance:**

- Follow the existing command-palette `NSTextField` interception pattern without
  refactoring or importing palette-specific controller behavior.
- Use `ScrollViewReader` with stable result IDs for keyboard scrolling.
- Keep visual dimensions in a small Files-search layout namespace so tests do
  not inspect private SwiftUI structure.

**Do Not Change:**

- Command-palette search input, Files toolbar dimensions, filters, status rows,
  index state rendering, or tree-row layout.

**Replan If:**

- AppKit field interception requires changing shared focus ownership or the
  command-palette input implementation.

## Task 4: Regression And Build Verification

**Goal:** Prove the touchups preserve completed `file-preview.05` behavior and
produce a buildable debug app.

**Files / Ownership:**

- Verification only unless a directly caused regression requires a scoped fix.

**Required Evidence:**

Run in order:

```sh
swift test --filter FileSearchRootSearchSourceSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testCommandPaletteIncludesCurrentRootFileRows
just build-debug-app
git diff --check
```

Expected results: all selected tests pass, the debug build reports
`** BUILD SUCCEEDED **`, and the diff check is clean.

Manual UI verification remains user-owned for placeholder tone, row breathing
room, keyboard feel/scrolling, and palette action ordering in nvim and non-nvim
contexts.

**Do Not Change:**

- Completion tracker state or the completed parent design/plan/completion docs.

**Replan If:**

- A focused regression requires index/storage/watcher changes or a shared
  command-palette refactor.

## Final Verification

- Every approved touchup maps to an automated test or named manual acceptance
  check.
- Nvim primary selection is based only on the captured last terminal-like pane
  and all nvim payloads target that pane explicitly.
- Search selection remains transient and does not alter tree selection.
- Placeholder, row height, internal spacing, and inter-row spacing match the
  approved design constants.
- No file mutation, persistence, indexing, storage, watcher, ranking, or shared
  palette-input behavior is added.
- The complete focused command block in Task 4 passes on the final diff.
