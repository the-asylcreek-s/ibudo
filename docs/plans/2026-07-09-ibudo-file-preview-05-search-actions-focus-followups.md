# Ibudo File Preview 05 Search Actions And Focus Follow-ups Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Make indexed Files search file-only, nvim-aware, action-complete, and visually hand focus to a successfully opened file target.

**Architecture:** Keep index/runtime ownership unchanged and express the new behavior through `FileTreePanelModel` request builders plus Files-panel view wiring. Filter containers at the panel projection seam, reuse existing action IDs for search-row activation and menus, and use a Files-search blur request token to resign only that native field after successful open dispatches.

**Tech Stack:** Swift 6, SwiftUI, AppKit interop, Swift Testing, XCTest, XcodeGen.

**Source Spec:** `docs/specs/2026-07-09-ibudo-file-preview-05-search-actions-focus-followups-design.md`

---

## Constraints

- Work on the existing `codex/file-preview-05` branch.
- Do not modify either approved parent design.
- Do not change index, storage, watcher, ranking, or query-policy behavior.
- Keep the search query and result selection after activation.
- Preserve normal file-row behavior and existing action IDs.
- Run Swift/Xcode commands with code coverage disabled and the shared DerivedData path through repo `just` recipes.
- Do not commit unless the user explicitly requests it.

## File And Ownership Map

- Modify: `IbudoAppShell/FileTree/FileTreePanelModels.swift`
  Owns file-only search projection and search-row action requests.
- Modify: `IbudoAppShell/FileTree/FileTreePanelView.swift`
  Owns primary activation, context-menu presentation, and native field focus handoff.
- Test: `IbudoTests/FileTreePanelViewTests.swift`
  Proves filtering, action selection and payloads, focus-release signaling, and preserved selection behavior.
- Test: `IbudoTests/RuntimeLaunchBootstrapTests+CommandPalette.swift`
  Preserves the existing palette nvim and Preview focus regression coverage.
