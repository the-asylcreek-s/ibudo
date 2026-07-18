# Ibudo Tmux And Nvim Restart Rebinding Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Make `ibudo-tmux` and an already-running Neovim inside persistent tmux automatically bind to the current Ibudo app boot after an app restart, without tmux config reload, tmux server termination, or Neovim restart.

**Architecture:** Keep app boot and context generation as freshness boundaries while separating durable producer identity from the replaceable Ibudo route. Add an epoch-safe tmux recovery lease, let `ibudo.nvim` discover the current pane-scoped binding and re-register its existing instance, and store one Neovim owner per nested tmux surface while preserving a single active-provider projection for current consumers.

**Tech Stack:** Swift 6, SwiftPM module tests, XCTest component tests, XcodeGen, POSIX shell and tmux 3.7b plugin hooks/options, Lua/Neovim `vim.uv` or argv-based asynchronous process execution, Unix local-control sockets, runtime NDJSON traces.

**Source Spec:** `docs/specs/2026-07-15-ibudo-tmux-nvim-restart-rebinding-design.md`

---

## Repo Reconciliation

- Verified: this is a local Terminal Context follow-up routed through completed `command-system.05`, `terminal-context.03`, `terminal-context.04`, `terminal-context.05`, and restored pane identity from `storage-restore.03`. No existing catalog task explicitly owns local helper re-registration after app restart.
- Verified: `TerminalContextProviderStore` currently stores `[PaneContentID: NvimTerminalContextProviderSnapshot]`; registration replaces the sole record for an Ibudo pane.
- Verified: `NvimTerminalContextProviderSnapshot` carries `tmuxPaneID` but no tmux server or client proof.
- Verified: `LocalControlNvimRegistrationPayload` has no nested tmux identity; `LocalControlTerminalContextLifecycle` currently backfills the Ibudo-pane-level active tmux pane.
- Verified: `TerminalToolRuntimeState` merges one tmux identity hint into the singleton Neovim provider. This must become explicit surface registration rather than current-pane backfill for new helpers.
- Verified: navigation already checks that the Neovim provider's tmux pane matches the visible tmux pane and that the current command is Neovim.
- Verified: `context.current` returns the current context generation, and ordinary Neovim registration still validates app boot, restored pane address, source instance, and context generation. No new stale-boot bypass or endpoint intent is needed.
- Verified: `ibudo.nvim` snapshots `IBUDO_*` during `setup()`, keeps one process-lifetime instance ID and RPC socket, heartbeats every five seconds, and retries only context-generation mismatch.
- Verified: `ibudo-tmux` owns bounded per-client and per-pane option aliases. Its heartbeat uses one lease and stops after three endpoint failures; client hooks or plugin reload currently wake it.
- Verified: tmux hook installation already covers attach, active-client, session, window, and pane lifecycle. Recovery must extend this lifecycle rather than add status-line polling.
- Verified: bundled helpers are resources through the `Ibudo/tool-integrations` folder membership in `project.yml`. New files there require a debug-app rebuild but no new resource declaration.
- Verified: new Swift source files under existing target roots require `just generate` so `Ibudo.xcodeproj` membership is regenerated. SwiftPM tests under existing test-target folders do not require `Package.swift` changes.
- Verified test selectors: `LocalControlEndpointTests`, `RuntimeLaunchBootstrapNavigationTests`, `RuntimeLaunchBootstrapNvimTests`, `RuntimeLaunchBootstrapTmuxTests`, and `RuntimeLaunchBootstrapTraceTests` belong to `IbudoComponentTests`.
- Verified: `scripts/ibudo-tmux-smoke.sh` already exercises mapping aliases, heartbeat leases, failure shutdown, hook/reload recovery, multiple clients, unregister, and unsupported surfaces.
- Verified: `scripts/ibudo-nvim-smoke.lua` is the existing headless Neovim integration seam.
- Current worktree contains unrelated untracked `.superpowers/`; preserve it and do not stage, modify, or delete it.
- The source spec is approved but uncommitted. Do not commit the spec, plan, implementation, generated project, or evidence unless the user explicitly requests a commit.

## Local Command Policy

- Run Swift, SwiftPM, SwiftLint, XcodeGen, Xcode, and any wrapping `just` recipes outside the sandbox.
- Use the shared DerivedData path and serial Xcode test settings supplied by `justfile`.
- Keep `-enableCodeCoverage NO`; use `just focused-test` for component selectors.
- Prefer focused SwiftPM targets and component selectors while iterating. The final verification set is defined below.
- After adding Swift source files, run `just generate`; do not hand-edit `Ibudo.xcodeproj/project.pbxproj`.
- Before completion, run `swiftlint lint --no-cache --only-rule file_length` across the repository. Do not suppress or reconfigure the rule.
- `ResolvedTerminalContextContracts.swift`, `LocalControlDecoding.swift`, and `LocalControlTerminalContextLifecycle.swift` are already large. If the file-length gate would error, split only a cohesive identity, registry, or lifecycle responsibility into a properly owned file.
- Do not put reusable build state in `/private/tmp`. Remove disposable `/private/tmp/ibudo-*` artifacts created during verification.
- Manual running-app acceptance belongs to the user. Automated evidence must not claim that acceptance on the user's behalf.

