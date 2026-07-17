# Ibudo Tmux And Nvim Restart Rebinding Design

Date: 2026-07-15

Task: local helper lifecycle-recovery follow-up for completed
`terminal-context.03`, `terminal-context.04`, and `terminal-context.05`.

## Brainstorm Result

The approved behavior is:

- Normal Ibudo startup or restart must not require the user to source the tmux
  config, reload `ibudo-tmux`, restart Neovim, or kill the tmux server.
- A Neovim process already running in a persistent tmux pane must re-register
  after Ibudo restarts and resume split navigation automatically.
- Tmux pane navigation and Neovim split navigation must converge on the current
  app boot and restored Ibudo pane identity without weakening stale-request
  rejection.
- Sourcing tmux config remains valid after an actual config change and as a
  diagnostic fallback. It is not part of normal runtime recovery.
- V1 supports multiple Neovim instances in different tmux panes under one Ibudo
  pane. Exactly one Neovim instance owns each tmux pane binding.

This is a lifecycle-recovery follow-up, not a new navigation model. It routes
through the existing local-control, terminal-context, and navigation contracts.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md`.
- `docs/specs/2026-06-02-ibudo-task-completion.md`.
- `docs/architecture-decisions/27-terminal-tool-context-and-capabilities.md`.
- `docs/architecture-decisions/28-tool-pane-navigation-and-local-integration-endpoint.md`.
- Completed designs and evidence for `command-system.05`,
  `terminal-context.03`, `terminal-context.04`, and `terminal-context.05`.
- The completed `ibudo-tmux` plugin and auto-bootstrap follow-ups.
- Current tmux mapping, heartbeat, Neovim registration, provider-store,
  local-control, navigation-routing, discovery, and focused-test code.
- Runtime traces from the reported failure.
- tmux 3.7b environment, client, hook, and `run-shell` behavior.
- Official Neovim Lua environment, timer, process, and RPC documentation.
- Reconnect-generation and attach-only recovery patterns in local reference
  projects.

## Confirmed Problem

The reported behavior has two connected causes.

`ibudo-tmux`:

- The normal heartbeat reuses the stored app socket and boot identity.
- After repeated endpoint failures it stops self-rescheduling, as required by
  the completed plugin design.
- No Ibudo-app-ready event wakes a stopped heartbeat.
- Reloading the tmux config reruns plugin load and mapping seeding, so sourcing
  currently acts as a manual retry.
- Background plugin load already installs hooks and scans attached clients, so
  a missed initial attach event is not the complete explanation.

`ibudo.nvim`:

- The plugin copies `IBUDO_*` route values into Lua state once during setup.
- Its heartbeat continues to send that old route after an Ibudo restart.
- It retries context-generation mismatch but does not rediscover after socket,
  app-boot, stale-pane, or instance mismatch failures.
- Killing the tmux server appears to fix the problem because it also terminates
  the stale Neovim process; a new process inherits the current route.

App-side provider state:

- The provider store currently holds one Neovim snapshot per Ibudo pane.
- One Ibudo terminal pane can contain several tmux panes and several Neovim
  processes.
- A later registration can replace an unrelated Neovim in another tmux pane.
- Navigation already has the correct selection principle: the routable Neovim
  must match the visible tmux pane and the active tmux command must be Neovim.

Runtime traces confirm the special-case navigation behavior. Ibudo first tried
the registered Neovim RPC, found it unavailable or stale, then evaluated the
tmux surface. Tmux pane movement could still succeed while Neovim split movement
could not.

## Constraints Established By Research

- A running shell or Neovim process cannot receive changed inherited
  environment from tmux.
- Tmux `update-environment` refreshes session state used by future child
  processes; it does not rewrite existing process environment.
- `run-shell` receives tmux session/global environment, not a transient caller
  environment suitable for authoritative rebinding.
- An existing Neovim can query tmux using its process-lifetime `TMUX_PANE` and
  update its own Lua state and `vim.env` after validation.
- A tmux pane ID is stable only within its tmux server. Rebinding must include
  the server/client proof already owned by `ibudo-tmux`.
- Discovery is not authority. Current app boot, restored Ibudo pane, tmux
  producer identity, Neovim instance, and context generation remain validated
  before registration or action dispatch.
- Recovery is attach-only. Missing tmux panes, exited Neovim processes, and
  invalid restored Ibudo panes are permanent loss, not permission to create
  replacements.

## Decision

Implement cooperative self-rebinding with three boundaries:

```text
current Ibudo client route
  -> ibudo-tmux publishes an epoch-scoped per-client/per-pane binding
  -> stopped normal heartbeat transitions to a separate recovery lease

