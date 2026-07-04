# Ibudo Terminal Context 03 Design

Date: 2026-07-03

Task: `terminal-context.03: tmux Context And Palette Actions`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The catalog, completion tracker, ADR 27, ADR 28, completed `.02` resolver work,
completed `.04` nvim work, command palette foundation, and local references answer
the product boundary. The remaining choices are technical:

- how Ibudo finds the tmux instance that belongs to a terminal pane;
- how a helper reports missing post-launch tmux identity without becoming a tmux
  control surface;
- how direct tmux queries become a bounded provider snapshot;
- how tmux switch actions reach the command palette without becoming helper edge
  navigation;
- how tmux failures degrade without breaking terminal use.

This design resolves those choices as follows:

- Use direct `tmux` format queries as the authority for tmux state.
- Add a narrow `ibudo-tmux` helper for identity reporting only, mirroring the
  `ibudo.nvim` local-control pattern.
- Treat helper-reported tmux identity as a hint for finding the socket and pane,
  not as the source of session/window/pane truth.
- Extend the existing `.02` tmux provider slot with session, window, pane,
  command, cwd, pid, freshness, and switch capability details.
- Add app-initiated palette actions for selecting tmux session, window, and pane.
- Generate payload-bearing tmux palette rows from the captured resolved context.
- Defer helper installation, edge delegation, helper-originated tmux actions,
  tmux creation actions, public CLI behavior, remote SSH tmux, and mux/backend
  ownership.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `.03` scope,
  dependencies, exit criteria, and `.05` downstream boundary.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed
  `terminal.05`, `command-system.03`, `command-system.05`,
  `terminal-context.02`, and `terminal-context.04` evidence.
- `docs/architecture-decisions/27-terminal-tool-context-and-capabilities.md`.
- `docs/architecture-decisions/28-tool-pane-navigation-and-local-integration-endpoint.md`.
- Completed `.02` and `.04` design and completion docs.
- `docs/specs/2026-06-04-ibudo-command-system-03-design.md` and completion
  evidence.
- `docs/specs/2026-07-02-ibudo-command-system-05-design.md` and completion
  evidence.
- `docs/specs/2026-06-18-ibudo-terminal-05-design.md` and completion evidence.
- `docs/spikes/2026-06-27-ibudo-tmux-substrate-findings.md`.
- Current source around `TmuxTerminalContextProviderSnapshot`,
  `TerminalContextProviderStore`, `TerminalContextResolver`,
  `RuntimeLaunchBootstrap.recordTmuxTerminalContextProvider`,
  `TerminalContextTraceRecorder`, `ActionRootSearchSource`,
  `RootSearchRow`, `CommandPaletteController`, `NvimActionHandlers`, and
  local-control allowlists.
- `Ibudo/tool-integrations/ibudo.nvim` and app-side local-control nvim lifecycle
  handling, because it proves the existing trusted helper pattern for tool
  identity and freshness.
- Local references under
  `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`.

## Reference Lessons

| Reference | Lesson for `.03` |
| --- | --- |
| cmux | tmux formats are the useful source for session/window/pane/cwd/command state, but full mirroring/control-mode architecture is outside this task. |
| Ghostty | tmux control mode is a full protocol state machine; do not copy it into `.03`. Use direct query output only. |
| Macterm | Foreground process inspection can say the outer program is `tmux`, but it must not be treated as active tmux pane cwd or pid. |
| Muxy | App-owned pane metadata is separate from nested tmux state. Keep Ibudo pane identity outside tmux. |
| Zed | Palette candidates should come from focused context and available actions, with unavailable entries mostly absent. |
| Warp | Capability availability and disabled reasons should be explicit, but terminal input remains terminal-owned. |
| T3 Code | Provider unavailable state should be preserved as structured status, not collapsed into generic failure. |

## Decision

Implement `.03` as a narrow tmux identity helper plus local tmux context provider
and app-initiated palette actions:

```text
focused local terminal pane
  -> ibudo-tmux reports bounded tmux identity through local control
  -> TmuxTerminalIdentityHint
  -> timeout-bounded direct tmux format queries
  -> TmuxTerminalContextProviderSnapshot
  -> TerminalContextProviderStore.recordTmuxProvider
  -> TerminalContextResolver uses tmux active pane cwd below nvim and above shell
  -> TmuxRootSearchSource creates payload-bearing switch rows
  -> tool.tmux.select_session/window/pane dispatch through ActionDispatcher
```

