# Command Palette & Keybindings

## Command Palette (`⌘K`)

Press **`⌘K`** anywhere in ibùdó to open the fuzzy Command Palette.

![Command palette entering the Files scope and filtering results](../design/showcase/command-palette.gif)

- **Quick pick:** hold `⌘` while the palette is open to show row numbers (`⌘1`–`⌘9`). Adjust the delay in **Settings → Keybindings → Palette number hint delay** (`0` shows them immediately).
- **Open panes:** typing in `⌘K` also finds open panes on this Mac and connected Macs, listed after the other results. `Return` goes to the pane.
- **Scopes:** type the start of a scope name (two or more letters) to surface it as the first row, press `Tab` or `Return` to enter it, and press `Backspace` on an empty query (or `Esc`) to step back out. When you open a scope directly with a keybinding (like `⌘P` or `<leader> f ...`), `Esc` closes the palette instead.
- **Row actions:** some scopes offer secondary actions with `⌘K` on the selected row — for example, in **SSH** (`Return` connects; `⌘K` edits or deletes) and **Workspaces** (`Return` switches; `⌘K` renames or deletes).
- Scopes without data in the current context (like **Branches** outside a Git repo) still open via their keybinding and explain why they are empty. **Pull Requests**, **Stash**, and **Git History** load on demand when you enter them.

### Palette scopes

Every scope can be opened directly from the default **Find** leader group (`⌃,` followed by `f` and a key):

| Scope | Default keybinding | Action ID |
| --- | --- | --- |
| Files | `⌘P` or `<leader> f f` | `palette.scope.files` |
| Commands | `<leader> f c` | `palette.scope.commands` |
| Branches | `<leader> f b` | `palette.scope.branches` |
| Pull Requests | `<leader> f r` | `palette.scope.pull_requests` |
| Stash | `<leader> f s` | `palette.scope.stash` |
| Git History | `<leader> f l` | `palette.scope.history` |
| Remotes | `<leader> f o` | `palette.scope.remotes` |
| Snippets | `<leader> f n` | `palette.scope.snippets` |
| Programs | `<leader> f x` | `palette.scope.programs` |
| SSH profiles | `<leader> f h` | `palette.scope.ssh` |
| tmux sessions, windows & panes | `<leader> f t` | `palette.scope.tmux` |
| Workspaces & servers | `<leader> f w` | `palette.scope.workspaces` |
| Open panes, on this Mac and connected Macs | `<leader> f p` | `palette.scope.panes` |
| Composer comments (current tab) | `<leader> f m` | `palette.scope.comments` |

---

## Leader key

The default leader key is **`⌃,`** (`ctrl-,`). Press it and pause briefly (`500 ms` by default) to see a popup of available next keys and groups; press `Esc` to cancel.

It works from the composer and other text fields too, unless your leader key types or edits text there, such as `Space` or `⌃A`.

Change the leader key or hint delay in **Settings → Keybindings** (or `keymap.leader` / `keymap.leader_timeout_ms` in `config.toml`).

---

## Default keybindings

### Workspace & tabs

| Keybinding | Action |
| --- | --- |
| `⌘K` | Open Command Palette |
| `⌘P` | Quick file search (`Files` scope) |
| `⌘T` | New workspace tab |
| `⌘1`–`⌘9` / `⌘0` | Go to workspace tab 1–9 / last tab |
| `⌃Tab` / `⌃⇧Tab` | Next / previous tab |
| `⌘⇧E` | Move the cursor into the sidebar, or back to the pane |
| `⌘⇧U` | Go to the next pane that needs you, in any workspace or on any connected Mac |
| `⌘,` | Open Settings |

### Panes & splits