running ibudo.nvim inside tmux
  -> detects endpoint or identity failure
  -> resolves the current binding using TMUX_PANE
  -> refreshes context.current
  -> re-registers the same Neovim instance and RPC endpoint

Ibudo provider store
  -> keeps one registered Neovim owner per tmux pane surface
  -> projects only the provider matching the visible tmux pane
  -> navigation and file/context consumers keep using one active provider
```

The current app boot remains a freshness boundary. Recovery obtains a current
route; it does not make an old route acceptable.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Cooperative tmux binding plus Neovim self-rebind | Selected | Reuses durable tmux pane identity, preserves current boot validation, recovers when the app has lost its in-memory provider registry, and requires no process restart. |
| App pushes recovery directly to remembered Neovim RPC sockets | Rejected as the correctness path | A restarted app has no authoritative in-memory registry. Persisting or scanning sockets would broaden trust and still needs self-discovery for lost notifications. |
| Stable bootless endpoint or accepting stale app identity | Rejected | Weakens the explicit app-boot freshness boundary and risks cross-instance or restored-pane misrouting. |

App-pushed wakeups may later reduce latency, but self-discovery remains the
correctness path.

## Scope

Included:

- Add a distinct `ibudo-tmux` recovery state after normal heartbeat gives up.
- Wake recovery from supported client lifecycle hooks and a single bounded,
  cancellable low-rate recovery lease.
- Make tmux mapping replacement atomic and generation-safe.
- Add a narrow read-only query for the current per-pane Ibudo binding,
  conceptually `ibudo.tmux identity --pane %N`.
- Add Neovim single-flight rebinding for endpoint and stale-identity failures.
- Refresh Neovim Lua state and `vim.env` only after current-route registration
  succeeds.
- Reuse `context.current` followed by ordinary `tool_context.nvim.register` as
  the authoritative app handshake.
- Add Neovim-owned tmux server/pane identity to registration and lifecycle
  payloads when Neovim runs inside tmux.
- Replace the singleton Neovim-per-Ibudo-pane store with surface-keyed records.
- Preserve one active-provider projection for current consumers.
- Add bounded recovery diagnostics and focused regression coverage.
- Update bundled helper documentation to distinguish runtime recovery from
  config reload and manual diagnosis.

Excluded:

- Changing directional navigation semantics or keybindings.
- Automatically editing tmux, Neovim, shell, Home Manager, TPM, or dotfiles.
- Hiding the need to source tmux config after the config itself changes.
- Restoring a Neovim process after tmux server termination.
- Creating a replacement tmux pane, session, or Neovim process during recovery.
- Persisting live provider records, RPC addresses, app boot IDs, or local-control
  socket paths in workspace/session storage.
- Blind Neovim process or socket scanning.
- Treating a global or per-user latest endpoint record as pane ownership.
- Multiple Ibudo app instances simultaneously owning the same tmux pane.
- Multiple concurrently routable Neovim instances in the same tmux pane.
- Remote SSH tmux/Neovim recovery, owned by `terminal-context.06`.
- Public CLI expansion, tmux control-mode ownership, hidden tmux backend work,
  status-line polling, terminal byte injection, `send-keys`, or RPC transport
  replacement.

## Recovery State Model

Both helpers use the same conceptual states:

```text
registered
  -> endpoint_lost
  -> discovering
  -> rebinding
  -> registered

