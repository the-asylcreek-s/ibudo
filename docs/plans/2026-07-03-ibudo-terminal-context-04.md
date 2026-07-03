# Ibudo Terminal Context 04 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Implement `terminal-context.04` by adding trusted `ibudo.nvim` registration, nvim provider freshness, and file routing between Ibudo and the registered nvim instance.

**Architecture:** Extend the existing terminal-context provider model, local-control endpoint, and file-preview action path instead of creating a parallel integration stack. `ibudo.nvim` is the only trusted nvim source; Ibudo records bounded provider state, uses the resolver for precedence, opens app-initiated files through the registered plugin RPC address, and routes nvim-originated preview requests through `file_preview.open`.

**Tech Stack:** Swift 6, SwiftPM module tests, XCTest component tests, XcodeGen `project.yml`, Foundation/Darwin local-control socket plumbing, Lua nvim plugin resource, Ibudo `just` recipes.

**Source Spec:** `docs/specs/2026-07-03-ibudo-terminal-context-04-design.md`

---

## Repo Reconciliation

- Verified: the unstaged source spec is `docs/specs/2026-07-03-ibudo-terminal-context-04-design.md` and maps to catalog task `terminal-context.04: nvim Trusted Context And File Routing`.
- Verified: `docs/specs/2026-06-02-ibudo-task-catalog.md` defines `.04` as depending on `terminal-context.02`, `command-system.05`, and `file-preview.02`; `docs/specs/2026-06-02-ibudo-task-completion.md` marks those prerequisites complete and `.04` not started.
- Verified: `.04` unblocks `terminal-context.05` and `composer.04`; this plan does not implement either downstream task.
- Verified: ADR 27 requires plugin-first nvim trust, nvim cwd precedence over tmux/shell/requested cwd, no blind nvim socket scanning, scoped nvim capabilities, and explicit unavailable reasons for untrusted file routing.
- Verified: ADR 28 keeps the local integration endpoint narrow and separate from the public `ibudo` CLI; nvim-originated file-pane requests use the endpoint because the request starts inside nvim and targets Ibudo-owned UI.
- Verified: `NvimTerminalContextProviderSnapshot` exists in `IbudoCore/TerminalContext/ResolvedTerminalContextContracts.swift` with status, focused file path, working directory, tool context, capabilities, and unavailable reasons. It does not yet carry instance identity, bounded buffers, registered RPC address, last-seen time, or stale deadline.
- Verified: `TerminalContextProviderStore` exists in `IbudoPaneRuntime/TerminalContext/TerminalContextProviderStore.swift`, stores nvim providers by `PaneContentID`, exposes SPI writer methods, and advances a generation on mutations.
- Verified: `TerminalContextResolver` already chooses nvim provider cwd before tmux, shell, and requested cwd for local terminal panes, and marks nvim not applicable for SSH terminal panes.
- Verified: `LocalControlEnvelope.swift` supports helper sources, app boot ID, context generation, origin handles, endpoint intents, and action intents. Existing endpoint intents are `app.ping`, `app.identify`, `app.capabilities`, and `context.current`.
- Verified: `LocalControlActionAllowlist` is explicit and currently does not include nvim endpoint intents or `tool.nvim.*` action IDs.
- Verified: `LocalControlEndpoint.contextBody` returns `resolved_terminal_context` with cwd source, provider statuses, and unavailable reasons.
- Verified: `LocalControlTargetResolver` validates app boot, context generation, and origin pane freshness. The two-second focused-pane freshness window remains specific to origin-pane actions.
- Verified: `RuntimeLaunchBootstrap` already has `recordNvimTerminalContextProvider(_:for:)`, `terminalContextProviderSnapshot()`, provider mutation refresh, command palette refresh, and terminal-context trace recording.
- Verified: `FilePreviewActionHandlers`, `file_preview.open`, `LocalFileLocation`, and `WorkspaceTabStore.createOrFocusLocalFilePreviewPane` already implement local preview create-or-focus behavior. `.04` routes through these surfaces instead of changing preview rendering.
- Verified: `Package.swift` uses folder-based SwiftPM test target membership. `project.yml` uses explicit source lists for Xcode component/unit tests, and app resources currently include `Assets.xcassets` and `shell-integration`; no `Ibudo/tool-integrations` resource folder exists yet.

## Local Command Policy

- Do not commit unless the user explicitly requests it.
- Use repo `just` recipes for Xcode workflows so shared DerivedData, serial testing, and `-enableCodeCoverage NO` are preserved.
- Run SwiftPM checks with `swift test --filter <TargetOrSuite>` or `just swiftpm-test`; prefer focused filters while iterating.
- Run Xcode-focused checks with `just focused-test <scheme> <test-selector>`.
- Run `just generate` after adding Xcode test files, changing `project.yml`, or adding app resource membership.
- Do not put reusable build state under `/private/tmp`; remove disposable `/private/tmp/ibudo-*` artifacts created during verification.

## File / Ownership Map

- Modify: `IbudoCore/TerminalContext/ResolvedTerminalContextContracts.swift`
  Owns the extended nvim provider snapshot, nvim open mode/capability values, stable unavailable reasons, and source-compatible defaults.
- Create: `IbudoCore/TerminalContext/NvimTrustedFilePolicy.swift`
  Preferred shape; adapt to existing file organization if a smaller extension is clearer. Owns pure trusted local path checks for nvim cwd, workspace root, current file, and bounded buffers.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ResolvedTerminalContextContractSwiftPMTests.swift`
  Proves nvim provider Codable/default behavior, freshness fields, bounded buffers, RPC address storage, open mode raw values, and trusted path policy.
- Modify: `IbudoPaneRuntime/TerminalContext/TerminalContextProviderStore.swift`
  Owns register/update/heartbeat/unregister storage behavior keyed by pane and instance.
- Modify: `IbudoPaneRuntime/TerminalContext/TerminalContextResolver.swift`
  Owns stale nvim normalization and fallback to tmux, shell, or requested cwd.
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/TerminalContextResolverSwiftPMTests.swift`
  Proves fresh nvim precedence, stale fallback, instance replacement, heartbeat freshness, unregister behavior, and SSH rejection boundaries.
