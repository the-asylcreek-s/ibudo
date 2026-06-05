# Ibudo Command System 03 Design

Date: 2026-06-04

## Purpose

This document defines the design for `command-system.03: Command Palette Foundation`.

The task adds Ibudo's first visible command palette: invocation from the existing key-routing path, action search, context capture on open, registry-backed dispatch, unavailable-action filtering, and SQLite-backed recent usage recording.

No clarifying questions remain from the docs or local reference pass.

## Reference Contracts

This design cites:

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `command-system.03` purpose, dependencies, exit criteria, and downstream tasks.
- `docs/architecture-decisions/05-command-and-action-registry.md` for palette lifecycle, dense layout, selected-row action panel direction, context snapshot capture, ranking, and recent usage.
- `docs/architecture-decisions/12-keymaps-and-shortcut-routing-architecture.md` for palette ownership in shortcut routing.
- `docs/architecture-decisions/13-activity-log-and-diagnostics-architecture.md` for dispatch failure and user-visible diagnostic boundaries.
- `docs/architecture-decisions/20-data-model-and-storage-architecture.md` and `storage-restore.01` docs for the existing `command_usage` SQLite table.
- `docs/specs/2026-06-03-ibudo-command-system-01-design.md` and completion evidence for `ActionRegistry`, `ActionDispatcher`, descriptors, availability, and dispatch contracts.
- `docs/specs/2026-06-03-ibudo-command-system-02-design.md` and completion evidence for `ShortcutRouter`, AppKit event routing, palette-open route state, and active keymap resolution.
- `docs/specs/2026-06-02-ibudo-product-boundary-contract-design.md` and `docs/ibudo-surfaces.md` for product scope and palette source families.

Local references reviewed:

- Zed: command palette exposes stable actions, search terms, and key bindings without making commands view-owned.
- Warp: palette/search and keybinding display stay searchable and normalized.
- cmux: command palette search, window scope, focus transfer, ranking by usage, and typed tests for palette lifecycle are directly relevant.
- muxy and macterm: palette sources are lightweight, search is separated from overlay UI, and selection dispatches through the same command path.
- t3code: palette open state is small and reset on close; modifier state remains separate.

Online references reviewed:

- Spotlight: root search blends apps, files, actions, web, clipboard, calculations, and action prompts; Return runs the selected result; category narrowing and quick keys keep dense mixed results manageable.
- Raycast: Root Search is the launcher home screen; every item has a primary action and a contextual Action Panel; aliases, hotkeys, shortcut labels, learned ranking, and reset-ranking behavior are first-class.
- Alfred: default results are intentionally narrow; broader file/search behavior uses explicit keywords; Universal Actions are item-first and context-filtered; workflows can provide scripted result sources.

Research conclusions for Ibudo:

- Treat the palette as a Root Search surface, not a command-only list.
- Keep day-one default results narrow to avoid noisy unavailable/future commands.
- Preserve `Return` as primary action and `cmd+k` as the secondary action-panel affordance even while the full action panel is out of scope.
- Rank by frecency, combining use count and recency, rather than simple latest-used ordering.
- Model typed/scoped result sources now, but implement only the action source in this task.

## Decision

Implement the command palette as a native SwiftUI Root Search overlay owned by `IbudoAppShell`, backed by pure command-system models in `IbudoCommands` and a typed `CommandUsageStore` in `IbudoStorage`.

The first source is the action registry. Snippets, files, panes, Git branches, recent locations, and search records are deliberately left to their dependent tasks. Day-one palette rows are still useful because they prove invocation, focus capture, search, availability filtering, dispatch, failure display, shortcut labels, and recent usage persistence against the same registry used by shortcuts.

The built-in `command_palette.open` action becomes a real shell-backed action that opens the palette. The router still owns shortcut claiming; the palette state owns palette navigation, text input, submit, dismiss, and later child flows.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Native overlay plus pure palette engine | Selected | Gives visible behavior while keeping search, ranking, availability, and usage persistence testable without UI automation. |
| Command-system models only, no overlay | Rejected | Would not satisfy palette invocation or user-facing foundation evidence. |
| Full multi-source Raycast-like palette | Rejected | Crosses into snippets, panes, file tree, Git branch workflows, settings UI, and search-index tasks. |

