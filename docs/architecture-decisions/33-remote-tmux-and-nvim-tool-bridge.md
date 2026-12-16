# Remote Tmux And Nvim Context Bridge

> **Partially superseded:** ADR 34 supersedes trust mutation as an observable bridge
> invalidation trigger. [ADR 37](37-server-discovered-terminal-tools.md) supersedes
> tmux plugin hooks, `tool.heartbeat` and plugin registration, remote `ibudo-tmux`
> deployment, and the rule that ordinary `nvim` registers only when the plugin is
> loaded. Connection generation, launch identity, helper session, pane, registration,
> and tool generation remain the current invalidation boundaries, and the
> no-escalation-to-generic-actions rule still stands. This ADR excludes directional
> movement and edge delegation; terminal input and the remote tools own that behavior.

Status: agreed, with trust-state observation superseded by ADR 34 and plugin-based discovery superseded by ADR 37.

## Decision

- Remote tmux and nvim remain tool contexts inside an Ibudo-owned SSH pane.
- `ibudo-remote` owns the remote ingress and transport for tool integration.
- Remote tools connect to a session-private Unix socket owned by `ibudo-remote`.
- `ibudo-remote` multiplexes typed tool messages over its existing authenticated,
  pane-scoped stdio capability channel.
- A dedicated local `RemoteToolBridge` broker translates remote-safe messages into
  existing context providers and explicit non-directional tool actions.
- The existing local Ibudo Unix socket remains local-only and is never exposed or
  forwarded to the remote host.
- Remote nvim context outranks remote tmux context, which outranks trusted remote
  shell context.
- Remote movement uses ordinary SSH terminal input and remains owned by remote tmux,
  Neovim, and user configuration.
- Remote nvim-to-Ibudo file routing is a separate downstream task.
- The canonical tmux and Neovim plugins select the remote bridge. Users launch
  ordinary `tmux` and `nvim`; alternate launch wrappers are not required.
- tmux plugin hooks initiate client-scoped publication through the helper. Nested
  Neovim resolves its current tmux owner rather than trusting an inherited session
  channel. Ambiguous ownership leaves remote context unavailable.

## Transport

```text
remote tmux/nvim adapter
  -> private remote Unix socket
  -> ibudo-remote
  -> authenticated helper stdio channel
  -> local RemoteToolBridge broker
  -> context providers/tool action handlers
```

The bridge does not use an SSH reverse forward to the local app socket. Raw forwarding
would expose a broader authority surface and bypass pane, generation, tool identity,
remote-path, and method-allowlist checks.

The remote socket:

- Lives in a fresh unpredictable owner-only session directory.
- Uses restrictive pathname-socket permissions where supported.
- Is recreated for every remote capability connection generation.
- Is removed when the helper, pane, or SSH connection ends.
- Is unavailable rather than weakened when ownership or permission checks fail.

Socket permissions and tokens do not prove that a caller is genuine tmux or nvim when
another hostile process runs as the same remote user. Remote calls therefore remain
low-impact, narrowly allowlisted hints.

## Identity

```text
RemoteToolContextAddress
  remoteCapabilitySessionID
  paneContentID
  connectionGeneration
  toolKind
  toolInstanceID
  toolGeneration
```

tmux registrations additionally carry opaque remote server, socket, session, window,
and pane identity. nvim registrations carry opaque remote instance and RPC identity.
Only `ibudo-remote` may open a remote tmux or nvim socket; local Ibudo never interprets
those paths as local resources.

Each registration receives a short-lived connection capability scoped to its tool,
instance, connection generation, and method allowlist. Requests carry request ID,
sequence, registration generation, and capability identity. Replay, cross-pane,
cross-session, cross-tool, stale-generation, and expired requests fail closed.

## Resolved Context

The resolved terminal context adds typed locality and provider freshness:

```text
ContextTarget
  locality
  paneContentID
  remoteCapabilitySessionID
  connectionGeneration
  cwdSource
  toolKind
  toolInstanceID
  toolGeneration
  typedLocation
```

Remote precedence is:

1. Trusted remote nvim cwd
2. Remote tmux active-pane cwd
3. Trusted remote shell cwd
4. Requested remote cwd

An identical path from another connection or tool generation is a different context.
Panels and actions consume the typed target rather than comparing cwd strings.

## Remote-Safe Methods

Remote to local:

- `tool.register`
- `tool.context.update`
- `tool.heartbeat`
- `tool.unregister`
- `context.current` limited to the owning SSH pane
- Bounded status and capability negotiation

Local to remote:

- Select a registered tmux session, window, or pane
- Open or reveal a remote path in registered nvim when a trusted remote path source
  exists

