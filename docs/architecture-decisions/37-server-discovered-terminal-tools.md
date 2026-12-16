# Server-Discovered Terminal Tools

Status: agreed.

This ADR supersedes the plugin-based discovery, registration, and local-endpoint
tool-context decisions in [ADR 27](27-terminal-tool-context-and-capabilities.md),
[ADR 28](28-tool-pane-navigation-and-local-integration-endpoint.md), and
[ADR 33](33-remote-tmux-and-nvim-tool-bridge.md).

## Decision

- Terminal servers and the SSH remote helper discover tmux and Neovim from each pane's
  foreground process with no user configuration.
- Local panes, forwarded workspaces, and managed SSH panes run the same discovery
  packages and publish the same tool registration model.
- `ibudo-tmux` is removed; installs delete leftover copies from earlier versions.
- `ibudo.nvim` is an optional command plugin of about 100 lines. It does not register
  editors, send heartbeats, or publish context.
- Editor-originated commands travel over the Neovim RPC channel opened by discovery,
  not over Ibudo's local control endpoint.
- The local control endpoint (`LocalControl`) serves agents and the CLI only. Its
  action allowlist includes directional `pane.focus_*` and `pane.move_*` actions.
- Tool navigation keys pass through to the terminal unchanged. Ibudo moves only
  between its own panes on separate chords.

## Discovery

Terminal servers (`RemoteHelpers/ibudo-remote/hosttools/session.go`) and the SSH
remote helper (`RemoteHelpers/ibudo-remote/internal/server/server.go`) track each
pane's foreground process group through `RemoteHelpers/ibudo-remote/foreground` and
`RemoteHelpers/ibudo-remote/procinfo`, notifying registered discoverers on changes.

### tmux

The tmux discoverer (`RemoteHelpers/ibudo-remote/internal/remotetool/tmux_discover.go`)
derives candidate sockets from the foreground `tmux` client's argv and environment
(`-S`, `-L`, `TMUX_TMPDIR`, `$TMUX`). Before querying a socket, it checks the parent
directory chain to `/`, effective UID, and socket ownership. It then runs
`tmux list-clients` and fails closed unless exactly one human client on one trusted
socket has the foreground client's PID.

Once proved, `RemoteHelpers/ibudo-remote/tmuxwatch/tmuxwatch.go` runs one
reference-counted `tmux -C` control client per `(socket, server PID, session)` with
`ignore-size`. It subscribes with `refresh-client -B` for path, title, and command
changes, coalesces structural `%` events over 30 ms, and forwards terminal
notifications parsed from pane output. The control client detaches when the last human
client leaves or the last watcher releases it.

### Neovim

The Neovim discoverer (`RemoteHelpers/ibudo-remote/nvimdisc/resolve.go`) inspects the
pane's foreground job and, when tmux is active, the foreground job of the tracked
tmux client's active pane. It attaches only when `nvim` leads the foreground process
group (`PID == PGID`) and shares the current effective UID. That privacy rule excludes
editors spawned inside another tool's process group (`git commit`, `sudoedit`,
`pass edit`, `crontab -e`, `kubectl edit`).

`nvimdisc` locates the RPC server process (the terminal-less child on Neovim 0.10+, or
the TUI on 0.9) and its listening socket. `RemoteHelpers/ibudo-remote/nvimrpc/client.go`
verifies the parent directory chain and peer PID over pure Go msgpack-RPC. On attach,
`nvimdisc` installs a per-channel autocommand group for buffer and directory events,
sets `vim.g.ibudo_channel`, and pulls cwd, current file, and up to 16 listed buffer
paths. It never reads buffer contents and unregisters immediately on EOF.

## Registrations and context resolution

Discoverers own registrations in `remotetool.Service` through `RegisterOwned`,
`UpdateOwned`, and `Unregister`
(`RemoteHelpers/ibudo-remote/internal/remotetool/service.go:405-481`). No plugin
registration or heartbeat loop is required.

