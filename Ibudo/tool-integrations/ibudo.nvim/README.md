# ibudo.nvim

Manual Neovim helper for Ibudo terminal context.

Load it from an Ibudo-launched Neovim session:

```lua
vim.opt.runtimepath:append("/path/to/ibudo.nvim")
require("ibudo").setup()
```

The helper only reads bounded `IBUDO_*` environment variables from the current
process. It does not mutate Neovim config, shell config, package-manager config,
dotfiles, or generated files.

## Behavior

When Ibudo identity and a local-control endpoint are available, the helper
registers the Neovim instance, sends lifecycle updates and heartbeats, and
unregisters on exit.

Inside a supported `ibudo-tmux` binding, an existing Neovim process
automatically re-registers after Ibudo restarts. Navigation and file routing may
be briefly unavailable while the tmux binding and new app route converge; no
Neovim restart or tmux config reload is required for an ordinary app restart.

Recovery does not promise to recreate context after the tmux server terminates,
and one tmux pane supports one owning Ibudo Neovim instance.

Registered helper capabilities:

| Capability | Behavior |
| --- | --- |
| `open_file_current_window` | Open a file in the current Neovim window. |
| `open_file_vertical_split` | Open a file in a vertical split. |
| `open_file_horizontal_split` | Open a file in a horizontal split. |
| `tool.nvim.try_move` | Try one split move and report `handled`, `edge`, or `unavailable`. |
| `tool.nvim.focus_edge` | Focus the edge split for a direction and report `handled`, `edge`, or `unavailable`. |

The `IbudoOpen*` commands ask Ibudo to open files in the owning app context. If
the endpoint is unavailable or rejects the request, they fall back to native
Neovim editing.

## Navigation Ownership

Inside Ibudo, Ibudo keymaps are the expected default route for navigating across
Neovim splits, tmux panes, and Ibudo panes. When Ibudo binds a chord in terminal
context, that chord is handled by Ibudo and is not delivered to Neovim or tmux.

Users who want raw terminal, Neovim, or tmux handling for a chord can unbind or
remap the corresponding Ibudo `pane.focus_*` action.

This helper does not install default keymaps. Copy-mode bindings and default
helper keybinding snippets are out of scope for v1.
