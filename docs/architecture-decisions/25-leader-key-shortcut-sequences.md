# Leader Key Shortcut Sequences

Status: agreed.

This ADR extends `12-keymaps-and-shortcut-routing-architecture.md`. ADR 12 deferred key sequences and leader mappings from day-one shortcut routing. Ibudo now supports a later task for bounded leader-key shortcut sequences while preserving regular shortcut behavior.

Decision:

- Regular one-stroke shortcuts remain supported and dispatch through the existing keymap/action routing path.
- Leader shortcuts use the existing JSONC keymap `bindings` object with `<leader>` in the binding key.
- Leader bindings support one or two keys after `<leader>`.
- Supported examples include `<leader> c` and `<leader> w c`.
- Sequences longer than two keys after leader are invalid for v1.
- Arbitrary non-leader sequences such as `cmd-k c` are out of scope for v1.
- Vim-style recursive mappings, remap expansion, expression mappings, `<nowait>`, and `localleader` are out of scope for v1.
- tmux-style key tables and command-mode semantics are out of scope for v1.

Leader configuration:

```toml
[keymap]
leader = "ctrl-,"
leader_timeout_ms = 500
```

`ctrl-,` is the Ibudo default leader key. Users may remap it, including to keys that are less suitable for Ibudo's terminal-heavy defaults, but the starter config should not default to `space`.

Configuration shape:

```jsonc
[
  {
    "context": "Workspace",
    "bindings": {
      "cmd-k": "command_palette.open",
      "<leader> c": "workspace_tab.create",
      "<leader> w": "workspace_tab.close",
      "<leader> w c": "pane.close"
    }
  }
]
```

The configured leader key and sequence timeout live in `config.toml`. Leader bindings live in `keymap.jsonc`. `<leader>` remains symbolic in user-authored JSONC so labels, diagnostics, and editor surfaces can preserve user intent while routing uses normalized physical shortcuts.

Routing model:

- Pressing the configured leader key enters pending leader state only when the active context chain has leader bindings.
- Pending leader state is owned by the command-routing layer, not by views.
- The matcher uses bounded longest-match behavior.
- If the current leader sequence is an unambiguous complete match, dispatch immediately.
- If the current leader sequence is a complete match and also a prefix of a longer active sequence, wait for the next key. `return` dispatches the complete match.
- The timeout (`leader_timeout_ms`) does not end the sequence. It reveals next-key hints, and the sequence keeps waiting for a key.
- If the next key cannot match any active leader sequence, cancel and swallow the pending leader sequence.
- `escape` cancels pending leader state. `backspace` removes the last entered key, or cancels at the leader.
- A binding on `return` or `backspace` at the current position takes precedence over these editing keys.
- Focus changes (including a mouse click anywhere in the app), modal state, command-palette takeover, or active context changes cancel pending leader state.
- Palette takeover is evaluated in the actual presenting window, even before its editor acquires focus. Pending timeout callbacks refresh that window's routing context and retain generation-based cancellation; they cannot dispatch a background action after takeover. The palette permits native quit, hide, hide others, and minimize but does not permit settings or new leader sequences.

Ambiguity rules:

- `<leader> w` and `<leader> w c` may coexist in the same context.
- When both can match, `<leader> w` stays pending until the next key: `c` dispatches `<leader> w c`, `return` dispatches `<leader> w`. The timeout only reveals hints.
- Same leader sequence in non-overlapping contexts is valid.
- Exact duplicate leader sequence in the same context follows existing duplicate shortcut behavior: later binding wins and reports a warning.
- Context-overlapping conflicts use the same context graph principle as regular shortcuts, but compare normalized leader sequences instead of one physical shortcut.
- Sequence length and unsupported token failures reject the keymap before it becomes active.

Terminal behavior:

- Terminal and SSH panes receive unclaimed keys as before.
- The configured leader key is swallowed in terminal focus only when active contexts contain leader bindings.
- Unknown or canceled leader sequences are not replayed into the terminal in v1.
- A literal leader passthrough should be available through an explicit action when the action seam exists cleanly, commonly bound as `<leader> <leader>`.

Text input behavior:

- The leader works from the composer and from every text field of the main window. While a sequence is pending no key reaches the field.
- A leader that types or edits text keeps that meaning in a field: plain characters, Option characters and the Control keys macOS binds to text editing.
- Text an input method is still composing keeps every key.
- Pane and terminal sequences need the pane to have the keyboard, so they do not run from a field.
- Sheets, popovers, Settings and the command palette hold the keyboard while they are open, so the leader does not start there.

Source lessons:

- Vim and Neovim treat leader as a symbolic mapping token, then dispatch mapped sequences immediately when unambiguous and wait only for ambiguous prefixes.
- QMK leader uses a timed capture buffer by default; this is useful evidence for timeout/cancel behavior but too firmware-specific for Ibudo's app-level routing.
- tmux prefix enters a key table and dispatches the next key; that is not the model Ibudo wants because Ibudo needs bounded leader sequences such as `<leader> w c`.
- ZMK's current external leader module fires exact configured sequences and avoids strictly nested sequences; Ibudo intentionally allows bounded nested sequences with longest-match behavior.

Consequences:

- Leader support is a real routing-state feature, not only parser sugar.
- Regular shortcuts stay immediate.
- Prefix-like leader actions can feel delayed only when they are also a prefix of a longer active sequence.
- Timeout behavior becomes user-visible and must be tested at the routing boundary.
- The keybinding editor and shortcut labels need sequence-aware display without turning regular shortcuts into sequences.
- Live reload of leader bindings follows the same active-keymap preservation rule as other keymap reloads when watcher support exists.
