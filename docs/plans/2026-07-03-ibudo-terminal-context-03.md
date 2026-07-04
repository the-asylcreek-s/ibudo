# Ibudo Terminal Context 03 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Implement `terminal-context.03` by adding a narrow tmux identity helper, bounded local tmux context snapshots, and payload-bearing command palette actions for tmux session, window, and pane switching.

**Architecture:** Extend the `.02` terminal-context provider slot instead of creating a parallel tmux runtime. A bundled `ibudo-tmux` helper reports only bounded identity through local control; Ibudo still owns direct tmux queries and switch commands. Pure contracts, parsing, helper payload validation, and action payload validation stay in SwiftPM modules; app-layer code owns helper lifecycle, terminal identity hints, timeout-bounded `tmux` process execution, provider refresh, palette wiring, and bounded diagnostics.

**Tech Stack:** Swift 6, SwiftPM module tests, XCTest component tests, XcodeGen `project.yml`, Foundation `Process` with argv arrays, Ibudo `just` recipes.

**Source Spec:** `docs/specs/2026-07-03-ibudo-terminal-context-03-design.md`

---

## Repo Reconciliation

- Verified: the source spec maps to catalog task `terminal-context.03: tmux Context And Palette Actions`.
- Verified: `docs/specs/2026-06-02-ibudo-task-catalog.md` defines `.03` as depending on `terminal-context.02` and `command-system.03`; `docs/specs/2026-06-02-ibudo-task-completion.md` marks both complete and `.03` not started.
- Verified: `.03` unblocks only `terminal-context.05`; this plan does not implement `.05`.
- Verified: `terminal-context.02` already created `TerminalContextCWDSource.tmuxActivePane` with raw value `tmux_active_pane`, `TerminalContextProviderKind.tmux`, `TmuxTerminalContextProviderSnapshot`, `TerminalContextProviderStore.recordTmuxProvider`, and `TerminalContextResolver` precedence of nvim, tmux, shell, requested.
- Verified: the current tmux provider snapshot carries `status`, `activePaneID`, `activePaneCWD`, `toolContext`, `capabilities`, and `unavailableReasons`; it does not yet carry session/window/current-command/pid/freshness/selectable target/client details.
- Verified: `TerminalContextProviderStore` stores tmux and nvim providers by `PaneContentID`, exposes SPI writer methods, and advances `generation` on provider mutation.
- Verified: `RuntimeLaunchBootstrap.recordTmuxTerminalContextProvider(_:for:)` records tmux providers and triggers provider mutation handling.
- Verified: `WorkspaceTabActionContextProjection` and `RuntimeLaunchBootstrap.commandPaletteController` capture resolved terminal context in `ActionContextSnapshot`.
- Verified: `ActionRootSearchSource` skips descriptors with required payload fields. tmux switch actions require payload-bearing rows, so `.03` needs a dedicated root-search source.
- Verified: `SnippetRootSearchSource` is the existing payload-bearing root-search source pattern in `IbudoCommands`.
- Verified: `NvimActionHandlers` is the existing injected action-handler pattern for tool actions with payload validation and runtime closures.
- Verified: `ActionRegistry.builtIns(...)` currently accepts `nvimActions`, `snippetActions`, file preview, SSH, pane, workspace, and terminal config handlers; there is no `tmuxActions` parameter yet.
- Verified: `RuntimeLaunchBootstrap.commandPaletteController` currently composes `ActionRootSearchSource` rows and `SnippetRootSearchSource` rows.
- Verified: `Ibudo/shell-integration/zsh/ghostty-integration` currently reports cwd and command markers, not tmux identity; `Ibudo/shell-integration/zsh/.zshenv` controls loading for zsh shells launched inside the terminal.
- Verified: `IbudoTerminalRuntime` launch contracts carry launch-time environment, but no current public runtime contract exposes a live terminal process environment after the user starts tmux.
- Verified: `Ibudo/tool-integrations/ibudo.nvim` reads Ibudo launch identity from `IBUDO_SOCKET_PATH`, `IBUDO_APP_BOOT_ID`, `IBUDO_WORKSPACE_ID`, `IBUDO_WORKSPACE_TAB_ID`, and `IBUDO_PANE_ID`, then registers, updates, heartbeats, and unregisters through local control.
- Verified: nvim local-control endpoint intents and bounded payload decoding already provide the trusted helper pattern that tmux identity reporting should mirror.
- Verified: current Ghostty metadata and shell integration do not provide a safe post-launch `TMUX`/`TMUX_PANE` identity channel for a user-started tmux instance, so `.03` needs an identity helper before direct tmux queries can be pane-scoped.
- Verified: no existing app-layer `Process` command-runner seam was found for tmux commands.
- Verified: `Package.swift` uses folder-based SwiftPM target membership. `project.yml` uses folder membership for production targets but explicit file lists for Xcode test targets.

## Local Command Policy

- Do not commit unless the user explicitly requests it.
- Use repo `just` recipes for Xcode workflows so shared DerivedData, serial testing, and `-enableCodeCoverage NO` are preserved.
- Run SwiftPM checks with `swift test --filter <TargetOrSuite>` or `just swiftpm-test`; prefer focused filters while iterating.
- Run Xcode-focused checks with `just focused-test <scheme> <test-selector>`.
- Run `just generate` after adding Xcode test files or changing `project.yml`.
- Do not put reusable build state under `/private/tmp`; remove disposable `/private/tmp/ibudo-*` artifacts created during verification.
- Do not add explanatory code comments. Prefer clearer names, smaller types, and focused tests.
- Automate deterministic contract, parser, fake-runner, resolver, palette, and diagnostics behavior; keep running-app tmux interaction and visual/UX acceptance user-owned when it cannot be automated reliably.

## File / Ownership Map

