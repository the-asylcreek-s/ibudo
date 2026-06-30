# Command Palette Secondary Actions Design

## Task

This is a scoped follow-up to `command-system.03: Command Palette Foundation`.

`snippets.02` already exposes snippet rows with Paste as the primary action and Copy/Edit as secondary action metadata. This task makes the command palette execute supported row actions from a child action list.

## Decision

`cmd+k` opens a Raycast-style child action list for the currently selected palette row.

The main palette remains visible behind the action list, but it is inert while the action list is open. The selected main row is captured when the list opens and cannot change until the action list closes.

The action list includes only executable actions:

- the captured row's primary action first, when it has an enabled `actionID`
- enabled secondary actions with non-nil `actionID`

Disabled actions and placeholder entries are omitted.

## Interaction

- `cmd+k` opens the action list for the selected row.
- The action-list text input receives focus immediately.
- Normal typing filters the action list.
- Up/down arrows move action-list selection while the list is open, including with option or command modifiers.
- Return runs the selected action.
- Escape closes the action list and returns focus to the main palette input.
- Clicking outside the action list closes it and returns focus to the main palette input.
- Clicking inside the action list keeps it open and uses the action-list selection.
- If the captured row has no executable actions, the palette keeps the current unavailable feedback behavior.

For snippets, Return on the main row still pastes the snippet. `cmd+k` opens a list containing Paste, Copy, and Edit.

## Architecture

Extend `CommandPaletteController` with child action-list state:

- captured `RootSearchRow`
- action-list query
- action-list selected index
- derived executable actions

The main palette result state remains unchanged while the action list is open. Main selection movement is ignored until the child list closes.

Dispatch uses the existing command palette dispatch path:

- build `ActionRequest` from the selected `RootSearchAction`
- use the palette's original captured `ActionContextSnapshot`
- preserve current confirmation behavior
- record usage from the successful dispatch receipt
- restore focus after close using the existing focus restoration hook

No snippet-specific execution path is added.

## UI

Render the action list as a child overlay layered above the existing palette, anchored near the selected result area.

The child overlay contains:

- captured row title
- filtered executable action rows
- focused action search input

The parent palette remains visible but inactive.

## Out Of Scope

- Disabled action display or unavailable reasons.
- Favorites, reset ranking, aliases, deeplinks, or Raycast feature parity.
- Text-input action flows such as pane rename.
- New snippet actions.
- New action dispatcher behavior.
- Secondary action execution outside the command palette.

## Verification

Focused checks should cover:

- `cmd+k` opens action-list state for the selected row.
- Rows with only disabled placeholder secondary actions keep unavailable feedback.
- Executable action derivation includes primary action first and filters unsupported actions.
- Typing filters the action list without changing the main palette query.
- Up/down changes action-list selection while the main selection stays frozen.
- Return dispatches the selected action with the original captured context and payload.
- Escape and outside click close only the action list and restore main palette focus.
- Snippet rows expose Paste, Copy, and Edit through the action list.