## File / Ownership Map

- Create: `IbudoCore/TerminalContext/NvimTerminalSurfaceIdentity.swift`
  Preferred shape; adapt the filename if current Core naming suggests a clearer cohesive home. Owns bounded local-versus-tmux Neovim surface identity values without app runtime behavior.
- Modify: `IbudoCore/TerminalContext/ResolvedTerminalContextContracts.swift`
  Adds the optional explicit tmux surface identity to `NvimTerminalContextProviderSnapshot` while preserving decoding defaults for older snapshots/tests.
- Modify: `IbudoCommands/LocalControl/LocalControlProtocolModels.swift`
  Extends Neovim registration and freshness payloads with optional nested tmux identity, preferably reusing `LocalControlTmuxIdentityPayload` rather than duplicating fields.
- Modify: `IbudoCommands/LocalControl/LocalControlDecoding.swift`
  Decodes and bounds the optional identity for registration, update, heartbeat, and unregister without adding a new endpoint intent.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ResolvedTerminalContextContractSwiftPMTests.swift`
  Proves bounded Codable/default behavior for local and tmux-nested Neovim providers.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlEnvelopeSwiftPMTests.swift`
  Proves lifecycle payload decoding, malformed identity rejection, and older-helper compatibility.
- Create: `IbudoPaneRuntime/TerminalContext/NvimTerminalContextProviderRegistry.swift`
  Preferred cohesive boundary. Owns surface keys, per-surface instance replacement, lifecycle mutation, and active-provider projection inputs.
- Modify: `IbudoPaneRuntime/TerminalContext/TerminalContextProviderStore.swift`
  Replaces singleton Neovim storage with registry ownership while preserving the public snapshot and generation contract.
- Modify: `IbudoPaneRuntime/TerminalContext/TerminalContextResolver.swift`
  Continues consuming one projected active provider and existing nvim-over-tmux-over-shell precedence.
- Create/Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/NvimTerminalContextProviderRegistrySwiftPMTests.swift`
  Proves multi-pane cardinality, exact-instance lifecycle, active projection, cleanup, and legacy local behavior.
- Modify/Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/TerminalContextResolverSwiftPMTests.swift`
  Preserves resolver precedence and fallback behavior with hidden or stale nested providers.
- Create: `Ibudo/LocalControl/LocalControlNvimTmuxIdentityValidator.swift`
  Preferred shape; adapt if a small extension of an existing tmux identity validator is cohesive. Owns app-side verification of explicit Neovim tmux server/pane facts against the current route and bounded live tmux inventory.
- Modify: `Ibudo/LocalControl/LocalControlTerminalContextLifecycle.swift`
  Routes registration, update, heartbeat, and unregister through exact surface identity and instance checks.
- Modify: `Ibudo/Runtime/TerminalToolRuntimeState.swift`
  Removes new-helper current-pane backfill, threads surface identity through store mutations, and preserves legacy fallback only when unambiguous.
- Modify: `Ibudo/Runtime/TerminalToolRuntimeCoordinator+ProviderLifecycle.swift`
  Threads surface identity through provider lifecycle callbacks and context refresh.
- Modify: `Ibudo/RuntimeComposition/RuntimePersistenceComposition.swift`
  Wires the new lifecycle/validation closures without persisting live provider state.
- Modify: `IbudoTests/LocalControlEndpointTests+Support.swift`
  Updates the test bridge for surface-keyed lifecycle operations and bounded tmux identity validation.
- Modify/Test: `IbudoTests/LocalControlEndpointTests+NvimLifecycle.swift`
  Proves current-boot re-registration, multi-surface ownership, stale/mismatched rejection, and runtime-only reconstruction.
- Modify: `Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux`
  Owns epoch option defaults, atomic mapping publication, lifecycle wakeups, and the read-only pane binding query.
- Modify: `Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh`
  Owns register/update sync after a current mapping is published and the transition back to normal heartbeat.
- Modify: `Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh`
  Keeps normal heartbeat failure shutdown and hands eligible mappings to recovery instead of becoming permanently inert.
- Create: `Ibudo/tool-integrations/ibudo-tmux/scripts/recovery.sh`
  Preferred cohesive boundary. Owns one recovery lease per producer, capped retry, epoch checks, suspension, and cancellation.
- Modify: `Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh`
  Cancels recovery and prevents detached/dead producers from being recreated.
- Modify/Test: `scripts/ibudo-tmux-smoke.sh`
  Proves no-source recovery, epoch safety, bounded scheduling, attach wakeup, identity query validation, and permanent-loss behavior.
- Create: `Ibudo/tool-integrations/ibudo.nvim/lua/ibudo/recovery.lua`
  Preferred cohesive boundary. Owns single-flight discovery/rebind state, asynchronous argv execution, staged candidate bindings, capped retry, and cancellation.
- Modify: `Ibudo/tool-integrations/ibudo.nvim/lua/ibudo/init.lua`
  Integrates recovery with socket roundtrips and lifecycle payloads while keeping the instance ID and RPC server stable.
- Modify/Test: `scripts/ibudo-nvim-smoke.lua`
  Proves same-process candidate discovery, current-context registration, atomic route commit, stale-env rejection, cancellation, and native fallback.
