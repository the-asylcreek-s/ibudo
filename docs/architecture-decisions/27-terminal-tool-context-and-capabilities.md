# Terminal Tool Context And Capabilities

> **Partially superseded:** [ADR 37](37-server-discovered-terminal-tools.md) supersedes
> plugin-first Neovim awareness, plugin trust and registration, and tmux helper or
> plugin delivery. The cwd priority order, pane-scoped capabilities, and SSH
> remote-cwd separation still stand.

Status: agreed, with plugin-based discovery and registration superseded by ADR 37.

This ADR extends `06-terminal-shell-integration.md`, `07-ssh-architecture.md`, `12-keymaps-and-shortcut-routing-architecture.md`, `25-leader-key-shortcut-sequences.md`, and `26-user-managed-workspaces.md`.

Decision:

- tmux and Neovim are terminal helper/capability integrations.
- tmux and Neovim are not first-class Ibudo pane transports.
- SSH remains a first-class pane kind with its own remote capability layer.
- tmux and Neovim are tool contexts on terminal-like panes.
- Terminal-like panes include local terminal panes and SSH terminal panes.
- Ibudo-owned pane identity, layout, workspace tabs, and workspaces remain outside tmux and Neovim.
- Context-aware panels consume resolved terminal context snapshots.
- Panels do not consume raw tmux, Neovim, or shell integration details.

Resolver model:

```text
TerminalContextResolver
  focused terminal-like pane
  requested cwd
  layered context providers
  resolved cwd
  resolved capabilities
  resolved tool contexts
```

The resolver produces the effective context for panels, actions, breadcrumbs, diagnostics, and future tool-aware UI. Providers may be unavailable, stale, or degraded; the resolver owns precedence and fallback behavior.

Cwd precedence:

| Order | Provider | Cwd source |
| --- | --- | --- |
| 1 | Trusted Neovim plugin context | `ibudo.nvim` registered cwd |
| 2 | tmux active pane context | `pane_current_path` |
| 3 | Shell context | zsh/shell/terminal shell integration cwd |
| 4 | Pane request | requested cwd fallback |

Rules:

- A trusted Neovim plugin context wins because editor cwd is the most specific active work context.
- tmux active pane cwd wins over shell cwd because tmux owns the currently active nested pane.
- Shell integration remains the normal terminal cwd provider when no trusted nested tool context is active.
- Requested cwd is only a fallback when no live provider has a trusted cwd.
- Invalid or unavailable provider values are skipped without breaking terminal use.

tmux context:

- tmux awareness is context over a terminal-like pane, not a hidden terminal backend.
- Baseline tmux context can be queried directly with tmux formats.
- Useful tmux fields include session id, window id, pane id, active pane, `pane_current_command`, `pane_current_path`, and `pane_pid`.
- A tmux helper or plugin may improve event delivery and actions.
- A tmux helper or plugin is not required before Ibudo can read baseline tmux context.
- tmux metadata does not replace Ibudo workspace, workspace tab, pane, or action identity.

Neovim context:

- Neovim awareness is plugin-first.
- `ibudo.nvim` registers trusted cwd, current file, buffers, and editor capabilities.
- Neovim RPC is an implementation mechanism after plugin trust and registration.
- Ibudo does not discover Neovim by blindly scanning sockets.
- Neovim capabilities are scoped to the registered editor instance and owning terminal-like pane.
- Neovim may request Ibudo-owned file panes for files selected or opened from inside the registered editor instance.

Neovim open-file capability:

| Mode | Behavior |
| --- | --- |
| Current window | Open the file in the current Neovim window. |
| Vertical split | Open the file in a vertical split. |
| Horizontal split | Open the file in a horizontal split. |

- If the file is already loaded in a Neovim buffer, reuse that buffer before opening another one.
- Open-file actions require a trusted registered Neovim context.
- If the registered Neovim context is unavailable, the action reports unavailable instead of guessing.

Neovim to Ibudo file-pane capability:

| Request | Behavior |
| --- | --- |
| Open current buffer in Ibudo | Open or focus an Ibudo file pane for the current Neovim buffer path. |
| Open selected path in Ibudo | Resolve the selected/path-under-cursor value against the trusted Neovim cwd, then open or focus an Ibudo file pane. |
| Open explicit path in Ibudo | Open or focus an Ibudo file pane for an absolute path supplied by `ibudo.nvim`. |

- The file pane remains Ibudo-owned and read-only.
- Relative paths are resolved by `ibudo.nvim` against the trusted Neovim cwd before dispatch.
- Ibudo validates that the requested path is local and inside the active Neovim cwd or accepted workspace root.
- If the file is already open in an Ibudo file pane, focus that pane instead of creating a duplicate.
- If the request is outside the trusted context, Ibudo rejects it with an explicit unavailable reason.

Shell context:

- zsh and terminal shell integration remain shell-context providers.
- Shell context covers prompt, cwd, and command lifecycle signals.
- Shell integration does not own nested tmux or Neovim state.
- Shell context remains useful even when tmux and Neovim helpers are absent.

Snapshot consumption:

```text
ResolvedTerminalContextSnapshot
  pane id
  pane kind
  effective cwd
  cwd source
  tool contexts
  capabilities
  unavailable reasons
```

- Right-sidebar panels, command palette actions, breadcrumbs, diagnostics, and future tool-aware surfaces read resolved snapshots.
- Raw tmux fields, Neovim RPC handles, and shell hook details stay behind providers.
- Provider-specific diagnostics may expose raw details only in diagnostic views or copy-context output.

Consequences:

- Terminal tool awareness stays additive and degradable.
- Local terminal and SSH terminal panes remain usable when tmux or Neovim integrations are unavailable.
- SSH remains the only first-class remote pane transport in this decision.
- Context precedence is centralized instead of duplicated across panels.
- Tool-aware panels can improve precision without coupling to tmux, Neovim, or zsh implementation details.

Deferred:

- tmux as a hidden terminal backend.
- tmux control-mode renderer replay.
- Process restore.
- Arbitrary shell parsing.
- Blind Neovim socket scanning.
- A broad user-facing CLI requirement for terminal awareness.
