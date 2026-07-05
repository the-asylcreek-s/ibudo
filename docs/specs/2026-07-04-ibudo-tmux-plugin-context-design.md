# Ibudo Tmux Plugin Context Design

Date: 2026-07-04

Task: proposed follow-up to `terminal-context.03`

## Brainstorm Result

`terminal-context.03` proved the app-side tmux provider, direct tmux queries,
palette actions, and manual `ibudo-tmux` identity helper. The remaining product
gap is that a user must manually run the helper/update script, and cwd-sensitive
actions can observe stale tmux context when the active tmux pane changes cwd
without a tmux focus event.

This design makes `ibudo-tmux` a real tmux plugin and adds an app-side
just-in-time tmux refresh before cwd-sensitive context reads.

## Inputs Reviewed

- `docs/specs/2026-07-03-ibudo-terminal-context-03-design.md`.
- `docs/specs/2026-07-03-ibudo-terminal-context-03-completion.md`.
- `docs/specs/2026-07-03-ibudo-terminal-context-04-completion.md`.
- `docs/specs/2026-06-02-ibudo-task-catalog.md`.
- ADR 27: `docs/architecture-decisions/27-terminal-tool-context-and-capabilities.md`.
- ADR 28: `docs/architecture-decisions/28-tool-pane-navigation-and-local-integration-endpoint.md`.
- Current `Ibudo/tool-integrations/ibudo-tmux/ibudo-tmux`.
- Current `Ibudo/tool-integrations/ibudo.nvim`.
- Local `tmux 3.7b` man page for `source-file`, `run-shell`, hooks, formats,
  `focus-events`, `update-environment`, and `pane_current_path`.
- Subagent tmux plugin research covering tmux-native hooks, TPM convention, and
  mature plugin entrypoint shapes.

## Decision

Add a tmux-native plugin entrypoint:

```text
Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
```

The plugin installs tmux hooks and delegates lifecycle sync to scripts under the
same integration folder. The existing Ruby helper behavior becomes a helper
client, not the plugin entrypoint.

The app remains the authority for tmux state. The plugin publishes bounded
identity and freshness; Ibudo still queries tmux directly for sessions, windows,
panes, active pane, current command, `pane_current_path`, and pane pid.

For context-aware actions, Ibudo must refresh the relevant tmux provider
immediately before reading cwd when a usable tmux identity exists. Hooks are
not enough because `cd` inside a tmux pane does not necessarily fire a tmux
selection hook.

## Scope

Included:

- Add a real tmux plugin entrypoint compatible with direct `run-shell -b` loading
  and TPM's root `*.tmux` convention.
- Refactor `ibudo-tmux` helper invocation so hooks can pass explicit tmux format
  facts instead of relying only on process environment.
- Install idempotent plugin-owned tmux hooks without clearing user hooks.
- Import or capture Ibudo local-control identity needed to address the owning
  Ibudo terminal pane.
- Maintain bounded per-client identity state inside tmux runtime options where
  needed.
- Sync tmux identity on attach, active-client, session/window/pane selection,
  and detach/close events.
- Keep heartbeat as a fallback for missed hooks and stale identity cleanup.
- Add app-side just-in-time tmux refresh before cwd-sensitive context reads.
- Ensure "Open Local File Preview" uses the focused or last terminal-like tmux
  pane cwd when tmux is the active context provider.
- Preserve `.02` cwd precedence: nvim, tmux, shell, requested cwd.
- Add smoke coverage for plugin loading, hook installation, lifecycle sync, and
  no-endpoint no-op behavior.

Excluded:

- Directional edge navigation across tmux, nvim, and Ibudo panes. That remains
  `terminal-context.05`.
- Helper-originated `tool.tmux.*` action dispatch.
- Creating, splitting, killing, moving, or renaming tmux sessions, windows, or
  panes.
- tmux control-mode rendering, hidden tmux backend work, terminal byte replay,
  scrollback product workflows, or mux ownership.
- Remote tmux over SSH.
- Automatic mutation of `~/.tmux.conf`, Home Manager, Nix, TPM config, or user
  shell config.
- Status line mutation, `status-right` polling, or injected `#(...)` timers.
- Broad command dispatcher redesign.

## Plugin Loading

Supported load paths:

```tmux
run-shell -b '/path/to/ibudo-tmux/ibudo.tmux'
```

TPM-compatible shape:

```tmux
set -g @plugin 'ibudo/ibudo-tmux'
run '~/.tmux/plugins/tpm/tpm'
```

The bundled app resource remains under `Ibudo/tool-integrations`. The app may
show the resolved plugin path or copyable load snippet, but it must not edit the
user's config.

Plugin options:

