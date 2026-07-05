# Ibudo Tmux Plugin Context Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Make `ibudo-tmux` a real tmux plugin and make cwd-sensitive Ibudo actions refresh tmux cwd just before use.

**Architecture:** Extend the completed `terminal-context.03` work instead of rebuilding it. The tmux plugin publishes bounded identity and freshness through local control; Ibudo remains the authority for tmux state through direct tmux queries. Cwd-sensitive app entrypoints await a bounded tmux refresh before reading resolved context, while ordinary `currentActionContext()` keeps its nonblocking background-refresh behavior.

**Tech Stack:** macOS Swift, SwiftPM modules, Xcode component tests, Ruby helper, POSIX shell tmux plugin scripts, tmux hooks and formats, existing local-control Unix socket transport.

**Source Spec:** `docs/specs/2026-07-04-ibudo-tmux-plugin-context-design.md`

---

## Local Constraints

- Do not commit unless the user explicitly asks.
- Keep edits scoped to tmux plugin context productization and cwd-sensitive preflight.
- Do not implement `terminal-context.05` directional edge navigation.
- Do not mutate `~/.tmux.conf`, Home Manager, Nix, TPM config, or shell config.
- Do not add status-line polling or `status-right` mutation.
- Use focused tests first. Broaden only where shared contracts or runtime wiring changed.
- Swift/Xcode commands must use the project recipes or equivalent flags with `-enableCodeCoverage NO`, serial Xcode tests, and the shared DerivedData path from `justfile`.
- Pure module tests live under `SwiftPMTests/<TargetName>SwiftPMTests/`.
- Xcode component behavior uses `just focused-test IbudoComponentTests <selector>`.
- Clean up disposable tmux servers and temp directories created for smoke tests.

## File / Ownership Map

- Modify: `IbudoCommands/LocalControl/LocalControlEnvelope.swift`
  Owns bounded helper payload decoding for new tmux plugin-supplied identity fields.
- Modify: `Ibudo/LocalControl/LocalControlEndpoint.swift`
  Owns conversion from local-control tmux identity payloads to `TmuxTerminalIdentityHint`.
- Modify: `IbudoCore/TerminalContext/TmuxTerminalContextContracts.swift`
  Owns tmux identity/proof value contracts if existing fields cannot represent plugin facts.
- Modify: `Ibudo/Tmux/TmuxIdentityRegistry.swift`
  Owns pane-scoped identity replacement and freshness behavior if new proof fields affect equality or generation.
- Modify: `Ibudo/Tmux/TmuxContextProvider.swift`
  Owns app-side validation of plugin identity against direct tmux query output.
- Create: `Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux`
  Owns tmux plugin entrypoint, options, hook installation, and initial sync.
- Create: `Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux`
  Owns helper CLI invoked by plugin scripts and compatibility wrapper.
- Modify: `Ibudo/tool-integrations/ibudo-tmux/ibudo-tmux`
  Preserve existing helper path as a wrapper during transition.
- Create: `Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh`
  Owns hook-triggered register/update sync.
- Create: `Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh`
  Owns fallback heartbeat and self-reschedule.
- Create: `Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh`
  Owns client detach and cleanup requests.
- Create or modify: `Ibudo/tool-integrations/ibudo-tmux/README.md`
  Owns manual and TPM load instructions.
- Modify: `scripts/ibudo-tmux-smoke.sh`
  Owns helper and plugin smoke coverage with fake local-control server and disposable tmux server.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Owns tmux cwd preflight, file preview wiring, palette/context refresh wiring, and local-control runtime injection.
- Modify: `Ibudo/LocalControl/LocalControlSocketServer.swift`
  Owns async context preflight integration for `context.current` if endpoint handling needs to await tmux refresh.