- Modify: `Ibudo/Runtime/TerminalToolRuntimeCoordinator+NvimTargeting.swift`
  Resolves only the active projected provider for file and action RPC.
- Modify: `Ibudo/Runtime/TerminalToolRuntimeCoordinator+NvimNavigation.swift`
  Preserves current-command and visible-tmux-pane checks using the projected matching provider.
- Modify: `Ibudo/Runtime/TerminalToolRuntimeCoordinator+NvimActions.swift`
  Prevents hidden providers from receiving file RPC.
- Modify: `Ibudo/Nvim/NvimRuntimeTraceRecorder.swift`
  Adds bounded Neovim rebind lifecycle traces.
- Modify: `Ibudo/Tmux/TmuxRuntimeTraceRecorder.swift`
  Adds bounded tmux recovery lifecycle traces.
- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapNavigationTests+NvimSource.swift`
  Proves `%3`/`%7` active-provider switching and hidden-instance non-routing.
- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapNvimTests.swift`
  Proves target selection and same-process re-registration behavior at runtime composition level.
- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapTraceTests+TmuxAndNvim.swift`
  Proves required recovery event names and redaction.
- Modify: `Ibudo/tool-integrations/ibudo.nvim/README.md`
  Documents automatic same-process recovery and diagnostic/manual boundaries.
- Modify: `Ibudo/tool-integrations/ibudo-tmux/README.md`
  Documents automatic runtime recovery versus actual config reload.
- Generated: `Ibudo.xcodeproj/project.pbxproj`
  Regenerate through `just generate` after adding Swift source files.
- Create after implementation evidence is complete: `docs/specs/2026-07-15-ibudo-tmux-nvim-restart-rebinding-completion.md`
  Records automated evidence and the separately reported user-owned running-app result.
- Modify only after automated evidence and user-owned running-app acceptance are both complete: `docs/specs/2026-06-02-ibudo-task-completion.md`
  Append this follow-up evidence to the relevant completed Terminal Context rows; do not change task status or unrelated entries while manual acceptance is pending.

## Explicit Non-Goals

- Do not change navigation order, direction semantics, edge handling, or keybindings.
- Do not add a new local-control endpoint intent, accept stale app boot, or weaken context-generation validation.
- Do not mutate user tmux, Neovim, shell, TPM, Home Manager, package-manager, or dotfile configuration.
- Do not make config sourcing unnecessary after the config itself changes.
- Do not kill or restart tmux/Neovim, create replacement panes/processes, use `send-keys`, inject terminal bytes, or scan process tables/sockets for adoption.
- Do not persist provider records, RPC addresses, app boot IDs, local-control socket paths, or helper recovery state in workspace/session storage.
- Do not use a per-user latest discovery record as tmux-pane ownership or silently choose between release and debug Ibudo instances.
- Do not support multiple owning Ibudo app instances or multiple concurrently routable Neovim instances for the same tmux server/pane surface.
- Do not implement remote SSH helper recovery, public CLI behavior, tmux control mode, a hidden tmux backend, status-line polling, or a new Neovim RPC transport.
- Do not change file routing behavior beyond selecting the correct existing active provider.
- Do not edit unrelated tests merely to satisfy `file_length`.

## Task 1: Add Explicit Neovim Surface Identity Contracts

**Goal:** Local-control and provider contracts can describe a local Neovim surface or an exact tmux server/pane surface without changing existing endpoint intent names.

**Files / Ownership:**

- Create: `IbudoCore/TerminalContext/NvimTerminalSurfaceIdentity.swift`
- Modify: `IbudoCore/TerminalContext/ResolvedTerminalContextContracts.swift`
- Modify: `IbudoCommands/LocalControl/LocalControlProtocolModels.swift`
- Modify: `IbudoCommands/LocalControl/LocalControlDecoding.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ResolvedTerminalContextContractSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlEnvelopeSwiftPMTests.swift`

**Contract Delta:**

- Represent two surface kinds: local Neovim in an Ibudo pane, and Neovim nested in a proven tmux server/pane.
- The nested identity carries bounded server identity, tmux pane ID, and current client proof facts needed for validation. The current client proof validates route ownership but is not the durable provider-store key.
- Registration, update, heartbeat, and unregister can carry the same optional nested identity.
- Prefer a nested `tmux_identity` object reusing `LocalControlTmuxIdentityPayload`; do not duplicate differently bounded field sets.
- Older payloads without nested identity continue to decode into the existing legacy/local surface path.
- Partial nested identity is invalid. Empty, oversized, control-character-containing, malformed server PID, non-`%` pane ID, or unsupported proof source fails decoding with existing stable invalid-payload behavior.
- `NvimTerminalContextProviderSnapshot` remains backward-decodable and gains only bounded identity state required for runtime projection.

**Required Evidence:**

- Add failing contract tests first for valid nested identity, local default, round-trip encoding, partial identity rejection, bounds, and older-payload compatibility.
- Run:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
```

- Expected passing evidence: both commands exit zero; no endpoint intent named `rebind` is added.

**Implementation Guidance:**

