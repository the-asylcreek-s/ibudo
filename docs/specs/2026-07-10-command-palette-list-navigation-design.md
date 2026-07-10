# Command Palette List Navigation Design

Date: 2026-07-10

Status: Approved

Follow-up to: `docs/specs/2026-06-30-command-palette-secondary-actions-design.md`

## Context

The command palette has two keyboard-navigable result surfaces: the main result
list and the secondary actions list. Both currently clamp single-row movement at
their boundaries. The main list attempts to center every newly selected row,
while the secondary actions list does not scroll to follow selection.

The two lists should share one predictable navigation contract. Plain arrows
should support fast cyclic navigation, modified arrows should provide bounded
long-distance movement, and the viewport should move only when needed to keep
the selected row visible.

## Decision

Use the same navigation intents for both lists:

- Up selects the previous row and wraps from the first row to the last.
- Down selects the next row and wraps from the last row to the first.
- Option-Up moves selection upward by the list's page step and clamps at the
  first row.
- Option-Down moves selection downward by the list's page step and clamps at
  the last row.
- Command-Up selects the first row.
- Command-Down selects the last row.

The palette does not define navigation behavior for Fn-Up or Fn-Down. Mixed
modifier combinations are not consumed by this contract.

Empty lists keep selection at index zero. A single-row list remains on its only
row for every navigation intent.

## Selection And Scrolling

Selection remains the source of truth. Navigation always changes selection
first; neither list scrolls independently while Return would still target an
off-screen row.

Both viewports minimally reveal the selected row:

- no scrolling occurs while the row is fully visible;
- crossing a viewport edge scrolls only enough to reveal the row;
- wrapping and first-or-last jumps reveal the destination without a
  long-distance animation;
- ordinary adjacent movement retains the existing 0.12-second animation.

The main list no longer forces each selected row to the viewport center. The
secondary actions list gains the same selection-following behavior as the main
list.

## Architecture

Represent keyboard movement as a shared navigation intent rather than an
integer delta:

- previous;
- next;
- page up;
- page down;
- first;
- last.

A pure index resolver applies an intent to the current index and row count.
Previous and next use cyclic movement. Page and boundary intents clamp. Both the
main palette controller path and the secondary-actions controller path use this
resolver.

The search fields decode exact modifier combinations into navigation intents.
Plain, Option, and Command arrows are handled. Mixed modifiers and unrelated
key equivalents pass through without triggering palette navigation.

Each render model exposes the selected row identifier. Each list owns its own
scroll reader and reacts to selected-row identifier changes by minimally
revealing that row.

## Page Distance

Option movement uses a page step of one fewer than the number of row-height
slots in the viewport, preserving one row of context. The step is
`max(1, floor(viewport height / row height) - 1)`. With the current layouts,
the main list moves nine rows and the three-row secondary actions list moves two
rows.

Section headers do not become selectable and do not alter the destination's
row identity. They also do not change the calculated page step. Every page
destination clamps to a valid selectable row.

## Boundaries

- No changes to search, filtering, ranking, dispatch, or focus restoration.
- No section-jump navigation.
- No Fn-Up or Fn-Down palette shortcut.
- No independent viewport-only scrolling.
- No changes to mouse selection or activation.
- No changes outside the command palette and secondary actions list.

This design supersedes the secondary-actions design statement that modified
arrows move one row.

## Verification

Automated coverage should prove for both lists:

- plain Up and Down move one row and wrap at both boundaries;
- Option-Up and Option-Down move by the configured viewport distance and clamp;
- Command-Up and Command-Down select the first and last row;
- empty and single-row lists remain valid;
- filtering resets selection before subsequent navigation;
- exact plain, Option, and Command arrow combinations decode correctly;
- mixed modifiers are not consumed;
- render models publish the destination row identifier;
- main selection remains frozen while the secondary actions list is open.

Manual runtime verification should confirm:

- both lists minimally reveal keyboard selection at either viewport edge;
- ordinary movement does not recenter an already visible row;
- wrap and boundary jumps reveal their destination without distracting
  long-distance animation;
- Return always runs the visibly selected row after every navigation intent.