- Modify or create under `IbudoCore/TerminalContext/`
  Owns extended tmux provider contracts, tmux target value types, tmux identity hint values including focused-terminal proof, tmux parser output values, stable diagnostic codes, and source-compatible defaults.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ResolvedTerminalContextContractSwiftPMTests.swift`
  Proves tmux snapshot Codable/default behavior, bounded fields/lists, stable raw values, and source-compatible decoding.
- Create: `SwiftPMTests/IbudoCoreSwiftPMTests/TmuxTerminalContextSwiftPMTests.swift`
  Preferred shape; adapt to existing test grouping if smaller. Proves tmux identity hint parsing and tmux format parser behavior.
- Modify: `IbudoPaneRuntime/TerminalContext/TerminalContextProviderStore.swift`
  Owns tmux provider recording/removal generation behavior and stale diagnostic preservation.
- Modify: `IbudoPaneRuntime/TerminalContext/TerminalContextResolver.swift`
  Owns tmux freshness normalization and cwd fallback below nvim and above shell/requested.
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/TerminalContextResolverSwiftPMTests.swift`
  Proves fresh tmux cwd selection, stale/invalid/unavailable fallback, nvim precedence, SSH non-applicability, and provider cleanup behavior.
- Create: `IbudoCommands/Tmux/TmuxActionHandlers.swift`
  Preferred shape; mirror `NvimActionHandlers`. Owns action descriptors, payload parsing, payload validation, and injected app/runtime closures for tmux select actions.
- Create: `IbudoCommands/RootSearch/TmuxRootSearchSource.swift`
  Owns payload-bearing tmux command palette rows generated from captured resolved context.
- Modify: `IbudoCommands/BuiltInActions.swift`
  Registers tmux action descriptors without changing existing action IDs or required-payload filtering.
- Modify only if copy-context is the diagnostics surface: `IbudoCommands/BuiltInShellActions.swift`
  Owns bounded formatting for tmux session, window, pane, active state, current command, current path, and pane pid, or delegates those fields to an equivalent diagnostics surface.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/TmuxActionSwiftPMTests.swift`
  Proves descriptor shape, payload schema, payload validation, already-active no-op request shape, and injected handler dispatch.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/TmuxRootSearchSourceSwiftPMTests.swift`
  Proves rows appear only for fresh available tmux context and carry concrete payloads for existing targets.
- Test if copy-context formatting changes: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInShellActionsSwiftPMTests.swift`
  Proves required tmux diagnostics fields are exposed without raw output, terminal buffers, full command lines, arbitrary environment, credentials, or unbounded paths.
- Modify: `IbudoCommands/LocalControl/LocalControlEnvelope.swift`
  Owns tmux local-control endpoint intents and bounded helper payload decoding for identity lifecycle.
- Modify: `IbudoCommands/LocalControl/LocalControlAllowlist.swift`
  Allows only tmux identity lifecycle endpoint intents, not helper-originated tmux switch actions.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlEnvelopeSwiftPMTests.swift`
  Proves tmux lifecycle request decoding, bounded payloads, source requirements, and rejection of malformed/null/unknown payloads.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlAllowlistSwiftPMTests.swift`
  Proves tmux lifecycle endpoint intents are allowlisted and tmux switch action IDs remain outside local-control action allowlists.
- Create: `Ibudo/tool-integrations/ibudo-tmux/`
  Preferred shape; adapt file layout to existing tool-integration resource conventions. Owns the manually loadable helper that reads `IBUDO_*`, `TMUX`, `TMUX_PANE`, and focused-terminal proof, then sends register/update/heartbeat/unregister requests to local control.
- Test or smoke: `scripts/ibudo-tmux-smoke.*`
  Preferred shape if the helper is executable outside the app. Proves helper JSON shape, empty heartbeat/unregister payload behavior, endpoint-unavailable degradation, and no tmux action dispatch.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Owns app wiring for tmux helper lifecycle, tmux actions, command palette row composition, provider refresh scheduling, fakeable tmux runner injection, successful switch refresh, and provider cleanup after pane close/destroy.
- Create: `Ibudo/Tmux/TmuxIdentityRegistry.swift`
  Preferred shape; adapt to app folder organization. Owns per-pane helper instance state and produces fresh `TmuxTerminalIdentityHint` values for the query provider.
- Create: `Ibudo/Tmux/TmuxCommandRunner.swift`
  Preferred shape; adapt to app folder organization. Owns timeout-bounded `tmux` argv execution off the main actor behind an injectable seam.
- Create: `Ibudo/Tmux/TmuxContextProvider.swift`
  Preferred shape; adapt to app folder organization. Owns identity-hint lookup, query orchestration, parsing integration, failure classification, and provider snapshot construction.
- Create or modify: `Ibudo/Tmux/TmuxRuntimeTraceRecorder.swift`
  Preferred shape; adapt to `TerminalContextTraceRecorder` if one recorder is clearer. Owns bounded tmux-specific helper, query, and action trace events.
- Modify: `Ibudo/LocalControl/LocalControlEndpoint.swift`
  Owns tmux identity lifecycle validation and recording through injected app lifecycle closures.
- Test: `IbudoTests/LocalControlEndpointTests.swift`
  Proves tmux lifecycle endpoint behavior, target freshness, source validation, local-terminal-only rejection, instance matching, and bounded diagnostics.
- Create: `IbudoTests/RuntimeLaunchBootstrapTmuxTests.swift`
  Preferred shape; adapt into existing runtime test files if smaller. Proves helper identity recording, provider refresh, query failure degradation, palette row refresh, action dispatch, fake runner calls, and post-success refresh.
- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapTraceTests.swift`
  Proves tmux detection/query/action trace names and bounded attributes.
- Modify: `project.yml`
  Adds any new Xcode component test file. Production folder membership should not need changes.
- Generated: `Ibudo.xcodeproj/project.pbxproj`
  Changes only through `just generate` when `project.yml` changes.
- Documentation closeout after implementation: `docs/specs/2026-07-03-ibudo-terminal-context-03-completion.md` and `docs/specs/2026-06-02-ibudo-task-completion.md`
  Records implementation evidence and links design, plan, and completion artifacts.

## Explicit Non-Goals