- Reuse `TmuxTerminalIdentityHint`, `TmuxClientSnapshot`, and `LocalControlTmuxIdentityPayload` semantics where they fit, but do not store app route fields in the durable surface identity.
- Keep wire keys snake_case and bounded by existing local-control limits.
- Keep raw socket paths out of diagnostics; their presence in same-user local-control identity payloads does not authorize routing by itself.

**Allowed Freedom:**

- Choose a smaller identity value composed from existing tmux contract types if that avoids duplication and preserves Codable/Sendable boundaries.
- Split decoding into a cohesive extension file if the repository file-length gate requires it.

**Do Not Change:**

- Endpoint schema version, existing intent raw values, allowlist behavior, provider freshness windows, or file/navigation capability raw values.

**Replan If:**

- The existing tmux payload cannot be reused without coupling Core to Commands or leaking app route fields into the provider key.

## Task 2: Replace Singleton Neovim Storage With Surface-Keyed Registry

**Goal:** Distinct Neovim instances in distinct tmux panes coexist under one Ibudo pane while existing consumers still receive one active provider.

**Files / Ownership:**

- Create: `IbudoPaneRuntime/TerminalContext/NvimTerminalContextProviderRegistry.swift`
- Modify: `IbudoPaneRuntime/TerminalContext/TerminalContextProviderStore.swift`
- Modify: `IbudoPaneRuntime/TerminalContext/TerminalContextResolver.swift`
- Create/Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/NvimTerminalContextProviderRegistrySwiftPMTests.swift`
- Modify/Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/TerminalContextResolverSwiftPMTests.swift`

**Contract Delta:**

- Key nested records by Ibudo `PaneContentID` plus durable tmux server proof plus tmux pane ID. Keep one local surface key for Neovim outside tmux.
- Store the owning Neovim instance ID in the provider snapshot. A registration replaces only the owner of the same surface.
- Update, heartbeat, and unregister mutate only the matching surface and instance; a late request from a replaced instance does nothing and does not advance generation.
- Registrations for `%3` and `%7` under the same Ibudo pane remain independent.
- `TerminalContextProviderStoreSnapshot.nvimProvider(for:)` remains the compatibility projection. When fresh tmux context exists, it returns only the provider matching the same server and visible active pane. Without tmux, it returns the local provider.
- If no fresh matching provider exists, return the existing not-registered/default value so resolver precedence falls back to tmux, shell, or requested cwd.
- Hidden providers remain registered and independently fresh but cannot become the projected provider until their tmux pane is visible.
- Removing an Ibudo pane removes every nested provider record for it.
- Provider registry state remains runtime-only and is never Codable session state.

**Required Evidence:**

- Add failing tests first for two tmux surfaces, same-surface replacement, wrong-instance update/heartbeat/unregister, active-pane switching, stale hidden provider, local surface behavior, generation changes, and pane cleanup.
- Run:

```sh
swift test --filter IbudoPaneRuntimeSwiftPMTests
```

- Expected passing evidence: the target exits zero; the old singleton replacement test is rewritten to assert replacement only within one surface.

**Implementation Guidance:**

- Keep raw registry cardinality private to `IbudoPaneRuntime`. Consumers should not choose among providers themselves.
- Derive active projection from the tmux provider already present in the same store snapshot, including server proof and `navigationEffectiveActivePaneID`.
- Preserve generation behavior: advance only when observable provider state changes.

**Allowed Freedom:**

- The registry may be a dedicated value type or private nested dictionaries if tests keep ownership clear.
- Add an SPI inspection helper only if tests cannot prove cardinality through public lifecycle/projection behavior.

**Do Not Change:**

- Cwd precedence, provider stale normalization, tmux provider storage, workspace persistence, or pane cleanup ownership.

**Replan If:**

- Active projection cannot distinguish tmux servers with current provider facts; return to Task 1 and strengthen only the missing durable server identity.

## Task 3: Validate And Route Surface-Keyed Neovim Lifecycle

**Goal:** The current app accepts re-registration for an existing live Neovim only when its explicit tmux surface belongs to the addressed restored Ibudo pane and current tmux route.

**Files / Ownership:**

- Create: `Ibudo/LocalControl/LocalControlNvimTmuxIdentityValidator.swift`
- Modify: `Ibudo/LocalControl/LocalControlTerminalContextLifecycle.swift`
- Modify: `Ibudo/Runtime/TerminalToolRuntimeState.swift`
- Modify: `Ibudo/Runtime/TerminalToolRuntimeCoordinator+ProviderLifecycle.swift`
- Modify: `Ibudo/RuntimeComposition/RuntimePersistenceComposition.swift`
- Modify: `IbudoTests/LocalControlEndpointTests+Support.swift`
- Modify/Test: `IbudoTests/LocalControlEndpointTests+NvimLifecycle.swift`

**Contract Delta:**