- Modify: `Ibudo/LocalControl/LocalControlTargetResolver.swift`
  Owns addressed target context construction if `context.current` needs fresh terminal context after preflight.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlEnvelopeSwiftPMTests.swift`
  Proves bounded tmux payload decoding and rejection.
- Test: `IbudoTests/LocalControlEndpointTests.swift`
  Proves endpoint records plugin identity and preserves helper restrictions.
- Test: `IbudoTests/RuntimeLaunchBootstrapTmuxTests.swift`
  Proves just-in-time tmux refresh and palette/context behavior.
- Test: `IbudoTests/RuntimeLaunchBootstrapFilePreviewTests.swift`
  Proves Open Local File Preview uses refreshed tmux cwd.
- Test: `IbudoTests/RuntimeLaunchBootstrapTraceTests.swift`
  Proves new diagnostics remain bounded if trace behavior changes.
- Generated/config: `project.yml`
  Already bundles `Ibudo/tool-integrations`; modify only if new files are not copied as folder resources.

## Reconciled Repo Facts

- `Ibudo/tool-integrations` is already excluded from Swift compilation and copied as a folder resource for `Ibudo` and `IbudoDebug` in `project.yml`.
- The current `ibudo-tmux` helper is a Ruby executable at `Ibudo/tool-integrations/ibudo-tmux/ibudo-tmux`.
- Existing local-control tmux lifecycle intents are `tool_context.tmux.register`, `tool_context.tmux.update`, `tool_context.tmux.heartbeat`, and `tool_context.tmux.unregister`.
- Existing tmux identity payloads accept only `tmux`, `tmux_pane`, and `tty`; unknown keys are rejected.
- `TmuxTerminalIdentityHint` already carries socket identity, tmux pane id, server pid, proof source/value, and observed time.
- `TmuxContextProvider` already validates identity through direct `tmux` queries and only publishes active pane cwd after acceptable client proof.
- `currentActionContext()` currently records traces, schedules tmux refresh when stale or unavailable, and returns immediately.
- Open Local File Preview currently computes its initial directory from `runtime.currentActionContext().lastTerminalLikePane?.localCWD`.
- `CommandPaletteController.open(context:)` and dispatch are synchronous. Any preflight before palette opening must happen in runtime wiring before calling into the controller, or use an existing scheduled-side-effect pattern.
- `LocalControlSocketServer.start` already handles requests in an async socket handler but calls synchronous `LocalControlEndpoint.handle` on the main actor.

## Safety And Replan Rules

- Replan before adding a broad async action dispatcher or making all action dispatch await tmux.
- Replan before changing terminal launch environment policy outside the bounded `IBUDO_*` local-control identity variables.
- Replan before writing to user config files or automatically installing TPM/Home Manager/Nix entries.
- Replan before enabling tmux `focus-events`; this plan does not need it.
- Replan before adding helper-originated `tool.tmux.*` actions.
- Replan before adding remote SSH tmux behavior.
- If plugin smoke tests need `/private/tmp`, create disposable paths only and remove them in traps.
- If a tmux smoke test starts a server, use a unique `-L ibudo-plugin-smoke-*` socket name and always run `tmux -L <name> kill-server` during cleanup.
- Unsupported or unprobeable tmux hook/format surfaces are not a replan
  condition for the plugin entrypoint. Gate startup, record a bounded
  diagnostic, and no-op before installing hooks or heartbeat.

## Task 1: Extend Bounded Tmux Identity Payloads

**Goal:** The local-control endpoint accepts both the legacy helper payload and plugin-supplied explicit tmux format facts without trusting product state from the plugin.

**Files / Ownership:**

- Modify: `IbudoCommands/LocalControl/LocalControlEnvelope.swift`
- Modify: `Ibudo/LocalControl/LocalControlEndpoint.swift`
- Modify if required by compile/test feedback: `IbudoCore/TerminalContext/TmuxTerminalContextContracts.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlEnvelopeSwiftPMTests.swift`
- Test: `IbudoTests/LocalControlEndpointTests.swift`

**Contract Delta:**

- Preserve the existing payload shape:

```json
{
  "tmux": "/private/tmp/tmux-501/default,12345,0",
  "tmux_pane": "%3",
  "tty": "/dev/ttys001"
}
```

- Add a bounded explicit payload shape for plugin hooks. Preferred shape; adapt field names only if existing local-control conventions require it:

```json
{
  "socket_path": "/private/tmp/tmux-501/default",
  "server_pid": 12345,
  "tmux_pane": "%3",
  "client_name": "client-1",
  "client_tty": "/dev/ttys001",
  "pane_tty": "/dev/ttys009"
}
```

- Populate the semantic client name from `#{client_name}` when available, or
  from `#{hook_client}` in hook contexts where `#{client_name}` is unavailable.
- Use that resolved client name for per-client mapping lookup, sync,
  heartbeat, and unregister so fallback handling does not broaden lifecycle
  effects across clients.
- Reject unknown keys, empty identity fields, relative socket paths, malformed `%` pane ids, control-character strings, and over-length values.
- Require `pane_tty` as the fresh plugin proof because current provider proof already supports `pane_tty`.
- Keep legacy `tty` only for existing envelope compatibility, with an explicit proof source.
- Do not use `client_tty` as a provider proof source unless provider matching is explicitly expanded in a replanned scope.
- Do not accept cwd, command, session rows, window rows, pane rows, file contents, or raw tmux output in lifecycle payloads.
- Keep helper source validation unchanged: `source.kind = helper`, `source.tool = tmux`, bounded non-empty instance id, fresh local-control address, local terminal pane target.
- Keep `tool.tmux.*` absent from helper action allowlists.

**Required Evidence:**

- Add failing SwiftPM tests proving explicit payloads decode, malformed explicit payloads are rejected, and legacy payloads still decode.
- Add failing component tests proving explicit payloads produce a `TmuxTerminalIdentityHint` with correct socket path, server pid, pane id, proof source/value, and no provider cwd by themselves.
- Passing commands:

