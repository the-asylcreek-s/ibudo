# Ibudo Terminal Context 05 Design

Date: 2026-07-05

Task: `terminal-context.05: Tool Pane Navigation And Helper Integration`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The task catalog, completion tracker, ADRs, completed terminal-context work, and
local reference inspection answer the product direction. The remaining choices
are implementation boundaries and conservative v1 behavior:

- Directional navigation is spatial. At the outermost edge with no target, v1
  stops with an explicit unhandled/degraded result; it does not wrap, split, or
  replay the key.
- `ibudo.nvim` owns Neovim split movement and edge detection, but it does not
  call or know about `ibudo-tmux`.
- `ibudo-tmux` owns the bundled tmux-local capability surface for pane movement
  and edge reporting. The Ibudo broker/runtime owns invocation and routing.
- Ibudo keymaps are the canonical user entrypoint for navigation inside Ibudo.
- Ibudo owns all cross-surface orchestration through a navigation broker.
- Helper keybindings are not part of the default workflow. Helper capability
  commands/RPC documentation is in scope; default helper keybinding snippets are
  out of scope for v1.
- Automatic mutation of user nvim, tmux, shell, Home Manager, TPM, or dotfile
  config is out of scope.
- Resize bindings, copy-mode navigation, `previous` traversal, wrapping, split
  creation, and remote SSH tmux/nvim navigation are deferred.
- Third-party pane-navigation plugins are not dependencies or compatibility
  targets.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md`.
- `docs/specs/2026-06-02-ibudo-task-completion.md`.
- `docs/architecture-decisions/27-terminal-tool-context-and-capabilities.md`.
- `docs/architecture-decisions/28-tool-pane-navigation-and-local-integration-endpoint.md`.
- Completed specs and completion evidence for `command-system.05`,
  `terminal-context.02`, `terminal-context.03`, `terminal-context.04`,
  `panes-layout.04`, `terminal.04`, and `settings-keymaps.05`.
- Current app code around pane actions, local control, terminal context,
  tmux/nvim runtime handling, helper resources, shortcut routing, and tests.
- Local references under `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`.
- User config references:
  `~/.config/nvim/lua/plugins/smart-splits.lua`,
  `~/.config/tmux/tmux.conf`, and locally installed smart-splits sources.

## Reference Lessons

The user config and smart-splits sources are behavioral references only. They
show useful patterns: move within the innermost tool first, compare pane/window
identity before and after movement, report edge state only after a real miss,
treat missing targets as real state, and keep diagnostics bounded.

Ibudo should not copy or depend on smart-splits, vim-tmux-navigator, `@pane-is-vim`,
zellij/wezterm/kitty bridge code, Ghostty split internals, or cmux daemon
machinery. Ibudo-owned helpers should use Ibudo-owned identity and local-control
freshness.

## Decision

Implement `.05` as app-owned navigation actions plus a broker that calls
tool-local capabilities:

```text
Ibudo keymap / menu / palette
  -> pane.focus_left/right/up/down
  -> Ibudo navigation broker
     -> ask active nvim helper to move/focus when nvim is the innermost context
     -> ask bundled tmux integration/runtime to move/focus when tmux is next
     -> existing pane focus operation path for Ibudo panes
     -> optional tmux target selection for tmux-backed terminal targets
     -> optional nvim edge focus for registered nvim targets
     -> explicit unhandled/degraded result when no target exists

nvim helper capability
  <- broker asks ibudo.nvim RPC to try nvim split movement or focus edge
  -> ibudo.nvim returns handled, edge, unavailable, stale, or failed

tmux-local capability
  <- broker asks bundled tmux integration/runtime to try tmux pane movement or select target pane
  -> tmux integration/runtime returns handled, edge, unavailable, stale, or failed