- Registration/update use explicit helper-reported tmux identity when present; app-level active-pane backfill must not overwrite it.
- Validate that the tmux server belongs to the current addressed Ibudo route, the client proof matches the owning client, and the advertised tmux pane exists on that server. A hidden but existing pane is valid even when it is not active.
- `context.current` followed by ordinary current-boot `tool_context.nvim.register` is the re-registration handshake. Do not add `tool_context.nvim.rebind` or accept old boot identity.
- Heartbeat and unregister resolve the exact registered surface and instance. A valid instance in `%3` cannot mutate the `%7` record.
- A second valid registration in another tmux pane no longer returns `nvim_instance_mismatch` merely because the Ibudo pane already has a provider.
- Missing explicit identity from an older helper may use the legacy singleton/backfill path only when it is unambiguous; it cannot replace or claim an explicit nested surface record.
- SSH panes, missing restored panes, wrong app boot, wrong context generation, wrong server/pane, wrong proof, wrong instance, ambiguous ownership, and cross-app route remain rejected without provider mutation.
- The app registry starts empty after restart and is reconstructed only by accepted lifecycle registration.

**Required Evidence:**

- Add failing component tests first for current-boot registration into `%3` and `%7`, independent heartbeat/unregister, same-surface replacement, hidden-pane validation, stale boot, wrong proof/server/pane, missing pane, SSH pane, and legacy ambiguity.
- Run:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
```

- Expected passing evidence: the selector exits zero; rejected requests preserve prior registry generation and provider projection.

**Implementation Guidance:**

- Inject a narrow validator closure/value into local-control lifecycle rather than letting decoding or the provider store execute tmux commands.
- Reuse existing tmux identity registry and bounded direct tmux query/runner seams. Validation may prove membership in the owned server without changing active selection.
- Keep query execution argv-based and side-effect-free.
- Split cohesive Neovim validation from `LocalControlTerminalContextLifecycle.swift` if required by `file_length`.

**Allowed Freedom:**

- Validation can return a normalized surface identity or a stable diagnostic result, provided local control owns final error mapping.
- Exact internal diagnostic nesting may reuse current tmux identity codes where meaning is unchanged.

**Do Not Change:**

- App boot freshness, context-generation semantics, same-user socket checks, helper source allowlist, tmux selection, or action routing.

**Replan If:**

- Proving a hidden pane requires a new persistent tmux client, control-mode connection, or broad tmux topology model. Use the existing bounded query surface or narrow the validation seam before proceeding.

## Task 4: Add Epoch-Safe Tmux Recovery And Pane Binding Query

**Goal:** `ibudo-tmux` automatically republishes and registers a current binding after Ibudo becomes ready, while normal heartbeat still stops after repeated failure.

**Files / Ownership:**

- Modify: `Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux`
- Modify: `Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh`
- Modify: `Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh`
- Create: `Ibudo/tool-integrations/ibudo-tmux/scripts/recovery.sh`
- Modify: `Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh`
- Modify/Test: `scripts/ibudo-tmux-smoke.sh`

**Contract Delta:**

- Add a binding epoch committed after the complete per-client mapping tuple is staged. All background sync, heartbeat, recovery, and unregister work carries the observed epoch and ignores completion from an older epoch.
- Serialize mapping replacement per producer. The implementation may use tmux locks or an equivalent option/lease protocol, but every exit path must release ownership safely.
- Keep the three-failure normal-heartbeat stop. At that boundary, an eligible mapped attached client enters one recovery lease instead of permanent inertness.
- Recovery is distinct from heartbeat: client hooks wake it immediately; a cancellable low-rate retry is the lost-event path and schedules no more than one job per producer.
- Cap retry so a ready binding is attempted within 15 seconds. Backoff may include bounded jitter without exceeding that cap.
- Suspend recovery when no eligible attached client or current bounded identity exists. Attach/active/session hooks may wake it later.
- Cancel recovery on disable, unload, detach, unregister, pane/session death, or permanent producer loss.
- On recovery, resolve identity from the actual supported attached Ibudo client, atomically publish the current route, run the existing register path, and resume normal heartbeat only after acknowledgement.
- Add a versioned, bounded, read-only pane binding query, conceptually `ibudo.tmux identity --pane %N`. It returns only a complete mapping whose tmux server and pane match the caller.
- Prefer versioned JSON because Neovim already has JSON decoding; adapt to the existing Ruby/shell serializer if another bounded format is demonstrably safer. The wire format must be smoke-tested as a contract.
- Query output contains the binding epoch, current Ibudo route, tmux server identity, current client proof, and requested tmux pane. It never appears in trace or tmux diagnostics.
- Missing, partial, stale, wrong-server, wrong-pane, malformed, oversized, or ambiguous mappings fail closed with no output suitable for adoption.
- Unsupported/unprobeable tmux surfaces still install no hooks, heartbeat, sync, or recovery lease.

**Required Evidence:**

- Add failing smoke cases first for endpoint unavailable at load then ready, no source-file recovery, one recovery lease, retry cap, stale epoch completion, attach wakeup, detach suspension, permanent loss, validated identity output, malformed mapping rejection, and repeated load idempotence.
- Run during the red and green steps:

```sh
sh -n Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/recovery.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh
ruby -c Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux
scripts/ibudo-tmux-smoke.sh
```

- Expected passing evidence: syntax commands exit zero, Ruby prints `Syntax OK`, smoke prints `ibudo-tmux smoke passed`, and its cleanup leaves no disposable tmux server.

**Implementation Guidance:**

- Reuse the existing client proof, primary/tty/pane aliases, heartbeat lease, supported-surface gates, and bounded option helpers.
- Treat the app route as replaceable and tmux server/pane producer proof as durable. Do not infer freshness by reading an old client process environment.
- Pass current values explicitly through options/arguments; `run-shell` session environment is not a rebind authority.
- Write boot/epoch commit state last so readers cannot observe a new epoch with a partial old tuple.

**Allowed Freedom:**

- Recovery may live in `heartbeat.sh` if it remains a clearly separate state machine and the file stays understandable; the dedicated script is preferred.
- Exact option names may follow existing proof-scoped naming.

**Do Not Change:**

- Hook index compatibility, missing-identity no-op behavior, manual bootstrap diagnostic path, tmux selection, user config, status line, or remote behavior.

**Replan If:**

- A current binding cannot be associated with one actual attached client without adopting a global/latest endpoint or scanning unrelated processes.

## Task 5: Add Same-Process Neovim Re-registration

**Goal:** A running Neovim inside tmux discovers the current pane binding, registers its existing instance against the new app boot, and resumes normal lifecycle without restart.

**Files / Ownership:**

- Create: `Ibudo/tool-integrations/ibudo.nvim/lua/ibudo/recovery.lua`
- Modify: `Ibudo/tool-integrations/ibudo.nvim/lua/ibudo/init.lua`
- Modify/Test: `scripts/ibudo-nvim-smoke.lua`

**Contract Delta:**

- Keep the current process-lifetime Neovim instance ID and RPC socket across app route changes.
- Trigger recovery on endpoint connection failure, app-boot mismatch, pane stale/missing, `nvim_instance_mismatch` after a new boot, or repeated lifecycle failure proving the route is no longer current.
- Keep context-generation mismatch on its existing fast refresh path when the app boot is unchanged.
- Use inherited `TMUX_PANE` and tmux server identity as the durable discovery seed. Never adopt stale `IBUDO_*` as authority.
- Invoke the pane binding query asynchronously with an argv array. Use `vim.system` when supported by the repo's Neovim baseline or `vim.uv` spawn primitives; never interpolate a shell command.
- Validate the complete versioned binding and matching server/pane proof before attempting local control.
- Stage the candidate route separately. Clear candidate context generation, call candidate `context.current`, and send ordinary `tool_context.nvim.register` with the same instance/RPC address and explicit tmux identity.
- Commit Lua route state and `vim.env.IBUDO_*` atomically only after registration succeeds. A failed candidate leaves the prior active state unchanged and remains in recovery.
- Resume updates and five-second heartbeat only after acknowledged registration.
- Recovery is single-flight, cancellable, and capped so a ready binding is retried within 15 seconds. Repeated failures do not create overlapping timers/processes.
- Cancel on plugin unload, missing/dead tmux pane, or permanent producer loss. Clean up all timers, process handles, and candidate state.
- Native Neovim split movement and editing continue while Ibudo is absent. No helper call routes navigation through tmux.
- Neovim outside tmux keeps its existing lifecycle; no global endpoint adoption is added.

**Required Evidence:**

- Add failing headless cases first for endpoint A disappearing, stale env remaining, current binding B appearing, same instance/RPC registration, atomic state/env commit, retry/cancellation, malformed/wrong-pane binding, candidate registration rejection, unload, and no-tmux behavior.
- Run:

```sh
nvim --headless -u NONE -i NONE -n -S scripts/ibudo-nvim-smoke.lua +qa
```

- Expected passing evidence: the command exits zero, the fake endpoint records `context.current` followed by `tool_context.nvim.register`, later heartbeat uses the new boot, and the instance/RPC address is unchanged.

**Implementation Guidance:**

- Keep transport, request building, generation updates, and recovery orchestration separate. Pass small callbacks/dependencies into the recovery module rather than exposing all plugin state.
- Classify transient versus permanent failure explicitly. Transport unavailable and binding-not-ready retry; invalid ownership, missing producer, and unload stop.
- Ensure late callbacks check the recovery generation before mutating state.

**Allowed Freedom:**

- Exact module API and timer/backoff representation may follow current Lua style.
- Recovery diagnostics may be sent after registration or recorded app-side from lifecycle results; they must not require a new public command.

**Do Not Change:**

- Existing user commands, open-file behavior, navigation RPC behavior, default mappings, RPC wire transport, or source instance generation.

**Replan If:**

- The supported Neovim baseline has no safe asynchronous argv execution primitive or cannot query the owning tmux server without shell interpolation.

## Task 6: Route Active Providers And Add Recovery Observability

**Goal:** Runtime navigation, file actions, context resolution, and traces use only the visible recovered provider and expose why recovery succeeded or failed.

**Files / Ownership:**

- Modify: `Ibudo/Runtime/TerminalToolRuntimeCoordinator+NvimTargeting.swift`
- Modify: `Ibudo/Runtime/TerminalToolRuntimeCoordinator+NvimNavigation.swift`
- Modify: `Ibudo/Runtime/TerminalToolRuntimeCoordinator+NvimActions.swift`
- Modify: `Ibudo/Nvim/NvimRuntimeTraceRecorder.swift`
- Modify: `Ibudo/Tmux/TmuxRuntimeTraceRecorder.swift`
- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapNavigationTests+NvimSource.swift`
- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapNvimTests.swift`
- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapTraceTests+TmuxAndNvim.swift`

