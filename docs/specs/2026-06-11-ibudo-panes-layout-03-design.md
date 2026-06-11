# Ibudo Panes Layout 03 Design

Date: 2026-06-11

## Purpose

This document defines the design for `panes-layout.03: Pane Focus And Lifecycle`.

The task turns pane content records into the authoritative unit for focus, lifecycle, context, close, replacement, move, and action-context projection. It builds on the completed workspace-tab model and Bonsplit split tree runtime without adding full user-facing pane operations.

No product questions remain after reviewing the project docs, completion tracker, current code, and local references.

## Reference Contracts

This design cites:

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `panes-layout.03` purpose, dependencies, exit criteria, and downstream tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed dependencies and current status.
- `docs/specs/2026-06-05-ibudo-panes-layout-01-design.md` and completion evidence for `WorkspaceTabStore`, workspace-tab actions, action-context projection, and trace wiring.
- `docs/specs/2026-06-06-ibudo-panes-layout-02-design.md` and completion evidence for Bonsplit-backed split state, stable pane slot/content IDs, layout snapshots, and geometry/focus reconcile.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md` for focused pane, last focused terminal-like pane, focus history, panel retargeting, and capture rules.
- `docs/architecture-decisions/04-pane-content-lifecycle.md` for persisted pane records, runtime handles, explicit close/destroy, and SwiftUI/Bonsplit hosting boundaries.
- `docs/architecture-decisions/15-workspace-tab-and-pane-operations-architecture.md` for close, move, focus, maximize, and Bonsplit ownership rules.
- `docs/architecture-decisions/16-right-sidebar-panel-architecture.md` and `17-composer-and-bottom-drawer-architecture.md` for terminal-like retargeting and composer target rules.
- `docs/architecture-decisions/18-pane-identity-titles-indexes-and-terminal-metadata.md` for pane indexes, titles, and terminal-like metadata.
- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`, `WorkspaceTabStore.swift`, `Ibudo/WorkspaceTabActionContextProjection.swift`, `IbudoCommands/ActionContextSnapshot.swift`, and `IbudoDiagnostics/PaneLifecycleTraceRecorder.swift` for current implementation seams.

Local references reviewed:

- Macterm: terminal native views are model-owned, explicit destruction is separate from SwiftUI view churn, focus restoration is retried after layout changes, and close confirmation is checked before permanent removal.
- Muxy: focus history is reducer-owned and bounded; pane IDs stay stable through split/focus operations; runtime cleanup is returned as explicit effects.
- cmux: Bonsplit focus can drift from first responder unless explicitly synchronized; split/close needs UI regression coverage for blank or stale panes.
- Warp: centralized pane-group focus state publishes focus and active-session changes separately.
- Zed: pane operations are rich, but Ibudo should keep this pass below editor-style item behavior.
- T3Code: contract-first terminal/session state supports keeping runtime contracts separate from presentation.

## Decision

Implement `panes-layout.03` as a focused extension of `IbudoPaneRuntime`, with app-shell adapters projecting Bonsplit focus into pane-content focus and action context.

The selected workspace tab must always be able to answer:

- which pane content receives app-level actions
- which terminal-like pane most recently supplied cwd/remote context
- what focus target should be restored after close, replacement, move, or tab switch
- which pane records should be closed or destroyed
- what lifecycle trace should be emitted for focus and close-like transitions

Bonsplit remains the split geometry and tab-hosting engine. SwiftUI and Bonsplit host surfaces, but `IbudoPaneRuntime` owns pane content identity, focus state, lifecycle state, close policy results, and action-context derivation.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Extend `WorkspaceTabStore` with pane focus/lifecycle operations | Selected | Fits the current runtime, satisfies `.03`, and gives terminal/browser/file tasks a stable owner without adding user-facing pane commands early. |
| Build a separate lifecycle manager target now | Rejected for this task | Useful later for real terminal/browser handles, but premature while current pane contents are still placeholders. This task should define the contract and minimal registry seam. |
| Put focus and close behavior in `BonsplitWorkspaceTabSurface` | Rejected | Would make Bonsplit/AppShell the product owner of focus and lifecycle, contradicting the architecture contract. |