| Option | Default | Meaning |
| --- | --- | --- |
| `@ibudo-tmux-enabled` | `on` | Enables hook sync and heartbeat. |
| `@ibudo-tmux-heartbeat-seconds` | `10` | Fallback heartbeat interval. |
| `@ibudo-tmux-hook-index-base` | `7700` | Plugin-owned hook array range. |
| `@ibudo-tmux-helper` | plugin-local helper path | Override helper command. |

The entrypoint must be idempotent. Loading it twice must not duplicate hooks or
heartbeat loops.

## Supported Tmux Surface

`ibudo.tmux` must run a startup gate before installing hooks, starting
heartbeat, or syncing identity. The implementation must declare the minimum
supported tmux surface from an actual probe, not from an assumed version string.

The gate must verify:

- Required hooks can be installed with plugin-owned indexed entries:
  `client-attached`, `client-active`, `client-session-changed`,
  `client-detached`, `session-window-changed`, `session-closed`,
  `window-unlinked`, `window-pane-changed`, `pane-exited`, and `pane-died`.
- Required tmux formats are available for helper payloads:
  `#{socket_path}`, `#{pid}`, `#{client_name}` or `#{hook_client}`,
  `#{client_tty}`, `#{session_id}`, `#{window_id}`, `#{pane_id}`, and
  `#{pane_tty}`.
- Required commands are available for the plugin shape: `run-shell -b`,
  delayed `run-shell -b -d`, indexed `set-hook`, `show-hooks`, and
  `display-message -p`.

If the tmux surface is unsupported or the plugin cannot run the probe, the
plugin must exit successfully without installing hooks, starting heartbeat, or
syncing identity. It must record a bounded diagnostic in tmux runtime state, for
example `@ibudo-tmux-diagnostic=unsupported-tmux-surface`, without raw command
output or unbounded environment data. Supported local evidence comes from
`tmux 3.7b`; the final minimum should be set by the implementation's probe
results.

## File Layout

```text
Ibudo/tool-integrations/ibudo-tmux/
  ibudo.tmux
  README.md
  bin/
    ibudo-tmux
  scripts/
    sync.sh
    heartbeat.sh
    unregister.sh
```

Compatibility:

- Keep the existing `Ibudo/tool-integrations/ibudo-tmux/ibudo-tmux` path as a
  wrapper or compatibility entrypoint during the transition.
- The canonical helper should accept explicit arguments for tmux facts and fall
  back to environment values only when arguments are absent.

## Hook Model

Use tmux hooks for identity and focus changes:

| Hook | Plugin behavior |
| --- | --- |
| `client-attached` | Capture/import Ibudo identity for the attached client and sync active pane. |
| `client-active` | Sync active client and active pane. |
| `client-session-changed` | Sync client session and active pane. |
| `session-window-changed` | Sync active window and pane. |
| `window-pane-changed` | Sync active pane. |
| `pane-exited` / `pane-died` | Refresh or degrade provider state for affected pane. |
| `window-unlinked` / `session-closed` | Refresh or unregister stale provider state. |
| `client-detached` | Unregister the matching client mapping and helper instance. |

Do not use `pane-focus-in` or `pane-focus-out` as primary signals. They depend
on `focus-events`, and enabling `focus-events` has client behavior implications.

Hook installation rules:

- Run the supported-surface gate before writing hook entries.
- On unsupported or unprobeable tmux surfaces, no-op with the bounded
  diagnostic instead of partially installing hooks.
- Never call unindexed `set-hook -g <hook> <command>` because that clears the
  hook array.
- Use plugin-owned indexed hook entries or append behavior that preserves
  existing hooks.
- Record enough plugin-owned runtime state to make reload idempotent.
- Every hook command must run in the background and must no-op when
  `@ibudo-tmux-enabled` is off.

## Identity Model

The plugin must publish identity, not product state.

Required bounded facts sent to the helper:

| Fact | Source |
| --- | --- |
| Ibudo socket path | `IBUDO_SOCKET_PATH` imported from the attached Ibudo client environment or plugin state. |
| App boot id | `IBUDO_APP_BOOT_ID`. |
| Workspace id | `IBUDO_WORKSPACE_ID`. |
| Workspace tab id | `IBUDO_WORKSPACE_TAB_ID`. |
| Ibudo pane id | `IBUDO_PANE_ID`. |
| tmux socket path | `#{socket_path}`. |
| tmux server pid | `#{pid}`. |
| tmux client name | `#{client_name}` or `#{hook_client}`. |
| tmux client tty | `#{client_tty}`. |
| tmux session id | `#{session_id}`. |
| tmux window id | `#{window_id}`. |
| tmux active pane id | `#{pane_id}`. |
| tmux active pane tty | `#{pane_tty}`. |