The tmux provider is additive. Missing tmux, stale hints, query failures, and
command failures must not affect normal terminal, nvim, SSH, pane, or palette
behavior.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Narrow `ibudo-tmux` identity helper plus direct tmux query provider | Selected | `ibudo.nvim` shows the trusted local-control helper pattern, and current terminal metadata does not provide post-launch `TMUX`/`TMUX_PANE` identity. Ibudo still owns all tmux queries and switch commands. |
| Direct tmux query provider without helper identity | Rejected for `.03` implementation | Safe queries require a pane-scoped socket and client proof. Foreground process, title, prompt text, and launch-time environment are not enough after the user starts tmux. |
| Foreground-process detection as tmux truth | Rejected | It can see an outer `tmux` process but cannot identify the active tmux pane cwd or pid. |
| Full `ibudo-tmux` action helper first | Deferred | `.03` needs identity reporting only. Edge delegation and helper-originated tmux requests remain `.05` work. |
| Hidden tmux backend or control-mode mirror | Rejected | Spike findings show chrome leakage, stale rendering, and protocol ownership risk. |
| Static action descriptors only | Rejected | Current `ActionRootSearchSource` drops required-payload actions; tmux switch rows need payloads derived from captured context. |

## Scope

Included:

- Detect tmux context for focused or last terminal-like local terminal panes.
- Add a bundled, manually loadable `ibudo-tmux` helper that reports only bounded
  tmux identity and freshness through the existing local-control transport.
- Add tmux-owned local-control endpoint intents for helper registration, update,
  heartbeat, and unregister.
- Add bounded tmux identity hints scoped to an Ibudo terminal pane.
- Query local tmux directly with format strings for sessions, windows, panes, and
  active-pane details.
- Extend `TmuxTerminalContextProviderSnapshot` with session, window, pane,
  active state, current command, current path, pane pid, freshness, and switch
  capability details.
- Record tmux provider snapshots through `TerminalContextProviderStore`.
- Preserve `.02` precedence: nvim plugin cwd, tmux active pane cwd, shell cwd,
  requested cwd.
- Add action IDs `tool.tmux.select_session`, `tool.tmux.select_window`, and
  `tool.tmux.select_pane`.
- Add a tmux root-search source that emits payload-bearing rows from captured
  resolved context.
- Execute tmux switch actions through a timeout-bounded command runner.
- Return stable unavailable/failure reasons for missing tmux, stale hints,
  missing server, missing target, unsupported pane kind, timeout, and command
  failure.
- Add bounded diagnostics for detection, query, provider selection, stale state,
  and switch actions.

Excluded:

- `ibudo-tmux` helper installation and helper config mutation.
- Helper-originated tmux switch requests or edge delegation.
- Directional edge navigation across Ibudo, tmux, and nvim.
- Local-control action allowlist entries for tmux helper requests.
- Public `ibudo` CLI commands, completions, packaging, and shell help.
- Creating, renaming, splitting, killing, or moving tmux sessions, windows, or
  panes.
- tmux control-mode rendering, terminal byte replay, scrollback product
  workflows, command replay, process restore, or mux ownership.
- Remote tmux over SSH, remote helper calls, SFTP, or remote file routing.
- Broad command palette UI refactors or action-panel behavior.
- Persisting tmux provider snapshots. Restore rebuilds tmux context from fresh
  runtime evidence.

## Module Boundary

| Area | Responsibility |
| --- | --- |
| `IbudoCore` | Extend tmux provider contracts, tmux target value types, diagnostic codes, and action payload contract types. |
| `IbudoPaneRuntime` | Keep provider store and resolver ownership. Normalize tmux freshness/validity without querying tmux. |
| `IbudoCommands` | Add tmux local-control endpoint payload contracts, tmux action descriptors, payload validation, action handlers, and `TmuxRootSearchSource`. |
| `IbudoTerminalRuntime` | Continue supplying Ibudo pane identity and local-control environment to local terminal panes. Do not expose arbitrary live environment capture. |
| `Ibudo` | Own tmux local-control lifecycle handling, command execution, refresh coordination, provider recording, action handler wiring, palette source wiring, and runtime traces. |
| `IbudoDiagnostics` | Reuse existing trace redaction and bounded attribute policy. |
| `Ibudo/tool-integrations` | Host the manually loadable `ibudo-tmux` helper resource without installing it into user config. |