The app reads `RemoteToolProviderSnapshot` values through `tools.read` for local and
forwarded panes and `ssh.tools.read` for SSH panes. An SSH tool snapshot stamps its terminal's
tools revision and wakes `changes.wait` `toolsTerminals` instead of invalidating `sshConnections`.
`IbudoPaneRuntime/TerminalContext/TerminalContextProviderStore.swift` stores them per
pane, and `IbudoPaneRuntime/TerminalContext/TerminalContextResolver.swift` resolves
context for all local, forwarded, and SSH consumers. Cwd precedence matches ADR 27:
discovered Neovim cwd, discovered tmux active pane cwd, shell-reported cwd (or SSH
remote cwd), then requested cwd fallback.

`link.open` on a local pane applies the same precedence on the server, so apps send no folder for it.

## Actions

- Palette tmux switching uses `tool.remote.tmux.select`
  (`IbudoCommands/RemoteToolActions.swift:5`), running server-side `tool.tmux.select`
  through `tools.action` or `ssh.tools.action`. The old `tool.tmux.select_session`,
  `tool.tmux.select_window`, and `tool.tmux.select_pane` actions are removed.
- Opening a file in Neovim uses server-side `tool.nvim.open` (`tool.remote.nvim.open`
  on SSH panes, `tool.nvim.open_file` on local and forwarded panes).
- Opening a Neovim file in an Ibudo preview pane uses `tool.nvim.open_file_in_ibudo`
  (`IbudoCommands/Nvim/NvimActionHandlers.swift:137`,
  `Ibudo/Runtime/IbudoRuntime+NvimTools.swift:38-63`). `NvimTrustedFilePolicy` limits
  paths to the editor's cwd, listed buffers, current file, and accepted repository roots.

## `ibudo.nvim` commands

`Ibudo/tool-integrations/ibudo.nvim/lua/ibudo/init.lua` (99 lines, plus a 3-line
loader) adds only user commands: `:IbudoComment`, `:IbudoCommentRetry`,
`:IbudoOpenCurrent`, `:IbudoOpenPath`, `:IbudoOpenUnderCursor`, and
`:IbudoOpenSelection`.

Each command sends `ibudo.comment` or `ibudo.open_in_ibudo` via `vim.rpcrequest` on
`vim.g.ibudo_channel`. `RemoteHelpers/ibudo-remote/nvimdisc/requests.go` forwards
those requests through `remotetool.Service`. On the host server,
`TerminalServer/internal/server/host_tool_launch.go:85-96` handles them with
`openHostToolFile` and `appendHostToolComment`; over SSH, the helper forwards them
over the helper channel. None of these requests use `LocalControl`.

## Local endpoint

The local control endpoint stays on the Unix socket at `IBUDO_SOCKET_PATH`
(`Ibudo/TerminalRuntimeBootstrap.swift:561`), accepting callers with source kind
`"helper"` (`Ibudo/LocalControl/LocalControlEndpoint.swift:12`). No in-repo tool
integration calls it; callers are agents and the CLI.

`tool_context.*` intents are removed. Since IBD-95,
`IbudoCommands/LocalControl/LocalControlAllowlist.swift:83-91` allows directional
`pane.focus_*` and `pane.move_*` actions so agents can arrange Ibudo panes, reversing
ADR 28's helper directional-focus ban while leaving tool navigation keys untouched
(`IbudoStorage/Configuration/IbudoKeymap.swift:114-124`).

## Opt-outs

`[terminal] nvim_discovery = false` and `tmux_discovery = false` disable discovery
(`IbudoStorage/Configuration/IbudoConfigLoader.swift:222-227`). Turning off
`nvim_discovery` leaves `vim.g.ibudo_channel` unset so `ibudo.nvim` commands report
that Ibudo is not attached. Turning off `tmux_discovery` also stops discovery of
Neovim inside tmux because that editor is reached through the tracked tmux pane.

## Consequences

- Ordinary `tmux` and `nvim` work without editing `.tmux.conf` or `init.lua`,
  locally, in forwarded workspaces, and over SSH.
- One discovery and snapshot pipeline serves all three environments, removing
  parallel local-only tool stores and `tool_context.*` local-control intents.
- Discovery never scans arbitrary sockets or reads buffer text, and fails closed when
  ownership, peer PID, or foreground group checks fail.

## Deferred

- Nested tmux discovery (IBD-740).
- Full tmux pane-output ownership or renderer replay.
- Automatic modification of the user's tmux or Neovim configuration.