```sh
swift test --filter IbudoCommandsSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
```

**Implementation Guidance:**

- Keep all string bounding in `IbudoCommands` local-control decoding where possible.
- Keep tmux environment parsing as compatibility code for legacy `tmux`.
- Convert explicit fields to the same `TmuxTerminalIdentityHint` model used by `.03`.
- Do not make the payload decoder permissive; it should accept only the legacy keys and the new explicit keys.

**Allowed Freedom:**

- The exact explicit field names may change if existing local-control naming conventions point to a better spelling.
- `TmuxTerminalIdentityHint` may remain unchanged if existing fields can represent the new proof source/value.

**Do Not Change:**

- Nvim payload contracts.
- `tool.tmux.*` action descriptors.
- Tmux query formats or parser behavior except where required for proof source compatibility.

**Replan If:**

- The app cannot validate plugin proof without adding a new proof source that affects `TmuxContextProvider` semantics.
- Supporting multiple proof sources requires changing provider cwd publication rules.

## Task 2: Add Tmux Plugin Entrypoint And Helper CLI

**Goal:** `ibudo-tmux` can be loaded as a tmux plugin and can sync identity from hooks without manual helper invocation.

**Files / Ownership:**

- Create: `Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux`
- Create: `Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux`
- Modify: `Ibudo/tool-integrations/ibudo-tmux/ibudo-tmux`
- Create: `Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh`
- Create: `Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh`
- Create: `Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh`
- Create or modify: `Ibudo/tool-integrations/ibudo-tmux/README.md`
- Test: `scripts/ibudo-tmux-smoke.sh`

**Contract Delta:**

- `ibudo.tmux` supports direct loading:

```tmux
run-shell -b '/path/to/ibudo-tmux/ibudo.tmux'
```

- `ibudo.tmux` is compatible with TPM's root `*.tmux` plugin convention.
- `ibudo.tmux` declares and probes the minimum supported tmux surface at
  startup before installing hooks, starting heartbeat, or syncing identity.
- The startup gate verifies required hook names, required helper payload formats
  including `#{client_name}` or hook-context fallback `#{hook_client}`, and
  required commands: `run-shell -b`, delayed `run-shell -b -d`, indexed
  `set-hook`, `show-hooks`, and `display-message -p`.
- Unsupported or unprobeable tmux surfaces exit successfully, install no hooks,
  start no heartbeat, perform no identity sync, and write a bounded diagnostic
  such as `@ibudo-tmux-diagnostic=unsupported-tmux-surface`.
- Plugin options:

| Option | Default |
| --- | --- |
| `@ibudo-tmux-enabled` | `on` |
| `@ibudo-tmux-heartbeat-seconds` | `10` |
| `@ibudo-tmux-hook-index-base` | `7700` |
| `@ibudo-tmux-helper` | plugin-local helper path |

- Hook installation is idempotent and does not clear user hook arrays.
- Hook commands run in the background.
- Hook scripts no-op when `@ibudo-tmux-enabled` is not `on`.
- The plugin exposes a concrete bootstrap command intended for tmux clients
  whose launching shell already has the Ibudo terminal environment:

```sh
/path/to/ibudo-tmux/ibudo.tmux bootstrap
```

- The bootstrap command reads `IBUDO_SOCKET_PATH`, `IBUDO_APP_BOOT_ID`,
  `IBUDO_WORKSPACE_ID`, `IBUDO_WORKSPACE_TAB_ID`, and `IBUDO_PANE_ID` from the
  calling Ibudo terminal environment, derives a bounded proof for the current
  tmux client, writes those facts to per-client tmux user options keyed by that
  proof, and triggers immediate sync for the mapped client.
- Attach-existing tmux servers are supported only after explicit bootstrap
  seeds per-client tmux user options from an Ibudo shell. Optional
  `update-environment` configuration may import bounded `IBUDO_*` variables
  into the shell/client environment before bootstrap reads them, but it is not a
  supported identity path by itself. Without bootstrap-seeded per-client
  options, attach-existing must no-op for identity sync.
- The per-client user options are the authoritative tmux-side mapping from tmux
  client to Ibudo pane. Global tmux environment and `update-environment` alone
  are optional convenience or discovery aids only and are not sufficient
  identity.
- README guidance may show optional `update-environment` entries for users who
  want tmux to import `IBUDO_*` on future attaches, but implementation must not
  mutate user config files or treat global tmux environment as authoritative.
- The plugin stores bounded per-client identity in tmux user options keyed by a
  hashed client proof for later hooks.
- Loading `ibudo.tmux` may install hooks and heartbeat state, but identity sync
  must no-op until bootstrap has seeded the per-client mapping.
- The helper CLI supports `register`, `update`, `heartbeat`, and `unregister`.
- Heartbeat self-reschedules only while enabled and mapped. After repeated
  endpoint-unavailable results, it stops self-rescheduling until a hook-triggered
  sync fires or the plugin is reloaded.
