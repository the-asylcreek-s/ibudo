# Keymaps And Shortcut Routing Architecture

Status: agreed.

- Every command has a stable `ActionID`.
- Keyboard shortcuts bind to actions, not directly to handlers.
- A single `KeyRouter` receives app key events.
- Key routing is context-aware.
- Shortcut conflicts are checked only across overlapping contexts.
- The same shortcut may be valid in non-overlapping contexts.
- Shortcuts are stored in `~/.config/ibudo/keymap.jsonc`.
- Users change keybindings in Settings > Keybindings, or edit `keymap.jsonc` in an IDE with a bundled, registry-generated JSON Schema; see [editor setup](../keymaps.md).
- New files use an object with `$schema` and a `keymap` array; existing array-root files remain supported.
- The Keybindings page has no storage of its own. It lists the running keymap and writes each change to `keymap.jsonc`, touching only the lines that change, so comments and layout stay.
- The page writes `null` where a removed or moved keybinding would otherwise let a default for the same action back in. Reset removes those lines again.
- Keys already in use in an overlapping context are replaced only after the page asks. The leader key is refused instead, because it is stored in `config.toml`.
- Shortcut changes apply when `keymap.jsonc` is saved.
- `null` disables a default binding.
- Disabled and unbound shortcuts pass through to the focused surface.
- Ibudo app actions win only when a matching keymap binding claims the key in the focused context.
- Non-conflicting Ghostty keybinds pass through to libghostty.
- On conflict, Ibudo app actions win unless the user unbinds or remaps Ibudo.
- Holding Cmd or Ctrl reveals local shortcut hints after a short delay.
- Global hotkeys are deferred, except a future app-wide show/hide action if explicitly added.
- Key sequences and leader mappings are not supported day one.
- Base keymap presets are not supported day one.

Core model:

```text
ActionDescriptor
  id
  title
  category
  defaultShortcut
  context
  availability
  sideEffects
  handler

ShortcutBinding
  key
  context
  actionId
  payload
  source
  enabled

KeyContext
  focusedContext
  modalState
  commandPaletteOpen
  composerFocused
  terminalFocused
  nativeInputFocused
```

Responder order:

| Order | Responder | Responsibility |
| --- | --- | --- |
| 1 | Command palette responder | Owns keyboard input in its host window, except native system commands |
| 2 | Modal responder | Handles active modal-specific keys |
| 3 | Composer responder | Handles composer editing and submit shortcuts |
| 4 | Native input responder | Preserves focused input editing behavior |
| 5 | App action responder | Dispatches available Ibudo actions |
| 6 | Terminal passthrough | Sends unclaimed keys to terminal or SSH terminal |
| 7 | AppKit passthrough | Lets macOS handle remaining keys |

Routing rule:

```text
if palette open in event window:
  palette owns key, except native system commands
else if modal/composer owns key:
  dispatch to that surface
else if focused input should receive key:
  pass to input
else if keymap has a matching action in the focused context:
  dispatch action through ActionDispatcher
else if focused terminal or SSH terminal:
  pass to libghostty
else:
  pass to AppKit
```

Shortcut contexts:

| Context | Examples |
| --- | --- |
| `Workspace` | Command palette, settings, new workspace tab |
| `WorkspaceTab` | Tab-level and layout actions |
| `TerminalPane` | Local terminal pane actions |
| `SshPane` | SSH terminal pane actions |
| `FilePreviewPane` | Preview pane actions |
| `DiffPane` | Diff pane actions |
| `GitPanel` | Stage, unstage, commit, fetch, pull, push |
| `FileTreePanel` | Create, rename, delete, open terminal here |
| `SnippetsPanel` | Copy, paste, manage snippets |
| `Composer` | Submit, discard, focus body, attach image |
| `FloatingPane` | Dock or close the floating pane |
| `Popup` | Put the popup's pane back |
| `Settings` | Settings UI actions |
| `CommandPalette` | Palette navigation, submit, dismiss |

Context rules:

- User-facing keymap contexts are simple leaf contexts.
- Keymap contexts decide which surface owns a key.
- Stateful action constraints do not belong in keymap contexts.
- Actions still validate constraints through the dispatcher every time.
- Unknown contexts reject the new keymap.
- `FloatingPane` and `Popup` overlap no other context. Their windows look a key up there first, then in the terminal and main window contexts, but run only actions on the terminal or the window itself.

Terminal behavior:

- Terminal and SSH panes receive keys Ibudo does not claim.
- App shortcuts are filtered before terminal input.
- Terminal views may ask libghostty whether an unclaimed key is a Ghostty binding.
- Command/Ctrl/Option key handling must respect Ghostty's terminal key encoding.
- IME composition must not be broken by shortcut routing.
- System shortcuts such as quit, hide, minimize, and app settings remain macOS/app-level.