- Do not implement `ibudo-tmux` beyond identity lifecycle reporting.
- Do not implement helper installation or helper config mutation.
- Do not implement helper-originated tmux switch requests.
- Do not implement directional edge navigation across Ibudo panes, tmux panes, or nvim splits.
- Do not add local-control action allowlist entries for tmux helper requests.
- Do not implement public `ibudo` CLI commands, completions, packaging, shell help, or user-facing command parsing.
- Do not create, rename, split, kill, move, or persist tmux sessions, windows, or panes.
- Do not implement tmux control-mode rendering, terminal byte replay, scrollback product workflows, command replay, process restore, or Ibudo-owned mux/backend behavior.
- Do not implement remote tmux over SSH, remote helper calls, SFTP, or remote file routing.
- Do not refactor broad command palette UI, add a visible tmux palette mode, or change action-panel behavior.
- Do not persist tmux provider snapshots in session restore. Restore rebuilds tmux context from fresh runtime evidence.
- Do not treat foreground process name `tmux` as authority for active tmux pane cwd or target selection.
- Do not capture arbitrary process environment, terminal buffers, raw tmux stdout/stderr, full command lines, credentials, tokens, or terminal scrollback.

## Contract Values

Exact tmux action IDs:

```text
tool.tmux.select_session
tool.tmux.select_window
tool.tmux.select_pane
```

Exact action payload keys:

```text
tmux_session_id
tmux_window_id
tmux_pane_id
pane_id
```

Exact tmux helper lifecycle endpoint intents:

```text
tool_context.tmux.register
tool_context.tmux.update
tool_context.tmux.heartbeat
tool_context.tmux.unregister
```

Exact tmux helper lifecycle payload keys:

```text
tmux
tmux_pane
tty
```

The helper source must be `source.kind = helper`, `source.tool = tmux`, and a bounded non-empty `source.instance_id`. Registration and update payloads may carry only the bounded keys above. Heartbeat and unregister payloads must be empty JSON objects when present.

Exact required tmux query argv shapes:

```text
<tmux> <socket-selector> display-message -p -t <pane> -F <active-pane-format>
<tmux> <socket-selector> list-sessions -F <session-format>
<tmux> <socket-selector> list-windows -t <active-session> -F <window-format>
<tmux> <socket-selector> list-panes -t <active-window-or-session> -F <pane-format>
<tmux> <socket-selector> list-clients -F <client-format>
```

`<socket-selector>` is the provider socket selector derived from the focused identity hint or current provider snapshot, such as `-S <socket-path>` or `-L <socket-name>`. Missing socket identity refuses with `tmux_identity_unavailable` before any query or switch can reach the default tmux server.

Safe session switching also requires bounded focused-terminal proof from the helper payload, such as `tty`, carried in `TmuxTerminalIdentityHint` and matched against `list-clients`. If the focused Ibudo terminal cannot be tied to exactly one tmux client, session rows stay absent and `tool.tmux.select_session` refuses before runner execution.

Selectable window rows are scoped to the active session in the provider snapshot. Selectable pane rows are scoped to the active window, or to the active session when the provider explicitly defines session-scoped pane selection. Out-of-scope targets must not appear in rows and must be refused before runner execution.

Exact trace names:

```text
terminal.context.tmux.detected
terminal.context.tmux.query_succeeded
terminal.context.tmux.query_failed
terminal.context.tmux.stale
terminal.context.tmux.select_requested
terminal.context.tmux.select_succeeded
terminal.context.tmux.select_failed
```

Required stable diagnostic codes include:

```text
tmux_missing
tmux_server_missing
tmux_identity_unavailable
tmux_client_identity_unavailable
tmux_target_missing
tmux_timeout
tmux_parse_failed
tmux_command_failed
tmux_unsupported_pane_kind
tmux_stale_context
tmux_invalid_context
```

Preferred shape; adapt exact enum/type names to existing code conventions while preserving the raw values above where they cross diagnostics, tests, traces, or user-visible copied context.

## Dangerous Operations

Tmux switch actions mutate external tmux client/window/pane state. Before running any switch command, implementation must prove all of the following from the captured action context and current provider snapshot:

- The addressed Ibudo pane is a local terminal pane and still matches the captured pane id when a payload supplies `pane_id`.
- The tmux provider is fresh and available.
- The current provider snapshot has a socket identity, and every switch argv includes the matching socket selector.
- The requested tmux target exists in the active provider scope: sessions in the provider snapshot, windows under the active session, and panes under the active window or provider-defined active session scope.
- Session switching has a fresh, unambiguous tmux client identity tied to the focused Ibudo terminal and runs with an explicit client target.
- Window and pane switching run against an explicit target derived from the provider snapshot.
- An already active target returns success without invoking `tmux`.

Blocked, refused, or failed switch actions must not change Ibudo pane focus, workspace layout, local-control allowlists, terminal input delivery, or persisted session state. Failed query or switch attempts may replace the provider with stale diagnostic context, but stale providers must not keep supplying `tmux_active_pane` cwd.

All tmux invocations must use `Process` with argv arrays, run off the main actor, enforce a short timeout, and avoid shell strings. Raw stdout/stderr must be parsed into bounded values or diagnostic codes and then discarded.

## Task 1: Tmux Contracts, Identity Values, And Parser

**Goal:** SwiftPM-visible contracts can represent bounded tmux state, identity hints, query results, selectable targets, capabilities, freshness, and stable diagnostics without changing runtime behavior.

**Files / Ownership:**

