# Ibudo Navigation Ownership Simplification

**Date:** 2026-08-06
**Status:** Approved; implemented; navigation-specific verification complete
**Scope:** Directional focus movement across Ibudo panes, terminal programs, tmux panes, and Neovim splits

## Summary

Ibudo will stop participating in directional movement inside Neovim and tmux.

Directional movement has two independent owners:

1. Terminal programs own movement within their own environments. Key events intended for Neovim, tmux, or programs reached through SSH pass through the terminal unchanged.
2. Ibudo owns movement between Ibudo panes. The existing `pane.focus_left`, `pane.focus_down`, `pane.focus_up`, and `pane.focus_right` commands remain available under separate user-selected shortcuts and operate only on Ibudo's pane layout.

The `ibudo.nvim` and `ibudo-tmux` integrations will contain no directional movement behavior. They will expose only the non-navigation capabilities Ibudo needs from each tool.

## Problem

Ibudo currently intercepts terminal navigation chords through its workspace-level shortcut bindings. The application then attempts to coordinate movement across Neovim splits, tmux panes, and Ibudo panes itself.

That design duplicates behavior Neovim and tmux already provide, introduces extra movement protocols and state, and prevents a terminal program from receiving a chord when Ibudo consumes it first.

The observed SSH behavior confirms the routing problem: disabling the applicable Ibudo shortcut allowed the program in the SSH pane to receive the same key and move correctly. The missing movement was therefore caused by Ibudo swallowing the key, not by a missing remote movement capability.

## Settled Decisions

### 1. Tool movement belongs to the tools

Neovim, tmux, nested Neovim-in-tmux sessions, and their user-configured plugins or keybindings own all movement within those environments.

Ibudo will not:

- decide whether a tool is at a directional edge;
- ask a tool to move in a direction;
- ask a tool to report whether it moved;
- receive outward-edge delegation from a tool;
- choose a target split or pane within a tool;
- install or require directional bindings in a tool;
- detect, configure, replace, or depend on `smart-splits.nvim` or another navigation plugin.

If a user's tool configuration supports movement across Neovim and tmux, it continues to do so. If it does not, Ibudo does not supply that behavior.

### 2. Terminal navigation keys pass through

Keys assigned to tool movement must reach the active terminal program unchanged, including when that program is:

- a local shell;
- local Neovim;
- local tmux;
- Neovim inside local tmux;
- an SSH client connected to a remote shell;
- remote tmux or Neovim reached through SSH.

There is no special remote-navigation path. The local terminal transports the input and the remote tools handle it normally.

### 3. Ibudo pane movement uses separate shortcuts

The user will assign different shortcuts to Ibudo's directional focus commands. These commands remain part of Ibudo because moving between Ibudo-owned panes is an application concern.

`pane.focus_left`, `pane.focus_down`, `pane.focus_up`, and `pane.focus_right` will:

- ask the Ibudo pane layout to focus its adjacent pane in the requested direction;
- use the layout's native adjacent-pane selection behavior;
- stop after focusing the selected Ibudo pane.

They will not inspect or manipulate the internal selection of a terminal tool.

These are internal app commands. They remain registered for shortcuts, menus,
keymap persistence, and direct application dispatch, but local-control discovery
does not advertise them and helper `action.run` or `action.availability` requests
cannot invoke them. The non-directional `pane.focus` action remains available to
trusted helpers for explicit pane selection.

### 4. Entering a terminal preserves tool state

When an Ibudo focus command selects a terminal pane, Ibudo focuses that terminal pane only. It does not select a tmux pane, choose a Neovim split, or force an edge target.

The active tmux pane and Neovim window remain whatever those tools naturally preserve.

### 5. Integrations expose only required non-navigation capabilities

`ibudo.nvim` may continue to provide capabilities such as editor context and file routing that Ibudo explicitly consumes.

`ibudo-tmux` may continue to provide capabilities such as lifecycle, identity, context publication, hooks, heartbeat, and rebinding where Ibudo explicitly consumes them.

Navigation is not one of those capabilities.

## Ownership Model

| Concern                                        | Owner                               | Ibudo integration responsibility                     |
| ---------------------------------------------- | ----------------------------------- | ---------------------------------------------------- |
| Movement between Neovim splits                 | Neovim and user configuration       | None                                                 |
| Movement between tmux panes                    | tmux and user configuration         | None                                                 |
| Movement between Neovim and tmux               | User-selected tool integration      | None                                                 |
| Movement in tools reached over SSH             | Remote tools and user configuration | None                                                 |
| Movement between Ibudo panes                   | Ibudo pane layout                   | Expose app commands only                             |
| Selection inside a terminal entered from Ibudo | Terminal tool                       | Preserve existing selection                          |
| Neovim context and file routing                | `ibudo.nvim`                        | Provide only required context/file capabilities      |
| tmux lifecycle and identity                    | `ibudo-tmux`                        | Provide only required lifecycle/context capabilities |

## Input Routing

### Tool movement

```text
tool navigation key
  -> Ibudo terminal input
  -> active local program or SSH client
  -> Neovim/tmux/user plugin decides what to do
```