No new SwiftPM target is required unless implementation shows tmux command
execution makes an existing target incoherent.

## Tmux Identity

Ibudo needs a hint before direct tmux queries can be pane-scoped. The hint is not
authority. It only identifies where to ask tmux.

The hint comes from `ibudo-tmux`, a narrow helper running inside the local
terminal environment. It follows the `ibudo.nvim` trust model: the helper reads
Ibudo's launch-provided `IBUDO_*` variables, reads only bounded tmux identity
values from its own process environment, sends lifecycle requests to the private
local-control socket, and lets the app decide whether the addressed pane is still
valid. The helper must not query tmux for product state, switch targets, create
tmux resources, or dispatch helper-originated tmux actions.

`TmuxTerminalIdentityHint` should carry:

| Field | Meaning |
| --- | --- |
| `workspaceTabID` | Owning workspace tab. |
| `paneContentID` | Owning Ibudo terminal pane. |
| `socketPath` or `socketName` | tmux socket target from bounded tmux environment data. |
| `tmuxPaneID` | tmux pane id such as `%3`, when available. |
| `serverPID` | tmux server pid from the tmux environment, when available. |
| `focusedTerminalProof` | Bounded proof such as the helper's tty, used only for matching `list-clients`. |
| `observedAt` | Time the hint was accepted. |

Rules:

- Accept only bounded `TMUX`, `TMUX_PANE`, and focused-terminal proof values from
  the tmux helper lifecycle payload.
- Require `source.kind = helper`, `source.tool = tmux`, a bounded
  `source.instance_id`, and a fresh local-control address for all tmux-specific
  lifecycle requests.
- Registration and update may replace provider identity for the addressed pane.
  Heartbeat may refresh freshness only for the matching helper instance.
  Unregister removes identity only for the matching helper instance.
- Do not store arbitrary environment variables.
- Do not parse terminal scrollback or prompt text.
- Do not treat foreground process name `tmux` as enough to resolve context.
- A foreground process hint may produce `tmux_identity_unavailable`, but it must
  not select the default tmux server silently.
- SSH terminal panes are `not_applicable` in `.03`.
- The identity hint can become stale; stale hints are skipped by the provider.

The earlier direct-metadata assumption is intentionally replaced here: current
Ghostty metadata and shell integration do not provide a safe post-launch tmux
identity channel, while `ibudo.nvim` already establishes the local-control helper
pattern used for trusted tool context.

## Tmux Helper Lifecycle

Endpoint-owned tmux identity intents:

| Intent | Purpose |
| --- | --- |
| `tool_context.tmux.register` | Register or replace bounded tmux identity for a helper instance. |
| `tool_context.tmux.update` | Update bounded identity after tmux environment or tty proof changes. |
| `tool_context.tmux.heartbeat` | Refresh freshness for the matching helper instance without changing identity. |
| `tool_context.tmux.unregister` | Remove identity for the matching helper instance. |

Registration and update payloads may include only:

| Key | Meaning |
| --- | --- |
| `tmux` | Bounded raw `TMUX` value used to derive socket identity and server pid. |
| `tmux_pane` | Bounded raw `TMUX_PANE` value such as `%3`. |
| `tty` | Bounded focused-terminal proof used only for client matching. |

Rules:

- The helper source must be `source.kind = helper`, `source.tool = tmux`, and a
  bounded non-empty `source.instance_id`.
- Heartbeat and unregister payloads are empty JSON objects when present.
- The endpoint computes freshness from receive time.
- Helper identity alone never supplies `cwdSource = tmux_active_pane`.
- `tool.tmux.*` action IDs are not local-control helper actions.
- Endpoint rejection must not break normal terminal or tmux use.

## Tmux Query Model

Use `Process` with argv arrays, not shell strings. Resolve `tmux` through the
terminal launch environment or a controlled app lookup path, then run commands
off the main actor with a short timeout.