- Modify or create under `IbudoCore/TerminalContext/`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ResolvedTerminalContextContractSwiftPMTests.swift`
- Create: `SwiftPMTests/IbudoCoreSwiftPMTests/TmuxTerminalContextSwiftPMTests.swift`

**Contract Delta:**

- Extend `TmuxTerminalContextProviderSnapshot` with source-compatible optional/defaulted fields for socket identity, active session/window/pane identity, active pane cwd, current command, pane pid, selectable sessions, active-session selectable windows, active-window or active-session selectable panes, client identity, `lastSeenAt`, `staleAfter`, tmux switch capabilities, tool context, and unavailable reasons.
- Add bounded value types for session/window/pane rows and client identity. Window rows must carry or imply active-session scope, pane rows must carry or imply active-window or active-session scope, and all rows must cap string length and list count through the existing provider-detail limit family.
- Add a `TmuxTerminalIdentityHint` value carrying workspace tab id, pane content id, socket path or socket name, tmux pane id when available, server pid when available, bounded focused-terminal proof source/value for client matching, and observed time. Missing proof must be representable but must not be treated as session-switch capable.
- Accept only bounded `TMUX`, `TMUX_PANE`, and focused-terminal proof fields supplied by tmux helper lifecycle payloads or pure test fixtures.
- Add pure parser support for the required tmux format query output. The parser must reject malformed rows, control characters, oversized fields, oversized result sets, invalid pids, invalid target ids, and non-absolute cwd candidates.
- Preserve current `TmuxTerminalContextProviderSnapshot` decoding when older snapshots omit new fields.
- Do not make `IbudoCore` depend on app, diagnostics, pane runtime, terminal runtime, or Foundation `Process` execution details.

**Required Evidence:**

- Before implementation, add focused SwiftPM tests that fail because the richer tmux snapshot, identity hint, selectable target values, and parser do not exist.
- After implementation:

```sh
swift test --filter IbudoCoreSwiftPMTests
```

- Expected passing evidence: tests prove stable diagnostic raw values, Codable defaults, bounded strings/lists, bounded focused-terminal proof handling, parser acceptance of valid tmux rows, parser rejection of malformed/oversized/control-character rows, pid validation, cwd validation, and source compatibility for the existing minimal tmux snapshot.

**Implementation Guidance:**

- Keep parser input/output pure and deterministic.
- Prefer a delimiter controlled by Ibudo. The delimiter must be rejected when it appears unescaped in a field.
- Keep functional cwd fields untruncated when they are accepted as local filesystem paths; bound display strings and diagnostic summaries separately.
- Preferred shape; adapt to local naming if clearer: `TmuxTerminalContextDiagnosticCode`, `TmuxTerminalIdentityHint`, `TmuxSessionSnapshot`, `TmuxWindowSnapshot`, `TmuxPaneSnapshot`, `TmuxClientSnapshot`, and `TmuxFormatParser`.

**Allowed Freedom:**

- Split contracts and parser into multiple files under `IbudoCore/TerminalContext/` if one file becomes hard to scan.
- Use small helper initializers for tests when they preserve value semantics.

**Do Not Change:**

- Do not change resolver precedence in this task.
- Do not add action descriptors, command palette rows, process execution, local-control behavior, or shell integration in this task.

**Replan If:**

- Tmux parser behavior cannot be implemented without raw terminal buffers or unbounded command output.
- The new contracts require a dependency from `IbudoCore` to any higher-level module.

## Task 2: Resolver Freshness And Provider Store Behavior

**Goal:** The existing resolver continues to own cwd precedence while treating stale or invalid tmux providers as diagnostic-only fallback candidates.

**Files / Ownership:**

- Modify: `IbudoPaneRuntime/TerminalContext/TerminalContextProviderStore.swift`
- Modify: `IbudoPaneRuntime/TerminalContext/TerminalContextResolver.swift`
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/TerminalContextResolverSwiftPMTests.swift`

**Contract Delta:**

- Normalize fresh tmux providers using `lastSeenAt` and `staleAfter`.
- Keep cwd precedence exactly as nvim plugin, fresh tmux active pane, shell reported cwd, requested cwd.
- Skip stale, unavailable, invalid, not registered, and not applicable tmux providers for cwd selection.
- Preserve stale tmux provider details in the resolved snapshot for diagnostics and copy-context output.
- Mark SSH terminal panes as tmux `notApplicable`.
- Remove tmux provider state when `removeRecordedProviders(for:)` is called for the owning pane.
- Advance provider generation only on actual provider mutation or removal.

**Required Evidence:**

- Before implementation, add focused SwiftPM tests that fail because stale tmux freshness is not normalized and stale details are not distinguished from cwd eligibility.
- After implementation:

```sh
swift test --filter IbudoPaneRuntimeSwiftPMTests
```

- Expected passing evidence: tests prove fresh tmux cwd beats shell/requested when nvim is absent or stale, fresh nvim beats fresh tmux, stale tmux falls back to shell/requested while details remain diagnostic, invalid tmux cwd falls back, SSH tmux is not applicable, and provider cleanup removes tmux and nvim entries for the pane.

**Implementation Guidance:**

- Reuse `.04` nvim stale-normalization style where possible.
- Keep `TerminalContextProviderStore` as storage only. It must not query tmux, parse tmux output, inspect panes, or decide action availability.
- Keep provider status and unavailable reasons stable for diagnostics.

**Allowed Freedom:**

- Add small provider-store SPI writer helpers if tests need direct setup.
- Keep tmux freshness normalization private to the resolver unless another pure module needs it.

**Do Not Change:**

- Do not change shell/requested cwd semantics.
- Do not change nvim provider registration, heartbeat, or update behavior.
- Do not persist provider snapshots.

**Replan If:**

- Provider freshness requires timers or polling in `IbudoPaneRuntime`.
- Correct fallback requires changing the `.02` precedence model.

## Task 3.0: Tmux Identity Helper And Local-Control Lifecycle

**Goal:** A bundled `ibudo-tmux` helper can register, update, heartbeat, and unregister bounded tmux identity for a local Ibudo terminal pane through local control, without querying tmux state or dispatching tmux actions.

**Files / Ownership:**

