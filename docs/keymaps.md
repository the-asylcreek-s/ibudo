# Editing keymaps

Change keybindings in **Settings → Keybindings**, or edit `~/.config/ibudo/keymap.jsonc` in your editor. The page edits the same file and keeps its comments and layout. See [Customizing keybindings](../guide/command-palette-and-shortcuts.md#customizing-keybindings) for the page; the rest of this document is about the file.

The file supports comments and holds only your changes: it layers over Ibudo's built-in defaults, so new defaults reach you without editing it. New files contain a top-level `$schema` reference and a `keymap` array. Existing array-root files remain supported and are never rewritten automatically.

Save the file and the bindings apply at once; there is no need to restart Ibudo.

By default `cmd-k` opens the command palette and `cmd-p` opens file search. Inside Ibudo, `cmd-k` therefore no longer reaches Ghostty's own "clear screen" default. Press `ctrl-l` instead, or bind it in your file. That binding also removes the default palette key, so give `command_palette.open` another one if you want it:

```jsonc
{ "context": "TerminalPane", "bindings": { "cmd-k": ["input.send_key", { "key": "ctrl-l" }] } }
```

Ibudo bundles an offline JSON Schema at:

```text
/Applications/Ibudo.app/Contents/Resources/schemas/keymap.schema.json
```

New files reference the schema inside the app bundle that created them, including IbudoDebug and apps installed elsewhere. Supporting editors discover it through `$schema` without a separate schema mapping. If you move the app after creating the keymap, update that reference. Reload the editor's language server after updating the app if suggestions are stale.

The schema checks the static file contract. Ibudo still checks shortcut syntax, conflicts, current action availability, and identifiers such as pane IDs. A schema-valid binding can be unavailable in the current app state.

## Binding forms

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
        "<leader> w c": "workspace_tab.create"
      }
    }
  ]
}
```

This is a small example. Use an action string when no required payload is needed. For parameterized actions, start with `["", {}]` and request completion inside the first string, then inside the payload object. `null` disables the shortcut in that context.

`program.open` needs `program`, the id of a `[terminal.programs.<id>]` section in `config.toml`. Its optional `place` is `pane`, `split_right`, `split_down`, `tab` or `floating`. You can also set a program's keys in **Settings → Programs**.

The floating pane and popups have contexts of their own, `FloatingPane` and `Popup`. They overlap no other context, so `cmd-d` can split in the main window and dock in the floating pane. `FloatingPane` takes the `terminal.dock_floating_pane` actions, `terminal.close_floating_pane` and `input.send_key`. `Popup` takes the `popup` actions and `input.send_key`. Leader sequences do not work in either.

A key sent from `TerminalPane` is sent in both too, unless the window has its own use for that key. To send `ctrl-w` with `cmd-w` in the floating pane, where `cmd-w` closes it, bind it again in `FloatingPane`.

## Layering over the defaults

- A binding with the same shortcut (or leader sequence) in the same context replaces the default.
- `"cmd-t": null` removes a default. To drop one you can no longer see, copy its shortcut and context and set it to `null`.
- A default is also dropped when your file binds the same shortcut in an overlapping context. `Workspace` and `WorkspaceTab` overlap every context except `FloatingPane` and `Popup`, so your `WorkspaceTab` `cmd-w` replaces a default `Pane` `cmd-w` instead of conflicting with it.
- A leader group name you declare replaces the default's name. A group disappears once every binding under it is removed.
- Order is the surviving defaults, then your entries in file order. Among your own entries a later duplicate wins.
- An empty keymap (`[]`) means just the defaults. If the file fails to load, Ibudo uses the defaults and reports the error.

## Palette scopes

A scope narrows the command palette to one kind of result. Typing the start of a scope's name in the palette (two letters or more) offers it as the first row; press Tab or Enter to enter it, and Esc or Backspace on an empty query to leave. Each scope also has an action that opens the palette already inside it, so it can have a key binding. These work only while the palette is closed.

| Action | Opens |
| --- | --- |
| `palette.scope.files` | Files |
| `palette.scope.commands` | Commands |
| `palette.scope.branches` | Branches |
| `palette.scope.pull_requests` | Pull Requests |
| `palette.scope.stash` | Stash |
| `palette.scope.history` | Git History |
| `palette.scope.remotes` | Remotes |
| `palette.scope.snippets` | Snippets |
| `palette.scope.programs` | Programs (Enter opens; ⌘K opens it elsewhere or edits) |
| `palette.scope.ssh` | SSH profiles (Enter connects; ⌘K edits or deletes) |
| `palette.scope.tmux` | tmux sessions, windows and panes |
| `palette.scope.workspaces` | Workspaces and servers (Enter switches; ⌘K renames or deletes) |
| `palette.scope.panes` | Open panes on this Mac and connected Macs (Enter goes to the pane) |
| `palette.scope.comments` | Composer comments in the current tab |

The defaults bind them under a `Find` leader group. Esc closes a palette opened this way. To change one, override it in your file:

```jsonc
"<leader> f": { "group": "Find" },
"<leader> f f": "palette.scope.files",
"<leader> f c": "palette.scope.commands",
"<leader> f b": "palette.scope.branches",
"<leader> f r": "palette.scope.pull_requests",
"<leader> f s": "palette.scope.stash",
"<leader> f l": "palette.scope.history",
"<leader> f o": "palette.scope.remotes",
"<leader> f n": "palette.scope.snippets",
"<leader> f x": "palette.scope.programs",
"<leader> f h": "palette.scope.ssh",
"<leader> f t": "palette.scope.tmux",
"<leader> f w": "palette.scope.workspaces",
"<leader> f p": "palette.scope.panes",
"<leader> f m": "palette.scope.comments"
```

Commands no longer lists workspace, server or tmux rows; they have their own scopes.

A scope without data has no row, but its binding still opens it and the empty list says why (for example, Branches outside a git repository). Pull Requests, Stash and Git History load their data when you enter them, and show "Loading…" until it arrives.

## Existing files

To enable in-file discovery for an existing array-root file, wrap the entire existing array in an object with `$schema` and `keymap`, as above. Preserve all your groups, bindings, and comments. `$schema` is optional for Ibudo itself and is used only by your editor; Ibudo never fetches it. A `$schema` property inside a group or a top-of-file comment does not establish the document schema in the tested JSON language server.

Both forms have the same binding semantics. For automatic suggestions, use the wrapper in an editor with JSONC and JSON Schema support.

## Development and IbudoDebug

The checked-in schema is `Ibudo/schemas/keymap.schema.json`. Generate it after changing action metadata:

```sh
just keymap-schema-generate
just keymap-schema-check
```

`just generate`, and therefore the normal build recipes, reject a stale schema. The generator uses the action registry, remote-tool descriptors, and the routing exclusion policy. Do not edit the generated JSON manually. Payload types and required fields come from `ActionPayloadSchema`; semantic restrictions outside that metadata remain runtime checks.

Run the Swift tests and real Neovim/jsonls checks with:

```sh
just keymap-schema-test
```

The editor check uses an isolated buffer and LSP configuration. It finds `vscode-json-language-server` on PATH or in Neovim's Mason installation. Set `IBUDO_JSON_LANGUAGE_SERVER` to override that executable. No npm dependency is added to the app.

Both app targets include the schema. With the shared DerivedData path, IbudoDebug's schema is normally:

```text
~/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/schemas/keymap.schema.json
```

Fresh Debug keymaps reference that bundle automatically. Existing keymaps keep their original content. Use a fresh fixture to check template generation and automatic schema discovery. An `IBUDO_DEBUG_SETTINGS_ROOT` fixture places the keymap under `<root>/config/keymap.jsonc`. To validate a bundle and a generated keymap together:

```sh
nvim --headless -u NONE -i NONE -n -l scripts/verify-keymap-schema.lua \
  "$HOME/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/schemas/keymap.schema.json" \
  /absolute/path/to/debug-fixture/config/keymap.jsonc
```