Required query families:

```text
display-message -p -t <pane> -F <active-pane-format>
list-sessions -F <session-format>
list-windows -a -F <window-format>
list-panes -a -F <pane-format>
list-clients -F <client-format>
```

Required data:

| Data | Source |
| --- | --- |
| Session id/name/attached state | `list-sessions` and active pane format. |
| Window id/name/active state | `list-windows` and active pane format. |
| Pane id/active state/current command/current path/pane pid | `list-panes` and active pane format. |
| Client identity for session switching | Fresh, unambiguous `list-clients` row tied to the focused Ibudo terminal. |

Parsing rules:

- Use a delimiter format controlled by Ibudo.
- Reject malformed rows, control characters, oversized fields, and oversized
  result sets.
- Bound session/window/pane lists to the same general provider-detail limit
  family used by `.02`.
- Validate cwd candidates as absolute local paths before they can become
  `cwdSource = tmux_active_pane`.
- Preserve bounded provider details even if no cwd candidate is valid.
- Classify `tmux` missing, no server, no matching pane, timeout, parse failure,
  and command failure with stable diagnostic codes.

The provider should prefer active-pane data from `display-message` for the
focused pane, then use list queries for palette rows and diagnostics.

## Provider Snapshot

Extend `TmuxTerminalContextProviderSnapshot` so `.03` can satisfy diagnostics and
palette actions without provider-specific reads by consumers.

Required fields:

| Field | Meaning |
| --- | --- |
| `status` | Provider status from the `.02` model. |
| `socketIdentity` | Bounded socket path/name detail for diagnostics and action execution. |
| `sessionID` / `sessionName` | Active tmux session. |
| `windowID` / `windowName` | Active tmux window. |
| `activePaneID` | Active tmux pane id. |
| `activePaneCWD` | Active pane current path, if valid. |
| `activePaneCurrentCommand` | Bounded current command name. |
| `activePanePID` | tmux pane pid. |
| `sessions` | Bounded selectable sessions. |
| `windows` | Bounded selectable windows for the active session. |
| `panes` | Bounded selectable panes for the active window or session. |
| `clientID` | Fresh, unambiguous attached client identity tied to the focused Ibudo terminal, present only when session switching is safe. |
| `lastSeenAt` / `staleAfter` | Provider freshness. |
| `toolContext` | Bounded display summary for diagnostics and copy-context output. |
| `capabilities` | Includes report active pane, report running program, and tmux switch capabilities. |
| `unavailableReasons` | Stable reasons for missing, stale, invalid, or failed provider state. |

The resolver remains the precedence owner. `.03` adds provider data, not a new
consumer path.

## Refresh And Freshness

Refresh is opportunistic and bounded:

- Schedule a tmux refresh when a local terminal-like pane becomes focused and has
  a tmux identity hint.
- Refresh before or during command palette open if the captured context has a
  stale or missing tmux provider and a usable identity hint exists.
- Refresh after a successful tmux switch action.
- Remove provider state when its owning Ibudo pane is closed or destroyed.
- Do not run a continuous polling loop in `.03`.

Freshness rules:

- Provider snapshots carry `lastSeenAt` and `staleAfter`.
- Stale tmux providers are skipped for cwd precedence, allowing shell/requested
  fallback.
- Stale snapshots may still show bounded diagnostic information with status
  `stale`.
- Query failure keeps the previous provider only as stale diagnostic context; it
  must not keep supplying `tmux_active_pane` cwd.
- Refresh completion advances provider generation and refreshes open command
  palette results through the existing provider mutation path.

## Palette Actions

Add app-initiated actions:

| Action ID | Payload | Behavior |
| --- | --- | --- |
| `tool.tmux.select_session` | `tmux_session_id`, optional `pane_id` | Switch the focused Ibudo terminal's tmux client/session when the current provider proves the target exists and supplies an explicit client target. |
| `tool.tmux.select_window` | `tmux_window_id`, optional `pane_id` | Select an existing tmux window for the active provider context. |
| `tool.tmux.select_pane` | `tmux_pane_id`, optional `pane_id` | Select an existing tmux pane for the active provider context. |