- Modify: `IbudoCommands/LocalControl/LocalControlEnvelope.swift`
  Owns nvim endpoint intent decoding and bounded endpoint payload values.
- Modify: `IbudoCommands/LocalControl/LocalControlAllowlist.swift`
  Owns `.04` nvim endpoint-intent and action allowlist additions.
- Modify: `IbudoCommands/LocalControl/LocalControlErrors.swift`
  Owns stable response mapping for nvim unavailable, stale, invalid, timeout, and RPC failure cases.
- Create: `IbudoCommands/Nvim/NvimActionHandlers.swift`
  Preferred shape; adapt to existing command grouping. Owns action descriptors and injected app/runtime closures for `tool.nvim.open_file` and `tool.nvim.open_file_in_ibudo`.
- Modify: `IbudoCommands/BuiltInActions.swift`
  Registers the two nvim action descriptors.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlEnvelopeSwiftPMTests.swift`
  Proves nvim endpoint intent payload decoding, source bounds, missing instance rejection, and stable envelopes.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlAllowlistSwiftPMTests.swift`
  Proves only the `.04` nvim intents and action IDs are added.
- Create: `SwiftPMTests/IbudoCommandsSwiftPMTests/NvimActionSwiftPMTests.swift`
  Proves descriptor shape, mode validation, path validation, availability, and injected handler dispatch.
- Modify: `Ibudo/LocalControl/LocalControlEndpoint.swift`
  Owns endpoint-owned nvim register/update/heartbeat/unregister handling, context-generation responses, and nvim-to-Ibudo request response bodies.
- Modify: `Ibudo/LocalControl/LocalControlTargetResolver.swift`
  Owns source/origin validation reuse for nvim helper requests.
- Create: `Ibudo/Nvim/NvimRPCClient.swift`
  Preferred shape; adapt to existing app folder organization. Owns registered nvim RPC invocation behind an injectable client seam.
- Create: `Ibudo/Nvim/NvimRuntimeTraceRecorder.swift`
  Preferred shape; adapt to `TerminalContextTraceRecorder` if trace ownership stays cleaner there. Owns bounded nvim provider and file-routing runtime traces.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Wires nvim provider registration, action handlers, fakeable RPC client, local-control endpoint dependencies, provider cleanup, command palette refresh, and runtime traces.
- Test: `IbudoTests/LocalControlEndpointTests.swift`
  Proves endpoint registration/update/heartbeat/unregister, stale app boot/context, SSH rejection, source validation, provider mutation, and stable errors.
- Create: `IbudoTests/RuntimeLaunchBootstrapNvimTests.swift`
  Preferred shape; adapt to existing component-test files if smaller. Proves app-to-nvim RPC calls, nvim-to-Ibudo preview dispatch, duplicate preview focusing, and rejected request non-mutation.
- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapTraceTests.swift`
  Proves required nvim trace names and redacted attributes.
- Modify: `project.yml`
  Adds any new component test file and app resource membership for `Ibudo/tool-integrations`.
- Generated: `Ibudo.xcodeproj/project.pbxproj`
  Changes only through `just generate` when `project.yml` changes.
- Create: `Ibudo/tool-integrations/ibudo.nvim/`
  Hosts a manually loadable nvim Lua plugin resource. It is bundled as an app resource and is not installed into user config.
- Documentation closeout after implementation: `docs/specs/2026-07-03-ibudo-terminal-context-04-completion.md` and `docs/specs/2026-06-02-ibudo-task-completion.md`
  Records implementation evidence and links design, plan, and completion artifacts.

## Explicit Non-Goals

- Do not implement blind nvim socket discovery, process title inference, terminal byte injection, or current-command-string inference for nvim behavior.
- Do not mutate user nvim config, plugin manager files, shell startup files, or dotfiles.
- Do not implement a public `ibudo` CLI, parser, completions, packaging, help output, or human CLI command set.
- Do not implement tmux detection, tmux palette actions, tmux helpers, tmux navigation, or directional edge navigation.
- Do not implement line/column routing, selected-text transfer, raw buffer transfer, file contents transfer from nvim, or editor editing inside Ibudo.
- Do not implement Files sidebar/tree, file search, file watching, Composer chips, Git integration, file-preview rendering changes, or file-preview editing.
- Do not implement remote SSH nvim helpers, remote file preview, remote filesystem reads, or remote RPC routing.
- Do not persist nvim provider state, RPC addresses, buffer lists, file contents, raw RPC payloads, or helper credentials in session restore.
- Do not add a new SwiftPM target unless the existing module boundaries become incoherent and the reason is recorded before proceeding.

## Contract Values

Exact endpoint intents:

```text
tool_context.nvim.register
tool_context.nvim.update
tool_context.nvim.heartbeat
tool_context.nvim.unregister
```

Exact nvim action IDs:

```text
tool.nvim.open_file
tool.nvim.open_file_in_ibudo
```

Exact nvim open modes:

```text
current_window
vertical_split
horizontal_split
```

Exact nvim diagnostic detail codes:

```text
nvim_instance_missing
nvim_instance_stale
nvim_path_outside_trusted_context
nvim_rpc_unavailable
nvim_rpc_rejected
```

Exact required trace names:

```text
terminal.context.nvim.registered
terminal.context.nvim.updated
terminal.context.nvim.heartbeat
terminal.context.nvim.unregistered
terminal.context.nvim.stale
terminal.context.nvim.open_requested
terminal.context.nvim.open_succeeded
terminal.context.nvim.open_failed
terminal.context.nvim.file_preview_requested
terminal.context.nvim.file_preview_rejected
```

## Dangerous Operations

- Registration/update and file-routing requests validate source, app boot, workspace, tab, pane, instance, context generation, and local path before mutation.
- `tool_context.nvim.unregister` validates source, app boot, workspace, tab, pane, source tool, and matching instance; it does not require current context generation.
- Rejected registration, update, heartbeat, unregister, open-file, and file-preview requests must leave provider state, pane focus, preview panes, and terminal sessions unchanged.
- App-to-nvim RPC calls are external process calls. They must use the registered RPC address only, apply timeouts, return stable failure envelopes, and never mutate Ibudo panes on failure.
- Nvim-to-Ibudo preview requests can create or focus preview panes only after trusted source and trusted path validation pass. Failed validation must not create or focus panes.
- The bundled `ibudo.nvim` resource must not write to user config, install itself, alter keymaps automatically, or start background processes outside the nvim session.
- If implementation requires deletion, migration, process shutdown, persistent helper credentials, or filesystem writes outside bundling the plugin resource, stop and replan before changing code.

## Observability

- Emit the exact nvim trace names listed in this plan and the source spec.
- Trace attributes can include request ID, source tool, bounded instance ID, workspace ID, workspace tab ID, pane content ID, cwd source, provider status, open mode, capability names, control error code, and nested diagnostic code.
- Trace attributes must not include file contents, selected text, command output, raw nvim RPC payloads, unbounded buffer lists, credentials, token-like values, or arbitrary environment values.
- Normal terminal and nvim use must continue when registration, RPC, local control, or file routing is unavailable.

## Task 1: Nvim Provider Contracts And Trusted Path Policy

**Goal:** `IbudoCore` represents trusted nvim provider state and file-routing rules without changing runtime behavior.

**Files / Ownership:**

- Modify: `IbudoCore/TerminalContext/ResolvedTerminalContextContracts.swift`
- Create: `IbudoCore/TerminalContext/NvimTrustedFilePolicy.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ResolvedTerminalContextContractSwiftPMTests.swift`

**Contract Delta:**

- Extend `NvimTerminalContextProviderSnapshot` with source-compatible defaults for:
  - `instanceID`
  - `currentFilePath`
  - bounded `bufferFilePaths`
  - `rpcAddress`
  - supported open modes or capabilities for current window, vertical split, and horizontal split
  - `lastSeenAt`
  - `staleAfter`
- Preserve existing `focusedFilePath` and `workingDirectory` compatibility, or replace them only with defaulted Codable aliases that keep existing tests and persisted snapshots decoding.
- Add nvim open mode raw values exactly as `current_window`, `vertical_split`, and `horizontal_split`.
- Add capabilities for nvim file open modes without making capabilities bypass action availability or dispatcher validation.
- Add unavailable reasons or diagnostic mappers for missing instance, stale instance, untrusted path, unavailable RPC, and rejected RPC.
- Bound instance ID, RPC address, current file path, cwd, and buffer lists at contract or decode boundaries. Use the existing `TerminalContextProviderDetailLimits` unless tests prove a smaller nvim-specific bound is necessary.
- Trusted file path policy accepts a normalized local absolute path only when it is inside the registered nvim cwd, inside an accepted workspace root passed by the app context, exactly the registered current file, or exactly one bounded registered buffer.
- Trusted file path policy rejects remote, relative, empty, NUL-containing, non-normalized, and out-of-context paths without filesystem reads.
- Provider contracts must not store raw RPC payloads, file contents, selected text, command output, credentials, token-like values, or unbounded buffers.

**Required Evidence:**

- Before implementation, add focused SwiftPM tests that fail because the new fields, mode values, and trusted path policy do not exist.
- After implementation:

```sh
swift test --filter IbudoCoreSwiftPMTests
```

- Expected passing evidence: tests prove Codable/default behavior, stable mode raw values, bounded buffers, local absolute path validation, trusted cwd/root/current-file/buffer acceptance, out-of-context rejection, and source compatibility for existing `NvimTerminalContextProviderSnapshot` decoding.

**Implementation Guidance:**

- Follow the existing value-type style in `ResolvedTerminalContextContracts.swift` and `FilePreviewContracts.swift`.
- Prefer pure functions for path trust so command and app layers can share the same rules.
- Preferred shape; adapt to existing naming if clearer: `NvimOpenFileMode`, `NvimTerminalContextCapability`, and `NvimTrustedFilePolicy`.

**Allowed Freedom:**

- Split nvim-specific contracts into a separate file under `IbudoCore/TerminalContext/` if `ResolvedTerminalContextContracts.swift` becomes hard to scan.
- Keep `focusedFilePath` as an alias to current-file semantics when that reduces migration risk.

**Do Not Change:**

- Do not add dependencies from `IbudoCore` to app, pane runtime, diagnostics, or nvim Lua resources.
- Do not change file-preview read/render contracts.
- Do not add line/column fields.

**Replan If:**

- Trusted path validation cannot stay pure and local without filesystem or app-runtime state.
- Existing Codable compatibility for terminal-context snapshots would break without a migration or broader session change.

## Task 2: Local-Control Protocol And Nvim Allowlist

**Goal:** `IbudoCommands` can decode and authorize the `.04` nvim protocol surface without app runtime state.

**Files / Ownership:**

- Modify: `IbudoCommands/LocalControl/LocalControlEnvelope.swift`
- Modify: `IbudoCommands/LocalControl/LocalControlAllowlist.swift`
- Modify: `IbudoCommands/LocalControl/LocalControlErrors.swift`
- Create: `IbudoCommands/Nvim/NvimActionHandlers.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlEnvelopeSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlAllowlistSwiftPMTests.swift`
- Create: `SwiftPMTests/IbudoCommandsSwiftPMTests/NvimActionSwiftPMTests.swift`

**Contract Delta:**

- Decode endpoint-owned nvim intents with bounded payloads:
  - `tool_context.nvim.register`
  - `tool_context.nvim.update`
  - `tool_context.nvim.heartbeat`
  - `tool_context.nvim.unregister`
- Registration/update payloads carry cwd, current file, buffers, RPC address, and capabilities. Heartbeat carries identity and freshness. Unregister carries identity.
- Require `source.kind = helper`, `source.tool = nvim`, and non-empty bounded `source.instance_id` for nvim-specific endpoint intents and nvim-originated action requests.
- Preserve generic helper source support for existing `.05` endpoint intents and action IDs.
- Add allowlist entries for only these `.04` nvim action IDs:
  - `tool.nvim.open_file`
  - `tool.nvim.open_file_in_ibudo`
- Keep `file_preview.open` excluded from the generic local-control allowlist. Nvim-to-Ibudo preview routing is owned by `tool.nvim.open_file_in_ibudo`, which dispatches `file_preview.open` internally after nvim trust validation.
- Register action descriptors for `tool.nvim.open_file` and `tool.nvim.open_file_in_ibudo`.
- `tool.nvim.open_file` payload requires `path`, accepts optional `mode` defaulting to `current_window`, and accepts optional `pane_id` only to target an existing local terminal pane with registered nvim context.
- `tool.nvim.open_file_in_ibudo` payload accepts the plugin-resolved local absolute `path` and optional request source label from current buffer, selected/path-under-cursor, or explicit path. The label is diagnostic only and must not bypass validation.
- Map invalid mode, invalid path, missing instance, stale instance, out-of-context path, unavailable RPC, rejected RPC, and dispatch failures to stable local-control/action results.

**Required Evidence:**

- Add failing SwiftPM tests for nvim endpoint intent decoding, missing instance ID rejection, unsupported source tool rejection, bounded payload fields, action descriptor registration, mode validation, invalid path rejection, and allowlist inclusion/exclusion.
- After implementation:

```sh
swift test --filter IbudoCommandsSwiftPMTests
```

- Expected passing evidence: tests prove only the nvim intents/action IDs introduced by `.04` are added, `file_preview.open` remains excluded from generic helper dispatch, malformed nvim payloads return stable errors, and descriptor payload validation rejects invalid modes and paths.

**Implementation Guidance:**

- Keep endpoint-owned nvim registration/update/heartbeat/unregister separate from `ActionPayload`.
- Use injected closures in `NvimActionHandlers` the same way `FilePreviewActionHandlers` keeps runtime behavior out of `IbudoCommands`.
- Preferred shape; adapt to existing naming if clearer: `LocalControlNvimIntentPayload`, `NvimActionHandlers`, `NvimOpenFileRequest`, `NvimOpenInIbudoRequest`.

**Allowed Freedom:**

- Endpoint payload value types can live in `IbudoCommands/LocalControl` or `IbudoCommands/Nvim` as long as dependency direction stays unchanged.
- The action handlers can return `ActionDispatchResult.unavailable` or `.failed` as long as local-control mapping preserves stable error codes.

**Do Not Change:**

- Do not widen local-control dispatch to arbitrary file preview, tmux, git, snippets, terminal, or public CLI actions.
- Do not change existing `.05` action allowlist semantics.
- Do not make nvim capabilities auto-authorize actions.

**Replan If:**

- Supporting nvim endpoint intent payloads requires changing `ActionRequest`, `ActionPayload`, or existing `.05` request compatibility.
- The action descriptor model cannot represent `tool.nvim.open_file_in_ibudo` without broad dispatcher changes.

## Task 3: Provider Store Freshness And Resolver Fallback

**Goal:** The provider store and resolver treat nvim context as trusted, instance-scoped, and stale-aware while preserving fallback behavior.

**Files / Ownership:**

- Modify: `IbudoPaneRuntime/TerminalContext/TerminalContextProviderStore.swift`
- Modify: `IbudoPaneRuntime/TerminalContext/TerminalContextResolver.swift`
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/TerminalContextResolverSwiftPMTests.swift`