Ibudo does not dispatch a pane command for this input.

### Ibudo pane movement

```text
separate Ibudo focus shortcut
  -> pane.focus_<direction>
  -> Ibudo pane layout selects its adjacent pane
  -> selected Ibudo pane receives focus
```

No Neovim RPC, tmux command, edge query, provider-freshness query, or remote bridge participates in this flow.

## Integration Boundaries

### `ibudo.nvim`

Retain only capabilities needed for Ibudo-to-Neovim integration outside movement, including the existing context and file-routing responsibilities that remain in use.

Remove:

- directional movement functions;
- edge-focusing functions;
- split geometry used only for directional navigation;
- movement-related RPC methods and capability advertisements;
- tmux movement calls made on behalf of Neovim;
- movement-related diagnostics, tests, and documentation.

`ibudo.nvim` will not replace `smart-splits.nvim`. Users may keep, replace, or remove their own navigation plugin independently of Ibudo.

### `ibudo-tmux`

Retain only capabilities needed for tmux lifecycle, identity, and context integration.

Remove:

- directional keybinding installation;
- directional pane-selection requests made for Ibudo navigation;
- edge detection or outward delegation;
- navigation capability advertisements;
- movement-related diagnostics, tests, and documentation.

Normal tmux behavior and user-owned tmux configuration remain outside Ibudo's responsibility.

### Ibudo application

Retain the four generic `pane.focus_*` commands and their shortcut configurability.

Simplify their execution to Ibudo pane-layout movement only. Remove the orchestration that attempts Neovim movement, tmux movement, tool-edge targeting, or target-entry selection before or after moving between Ibudo panes.

The shortcut system must allow the user's tool-navigation keys to remain unbound in terminal-applicable scopes while the separate Ibudo focus shortcuts dispatch the app commands.

### Remote integration

Remote movement requires no Ibudo protocol, transport, helper, capability, or task. SSH already carries terminal input to the remote environment.

Any planned remote integration may still cover non-navigation capabilities that Ibudo actually needs, but directional movement is explicitly outside that scope.

## Expected Removal Scope

Implementation planning must confirm exact consumers before deleting code, but the intended removal includes:

- `ToolPaneNavigationBroker` and its application wiring;
- tool-navigation contracts and diagnostics that have no remaining consumer;
- application-side Neovim navigation adapters;
- application-side tmux navigation and target-entry geometry used only by the broker;
- Neovim `try_move` and `focus_edge` RPC operations and their Lua implementations;
- navigation capability declarations in tool registration;
- remote-navigation request or capability design;
- tests, smoke scripts, and documentation whose only purpose is coordinated movement.

The removal must preserve unrelated features that happen to use the same tool integrations, such as context reporting, file opening, lifecycle management, identity, and explicit non-directional tmux actions.

## Degraded Behavior

There is no Ibudo-specific degraded navigation mode.

If Neovim, tmux, or a navigation plugin is absent or misconfigured, the terminal program handles the key according to its own configuration. Ibudo neither intercepts the key nor attempts a fallback movement.

If no adjacent Ibudo pane exists for a `pane.focus_*` command, the Ibudo layout keeps the current focus according to its existing native behavior. Ibudo does not redirect the command into the focused terminal tool.

## Non-Goals

This work will not:

- modify the user's Neovim or tmux configuration;
- choose or implement a replacement for `smart-splits.nvim`;
- provide a shared chord for both tool movement and Ibudo pane movement;
- support tool-to-Ibudo edge delegation;
- add remote movement transport;
- choose the nearest internal split when entering a terminal;
- change resize, copy mode, file routing, context reporting, palette actions, or other unrelated integration behavior.

## Acceptance Criteria

1. Tool-navigation keys configured for terminal use are delivered unchanged to local terminal programs and SSH sessions.
2. Existing user-configured Neovim/tmux navigation works locally and remotely without Ibudo movement helpers.
3. Separate shortcuts can invoke all four `pane.focus_*` commands.
4. Each `pane.focus_*` command moves only between Ibudo-owned panes using the pane layout's adjacent-pane behavior.
5. `pane.focus_*` performs no Neovim RPC, tmux selection command, tool-edge query, provider-freshness query, or remote-navigation request.
6. Focusing an Ibudo terminal pane does not change the active tmux pane or Neovim split inside it.
7. `ibudo.nvim` advertises and implements no directional movement capability.
8. `ibudo-tmux` installs and advertises no directional movement capability.
9. Required non-navigation Neovim context/file capabilities continue to work.
10. Required non-navigation tmux lifecycle/identity/context capabilities continue to work.
11. Remote integration requirements contain no directional movement capability.
12. Local-control discovery omits all four directional app command IDs, and
    helper action requests for them return `action_not_allowlisted`.

## Documentation Impact

This approved design supersedes existing documents that assign directional movement ownership to Ibudo or its integrations. Historical implementation specifications, plans, completion evidence, and verification records remain as evidence of the earlier design, but are not current navigation guidance.

Those documents must describe the final boundary consistently:

- tools own tool movement;
- Ibudo owns only movement between Ibudo panes;
- the two concerns use separate shortcuts;
- integrations contain no movement protocol.
- directional app commands are distinct from helper-exposed actions.

### Superseded navigation inventory

Supersession is limited to directional movement, edge delegation, target-entry,
and directional helper exposure. Non-navigation context, lifecycle, focus,
file-routing, and explicit tool-action decisions in these documents remain in
force unless another document supersedes them.

- Architecture decisions:
  - `docs/architecture-decisions/28-tool-pane-navigation-and-local-integration-endpoint.md`: the app-owned cross-tool navigation broker, tool movement protocol, edge delegation, and directional helper exposure portions.
  - `docs/architecture-decisions/33-remote-tmux-and-nvim-tool-bridge.md`: only the clauses that assign remote directional movement, edge delegation, or navigation capabilities to the bridge.
- Canonical task records:
  - `docs/specs/2026-06-02-ibudo-task-catalog.md`: the navigation and movement portions of `terminal-context.05` and `terminal-context.06`, including their dependency and acceptance clauses.
  - `docs/specs/2026-06-02-ibudo-task-completion.md`: the `terminal-context.05` completion description and the navigation or movement scope implied by the `terminal-context.06` entry. Historical status and evidence remain records of the earlier work.
- Terminal-context specifications, plans, and completion evidence:
  - `docs/specs/2026-07-03-ibudo-terminal-context-03-design.md`, `docs/plans/2026-07-03-ibudo-terminal-context-03.md`, and `docs/specs/2026-07-03-ibudo-terminal-context-03-completion.md`: only tmux directional navigation or movement-enabling clauses; tmux context and explicit non-directional actions remain current.
  - `docs/specs/2026-07-03-ibudo-terminal-context-04-design.md`, `docs/plans/2026-07-03-ibudo-terminal-context-04.md`, and `docs/specs/2026-07-03-ibudo-terminal-context-04-completion.md`: only Neovim directional navigation, edge, or movement-enabling clauses; trusted context and file routing remain current.
  - `docs/specs/2026-07-05-ibudo-terminal-context-05-design.md`, `docs/plans/2026-07-05-ibudo-terminal-context-05.md`, and `docs/specs/2026-07-05-ibudo-terminal-context-05-completion.md`: the app-owned cross-tool navigation broker, movement routing, edge delegation, target-entry, and directional helper contracts.
- tmux integration follow-up documents:
  - `docs/specs/2026-07-04-ibudo-tmux-plugin-context-design.md`, `docs/plans/2026-07-04-ibudo-tmux-plugin-context.md`, and `docs/specs/2026-07-04-ibudo-tmux-plugin-context-completion.md`: directional keybinding, movement, edge, and navigation-capability portions only.
  - `docs/specs/2026-07-05-ibudo-tmux-auto-bootstrap-design.md`, `docs/plans/2026-07-05-ibudo-tmux-auto-bootstrap.md`, and `docs/specs/2026-07-05-ibudo-tmux-auto-bootstrap-completion.md`: bootstrap requirements whose purpose is installing or enabling directional navigation only.
  - `docs/specs/2026-07-18-ibudo-terminal-context-05-tmux-native-navigation-correction.md` and `docs/plans/2026-07-18-ibudo-terminal-context-05-tmux-native-navigation-correction.md`: native tmux directional movement and broker handoff guidance.
  - `docs/specs/2026-07-15-ibudo-tmux-nvim-restart-rebinding-design.md`, `docs/plans/2026-07-15-ibudo-tmux-nvim-restart-rebinding.md`, and `docs/specs/2026-07-15-ibudo-tmux-nvim-restart-rebinding-completion.md`: only restart/rebinding clauses that restore directional bindings or navigation capabilities; non-navigation lifecycle recovery remains current.
- Helper command exposure:
  - `docs/specs/2026-06-30-ibudo-command-system-04-design.md`: helper focus/navigation and edge-delegation freshness clauses only; unrelated helper authentication, freshness, and command contracts remain current.
  - `docs/specs/2026-07-02-ibudo-command-system-05-design.md`, `docs/plans/2026-07-02-ibudo-command-system-05.md`, and `docs/specs/2026-07-02-ibudo-command-system-05-completion.md`: clauses that discover, allowlist, dispatch, or freshness-check directional `pane.focus_*` helper requests or edge delegation. `pane.focus` and unrelated helper actions remain current.
- Focus-transition integration:
  - `docs/specs/2026-07-06-ibudo-focus-transition-coordinator-design.md`: any ownership description that requires cross-tool directional navigation to pass through `ToolPaneNavigationBroker`; the general focus-transition model remains current.
  - `docs/plans/2026-07-07-ibudo-focus-transition-coordinator-phase-3.md` and `docs/plans/2026-07-07-ibudo-focus-transition-coordinator-phase-7.md`: only tasks, tests, and handoff behavior tied to `ToolPaneNavigationBroker`. Coordinator-owned focus transitions and plain Ibudo adjacent-pane focus remain current.

## Unresolved Questions

None.