- The existing `Ibudo/tool-integrations/ibudo-tmux/ibudo-tmux` path remains executable as a compatibility wrapper.
- `ibudo.tmux`, `bin/ibudo-tmux`, `scripts/sync.sh`,
  `scripts/heartbeat.sh`, `scripts/unregister.sh`, and the compatibility
  wrapper have executable mode in git or are made executable by the
  implementation before smoke/runtime use.
- Missing endpoint, missing Ibudo identity, or missing tmux identity exits successfully without disrupting tmux.

**Required Evidence:**

- Add failing smoke coverage proving direct helper invocation still sends legacy lifecycle requests.
- Add failing smoke coverage proving the startup gate declares and probes the
  minimum supported tmux surface before hook installation.
- Add failing smoke coverage proving plugin load installs supported hooks once,
  reload does not duplicate them, disabled plugin no-ops, and missing endpoint
  no-ops. The supported hook assertion must use local tmux-supported names,
  and must inspect hooks at the scope tmux 3.7b uses for each hook family:
  `client-attached`, `client-active`, `client-session-changed`,
  `client-detached`, `session-window-changed`, `session-closed`, and
  `window-unlinked` with `show-hooks -g`; `window-pane-changed`, `pane-exited`,
  and `pane-died` with `show-hooks -gw`.
- Add failing smoke coverage proving plugin reload leaves one heartbeat loop or
  request stream for a mapped client, not duplicated timers or duplicate
  heartbeat requests.
- Add failing smoke coverage proving repeated endpoint-unavailable heartbeat
  results stop self-rescheduling until a hook-triggered sync fires or plugin
  reload restarts the bounded heartbeat path.
- Add failing smoke coverage proving a tmux server started before Ibudo identity
  exists does not sync on plugin load alone, then syncs after
  `ibudo.tmux bootstrap` seeds per-client `IBUDO_*` identity from the attached
  Ibudo terminal and triggers sync.
- Add failing smoke coverage proving global tmux environment alone is not
  treated as authoritative identity.
- Add failing smoke coverage proving `update-environment` import without
  bootstrap-seeded per-client options is not treated as authoritative identity.
- Add failing smoke coverage proving an unsupported or missing tmux surface
  no-ops before hook installation and records a bounded diagnostic.
- Add failing smoke coverage that directly executes the same source files users
  and tmux execute: `ibudo.tmux bootstrap`, `bin/ibudo-tmux`, the
  compatibility wrapper, and each plugin script.
- Passing commands:

```sh
test -x Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
test -x Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux
test -x Ibudo/tool-integrations/ibudo-tmux/ibudo-tmux
test -x Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
test -x Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
test -x Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh
ruby -c Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh
scripts/ibudo-tmux-smoke.sh
```

**Implementation Guidance:**

- Keep the helper dependency-light. Ruby is acceptable because the existing helper already uses Ruby and is covered by smoke tests.
- Use `tmux display-message -p` formats to pass `socket_path`, `pid`,
  `client_name` from `#{client_name}` or hook-context fallback
  `#{hook_client}`, `client_tty`, `session_id`, `window_id`, `pane_id`, and
  `pane_tty` to the helper.
- Use `run-shell -b` and `run-shell -b -d <seconds>` for hook and heartbeat work.
- Probe hook and format support before installing hooks; unsupported tmux must
  no-op with a diagnostic instead of partially installing a subset of hooks.
- Use indexed hook entries or append behavior that cannot clear existing user hooks.
- Do not use `pane-focus-in` or `pane-focus-out` as primary signals.
- Do not use unsupported hook names. Local `tmux 3.7b` supports
  `window-unlinked` and `session-closed` for teardown paths.
- Do not use status-line `#(...)` polling.

**Allowed Freedom:**

- The helper may stay as one Ruby file with shell wrapper scripts, or the helper may own more of the shell orchestration if smoke coverage stays clear.
- The exact hook index range may change if implementation proves another range is safer, but it must remain plugin-owned and configurable.

**Do Not Change:**

- User config files.
- Existing nvim plugin layout.
- App-side tmux query authority.

**Replan If:**

- tmux cannot expose enough client identity to map hooks to the owning Ibudo pane after the explicit in-pane bootstrap seeds per-client options.
- Multi-client correctness requires persistent app-side client mapping beyond the bounded local-control identity model.
- A supported local tmux surface cannot be detected without mutating user config
  or installing partial hook state.

## Task 3: Prove Plugin Hook And Heartbeat Behavior With Disposable Tmux

**Goal:** A real tmux server can load the plugin, run hooks, call the helper, and clean up without user config mutation.

**Files / Ownership:**

- Modify: `scripts/ibudo-tmux-smoke.sh`
- Test support inside the smoke script only.

**Contract Delta:**