**Contract Delta:**

- Record nvim provider state by owning `PaneContentID` and `instanceID`.
- Registration replaces the recorded provider for the pane and advances provider generation.
- Update changes cwd/current file/buffers/capabilities/RPC address for the matching instance and advances provider generation.
- Heartbeat refreshes `lastSeenAt` and `staleAfter`; it advances provider generation only when it revives a provider previously stale or unavailable.
- Unregister removes provider state only when the instance ID matches the recorded instance for the pane and advances provider generation.
- Resolver treats a nvim provider as available only when status is available, cwd is a local absolute path, instance ID exists, and `now <= staleAfter`.
- Resolver marks expired nvim provider state stale and falls back to tmux, shell, or requested cwd without mutating pane records.
- Resolver keeps nvim not applicable for SSH terminal panes. `.04` rejects SSH nvim registration before provider write.
- Pane provider removal still removes any nvim state through the existing provider cleanup path.

**Required Evidence:**

- Add failing SwiftPM tests for register/update/heartbeat/unregister generation behavior, stale fallback after 15 seconds, heartbeat revival, instance mismatch unregister no-op, invalid cwd fallback, and SSH terminal nvim not-applicable behavior.
- After implementation:

```sh
swift test --filter IbudoPaneRuntimeSwiftPMTests
```

- Expected passing evidence: tests prove fresh nvim cwd wins over tmux/shell/requested cwd, stale nvim falls back, heartbeat keeps nvim fresh, missed heartbeat marks stale, unregister removes provider state only for the matching instance, and SSH panes do not accept nvim context.

**Implementation Guidance:**

- Keep resolver logic pure: input is pane record, provider snapshot, and resolver time.
- Keep provider state in memory. Do not persist nvim providers to session restore.
- Preferred shape; adapt to current SPI writer style: `recordNvimRegistration`, `recordNvimUpdate`, `recordNvimHeartbeat`, and `unregisterNvimProvider`.