discovering/rebinding
  -> suspended when the producer is detached or identity is unavailable
  -> permanent_loss when the producer no longer exists or ownership is invalid
```

Rules:

- Only one recovery attempt may run per producer binding.
- Each attempt carries the binding epoch it observed.
- Completion from an older epoch is ignored.
- Transient failure uses capped backoff with no overlapping jobs.
- Supported lifecycle hooks are latency fast paths.
- A separate low-rate recovery lease is the lost-event correctness path.
- The lease runs only while the plugin is enabled and a mapped attached client
  remains eligible. It stops on detach, unload, disablement, or permanent loss.
- The recovery interval must be capped so a ready binding is retried within 15
  seconds without requiring user input.
- Successful recovery means current-route registration was acknowledged. A
  script launch or socket connection alone is not success.

## Tmux Binding Recovery

The existing per-client `@ibudo-tmux-client-*` mapping remains the tmux-side
authority. Extend it with an explicit binding epoch and preserve the existing
bounded primary, tty, and pane aliases.

Binding publication:

1. Resolve identity from the actual supported attached Ibudo client.
2. Validate the tmux server, client, pane, and bounded current route.
3. Serialize replacement for that producer.
4. Stage the complete socket, app boot, workspace, tab, Ibudo pane, and tmux
   proof tuple.
5. Commit the new binding epoch last.
6. Register against the current app endpoint.
7. Start normal heartbeat only after registration succeeds.

Normal heartbeat still stops after its existing repeated-failure threshold. It
then enters recovery instead of becoming permanently inert.

The recovery lease must not trust an old process environment as current. It may
use a newly attached client's bounded identity to publish a new mapping. It must
not let a late job from an old app boot overwrite a newer mapping.

The identity query returns only the complete mapping associated with the
requesting `TMUX_PANE` and matching tmux server proof. Missing, partial,
ambiguous, control-character-containing, oversized, or stale mappings fail
closed.

## Neovim Re-registration

`ibudo.nvim` keeps its process-lifetime instance ID and existing RPC server
address across an Ibudo restart.

Recovery triggers include:

- endpoint connection failure;
- app boot mismatch;
- stale or missing Ibudo pane;
- Neovim instance mismatch after a new app boot;
- repeated update or heartbeat failure indicating the route is no longer
  current.

Recovery flow inside tmux:

1. Enter a single-flight recovery attempt.
2. Use inherited `TMUX_PANE` and tmux server identity as the durable lookup
   seed. Do not reuse stale `IBUDO_*` as authority.
3. Query the current bounded per-pane binding through argv-based asynchronous
   process execution, never an interpolated shell command.
4. Validate the returned tmux server/pane proof and complete Ibudo route.
5. Stage the candidate route without replacing the active route.
6. Clear the prior context generation for the candidate handshake.
7. Call `context.current` with the candidate route to obtain the accepted
   generation.
8. Call `tool_context.nvim.register` for the same instance and RPC address,
   including Neovim-owned tmux server/pane identity.
9. After registration succeeds, atomically replace plugin route state, update
   `vim.env.IBUDO_*`, and resume updates and the normal five-second heartbeat.

If the tmux binding is not ready, the plugin remains in bounded discovery. If
the tmux pane no longer exists or the plugin unloads, recovery stops. Native
Neovim behavior continues while Ibudo integration is unavailable.

Neovim outside tmux preserves its existing lifecycle. This task does not add a
global endpoint-adoption mechanism for non-tmux processes.

The lifecycle identity query is not a navigation call. `ibudo.nvim` and
`ibudo-tmux` remain unable to route focus through each other; cross-surface
navigation remains owned by the Ibudo broker.

## Provider Registry And Active Projection

Replace `[PaneContentID: NvimTerminalContextProviderSnapshot]` with a registry
that distinguishes nested tool surfaces.

The surface key contains at minimum:

```text
Ibudo PaneContentID
tmux server proof when nested in tmux
tmux pane ID when nested in tmux
```

The stored snapshot continues to contain the Neovim instance ID. A new
registration for the same surface may replace that surface's owner. Updates,
heartbeats, and unregister requests mutate the record only when the instance ID
matches. Registrations in other tmux panes remain independent.

For Neovim outside tmux, the existing single local Neovim surface per Ibudo pane
is preserved.

Existing consumers continue to receive one active Neovim provider:

- When fresh tmux context is active, select the fresh provider whose tmux server
  and pane match the visible tmux pane.
- Require the existing active-command Neovim check for navigation RPC.
- Hidden Neovim providers remain registered but receive no navigation or file
  RPC.
- When no matching fresh Neovim exists, preserve existing fallback to tmux,
  shell, or requested cwd.
- Switching tmux panes changes the active projection without overwriting
  unrelated provider records.
- Closing an Ibudo pane removes all nested provider records for that pane.
- Provider records remain runtime-only and are reconstructed by registration.

## Trust And Failure Handling

- Stale app boot remains rejected for normal lifecycle and action requests.
- `context.current` and registration must resolve a current restored Ibudo pane.
- Neovim reports its own `TMUX`/`TMUX_PANE` facts. App-level backfill may remain
  only as a compatibility path for older helpers and must not override explicit
  current facts.
- The current tmux client proof validates which Ibudo route owns the server/pane
  surface; it is routing evidence rather than part of the durable surface key.
- The app validates nested tmux identity against its current tmux provider or
  direct bounded tmux query before activating the provider.
- Same-user Unix-socket and peer validation remain required.
- Global discovery records are not tmux-pane ownership and must not select
  between release and debug app instances.
- Ambiguous ownership fails closed and does not mutate provider state.
- Recovery never revives a stale provider merely because transport connected;
  current registration must be acknowledged first.
- Failure must not change tmux selection, Neovim focus, Ibudo focus, or native
  terminal behavior.

## Diagnostics

Add bounded events for:

```text
terminal.context.tmux.recovery_started
terminal.context.tmux.recovery_suspended
terminal.context.tmux.rebound
terminal.context.tmux.recovery_failed
terminal.context.nvim.rebind_started
terminal.context.nvim.rebind_waiting_for_binding
terminal.context.nvim.rebound
terminal.context.nvim.rebind_rejected
terminal.context.nvim.rebind_failed
```

Useful bounded attributes include reason, retry attempt, binding epoch, source
instance ID, workspace/tab/Ibudo pane handles, tmux pane ID, and provider status.

Do not record raw socket paths, complete environment, tmux command output, RPC
payloads, file contents, credentials, or unbounded identifiers.

## Acceptance

The implementation is accepted when:

- Starting tmux before the Ibudo endpoint is ready converges after the endpoint
  becomes ready without sourcing tmux config.
- Restarting Ibudo with a persistent tmux server refreshes the current tmux
  binding and registers it without tmux reload, server kill, or manual
  bootstrap.
- A Neovim process already running in that tmux pane re-registers after the app
  restart without restarting Neovim.
- After automatic recovery, `pane.focus_left/right/up/down` again moves between
  Neovim splits before delegating to tmux and Ibudo edges.
- The ready binding is retried within 15 seconds and recovery requires no user
  keypress or lifecycle event.
- Two Neovim instances in different tmux panes under one Ibudo pane remain
  independently registered; switching the active tmux pane selects the matching
  provider.
- A hidden Neovim instance receives no navigation or file RPC.
- A new registration in one tmux pane does not replace the provider for another
  tmux pane.
- Late heartbeat or mapping work from an old app boot cannot overwrite a current
  binding.
- A stale app boot, wrong tmux server/pane, wrong Neovim instance, missing
  restored Ibudo pane, ambiguous owner, or cross-app discovery record is
  rejected without state mutation.
- Repeated endpoint failure produces only one recovery lease and no unbounded
  job accumulation.
- Missing tmux/Neovim producers are reported as permanent loss and are not
  recreated.
- Native terminal, tmux, and Neovim behavior continues while Ibudo is absent.
- Sourcing tmux config remains necessary only for config changes or explicit
  diagnosis, not ordinary app lifecycle.

## Automated Test Requirements

Pure provider-store/resolver coverage:

- Two Neovim owners in distinct tmux panes coexist under one Ibudo pane.
- Update, heartbeat, stale normalization, replacement, and unregister are scoped
  to the matching surface and instance.
- Active projection follows the visible tmux pane.
- Hidden or stale providers fall back through existing context precedence.
- Outside-tmux Neovim behavior remains unchanged.

Local-control and runtime coverage:

- Current route plus valid tmux proof can refresh `context.current` and register
  the existing instance after a new app boot.
- Stale boot and all mismatched ownership cases remain rejected.
- A second tmux-pane registration no longer replaces the first.
- Navigation and file routing select only the active matching provider.
- Switching `%3` to `%7` changes the RPC target; the hidden instance receives
  none.
- Empty provider registry after app restart is reconstructed only by accepted
  registration.
- Traces cover started, waiting, rebound, rejected, suspended, permanent-loss,
  and stale-epoch paths without sensitive attributes.

Tmux smoke coverage:

- Plugin/client identity arrives before the app endpoint, then registers when
  the endpoint becomes ready without source-file reload.
- Recovery has one lease, bounded retry, cancellation, and epoch rejection.
- Repeated plugin load remains idempotent.
- Detached or missing client suspends recovery; later attach wakes it.
- A stale background job cannot overwrite a new binding.
- Unsupported tmux surfaces still install no hooks, sync, heartbeat, or recovery
  lease and exit successfully with bounded diagnostics.

Neovim smoke coverage:

- Endpoint A disappears and endpoint B/current boot becomes available through
  the same tmux pane binding.
- The same Neovim instance updates state, refreshes context, registers, and
  resumes heartbeat.
- Stale `IBUDO_*` does not override the current tmux binding.
- Partial, malformed, wrong-server, and wrong-pane bindings fail closed.
- Recovery uses argv execution and remains single-flight under repeated errors.
- Plugin unload or missing tmux pane cancels recovery.

## Focused Verification

Expected implementation verification:

```sh
swift test --filter IbudoPaneRuntimeSwiftPMTests
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNvimTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
sh -n Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
sh -n scripts/ibudo-tmux-smoke.sh
scripts/ibudo-tmux-smoke.sh
nvim --headless -u NONE -i NONE -n -S scripts/ibudo-nvim-smoke.lua +qa
swiftlint lint --no-cache --only-rule file_length
just build-debug-app
git diff --check
```

Use the existing shared DerivedData and serial focused-test recipes. Build the
debug app before inspecting bundled helper resources.

Manual running-app acceptance remains user-owned:

1. Open Neovim with at least two splits inside a tmux pane in Ibudo.
2. Confirm navigation across Neovim splits and tmux panes.
3. Restart Ibudo without sourcing tmux config, restarting Neovim, or killing the
   tmux server.
4. Wait for bounded automatic recovery.
5. Confirm navigation across the existing Neovim splits and tmux panes.
6. Repeat with Neovim instances in two different tmux panes and confirm the
   active tmux pane selects the correct instance.

## Completion Evidence

Completion must include:

- Focused automated results for provider cardinality, local-control trust,
  navigation selection, tmux recovery, and Neovim re-registration.
- Trace evidence from an app restart showing current tmux binding publication,
  Neovim re-registration, and subsequent `navigation.handled.nvim_split`.
- Scope evidence showing no config mutation, persisted live provider state,
  remote helper work, control-mode substrate, or navigation-semantic expansion.
- User-owned running-app acceptance result recorded separately from automated
  verification.