Rules:

- `IBUDO_*` identity must be seeded by plugin-owned bootstrap logic because
  tmux does not import custom variables through the default `update-environment`
  list.
- `ibudo.tmux` must provide a narrow bootstrap command for tmux clients whose
  launching shell already has the Ibudo terminal environment:

```sh
/path/to/ibudo-tmux/ibudo.tmux bootstrap
```

- The bootstrap command must read `IBUDO_SOCKET_PATH`, `IBUDO_APP_BOOT_ID`,
  `IBUDO_WORKSPACE_ID`, `IBUDO_WORKSPACE_TAB_ID`, and `IBUDO_PANE_ID` from the
  calling Ibudo terminal environment, derive a bounded client proof from the
  current tmux client, store those facts in per-client tmux user options keyed
  by that proof, and trigger an immediate sync for the mapped client.
- Attach-existing tmux servers are supported only after explicit bootstrap
  seeds per-client tmux user options from an Ibudo shell. Optional
  `update-environment` configuration may import bounded `IBUDO_*` variables
  into the shell/client environment before bootstrap reads them, but it is not a
  supported identity path by itself. Without bootstrap-seeded per-client
  options, attach-existing must no-op for identity sync.
- The per-client tmux user options seeded by bootstrap are the authoritative
  tmux-side mapping from tmux client to Ibudo pane.
- Loading the plugin alone may install hooks and heartbeat state but must no-op
  for identity sync until bootstrap has seeded the per-client mapping.
- The bootstrap path may document optional `set -g update-environment[...]`
  guidance or global tmux environment helpers for users who want discovery
  convenience on future attaches, but the plugin must not mutate user config
  files and must not treat global tmux environment as authoritative identity.
- The app validates that the addressed Ibudo pane is still a local terminal pane.
- The app validates tmux identity against current tmux query results before it
  trusts session rows or cwd.
- The plugin must store per-client Ibudo identity in bounded tmux user options
  keyed by a hashed client tty, client name, or equivalent bounded client proof.
- Global tmux environment and `update-environment` alone are not authoritative
  and must never be enough for multi-client correctness.
- If the plugin cannot find Ibudo identity for a client, it must no-op.
- If multiple clients share one tmux server, sync must affect only the client
  whose bounded identity maps to the addressed Ibudo pane.

## Cwd Refresh Model

Hooks refresh identity and active pane selection. They do not guarantee cwd
freshness because shell cwd changes inside a pane are not tmux selection events.

Add a runtime-owned preflight:

```text
prepareContextForCwdSensitiveAction()
  -> find focused terminal-like pane, else last terminal-like pane
  -> if it has usable tmux identity, run bounded tmux refresh now
  -> rebuild ActionContextSnapshot
  -> return fresh context to the action or panel
```

Use this preflight for:

- Open Local File Preview chooser initial directory.
- File tree or preview actions that need a local cwd root.
- Command palette open when tmux context rows or cwd-dependent rows are shown.
- Local-control `context.current` when the request targets a terminal-like pane
  and a usable tmux identity exists.
- Diagnostics or Copy Action Context when the user asks for current context.

Do not make every `currentActionContext()` call block on tmux. The normal context
read may keep the existing background refresh behavior. Only cwd-sensitive entry
points should await the bounded preflight.

Timeout and degradation rules:

- Use a short timeout matching the existing tmux command runner policy.
- On timeout or tmux failure, return the best available lower-precedence context.
- Do not block terminal input, pane focus, or app layout mutation on tmux.
- Record the degraded provider state with a stable diagnostic code.

## File Preview Behavior

When "Open Local File Preview" is invoked:

```text
focused Ibudo file preview or panel
  -> use last terminal-like pane
  -> run tmux cwd preflight if tmux identity is usable
  -> choose initial directory from resolved local cwd
  -> open/focus selected preview pane through existing file_preview.open path
```

Expected outcomes:

- If nvim context is fresh, nvim cwd wins.
- Else if tmux context is fresh, active tmux pane cwd wins.
- Else shell cwd wins.
- Else requested/default cwd wins.
- Focused file-preview panes keep using the last terminal-like pane for cwd.
- Existing file preview capture semantics do not retarget an already opened
  preview pane after focus changes.

## Heartbeat

Heartbeat is a recovery path, not the primary context mechanism.

Implementation shape:

```tmux
run-shell -b -d 10 '/path/to/ibudo-tmux/scripts/heartbeat.sh'
```

Rules:

- The heartbeat script self-reschedules only while `@ibudo-tmux-enabled` is on.
- It sends heartbeat for mapped Ibudo clients only.
- It may request a lightweight sync when identity is stale.
- It must stop after repeated endpoint-unavailable results until a hook fires
  again or the plugin is reloaded.
- It must not mutate status line options.

## Module Boundaries

| Area | Responsibility |
| --- | --- |
| `Ibudo/tool-integrations/ibudo-tmux` | Plugin entrypoint, hook scripts, helper wrapper, smoke docs. |
| `IbudoCommands/LocalControl` | Accept any new bounded tmux identity payload fields. Keep `tool.tmux.*` unavailable to helpers. |
| `IbudoCore` | Extend tmux identity/proof contracts only if existing fields are insufficient. |
| `IbudoPaneRuntime` | Preserve resolver precedence and provider freshness normalization. |
| `Ibudo` runtime | Own just-in-time tmux refresh, context preflight, provider recording, diagnostics, and action wiring. |
| `IbudoCommands/FilePreview` | Keep payload validation and preview action semantics; avoid tmux-specific logic here unless required by existing abstractions. |
| `project.yml` | Keep `tool-integrations` bundled as resources and excluded from Swift compilation. |

## Verification

Focused automated checks:

```sh
ruby -c Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux
scripts/ibudo-tmux-smoke.sh
tmux -V
tmux -L ibudo-plugin-smoke -f /dev/null new-session -d
tmux -L ibudo-plugin-smoke run-shell -b "$PWD/Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux"
tmux -L ibudo-plugin-smoke show-hooks -g
tmux -L ibudo-plugin-smoke show-hooks -gw
tmux -L ibudo-plugin-smoke show-hooks -g | rg "client-attached|client-active|client-session-changed|client-detached|session-window-changed|session-closed|window-unlinked"
tmux -L ibudo-plugin-smoke show-hooks -gw | rg "window-pane-changed|pane-exited|pane-died"
tmux -L ibudo-plugin-smoke kill-server
swift test --filter IbudoCommandsSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests
git diff --check
```

Manual running-app acceptance remains user-owned unless explicitly requested:

- Start Ibudo, open a terminal pane, start tmux or attach to a tmux server, run
  the explicit bootstrap path to seed per-client `IBUDO_*` identity, and load
  the plugin.
- Change tmux panes/windows and confirm Ibudo diagnostics follow the active tmux
  pane without manually running the update script.
- `cd` inside the active tmux pane, invoke Open Local File Preview, and confirm
  the chooser starts in the active tmux pane cwd.
- Focus a file preview pane, invoke cwd-sensitive actions, and confirm they use
  the last terminal-like tmux context.
- Detach or kill tmux and confirm Ibudo degrades to shell/requested cwd without
  breaking terminal usage.

## Risks

| Risk | Mitigation |
| --- | --- |
| tmux hooks run outside the shell process that has Ibudo env. | Seed `IBUDO_*` through the explicit `ibudo.tmux bootstrap` command into bounded per-client user options, document optional `update-environment` or global environment guidance only for convenience, and no-op when per-client identity is absent. |
| Multiple clients share one tmux server. | Key plugin state by client proof and require app-side validation before trusting provider details. |
| Hook installation overwrites user hooks. | Use plugin-owned indexes or append behavior; never set unindexed hooks. |
| Cwd changes do not emit tmux hooks. | Add app-side just-in-time refresh for cwd-sensitive reads. |
| Heartbeat loops leak after endpoint disappears. | Self-reschedule only while enabled and mapped; back off after repeated endpoint failures. |
| Older tmux versions miss required hooks or formats. | Gate plugin startup on supported tmux version and expose a clear no-op diagnostic. Verify against local `tmux 3.7b`; set the implementation minimum from actual hook/format tests. |

## Acceptance Criteria

- Loading `ibudo.tmux` installs plugin hooks without clearing existing hooks.
- Plugin reload is idempotent.
- A terminal pane running tmux publishes tmux identity after the plugin-owned
  bootstrap seeds per-client `IBUDO_*` identity; loading the plugin after server
  start no-ops until bootstrap runs, then syncs without user config mutation.
- Global tmux environment or `update-environment` alone is not accepted as
  authoritative Ibudo identity.
- Focused tmux pane/window/session changes refresh Ibudo tmux provider state.
- Cwd-sensitive actions run a bounded just-in-time tmux refresh before choosing
  their cwd.
- Open Local File Preview uses active tmux pane cwd when tmux is the highest
  available cwd provider.
- Stale, missing, or failed tmux state falls back to shell/requested cwd with
  stable diagnostics.
- The plugin does not mutate user config files or tmux status line options.
- `terminal-context.05` navigation scope remains deferred.