**Allowed Freedom:**

- Registration/update/heartbeat helpers can live as small methods on `TerminalContextProviderStore` or as pure reducers if tests stay focused.
- Stale normalization can happen inside the store snapshot or resolver. The final behavior must be observable through resolver output.

**Do Not Change:**

- Do not query nvim, tmux, shell, filesystem, or local-control sockets from `IbudoPaneRuntime`.
- Do not change workspace/tab/pane focus ownership.
- Do not change tmux behavior beyond preserving fallback.

**Replan If:**

- Freshness behavior cannot be tested without app runtime or timers.
- Store changes require persisting provider state or changing session payloads.

## Task 4: Runtime Nvim Endpoint Registration

**Goal:** The app endpoint can accept trusted nvim registration lifecycle requests and update provider state with bounded diagnostics.

**Files / Ownership:**

- Modify: `Ibudo/LocalControl/LocalControlEndpoint.swift`
- Modify: `Ibudo/LocalControl/LocalControlTargetResolver.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Create: `Ibudo/Nvim/NvimRuntimeTraceRecorder.swift`
- Test: `IbudoTests/LocalControlEndpointTests.swift`
- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapTraceTests.swift`

**Contract Delta:**

- Registration/update/heartbeat/unregister validate:
  - `source.kind = helper`
  - `source.tool = nvim`
  - non-empty bounded `source.instance_id`
  - current `app_boot_id`
  - existing workspace and workspace tab
  - addressed pane or origin pane exists
  - pane kind is local `.terminal`
  - cwd/current file/buffers are local absolute paths when present
  - cwd is present before provider contributes `cwdSource = nvim_plugin`
- Registration/update additionally validate current context generation. Keep stale context-generation rejection scoped to registration/update and file-routing requests.
- Unregister removes provider state only when the instance ID matches the recorded instance for the pane. It does not require current context generation.
- SSH terminal panes are rejected for `.04` nvim registration with stable unavailable error detail.
- Invalid current-file or buffer entries are dropped and reported diagnostically; invalid or missing cwd prevents nvim cwd contribution.
- Registration, context-changing update, and matching unregister advance provider generation and local-control context generation.
- Successful registration/update/unregister responses return the current context generation.
- Heartbeat refreshes `lastSeenAt`; it does not advance local-control context generation unless it revives previously stale/unavailable provider state.
- Pane close/removal removes nvim provider state through existing provider cleanup.
- Rejected requests do not mutate provider state, context generation, focus, panes, or preview state.

**Required Evidence:**