## Module Boundary

| Target | Responsibility |
| --- | --- |
| `IbudoCommands` | Root Search result model, action source, fuzzy search, sectioning, frecency ranking, availability filtering, selected result dispatch request creation, and pure tests. |
| `IbudoStorage` | `CommandUsageStore` over the existing `command_usage` table. |
| `IbudoAppShell` | SwiftUI overlay, search field focus, keyboard navigation, row rendering, open/close state, and shell route-context updates. |
| `Ibudo` | Launch assembly for registry, dispatcher, effective keymap, storage bootstrap result, usage store, and palette controller. |
| `IbudoCore` | Existing stable action, payload, keymap, diagnostic, and context primitives only. |

Views may render palette rows, but they must not define action metadata. The palette dispatches `ActionRequest` through `ActionDispatcher`; it does not call pane, terminal, Git, settings, or storage internals directly.

## Shell-Backed Actions

Some built-in actions need shell services while still preserving registry ownership. `command-system.03` should introduce a narrow shell-action binding point when building the runtime registry.

Required shell-backed actions:

| Action ID | Shell effect |
| --- | --- |
| `command_palette.open` | Open the palette for the active main/key window and capture context. Escape closes it. |
| `diagnostics.copy_action_context` | Format the captured/current action context and copy it to the pasteboard. |

`IbudoCommands` should own descriptor metadata, availability rules, and pure context formatting. `IbudoAppShell` or `Ibudo` should provide closures for effects that need main-actor UI state or pasteboard access. No new dispatch-result payload type is required for this task.

## Runtime Ownership

Introduce a small retained launch container so storage and command routing are not bootstrap-and-forget:

```text
IbudoRuntime
  configuration
  database
  commandRoutingRuntime
  commandUsageStore
  commandPaletteController
```

`StorageLaunchBootstrap` should return a `DatabaseBootstrapResult` instead of only logging and discarding it. The app can still log the same summary evidence. `CommandUsageStore` receives the retained `AppDatabase`.

This is necessary because recent usage must persist in SQLite during normal app runtime. Reopening the database independently in each store call is avoidable and would make lifecycle and recovery behavior harder to reason about.

## Palette State

`CommandPaletteController` is a main-actor observable shell object.

State:

| Field | Meaning |
| --- | --- |
| `isOpen` | Whether the overlay is mounted for the active main window. |
| `query` | Current search text, reset on each open. |
| `selectedIndex` | Current flat result index, reset on open and query changes. |
| `openedContext` | `ActionContextSnapshot` captured when the palette opens. |
| `results` | Sectioned render model from the latest search. |
| `lastDispatchResult` | Optional concise failure/status feedback for the bottom bar. |

Rules:

- Opening captures the current `ActionContextSnapshot` once.
- Searching and dispatch use the captured context, not live focus changes under the overlay.
- Closing discards query, selection, child state, and transient feedback.
- The palette is scoped to the active main/key window.
- Opening the palette must move focus to the palette search field.
- Closing restores normal routing; terminal focus restoration can remain best-effort until terminal panes exist.

## Root Search Model

The command palette's internal model should be named around Root Search so non-action sources can be added without changing the overlay contract.

Day-one result kinds:

| Kind | Day-one source | Primary action |
| --- | --- | --- |
| `action` | `ActionRegistry` | Dispatch the action request. |

Reserved result kinds:

| Kind | Future source |
| --- | --- |
| `snippet` | `snippets.02` |
| `file` | `file-preview.03` and file search tasks |
| `pane` | `panes-layout.04` |
| `gitBranch` | `git-changes.08` |
| `recentLocation` | recent-location store tasks |
| `diagnostic` | activity/diagnostics tasks |

Rows must carry a stable result kind and ID, so the overlay can render a right-side type label like `Command`, `Snippet`, `File`, or `Pane`. The reference image's `Suggestions` and `Commands` sectioning maps to Ibudo's empty-query sections, not to separate UI modes.

## Primary And Secondary Actions

Every result has a primary action and may expose secondary actions.

Day-one behavior:

- `Return` runs the selected row's primary action.
- `cmd+k` is captured while the palette is open and reports that the action panel is unavailable.
- The bottom bar always shows the selected row's primary action label and the `cmd+k` Actions affordance.
- Primary action dispatch always goes through `ActionDispatcher` for action rows.

The full selected-row action panel remains out of scope, but the row model should already support:

```text
primaryAction
secondaryActions
```

Each action entry should include a stable action ID when it maps to `ActionRegistry`, a title, an optional shortcut label, and whether it is currently enabled.

## Invocation And Routing

The existing `ShortcutRouter` already has a palette-open branch. `command-system.03` wires it to visible state.

Rules:

- `cmd-p` dispatches `command_palette.open` through the existing app-scoped keymap and dispatcher path.
- The `command_palette.open` handler opens the palette through an injected shell handler.
- While the palette is open, navigation, Return, Escape, and text input stay with the palette.
- Palette-owned keys do not pass through to terminal, AppKit, composer, or app action routing.
- Dispatching a palette result closes the palette before running the action unless the selected result is a palette-internal navigation action.
- Confirmation-required actions return `requiresConfirmation`; the confirmation modal UI remains deferred.

Day-one shortcut support is `cmd-p` only through the existing default keymap. `cmd-shift-p` is not introduced unless the keymap later binds it.

## Action Source

`ActionPaletteSource` derives rows from `ActionRegistry`.

Filtering rules:

- Hidden actions are excluded.
- Unavailable actions are excluded from normal search and empty state.
- Actions requiring confirmation can appear only when otherwise available; selecting one returns the dispatcher confirmation result.
- `command_palette.open` is excluded while the palette is already open.
- Unsafe or purely internal text-input actions can be marked non-palette later; no separate flag is required for this task.

The current built-in catalog has many runtime-unavailable future actions. They should not crowd the day-one palette. To avoid an empty foundation, this task should add and register `diagnostics.copy_action_context` as an available diagnostic action. Its pure formatter produces bounded context text; its shell-backed handler copies that text to the pasteboard and returns success.

## Search And Frecency Ranking

Implement a small pure search engine first.

Inputs:

```text
query
palette rows
usage history
captured context
result limit
```

Ranking:

1. Exact title or action ID prefix.
2. Word-prefix title match.
3. Substring title or action ID match.
4. Simple subsequence match.
5. Context-relevant boost.
6. Frecency boost.
7. Stable tie-break by category, title, then action ID.

Frecency should combine:

- use count, capped so one action cannot dominate forever
- last-used recency, decayed by age
- exact/strong textual matches outranking weak historical matches

Empty query shows grouped sections:

- Recent
- Current Surface
- Navigation
- System

Active query shows one blended ranked list. Result limits should be bounded, with a day-one default of 50 rows.

This task should not add Nucleo, Fuse, external fuzzy-search dependencies, aliases, path mode, snippets, file search, branch search, or custom user keywords.

## Row Model And Layout

The palette follows the agreed dense Raycast-inspired shape without Raycast feature scope:

```text
Input
Results list
Bottom action bar
```

Row model:

| Field | Meaning |
| --- | --- |
| `id` | Stable row ID, usually `action:<action_id>`. |
| `title` | Descriptor title. |
| `subtitle` | Category or short context detail. |
| `category` | Section grouping. |
| `kind` | Stable result kind, displayed as the right-side type label. |
| `actionID` | Stable action ID for dispatch rows. |
| `shortcutLabel` | Resolved active keymap display when available. |
| `primaryActionTitle` | Bottom-bar label for Return. |
| `secondaryActions` | Reserved action-panel entries for `cmd+k`. |
| `score` | Search ranking score. |
| `matchedRanges` | Optional title match ranges for highlight. |

Visual requirements:

- Fixed width and bounded height.
- Dense list rows, not cards.
- Muted section labels.
- Selected row highlight.
- Bottom bar shows the selected primary action label plus shortcut when available, and the `cmd+k` Actions affordance.
- Empty and no-result states use concise text.

The selected-row action panel opened with `cmd+k` remains deferred, but the state model should leave room for child flows without rewriting open/close semantics.

## Command Usage Store

`CommandUsageStore` owns SQL for `command_usage`.