- Modify: `IbudoCommands/LocalControl/LocalControlEnvelope.swift`
- Modify: `IbudoCommands/LocalControl/LocalControlAllowlist.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlEnvelopeSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlAllowlistSwiftPMTests.swift`
- Create: `Ibudo/tool-integrations/ibudo-tmux/`
- Test or smoke: `scripts/ibudo-tmux-smoke.*`
- Modify: `Ibudo/LocalControl/LocalControlEndpoint.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Create: `Ibudo/Tmux/TmuxIdentityRegistry.swift`
- Create or modify: `Ibudo/Tmux/TmuxRuntimeTraceRecorder.swift`
- Test: `IbudoTests/LocalControlEndpointTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTmuxTests.swift`
- Generated/config only if a new Xcode test file is created: `project.yml`, `Ibudo.xcodeproj/project.pbxproj`

**Contract Delta:**

- Add endpoint intents `tool_context.tmux.register`, `tool_context.tmux.update`, `tool_context.tmux.heartbeat`, and `tool_context.tmux.unregister`.
- Require `source.kind = helper`, `source.tool = tmux`, and a bounded non-empty `source.instance_id` for all tmux lifecycle requests.
- Accept registration/update payloads with only bounded `tmux`, `tmux_pane`, and `tty` keys.
- Reject null payloads, unknown payload keys, oversized payload strings, malformed tmux identity values, missing source instance, unsupported source tool, stale app boot, stale target generation, SSH pane targets, and non-terminal pane targets with stable diagnostics.
- Heartbeat refreshes freshness only for the matching helper instance and addressed pane.
- Unregister removes identity only for the matching helper instance and addressed pane.
- Record helper identity in an app-owned registry that can produce `TmuxTerminalIdentityHint` values for Task 3 provider refresh.
- Do not record a fresh `tmux_active_pane` cwd from helper identity alone.
- Do not query tmux, parse tmux query output, emit palette rows, or dispatch switch actions from this task.
- Do not add `tool.tmux.*` actions to the local-control action allowlist.
- The bundled helper reads only `IBUDO_SOCKET_PATH`, `IBUDO_APP_BOOT_ID`, `IBUDO_WORKSPACE_ID`, `IBUDO_WORKSPACE_TAB_ID`, `IBUDO_PANE_ID`, `TMUX`, `TMUX_PANE`, and focused-terminal proof such as `tty`.
- The bundled helper must degrade without breaking terminal/tmux use when Ibudo local control is unavailable or rejects a request.
- No helper installation, user tmux config mutation, user shell config mutation, or automatic tmux hook installation is part of this task.

**Required Evidence:**

- Before implementation, add focused SwiftPM and component tests that fail because tmux lifecycle intents, helper payload decoding, local-control handling, and identity registry recording do not exist.
- After implementation:

```sh
swift test --filter IbudoCommandsSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
```

- If a helper smoke script is added, run the narrow helper smoke command documented with that script.
- If `project.yml` changes:

```sh
just generate
```

- Expected passing evidence: tests prove tmux lifecycle intents decode, only bounded payload keys are accepted, `source.tool = tmux` is required, endpoint allowlist includes lifecycle intents only, local-control action allowlist still excludes `tool.tmux.*`, register/update record fresh identity for the addressed local terminal pane, heartbeat revives only the matching instance, unregister removes only the matching instance, SSH/non-terminal/stale-target requests are rejected, helper identity alone does not produce `tmux_active_pane` cwd, endpoint-unavailable helper behavior does not abort normal tmux use, and trace output is bounded.

**Implementation Guidance:**

- Mirror the `ibudo.nvim` lifecycle shape where it fits: private local-control socket, helper source identity, context-generation refresh, register/update/heartbeat/unregister, and empty-object heartbeat/unregister payloads.
- Keep identity storage app-owned. `IbudoPaneRuntime` remains provider storage/resolver logic and must not learn local-control transport details.
- Compute `lastSeenAt` and `staleAfter` in the app from the receive time; do not trust helper-provided timestamps for freshness.
- Treat `tmux` and `tmux_pane` as identity inputs. Task 3 remains responsible for proving tmux state with direct `tmux` queries before any cwd, rows, or actions become available.
- Keep helper code dependency-light. Do not require user-installed package managers or mutation of user config.

**Allowed Freedom:**

- Choose the helper implementation language and file layout under `Ibudo/tool-integrations/ibudo-tmux/` if it is bundled, manually loadable, testable, and dependency-light.
- Add a small lifecycle struct parallel to `LocalControlNvimProviderLifecycle` if that keeps endpoint wiring clear.
- Store identity registry state in `RuntimeLaunchBootstrap` or a focused app-owned collaborator if tests prove the same observable behavior.

**Do Not Change:**

- Do not change nvim lifecycle request behavior, nvim RPC, or nvim provider precedence.
- Do not change terminal rendering, terminal input routing, pane lifecycle, or SSH behavior.
- Do not add helper-originated tmux switch actions or edge navigation.
- Do not query the default tmux server from helper identity registration.
- Do not capture arbitrary environment variables, command output, terminal buffers, credentials, or scrollback.

**Replan If:**

- A bounded helper cannot observe `TMUX`, `TMUX_PANE`, and focused-terminal proof in the actual "start tmux inside an Ibudo terminal" path.
- The helper requires mutating user tmux config, user shell config, or installing hooks to report identity.
- Correct identity lifecycle requires local-control action dispatch rather than endpoint-owned lifecycle intents.
- Helper identity cannot be scoped to the addressed Ibudo pane using existing `IBUDO_*` launch variables and local-control target freshness checks.

## Task 3: Local Tmux Provider Query And Refresh

**Goal:** The app can build and record fresh tmux provider snapshots for focused local terminal panes using bounded identity hints and timeout-bounded direct tmux queries.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Create: `Ibudo/Tmux/TmuxCommandRunner.swift`
- Create: `Ibudo/Tmux/TmuxContextProvider.swift`
- Use from Task 3.0: `Ibudo/Tmux/TmuxIdentityRegistry.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTmuxTests.swift`
- Generated/config only if a new Xcode test file is created: `project.yml`, `Ibudo.xcodeproj/project.pbxproj`

**Contract Delta:**

- Consume a fresh `TmuxTerminalIdentityHint` from the Task 3.0 helper identity registry for a focused or last terminal-like local terminal pane before querying tmux.
- Do not store arbitrary environment variables.
- Do not infer active tmux state from foreground process name, terminal title, prompt text, or scrollback.
- Do not silently query the default tmux server when a pane-scoped identity hint is unavailable.
- Query tmux with the required query argv shapes and a short timeout. Every `display-message`, `list-sessions`, `list-windows`, `list-panes`, and `list-clients` argv must include the matching socket selector from the focused identity hint or current provider snapshot.
- Record client identity only when `list-clients` output can be matched to the focused terminal proof from the identity hint. If the proof is missing, stale, or ambiguous, record `tmux_client_identity_unavailable`, omit session rows, and refuse session switching before runner execution.
- Build selectable windows only from the active session. Build selectable panes only from the active window, or from the active session when the provider explicitly defines session-scoped pane selection.
- Classify missing tmux, missing server, missing target, timeout, parse failure, command failure, unsupported pane kind, and stale hint with stable diagnostic codes.
- Record fresh available providers through `RuntimeLaunchBootstrap.recordTmuxTerminalContextProvider(_:for:)`.
- On query failure, preserve previous provider details only as stale diagnostic context; stale details must not provide `tmux_active_pane` cwd.
- Schedule refresh when a local terminal-like pane becomes focused and has a usable identity hint.
- Refresh before or during command palette open if the captured context has a stale or missing tmux provider and a usable identity hint exists.
- Remove provider state when the owning pane is closed or destroyed.
- Do not add continuous polling.

**Required Evidence:**

- Before implementation, add component tests with a fake tmux runner and fake identity provider that fail because refresh coordination and provider recording are absent.
- After implementation:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
```

