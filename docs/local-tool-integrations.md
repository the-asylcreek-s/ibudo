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

Each managed SSH connection installs or refreshes the bundled canonical plugins on
the remote host before starting remote services:

```text
~/.ibudo/integrations/ibudo.nvim
~/.ibudo/integrations/ibudo-tmux
```

These paths are the same on Linux and macOS and contain no version component.
Both Ibudo and IbudoDebug use these canonical remote paths. The connecting app's
bundled files determine their contents; local release/debug isolation is unchanged.
The helper compares file contents and executable permissions, reuses matching trees,
and replaces changed trees while removing stale files. Concurrent installations
are serialized, and an interrupted replacement is recovered on the next attempt.

Configure Neovim and tmux once using the release-path examples above. Ibudo deploys
the files but does not edit tool configuration or reload running tools. Start a new
tool or explicitly reload its configuration after an update. A reconnect also
retries a failed installation. Plugin installation failures appear in SSH startup
details and do not prevent the terminal or remote file services from working.

Managed SSH sessions activate shell integration through their session launcher.
They do not require manual shell startup sourcing or SSH `AcceptEnv` changes.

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


## Background actions

A pending operation stays pending until its handler returns. After success,
`operation.status` returns the action's response data in `data.result`.