- Add failing component tests for successful register/update/heartbeat/unregister and for stale app boot, wrong pane, missing instance ID, unsupported source, SSH pane, invalid cwd, stale registration/update context generation, matching-instance unregister with stale context generation, and instance mismatch unregister.
- After implementation:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
```

- Expected passing evidence: tests prove provider state changes only on accepted requests, `context.current` reports `cwd_source = nvim_plugin` after accepted registration, stale heartbeat fallback is observable, response envelopes include stable errors, and nvim lifecycle traces are bounded.

**Implementation Guidance:**

- Reuse `LocalControlTargetResolver` for app boot, workspace, tab, pane, and origin validation. Use context-generation validation only for registration/update and file-routing requests.
- Keep the endpoint intent handling endpoint-owned; do not dispatch registration through `ActionDispatcher`.
- Use `RuntimeLaunchBootstrap.recordNvimTerminalContextProvider` only after validation succeeds.
- Keep diagnostics low-volume and redacted.

**Allowed Freedom:**

- Add small helper types in `Ibudo/Nvim` for normalized registration payloads if that keeps endpoint code small.
- Use the existing `TerminalContextTraceRecorder` for stale-provider evidence if it can also emit the exact nvim trace names.

**Do Not Change:**

- Do not add public CLI behavior.
- Do not implement nvim file routing in this task beyond storing RPC address and capabilities.
- Do not implement tmux or navigation behavior.

**Replan If:**

- Existing local-control freshness validation cannot support registration/update without weakening `.05` stale-request protections.
- Validating nvim source requires unavailable identity not present in endpoint requests or terminal environment.

## Task 5: App-To-Nvim File Open

**Goal:** Ibudo can open a trusted local file in the registered nvim instance through the plugin-provided RPC address.

**Files / Ownership:**

- Create: `Ibudo/Nvim/NvimRPCClient.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `IbudoCommands/Nvim/NvimActionHandlers.swift`
- Modify/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/NvimActionSwiftPMTests.swift`
- Create/Test or Modify/Test: `IbudoTests/RuntimeLaunchBootstrapNvimTests.swift`
- Modify: `project.yml` if a new component-test file is created

**Contract Delta:**

- `tool.nvim.open_file` resolves the target pane from explicit `pane_id`, focused pane, or last terminal-like resolved nvim context.
- The target must be a local terminal pane with a fresh registered nvim instance and matching instance identity.
- Reject missing, stale, untrusted, non-local, SSH, invalid mode, invalid path, out-of-context path, and unavailable RPC cases with stable errors.
- Validate requested `path` through `LocalFileLocation` and the trusted file path policy.
- Invoke only the registered nvim RPC address supplied by the plugin. Do not scan socket directories or infer nvim sockets.
- Support modes `current_window`, `vertical_split`, and `horizontal_split`.
- RPC success returns a successful action/control response without mutating Ibudo panes.
- RPC failure returns `action_unavailable`, `timeout`, or failed action response with nested nvim diagnostic detail and does not mutate panes.
- Buffer reuse is confirmed by the plugin because nvim owns buffer identity. Ibudo can pass bounded buffer context for availability and diagnostics only.

**Required Evidence:**

- Add failing SwiftPM tests for action availability and payload validation.
- Add failing component tests using a fake `NvimRPCClient` for current window, vertical split, horizontal split, stale instance, out-of-context path, invalid mode, missing provider, SSH pane, RPC timeout/unavailable, and RPC rejection.
- After implementation:

```sh
swift test --filter NvimActionSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNvimTests
```

- Expected passing evidence: fake RPC client receives the normalized path, selected mode, pane ID, instance ID, and registered RPC address only for accepted requests; rejected requests leave preview panes, focus, and provider state unchanged.

**Implementation Guidance:**

- Keep app-to-nvim RPC behind a small protocol or closure so component tests do not need a real nvim process.
- Apply path trust before invoking RPC.
- Keep command palette exposure limited to normal action descriptor availability. Do not add editor UI.

**Allowed Freedom:**

- The RPC wire format between Swift and `ibudo.nvim` can be adjusted to nvim Lua constraints if it carries path and mode and preserves stable response mapping.
- The client can use an existing app-target transport able to talk to the registered address, as long as the address comes only from registration.

**Do Not Change:**

- Do not create or focus Ibudo file preview panes from `tool.nvim.open_file`.
- Do not add line/column routing.
- Do not add blind nvim discovery, terminal byte injection, or process-title inference.

**Replan If:**

- Registered RPC invocation cannot be implemented or tested without adding a new external dependency or changing app sandbox/signing behavior.
- Opening files in nvim requires mutating Ibudo pane layout or terminal byte streams.

## Task 6: Nvim-To-Ibudo File Preview Routing

**Goal:** A trusted `ibudo.nvim` request can open or focus an Ibudo local file preview pane through existing file-preview behavior.

**Files / Ownership:**

- Modify: `IbudoCommands/Nvim/NvimActionHandlers.swift`
- Modify: `Ibudo/LocalControl/LocalControlEndpoint.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/NvimActionSwiftPMTests.swift`
- Create/Test or Modify/Test: `IbudoTests/RuntimeLaunchBootstrapNvimTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapFilePreviewTests.swift`

**Contract Delta:**

- `tool.nvim.open_file_in_ibudo` is accepted only from trusted nvim helper requests with matching instance, app boot ID, workspace tab, origin pane, and current context generation.
- Plugin-resolved path must be local absolute, normalized, and trusted by cwd, workspace root, current file, or registered buffer.
- Accepted requests dispatch `file_preview.open` through `ActionDispatcher`.
- Existing file-preview create-or-focus behavior opens a preview pane or focuses an existing matching preview pane.
- Repeating the same request focuses the existing preview instead of creating a duplicate.
- Rejected requests do not focus panes, create previews, or change provider state.
- No file contents, selected text, or raw nvim buffers are sent to Ibudo.
- Responses are stable success/failure envelopes usable by the plugin.

**Required Evidence:**

- Add failing tests for current buffer, selected/path-under-cursor, explicit path labels, repeated request focus, out-of-context path, missing instance, stale context generation, SSH pane, invalid path, and unavailable file-preview runtime.
- After implementation:

```sh
swift test --filter NvimActionSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNvimTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests
```

- Expected passing evidence: accepted requests dispatch exactly `file_preview.open` with normalized path, duplicate paths focus existing preview panes, and rejected requests leave pane/focus/provider state unchanged.

**Implementation Guidance:**

- Route through the existing `ActionDispatcher`; do not call `WorkspaceTabStore.createOrFocusLocalFilePreviewPane` directly from local-control endpoint code unless the existing file-preview action path is unavailable and a replan records why.
- Keep nvim-originated routing separate from generic `file_preview.open` local-control allowlisting.
- Use existing file-preview diagnostics for preview creation failures and add nvim nested diagnostic detail at the boundary.

**Allowed Freedom:**

- The plugin request source label can be limited to diagnostics if current buffer, selected/path-under-cursor, and explicit paths all arrive as normalized local absolute paths.

**Do Not Change:**

- Do not change file-preview rendering, file read limits, session preview persistence, or preview editing behavior.
- Do not add Files sidebar/tree behavior.
- Do not add remote file preview or SSH helper routing.

**Replan If:**

- Existing `file_preview.open` cannot be dispatched from the nvim action without weakening local-control authorization.
- Duplicate preview focus requires changing file-preview ownership outside existing create-or-focus behavior.

## Task 7: Bounded Diagnostics And Source-Scan Guardrails

**Goal:** Provider lifecycle and file-routing behavior emit the required traces without leaking raw nvim or file data.

**Files / Ownership:**

- Create or modify: `Ibudo/Nvim/NvimRuntimeTraceRecorder.swift`
- Modify: `Ibudo/TerminalContext/TerminalContextTraceRecorder.swift`
- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapTraceTests.swift`
- Test: `SwiftPMTests/IbudoDiagnosticsSwiftPMTests/RuntimeTraceRedactorSwiftPMTests.swift` only if redaction behavior changes

**Contract Delta:**

- Emit exact trace names for accepted, updated, heartbeat, unregistered, stale, app-to-nvim open, app-to-nvim success/failure, nvim-to-Ibudo preview request, and preview rejection.
- Include bounded request ID, source tool, source instance ID, workspace ID, workspace tab ID, pane ID, cwd source, provider status, open mode, capability names, control error code, and nested diagnostic code where available.
- Do not record file contents, selected text, command output, raw nvim RPC payloads, unbounded buffer lists, credentials, token-like values, or arbitrary environment values.
- Existing terminal-context resolve traces continue to work for nvim-selected and nvim-stale provider states.

**Required Evidence:**