- The smoke script starts a fake local-control Unix socket server.
- The smoke script starts a disposable tmux server with `tmux -L <unique-name> -f /dev/null`.
- The smoke script loads `ibudo.tmux` with `run-shell -b`.
- The smoke script proves the supported-surface probe runs before hook
  installation, supported local tmux installs the full plugin hook set, and an
  unsupported or missing surface exits successfully with a bounded diagnostic
  and no plugin-owned hooks.
- The smoke script directly executes each plugin executable it expects users or
  tmux to execute, instead of only sourcing or syntax-checking those files.
- The smoke script proves `IBUDO_*` is absent from tmux's default
  `update-environment`, loads the plugin without expecting lifecycle sync, then
  runs `ibudo.tmux bootstrap` from the simulated attached Ibudo terminal before
  expecting lifecycle sync.
- The smoke script proves attach-existing without bootstrap-seeded per-client
  identity no-ops, even when global tmux environment or `update-environment`
  has imported `IBUDO_*` values.
- The smoke script proves sync after explicit bootstrap seeds per-client
  identity, including when bootstrap reads values that were imported into the
  shell/client environment.
- The smoke script sets global tmux `IBUDO_*` environment without per-client
  options and proves hooks and heartbeat do not treat it as authoritative
  identity.
- The smoke script attaches two tmux clients with distinct Ibudo identities to
  one disposable tmux server and proves hook sync, heartbeat, and unregister
  affect only the matching per-client mapping.
- The smoke script triggers tmux hooks through disposable tmux commands where
  practical, or invokes the installed hook command from a disposable tmux
  context when a hook is not reliably triggerable in smoke, and asserts
  lifecycle requests for every required hook family instead of proving behavior
  by `show-hooks` output alone:
  - `client-attached` imports or registers/updates the attached client's mapped
    identity and active pane.
  - `client-active` and `client-session-changed` update active client, session,
    and pane state for the matching mapped client only.
  - `session-window-changed` updates active window and pane state for the
    matching mapped client only.
  - `window-pane-changed` updates active pane state for the matching mapped
    client only.
  - `pane-exited` and `pane-died` refresh or degrade provider state for the
    affected pane without leaking across client mappings.
  - `window-unlinked` and `session-closed` refresh or unregister stale provider
    state for affected mappings without leaking across client mappings.
  - `client-detached` unregisters only the matching client mapping and helper
    instance.
- Captured lifecycle requests prove:
  - initial register or update includes bounded plugin identity;
  - load after tmux server start no-ops before bootstrap;
  - load after tmux server start syncs once bootstrap identity is seeded;
  - global tmux environment alone does not produce register, update, heartbeat,
    or unregister lifecycle requests;
  - imported `IBUDO_*` values without bootstrap-seeded per-client options do not
    produce lifecycle requests;
  - two clients with distinct Ibudo identities in one tmux server do not leak
    hook sync, heartbeat, or unregister requests across mappings;
  - active pane changes emit update;
  - heartbeat emits heartbeat only for mapped clients;
  - repeated endpoint-unavailable heartbeat results stop self-rescheduling until
    a hook fires or plugin reload restarts the bounded heartbeat path;
  - plugin reload keeps a single heartbeat loop or request stream for a mapped
    client;
  - unregister emits unregister for matching identity;
  - disabled plugin sends no lifecycle requests;
  - missing endpoint exits successfully.
- A disposable unsupported-surface probe proves no plugin-owned hooks are
  installed and `@ibudo-tmux-diagnostic` records the no-op reason.
- The smoke script kills the disposable tmux server and removes temp files in a trap.

**Required Evidence:**

```sh
scripts/ibudo-tmux-smoke.sh
```

Expected passing evidence:

- The script prints `ibudo-tmux smoke passed`.
- No tmux server with the smoke socket remains after the script exits.
- Captured lifecycle request assertions cover plugin, heartbeat, and legacy
  helper paths.
- Captured lifecycle request assertions prove endpoint-unavailable heartbeat
  backoff resumes only after a hook fires or plugin reloads.
- Captured lifecycle request assertions prove two distinct Ibudo identities in
  one tmux server keep hook sync, heartbeat, and unregister isolated to the
  matching client mapping.

**Implementation Guidance:**

- Keep the smoke script deterministic and fast.
- Use tmux formats and hook inspection instead of sleeps where possible.
- Use bounded sleeps only for `run-shell -b` completion windows.

**Allowed Freedom:**

- Split smoke helper logic into small inline Ruby/Python snippets if it keeps the shell script readable.

**Do Not Change:**

- Do not depend on the user's tmux config.
- Do not use the default tmux server.

**Replan If:**

- Supported local tmux cannot pass the declared hook and format probe.

## Task 4: Add Runtime Cwd-Sensitive Tmux Preflight

