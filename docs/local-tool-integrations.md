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

## Remote SSH tools

Configure the same canonical plugins on the remote host. Enable the SSH shell
integration in the remote shell startup file, then open a fresh Ibudo SSH pane:

```sh
[ -r "$HOME/.ibudo/shell-integration/ibudo.zsh" ] &&
  . "$HOME/.ibudo/shell-integration/ibudo.zsh"
```

For Bash, use `ibudo.bash` in the appropriate interactive startup file.
The SSH server must also accept `IBUDO_REMOTE_CWD_CHANNEL` through its `AcceptEnv`
configuration. The SSH profile's Remote Cwd Setup Guide covers this prerequisite.

Run ordinary `tmux` and `nvim`. The tmux plugin starts remote context publication
from its existing hooks. The Neovim plugin selects the remote bridge automatically;
no alternate tool launch command is required.

Load the Neovim plugin for remote sessions too. A plugin-manager condition that
requires `IBUDO_SOCKET_PATH` prevents loading over SSH, where the remote bridge
provides the transport instead.

`ibudo-remote` owns authenticated transport and remote action execution. Its
executable discovery path does not identify a connection. Context is bound to the
current SSH client, rather than inherited from a shared tmux session's environment.
Inside tmux, Neovim requires one unambiguous remote owner for its pane. Missing,
expired, or ambiguous ownership leaves remote actions unavailable.