## Scope

Included:

- Focus operations for existing pane content records.
- Separate tracking of focused pane content and last focused terminal-like pane.
- Bounded focus history with invalid pane IDs pruned during close, replacement, and layout reconciliation.
- Action-context projection for `focusedPane` and `lastTerminalLikePane`.
- Store-level close, replacement, and move semantics that update focus deterministically.
- A minimal pane lifecycle registry/protocol for placeholder contents and future runtime handles.
- Bonsplit focus callbacks reconciled to pane-content focus, not only selected slot metadata.
- Trace evidence for useful focus and lifecycle transitions.

Excluded:

- Real terminal, SSH, browser, file preview, or Changes runtimes.
- libghostty surface creation, window attachment, PTY lifecycle, cwd metadata, or shell process close confirmation.
- User-facing split, close, move, focus, rename, maximize, menu, shortcut, and palette operations; those remain `panes-layout.04`.
- SQLite session persistence and restore; those remain `storage-restore.02` and `storage-restore.03`.
- Composer UI and right-sidebar panel implementation beyond action-context data needed by later tasks.
- Drag/drop, multi-content Bonsplit tabs beyond the current placeholder content path, and undo-close behavior.

## Module Boundary

| Target | Responsibility |
| --- | --- |
| `IbudoCore` | Stable IDs, pane kinds, and neutral pane context contracts. Add only small value types needed by action context. |
| `IbudoPaneRuntime` | Focus reducer, bounded focus history, pane lifecycle state, close/replacement/move results, action-context derivation helpers, and recorder protocols. No SwiftUI, AppKit, Bonsplit, storage, or command dependencies. |
| `IbudoAppShell` | Translate Bonsplit focus/tab callbacks into pane-content IDs, render focused/unfocused placeholder state, and avoid treating SwiftUI mounting as lifecycle destruction. |
| `IbudoCommands` | Consume richer `ActionContextSnapshot`; no broad pane operation catalog in this task. |
| `IbudoDiagnostics` | Reuse `PaneLifecycleTraceRecorder` for focus/close/mount/create/failure spans. |
| `Ibudo` | Wire projection, lifecycle recorder, and route-context refresh. |

## State Model

`WorkspaceTabFocusState` remains the per-tab focus source of truth:

```text
focusedPaneContentID
lastFocusedTerminalLikePaneContentID
focusHistory
```

Add runtime helpers around it rather than duplicating state in the shell:

```text
PaneFocusReducer
  focus(paneID, tab)
  prune(validPaneIDs, tab)
  restoreAfterRemoval(removedPaneID, tab)
  restoreAfterMove(movedPaneID, tab)
```

Focus history rules:

- newest focus is first
- duplicate entries are collapsed
- missing pane IDs are pruned after every topology-changing operation
- bounded to 20 entries
- non-pane surfaces, panels, palette, composer, and native text fields do not replace pane focus

Terminal-like tracking:

- focusing `.terminal` updates both `focusedPaneContentID` and `lastFocusedTerminalLikePaneContentID`
- focusing future `.sshTerminal` does the same
- focusing browser/file/changes/captured panel updates only `focusedPaneContentID`
- closing the last terminal-like pane clears `lastFocusedTerminalLikePaneContentID`
- if a previous terminal-like pane remains in history, it is promoted

Current placeholder terminal panes are terminal-like for focus and action-context purposes, but they have no cwd until terminal runtime supplies one.

## Lifecycle Model

Add a minimal lifecycle contract now:

```text
PaneContentLifecycleRegistry
  state(for paneID)
  markCreated(pane)
  markMounted(paneID)
  markFocused(paneID)
  requestClose(paneID)
  destroy(paneID)
```