**Goal:** Runtime code can await a bounded tmux refresh and then return a fresh context for cwd-sensitive consumers.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTmuxTests.swift`

**Contract Delta:**

- Add a runtime-owned preflight API. Preferred shape; adapt to existing runtime conventions:

```swift
@MainActor
func contextForCwdSensitiveAction(focusedWindowID: String? = nil) async -> ActionContextSnapshot
```

- The preflight:
  - starts from selected workspace/tab context;
  - targets focused terminal-like pane when focused;
  - otherwise targets the last terminal-like pane;
  - refreshes tmux only when the target is a local terminal pane with usable tmux identity;
  - awaits the existing bounded `TmuxContextProvider` refresh;
  - records provider mutation and diagnostics through existing paths;
  - rebuilds and returns `ActionContextSnapshot`.
- `currentActionContext()` remains nonblocking and keeps background refresh scheduling.
- SSH panes, missing identity, stale identity, unavailable tmux, and tmux timeout return a context using existing fallback precedence.

**Required Evidence:**

- Add failing component tests proving:
  - preflight refreshes stale/old tmux cwd before returning context;
  - focused file-preview pane uses last terminal-like tmux pane for preflight;
  - missing identity does not run tmux;
  - SSH pane does not run tmux;
  - failed refresh returns shell/requested cwd and records degraded provider state;
  - `currentActionContext()` still returns immediately without awaiting delayed tmux runner.
- Passing command:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
```

**Implementation Guidance:**

- Reuse `refreshTmuxTerminalContext(for:paneKind:now:)` instead of adding a parallel tmux query path.
- Keep timeout behavior inside `TmuxContextProvider`.
- Avoid blocking the main actor on semaphores or synchronous waits.

**Allowed Freedom:**

- The method name and visibility may differ if tests or runtime conventions call for a narrower injection point.

**Do Not Change:**

- General action dispatcher sync contract.
- Provider precedence in `TerminalContextResolver`.
- Nvim provider precedence over tmux.

**Replan If:**

- The only viable implementation requires making all action dispatch async.

## Task 5: Wire Open Local File Preview To Fresh Tmux Cwd

**Goal:** Open Local File Preview uses active tmux pane cwd without requiring a second invocation or manual update.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapFilePreviewTests.swift`
- Test if runtime helper coverage fits better there: `IbudoTests/RuntimeLaunchBootstrapTmuxTests.swift`

**Contract Delta:**

- Before presenting the local file chooser, runtime obtains a cwd-sensitive context through the Task 4 preflight.
- Initial chooser directory comes from `context.lastTerminalLikePane?.localCWD`, preserving nvim-over-tmux-over-shell-over-requested precedence.
- If the focused pane is a file preview, the chooser still follows the last terminal-like pane.
- If preflight fails or tmux is unavailable, chooser falls back to shell/requested/default cwd.
- The file-preview chooser owner must preserve the dispatch
  `ActionContextSnapshot` through the async/scheduled boundary. It must not
  rebuild selected workspace/tab context blindly after dispatch or drop the
  closure's context parameter.
- Existing selected-file behavior still dispatches `file_preview.open`.
- Existing cancel behavior still reports success without creating a preview.

**Required Evidence:**

- Add failing component tests proving:
  - chooser receives refreshed tmux cwd after runner output changes from old cwd to new cwd;
  - chooser uses last terminal-like tmux cwd while a file preview pane is focused;
  - chooser uses the dispatch context's focused or last terminal-like pane even
    when the selected workspace/tab changes before the scheduled chooser runs;
  - chooser falls back when tmux refresh fails;
  - selected file still opens or focuses a file preview pane through existing behavior.
- Passing command:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests
```

**Implementation Guidance:**

- Because `FilePreviewActionHandlers.chooseLocalFile` is synchronous, prefer a runtime-owned scheduled side effect if awaiting preflight cannot fit directly:
  - dispatch returns a successful receipt;
  - a `Task { @MainActor in ... }` awaits preflight, presents the chooser, then dispatches `file_preview.open`;
  - tests wait for the chooser/open side effect.
- If `FilePreviewActionHandlers.chooseLocalFile` remains the chooser injection
  point, replace the current context-discarding closure with runtime wiring
  that passes the original dispatch context into the preflight or derives the
  preflight target from that context before any delayed UI work.
- Preserve command palette focus restoration semantics.

**Allowed Freedom:**

- If a narrow async file-preview chooser path already exists or is cheaper to add, use it instead of scheduled side effect.

**Do Not Change:**

- File preview pane capture semantics.
- File preview payload validation.
- Directory rejection policy.
- Remote preview behavior.

**Replan If:**

- Presenting the native chooser from a scheduled task breaks AppKit focus or command palette lifecycle.

## Task 6: Wire Fresh Context Into Palette And Local-Control Reads