| Keybinding | Action |
| --- | --- |
| `⌘⇧T` | New terminal pane in the current slot |
| `⌃1`–`⌃9` | Focus pane 1–9 in the current slot |
| `⌘D` | Split right |
| `⌘⇧D` | Split down |
| `⌘⌥←` / `→` / `↑` / `↓` | Focus adjacent slot |
| `⌃⌥←` / `→` / `↑` / `↓` | Move active pane to adjacent slot |
| `⌃⌘←` / `→` / `↑` / `↓` | Move the active pane's border |
| `⌃⌘=` | Make panes the same size |
| `⌘⌥↩` | Maximize or restore pane |
| `⌘W` | Close active pane |
| `⌃⌘M` | Minimise or reopen the last used [popup](panes-and-layouts.md#popup) |

### Context-specific

| Context | Keybinding | Action |
| --- | --- | --- |
| [Floating pane](panes-and-layouts.md#floating-pane) | `⌘⇧T` / `⌘T` | Dock as a new pane / as a new tab |
| Floating pane | `⌘D` / `⌘⇧D` | Dock to the right / below |
| Floating pane | `⌘W` | Close it |
| [Popup](panes-and-layouts.md#popup) | `⌘W` | Put the pane back |
| Browser pane | `⌘[` / `⌘]` | Back / Forward |
| Browser pane | `⌘R` | Reload |
| Browser pane | `⌘L` | Focus address bar |
| Composer | `↩` / `⌘↩` | Paste draft into target pane |
| Composer | `⇧↩` / `⌥↩` | Insert newline |
| Composer | `Esc` | Hide Composer |
| Composer | `⌘⇧C` | Copy rendered composer text |
| Git panel | `⌘↩` | Commit |

---

## Customizing keybindings

There are two ways, and both change the same file. Changes apply at once, with no restart.

### In Settings

Open **Settings → Keybindings**. The page lists every action with its keys, and the place they work in if there is more than one to choose from. Actions without keys show **Add keys**.

- **Find an action:** search by action, place or keys, such as `split`, `browser` or `cmd shift d`. The filter icon in the search bar narrows the list to actions **With a keybinding** or those **Changed by you**.
- **Change the keys:** click them, then press the new ones. For a leader keybinding, press the leader key first, then one or two more keys (`↩` finishes after one). `Esc` cancels.
- **Change where they work:** click the place. The menu offers only places where the action can work. **Everywhere** covers the whole window, **Panes** covers every kind of pane, and **Terminals** includes SSH terminals.
- **Add a keybinding:** click **Add keys**. For a second one, click **+** beside the action's name and, if it can work in several places, choose where the new keys work.
- **Remove a keybinding:** click the keys, then **Remove**.
- **Go back to the default:** click ↶ beside the action's name. It shows only on actions you changed.
- **Undo:** a note on the changed row says what changed and offers **Undo** for a few seconds. `⌘Z` still undoes the last change after that, until you leave the page.

If another action already uses the keys, ibùdó names it and asks before replacing it. The exception is a place inside another one, such as **Browser** inside **Panes** or **SSH terminals** inside **Terminals**: both stay, the narrower one wins there, and the note on the row says so. The leader key and its hint delay are at the top of the page.

### In the file (`keymap.jsonc`)

Edit `~/.config/ibudo/keymap.jsonc` in your editor. The Keybindings page keeps your comments and layout when it changes this file.

Your file supports comments and **layers over the built-in defaults**, so you only need to list what you want to add, change, or disable:

```jsonc
{
  "$schema": "file:///Applications/Ibudo.app/Contents/Resources/schemas/keymap.schema.json",
  "keymap": [
    {
      "context": "Workspace",
      "bindings": {
        "cmd-k": "command_palette.open",
        "cmd-1": ["workspace_tab.goto", { "index": 1 }],
        "cmd-t": null,
        "<leader> w": { "group": "Workspaces" },
        "<leader> w c": "workspace_tab.create"
      }
    }
  ]
}
```

- **Autocomplete & validation:** new files include the `$schema` path pointing to ibùdó's bundled offline JSON Schema, giving editors with JSONC/JSON Schema support live completions for contexts, action IDs, and payloads.
- **Parameterized actions:** use `["action.id", { ... }]` (start with `["", {}]` in a schema-aware editor to autocomplete the action and its fields).
- **Disabling a default:** bind the keys to `null` in the same (or overlapping) context.
- **Layering rules:** binding keys in an overlapping context (`Workspace` and `WorkspaceTab` overlap every context except `FloatingPane` and `Popup`) replaces the default rather than conflicting. An empty `"keymap": []` uses pure defaults; if the file fails to parse, ibùdó falls back to defaults and reports the error.

### Sending keys to terminals (`input.send_key`)

Use `input.send_key` to map any keybinding or leader sequence to a keystroke delivered directly to the focused terminal or managed SSH pane — handy for translating macOS-style shortcuts into terminal/shell/tmux/Neovim keystrokes.

In **Settings → Keybindings**, go to **Send keys** and click **＋ Add a key**. Press the key the terminal should get, then the keys you want to press. In the file:

```jsonc
{
  "context": "TerminalPane",
  "bindings": {
    "cmd-backspace": ["input.send_key", { "key": "ctrl-u" }],
    "cmd-left": ["input.send_key", { "key": "ctrl-a" }],
    "cmd-right": ["input.send_key", { "key": "ctrl-e" }]
  }
}
```

- `key` accepts standard modifier + key combinations (for example `ctrl-l`, `alt-b`, `ctrl-shift-tab`, `escape`/`esc`, `return`/`enter`, `tab`, `backspace`, `delete`, `space`, arrow keys, `home`, `end`, `page-up`, `page-down`).
- Bind in `TerminalPane` to cover every terminal, SSH included. Use `SshPane` only when a key should differ in SSH terminals.
- `input.send_key` only runs when a terminal or SSH pane has keyboard focus; it does not fire inside modals, settings, or non-terminal panes.
- The floating pane and popups have contexts of their own, so `⌘D` can split in the window and dock in the floating pane. Leader sequences don't work in either. `TerminalPane` keys that send another key work there too, except on a key the window uses itself. For those, bind `input.send_key` in `FloatingPane` or `Popup`.
- Keys bound in `GitPanel`, `FileTreePanel` or `SnippetsPanel` run only while the cursor is in that panel.

### Available contexts

`Workspace`, `WorkspaceTab`, `Pane`, `TerminalPane`, `SshPane`, `BrowserPane`, `FilePreviewPane`, `DiffPane`, `GitPanel`, `FileTreePanel`, `SnippetsPanel`, `Composer`, `FloatingPane`, `Popup`, `Settings`, `CommandPalette`.
