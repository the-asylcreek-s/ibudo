# Tool-Owned Navigation And Local Integration Endpoint

> **Partially superseded:** [ADR 37](37-server-discovered-terminal-tools.md) supersedes
> `ibudo-tmux`, the context role of `ibudo.nvim`, the `tool.tmux.select_*` actions,
> Neovim file requests through the local endpoint, and the helper ban on directional
> focus (now allowed per IBD-95). Tool-owned navigation, `pane.focus_*` for Ibudo panes
> only, and key routing still stand.

Status: agreed, with plugin-based tool context and the helper directional-focus ban superseded by ADR 37.

This ADR extends `12-keymaps-and-shortcut-routing-architecture.md`,
`25-leader-key-shortcut-sequences.md`, and the terminal tool-context direction in
ADR 27.

## Decision

- Neovim, tmux, nested Neovim-in-tmux sessions, and user-selected integrations own
  movement within those tools.
- Tool-navigation keys pass through Ibudo to the active terminal program unchanged,
  including through SSH to remote tools.
- Ibudo owns movement only between Ibudo panes through `pane.focus_left`,
  `pane.focus_right`, `pane.focus_up`, and `pane.focus_down`.
- Tool movement and Ibudo pane movement use separate shortcuts.
- Focusing an Ibudo terminal pane preserves the active tmux pane and Neovim split.
- `ibudo.nvim` and `ibudo-tmux` expose only required non-navigation capabilities.
- The local integration endpoint remains a narrow callable entrypoint for trusted
  context, file-routing, lifecycle, and explicit non-directional actions. It is not
  the full user-facing Ibudo CLI.

## Navigation Model

```text
tool navigation key
  -> Ibudo terminal input
  -> active local program or SSH client
  -> Neovim, tmux, or user configuration decides what to do

separate Ibudo focus shortcut
  -> pane.focus_<direction>
  -> Ibudo pane layout selects an adjacent Ibudo pane
  -> selected pane receives focus
```

Ibudo does not query a tool edge, ask a tool to move, receive outward-edge
delegation, choose an internal target, or provide a remote navigation transport.

## Responsibilities

| Owner | Responsibilities |
| --- | --- |
| Neovim and user configuration | Movement between Neovim splits. |
| tmux and user configuration | Movement between tmux panes and any user-configured Neovim/tmux handoff. |
| Remote tools and user configuration | Movement inside tools reached through SSH. |
| Ibudo pane layout | Movement between Ibudo-owned panes only. |
| `ibudo.nvim` | Trusted editor context and file-routing capabilities. |
| `ibudo-tmux` | Lifecycle, identity, context publication, hooks, heartbeat, and rebinding. |
| Local endpoint | Authorize narrow non-navigation helper requests and return explicit results. |

## Endpoint Rules

- Requests identify their source tool and current registered identity.
- The endpoint validates that the source matches the applicable terminal context.
- Stale requests are rejected and recorded without exposing sensitive identity.
- Failed or unavailable endpoint calls do not break normal tmux, Neovim, or terminal
  behavior.
- Directional `pane.focus_*` actions are internal app commands. Local-control
  discovery does not advertise them, and helper action requests cannot invoke them.
- The non-directional `pane.focus` action remains available to trusted helpers for
  explicit Ibudo pane selection.

## Action Model

| Action | Behavior |
| --- | --- |
| `pane.focus_left` | Move focus left between Ibudo panes. |
| `pane.focus_right` | Move focus right between Ibudo panes. |
| `pane.focus_up` | Move focus up between Ibudo panes. |
| `pane.focus_down` | Move focus down between Ibudo panes. |
| `pane.focus` | Focus an explicit Ibudo pane when authorized. |
| `tool.tmux.select_pane` | Select a tmux pane through an explicit app action. |
| `tool.tmux.select_window` | Select a tmux window through an explicit app action. |
| `tool.tmux.select_session` | Select a tmux session through an explicit app action. |
| `tool.nvim.open_file` | Open or reveal a file in a registered Neovim instance. |
| `tool.nvim.open_file_in_ibudo` | Open or reveal a Neovim file in an Ibudo file pane. |

Explicit tmux selection and Neovim file actions are tool capabilities, not
directional movement orchestration.

## Key Routing

- Terminal-applicable tool-navigation chords remain unbound by Ibudo and reach the
  terminal byte stream.
- Ibudo shortcuts dispatch `pane.focus_*` only when the user assigns separate chords.
- Once a key reaches Neovim, tmux, or SSH, that program owns its behavior.
- User keymaps may change either shortcut set without coupling the two concerns.

## Palette And File Routing

- The command palette may expose tmux sessions, windows, and panes when trusted tmux
  context is active.
- Palette Neovim file actions use registered editor capabilities.
- Neovim-originated file-pane requests use the local endpoint because they target
  Ibudo-owned UI.
- File requests resolve through registered tool identity and trusted cwd, reuse an
  existing matching pane when possible, and return explicit rejection reasons.

## Diagnostics

Diagnostics cover helper registration, stale or rejected requests, endpoint
availability, context freshness, lifecycle failures, and explicit tool-action
failures. There are no movement, edge, or directional helper diagnostics.

## Consequences

- Native and user-configured Neovim/tmux navigation works without an Ibudo movement
  protocol, locally and remotely.
- Ibudo does not replace or require `smart-splits.nvim`, `vim-tmux-navigator`, or a
  similar plugin.
- The integrations retain only capabilities Ibudo consumes outside movement.
- The local endpoint remains useful without becoming a general-purpose CLI or a
  navigation broker.

## Deferred

- A public, general-purpose Ibudo CLI.
- Global keyboard shortcuts.
- Automatic mutation of the user's tmux or Neovim configuration.
- Cross-process drag/drop into tmux or Neovim.
- Full tmux pane output or control-mode ownership.