**Contract Delta:**

- Every existing runtime consumer obtains the active provider projection; no consumer scans raw registry records or picks the newest heartbeat.
- With active tmux `%3`, only `%3` receives navigation/file RPC. After switching to `%7`, only `%7` receives RPC.
- Keep the existing active-command Neovim check before navigation RPC.
- Hidden, stale, unavailable, wrong-server, or wrong-pane providers receive no RPC and fall back through existing tmux/Ibudo navigation and terminal-context precedence.
- Add the exact bounded events required by the spec:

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

- Attributes may include bounded reason, attempt, epoch, source instance, workspace/tab/Ibudo pane, tmux pane, and provider status.
- Never trace raw socket paths, complete environment, identity-query output, command output, RPC payloads, file contents, or credentials.
- Add an app-restart fixture: new runtime boot, restored same `PaneContentID`, empty provider registry, accepted same-process registration, then `navigation.handled.nvim_split` through the recovered active instance.
- Late old-boot lifecycle or mapping work remains rejected and does not produce a successful rebound event.

**Required Evidence:**

- Add failing tests first for `%3`/`%7` routing, hidden non-routing, empty-registry reconstruction, app restart, stale old callback, required event names, and redaction.
- Run:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNvimTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
```

- Expected passing evidence: all selectors exit zero; the recording RPC client shows only the visible instance; trace assertions contain required bounded attributes and no forbidden values.

**Implementation Guidance:**

- Preserve `TerminalToolRuntimeCoordinator` as routing owner and trace recorder types as formatting/redaction owners.
- Prefer changing the store snapshot projection once over adding repeated matching logic to navigation, file routing, and actions.
- Reuse current navigation diagnostics; recovery events supplement rather than rename existing handled/unavailable events.

**Allowed Freedom:**

- Split trace methods into cohesive extensions if file length or readability requires it.
- The app-restart fixture may use test clocks and fake endpoints rather than launching the real UI.

**Do Not Change:**

- Navigation ordering, RPC request formats unrelated to lifecycle identity, action IDs, file open modes, or user-visible UI.

**Replan If:**

- Existing consumers bypass the provider snapshot in a way that would require a new public registry API. Centralize projection first rather than exposing cardinality broadly.

## Task 7: Regenerate, Document, Verify, And Record Evidence

**Goal:** The bundled app contains the recovery helpers, user documentation states the correct manual boundary, and completion evidence is recorded without claiming user-owned UI acceptance.

**Files / Ownership:**

- Modify: `Ibudo/tool-integrations/ibudo.nvim/README.md`
- Modify: `Ibudo/tool-integrations/ibudo-tmux/README.md`
- Generated: `Ibudo.xcodeproj/project.pbxproj`
- Create after passing evidence: `docs/specs/2026-07-15-ibudo-tmux-nvim-restart-rebinding-completion.md`
- Modify after passing evidence: `docs/specs/2026-06-02-ibudo-task-completion.md`

**Contract Delta:**

- Tmux documentation distinguishes runtime rebinding from sourcing config after a config change.
- Manual bootstrap/source reload remains diagnostic fallback, not normal startup/restart procedure.
- Neovim documentation states that same-process recovery applies inside a supported `ibudo-tmux` binding and may be briefly unavailable while the app route converges.
- Documentation does not promise recovery after tmux server termination or support multiple Ibudo owners for one tmux pane.
- Regenerate the Xcode project after adding Swift files and build the debug app before inspecting bundled helper resources.
- Completion evidence records automated commands/results, required trace sequence, scope scans, and the user-owned manual result separately.
- The completion document may record passed automated evidence while manual acceptance remains explicitly pending. Do not append the follow-up to the completion tracker until the user reports running-app acceptance.

**Required Evidence:**

- Run the full final verification section below.
- Resolve the built app path from the same project, scheme, destination, and shared DerivedData, then assert the bundle contains:

```text
Contents/Resources/tool-integrations/ibudo-tmux/scripts/recovery.sh
Contents/Resources/tool-integrations/ibudo.nvim/lua/ibudo/recovery.lua
```

- Expected passing evidence: Xcode generation/build succeed, both resource files exist in `IbudoDebug.app`, and documentation contains no instruction to source config for ordinary app restart.

**Implementation Guidance:**

- Follow the existing completion-document evidence-map structure.
- Append the follow-up completion path to the existing `.03`, `.04`, and `.05` evidence cells only after their respective tmux, Neovim, and navigation evidence passes.
- Preserve unrelated worktree state and never stage `.superpowers/`.

**Allowed Freedom:**

- If implementation keeps recovery inside existing helper files, adjust bundle assertions to the actual files and document why no new resource exists.

**Do Not Change:**

- Catalog task definitions, task status, unrelated completion rows, ADRs, user config, or installation paths.

**Replan If:**

- Bundled resources differ from source after a successful debug build, or manual behavior still requires source/restart despite all simulated checks passing. Inspect runtime traces and treat the task as unresolved.

## Requirements Traceability

| Spec requirement | Plan ownership |
| --- | --- |
| No normal tmux source/reload after app readiness | Task 4 smoke and Task 7 manual boundary |
| Existing Neovim re-registers after app restart | Tasks 1, 3, and 5 |
| Existing split navigation resumes automatically | Tasks 2, 5, and 6 |
| Multiple Neovims in different tmux panes coexist | Tasks 1–3 and Task 6 |
| One owning Neovim per tmux pane | Tasks 2 and 3 |
| Current boot/context validation remains strict | Tasks 1, 3, and 5 |
| Binding epoch rejects late jobs | Task 4 and Task 6 integration |
| Retry is single-flight and ready binding retried within 15 seconds | Tasks 4 and 5 |
| Missing producers are not recreated | Tasks 4 and 5 |
| Hidden providers receive no navigation/file RPC | Tasks 2 and 6 |
| Native terminal/tmux/Neovim behavior survives app absence | Tasks 3–6 |
| Required bounded diagnostics and trace evidence | Task 6 |
| No persistence, global latest adoption, remote work, config mutation, or navigation expansion | Explicit non-goals and final scope scans |
| User-owned running-app acceptance | Task 7 and final manual checklist |

## Final Verification

Run from `/Users/asyl/Documents/ibudo` using the required outside-sandbox Swift/Xcode execution environment.

Project generation and whitespace:

```sh
just generate
git diff --check
```

Helper syntax and smoke:

```sh
sh -n Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/recovery.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh
sh -n scripts/ibudo-tmux-smoke.sh
ruby -c Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux
scripts/ibudo-tmux-smoke.sh
nvim --headless -u NONE -i NONE -n -S scripts/ibudo-nvim-smoke.lua +qa
```

If Task 4 or Task 5 keeps a cohesive recovery state machine in an existing helper file, omit only the corresponding new-file syntax assertion and use the actual file in bundle inspection; keep every behavioral smoke assertion unchanged.

Pure module suites:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
```

