# Ibudo Panes Layout 02 Design

Date: 2026-06-06

## Purpose

This document defines the design for `panes-layout.02: Split Tree Runtime`.

The task replaces the single-slot placeholder layout from `panes-layout.01` with a real per-workspace-tab split tree. It adds split-right, split-down, nested layout, resize, stable pane-slot identity, stable pane-content identity through layout changes, and versioned layout serialization.

No product questions remain after reviewing the project docs, completion tracker, current code, and local references.

## Reference Contracts

This design cites:

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `panes-layout.02` purpose, dependencies, exit criteria, and downstream tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed dependencies and current task status.
- `docs/specs/2026-06-05-ibudo-panes-layout-01-design.md` and completion evidence for the current workspace-tab runtime.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md` for pane slot, pane content, focus, context, capture, and restore ownership.
- `docs/specs/2026-06-02-ibudo-product-boundary-contract-design.md` for approved pane types and non-goals.
- `docs/specs/2026-06-02-ibudo-native-architecture-contract-design.md` for Bonsplit as split-layout mechanics only.
- `docs/specs/2026-06-02-ibudo-app-shell-03-design.md` for target/module boundaries.
- `docs/architecture-decisions/01-app-state-and-pane-model.md`, `02-bonsplit-integration.md`, `03-persistence-and-restore-model.md`, `04-pane-content-lifecycle.md`, `14-app-shell-and-navigation-architecture.md`, `15-workspace-tab-and-pane-operations-architecture.md`, `18-pane-identity-titles-indexes-and-terminal-metadata.md`, and `20-data-model-and-storage-architecture.md`.

Local references reviewed:

- Muxy: recursive split node model, separate split/focus reducers, Codable layout snapshots, and tab-area/content separation.
- cmux/Bonsplit: `BonsplitController`, delegate callbacks, split buttons, geometry/tree snapshots, `keepAllAlive`, and the need to disable interaction for inactive surfaces.
- Macterm: recursive split tests, resize clamping, deepest matching resize ancestor, and stable pane UUIDs through split/remove/resize.
- Warp: launch-config layout trees and the lesson that saved layout should filter invalid panes rather than restore junk.
- Zed: active pane/workspace context should stay compact and should not make Ibudo an editor.
- T3Code: explicit package boundaries and contract-first state projection.

## Decision

Implement `panes-layout.02` as a cmux-style Bonsplit integration:

1. Bonsplit is the actual split/tab layout engine.
2. Bonsplit owns split topology, nested layout rendering, pane geometry, divider resizing, focusable pane containers, tab movement mechanics, close-pane mechanics, and layout/tree snapshots.
3. Ibudo owns workspace tab state, stable pane/content IDs, placeholder pane content, Split Right / Split Down placeholder buttons, and the versioned serialized Ibudo layout format.
4. A narrow adapter owns mapping Bonsplit pane/tab IDs to Ibudo IDs, converting Bonsplit tree/layout snapshots into Ibudo layout state, and routing split/focus callbacks back into Ibudo state.
5. Broad command, shortcut, menu, palette, close, move, rename, maximize, and drag/drop product operations remain deferred to later tasks unless a minimal hook is required for Bonsplit wiring.

The important boundary is: Bonsplit controls where panes are; Ibudo controls what panes are.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Bonsplit engine with Ibudo ID/snapshot adapter | Selected | Matches the agreed cmux-style architecture: Bonsplit owns mechanics while Ibudo owns product identity and serialized layout state. |
| Pure Ibudo split tree plus custom SwiftUI renderer | Rejected | This is closer to Muxy and duplicates Bonsplit's agreed role. |
| Wrap a manual `LazyVGrid` inside a Bonsplit-named adapter | Rejected | It imports the dependency without using Bonsplit meaningfully, so it does not satisfy the architecture contract. |
| Import Bonsplit directly into `WorkspaceTabStore` | Rejected | Makes the domain store depend on SwiftUI/AppKit-shaped layout machinery and blurs product state with UI mechanics. |

## Scope

Included:

- One Bonsplit controller per workspace tab.
- Pane slot records independent from pane content records.
- Split right and split down from a target placeholder pane.
- Nested split layout and divider resizing through Bonsplit.
- Stable pane slot IDs and pane content IDs across focus and resize changes.
- Versioned Ibudo layout serialization derived from Bonsplit tree/layout snapshots.
- Shell rendering through real Bonsplit pane/tab layout with one placeholder content tab per pane.
- Runtime/test evidence for no overlap at common desktop window sizes.
- Lightweight layout traces.

Excluded:

- Real terminal, SSH, browser, file preview, or Changes runtime handles.
- Pane focus lifecycle beyond keeping existing placeholder focus fields coherent enough for `.03`.
- Custom `LazyVGrid`/manual split rendering.
- Command palette, keyboard shortcut, menu, close, move, rename, maximize, and drag/drop product operations.
- Bonsplit tab/pane operations beyond the minimal hooks required to create/focus split panes and keep state coherent.
- SQLite session snapshot writes and restore.
- Composer targeting changes.
- Sidebar retargeting changes.
- Process restore, scrollback restore, or startup command execution.

## Module Boundary

| Target | Responsibility |
| --- | --- |
| `IbudoCore` | Existing stable IDs and pane kind contracts. Add only neutral split direction/edge value types if they are needed across modules. |
| `IbudoPaneRuntime` | Workspace tab state, stable pane slot/content records, Bonsplit-to-Ibudo ID maps, versioned Ibudo layout snapshot DTOs, validation, and traces. No SwiftUI, AppKit, storage, or command dependency. It may define neutral adapter contracts but must not render UI. |
| `IbudoAppShell` | Bonsplit controller/view adapter, placeholder pane content rendering, split buttons, Bonsplit delegate bridge, and shell projection. It may import Bonsplit because this is the layout engine boundary. |
| `Ibudo` | Dependency assembly, one Bonsplit-backed layout runtime per workspace tab, selected-tab projection, adapter lifetime, and post-mutation shell refresh. |
| `IbudoCommands` | No required new pane-operation actions in this task. Existing workspace-tab actions continue to work. |

Bonsplit should be added as an explicit app dependency before implementation. Do not import it from another reference app path. If the dependency source or license cannot be verified, stop at the implementation plan checkpoint rather than hand-rolling replacement mechanics.

## State Model

`WorkspaceTabLayoutState` becomes the versioned Ibudo snapshot derived from Bonsplit:

```text
WorkspaceTabLayoutState
  version: 1
  root: SerializedSplitLayoutNode
  selectedSlotID: PaneSlotID?
  slotRecords: [PaneSlotRecord]
  lastGeometrySnapshot: LayoutGeometrySnapshot?