API:

```text
recordUse(actionID, at)
usageHistory(limit)
usageEntry(actionID)
frecencyScores(now)
```

Persistence rules:

- Record use only after `ActionDispatcher` returns `succeeded`.
- Do not record unavailable, failed, hidden, or confirmation-required results.
- Increment `use_count` and update `last_used_at` in one transaction.
- Store timestamps in the same ISO-8601 style used by storage migrations.
- Keep usage indefinitely for now.
- Return enough data for ranking without making the store own search behavior.

Tests should use temp databases and the existing migration runner. No schema migration is needed if the existing table remains sufficient.

## Dispatch And Feedback

Selecting a row produces an `ActionRequest` and dispatches through `ActionDispatcher` with the captured context.

Result handling:

| Result | Palette behavior |
| --- | --- |
| `succeeded` | Close palette, record usage, clear transient feedback. |
| `unavailable` | Keep palette open and show concise bottom-bar feedback. |
| `requiresConfirmation` | Close palette and pass prompt to future modal bridge; day-one may log/show concise feedback. |
| `failed` | Keep palette open and show concise bottom-bar feedback. |

Failures should still carry structured diagnostics through existing dispatch results. Durable Activity Log persistence remains deferred to `activity-diagnostics.01`.

## Diagnostics

Add `diagnostics.copy_action_context` because ADR 05 explicitly selects it as a debug action.

Behavior:

- Uses the palette's captured context when run from the palette.
- Uses the current route context when run elsewhere later.
- Produces bounded, redacted text containing window, tab, focused pane, terminal-like pane, panel, repo, modal/config/keymap state, and active keymap contexts when available.
- Does not include secrets, terminal buffers, command output, or large payloads.

This action is useful acceptance evidence for context capture before real pane, Git, and terminal runtimes exist.

## Testing

Pure command tests should cover:

- registry actions become palette rows
- rows carry result kind, primary action, reserved secondary-action metadata, and right-side type labels
- hidden and unavailable actions are excluded
- `command_palette.open` is excluded while the palette is open
- query reset and selected index reset on open
- context snapshot is captured once and reused for search/dispatch
- exact, prefix, substring, subsequence, frecency, and context ranking
- empty query sections
- result limit behavior
- `cmd+k` produces an action-panel-unavailable state without dispatching the selected row
- selected row builds the expected `ActionRequest`
- successful dispatch records command usage
- unavailable, failed, and confirmation-required dispatches do not record usage
- `diagnostics.copy_action_context` returns bounded context text

Storage tests should cover:

- `recordUse` inserts a new action
- repeated uses increment count and update timestamp
- history returns newest/highest-use entries in deterministic order
- store works against a migrated temp database

App-shell tests should cover:

- shortcut dispatch opens the visible palette
- open palette route context marks `commandPaletteOpen`
- palette search field takes focus on open
- Escape closes the palette
- arrows move selection without changing query
- Return dispatches the selected row
- overlay is scoped to the main/key window

Focused verification should run command-system, storage, app-shell routing, and launch-bootstrap tests before the full suite.

## Explicit Exclusions

This task does not implement:

- snippet, file, pane, branch, stash, port, SSH host, theme, activity-log, or browser palette sources
- selected-row action panel behavior beyond reserving state
- text-input child flows
- picker child flows
- confirmation modal UI
- settings UI or keybinding editor
- visible shortcut hint rendering
- Activity Log persistence
- global hotkeys
- Nucleo or another external search engine
- aliases, favorites, deeplinks, reset ranking, or Raycast feature parity

## Completion Evidence

`command-system.03` is complete when:

```text
Palette opens from the existing default shortcut.
Palette captures an action context snapshot on open.
Palette search derives action rows from ActionRegistry.
Palette rows use Root Search result kinds and primary-action metadata.
Palette hides hidden/unavailable actions in normal results.
Palette dispatches selected actions through ActionDispatcher.
Successful action dispatch records recent usage in SQLite.
Frecency affects empty-state and active-search ranking.
Palette-owned keyboard input does not leak to app routing or terminal passthrough.
Unit and app-shell tests cover invocation, search, dispatch, usage persistence, and lifecycle state.
```