Rules:

- Descriptors live in `IbudoCommands`, mirroring the `NvimActionHandlers`
  pattern.
- Payload validation rejects empty ids, malformed tmux ids, wrong payload types,
  and stale addressed pane ids.
- Handlers resolve from the captured `ActionContextSnapshot`.
- If `pane_id` is omitted, use the focused or last terminal-like local terminal
  resolved context from the captured action context.
- The requested tmux target must exist in the current provider snapshot before
  command execution.
- `tool.tmux.select_session` additionally requires a fresh, unambiguous tmux
  client identity tied to the focused Ibudo terminal, and must execute with that
  explicit client target.
- If that client identity cannot be proven, do not run session switching; return
  `tmux_client_identity_unavailable`. Window and pane switching remain governed
  by the provider target rules above.
- Selecting an already active target is a successful no-op with a bounded
  diagnostic receipt.
- tmux command execution must not run on the main actor.
- tmux command failure reopens the palette with concise feedback through the
  existing command palette dispatch behavior.

The local-control endpoint is extended only for tmux identity lifecycle. Helper-
originated tmux switch requests and edge delegation belong to `.05`.

## Root Search Source

Static action rows alone are not enough because tmux switch actions require
payloads. Add `TmuxRootSearchSource`.

Rules:

- Source input is the captured `RootSearchContext`.
- The source reads only the captured resolved terminal context.
- It emits rows only when the tmux provider is fresh and available.
- Session rows additionally require the safe client-target proof required by
  `tool.tmux.select_session`; otherwise omit session rows and expose
  `tmux_client_identity_unavailable` through diagnostics and copy-context output.
- Rows use `RootSearchAction.payload` to dispatch concrete action requests.
- Rows include searchable session/window/pane ids and names.
- Rows expose active state in concise subtitles.
- Rows stay absent when tmux is unavailable; low-level diagnostic reasons remain
  available through diagnostics and copy-context output.
- Do not add a visible palette mode, child flow, or UI redesign in `.03`.

`RuntimeLaunchBootstrap.commandPaletteController` should compose the tmux source
beside existing action and snippet sources.

## Diagnostics

Reuse `.02` provider traces and add low-volume tmux-specific events:

```text
terminal.context.tmux.detected
terminal.context.tmux.query_succeeded
terminal.context.tmux.query_failed
terminal.context.tmux.stale
terminal.context.tmux.select_requested
terminal.context.tmux.select_succeeded
terminal.context.tmux.select_failed
```

Trace attributes may include:

- workspace ID
- workspace tab ID
- Ibudo pane content ID
- bounded tmux session/window/pane ids
- provider status
- provider generation
- capability names
- current command name
- pane pid
- whether current path was resolved
- action ID
- control/diagnostic code

Trace attributes must not include:

- terminal buffers
- command output
- full command lines
- raw tmux stdout or stderr
- unbounded paths
- arbitrary environment
- credentials or token-like values

Diagnostic views and copy-context output may expose bounded tmux current path
through the same redaction/truncation policy used for cwd diagnostics. Normal
panels and actions should consume only the resolved snapshot.

## Testing

Use the cheapest reliable layer.

SwiftPM coverage:

- tmux provider contracts encode/decode new fields with stable defaults.
- Provider detail limits bound session/window/pane lists and strings.
- tmux identity hint parsing accepts only bounded `TMUX`, `TMUX_PANE`, and
  focused-terminal proof values.
- tmux format parser extracts session, window, pane, active state, current
  command, current path, and pane pid.
- Parser rejects malformed rows, control characters, oversized rows, invalid
  pids, invalid cwd, and oversized result sets.
- Resolver still chooses nvim over tmux over shell over requested cwd.
- Resolver skips stale/invalid/unavailable tmux and falls back.
- `TmuxRootSearchSource` emits payload-bearing session/window/pane rows from
  captured context.
- tmux action descriptors and payload validation cover valid, malformed,
  missing, and wrong-type payloads.

Component/app-runtime coverage:

- Tmux local-control lifecycle accepts only `source.kind = helper`,
  `source.tool = tmux`, a bounded instance id, a fresh local-control address, and
  a local terminal pane target.
