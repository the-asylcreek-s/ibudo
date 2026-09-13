# ibudo.nvim

Manual Neovim helper for Ibudo terminal context.

Load it from an Ibudo-launched Neovim session:

```lua
vim.opt.runtimepath:append("/path/to/ibudo.nvim")
require("ibudo").setup()
```

The helper does not mutate Neovim config, shell config, package-manager config,
or dotfiles.

## Behavior

When Ibudo identity and a local-control endpoint are available, the helper
registers the Neovim instance, sends lifecycle updates and heartbeats, and
unregisters on exit.

Inside a supported `ibudo-tmux` binding, an existing Neovim process
automatically re-registers after Ibudo restarts. File routing may be briefly
unavailable while the tmux binding and new app route converge; no
Neovim restart or tmux config reload is required for an ordinary app restart.

Recovery does not promise to recreate context after the tmux server terminates,
and one tmux pane supports one owning Ibudo Neovim instance.

Registered helper capabilities:

| Capability | Behavior |
| --- | --- |
| `open_file_current_window` | Open a file in the current Neovim window. |
| `open_file_vertical_split` | Open a file in a vertical split. |
| `open_file_horizontal_split` | Open a file in a horizontal split. |

The `IbudoOpen*` commands ask Ibudo to open files in the owning app context. If
the endpoint is unavailable or rejects the request, they fall back to native
Neovim editing.

## Remote sessions

Install this same plugin on the remote host and launch ordinary `nvim`. The
plugin sends remote context through `ibudo-remote` when the remote shell provides
its helper path. Inside tmux, it can also discover `~/.ibudo/tool-helper` and probe the live client
route. A remote route takes precedence over inherited local endpoint variables;
a confirmed local client keeps the local lifecycle. No Neovim launcher wrapper
is required.

The helper resolves the current tmux pane to a unique live owning client for
each report. Missing or ambiguous ownership leaves remote context unavailable
until a unique route exists. A shared tmux session's inherited channel does not
choose the owner.

Remote mode reports files, buffers, and cwd and exposes Neovim's RPC endpoint for
Ibudo's file-open actions. The local `IbudoOpen*` commands described above are not
installed in remote mode.

## Navigation Ownership

This helper does not implement or advertise split movement and does not install
keymaps. Neovim and the user's configuration own movement between Neovim splits.