Identifiers are passed as typed opaque values and never interpolated into shell
commands. Explicit app actions still route through the action dispatcher.

## Explicitly Forbidden Methods

- Generic `action.run` or raw local endpoint passthrough
- Workspace, tab, or pane mutation
- Directional tmux or Neovim movement and edge delegation
- Shell or arbitrary command execution
- Credential, clipboard, settings, diagnostics, or notification access
- SSH connection creation
- Local filesystem paths or URLs
- Direct nvim RPC forwarding
- Full tmux control-mode or pane-output streaming
- Cross-SSH-pane registrations

## Integration Deployment

- The remote host uses the same canonical tmux and Neovim plugins as local sessions.
- The SSH bridge deploys a verified, content-addressed `ibudo-remote` helper.
- Each managed SSH bootstrap also deploys the app's bundled canonical plugins to
  `~/.ibudo/integrations/ibudo.nvim` and `~/.ibudo/integrations/ibudo-tmux` on Linux
  and macOS. Both app channels use these stable remote paths. Matching contents
  are reused; changed trees are replaced under an installation lock with recovery
  for interrupted replacement. The configured paths never include a version.
- Plugin deployment is best effort, with startup details reporting failure. It
  does not reload running tools or make terminal availability depend on plugins.
- Remote user configuration is not edited automatically.
- tmux may bootstrap the integration into an active server through its existing
  hook/script mechanism without mutating `.tmux.conf`.
- Ordinary `nvim` registers when the user has already loaded the Ibudo plugin.
- Normal tmux and nvim behavior remains available when integration is absent.

## Remote Paths

Remote paths are typed assertions, not local paths:

```text
RemoteFileLocation
  remoteCapabilitySessionID
  connectionGeneration
  toolInstanceID
  toolGeneration
  absoluteRemotePath
```

Remote paths are normalized and validated by the owning remote capability. They never
enter local `FileManager`, local nvim path policy, local Git, or `file://` handling.
Remote file reads route through the matching `ibudo-remote` filesystem generation.

Remote Neovim context and explicit tool actions do not require remote file-pane
routing. Opening a remote Neovim path in Ibudo belongs to a later task after remote
Files is available.

## Lifecycle And Degradation

- Reconnect rotates socket, session material, connection generation, and registrations.
- Helper replacement, profile/trust mutation, pane closure, and disconnect invalidate
  provider snapshots, RPC handles, heartbeats, and in-flight actions.
- Restore recreates no live remote tool registrations.
- Late responses must match session, connection, registration, and tool generation.
- Bridge failure degrades tool awareness and explicit Ibudo tool actions only; SSH,
  tmux, and Neovim remain usable.
- Native and user-configured tool navigation never depends on the bridge.

## Framing And Flow Control

- Frames are versioned, typed, length-bounded, and carry channel, request, sequence,
  and payload identity.
- Unknown versions and methods fail closed.
- Field sizes, concurrent requests, queues, response sizes, and deadlines are bounded.
- Fair scheduling prevents tool traffic from starving cwd, filesystem, or terminal
  capability traffic.
- Malformed, replayed, stale, oversized, and rate-limited traffic produces bounded
  diagnostic codes without payload logging.

## Diagnostics And Verification

Diagnostics may include operation, tool kind, result, bounded count, duration, and
diagnostic code. They exclude host, user, path, socket, token, instance identity,
pane/session identity, payload, and terminal content.

Verification includes:

- Registration, update, heartbeat, and unregister
- Remote context precedence and explicit tmux/Neovim action dispatch
- Cross-pane/session/generation and replay rejection
- Reconnect, helper replacement, restore, trust mutation, and pane-close invalidation
- No escalation into generic app actions or the raw local endpoint
- No local tmux/nvim socket use for remote identities
- Remote paths never reaching local filesystem services
- Bounded malformed-frame, flood, slow-reader, and queue-exhaustion behavior
- Tool-navigation keys bypassing bridge methods locally and through SSH
- User-owned interaction verification for context-aware actions and degraded states

## Explicit Deferrals

- Remote nvim-to-Ibudo file-pane routing
- Remote file/diff composer chips
- Full remote tmux pane output or `tmux -CC` ownership
- Remote Git and remote ports
- Remote nvim configuration synchronization
- Automatic mutation of remote tmux or nvim configuration
- Any directional movement, edge delegation, or Ibudo-to-tool target entry

References:

- <https://github.com/tmux/tmux/wiki/Control-Mode>
- <https://neovim.io/doc/user/remote/>
- <https://man7.org/linux/man-pages/man7/unix.7.html>