- Expected passing evidence: tests prove focus refresh records a provider after Task 3.0 helper identity is available, fake query argv for `display-message`, `list-sessions`, `list-windows`, `list-panes`, and `list-clients` include the matching provider socket selector, missing identity or missing socket identity records `tmux_identity_unavailable` without querying default tmux, `list-clients` is matched to the focused terminal proof before client identity is recorded, missing or ambiguous client proof records `tmux_client_identity_unavailable`, session rows are recorded only after an unambiguous client match, query success advances provider generation, selectable windows are limited to the active session, selectable panes are limited to the active window or provider-defined active session scope, query failure creates stale diagnostic state, stale hint, missing tmux/no server/timeout/missing target/parse failure/command failure are classified, fallback context remains usable without `tmux_active_pane` cwd, pane close removes provider state, and SSH panes are skipped.

**Implementation Guidance:**

- Keep the command runner injectable so tests never spawn real tmux.
- Keep `Process` execution in app-owned code, off the main actor.
- Resolve the `tmux` executable from the terminal launch environment or a controlled app lookup path.
- Prefer active-pane data from `display-message` for the focused pane, then use list queries for palette rows and diagnostics.
- Keep result-set limits aligned with `TerminalContextProviderDetailLimits`.

**Allowed Freedom:**

- Add a small coordinator type if it keeps `RuntimeLaunchBootstrap` from absorbing query policy.
- Add narrow identity-registry helpers if Task 3 query scheduling needs to distinguish missing, stale, and unavailable helper identity.

**Do Not Change:**

- Do not add helper endpoint intents or local-control allowlist entries beyond Task 3.0 identity lifecycle.
- Do not add helper-originated tmux switch requests to local control.
- Do not change terminal rendering, terminal input routing, pane lifecycle, SSH behavior, or nvim provider behavior.
- Do not create or manage tmux sessions/windows/panes.

**Replan If:**

- Identity cannot be scoped to the focused Ibudo pane without arbitrary environment capture or scrollback parsing.
- Task 3.0 helper identity is unavailable or cannot produce a fresh `TmuxTerminalIdentityHint`.
- Focused tmux client identity cannot be proven from bounded terminal/client proof matched against `list-clients`.
- Direct tmux queries require control mode, a persistent tmux client, or long-running process ownership.
- Query refresh would require continuous polling to meet the spec.

## Task 4: Tmux Actions And Payload-Bearing Root Search

**Goal:** `IbudoCommands` registers tmux switch actions and emits concrete command palette rows from captured resolved tmux context.

**Files / Ownership:**

- Create: `IbudoCommands/Tmux/TmuxActionHandlers.swift`
- Create: `IbudoCommands/RootSearch/TmuxRootSearchSource.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/TmuxActionSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/TmuxRootSearchSourceSwiftPMTests.swift`

**Contract Delta:**

- Add action descriptors for `tool.tmux.select_session`, `tool.tmux.select_window`, and `tool.tmux.select_pane`.
- Descriptors live in `IbudoCommands`, use `.terminal` category and `.terminalPane` context, require no confirmation, and mark side effects as external tmux state mutation.
- Payload schemas require the matching tmux id key and allow optional `pane_id`.
- Payload validation rejects empty ids, malformed tmux ids, wrong payload types, missing required ids, and stale addressed pane ids before invoking injected handlers.
- Action handlers receive the captured `ActionContextSnapshot`.
- If `pane_id` is omitted, runtime selection must use focused or last terminal-like local terminal context from the captured action context.
- Add `TmuxRootSearchSource` reading only captured resolved context.
- Emit rows only when tmux provider state is fresh and available.
- Session rows require safe client-target proof from the focused terminal identity matched against `list-clients`. Emit session rows only after an unambiguous match; when proof is missing or ambiguous, omit session rows and leave `tmux_client_identity_unavailable` to diagnostics/copy-context output.
- Window rows require matching targets in the active session from the current provider snapshot.
- Pane rows require matching targets in the active window from the current provider snapshot, or in the active session when the provider explicitly defines session-scoped pane selection.
- Rows use `RootSearchAction.payload` to dispatch concrete `ActionRequest` values.
- Searchable text includes bounded session/window/pane ids and names.
- Active targets appear as successful no-op rows or active-state subtitles without command execution.
- Rows stay absent when tmux is unavailable, stale, invalid, not registered, not applicable, or unsupported.
- Static `ActionRootSearchSource` behavior remains unchanged for required-payload actions.