Focused component suites:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNvimTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
```

Swift file-length gate and debug bundle:

```sh
swiftlint lint --no-cache --only-rule file_length
just build-debug-app
```

Resolve and inspect the built app without copying or replacing `/Applications`:

```sh
target_build_dir="$(xcodebuild -project Ibudo.xcodeproj -scheme IbudoDebug -destination 'platform=macOS,arch=arm64' -derivedDataPath ~/Library/Developer/Xcode/DerivedData/ibudo-dev -showBuildSettings | sed -n 's/^[[:space:]]*TARGET_BUILD_DIR = //p' | head -n 1)"
full_product_name="$(xcodebuild -project Ibudo.xcodeproj -scheme IbudoDebug -destination 'platform=macOS,arch=arm64' -derivedDataPath ~/Library/Developer/Xcode/DerivedData/ibudo-dev -showBuildSettings | sed -n 's/^[[:space:]]*FULL_PRODUCT_NAME = //p' | head -n 1)"
app_path="$target_build_dir/$full_product_name"
test -d "$app_path"
test -f "$app_path/Contents/Resources/tool-integrations/ibudo-tmux/scripts/recovery.sh"
test -f "$app_path/Contents/Resources/tool-integrations/ibudo.nvim/lua/ibudo/recovery.lua"
```

If recovery remains in existing helper files, replace only the final two assertions with assertions for the actual bundled files named in the implementation evidence.

Scope scans, limited to production/test/config surfaces so the approved spec and plan do not create false positives:

```sh
rg -n "send-keys|split-window|new-session|new-window|kill-server|control.?mode|status-right|#\\(" Ibudo/tool-integrations/ibudo-tmux Ibudo/tool-integrations/ibudo.nvim Ibudo/LocalControl Ibudo/Runtime IbudoPaneRuntime IbudoCore IbudoCommands scripts
rg -n "tool_context\\.nvim\\.rebind|nvimRebind" Ibudo IbudoCore IbudoCommands IbudoPaneRuntime SwiftPMTests IbudoTests scripts
rg -n "IBUDO_(SOCKET_PATH|APP_BOOT_ID)|rpcAddress|nvimProviders" Ibudo/SessionPayloads.swift IbudoStorage
rg -n "endpoint\\.json|LocalControlDiscovery" Ibudo/tool-integrations/ibudo.nvim Ibudo/tool-integrations/ibudo-tmux
git status --short
```

Interpret expected existing matches rather than requiring every scan to be empty. Block completion on newly introduced process creation, control-mode/status polling, stale-boot rebind intent, persisted live identity, or per-user latest-endpoint adoption.

Required trace evidence from an automated restart fixture or user-owned running app:

```text
terminal.context.tmux.recovery_started
terminal.context.tmux.rebound
terminal.context.nvim.rebind_started
terminal.context.nvim.rebound
navigation.handled.nvim_split
```

The trace sequence must use the new app boot and restored pane identity and must contain no raw socket path or complete binding payload.

Manual running-app checklist for the user:

1. Open Neovim with two splits inside a tmux pane in Ibudo.
2. Confirm navigation across Neovim splits and tmux panes.
3. Restart Ibudo without sourcing tmux config, restarting Neovim, or killing tmux.
4. Wait for bounded automatic recovery.
5. Confirm the existing Neovim splits navigate again.
6. Repeat with Neovim in two tmux panes and confirm the active pane selects the correct instance.

Record this result as user-owned. Do not substitute automated fixtures, a successful build, or trace-only evidence for the user's running-app acceptance.
