# Local Tool Integrations

Ibudo installs its bundled Neovim and tmux integrations into stable local paths
when the application launches.

## Release

`Ibudo.app` refreshes:

```text
~/.ibudo/integrations/ibudo.nvim
~/.ibudo/integrations/ibudo-tmux
```

Example Neovim configuration:

```lua
{
  dir = vim.fn.expand("~/.ibudo/integrations/ibudo.nvim"),
  name = "ibudo.nvim",
  lazy = false,
}
```

Example tmux configuration:

```tmux
set -g @ibudo-tmux-enabled on
run-shell -b "$HOME/.ibudo/integrations/ibudo-tmux/ibudo.tmux"
```

## Debug

`IbudoDebug.app` refreshes only:

```text
~/.ibudo/integrations/dev/ibudo.nvim
~/.ibudo/integrations/dev/ibudo-tmux
```

Use these paths only while developing an integration:

```lua
dir = vim.fn.expand("~/.ibudo/integrations/dev/ibudo.nvim")
```

```tmux
run-shell -b "$HOME/.ibudo/integrations/dev/ibudo-tmux/ibudo.tmux"
```

## Updates

Each application compares its bundled integration trees with its installed
channel. Matching trees are left untouched. Changed trees are staged, verified,
and replaced without creating version directories. Stale files from the previous
installed copy are removed.

Ibudo does not edit user configuration, reload Neovim or tmux, or change tmux
runtime state. A newly built or installed application must launch once before its
channel is available.