**Goal:** Context-aware palette rows and local-control `context.current` can observe fresh tmux cwd/provider state when they need current terminal context.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify if needed: `Ibudo/LocalControl/LocalControlSocketServer.swift`
- Modify if needed: `Ibudo/LocalControl/LocalControlEndpoint.swift`
- Modify if needed: `Ibudo/LocalControl/LocalControlTargetResolver.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTmuxTests.swift`
- Test: `IbudoTests/LocalControlEndpointTests.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInShellActionsSwiftPMTests.swift` if Copy Action Context formatting changes.

**Contract Delta:**

- Command palette open paths owned by runtime use cwd-sensitive preflight when tmux identity is usable before composing tmux rows or cwd-dependent rows.
- Existing palette result refresh on provider mutation remains intact.
- Diagnostics Copy Action Context uses the same cwd-sensitive preflight before
  reading current terminal context when a usable tmux identity exists.
- `context.current` returns fresh resolved terminal context when the request targets a terminal-like pane with usable tmux identity and the refresh completes within the bounded timeout.
- `context.current` falls back to existing context with degraded provider status on tmux failure.
- Endpoint unavailable, stale, malformed, or unauthorized requests preserve existing local-control error behavior.
- The local-control endpoint still does not grant helper-originated `tool.tmux.*` actions.

**Required Evidence:**

- Add failing component tests proving:
  - palette rows reflect updated tmux pane/window/session after preflight;
  - Diagnostics Copy Action Context can report `cwd_source = tmux_active_pane`
    after preflight when tmux identity exists and runner returns a valid cwd;
  - local-control `context.current` can return `cwd_source = tmux_active_pane` after plugin identity exists and runner returns a valid cwd;
  - local-control `context.current` falls back cleanly on tmux timeout/server missing;
  - helper-originated tmux action allowlist remains closed.
- Passing commands:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
swift test --filter BuiltInShellActionsSwiftPMTests
```

**Implementation Guidance:**

- Keep `CommandPaletteController` synchronous; perform preflight before calling `open(context:)` where runtime owns the open path.
- Route Copy Action Context through the existing diagnostics action path and
  avoid adding a second context-read path.
- For local control, prefer injecting an async context preflight closure at the socket-server/runtime boundary over making the pure dispatch bridge know tmux details.
- If endpoint internals must become async for `context.current`, keep that change limited to read intents and preserve action dispatch behavior.

**Allowed Freedom:**

- It is acceptable for non-runtime test harnesses to keep using existing synchronous context construction when no tmux identity is configured.

**Do Not Change:**

- Root-search scoring and usage behavior.
- Nvim file routing.
- Public CLI behavior.
- Copy Action Context formatting, unless the existing action requires a targeted
  output update to expose the refreshed cwd source.

**Replan If:**

- Fresh `context.current` requires a broad async rewrite of local-control action dispatch.

## Task 7: Observability, Diagnostics, And Degraded States

**Goal:** New plugin sync and preflight behavior is explainable without exposing raw tmux output, environment, or file paths beyond existing bounds.

**Files / Ownership:**

- Modify if needed: `Ibudo/Tmux/TmuxRuntimeTraceRecorder.swift`
- Modify if needed: `Ibudo/TerminalContext/TerminalContextTraceRecorder.swift`
- Modify if needed: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTraceTests.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInShellActionsSwiftPMTests.swift` if Copy Action Context formatting changes.

**Contract Delta:**

- Record bounded trace events for plugin lifecycle acceptance/rejection through existing tmux lifecycle traces.
- Record bounded preflight query success, stale, timeout, and failed states through existing tmux query traces.
- Diagnostics identify provider state and cwd source without raw command output, raw environment, credentials, file contents, or unbounded repo paths.
- Missing plugin identity is distinguishable from missing tmux executable/server.

**Required Evidence:**