- Register/update records only bounded identity fields; heartbeat refreshes only
  the matching helper instance; unregister removes only the matching helper
  instance.
- Focusing a local terminal pane with a tmux identity hint records a tmux provider
  snapshot.
- Query success updates provider generation and refreshes open command palette
  results.
- Query failure, missing tmux, no server, timeout, and missing target produce
  explicit provider statuses without breaking terminal use.
- `context.current` and action context expose `cwdSource = tmux_active_pane`
  only when no fresh nvim provider is active.
- Fresh nvim context continues to win over fresh tmux context.
- Command palette shows tmux switch rows only for fresh available tmux context.
- `tool.tmux.select_session`, `tool.tmux.select_window`, and
  `tool.tmux.select_pane` call a fake tmux runner with stable target ids and
  refresh provider context after success.
- Failed tmux switch actions return concise palette feedback and bounded traces.
- Local-control tests cover tmux identity lifecycle without adding helper-originated
  tmux switch actions to the local-control action allowlist.

Runtime/manual acceptance:

- Manually load the bundled `ibudo-tmux` helper in a local Ibudo terminal pane
  after starting tmux and verify tmux identity is registered without changing
  normal tmux behavior.
- In a running app, focus a local terminal pane, start tmux, and verify diagnostics
  identify session, window, active pane, current command, current path, and pane
  pid.
- With no nvim provider active, verify resolved cwd source becomes
  `tmux_active_pane`.
- Register nvim inside tmux and verify `nvim_plugin` remains the cwd source while
  nvim is fresh.
- Let nvim become stale and verify cwd falls back to tmux, then shell/requested if
  tmux becomes stale or unavailable.
- Open the command palette and switch tmux session, window, and pane from rows.
- Kill or detach the tmux server and verify the terminal remains usable while tmux
  context degrades explicitly.

Run focused SwiftPM tests first. Use Xcode/component tests only for app-runtime,
palette, and trace paths touched by implementation, through repo `just` recipes
with code coverage disabled.

## Exit Criteria Mapping

| Catalog criterion | Design answer |
| --- | --- |
| Ibudo can identify tmux context for a focused terminal-like pane. | `ibudo-tmux` identity lifecycle plus direct tmux query verification bind tmux state to the focused Ibudo terminal pane. |
| tmux session, window, pane, active state, current command, current path, and pane pid are available in diagnostics. | Extended provider snapshots and diagnostics carry bounded tmux session/window/pane/current-command/current-path/pane-pid details. |
| The resolver can use tmux active pane cwd when no trusted nvim cwd is active. | Provider snapshots populate `activePaneCWD`; `.02` precedence remains nvim, tmux, shell, requested. |
| The command palette can switch tmux session, window, and pane when a tmux context is active. | `TmuxRootSearchSource` emits payload-bearing rows for `tool.tmux.select_session/window/pane`. |
| tmux command failures and missing tmux state degrade explicitly without breaking the terminal pane. | Query/action failures produce stable statuses and diagnostics while terminal input/runtime remains untouched. |

## Completion Evidence

`terminal-context.03` is complete when implementation evidence shows:

```text
Tmux provider contracts include bounded session, window, pane, active-state,
current-command, current-path, and pane-pid fields.
ibudo-tmux can register, update, heartbeat, and unregister bounded tmux identity
for an Ibudo local terminal pane through local control.
Tmux identity hints are scoped to Ibudo local terminal panes, come from bounded
helper payloads, and do not capture arbitrary environment.
Direct tmux query parsing and failure classification are covered by focused tests.
Fresh tmux active-pane cwd participates in resolved context below nvim and above
shell/requested.
Stale, invalid, missing, and failed tmux state degrades to lower-precedence
context without breaking terminal use.
Command palette rows can switch tmux session, window, and pane through
payload-bearing actions.
Tmux actions validate payloads, verify targets against current provider state,
run off the main actor, and refresh provider context after success.
Diagnostics expose bounded tmux context and failure reasons without terminal
buffers, raw command output, arbitrary environment, or credentials.
Focused SwiftPM and relevant component/runtime checks pass.
Manual running-app tmux acceptance remains user-owned unless explicitly confirmed.
The completion tracker links the design, plan, and completion evidence after
implementation closeout.
```
