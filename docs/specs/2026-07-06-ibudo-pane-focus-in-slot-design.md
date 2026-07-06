# Ibudo Pane Focus In Slot Design

Date: 2026-07-06

## Purpose

Add keybindings for selecting pane contents by visible tab position inside the
currently focused Bonsplit slot.

The user-facing behavior is:

```text
Ctrl-1 selects the first pane content in the focused slot.
Ctrl-2 selects the second pane content in the focused slot.
...
Ctrl-9 selects the ninth pane content in the focused slot.
```

`Ctrl-9` means the ninth pane content only. It does not mean "last".

## Decision

Add a new action, `pane.focus_in_slot`, with a required numeric `index` payload.

The action belongs to the `WorkspaceTab` context because the shortcut should work
across pane kinds that can share a Bonsplit slot. A terminal, SSH terminal, file
preview, browser, Changes pane, or future pane content should all use the same
slot-index behavior when that pane content is focused and the app owns the
keyboard route.

Default keymap entries bind `ctrl-1` through `ctrl-9` in `WorkspaceTab`:

```jsonc
[
  "pane.focus_in_slot",
  { "index": 1 }
]
```

through:

```jsonc
[
  "pane.focus_in_slot",
  { "index": 9 }
]
```

Do not add `ctrl-0`.

## Context Precedence

Shortcut lookup already searches from specific contexts to broader contexts. For
example:

```text
TerminalPane -> WorkspaceTab -> Workspace
SshPane -> TerminalPane -> WorkspaceTab -> Workspace
FilePreviewPane -> WorkspaceTab -> Workspace
```

Putting the binding in `WorkspaceTab` makes it available under pane-specific
contexts without adding duplicate pane-kind defaults. A future pane-specific
binding for the same shortcut is intentionally not modeled in this task; with
the current shortcut conflict policy, same-chord overlapping-context bindings
remain conflicts.

## Target Area

This task should not change vendored Bonsplit.

Bonsplit already exposes the required public controller surface:

- `focusedPaneId`
- `tabs(inPane:)`
- `selectedTab(inPane:)`
- `selectTab(_:)`

Bonsplit also has private digit shortcut hint logic that treats `9` as "last".
Do not reuse that behavior.

The Ibudo target is the Bonsplit app-shell adapter:

- `BonsplitWorkspaceTabSurface` owns `paneIDMap`, `tabIDMap`, and known slot records.
- `BonsplitWorkspaceTabSurface.performFocus(paneContentID:)` already performs tab
  selection, pane focus, store focus mutation, and reconciliation.
- Add a small method beside it, for example
  `performFocusInSlot(index:from:)`.

The new method should:

1. Resolve the source Bonsplit pane from the focused pane content.
2. Read the visible tab order using `controller.tabs(inPane:)`.
3. Convert the one-based payload index to a zero-based tab array index.
4. Reject missing indexes without changing state.
5. Map the selected Bonsplit `TabID` through `tabIDMap` to `PaneContentID`.
6. Call `performFocus(paneContentID:)`.

Do not mutate `selectedSlotID` or `selectedContentID` directly. Let the existing
focus and reconcile path keep Bonsplit, `WorkspaceTabStore`, runtime focus, and
persisted layout state aligned.

## Action Model

Action ID:

```text
pane.focus_in_slot
```

Context:

```text
WorkspaceTab
```

Payload:

```text
index: number, required, integer 1 through 9
workspace_tab_id: string, optional
pane_id: string, optional
```

Default shortcut payloads only need `index`. The existing target-resolution path
should derive the workspace tab and focused pane from the current action context.
Explicit `workspace_tab_id` and `pane_id` are still useful for tests, menus,
debug dispatch, and future non-keyboard callers.

Side effects:

```text
mutatesSession
```

Although the operation does not create, close, or move panes, it changes selected
pane content in the slot and should participate in the same session mutation and
observation paths as `pane.focus`.

Unavailable cases:

- no selected workspace tab
- no focused pane
- missing pane surface
- invalid index payload
- focused pane cannot be mapped to a Bonsplit pane
- target index does not exist in the focused Bonsplit pane
- target Bonsplit tab cannot be mapped to a `PaneContentID`

Unavailable dispatch must not fall back to terminal input, app-wide tab
navigation, directional pane navigation, or "last tab" behavior.

## Scope

Included:

- Register `pane.focus_in_slot`.
- Add default `WorkspaceTab` keymap bindings for `ctrl-1` through `ctrl-9`.
- Add app-shell Bonsplit adapter support for selecting by visible same-slot tab
  position.
- Add runtime dispatch and availability for the action.
- Add the action to durable session action policy.
- Verify terminal and non-terminal pane-content cases.

Excluded:

- Vendored Bonsplit changes.
- `ctrl-0`.
- Treating `9` as "last".
- Directional navigation across slots.
- tmux or nvim pane/split navigation.
- Pane move, reorder, split, or drag/drop behavior changes.
- User-facing keybinding editor UI.
- Local-control exposure unless implementation finds it is already required by
  the action registry or existing action policy shape.

## Verification

Focused verification should cover:

- Action descriptor and payload validation for `index`.
- Default shortcut map entries for `WorkspaceTab` `ctrl-1` through `ctrl-9`.
- Bonsplit adapter selection by visible same-slot tab order.
- `Ctrl-9` targets the ninth pane only and is unavailable with fewer than nine
  pane contents.
- Runtime dispatch updates focused pane content and runtime focus through the
  existing focus path.
- At least one terminal pane case and one non-terminal pane case in the same
  slot.
- Session mutation policy records the action consistently with existing pane
  focus actions.

Likely focused commands:

```bash
swift test --filter PaneActionSwiftPMTests
swift test --filter EffectiveShortcutMapSwiftPMTests
just focused-test IbudoUnitTests IbudoUnitTests/AppShellBonsplitLayoutAdapterTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just focused-test IbudoUnitTests IbudoUnitTests/IbudoAppDispatchSupportSessionPersistenceTests
git diff --check
```

Add local-control tests only if the implementation explicitly exposes the action
through local control.