**Required Evidence:**

- Before implementation, add focused SwiftPM tests that fail because tmux descriptors and root-search rows do not exist.
- After implementation:

```sh
swift test --filter IbudoCommandsSwiftPMTests
```

- Expected passing evidence: tests prove exact action IDs, payload schemas, malformed payload rejection, optional `pane_id` behavior, injected handler context delivery, fresh-provider row emission, no rows for stale/unavailable providers, session rows appear only after an unambiguous focused-client match, session-row omission when proof is missing or ambiguous, window rows exclude inactive-session targets, pane rows exclude targets outside the active window or provider-defined active session scope, active-state subtitles, and concrete row payloads.

**Implementation Guidance:**

- Mirror the `NvimActionHandlers` injection pattern for action descriptors and payload parsing.
- Mirror `SnippetRootSearchSource` for payload-bearing row construction.
- Keep target-existence checks that require the current provider snapshot in the injected app/runtime handler if that avoids duplicating app state in `IbudoCommands`.
- Keep row titles concise and searchable; do not add new command palette UI mode or child flow.

**Allowed Freedom:**

- Add tmux-specific value helpers in `IbudoCommands` if keeping all payload parsing in `TmuxActionHandlers` becomes noisy.
- Reuse existing root-search categories if a new category is not needed.

**Do Not Change:**

- Do not loosen `ActionRootSearchSource` required-payload filtering.
- Do not change snippet, nvim, file-preview, SSH, pane, workspace, or git action descriptors.
- Do not add local-control action allowlist entries for tmux.

**Replan If:**

- Payload-bearing tmux rows cannot be generated from captured context without live provider reads from `IbudoCommands`.
- Supporting tmux rows requires a command palette UI redesign.

## Task 5: Runtime Action Execution, Palette Wiring, And Diagnostics

**Goal:** Runtime wiring executes safe tmux switch actions, refreshes provider state after success, updates palette results through provider mutation, and records bounded diagnostics.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Create or modify: `Ibudo/Tmux/TmuxRuntimeTraceRecorder.swift`
- Modify: `Ibudo/TerminalContext/TerminalContextTraceRecorder.swift`
- Modify only if copy-context is the diagnostics surface: `IbudoCommands/BuiltInShellActions.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTmuxTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTraceTests.swift`
- Test if copy-context formatting changes: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInShellActionsSwiftPMTests.swift`
- Generated/config only if a new Xcode test file is created: `project.yml`, `Ibudo.xcodeproj/project.pbxproj`

**Contract Delta:**

- Add tmux action handlers to `ActionRegistry.builtIns(...)` wiring.
- Compose `TmuxRootSearchSource` beside `ActionRootSearchSource` and `SnippetRootSearchSource` in `RuntimeLaunchBootstrap.commandPaletteController`.
- Use captured `ActionContextSnapshot` to resolve the target Ibudo pane for tmux actions.
- Require the current provider socket identity for every switch action; missing socket identity refuses before runner execution.
- Refuse stale addressed pane ids, unsupported pane kinds, missing providers, stale providers, unavailable targets, out-of-scope window or pane targets, missing or ambiguous focused-client proof for session switch, and malformed payloads without running tmux.
- Preserve synchronous validation and refusal before scheduling any tmux runner work.
- Execute `switch-client`, `select-window`, and `select-pane` equivalents only against explicit targets from the active provider scope and with the provider socket selector in argv. Session switching must target the client proven by matching the focused Ibudo terminal to `list-clients`.
- Treat selecting an already active target as a successful no-op and record a bounded diagnostic receipt.
- `ActionHandler`, `ActionDispatcher.dispatch`, and `CommandPaletteController` are synchronous today. Do not block them waiting for tmux command completion or claim a synchronous switch result.
- Use a narrow tmux-specific async completion path owned in app/runtime/palette wiring, or a scoped dispatch API extension if the repo requires it. Do not redesign the whole action dispatcher or command palette.
- After synchronous validation succeeds, return only an immediate scheduled receipt, run the switch command off the main actor through the injectable tmux runner, and record final switch success or failure from the async completion.
- On async success, refresh provider context and refresh open command palette rows through existing provider mutation behavior.
- On async failure, record `terminal.context.tmux.select_failed`, keep Ibudo focus/layout/session state unchanged, and reopen the palette or surface concise palette feedback through the narrow completion path.
- Record required tmux trace events with bounded attributes only.
- Own the diagnostic/copy-context formatter or equivalent diagnostics surface that exposes bounded tmux session, window, pane, active state, current command, current path, and pane pid from the provider snapshot.
- Expose current path through the existing cwd redaction/truncation policy and expose only the bounded current-command value, not full command lines.
- Do not include terminal buffers, command output, full command lines, raw stdout/stderr, unbounded paths, arbitrary environment, credentials, or token-like values in traces, diagnostics, or copied context.

**Required Evidence:**

- Before implementation, add component tests that fail because tmux handlers are unavailable and palette rows are not composed.
- After implementation:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
```

- If copy-context formatting changes:

```sh
swift test --filter IbudoCommandsSwiftPMTests
```

- Expected passing evidence: tests prove registry wiring, palette source composition, no-op active target behavior, fake runner argv for session/window/pane selection includes the current provider socket selector, session selection argv targets the client proven by matching the focused Ibudo terminal to `list-clients`, missing socket identity refuses before runner execution, no runner call for stale addressed `pane_id`, missing provider, unsupported pane kind, missing target, out-of-scope window or pane target, malformed payload, unavailable or ambiguous client proof, stale provider, or already-active target, immediate dispatch does not wait for runner completion, async success refreshes provider state, async failure reopens or reports concise palette feedback, provider mutation refreshes open palette rows, diagnostic/copy-context exposure of required bounded tmux fields, and trace redaction.

**Implementation Guidance:**