- Add failing trace tests for each exact trace name listed in this plan.
- Add or extend redaction tests only if new attribute keys need redaction behavior.
- After implementation:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
swift test --filter IbudoDiagnosticsSwiftPMTests
```

- Expected passing evidence: trace lines contain required nvim event names and bounded attributes, and source scans find no newly recorded raw payloads or file contents.

**Implementation Guidance:**

- Prefer existing `RuntimeTraceRecorder` and redaction helpers.
- Trace accepted/rejected/failure boundaries rather than high-volume routine heartbeat internals.

**Allowed Freedom:**

- Trace implementation can live in one nvim-specific recorder or extend `TerminalContextTraceRecorder`; choose the shape that keeps app dependencies narrow.

**Do Not Change:**

- Do not add diagnostics UI, event stream, CLI diagnostics, Activity panel behavior, or durable activity schema changes.
- Do not record routine successful reads or nvim buffers as durable Activity Events.

**Replan If:**

- Required diagnostics cannot be emitted without raw RPC payloads or unbounded buffer data.
- Trace evidence requires coupling pure core/pane-runtime modules to diagnostics modules.

## Task 8: Bundled Manually Loadable `ibudo.nvim`

**Goal:** The app bundle contains a minimal manually loadable nvim plugin resource that can register context, send heartbeats/updates, invoke Ibudo preview requests, and serve app-to-nvim open-file RPC.

**Files / Ownership:**

- Create: `Ibudo/tool-integrations/ibudo.nvim/`
- Modify: `project.yml`
- Generated: `Ibudo.xcodeproj/project.pbxproj`
- Test: `IbudoTests/RuntimeLaunchBootstrapNvimTests.swift` for resource path/discovery if app code exposes it
- Manual/runtime verification in a running app and nvim session

**Contract Delta:**

- Bundle a Lua plugin resource that can be manually loaded from the app resource path.
- The plugin reads `IBUDO_SOCKET_PATH`, `IBUDO_APP_BOOT_ID`, `IBUDO_WORKSPACE_ID`, `IBUDO_WORKSPACE_TAB_ID`, and `IBUDO_PANE_ID` from its nvim process environment.
- The plugin obtains `context_generation` from `context.current` or accepted nvim lifecycle responses before sending lifecycle or file-routing requests; it does not require a context-generation environment variable.
- The plugin registers with `tool_context.nvim.register`, sends update on cwd/current buffer changes, sends heartbeat every 5 seconds while loaded, and sends unregister on unload or `VimLeavePre`.
- The plugin supplies an instance ID, cwd, current file, bounded buffers, registered RPC address, and capabilities.
- The plugin resolves relative current-buffer, selected/path-under-cursor, and explicit paths against nvim cwd before calling `tool.nvim.open_file_in_ibudo`.
- The plugin implements app-to-nvim file open for current window, vertical split, and horizontal split, and reuses an existing buffer for the path before opening a new one.
- If Ibudo endpoint is unavailable or rejects a request, the plugin falls back to native nvim behavior where possible and reports concise nvim command errors for explicit user-invoked Ibudo commands.
- `project.yml` treats `Ibudo/tool-integrations` as a bundled folder resource for `Ibudo` and `IbudoDebug`, and excludes it from Swift source compilation.
- No automatic plugin installation, keymap mutation, plugin-manager mutation, shell config mutation, or dotfile write occurs.

**Required Evidence:**

- `just generate` succeeds after resource membership changes.
- `git diff -- project.yml Ibudo.xcodeproj/project.pbxproj` shows only expected resource/membership changes.
- Manual/runtime acceptance:
  - Load bundled `ibudo.nvim` manually in nvim inside an Ibudo local terminal pane.
  - Verify `context.current` reports `cwd_source = nvim_plugin`.
  - Change nvim cwd or current buffer and verify Ibudo context updates without terminal restart.
  - From Ibudo, open a local file in registered nvim using `current_window`, `vertical_split`, and `horizontal_split`.
  - Pre-open a file in nvim, invoke `tool.nvim.open_file` for that path from Ibudo, and verify the plugin switches to the existing buffer instead of creating a duplicate.
  - From nvim, open current buffer and an explicit trusted path in an Ibudo file preview pane.
  - Stop or unload the plugin and verify context falls back without breaking terminal or nvim.

**Implementation Guidance:**

- Keep the plugin small and explicit. It is a resource/client for this task, not a package manager integration.
- Use the same JSON envelope shape as local-control tests.
- Keep selected/path-under-cursor support in plugin-side path resolution; Ibudo receives only a local absolute path.

**Allowed Freedom:**

- The exact Lua module layout under `Ibudo/tool-integrations/ibudo.nvim/` can follow nvim conventions as long as manual load works.
- Expose a small app resource lookup helper only if manual acceptance needs a stable path surfaced by the app.

**Do Not Change:**

- Do not write to `~/.config/nvim`, plugin manager files, shell config, or user dotfiles.
- Do not add global keymaps or alter user key routing.
- Do not implement line/column routing or directional navigation.

**Replan If:**

- Bundling the Lua plugin as an app resource conflicts with XcodeGen source/resource handling.
- Nvim RPC serving cannot run from the plugin without a broader helper process or new binary.

## Task 9: Completion Evidence And Tracker Closeout

**Goal:** The tracked `.04` implementation is documented only after code, tests, and runtime acceptance evidence exist.

**Files / Ownership:**

- Create: `docs/specs/2026-07-03-ibudo-terminal-context-04-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

**Contract Delta:**

- Completion doc records implemented files, behavior delivered, focused verification commands, manual/runtime evidence, source scans, and explicitly deferred scope.
- Central tracker row for `terminal-context.04` changes from `Not started` to `Complete` only after implementation evidence passes.
- Tracker evidence links the source design, this plan, and the completion doc.
- Deferred tasks remain marked not started unless implemented by their own task.

**Required Evidence:**

- `docs/specs/2026-07-03-ibudo-terminal-context-04-completion.md` contains the commands run and their outcomes.
- `docs/specs/2026-06-02-ibudo-task-completion.md` links design, plan, and completion evidence for `.04`.
- Docs whitespace checks:

```sh
git diff --check -- docs/specs/2026-07-03-ibudo-terminal-context-04-completion.md docs/specs/2026-06-02-ibudo-task-completion.md
git diff --no-index --check /dev/null docs/specs/2026-07-03-ibudo-terminal-context-04-completion.md
```

- Placeholder scan:

```sh
pattern="$(printf '%s' 'T' 'BD|TO' 'DO|FIX' 'ME|un' 'clear|\\?\\?|place' 'holder|may' 'be|should ' 'decide')"
rg -n "$pattern" docs/specs/2026-07-03-ibudo-terminal-context-04-completion.md docs/specs/2026-06-02-ibudo-task-completion.md
```

The scan must produce no matches.

**Implementation Guidance:**

- Keep completion evidence factual and bounded to `.04`.
- Separate confirmed working, improved but incomplete, unresolved, and intentionally deferred evidence.
- Do not claim runtime/manual acceptance until the stated manual checks have been performed.

**Allowed Freedom:**

- If implementation lands across multiple sessions, summarize only acceptance-critical evidence and link exact files.

**Do Not Change:**

- Do not mark `terminal-context.05`, `composer.04`, `command-system.06`, `terminal-context.03`, or any tmux/navigation task complete.
- Do not edit the task catalog in this closeout task unless implementation evidence shows the catalog row itself is wrong.
- Do not commit unless the user explicitly requests it.

**Replan If:**

- Verification evidence shows `.04` is only partially implemented.
- Completion would require documenting public CLI, tmux/navigation, line/column, remote SSH, or file-preview rendering behavior as shipped.

## Final Verification

Run focused checks while iterating, then run this completion set before marking `.04` complete:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
swift test --filter IbudoDiagnosticsSwiftPMTests
just generate
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNvimTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
just build-debug-app
git diff --check
```

If no new `RuntimeLaunchBootstrapNvimTests` file is created, replace that selector with the actual component-test selector that owns nvim runtime coverage.

Runtime/manual acceptance required by the spec:

- Manually load bundled `ibudo.nvim` in nvim inside an Ibudo local terminal pane and verify `context.current` reports `cwd_source = nvim_plugin`.
- Change nvim cwd or current buffer and verify Ibudo context updates without restarting the terminal.
- From Ibudo, open a local trusted file in registered nvim using current window, vertical split, and horizontal split.
- Pre-open a file in nvim, invoke `tool.nvim.open_file` for that path from Ibudo, and verify the plugin switches to the existing buffer instead of creating a duplicate.
- From nvim, request Ibudo preview panes for current buffer, selected/path-under-cursor, and explicit trusted local path.
- Repeat a nvim-to-Ibudo preview request for the same path and verify the existing matching preview pane is focused.
- Stop or unload the plugin and verify terminal and nvim continue working while context falls back.
- Verify untrusted, stale, out-of-context, invalid path, unavailable app, and failed RPC cases return stable errors without changing provider state or panes.

Scope scans after implementation:

```sh
changed_files=$(git ls-files --modified --others --exclude-standard -- ':!docs/**')
test -z "$changed_files" || rg -ni '(ArgumentParser|CompletionScript|CommandLine|public CLI|ibudo [a-z]|tmux|select_pane|directional|edge navigation|line/column|line_column|cursor_position|lnum|SFTP|remote file|remotePreview|FileTreePanel|DirectoryTree|FileWatcher|Watcher|FileSearchIndex|Composer|GitBadge|blind nvim|socket scan|process title|terminal byte|scrollback)' $changed_files
test -z "$changed_files" || rg -n '(fileContents|selectedText|rawBuffer|rawNvim|rpcPayload|apiToken|accessToken|credential|secret)' $changed_files
```

Expected result: no new production implementation of excluded public CLI, tmux/navigation, line/column routing, remote SSH/file preview, file tree/search/watcher, Composer, Git badge, blind nvim discovery, process-title inference, terminal byte injection, scrollback capture, or raw payload persistence. Test names or negative assertions are acceptable when they prove exclusion.

Review `git status --short` before scan triage. Every changed path outside this plan's ownership map must be clearly justified as required implementation, test, config, generated project, or bundled plugin support, or the work must stop for a replan.

Completion evidence must show:

```text
ibudo.nvim can register/update/unregister trusted local nvim context for an Ibudo terminal pane.
Nvim provider snapshots include cwd, current file, bounded buffers, capabilities, instance identity, RPC address, and freshness.
Resolved terminal context uses fresh nvim cwd as the highest local cwd source.
Stale or invalid nvim provider state degrades to lower-precedence context.
Ibudo never uses blind nvim socket scanning for product behavior.
Ibudo can open a local file in registered nvim current window, vertical split, and horizontal split modes.
Opening a file already loaded in nvim reuses the existing buffer.
ibudo.nvim can request Ibudo preview panes for current buffer, selected/path-under-cursor, and explicit local path.
Ibudo reuses existing matching file preview panes through file_preview.open.
Untrusted, stale, out-of-context, invalid path, unavailable app, and failed RPC cases return stable errors without breaking terminal or nvim usage.
Focused SwiftPM and relevant component/runtime checks pass.
The completion tracker links the design, plan, and completion evidence.
```

## Replan Triggers

- Existing local-control request decoding cannot support endpoint-owned nvim payloads without breaking `.05` compatibility.
- The app cannot validate nvim helper source, instance, pane, app boot, and context generation from the available request/environment data.
- Registered nvim RPC requires a new binary, new external dependency, or app signing/sandbox change.
- Trusted file routing requires filesystem reads, remote path support, line/column routing, or file-preview rendering changes.
- Runtime acceptance requires automatic nvim config mutation or plugin installation.
- XcodeGen cannot bundle `Ibudo/tool-integrations` as a resource without treating Lua files as Swift sources.
- Any task requires public CLI, tmux/navigation, remote SSH helper, file tree, file watcher/search, Composer, Git, or editing behavior outside `.04`.
