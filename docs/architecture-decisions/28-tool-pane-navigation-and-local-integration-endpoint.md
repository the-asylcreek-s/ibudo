# Tool Pane Navigation And Local Integration Endpoint

Status: agreed.

This ADR extends `12-keymaps-and-shortcut-routing-architecture.md`, `25-leader-key-shortcut-sequences.md`, and the terminal tool-context direction in ADR 27.

Decision:

- Ibudo will support directional navigation across Ibudo panes, tmux panes, and nvim splits through explicit helper integrations.
- The same physical navigation intent may move within nvim, within tmux, or across an Ibudo pane boundary depending on the focused surface and edge state.
- Focus delegation is a runtime action, not a terminal byte-stream heuristic.
- Ibudo app key routing still owns app shortcuts before terminal passthrough.
- Once a key is passed into a terminal application, the focused tool is responsible for delegating outward when it reaches an edge.
- tmux and nvim helpers call a local Ibudo integration endpoint to request app focus changes.
- The local integration endpoint is a narrow callable entrypoint, not the full user-facing Ibudo CLI.
- Full Ibudo CLI shipping is not a prerequisite for tmux/nvim context and navigation work.
- The endpoint may later be surfaced through `ibudo`, but the dependency is the endpoint contract, not broad CLI command coverage.

Navigation model:

```text
nvim split
  -> nvim helper handles intra-editor movement
  -> at editor edge, helper delegates outward
  -> tmux helper may select a neighboring tmux pane
  -> at tmux edge, helper delegates to Ibudo
  -> Ibudo navigation broker focuses an adjacent Ibudo pane

Ibudo pane
  -> Ibudo key router handles app pane movement
  -> if target is a terminal running tmux, Ibudo may ask tmux to select the correct pane/window/session
  -> if target is active nvim, nvim remains the editor capability inside that terminal context
```

Direction intents:

| Intent | Meaning |
| --- | --- |
| `left` | Move focus to the nearest eligible surface to the left. |
| `right` | Move focus to the nearest eligible surface to the right. |
| `up` | Move focus to the nearest eligible surface above. |
| `down` | Move focus to the nearest eligible surface below. |
| `previous` | Move to the previous pane/split when the active tool supports that concept. |

Helper responsibilities:

| Helper | Responsibilities |
| --- | --- |
| `ibudo.nvim` | Detect nvim split edge state, move within nvim, delegate outward, register trusted editor context, and expose editor actions. |
| `ibudo-tmux` | Detect tmux pane edge state, move within tmux, delegate outward, expose tmux navigation/actions, and publish tmux context changes where needed. |
| Local endpoint | Accept trusted helper requests, authorize them, translate them to Ibudo actions, and return handled/unhandled results. |
| Ibudo navigation broker | Resolve adjacent Ibudo panes, decide whether an app focus move or tool move is appropriate, and dispatch the final action. |

Endpoint shape:

```text
ibudo focus --direction left --source nvim --tmux-pane %3 --nvim-instance <id>
ibudo focus --direction right --source tmux --tmux-pane %7
ibudo tool-context register --source nvim --instance <id>
ibudo file open --source nvim --nvim-instance <id> --path <absolute-path> --target file-pane
```

These commands describe the contract shape. The implementation may use a private helper binary, XPC, Unix socket, or a future `ibudo` CLI wrapper.

Endpoint rules:

- Requests must identify their source tool.
- Requests from nvim should carry the registered nvim instance identity.
- Requests from tmux should carry tmux socket/session/window/pane identity where available.
- The endpoint validates that the source still matches the focused or recently focused terminal context.
- Stale requests are ignored and recorded in diagnostics.
- Failed or unavailable endpoint calls must not break normal tmux or nvim navigation.
- Helpers should fall back to native behavior when Ibudo is not running or declines the request.

Key routing rules:

- Ibudo should not try to intercept keys after they have been delivered to nvim or tmux.
- nvim mappings call `ibudo.nvim` behavior first for editor movement.
- tmux bindings call `ibudo-tmux` behavior first for tmux movement.
- Ibudo keymap bindings call the navigation broker directly when an Ibudo pane owns focus.
- Terminal passthrough remains the fallback for unclaimed keys.
- User keymaps can disable or remap Ibudo app bindings without changing tmux/nvim helper bindings.

Action model:

| Action ID | Behavior |
| --- | --- |
| `pane.focus_left` | Move focus left inside Ibudo or delegate into a focused tool context. |
| `pane.focus_right` | Move focus right inside Ibudo or delegate into a focused tool context. |
| `pane.focus_up` | Move focus up inside Ibudo or delegate into a focused tool context. |
| `pane.focus_down` | Move focus down inside Ibudo or delegate into a focused tool context. |
| `tool.tmux.select_pane` | Select a tmux pane when the target terminal context is tmux-backed. |
| `tool.tmux.select_window` | Select a tmux window when exposed through the palette or navigation broker. |
| `tool.tmux.select_session` | Switch tmux session when exposed through the palette or navigation broker. |
| `tool.nvim.open_file` | Open or reveal a file in the registered active nvim instance. |
| `tool.nvim.open_file_in_ibudo` | Open or reveal a file from the registered nvim instance in an Ibudo file pane. |

Palette integration:

- The command palette may expose tmux sessions, windows, and panes as actions when a trusted tmux context is active.
- Palette tmux actions are app-initiated and do not need the local endpoint.
- Palette nvim file-opening actions use the registered nvim capability and do not depend on key delegation.
- nvim-initiated file-pane actions use the local endpoint because the request starts inside nvim and targets Ibudo-owned UI.
- Creation actions such as new tmux session, window, pane, or nvim split are allowed only after the read/navigation model is stable.

File-pane requests from nvim:

- `ibudo.nvim` may request that Ibudo open the current buffer, a selected path, or an explicit path in an Ibudo file pane.
- Ibudo resolves the request through the registered nvim instance and its trusted cwd.
- If an Ibudo file pane already shows the target file, Ibudo focuses that pane instead of creating a duplicate.
- If no matching pane exists, Ibudo opens a file pane using the normal app-owned file preview path.
- The file pane remains read-only unless a separate editing decision changes file-pane behavior.
- Rejected requests return an explicit reason so `ibudo.nvim` can fall back or notify without corrupting editor state.

Diagnostics:

| Event | Level |
| --- | --- |
| Helper registered | debug |
| Helper request accepted | debug |
| Helper request rejected as stale | normal |
| Local endpoint unavailable | debug |
| Tool edge delegation unhandled | debug |
| Tool action failed | normal |

Consequences:

- Seamless navigation requires installed helpers for the tools that consume the keys.
- Read-only tmux awareness can exist before the helper is installed.
- Read-only nvim awareness should remain plugin-first because the plugin establishes trust.
- The local endpoint becomes a small shared contract between Ibudo, `ibudo.nvim`, and `ibudo-tmux`.
- This work should not wait for a broad CLI milestone, but it does require a stable local-app control entrypoint.
- The keymap system stays app-owned while terminal tools remain responsible for their own in-tool bindings.

Deferred:

- A public, general-purpose Ibudo CLI.
- Global keyboard shortcuts.
- Automatic mutation of the user's tmux or nvim config.
- Cross-process drag/drop into tmux or nvim.
- Remote tmux/nvim navigation over SSH helper sessions.
- Complex pane geometry negotiation beyond directional edge movement.
