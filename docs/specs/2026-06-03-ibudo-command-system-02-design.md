# Ibudo Command System 02 Design

Date: 2026-06-03

## Purpose

This document defines the design for `command-system.02: Key Routing And Shortcut Resolution`.

The task adds Ibudo's first native key-routing layer: effective shortcut resolution, context-aware ownership, conflict diagnostics, AppKit event adaptation, responder ordering, text/IME safety, terminal passthrough decisions, and dispatch bridging into the existing action registry.

## Reference Contracts

This design cites:

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `command-system.02` purpose, dependencies, and exit criteria.
- `docs/architecture-decisions/05-command-and-action-registry.md` for central action identity, context-aware keymaps, command palette state, shortcut hints, and dispatch policy.
- `docs/architecture-decisions/12-keymaps-and-shortcut-routing-architecture.md` for the agreed responder order, context rules, terminal behavior, text input behavior, validation rules, and exclusions.
- `docs/specs/2026-06-03-ibudo-command-system-01-design.md` and `docs/specs/2026-06-03-ibudo-command-system-01-completion.md` for `IbudoCommands`, `ActionRegistry`, `ActionDispatcher`, and `ActionContextSnapshot`.
- `docs/specs/2026-06-03-ibudo-settings-keymaps-01-design.md` and `docs/specs/2026-06-03-ibudo-settings-keymaps-01-completion.md` for `IbudoStorage` keymap parsing, fallback, reload, `Shortcut`, `KeymapContext`, and `IbudoKeymap`.
- `docs/specs/2026-06-02-ibudo-app-shell-02-design.md` for the current native main window chrome.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md` for focused pane, terminal-like pane, panel, and composer context semantics.
- `docs/specs/2026-06-02-ibudo-native-architecture-contract-design.md` for native ownership of command routing and renderer intent validation.

Local references reviewed:

- Macterm's `KeyRouter` and responder chain: single local `NSEvent` monitor with explicit handled/pass-through results.
- cmux's shortcut routing support: narrow first-responder, browser, command palette, text, and IME guards with focused tests.
- muxy's `KeyCombo` and `ModifierKeyMonitor`: compact Swift-native shortcut normalization and modifier-hold hint state.
- Zed's keymap docs and GPUI key dispatch docs: action-backed keymaps, parameterized actions, context visibility, and debug key-context surface.
- Warp's binding utilities: normalized/display keybinding lookup and user override persistence.
- T3 Code's keybinding docs: last-matching rule evaluation and simple context predicates; Ibudo keeps simpler leaf contexts for day one.

## Decision

Implement `command-system.02` as a native routing layer with pure resolution rules and a thin AppKit monitor adapter.

Most logic should live in `IbudoCommands` because it combines `ActionRegistry` descriptors with parsed keymaps to decide whether an action exists, whether a binding can claim a key, and what dispatch request should be emitted. AppKit-specific event capture should live in `IbudoAppShell` because it depends on `NSEvent`, `NSWindow`, first responder inspection, and visible surface state.

`IbudoStorage` continues to own JSONC parsing. It should not import `IbudoCommands`, and `IbudoCommands` should not import `IbudoStorage`. The neutral keymap value types needed by routing should move to `IbudoCore`, while the storage parser keeps producing those values.

`IbudoAppShell` may import `IbudoCommands` to install routing and receive route decisions. The app executable may import `IbudoStorage` and `IbudoCommands` to assemble the parsed effective keymap, built-in registry, dispatcher, and shell routing bridge.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Pure resolver plus thin AppKit adapter | Selected | Gives strong unit coverage for conflicts, context ownership, and routing outcomes while keeping event capture narrow and replaceable. |
| AppKit-first router in the shell | Rejected | Would make terminal, text input, modal, and palette behavior hard to test without launching the app. |
| Full pane/terminal-aware routing now | Rejected | Pane and terminal runtimes are not implemented yet; this task should use synthetic contexts and passthrough decisions without inventing product state. |

## Module Boundary

| Target | Responsibility |
| --- | --- |
| `IbudoCommands` | Effective keymap validation against `ActionRegistry`, shortcut conflict detection, context overlap rules, shortcut lookup, pure routing decisions, route outcomes, and command-system tests. |
| `IbudoCore` | Shared keymap value contracts needed by both parsing and routing, such as `Shortcut`, `KeymapContext`, keymap binding values, and payload values if they move out of storage. |
| `IbudoStorage` | JSONC parsing, default keymap construction, payload parsing, reload fallback, and diagnostics. |
| `IbudoAppShell` | `NSEvent` normalization, local monitor lifecycle, `NSWindow`/first-responder inspection, visible shell state snapshot, and handoff to the pure router. |
| `Ibudo` | Launch bridge that creates built-in registry, loads effective configuration/keymap, and installs routing for the main window. |

No view should define action metadata. No key router code should mutate TOML, JSONC, SQLite, pane runtime, terminal runtime, or Git state in this task.

## Components

| Component | Responsibility |
| --- | --- |
| `ResolvedShortcut` | Normalized shortcut plus context, action ID, payload, source, and enabled/disabled state. |
| `EffectiveShortcutMap` | Built from the active `IbudoKeymap` and `ActionRegistry`; resolves aliases and rejects unknown action IDs. |
| `ShortcutConflictDetector` | Finds conflicts only across overlapping contexts; same shortcut in non-overlapping contexts remains valid. |
| `ShortcutContextGraph` | Encodes day-one overlap rules for leaf contexts such as `Workspace`, `TerminalPane`, `GitPanel`, `Composer`, and `CommandPalette`. |
| `ShortcutRouteContext` | Pure snapshot of routing-relevant state: focused context, modal state, palette state, composer focus, native text focus, terminal focus, marked text, and action context snapshot. |
| `ShortcutRouter` | Given a normalized key event, resolved map, and route context, returns handled, dispatch action, terminal passthrough, native input passthrough, or AppKit passthrough. |
| `ShortcutEventAdapter` | Converts `NSEvent` into a normalized command-system key event and detects unsupported or text-only input. |
| `AppShortcutMonitor` | Installs one main-window-scoped local monitor and delegates decisions to `ShortcutRouter`. |
| `ModifierHintState` | Tracks Cmd/Ctrl hold delay and exposes current hint eligibility for visible surfaces. |

The pure router should not import AppKit. The adapter and monitor may import AppKit.

## Effective Keymap

`EffectiveShortcutMap` should be created from the active parsed keymap and the built-in registry.

Rules:

- Built-in defaults are already represented by `IbudoKeymap.defaults`.
- User-loaded effective keymaps are supplied by the existing configuration bootstrap/reload path.
- Disabled bindings claim nothing and allow passthrough.
- Action IDs are validated against `ActionRegistry`.
- Deprecated aliases resolve to canonical IDs and emit a diagnostic.
- Payloads are validated through `ActionRegistry.validate`.
- Later bindings in the same context and shortcut continue to win, matching `IbudoKeymapLoader`.
- Conflicts across overlapping contexts produce diagnostics and prevent installing the invalid effective map.
- Same shortcut in non-overlapping contexts is valid.

This task should add registry-backed keymap validation at the effective-map boundary, not inside the storage parser. If implementation moves keymap value types to `IbudoCore`, behavior must remain source-compatible for existing storage tests.

## Context Overlap

Day-one overlap should stay explicit and conservative.

| Context | Overlaps |
| --- | --- |
| `Workspace` | Every context in the active window. |
| `WorkspaceTab` | Workspace-tab, pane, panel, composer, settings, and palette contexts in that tab. |
| `TerminalPane` | `Workspace`, `WorkspaceTab`, `TerminalPane`, and focused terminal-related app routing. |
| `SshPane` | `Workspace`, `WorkspaceTab`, `SshPane`, and focused SSH terminal-related app routing. |
| `FilePreviewPane` | `Workspace`, `WorkspaceTab`, and `FilePreviewPane`. |
| `ChangesPane` | `Workspace`, `WorkspaceTab`, and `ChangesPane`. |
| `GitPanel` | `Workspace`, `WorkspaceTab`, and `GitPanel` when the Git panel owns focus. |
| `FileTreePanel` | `Workspace`, `WorkspaceTab`, and `FileTreePanel` when the file tree owns focus. |
| `SnippetsPanel` | `Workspace`, `WorkspaceTab`, and `SnippetsPanel` when snippets own focus. |
| `Composer` | `Workspace`, `WorkspaceTab`, and `Composer` when the composer owns focus. |
| `Settings` | `Workspace` and `Settings` while settings owns focus. |
| `CommandPalette` | `Workspace` and `CommandPalette` while the palette is open. |

The model should be data-driven enough to add browser and richer pane contexts later, but it should not expose Zed-style ancestor expressions or arbitrary boolean predicates in day-one keymaps.

## Routing Order

The runtime route order is:

1. Shortcut recorder owns all keydown events while active.
2. Modal state owns modal-specific keys.
3. Command palette owns palette navigation, submit, dismiss, and palette text editing.
4. Composer owns composer editing and composer submit/discard shortcuts when focused.
5. Native text input owns editing keys and IME composition.
6. App action routing dispatches matching active-context actions.
7. Focused terminal or SSH terminal receives unclaimed keys.
8. AppKit receives everything else.

The router should return an explicit `ShortcutRouteDecision`:

| Decision | Meaning |
| --- | --- |
| `handled` | The surface consumed the key without action dispatch. |
| `dispatch(ActionRequest, ActionContextSnapshot)` | Dispatch through `ActionDispatcher`; consume the event. |
| `terminalPassthrough` | Preserve event for terminal/SSH runtime. |
| `nativeInputPassthrough` | Preserve event for focused AppKit/SwiftUI text input. |
| `appKitPassthrough` | Preserve event for normal AppKit handling. |
| `rejected(Diagnostic)` | Consume only when required by the owning surface; otherwise pass through with diagnostics. |

Unavailable action dispatch results still consume the claimed shortcut because the keymap binding owned the key. Unknown or invalid bindings should be rejected before becoming active, so runtime routing should not encounter them in the normal path.

## Text Input And IME Safety

Text and IME behavior is a hard boundary for this task.

Rules:

- If a focused responder has marked text, non-command text/navigation keys pass through to the text system.
- Plain arrows, Return, Tab, Escape, text navigation, clipboard, undo, redo, and selection shortcuts stay with focused native inputs unless a higher-priority surface owns them.
- App shortcuts may claim command-modified keys only when the active keymap context owns that shortcut.
- Input-specific shortcuts must not leak through to a terminal behind the focused surface.
- Shortcut recording remains active after rejected attempts so a failed capture does not trigger app actions.

Tests should use synthetic first-responder state rather than relying only on visual reasoning.

## Terminal Passthrough

Terminal and SSH panes receive every unclaimed key.

Rules:

- App action routing runs before terminal passthrough.
- Disabled bindings and unbound shortcuts pass through to terminal/SSH when a terminal-like pane is focused.
- Non-conflicting Ghostty keybinds pass through to libghostty.
- Ibudo wins only for an active keymap binding in the focused context.
- IME composition must never be converted into an Ibudo action.

Because terminal runtime is not implemented yet, this task proves terminal behavior through pure route decisions and, if useful, an inert shell bridge that records passthrough decisions for diagnostics.

## Palette And Modal State

`command-system.02` should not implement command palette UI, but it must reserve the routing contract.

Rules:

- `command_palette.open` can be resolved and dispatched from `Workspace`.
- When palette state is open, palette-owned keys do not reach app action routing or terminal passthrough.
- Escape closes palette or backs out of child palette state later; day-one pure tests should model this as `handled`.
- Modal state outranks palette and app actions.
- Confirmation modals remain dispatcher-owned; the router only observes modal state and does not bypass confirmation.

## Shortcut Hints

This task should add the state model for modifier-hold hints, not the full visual hint UI.

Rules:

- Holding Cmd or Ctrl starts a short delay.
- Releasing Cmd and Ctrl hides hints immediately.
- App deactivation, window change, modal state, palette state, or context-menu state hides or freezes hints.
- Hint candidates come from resolved shortcuts and current action availability.
- Hints are scoped to visible surfaces and the active main/key window.

If implementation time is tight, the minimum acceptable scope is a pure `ModifierHintState` with tests; visible hint rendering can remain deferred.

## Diagnostics

Diagnostics should be structured and actionable.

Diagnostic cases:

- unknown action ID in effective keymap
- deprecated action alias resolved
- invalid payload for action
- same shortcut across overlapping contexts
- unsupported normalized event
- shortcut claimed but dispatcher returned failure
- invalid reload rejected while previous keymap remains active

Runtime dispatch failures should use existing `ActionDispatchResult` values. Activity Log persistence remains deferred.

## Testing

Unit tests should cover:

- default keymap validates against built-in `ActionRegistry`
- unknown action ID rejects effective shortcut map
- invalid payload rejects effective shortcut map
- deprecated alias resolves with a diagnostic
- disabled binding does not claim a shortcut
- same shortcut in non-overlapping contexts is valid
- same shortcut in overlapping contexts reports a conflict
- workspace shortcut can claim from terminal focus when bound in `Workspace`
- terminal shortcut claims only when terminal context is focused
- unbound terminal key returns terminal passthrough
- disabled terminal binding returns terminal passthrough
- native input focus keeps text-editing keys
- marked text prevents accidental app action routing
- modal state outranks palette and app action routing
- palette state handles palette-owned navigation keys
- command palette open dispatches through the same `ActionDispatcher`
- unavailable dispatched action consumes the claimed shortcut and returns dispatcher result
- modifier hint state delays show and hides on release/deactivation

Integration or app-shell tests should cover:

- the app creates one router/monitor for the main window
- monitor installation is idempotent
- `NSEvent` normalization matches `Shortcut` syntax for current supported keys
- app launch can build registry, load effective keymap, and install routing without crashing
- boundary tests prove `IbudoCommands` does not import `IbudoStorage`

Focused verification should run command-system, storage keymap, and app-shell tests before the full suite.

## Explicit Exclusions

This task does not implement:

- command palette UI, search, ranking, recent usage, or action panel
- settings UI or keybinding recorder UI
- file watchers or live keymap reload monitor
- pane runtime operations
- terminal runtime operations
- Git operation execution
- visible shortcut hint rendering beyond state/model support
- global hotkeys
- key sequences or leader mappings
- base keymap presets
- browser pane routing
- Activity Log persistence
- confirmation modal UI
- CLI/control socket behavior

## Future Notes From Local References

- Add keyboard-layout-aware shortcut matching before non-US shortcut support becomes user-facing. `command-system.02` only needs one Core token/normalizer contract for supported keys.
- Add browser/WKWebView key-equivalent routing when browser panes land; terminal/text guards are not enough for web responder chains.
- Add extension/custom-command shortcut conflict policy with unassigned-on-conflict behavior when plugin-defined commands land.

## Completion Evidence

`command-system.02` is complete when:

- key routing uses the agreed responder order
- app shortcuts win only when the active context owns the key
- disabled or unbound shortcuts pass through to terminal/SSH or AppKit as appropriate
- native text input and IME composition do not trigger accidental actions
- registry-backed effective keymap validation rejects unknown actions and invalid payloads
- conflict detection is context-aware
- routing dispatches through `ActionDispatcher`
- tests cover terminal focus, text input, modal state, palette state, context conflicts, and passthrough behavior
- the app can install the routing bridge at launch without changing pane, terminal, Git, palette, or settings runtime scope