```

`SerializedSplitLayoutNode` is:

```text
leaf(slotID)
split(id, axis, ratio, first, second)
```

The adapter fills this state from Bonsplit `treeSnapshot()` and `layoutSnapshot()` after split, focus, and geometry callbacks. Ibudo does not hand-render this tree in `.02`; it stores it so downstream restore can rebuild Bonsplit later.

`PaneSlotRecord` owns:

```text
id
contentIDs
selectedContentID
createdAt
updatedAt
```

`PaneContentRecord` remains the user-facing pane identity. A split creates a new slot and a new placeholder terminal pane content record for now. The placeholder is still product state only; it does not launch a shell.

Axis and edge mapping:

| User operation | Tree axis | New slot position |
| --- | --- | --- |
| Split right | horizontal | second |
| Split down | vertical | second |

Initial tab layout:

```text
leaf(slot-1)
slot-1 -> [pane-1]
pane-1 -> placeholder terminal content
```

After split right:

```text
split(horizontal, 0.5,
  leaf(slot-1),
  leaf(slot-2)
)
```

After splitting `slot-2` down:

```text
split(horizontal, 0.5,
  leaf(slot-1),
  split(vertical, 0.5,
    leaf(slot-2),
    leaf(slot-3)
  )
)
```

## Bonsplit Adapter

The adapter owns one Bonsplit controller per workspace tab runtime surface, keyed by `WorkspaceTabID`. The app layer resolves the visible surface from the native window's mapped `WorkspaceTabID`; the globally selected tab is only a fallback for first-window registration. The selected workspace tab is visible and interactive; inactive workspace-tab surfaces may stay alive but must not intercept input.

Responsibilities:

- Create and retain one `BonsplitController` per workspace tab.
- Initialize each controller with one Bonsplit tab that maps to the initial Ibudo placeholder pane content.
- Map Bonsplit `PaneID` to Ibudo `PaneSlotID`.
- Map Bonsplit `TabID` to Ibudo `PaneContentID`.
- Translate placeholder Split Right / Split Down button presses into Bonsplit `splitPane` calls.
- After a split, allocate a stable Ibudo pane slot/content ID, create the corresponding Bonsplit tab/pane, focus the new Bonsplit pane, and update the Ibudo snapshot from Bonsplit tree/layout snapshots.
- Translate Bonsplit focus, geometry, tree, close-pane, and tab movement callbacks into Ibudo layout state updates when those callbacks occur through required engine mechanics.
- Keep inactive workspace-tab controllers non-interactive.
- Render placeholder content for each pane content record.
- Route placeholder split-right and split-down button presses through Bonsplit, then reconcile the resulting Bonsplit state into Ibudo layout state.

Adapter rules:

- Bonsplit IDs never leave the adapter as product identity.
- Ibudo IDs are the source of truth in tests, diagnostics, action context, and serialized state.
- Bonsplit tree/layout snapshots are converted into a versioned Ibudo layout snapshot after meaningful topology or geometry changes.
- Geometry callbacks update memory state only in `.02`; SQLite writes wait for `storage-restore.02`.
- Bonsplit tab close/move/reorder/drag/drop affordances should be disabled or ignored unless required for engine mechanics.
- `contentViewLifecycle` should be `keepAllAlive` to match future terminal/browser lifecycle needs.
- `allowCloseLastPane` must be false.

## Behavior

Split right:

- Target the pane slot containing the placeholder whose Split Right button was pressed.
- Ask Bonsplit to split the target Bonsplit pane horizontally and place the new pane on the right.
- Allocate new stable Ibudo pane slot and pane content IDs.
- Create one placeholder Bonsplit tab/content surface in the new Bonsplit pane.
- Focus the new Bonsplit pane.
- Reconcile Bonsplit tree/layout snapshots into `WorkspaceTabLayoutState`.
- Preserve all existing pane content IDs.
- Select the new slot as layout selection metadata; full pane content focus semantics wait for `.03`.

Split down:

- Target the pane slot containing the placeholder whose Split Down button was pressed.
- Same as split right, using a vertical split and placing the new slot second.

Resize:

- Bonsplit owns divider interaction, nested layout rendering, pane geometry, and ratio updates.
- The adapter records Bonsplit geometry/tree snapshots after meaningful divider changes.
- Resize must not change pane slot IDs, pane content IDs, pane content indexes, or selected workspace tab.
- Continuous drag notifications may update in-memory layout; SQLite persistence remains deferred.

Nested layout:

- Bonsplit owns nested split topology.
- Splitting a nested pane changes only the target Bonsplit pane branch.
- Sibling branches and their pane content records are preserved.
- Layout validation rejects trees with duplicate slot IDs, missing slot records, missing pane content records, unsupported versions, or non-finite ratios.

## Serialization

Layout serialization is a versioned, app-owned state shape:

```text
SplitLayoutSnapshotV1
  version
  root
  selectedSlotID
  slots