```

Broker invariants:

- The broker owns cross-surface decisions.
- Helpers expose tool-local operations and edge/unhandled results.
- Helpers do not call, source, detect, or depend on each other.
- Helpers do not decide when to move Ibudo focus.

The broker must reuse the existing `pane.focus_left`, `pane.focus_right`,
`pane.focus_up`, and `pane.focus_down` action IDs and dispatcher path. It must
not introduce terminal byte-stream heuristics or private pane mutations around
`ActionDispatcher`, `WorkspaceTabStore`, Bonsplit, or local-control freshness.
When an Ibudo keybinding claims a navigation chord, that key is not passed to
nvim or tmux; this is the expected default for navigation inside Ibudo.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| App-owned actions plus broker-orchestrated helpers | Selected | Gives Ibudo one canonical keymap path, keeps helpers decoupled, centralizes trust/freshness/diagnostics, and satisfies nvim/tmux/Ibudo navigation without third-party plugins. |
| Treat smart-splits/vim-tmux-navigator as compatibility targets | Rejected | Does not match product direction and would couple Ibudo to arbitrary user plugin behavior. |
| App-level terminal key interception after passthrough | Rejected | Contradicts ADR 28. Ibudo-owned navigation is resolved before terminal passthrough; after passthrough, Ibudo should not infer navigation intent from terminal bytes. |
| Broad geometry negotiation or wrap/split behavior | Deferred | The task only needs directional edge movement, not a new pane-placement model. |

## Scope

Included:

- Add a navigation broker for directional pane focus intents.
- Keep existing Ibudo pane focus actions as the public app action surface.
- Make app-side directional focus route through the broker while preserving
  current pane focus behavior when no terminal tool participation is needed.
- Add broker result types for Ibudo focus, tmux target selection, nvim target
  focus, unhandled edge, stale state, unavailable helper, and failed tool action.
- Extend tmux provider/query data only as needed for directional navigation:
  active-window pane geometry and zoom state, bounded and diagnostic-safe.
- Add `ibudo.nvim` RPC/capability support for try-move and focus-edge requests.
- Add nvim RPC support for app-to-nvim edge focusing when Ibudo moves into a
  registered nvim terminal target.
- Add app-side tmux movement support that can try directional tmux pane movement
  through existing tmux identity/query/runtime paths.
- Add app-side broker support for selecting the appropriate pane within the
  active tmux window/session when entering a tmux-backed terminal context.
- Validate broker-to-helper capability calls and any helper-originated requests
  against focused, selected, or recently focused terminal context as appropriate
  for the source action.
- Validation proof fields should include app boot ID, workspace ID, workspace
  tab ID, pane ID, context generation, registered nvim instance identity, tmux
  identity/provider generation, and the current, selected, or recently focused
  pane window as appropriate for the navigation source.
- Add bounded diagnostics for accepted, rejected, unhandled, unavailable, and
  failed navigation requests.
- Update bundled helper README/docs with Ibudo keymap ownership and optional
  advanced helper command guidance if such commands remain useful.
- Add focused SwiftPM, component, and helper smoke coverage.

Excluded:

- Third-party pane-navigation plugin dependency or compatibility targeting.
- Automatic edits to user nvim, tmux, shell, TPM, Home Manager, or dotfile config.
- Global keyboard shortcuts.
- Public general-purpose `ibudo` CLI behavior.
- Helper-originated navigation as a required v1 path.
- A user-facing `navigation.move` action.
- Remote SSH tmux/nvim navigation or remote helper calls.
- Copy-mode navigation.
- Resize, swap, move-pane, split-create, kill-pane, or tmux resource creation.
- `previous` traversal, wrapping, MRU traversal, and arbitrary pane geometry
  negotiation beyond directional edge movement.
- Terminal byte injection, scrollback parsing, process restore, command replay,
  or hidden tmux backend work.
- File routing, line/column routing, file tree/search, Git, Ports, Composer, or
  browser behavior changes.

## Module Boundary

| Area | Responsibility |
| --- | --- |
| `IbudoCore` | Direction, broker result, bounded tmux geometry, nvim try-move/focus-edge, and diagnostic value contracts. |
| `IbudoPaneRuntime` | Pure context/provider state and resolver behavior. It must not own Bonsplit geometry, terminal byte routing, or helper execution. |
| `IbudoCommands` | Existing pane focus action descriptors, payload validation, action availability, and stable error mapping. |
| `IbudoAppShell` | Bonsplit adjacency and visible pane focus behavior. It supplies geometry facts to runtime, not helper logic. |
| `Ibudo` | Runtime navigation broker, tmux command execution, nvim RPC bridge, local-control endpoint handling, provider refresh, and diagnostics. |
| `IbudoDiagnostics` | Bounded trace/event formatting and redaction. |
| `Ibudo/tool-integrations/ibudo.nvim` | Neovim split movement, edge detection, and nvim RPC try-move/focus-edge handling. It must not call `ibudo-tmux` and must not install or expect default keybindings. |
| `Ibudo/tool-integrations/ibudo-tmux` | Bundled tmux-local capability surface: identity/context support, movement/edge reporting hooks where needed, optional plugin scripts, and README setup for context registration. It must not call `ibudo.nvim`, must not route across surfaces, and must not install or expect default keybindings. |

## Navigation Semantics

Supported v1 directions:

```text
left
right
up
down
```

Rules:

- Movement is spatial.
- The broker decides which surface gets the first chance to move.
- The active innermost registered tool gets the first move attempt when the
  broker can prove that tool context.
- A surface participates through a broker call and returns handled, edge,
  unavailable, stale, or failed.
- Ibudo keymaps own navigation chords by default in terminal panes. Claimed
  Ibudo chords do not pass through to nvim or tmux.
- If no target exists at the outer Ibudo edge, navigation is unhandled and state
  remains unchanged.
- Helpers must not call each other.
- Tool or endpoint unavailability must not break normal terminal, tmux, or nvim
  behavior.
- A stale or rejected helper request must not mutate Ibudo focus, tmux state, or
  nvim state.

`previous` is intentionally excluded from v1. It is not spatial and needs a
separate traversal model.

## Ibudo Broker

The broker should become the runtime owner for directional focus decisions while
the existing action IDs stay stable:

```text
pane.focus_left
pane.focus_right
pane.focus_up
pane.focus_down
```

Broker behavior:

1. Resolve the action context through existing action/local-control paths.
2. Resolve the source pane and direction.
3. If the current or targeted terminal context contains a fresh registered nvim
   instance, ask `ibudo.nvim` RPC to try split movement first.
4. If nvim reports edge, unavailable, or not applicable, and the terminal
   context contains fresh tmux identity, try tmux pane movement next.
5. If tmux reports edge, unavailable, or not applicable, and an adjacent Ibudo
   pane exists, focus it through the existing pane focus
   operation path.
6. If the target Ibudo pane is a local terminal with a fresh tmux context, route
   into the tmux target edge when enough bounded geometry is available.
7. If the target Ibudo pane is a local terminal with a fresh registered nvim
   context, focus the target terminal and ask `ibudo.nvim` to focus the entering
   edge split.
8. If no adjacent Ibudo pane exists, return unhandled rather than wrapping,
   splitting, or mutating another surface.

The broker must not bypass `ActionDispatcher`, pane operation tracing, Bonsplit
surface operations, local-control target resolution, or confirmation policy.

## Tmux Navigation

Tmux participates as a broker-called tmux-local capability. The default user
path is an Ibudo keybinding, not a tmux keybinding.

When this spec says bundled `ibudo-tmux` implements tmux pane movement, it means
the bundled tmux integration provides or backs the tmux-local movement and edge
reporting capability. The broker owns orchestration, and app-owned tmux runtime
paths may execute the actual `select-pane` commands.

Broker-to-tmux behavior:

1. Capture the active tmux pane ID.
2. Run the appropriate tmux `select-pane` direction command through argv, not a
   shell string.
3. Capture the active pane ID again.
4. If the pane changed, report handled and sync context.
5. If the pane did not change, report edge so the broker can try the next
   surface.

Zoom handling:

- Do not unzoom or force tmux layout changes.
- Compare active pane identity before and after native tmux movement.
- If zoom or tmux state prevents internal movement, report the unchanged pane as
  an edge to the broker.

Provider extension:

- Add bounded active-window pane geometry needed for app-side directional entry:
  pane id, window id, left, top, width, height, active state, and zoom state.
- Keep existing direct tmux query ownership in the app.
- Do not persist tmux geometry snapshots.

## Nvim Navigation

Nvim participates as a broker-called capability. The default user path is an
Ibudo keybinding, not a nvim keybinding.

Broker-to-nvim behavior:

1. Call the registered nvim RPC for a try-move request.
2. The plugin captures the current nvim window ID.
3. The plugin runs native split movement for the requested direction.
4. The plugin captures the current window ID again.
5. If the window changed, the plugin updates provider context and reports
   handled.
6. If the window did not change, the plugin reports edge so the broker can try
   the next surface.

App-to-nvim entry:

- Extend registered nvim RPC with a focus-edge request.
- When the broker moves into a terminal pane with a fresh registered nvim
  context, focus the terminal and ask the plugin to focus the split on the edge
  nearest the incoming direction.
- The plugin should choose the edge split using nvim window layout state, not
  terminal bytes.
- RPC failure must not undo the Ibudo pane focus change.

Nested nvim-in-tmux:

- The broker sees fresh nvim and tmux context for the same terminal pane.
- The broker asks `ibudo.nvim` to try nvim split movement first.
- If nvim reports edge, the broker asks tmux to try tmux pane movement.
- If tmux reports edge, the broker tries adjacent Ibudo pane focus.
- Neither helper calls, sources, detects, or depends on the other helper.

## Local Control

No new user-facing `navigation.move` action is added for v1. The visible action
surface remains:

```text
pane.focus_left
pane.focus_right
pane.focus_up
pane.focus_down
```

Rules:

- Existing `pane.focus_*` app actions remain the stable app action surface and
  route through the broker.
- Local-control `action.run` for `pane.focus_*` can still be used by future or
  debug helper-originated paths, but it is not required for the default v1
  workflow.
- If a helper-originated navigation intent is added later, it must be a
  broker-owned local-control intent with origin-pane freshness, not a helper
  call to another helper.
- Do not add arbitrary helper action allowlist entries for `tool.tmux.*` or
  `tool.nvim.*` navigation. Broker use of existing runtime actions remains
  app-initiated and must keep explicit target, source, and freshness rules.

## Keybinding And Setup Documentation

The bundled helpers must not mutate user config. Documentation should make the
default ownership explicit:

- Ibudo keymaps are the expected way to navigate across nvim, tmux, and Ibudo
  panes while inside Ibudo.
- When Ibudo binds a chord in terminal context, nvim/tmux will not receive that
  chord.
- Users who want raw terminal/nvim/tmux handling for those chords can unbind or
  remap the Ibudo `pane.focus_*` actions.
- Copy-mode bindings are not enabled by v1.

## Diagnostics

Add bounded diagnostics without raw terminal buffers, raw command output,
unbounded environment, file contents, selected text, or credentials.

Required diagnostic cases:

- `navigation.handled.ibudo_pane`
- `navigation.handled.tmux_pane`
- `navigation.handled.nvim_split`
- `navigation.unhandled.outer_edge`
- `navigation.unhandled.surface_edge`
- `navigation.rejected.stale_request`
- `navigation.rejected.source_mismatch`
- `navigation.unavailable.helper`
- `navigation.unavailable.endpoint`
- `navigation.failed.tmux_command`
- `navigation.failed.nvim_rpc`

Diagnostics should include bounded direction, source tool, workspace/tab/pane
handles, and provider status. They should not expose full local paths except
through existing redacted terminal-context diagnostics.

## Acceptance

The implementation is accepted when these behaviors are verified:

- Ibudo `pane.focus_left/right/up/down` still focuses adjacent Ibudo panes
  through the existing dispatcher and pane operation path.
- At an Ibudo outer edge, directional focus returns an explicit unhandled result
  and does not wrap, split, or mutate unrelated state.
- `ibudo.nvim` moves between nvim splits when a split exists in the requested
  direction, via broker-to-nvim RPC.
- At a nvim split edge outside tmux, the broker focuses the adjacent Ibudo pane
  when one exists.
- At a nvim split edge inside tmux, the broker asks tmux to move panes when
  possible before Ibudo focus changes are requested.
- The bundled tmux integration/runtime path moves between tmux panes when a
  tmux pane exists in the requested direction, via broker-to-tmux execution.
- At a tmux pane edge, the broker focuses the adjacent Ibudo pane when one
  exists.
- `ibudo.nvim` and `ibudo-tmux` do not call, source, detect, or require each
  other for navigation.
- Ibudo can focus into a tmux-backed terminal target and select the appropriate
  tmux edge pane when provider geometry is fresh and sufficient.
- Ibudo can focus into a registered nvim target and ask nvim to focus the
  incoming edge split.
- Stale, unavailable, or degraded nvim/tmux/local-control state is visible in
  diagnostics and does not break normal terminal, nvim, or tmux use.

## Verification Plan

Expected focused verification:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNvimTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
sh -n Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh
ruby -c Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux
scripts/ibudo-tmux-smoke.sh
nvim --headless -u NONE -i NONE -n -S scripts/ibudo-nvim-smoke.lua +qa
git diff --check
```

Adjust exact Xcode selectors during planning to match the final test ownership.
Use the shared DerivedData and existing `just` recipes for Xcode checks.

Manual running-app acceptance remains user-owned:

- Load bundled `ibudo.nvim` and `ibudo-tmux` in a local Ibudo terminal.
- Verify navigation across nvim splits, tmux panes, and Ibudo panes in all four
  directions.
- Verify endpoint unavailable, stale helper, and no-adjacent-target behavior.
