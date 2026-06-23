# Ibudo Settings Keymaps 05 Design

Date: 2026-06-22

## Purpose

This document defines the design for `settings-keymaps.05: Leader Key Shortcut Sequences`.

The task adds bounded `<leader>` shortcut sequences to the existing config, JSONC keymap, effective shortcut map, shortcut router, terminal host policy, and shortcut-label surfaces.

No clarifying questions remain from the docs. ADR 25, the task catalog, and the completion tracker settle the scope.

## Reference Contracts

This design cites:

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `settings-keymaps.05` purpose, dependencies, and exit criteria.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed prerequisite evidence.
- `docs/architecture-decisions/25-leader-key-shortcut-sequences.md` for the agreed v1 leader model.
- `docs/architecture-decisions/12-keymaps-and-shortcut-routing-architecture.md` for keymap shape, context overlap, routing order, terminal passthrough, and text-input ownership.
- `docs/architecture-decisions/05-command-and-action-registry.md` for shared action IDs, command palette rows, menus, shortcut hints, and dispatcher ownership.
- `docs/architecture-decisions/11-settings-config-and-theme-architecture.md` for TOML config ownership.
- `docs/specs/2026-06-03-ibudo-settings-keymaps-01-design.md` and completion evidence for config/keymap parsing, starter files, explicit reload, diagnostics, and fallback.
- `docs/specs/2026-06-03-ibudo-command-system-02-design.md` and completion evidence for `EffectiveShortcutMap`, `ShortcutRouter`, route context, native input safety, and terminal passthrough.
- `docs/specs/2026-06-18-ibudo-terminal-04-completion.md` and `docs/specs/2026-06-17-host-shortcut-policy-design.md` for terminal key-equivalent ownership and `Ctrl-,` passthrough when unclaimed.

## Decision

Implement a bounded Vim-like leader model:

- Regular one-stroke shortcuts keep the existing path and dispatch immediately.
- `config.toml` owns the leader key and timeout.
- `keymap.jsonc` owns leader bindings in the same `bindings` object as regular shortcuts.
- A leader binding is a keymap binding whose key begins with `<leader>`.
- A leader sequence may contain one or two keys after `<leader>`.
- Longer sequences, arbitrary non-leader sequences, recursive mappings, `localleader`, `<nowait>`, expression mappings, and tmux key tables are invalid or out of scope.

Selected approach: keep regular shortcuts as regular `Shortcut` values and add a separate leader-sequence model. Do not turn `Shortcut` into a general sequence type.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Separate leader-sequence model beside regular shortcuts | Selected | Preserves the proven one-stroke shortcut path while adding only the sequence behavior required by ADR 25. |
| General key-sequence engine for all bindings | Rejected | Crosses into arbitrary sequences explicitly excluded by ADR 25 and the task catalog. |
| Parser-only `<leader>` expansion into synthetic shortcuts | Rejected | Cannot satisfy pending state, timeout, cancellation, terminal ownership, or longest-match behavior. |

## Config

Add a `keymap` section to the TOML config model:

```toml
[keymap]
leader = "ctrl-,"
leader_timeout_ms = 500
```

Rules:

- `leader` is parsed with the same one-stroke shortcut syntax used for regular shortcuts.
- `leader` defaults to `ctrl-,`.
- `leader_timeout_ms` is an integer in milliseconds.
- `leader_timeout_ms` defaults to `500`.
- `leader_timeout_ms` must be greater than `0` and no greater than `5000`.
- Invalid known values reject the config load or reload through the existing config fallback path.
- Missing keys use defaults.
- Unknown TOML keys remain ignored as before.

The starter config template must include the `[keymap]` section. Existing user config files are not rewritten.

## Keymap Parsing

The JSONC shape stays unchanged:

```jsonc
[
  {
    "context": "Workspace",
    "bindings": {
      "cmd-p": "command_palette.open",
      "<leader> c": "workspace_tab.create",
      "<leader> w": "workspace_tab.close",
      "<leader> w c": "pane.close"
    }
  }
]
```

Parsing rules:

- Binding keys without `<leader>` use existing regular shortcut parsing.
- Binding keys with `<leader>` parse into `LeaderSequence`.
- `<leader>` must be the first token.
- One or two tokens may follow `<leader>`.
- Zero tokens after `<leader>` is invalid.
- More than two tokens after `<leader>` is invalid.
- Each token after `<leader>` is one supported key name or one printable key.
- Modifiers after `<leader>` are out of scope for v1 and are invalid.
- `escape` after `<leader>` is invalid because Escape always cancels pending leader state.
- Binding values keep the existing action string, `null`, and `[actionID, payload]` forms.
- Same-context duplicate leader sequences keep the later binding and emit the existing duplicate warning behavior.
- Existing regular shortcut duplicate behavior is unchanged.

The parser must preserve ordering across regular and leader bindings inside each `bindings` object so later duplicates still win.

## Core Model

Add neutral core contracts that can be shared by storage and commands:

```text
KeymapBindingTrigger
  regular(Shortcut)
  leader(LeaderSequence)

LeaderSequence
  strokes: [LeaderKeyStroke]

LeaderKeyStroke
  normalized key token
```

`IbudoKeymap` must expose regular bindings and leader bindings without requiring callers to reinterpret raw strings.

Regular shortcut consumers must not need to know about leader sequences unless they display or route all bindings.

## Effective Map

Extend effective keymap resolution to produce:

- regular `ResolvedShortcut` entries, as today
- `ResolvedLeaderBinding` entries for leader sequences

Leader effective-map rules:

- Action ID validation uses the existing `ActionRegistry`.
- Payload validation uses the existing `ActionRegistry.validate`.
- Disabled leader bindings claim nothing.
- Deprecated aliases resolve with diagnostics just like regular shortcuts.
- Exact same leader sequence in non-overlapping contexts is valid.
- Exact same leader sequence across overlapping contexts is a conflict and prevents those conflicting bindings from becoming active.
- Prefix overlap is valid and must not be reported as a conflict.
- Prefix overlap creates an ambiguous match that the router resolves through longest-match timeout behavior.
- A regular binding for the configured leader shortcut conflicts with leader bindings in overlapping contexts because it would make one path unreachable.

The existing regular shortcut conflict rules remain unchanged.

## Routing

Add leader state to the command-routing layer, not to views.

The router must support these decisions:

- start pending leader state
- consume a pending leader stroke
- dispatch a completed leader binding
- cancel pending leader state
- pass through to the existing regular shortcut router

Leader activation:

- Leader activation runs after shortcut recorder, modal, command palette, composer, native text input, and marked-text ownership checks.
- Pressing the configured leader key enters pending leader state only when the active context chain contains at least one leader binding.
- If no active leader binding exists, the key follows existing routing. With terminal focus, `Ctrl-,` still reaches Ghostty.
- Entering pending leader state consumes the leader key.
- Native text input and marked-text ownership must not start or advance pending leader state.

Matching:

- An unambiguous complete sequence dispatches immediately.
- A complete sequence that is also a prefix waits for another key or timeout.
- A prefix with no complete match waits for another key or timeout.
- A non-matching next key cancels and consumes the pending sequence.
- Timeout dispatches the pending sequence only when it is a complete match.
- Timeout cancels when no complete match exists.

Cancellation:

- Escape cancels pending leader state and is consumed.
- Focus change cancels pending leader state.
- Modal activation cancels pending leader state.
- Command palette activation cancels pending leader state.
- Native text input takeover cancels pending leader state.
- First-responder marked text cancels pending leader state.
- Active context changes cancel pending leader state.
- App deactivation or key-window change cancels pending leader state.

Regular shortcut behavior must remain immediate and stateless when no leader state is active.

## Terminal Boundary

Terminal behavior must preserve `terminal.04`:

- Terminal and SSH panes receive unclaimed keys.
- `Ctrl-,` reaches Ghostty when no active leader binding can claim it.
- The configured leader key is swallowed in terminal focus only when active leader bindings exist.
- Pending leader strokes are not replayed into Ghostty after cancel or timeout.
- The terminal key-equivalent query path must use a non-mutating preview decision.
- The terminal key-equivalent query path must never dispatch and must never start, advance, or cancel pending leader state.
- Actual leader state transitions happen only on the app-owned shortcut dispatch path.

## Display Labels

Introduce one sequence-aware display-label contract for effective bindings.

Requirements:

- Regular shortcuts keep their current labels.
- Leader bindings display with symbolic `<leader>` syntax in user-facing rows.
- The label for `<leader> c` remains distinguishable from the expanded configured leader key plus `c`.
- Command palette rows use effective binding labels, not raw normalized strings.
- Menu suffix helpers can return leader labels.
- Native menu key-equivalent descriptors remain regular-shortcut only; leader sequences must not be converted into fake native one-stroke descriptors.
- Existing hint surfaces that render effective shortcut labels must render symbolic leader labels through the same sequence-aware display-label contract.

This task does not add new visible hint UI or a keybinding editor.

## Diagnostics

Diagnostics must be structured enough to explain:

- invalid leader config shortcut
- invalid leader timeout
- invalid leader binding syntax
- leader sequence too short or too long
- unsupported leader token
- modifier token after `<leader>`
- exact leader conflict across overlapping contexts
- regular shortcut conflict with configured leader key
- invalid action ID or payload for a leader binding

Invalid config or keymap reloads preserve the previous valid state through the existing reload path.

## Testing

Add focused tests at the cheapest reliable layer.

SwiftPM tests:

- config defaults include `leader = "ctrl-,"` and `leader_timeout_ms = 500`
- config template includes `[keymap]`
- invalid leader config values reject config load
- JSONC accepts regular shortcuts and leader bindings in the same object
- one-key and two-key leader bindings parse
- zero-key, three-key, modifier-after-leader, and unsupported-token leader bindings reject
- duplicate same-context leader binding keeps the later binding and emits a warning
- effective map validates leader action IDs and payloads
- exact leader conflicts are detected across overlapping contexts
- prefix-overlap leader bindings are allowed
- regular configured-leader shortcut conflicts with overlapping leader bindings
- unambiguous leader sequence dispatches immediately
- ambiguous complete prefix waits, then dispatches on timeout
- incomplete prefix cancels on timeout
- escape, focus change, context change, modal, palette, native input, and marked text cancel pending leader state
- terminal focus passes `Ctrl-,` through when no active leader binding exists
- terminal focus swallows `Ctrl-,` when active leader bindings exist
- canceled leader sequences are not replayed into terminal input
- display labels are correct for regular shortcuts, leader sequences, and existing hint surfaces

Xcode/component tests:

- `CommandRoutingLaunchBootstrap` installs leader-aware routing without bypassing dispatcher confirmation or dispatch tracing.
- Terminal key-equivalent host queries defer for active leader ownership without mutating leader state.
- Command palette shortcut labels show leader labels from the effective map.
- Native menu descriptors remain absent for leader sequences while regular descriptors still work.

Manual acceptance remains limited to user-owned interaction quality:

- focused terminal receives `Ctrl-,` when no active leader binding exists
- focused terminal starts Ibudo leader mode when a matching active leader binding exists
- ambiguous prefix timing feels consistent with `leader_timeout_ms`

## Explicit Exclusions

This task does not implement:

- settings surface changes
- keybinding editor UI
- shortcut recorder UI
- visible shortcut hint UI
- file watchers or live reload beyond existing explicit reload behavior
- base keymap presets
- global hotkeys
- arbitrary non-leader key sequences
- leader sequences longer than two keys after `<leader>`
- modifier chords after `<leader>`
- Vim recursive mappings, expression mappings, `<nowait>`, or `localleader`
- tmux key tables or command mode
- QMK-style timer-only capture
- terminal search UI
- Ghostty keybind changes
- new actions beyond what existing leader bindings reference
- task catalog or completion tracker status changes

## Completion Evidence

`settings-keymaps.05` is complete when:

- TOML config loads the leader key and timeout with defaults and diagnostics.
- JSONC keymap loading accepts regular and leader bindings in the same `bindings` object.
- Effective keymap resolution validates and exposes leader bindings beside regular shortcuts.
- Leader routing implements bounded longest-match behavior, timeout dispatch, and all required cancellation paths.
- Terminal host policy preserves unclaimed terminal keys and does not replay canceled leader sequences.
- Shortcut labels, command palette rows, menu suffix helpers, and existing hint surfaces can display leader sequences.
- Focused tests cover parsing, effective-map resolution, route decisions, timeout behavior, terminal focus, text input, and display labels.