Native input behavior:

- Focused native text inputs keep normal text-editing behavior.
- Plain arrows, text navigation, Return, clipboard, undo, redo, and IME composition should stay with the focused input unless an explicit app action is active.
- Input-specific shortcuts should not leak through to terminal panes behind the focused surface.

Shortcut configuration:

```jsonc
[
  {
    "context": "Workspace",
    "bindings": {
      // The default palette key is cmd-k. The TerminalPane binding below removes it, so give it another.
      "cmd-p": "command_palette.open",
      "cmd-,": "settings.open"
    }
  },
  {
    "context": "TerminalPane",
    "bindings": {
      "cmd-d": "pane.split_right",
      "cmd-shift-d": "pane.split_down",
      "cmd-w": "pane.close",
      // Clearing is the shell's job: send the key it already binds to clear-screen.
      "cmd-k": ["input.send_key", { "key": "ctrl-l" }]
    }
  },
  {
    "context": "GitPanel",
    "bindings": {
      "cmd-enter": "git.commit",
      "backspace": ["git.discard_selected", { "target": "selection" }]
    }
  }
]
```

Configuration rules:

- Built-in platform defaults load first.
- User keymap loads after defaults.
- User keymap can override defaults.
- User keymap can disable defaults with `null`.
- Missing user keymap creates a starter JSONC template.
- GUI edits and manual edits update the same file.
- Valid saves swap the active keymap immediately.
- Invalid saves keep the previous active keymap and report diagnostics.
- Action IDs use lowercase `namespace.snake_case`.
- Parameterized bindings are JSON arrays: `["action.id", { "key": "value" }]`.

Shortcut hints:

- A modifier monitor tracks Cmd, Ctrl, Shift, and Option.
- Holding Cmd or Ctrl starts a short timer.
- When the timer fires, visible surfaces may show shortcut hint pills for currently available actions.
- Releasing Cmd and Ctrl hides hints immediately.
- Hints use resolved user shortcuts, including unbound and remapped actions.
- Hints should be local to the visible surface rather than a global overlay dump.

Command palette integration:

- An open palette owns keyboard input in its presenting window, including the gap before its search field becomes first responder. Detached and unrelated windows retain their own routing.
- Only the active root or nested action-list field editor receives native text, selection, deletion, clipboard, undo/redo, Option/dead-key, and IME input. Tab and Shift-Tab remain within the palette.
- Palette navigation, Return, Escape, and Command-K stay local. Repeated opening shortcuts, settings, workspace actions, remappings, and leader sequences are consumed without menu fallback. Native quit, hide, hide others, minimize, and OS app switching remain available.
- Installed monitors preserve consumed events as `nil`. Native equivalents and duplicate menu delivery cannot replay them into workspace controls. Underlying forms and diff-comment shortcuts do not outrank palette ownership.
- Explicitly selected actions keep the existing close-before-dispatch, confirmation, focus restoration, and async-error reopening lifecycle. Keyboard isolation does not prohibit action dispatch.

- The command palette reads from `ActionRegistry`.
- Search results include action title, category, and shortcut hint.
- Unavailable actions are hidden in the normal palette.
- All shortcut-backed actions must be executable from the command palette unless they are unsafe or purely text-input internal.

Validation rules:

- Reserved macOS shortcuts are rejected or protected.
- User overrides of defaults are allowed without warning.
- `null` disables defaults without warning.
- Same key/context with different user actions uses the later binding and reports a warning.
- Duplicate same action/key/context reports a warning.
- Unknown action IDs reject the new keymap.
- Unknown contexts reject the new keymap.
- Duplicate shortcuts are allowed when contexts do not overlap.
- Shortcut recording must keep capture active after rejected attempts.
- Shortcut changes should report conflicts before saving.
- Invalid JSONC should preserve the last valid live keymap and surface a config error.

Reference lessons:

- Macterm uses a single `NSEvent` local monitor and ordered responders.
- Macterm filters app shortcuts before terminal input while still allowing unclaimed key equivalents to reach libghostty.
- cmux's shortcut system supports action IDs, context-aware conflicts, unbinding, settings-file overrides, and live reload.
- cmux's input forwarding work shows that shortcut routing must be narrow and IME-aware.
- cmux's modifier hint pills show the desired hold-modifier discoverability behavior.
- Warp exposes keybindings as searchable command bindings and warns about conflicts in its keybinding UI.
- Zed's key dispatch model validates action bindings inside explicit key contexts, and its JSONC keymap shape fits Ibudo better than TOML for parameterized actions.
- muxy's `KeyCombo` and modifier monitor are useful Swift-native baselines for parsing, display, and hint state.