- Add failing tests only if new trace fields or formatting are introduced.
- Passing commands when trace behavior changes:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
swift test --filter BuiltInShellActionsSwiftPMTests
```

**Implementation Guidance:**

- Reuse `terminal.context.tmux.*` event names where they already fit.
- Add new diagnostic codes only when existing `TmuxTerminalContextDiagnosticCode` cannot describe the state.

**Allowed Freedom:**

- If existing trace events already cover lifecycle and query outcomes, document that in completion evidence instead of adding new events.

**Do Not Change:**

- Runtime trace redaction policy.
- Copy Action Context output for unrelated providers.

**Replan If:**

- Observability requires raw tmux command output or raw environment capture.

## Task 8: Project Resource, Documentation, And Completion Evidence

**Goal:** Plugin resources ship with the app, docs explain manual loading, and completion evidence records automated and user-owned manual checks.

**Files / Ownership:**

- Modify: `project.yml` only if current folder-resource membership does not copy new plugin files.
- Create or modify: `Ibudo/tool-integrations/ibudo-tmux/README.md`
- Create: `docs/specs/2026-07-04-ibudo-tmux-plugin-context-completion.md`
- Modify if this becomes a tracked catalog task: `docs/specs/2026-06-02-ibudo-task-catalog.md`
- Modify if this becomes a tracked catalog task: `docs/specs/2026-06-02-ibudo-task-completion.md`

**Contract Delta:**

- README shows direct `run-shell -b` loading and TPM-compatible loading.
- README states that Ibudo does not mutate user tmux config.
- README documents plugin options and no-op behavior when Ibudo endpoint identity is unavailable.
- Completion doc records implemented scope, deferred scope, automated evidence, and user-owned manual acceptance.
- If the work is assigned a catalog ID during implementation, update the task catalog and completion tracker consistently.

**Required Evidence:**

```sh
just generate
just build-debug-app
find ~/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/tool-integrations/ibudo-tmux -maxdepth 3 -type f | sort
test -x ~/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/tool-integrations/ibudo-tmux/ibudo.tmux
test -x ~/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/tool-integrations/ibudo-tmux/bin/ibudo-tmux
test -x ~/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/tool-integrations/ibudo-tmux/ibudo-tmux
test -x ~/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/tool-integrations/ibudo-tmux/scripts/sync.sh
test -x ~/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
test -x ~/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/tool-integrations/ibudo-tmux/scripts/unregister.sh
git diff --no-index --check /dev/null docs/specs/2026-07-04-ibudo-tmux-plugin-context-completion.md
```

Expected passing evidence:

- New plugin files appear in the debug app bundled `tool-integrations/ibudo-tmux` resource after a debug build or resource-copying build command.
- Plugin entrypoint, helper, compatibility wrapper, and scripts remain
  executable in the bundled app resource copy.
- Completion doc whitespace check prints no diagnostics. `git diff --no-index` may exit nonzero for a new file; judge this check by empty output.

**Implementation Guidance:**

- Keep manual running-app acceptance user-owned unless the user explicitly asks for it.
- Do not stage or commit documentation unless explicitly requested.

**Allowed Freedom:**

- If `just generate` is unnecessary because `project.yml` does not change, record that and use a build/resource inspection command that proves the folder resource still copies.

**Do Not Change:**

- Existing terminal-context `.03` completion doc except to reference a new follow-up only if needed.

**Replan If:**

- The app bundle cannot include executable helper files from folder resources.

## Final Verification

Run focused checks first:

```sh
swift test --filter IbudoCommandsSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests
scripts/ibudo-tmux-smoke.sh
test -x Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
test -x Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux
test -x Ibudo/tool-integrations/ibudo-tmux/ibudo-tmux
test -x Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
test -x Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
test -x Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh
```

Run trace and resource checks when affected:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
just build-debug-app
find ~/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/tool-integrations/ibudo-tmux -maxdepth 3 -type f | sort
```

Run final hygiene:

```sh
git diff --check
git diff --no-index --check /dev/null docs/specs/2026-07-04-ibudo-tmux-plugin-context-completion.md
```

Run excluded-scope scans over production, test, and config paths:

```sh
rg -n "edge navigation|directional focus|pane\\.focus_(left|right|up|down)|control-mode|hidden tmux|remote tmux|SFTP|status-right|#\\(|tmux\\.conf|Home Manager|nix" Ibudo IbudoCore IbudoCommands IbudoPaneRuntime SwiftPMTests IbudoTests project.yml scripts
rg -n "tool\\.tmux\\.(select_session|select_window|select_pane)" IbudoCommands/LocalControl Ibudo/LocalControl SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControl* IbudoTests/LocalControlEndpointTests.swift
```

Expected final state:

- `ibudo.tmux` loads without manual helper/update invocation.
- Tmux hooks update identity for mapped Ibudo clients.
- Heartbeat is fallback-only, reload-idempotent, stops self-rescheduling after
  repeated endpoint-unavailable results, and does not mutate the status line.
- Two tmux clients with distinct Ibudo identities in one server keep hook sync,
  heartbeat, and unregister isolated to the matching client mapping.
- Open Local File Preview uses active tmux pane cwd after a just-in-time refresh.
- Palette and `context.current` can observe fresh tmux context where wired.
- Diagnostics Copy Action Context uses the same cwd-sensitive preflight when
  tmux identity is usable.
- Missing or failed tmux state degrades to lower-precedence providers.
- User config files are untouched.
- `.05` navigation remains unimplemented.

## Manual Acceptance

Manual running-app acceptance remains user-owned unless explicitly requested:

- Launch Ibudo, open a local terminal pane, start tmux or attach to a tmux
  server, run the explicit bootstrap path to seed per-client `IBUDO_*` identity,
  and load the plugin.
- Change tmux panes/windows and confirm diagnostics follow the active tmux pane without manually running the update script.
- `cd` inside the active tmux pane, invoke Open Local File Preview, and confirm the chooser starts in that tmux pane cwd.
- Focus a file preview pane and confirm cwd-sensitive actions still follow the last terminal-like tmux context.
- Detach or kill tmux and confirm terminal use continues while Ibudo reports degraded context.