Initial lifecycle states:

```text
recorded
mounted
focused
closing
closed
destroyed
failed
```

For `.03`, placeholder pane content can move through these states without owning heavy native objects. Future terminal/browser/diff tasks will attach runtime handles behind the same contract.

Lifecycle rules:

- creating a pane content records `create`
- first Bonsplit render may record `mount`
- focusing records `focus` only when the focused pane changes
- closing records `close` after close policy allows it
- moving a pane content does not close or recreate it
- replacing a pane content closes/destroys the old content after the replacement record is valid
- SwiftUI view disappearance, Bonsplit tab selection changes, and workspace-tab hiding are not destruction

Close policy in this task is structural:

| Pane kind | `.03` close result |
| --- | --- |
| Placeholder terminal | close allowed |
| Future terminal/SSH | defer risky-process checks to terminal tasks through lifecycle handle capability |
| Browser/file/changes/captured panel | close allowed until their owning tasks add richer policy |

## Store Operations

`WorkspaceTabStore` should gain pure, testable operations:

| Operation | Rule |
| --- | --- |
| `focusPaneContent(tabID, paneID)` | Focuses an existing pane content and updates terminal-like state when applicable. |
| `closePaneContent(tabID, paneID)` | Removes content from records/layout, prunes focus, and selects focus history then nearest surviving pane. |
| `replacePaneContent(tabID, oldPaneID, newRecord)` | Replaces content in the same slot, focuses the replacement when the old pane was focused, and preserves slot identity. |
| `movePaneContent(tabID, paneID, targetSlotID)` | Updates slot ownership/order while preserving content ID, lifecycle state, and focus. |
| `reconcileFocus(tabID)` | Prunes focus after Bonsplit/layout snapshot changes and restores deterministic focus if needed. |

The implementation can start with only the branches exercised by current Bonsplit placeholder flows. The public result enums should still name unsupported or invalid states explicitly so later tasks do not infer behavior from silent no-ops.

Deterministic close focus:

1. most recent valid pane from focus history
2. nearest pane in the same slot if any
3. nearest remaining slot by current layout order
4. nil only when the tab has no pane content records

Closing the last pane content in the last tab should not close the app in `.03`. It should either reject with `lastPaneRejected` or replace with one placeholder terminal, depending on which path best fits the existing Bonsplit adapter. The preferred behavior is rejection until `panes-layout.04` defines user-facing close semantics.

## Bonsplit Integration

`BonsplitWorkspaceTabSurface` already maps Bonsplit `PaneID` and `TabID` to Ibudo `PaneSlotID` and `PaneContentID`.

This task should extend that bridge:

- `didFocusPane` resolves the selected Bonsplit tab/content in that split area and calls `WorkspaceTabStore.focusPaneContent(...)`
- split-right/split-down reconcile focuses the newly created pane content
- snapshot reconciliation updates selected slot and selected content consistently
- stale Bonsplit focus callbacks for closed/missing content are ignored and traced
- shell refresh updates focus indicators and action context after focus changes

The app shell may render a clear focused placeholder state. It must not add permanent pane operation controls beyond the temporary split buttons already introduced in `.02`.

## Action Context

`WorkspaceTabActionContextProjection` should populate:

```text
ActionContextSnapshot.workspaceTab
ActionContextSnapshot.focusedPane
ActionContextSnapshot.lastTerminalLikePane
ActionContextSnapshot.activePanelMode
```

Focused pane context:

```text
PaneActionContext
  id
  index
  kind
  title
  localCWD?
  remoteCWD?
```

Terminal-like context:

```text
TerminalLikeActionContext
  id
  localCWD?
  remoteCWD?
```

For `.03`, cwd fields are nil unless already available from a pane context record. Later terminal and SSH tasks fill them without changing the projection contract.

Action dispatch evidence is satisfied when existing command routing, palette context capture, diagnostics formatting, and action availability tests observe the focused pane and last terminal-like pane from the selected workspace tab.