- Verification: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`
  Guards normal Files-panel actions and runtime dispatch.

## Task 1: File-Only Search Projection

**Goal:** Files indexed search exposes only actionable non-container records.

**Files / Ownership:**

- Modify: `IbudoAppShell/FileTree/FileTreePanelModels.swift`.
- Test: `IbudoTests/FileTreePanelViewTests.swift`.

**Contract Delta:**

- `visibleSearchRows(for:)` excludes every record for which `FileTreePolicy.isContainerKind` is true.
- Directories and packages do not participate in selection reconciliation, result counts, limited-result presentation, or empty-state decisions.
- File, symlink, and unknown non-container records retain current ordering and metadata.

**Required Evidence:**

1. Add a failing component test with mixed file, directory, and package results.
2. Prove the visible rows and search content/count contain only the file-like rows.
3. Run:

   ```sh
   just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests
   ```

4. Implement the projection filter and rerun until the focused suite passes.

**Do Not Change:**

- File-search indexing, stored records, ranking, result limits, or root identity.

**Replan If:**

- Container identity is unavailable at the panel projection seam.

## Task 2: Nvim-Aware Search Primary Action And Requests

**Goal:** Mouse and Return use one search-row primary-action policy, with explicit nvim pane targeting when available.

**Files / Ownership:**

- Modify: `IbudoAppShell/FileTree/FileTreePanelModels.swift`.
- Test: `IbudoTests/FileTreePanelViewTests.swift`.

**Contract Delta:**

- Add search-row overloads or equivalent request builders for nvim, copy path, copy relative path, reveal, and external open.
- Search primary action resolves to `tool.nvim.open_file` with `current_window`, `path`, and source `pane_id` when `hasNvimOpenActions` is true.
- Without nvim, primary action remains `file_preview.open` with `path` and `root_path`.
- `selectedSearchResultPrimaryAction(model:)` uses that same resolver, so Return and mouse activation cannot diverge.

**Required Evidence:**

1. Add failing model tests for exact nvim and non-nvim primary IDs and payloads.
2. Add failing tests for the exact search-row copy/reveal/external request payloads.
3. Run the focused component suite, implement the smallest request-builder change, and rerun green.

**Implementation Guidance:**

- Reuse the Files root's `sourcePaneContentID`; do not consult global focus at activation time.
- Share private path-based request construction between normal and search rows where it reduces drift without changing public behavior.

**Do Not Change:**

- Nvim discovery, runtime capability resolution, action handlers, or normal row primary behavior.

**Replan If:**

- The Files root source pane cannot provide a stable explicit nvim target.

## Task 3: Search Row Context Menu

**Goal:** Search file rows expose the same applicable actions and ordering as normal file rows.

**Files / Ownership:**

- Modify: `IbudoAppShell/FileTree/FileTreePanelView.swift`.
- Test: `IbudoTests/FileTreePanelViewTests.swift` where request construction can be tested without SwiftUI structure inspection.

**Contract Delta:**

- Add the normal file menu to every visible search row: Open Preview; optional Open in nvim submenu with current, vertical, and horizontal modes; Copy Path; Copy Relative Path; Reveal in Finder; Open Externally; Refresh.
- Open actions use the search-row request builders and explicit source pane target.
- Non-open actions preserve search-field focus.
- Normal file rows continue using the same menu behavior and ordering.

**Required Evidence:**

1. Establish failing request-order/payload coverage at the model seam or an adaptable internal menu-action model seam.
2. Implement a shared menu presentation or a narrow search-row wrapper around the existing menu actions.
3. Rerun `FileTreePanelViewTests` and the runtime file-tree guard.

**Implementation Guidance:**

- Prefer sharing menu presentation between normal and search rows so later action changes cannot drift.
- Do not expose folder-only refresh targeting because search containers no longer render.

**Do Not Change:**

- Context menus outside the Files panel or action availability boundaries.

**Replan If:**

- Sharing the menu would require a broad app-wide action-menu abstraction; use a local Files-search wrapper instead.

## Task 4: Native Search Focus Handoff

**Goal:** A successful search open removes native visual focus from the search field while preserving the search session.

**Files / Ownership:**

- Modify: `IbudoAppShell/FileTree/FileTreePanelView.swift`.
- Test: `IbudoTests/FileTreePanelViewTests.swift`.

**Contract Delta:**

- The AppKit-backed search field receives a monotonically increasing blur request token.
- Successful Preview or nvim opens increment the token; failed, unavailable, or confirmation results do not.
- The representable handles a new token once by resigning its field editor through the field's owning window.
- Query text, visible results, and selected search-result ID remain unchanged.
- Copy, reveal, external-open, and refresh actions do not request field blur.

**Required Evidence:**

1. Add a failing unit/component test for one-shot token handling against an AppKit field/window seam.
2. Add failing dispatch-result coverage showing success requests blur and failure does not.
3. Implement the local field token and open-dispatch wrapper.
4. Rerun `FileTreePanelViewTests`.
5. Preserve the existing runtime assertion that palette Preview leaves the created Preview pane selected and keyboard-owned.

**Implementation Guidance:**

- Keep the focus handoff local to `FileTreePanelSearchField`; do not use `NSApp.keyWindow` or modify global focus coordination.
- Resign only after dispatch succeeds so error recovery remains in the search field.

**Do Not Change:**

- `FocusTransitionCoordinator`, command-palette restoration, pane ownership, or global native-input routing.

**Replan If:**

- The representable cannot identify or resign its own field editor without global window access.

## Task 5: Regression And Build Verification

**Goal:** Prove the follow-ups work without regressing the completed Files search, palette actions, or normal file rows.

**Required Evidence:**

Run in order:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests
swift test --filter FileSearchRootSearchSourceSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testCommandPaletteIncludesCurrentRootFileRows
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
just build-debug-app
git diff --check
```

Expected results: all selected tests pass, the debug build reports
`** BUILD SUCCEEDED **`, and the diff check is clean.

Manual UI acceptance remains user-owned:

- search field loses visual focus after successful Preview open;
- nvim-backed search activation opens in current nvim window;
- no folders or packages appear in search results;
- search-row context menu matches normal file rows.

**Do Not Change:**

- Completion tracker state, approved parent designs, or unrelated runtime behavior.

**Replan If:**

- Fixing the responder handoff requires app-wide focus changes or runtime evidence contradicts the local-field diagnosis.

## Final Verification

- Every visible search result is actionable.
- Mouse and Return share the same nvim-aware primary resolver.
- Search context-menu actions match normal file-row actions and target the source nvim pane explicitly.
- Successful opens surrender native search focus without clearing the query or selection.
- Failed opens and non-open actions preserve search focus.
- Existing palette nvim behavior, Preview pane ownership, and normal Files rows remain intact.
- Both approved parent design files have no diff.