- Keep runtime target validation close to the runner call so the code can prove the exact snapshot used for command execution.
- Prefer small private helpers for target lookup and diagnostic result construction.
- Reuse existing command palette dispatch and usage-score behavior without adding a tmux-specific mode.
- Keep any async completion hook app-scoped and tmux-specific unless another in-repo action already needs the same dispatch extension.

**Allowed Freedom:**

- Split runtime tests by provider refresh, palette rows, action dispatch, and trace recording if one test file becomes too large.
- Add an app-only result enum for tmux command execution if it makes failure classification clear.

**Do Not Change:**

- Do not mutate local-control allowlists or endpoint protocols beyond Task 3.0 identity lifecycle.
- Do not change command palette overlay layout.
- Do not change nvim action behavior, nvim precedence, or nvim file routing.
- Do not change terminal close, paste, focus, layout, or session persistence behavior except provider cleanup for closed/destroyed panes.

**Replan If:**

- Safe session switching cannot be proven with a fresh, unambiguous client identity.
- Runtime command execution needs shell strings, blocking main-actor work, or long-lived tmux control-mode clients.
- Palette refresh requires a new command palette architecture.
- Async tmux completion cannot be surfaced without broad action dispatcher or command palette redesign.

## Task 6: Project Membership, Manual Acceptance Notes, And Closeout

**Goal:** Xcode membership, focused verification, manual acceptance evidence, and tracked-task documentation are complete without pulling in downstream scope.

**Files / Ownership:**

- Modify if needed: `project.yml`
- Generated if needed: `Ibudo.xcodeproj/project.pbxproj`
- Create: `docs/specs/2026-07-03-ibudo-terminal-context-03-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

**Contract Delta:**

- Add new Xcode component test files to `project.yml` and regenerate the project.
- Record implementation evidence in a completion doc after code verification.
- Update the task-completion tracker row for `terminal-context.03` with design, plan, and completion evidence.
- Keep manual running-app tmux acceptance user-owned unless the user explicitly asks the implementer to perform it; do not replace deterministic tests with manual checks where a fake runner or pure module test can prove the behavior.
- Document manual acceptance as pending user signoff if the implementer cannot run the actual tmux interaction scenario, including which automated evidence already passed and which UI interactions remain manual.

**Required Evidence:**

- If `project.yml` changes:

```sh
just generate
```

- Plan and docs whitespace checks for new untracked docs:

```sh
git diff --no-index --check /dev/null docs/plans/2026-07-03-ibudo-terminal-context-03.md
git diff --no-index --check /dev/null docs/specs/2026-07-03-ibudo-terminal-context-03-completion.md
git diff --check
```

- Expected passing evidence: generated project includes new test files, completion doc links implementation verification, tracker marks `.03` complete only after evidence exists, and manual acceptance status is explicit.

**Implementation Guidance:**

- Keep closeout docs concise and evidence-based.
- If manual acceptance is user-owned, record what automated and runtime evidence passed and what remains for user visual/interaction signoff.
- Do not stage or commit unless explicitly requested.

**Allowed Freedom:**

- If implementation adds no new Xcode test files, leave `project.yml` unchanged.
- If the user explicitly asks to skip closeout docs, stop and report that this deviates from the tracked task workflow.

**Do Not Change:**

- Do not mark `.05`, command-system CLI work, full helper action/edge work, or remote tmux work as complete.
- Do not add downstream-task evidence to the `.03` completion row.

**Replan If:**

- The task-completion tracker has changed shape and no longer accepts the existing design/plan/completion evidence links.
- Manual acceptance becomes mandatory before code can be considered implemented.

## Final Verification

Run the smallest focused checks while iterating, then gather completion-defining evidence with:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
```

If `project.yml` changes:

```sh
just generate
```

Before completion, run scoped exclusion scans over production, test, and configuration paths:

```sh
rg -n "edge navigation|control-mode|control mode|remote tmux|SFTP|command-system\\.06" Ibudo IbudoCore IbudoCommands IbudoPaneRuntime IbudoTerminalRuntime SwiftPMTests IbudoTests project.yml
rg -n "LocalControlActionAllowlist|local-control allowlist|tool\\.tmux" IbudoCommands/LocalControl Ibudo/LocalControl SwiftPMTests/IbudoCommandsSwiftPMTests IbudoTests/LocalControlEndpointTests.swift
```

Expected scan evidence:

- No helper install/config mutation, public CLI, remote tmux, SFTP, control-mode, or edge-navigation implementation appears in scoped production/test/config paths.
- `tool_context.tmux.*` appears only as identity lifecycle endpoint support, helper requests, and focused tests.
- `tool.tmux.*` appears only in action descriptor, root-search, runtime dispatch, diagnostics, and focused tests; it does not appear as an allowed local-control action.

Run final whitespace checks:

```sh
git diff --no-index --check /dev/null docs/plans/2026-07-03-ibudo-terminal-context-03.md
git diff --no-index --check /dev/null docs/specs/2026-07-03-ibudo-terminal-context-03-design.md
git diff --check
```

For new untracked docs, also run:

```sh
git diff --no-index --check /dev/null docs/specs/2026-07-03-ibudo-terminal-context-03-completion.md
```

Manual running-app acceptance remains user-owned unless explicitly assigned. The automated checks above should cover deterministic behavior; the manual acceptance scenario is limited to real UI/runtime interaction quality:

- Focus a local terminal pane, start tmux, and verify diagnostics identify session, window, active pane, current command, current path, and pane pid.
- With no nvim provider active, verify resolved cwd source becomes `tmux_active_pane`.
- Register nvim inside tmux and verify `nvim_plugin` remains the cwd source while nvim is fresh.
- Let nvim become stale and verify cwd falls back to tmux, then shell/requested if tmux becomes stale or unavailable.
- Open the command palette and switch tmux session, window, and pane from rows.
- Verify tmux switch dispatch does not freeze the palette while the runner is pending; success refreshes rows, and failure reopens or reports concise palette feedback.
- Kill or detach the tmux server and verify the terminal remains usable while tmux context degrades explicitly.