## Diagnostics

Focus changes should emit trace evidence when useful:

| Event | Span |
| --- | --- |
| Focus pane content | `pane.lifecycle.focus` |
| Mount placeholder content | `pane.lifecycle.mount` |
| Close pane content | `pane.lifecycle.close` |
| Stale focus callback ignored | `pane.lifecycle.surface_failed` or a focused diagnostic code through the existing recorder |

Routine focus changes should be trace-only. Activity Events should remain for user-visible failures, invalid action dispatch, restore/recovery, or later runtime errors.

Trace attributes should include:

- workspace tab ID
- pane content ID
- pane kind
- previous focused pane ID when available
- selected slot ID when available
- diagnostic code for ignored stale callbacks or invalid focus requests

## Error Handling

Errors should be result values, not thrown UI failures.

| Case | Result |
| --- | --- |
| Focus missing pane | No mutation; return not found and trace stale focus if callback-originated. |
| Focus pane from wrong tab | No mutation; return not found for that tab. |
| Close missing pane | No mutation; return not found. |
| Close last pane | No mutation; return last-pane rejection in `.03`. |
| Replace old pane missing | No mutation; return not found. |
| Replace with duplicate new ID | No mutation; return validation failure. |
| Move missing pane or slot | No mutation; return not found. |
| Layout snapshot lacks focused content | Reconcile focus through history/nearest valid pane. |

Invalid states should leave the previous known-good focus unchanged unless reconciliation proves that focused content no longer exists.

## Testing

Unit tests should cover:

- default tab focuses the initial placeholder terminal pane after `.03` initialization
- focusing a terminal pane updates focused pane and last terminal-like pane
- focusing a non-terminal pane leaves last terminal-like pane unchanged
- focus history is newest-first, deduplicated, and bounded
- closing focused pane restores focus from history
- closing a non-focused pane preserves focused pane
- closing last terminal-like pane promotes previous terminal-like pane or clears terminal-like context
- replacing focused pane focuses the replacement
- moving focused pane preserves focus and lifecycle state
- layout reconciliation prunes missing focus IDs
- action context includes selected workspace tab, focused pane, and last terminal-like pane
- stale Bonsplit focus callbacks do not mutate state
- lifecycle traces are emitted for focus and close paths

App-shell tests should cover:

- Bonsplit focus callback updates `WorkspaceTabStore.focusState`
- split-right/split-down focuses the newly created placeholder pane content
- selecting a workspace tab restores that tab's focused pane context
- command palette context capture sees focused pane context
- visible focus indicators match the focused placeholder pane after nested splits
- existing split-tree, workspace-tab, command, diagnostics, and app-shell suites continue to pass

Runtime evidence should include:

```sh
just test
```

If focus rendering changes visually, capture one desktop screenshot with nested splits and verify the focused placeholder state is visible without overlap.

## Exit Criteria Mapping

| Catalog criterion | Evidence |
| --- | --- |
| Focused pane content drives action context. | `ActionContextSnapshot.focusedPane` derives from selected tab focus state and is covered by projection/command tests. |
| Last focused terminal-like pane is tracked separately. | Focus reducer tests cover terminal-like promotion, clearing, and non-terminal focus behavior. |
| Closing, replacing, and moving panes update focus deterministically. | Store tests cover close, replace, move, reconciliation, and focus-history restoration. |
| Focus changes emit activity or trace evidence when useful. | `PaneLifecycleTraceRecorder` tests cover focus/close/stale-callback paths. |

## Explicit Deferrals

- Full pane operation actions, shortcuts, palette rows, menus, rename, maximize, and drag/drop remain `panes-layout.04`.
- Terminal process/runtime close confirmation remains `terminal.02`.
- SSH process lifecycle remains `ssh.02`.
- File preview, browser, Changes, Git, and composer feature behavior remains in their catalog tasks.
- Session persistence and restore of focus/lifecycle state remain storage/restore tasks.