```

Serialized nodes:

```text
leaf:
  slotID

split:
  splitID
  axis
  ratio
  first
  second
```

Serialized slots:

```text
slotID
contentIDs
selectedContentID
```

Bonsplit tree snapshots provide structural topology; Bonsplit layout snapshots provide geometry evidence. Ibudo serializes a versioned, app-owned snapshot derived from those values rather than persisting raw Bonsplit objects directly.

`storage-restore.02` will decide table writes and restore ordering. This task only proves that the state can encode/decode and validate.

## Shell Integration

Replace `PaneCanvasView` with a selected-tab Bonsplit pane layout surface.

Visible behavior:

- One default Bonsplit pane/tab renders at launch.
- Split state renders through Bonsplit as multiple placeholder pane surfaces.
- Each placeholder pane shows the pane display index and effective title.
- Each placeholder pane includes two temporary controls: Split Right and Split Down.
- The temporary split controls dispatch directly through the Bonsplit adapter/runtime path, not through command registry, shortcuts, menus, or command palette.
- Empty pane slots should not appear in normal `.02` flows.
- The composer remains over the bottom drawer region without overlapping split panes.
- Native macOS titlebar/tab chrome remains the visible tab presentation.
- No app-owned SwiftUI tab strip or workspace/tab breadcrumb is added to the content surface.
- Each native tab window hosts the Bonsplit surface for that window's mapped `WorkspaceTabID`.
- Right sidebar, status bar, composer drawer, and window glass background keep their existing behavior.

The screenshot evidence should cover at least:

- single pane
- split right
- split down
- nested right-then-down
- a resized nested layout

Common desktop sizes:

- 1280 x 800
- 1440 x 900
- 1728 x 1117 or current MacBook default equivalent

## Diagnostics

Add lightweight runtime traces when a recorder is available:

| Event | Span |
| --- | --- |
| Split right | `pane_layout.split_right` |
| Split down | `pane_layout.split_down` |
| Resize | `pane_layout.resize` |
| Layout validation failure | `pane_layout.validation_failed` |
| Bonsplit callback reconciliation | `pane_layout.reconcile` |

Trace context should include workspace tab ID, target slot ID, created slot ID when available, created pane content ID when available, split ID when available, and source (`runtime_api`, `bonsplit_delegate`, or `test_fixture`).

Routine split/resize successes are trace-only. Activity Events are reserved for user-visible dispatch failures, invalid payloads, impossible layout recovery, or future restore failures.

## Error Handling

Errors are model-level results.

| Case | Result |
| --- | --- |
| Split missing slot | No mutation; return not found. |
| Split slot missing selected content | No mutation; return invalid layout. |
| Duplicate slot or content IDs | No mutation; return validation failure. |
| Resize missing split | No mutation; return not found. |
| Resize non-finite ratio | No mutation; return validation failure. |
| Decode unsupported version | Return unsupported version. |
| Bonsplit callback references unknown ID | Ignore callback, record trace warning. |

The UI should show no crash state for model errors. It may keep the prior valid layout and record diagnostics.

## Testing

Unit tests should cover:

- default workspace tab has one root slot and one placeholder terminal content
- split right creates a horizontal branch with original slot first and new slot second
- split down creates a vertical branch with original slot first and new slot second
- nested split replaces only the targeted leaf
- split preserves existing pane content IDs
- split allocates unique slot and content IDs after earlier tab create/close churn
- pane content display indexes remain session metadata and do not attach to split areas
- resize clamps ratios
- resize updates the deepest matching split
- resize does not change pane slot or content IDs
- serialization encodes/decodes version 1
- validation rejects duplicate IDs and missing records
- workspace tab create/rename/select/close tests from `.01` still pass
- selected tab layout is independent from other workspace tabs
- layout traces include workspace tab and pane slot context

Adapter/shell tests should cover:

- shell renders one pane from the runtime layout for the native window's mapped workspace tab
- split right/down updates visible pane count
- nested layout projects expected pane descriptors
- inactive workspace-tab layout surfaces do not receive interactions
- Bonsplit callback reconciliation maps external IDs to Ibudo IDs
- no custom `LazyVGrid` or manual split renderer owns pane topology
- no app-owned SwiftUI tab strip or workspace/tab breadcrumb is visible in the content surface
- native titlebar tab selection and logical titles remain coherent after pane layout updates
- composer drawer does not overlap split panes at tested desktop sizes
- window glass background, right sidebar, composer drawer, and status bar remain visible without overlap

Runtime evidence should include:

```text
xcodebuild test ... ** TEST SUCCEEDED **
xcodebuild build ... ** BUILD SUCCEEDED **
just lint
git diff --check
desktop screenshots for single, split-right, split-down, nested, and resized layouts with no overlap
```

## Completion Evidence

`panes-layout.02` is complete when:

```text
Panes split right and down.
Nested layouts resize predictably.
Pane IDs remain stable across focus and resize changes.
Layout can be serialized as versioned state.
Desktop screenshots show no overlap at common window sizes.
```

Implementation notes should also confirm:

- Bonsplit is integrated only through the adapter boundary.
- No real terminal/browser/file/Changes runtime was added.
- No SQLite session restore writes were added.
- No broad pane-operation shortcut, menu, palette, move, close, drag/drop, or maximize behavior was added.
- Existing completed workspace-tab, command-system, storage, diagnostics, and app-shell tests still pass.

## Relationship To Adjacent Tasks

This task unblocks:

- `panes-layout.03`, which will make pane content focus and lifecycle authoritative.
- `storage-restore.02`, which will persist structural session state and layout snapshots.
- `terminal.02`, `browser.02`, and `file-preview.02`, which need stable layout slots and pane content IDs before real surfaces are hosted.

`panes-layout.04` remains responsible for full user-facing pane operations through shortcuts, palette, menus, visible controls, confirmations, and title/index disambiguation.
