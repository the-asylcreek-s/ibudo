# Ibudo Command System 05 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Implement the helper-only local app control endpoint described by `command-system.05`.

**Architecture:** Keep protocol, parsing, allowlist, and error mapping in `IbudoCommands`; keep live runtime resolution, Unix-domain socket lifecycle, dispatch bridging, tracing, and terminal environment injection in the app target. The endpoint resolves helper requests to `ActionContextSnapshot` values and dispatches through `ActionDispatcher` with `ActionDispatchConfirmation.none`, so existing action validation, availability, and confirmation policy remain authoritative.

**Tech Stack:** Swift 6, Foundation/Darwin Unix-domain sockets, SwiftPM tests, XCTest component tests, XcodeGen `project.yml`, Ibudo `just` recipes.

**Source Spec:** `docs/specs/2026-07-02-ibudo-command-system-05-design.md`

---

## Repo Reconciliation

- Verified: the source spec is the only unstaged repo artifact and maps to catalog task `command-system.05: Local App Control Endpoint`.
- Verified: `docs/specs/2026-06-02-ibudo-task-catalog.md` marks `.05` as depending on `command-system.04`, `panes-layout.03`, and `panes-layout.04`; `docs/specs/2026-06-02-ibudo-task-completion.md` marks `.04` complete and `.05` not started.
- Verified: `ActionID`, `ActionRequest`, `ActionPayload`, and `ActionConfirmationPrompt` live in `IbudoCore/Actions/ActionContracts.swift`.
- Verified: `ActionDispatcher` owns registry validation, availability, confirmation, and dispatch result mapping in `IbudoCommands/ActionDispatcher.swift`.
- Verified: `ActionContextSnapshot` already carries workspace, workspace tab, focused pane, last terminal-like pane, panel, and repo context.
- Verified: `WorkspaceStore` can find the owner for a workspace tab or pane through `workspace(containingTabID:)` and `workspace(containingPaneContentID:)`.
- Verified: `WorkspaceTabStore` records selected tabs, focused panes, last terminal-like panes, display indexes, and pane contents.
- Verified: `TerminalRuntimeBootstrap.terminalEnvironment(for:in:)` currently injects `IBUDO_WORKSPACE_TAB_ID`, `IBUDO_PANE_ID`, and `IBUDO_PANE_INDEX`, but not `IBUDO_WORKSPACE_ID`, `IBUDO_SOCKET_PATH`, or `IBUDO_APP_BOOT_ID`.
- Verified: `SessionEnvironmentSanitizer` already denies persisted restore of `IBUDO_WORKSPACE_ID`, `IBUDO_WORKSPACE_TAB_ID`, `IBUDO_PANE_ID`, `IBUDO_PANE_INDEX`, and `IBUDO_SOCKET_PATH`; it does not yet deny `IBUDO_APP_BOOT_ID`.
- Verified: `workspace_tab.goto`, `workspace_tab.next`, `workspace_tab.previous`, and `pane.clear_title` already exist as descriptors, but the `.05` spec allows `workspace_tab.goto` and explicitly defers `workspace_tab.next`, `workspace_tab.previous`, and `pane.clear_title` from helper endpoint dispatch.
- Verified: app and module sources are folder-based in `project.yml`; new app or SwiftPM source files do not need explicit source membership edits. New component-test files must be added to the `IbudoComponentTests` source list.
- Verified: SwiftPM test target membership is folder-based in `Package.swift`.

## Local Command Policy

- Do not commit unless the user explicitly requests it.
- Use repo `just` recipes for Xcode workflows so shared DerivedData, serial testing, and `-enableCodeCoverage NO` remain intact.
- Run Swift, Xcode, XcodeGen, and `just` commands according to the repo policy for non-sandboxed execution.
- Prefer focused test selectors while iterating; broad suites are slow.
- Keep reusable build state under the shared DerivedData path from `justfile`; do not create persistent build state under `/private/tmp`.
- After adding component tests or changing target membership, update `project.yml` and run `just generate`.
- Pure protocol and policy tests belong under `SwiftPMTests/<TargetName>SwiftPMTests/`; app-runtime and socket lifecycle tests belong in the Xcode component test target.

## File / Ownership Map

- Create: `IbudoCommands/LocalControl/LocalControlEnvelope.swift`
  Owns request, response, intent, source, address, and JSON envelope models.
- Create: `IbudoCommands/LocalControl/LocalControlHandles.swift`
  Owns canonical handle parsing and supported selector parsing.
- Create: `IbudoCommands/LocalControl/LocalControlErrors.swift`
  Owns stable `.04`/`.05` control error codes, JSON failure envelopes, and non-dispatch error mapping.
- Create: `IbudoCommands/LocalControl/LocalControlAllowlist.swift`
  Owns the explicit helper action allowlist and endpoint intent support policy.
- Create: `IbudoCommands/LocalControl/LocalControlDiscovery.swift`
  Owns discovery record models, helper-side discovery probe implementation, probe validation, and failure classification. Keep filesystem/socket IO here only if it stays Foundation/Darwin-only and does not need app runtime state.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlEnvelopeSwiftPMTests.swift`
  Proves JSON, envelope, handle, selector, error, and probe classification contracts.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlAllowlistSwiftPMTests.swift`
  Proves allowlist inclusion, exclusion, and dispatcher-result mapping policy.
- Create: `Ibudo/LocalControl/LocalControlRuntimeIdentity.swift`
  Owns app boot ID, instance ID, and endpoint capability snapshots.
- Create: `Ibudo/LocalControl/LocalControlTargetResolver.swift`
  Owns workspace/tab/pane handle resolution, selector resolution, freshness checks, and `ActionContextSnapshot` construction.
- Create: `Ibudo/LocalControl/LocalControlDispatchBridge.swift`
  Owns payload target normalization, dispatcher calls, availability calls, and control-result mapping.
- Create: `Ibudo/LocalControl/LocalControlDiscoveryStore.swift`
  Owns private runtime directory creation, atomic discovery publish, liveness checks, and safe cleanup.
- Create: `Ibudo/LocalControl/LocalControlSocketServer.swift`
  Owns Unix-domain socket bind/listen/accept, one-request framing, byte limits, deadlines, peer UID validation, and shutdown.
- Create: `Ibudo/LocalControl/LocalControlEndpoint.swift`
  Owns request decode, source authorization before target resolution, endpoint-owned intents, bridge invocation, response encoding, and request traces.
- Create: `Ibudo/LocalControl/LocalControlTraceRecorder.swift`
  Owns bounded runtime trace spans/events for endpoint lifecycle and request outcomes using existing `RuntimeTraceRecorder`.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Owns endpoint construction, degradation behavior, and runtime dependencies.
- Modify: `Ibudo/IbudoApp.swift`
  Owns app lifecycle start/stop hooks only if `RuntimeLaunchBootstrap` cannot own clean shutdown alone.
- Modify: `Ibudo/TerminalRuntimeBootstrap.swift`
  Owns terminal-like pane environment injection.
- Modify: `Ibudo/SessionPayloads.swift`
  Owns restore-time sanitization for `IBUDO_APP_BOOT_ID`.
- Test: `IbudoTests/LocalControlEndpointTests.swift`
  Preferred component-test file for live endpoint, resolver, dispatch bridge, discovery lifecycle, and degradation coverage; adapt to existing component-test organization if a smaller split is clearer.
- Test: `IbudoTests/TerminalRuntimeBootstrapTests.swift`
  Proves terminal environment injection and restore sanitization where existing seams are sufficient.
- Generated/config: `project.yml`
  Add new component-test files to `IbudoComponentTests` only when created.

## Explicit Non-Goals

- Do not implement a public `ibudo` binary, parser, completions, packaging, shell help, or human CLI output.
- Do not implement a durable event stream, NDJSON subscription, sequence cursor, resume gap handling, or CLI-readable diagnostics snapshot.
- Do not implement nvim registration, nvim file routing, tmux context querying, tmux/nvim edge navigation, helper installation, or helper config mutation.
- Do not implement browser automation, raw RPC, terminal byte streaming, scrollback capture, process restore, or terminal mux ownership.
- Do not allow remote SSH helper endpoint calls.
- Do not persist endpoint credentials or endpoint state in SQLite, TOML, or JSONC.
- Do not record command-palette recent usage or frecency for endpoint calls.
- Do not add arbitrary `ActionRegistry` dispatch.

## Task 1: Pure Protocol, Handles, Errors, And Helper Probe

**Goal:** `IbudoCommands` can decode, encode, and probe the helper control contract without starting the app runtime.

**Files / Ownership:**

- Create: `IbudoCommands/LocalControl/LocalControlEnvelope.swift`
- Create: `IbudoCommands/LocalControl/LocalControlHandles.swift`
- Create: `IbudoCommands/LocalControl/LocalControlErrors.swift`
- Create: `IbudoCommands/LocalControl/LocalControlDiscovery.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlEnvelopeSwiftPMTests.swift`

**Contract Delta:**

- Decode `.04` action request envelopes with `intent.action_id` plus `intent.payload`.
- Treat action requests without `intent.kind` as `action.run`.
- Accept `intent.kind` with `intent.action_id` only when the kind is `action.run` or `action.availability`; reject mismatches as `invalid_request`.
- Support endpoint-owned intents: `app.ping`, `app.identify`, `app.capabilities`, and `context.current`.
- Encode stable success and failure response envelopes with `schema_version`, `request_id`, `ok`, and bounded error details.
- Encode stable failure envelopes for `invalid_json`, `invalid_request`, `invalid_selector`, `unsupported_protocol`, `unauthorized_source`, `unsupported_source`, `app_unavailable`, and `control_unavailable`.
- Treat protocol or schema version mismatches as `unsupported_protocol`.
- Decode and validate bounded `source.kind`, `source.tool`, and source instance fields; `.05` supports helper sources only and never treats source fields as action payload.
- Parse canonical `window:`, `workspace:`, `tab:`, `slot:`, and `pane:` handles.
- Parse supported selectors: `window:main`, `workspace:active`, `workspace:#<index>`, `tab:active`, `tab:#<index>`, `pane:focused`, `pane:last_terminal`, and `pane:#<index>`.
- Reject malformed handles/selectors as `invalid_selector`; do not silently coerce Bonsplit IDs or unknown prefixes.
- Model discovery records with protocol, schema version, boot ID, instance ID, PID, bundle ID, socket path, started-at timestamp, capabilities, and actions.
- Implement a helper-side discovery probe that reads `IBUDO_SOCKET_PATH` first, then falls back to the private discovery record.
- The probe validates owner, protocol, schema version, supplied app boot ID, endpoint freshness, process liveness, socket file type, and connectability before reporting a compatible endpoint.
- The probe returns stable `.04` JSON failure envelopes for `app_unavailable`, `control_unavailable`, and `unsupported_protocol`.

**Required Evidence:**

- Add failing SwiftPM tests before implementation for the request-kind compatibility rules, handle/selector parsing, source-field bounds, error response encoding, and probe behavior.
- Add tests proving `invalid_json`, malformed request, `invalid_request`, and unsupported protocol or schema envelopes are stable.
- Add tests proving the probe prefers `IBUDO_SOCKET_PATH`, falls back to the private discovery record, and validates owner, protocol, schema, boot ID, freshness, liveness, socket file type, and connectability.
- Passing focused check after implementation:

```sh
swift test --filter IbudoCommandsSwiftPMTests
```

**Implementation Guidance:**

- Use explicit Swift value types and `Codable` where it keeps the JSON contract direct.
- Keep untrusted string fields bounded at decode or validation boundaries.
- Keep request metadata outside `ActionPayload`; convert JSON payload values into existing `ActionPayload` only for `ActionRequest` construction.
- Keep the helper probe as a library API for future helpers; do not add a public CLI or human output.
- Use injected clock, file metadata, process liveness, and connector seams for probe tests when direct filesystem state is not portable.
- Preferred shape; adapt to existing naming if simpler: `LocalControlRequest`, `LocalControlResponse`, `LocalControlIntent`, `LocalControlAddress`, `LocalControlSource`, `LocalControlErrorCode`, `LocalControlHandle`, `LocalControlSelector`, `LocalControlDiscoveryRecord`.

**Allowed Freedom:**

- Split probe IO out of `IbudoCommands` if filesystem or socket checks need app-owned dependencies. Keep the stable failure classifier in `IbudoCommands`.

**Do Not Change:**

- Do not change `ActionRequest`, `ActionPayload`, or `ActionContextSnapshot`.
- Do not add a new SwiftPM target unless `IbudoCommands` becomes materially incoherent after the pure control contracts are added.

**Replan If:**

- The `.04` envelope cannot be represented without changing existing public action contracts.
- Probe compatibility classification requires app runtime state instead of record, file, process, and socket observations.

## Task 2: Explicit Helper Allowlist And Dispatcher Mapping

**Goal:** Helper action dispatch is constrained to the `.05` initial surface and maps dispatcher outcomes to stable control errors.

**Files / Ownership:**

- Create: `IbudoCommands/LocalControl/LocalControlAllowlist.swift`
- Modify: `IbudoCommands/LocalControl/LocalControlErrors.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlAllowlistSwiftPMTests.swift`

**Contract Delta:**

- Allow endpoint-owned read intents for app, window, workspace, workspace tab, and pane context snapshots.
- Allow these existing action IDs when the owning action descriptor is registered:
  - `pane.focus`
  - `pane.focus_left`
  - `pane.focus_right`
  - `pane.focus_up`
  - `pane.focus_down`
  - `pane.split_right`
  - `pane.split_down`
  - `pane.rename`
  - `pane.toggle_maximize`
  - `pane.close`
  - `workspace_tab.create`
  - `workspace_tab.select`
  - `workspace_tab.rename`
  - `workspace_tab.close`
  - `workspace_tab.goto`
  - `ssh.open_new_pane_modal`
  - `ssh.new_pane`
  - `diagnostics.copy_action_context`
- Exclude `pane.clear_title`, `workspace_tab.next`, and `workspace_tab.previous` even though they already exist.
- Exclude file-preview, snippets, git, session-reset, terminal config, terminal clear, workspace delete, and arbitrary registry actions from `.05`.
- Preserve dispatcher confirmation policy: helper calls never auto-confirm.
- Map dispatcher outcomes:
  - `.succeeded` to `ok: true` with receipt and canonical target handles.
  - `.unavailable` or `.hidden` availability to `action_unavailable` with nested diagnostic code.
  - `.requiresConfirmation` to `confirmation_required`.
  - unknown action failures to `unknown_action`.
  - invalid payload failures to `invalid_payload`.
  - unexpected dispatch failures to `internal_error` unless a more specific control code applies.

**Required Evidence:**

- Add tests proving the included action IDs are accepted when registered.
- Add tests proving excluded existing actions are rejected before dispatch.
- Add tests proving unknown, non-allowlisted, unavailable, invalid-payload, and confirmation-required paths map to stable envelopes.
- Passing focused check:

```sh
swift test --filter IbudoCommandsSwiftPMTests
```

**Implementation Guidance:**

- Keep the allowlist as explicit `ActionID` values, not descriptor category filters.
- Resolve deprecated aliases through `ActionRegistry` only if the canonical action ID is allowlisted.
- Let future tasks extend the allowlist by adding action IDs with owning-task evidence, target requirements, and confirmation behavior.

**Allowed Freedom:**

- The allowlist may return structured reasons for diagnostics, as long as response error codes stay stable.

**Do Not Change:**

- Do not modify built-in action availability or handler behavior in this task.
- Do not include action families merely because their descriptors are registered.

**Replan If:**

- A required initial action has no registered descriptor or has payload requirements that cannot be resolved without implementing another catalog task.

## Task 3: Runtime Target Resolution, Freshness, And Payload Normalization

**Goal:** The app can resolve helper addresses and selectors into canonical targets and dispatcher-ready `ActionRequest` values without mutating runtime state on rejected requests.

**Files / Ownership:**

- Create: `Ibudo/LocalControl/LocalControlRuntimeIdentity.swift`
- Create: `Ibudo/LocalControl/LocalControlTargetResolver.swift`
- Create: `Ibudo/LocalControl/LocalControlDispatchBridge.swift`
- Discovery: `IbudoPaneRuntime/Workspaces/WorkspaceStore.swift`
- Discovery: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Test: `IbudoTests/LocalControlEndpointTests.swift`
- Generated/config: `project.yml` if the new component-test file is used.

**Contract Delta:**

- Resolve `window:main` as the only accepted window handle.
- Resolve `workspace:active`, explicit `workspace:<id>`, and `workspace:#<index>` using `WorkspaceStore`.
- Resolve `tab:active`, explicit `tab:<id>`, and `tab:#<index>` within the resolved workspace.
- Resolve `pane:focused`, `pane:last_terminal`, explicit `pane:<id>`, and `pane:#<index>` within the resolved tab.
- Parse `slot:<id>` as a valid handle but reject it as an action target for `.05` actions.
- Produce a resolved target contract that carries the owning workspace ID, workspace tab ID, `WorkspaceTabStore` owner, pane target, and surface lookup needed for dispatch.
- Non-active workspace, tab, and pane handles either dispatch through the resolved owner or return a stable pre-dispatch error; they never fall back silently to selected workspace state.
- Return `target_not_found`, `ambiguous_target`, `stale_target`, or `invalid_selector` before dispatch when resolution fails.
- Validate same app boot ID, workspace ID, workspace tab ID, pane ID, and context generation when a stale-sensitive action requires freshness.
- Treat `app.ping`, `app.identify`, and `app.capabilities` as not requiring pane freshness unless the request addresses a pane.
- Reject stale-sensitive helper `action.run` and `action.availability` requests that omit required freshness fields as `invalid_request`.
- Reject mismatched boot, workspace, tab, pane, generation, or focus freshness as `stale_request`.
- For directional helper focus and edge-delegation requests, apply the `.04` origin-pane freshness rule before dispatch.
- A focused origin pane succeeds; a matching origin pane focused within the `.04` two-second window succeeds; older or mismatched origins return `stale_request` before dispatch.
- Edge-delegation eligibility only validates `.04` origin freshness in `.05`; terminal-context delegation remains out of scope.
- Build `ActionContextSnapshot` from the resolved workspace, tab, focused pane, and last terminal-like pane.
- Synthesize required target payload keys before registry validation when the resolved canonical target supplies them:
  - `workspace_tab_id`
  - `pane_id`
- Reject supplied payload target keys that disagree with resolved handles as `invalid_payload` with diagnostic code `target_payload_mismatch`.
- Do not synthesize business payload fields such as pane title, SSH host, SSH user, SSH port, or `workspace_tab.goto` index.

**Required Evidence:**

- Add component tests proving canonical handle resolution, selector resolution, missing target, stale request, and payload mismatch behavior.
- Add tests proving directional helper focus and edge-delegation requests accept the focused origin, accept a matching origin within the two-second freshness window, and reject older or mismatched origins before dispatch.
- Add tests proving `pane.focus` receives synthesized `workspace_tab_id` and `pane_id`.
- Add tests proving `pane.rename` still requires a title and `workspace_tab.goto` still requires an index payload from the request.
- Add component tests with at least two workspaces and tabs proving an explicitly addressed non-active workspace, tab, or pane request resolves to the addressed owner and never mutates the selected workspace during resolution.
- Passing focused check; selector is preferred and adaptable to the actual test class:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
```

**Implementation Guidance:**

- Keep all live runtime lookups on the main actor.
- Prefer app-target resolver helpers over widening `IbudoPaneRuntime` public API. Add narrow query helpers only if app code would otherwise duplicate store invariants.
- Represent context generation as endpoint-owned state if no existing generation value exists; increment it when focus, selected workspace/tab, or pane topology changes in the runtime paths already used by the app.

**Allowed Freedom:**

- Context generation may be a small app-owned counter or a value derived from existing runtime revision hooks, provided tests prove stale-sensitive requests fail after relevant focus or topology changes.

**Do Not Change:**

- Do not mutate focus, selected tab, selected workspace, pane layout, or terminal state during target resolution.
- Do not accept Bonsplit IDs as public handles.
- Do not implement terminal-context tasks to get richer tmux or nvim state.

**Replan If:**

- Freshness cannot be proven with existing app runtime signals without adding a broad new context model.
- Resolving a required target would require implementing deferred terminal-context or mux ownership behavior.

## Task 4: Discovery Store And Unix Socket Lifecycle

**Goal:** The app can start, publish, accept one-request local control connections, and stop without exposing a network listener or damaging unrelated filesystem paths.

**Files / Ownership:**

- Create: `Ibudo/LocalControl/LocalControlDiscoveryStore.swift`
- Create: `Ibudo/LocalControl/LocalControlSocketServer.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/LocalControlEndpointTests.swift`
- Generated/config: `project.yml` if needed.

**Contract Delta:**

- Bind a Unix domain stream socket under a short owner-only runtime directory with a short socket filename.
- Assert the constructed socket path fits Darwin `sockaddr_un.sun_path` before bind.
- If no owner-only short path can be created within the Darwin path limit, trace degraded endpoint startup and continue without binding.
- Publish the private discovery record atomically only after the socket is bound and accepting.
- Remove discovery and socket files on clean shutdown.
- On startup, remove only stale Ibudo-owned socket files after validating file type, owner, and liveness.
- Refuse to unlink unknown paths, non-socket paths, owner-mismatched socket paths, or live sockets.
- Enforce one request per connection.
- Read a bounded UTF-8 JSON object, reply with one bounded UTF-8 JSON object, then close.
- Enforce read and dispatch deadlines and map exceeded deadlines to `timeout`.
- Validate accepted peer UID against the app UID before decoding the request.
- Treat bind/listen/start failure as degraded endpoint behavior; the app continues to run and terminal panes continue to launch.
- Surface helper-side observations as stable probe errors:
  - missing socket, dead process, stale unreachable discovery, or no compatible endpoint: `app_unavailable`
  - reachable endpoint with disabled or degraded control service: `control_unavailable`
  - observable protocol or schema mismatch: `unsupported_protocol`

**Required Evidence:**

- Add tests proving atomic publish-after-listen ordering.
- Add tests proving cleanup removes owned stale sockets and refuses unknown non-socket files, live sockets, and owner-mismatched socket paths.
- Add tests proving long temporary-directory inputs do not produce an over-limit bind path, and endpoint startup degrades only after every valid short-path candidate fails.
- Add an isolated live socket test proving `app.ping` request/response over the real framing boundary.
- Add tests proving bind failure does not prevent runtime construction or terminal launch.
- Passing focused check:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
```

**Implementation Guidance:**

- Prefer a compact owner-only runtime directory and socket name, such as a short per-user directory plus `c.sock`; do not use the longer `ibudo-control/<bundle-id>/<instance-id>/control.sock` shape unless the full path fits Darwin `sun_path`.
- Compute the full socket path byte count before bind and fail closed if it cannot fit without truncation.
- Use injected metadata and liveness seams for stale-cleanup tests when the test host cannot create foreign-owned files.
- Use `FileManager` for directory/file operations and Darwin socket APIs for peer credential checks.
- Keep socket server lifecycle cancelable and idempotent.

**Allowed Freedom:**

- The isolated listener test may use a temporary owner-only directory if it removes all files it creates before completion.

**Do Not Change:**

- Do not open loopback HTTP, XPC, or multi-request sessions.
- Do not store bearer tokens or durable endpoint state.
- Do not delete any path unless the stale-cleanup preflight proves it is an owned Ibudo socket artifact.

**Replan If:**

- Peer UID cannot be observed with the chosen Unix socket implementation in the app test host.
- The app sandbox or test host prevents reliable owner-only socket directory creation.

## Task 5: Endpoint Request Handling, Dispatch Bridge, And Traces

**Goal:** The live endpoint handles endpoint-owned intents, availability checks, action dispatch, failures, and bounded runtime traces.

**Files / Ownership:**

- Create: `Ibudo/LocalControl/LocalControlEndpoint.swift`
- Modify: `Ibudo/LocalControl/LocalControlDispatchBridge.swift`
- Create: `Ibudo/LocalControl/LocalControlTraceRecorder.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/LocalControlEndpointTests.swift`

**Contract Delta:**

- `app.ping` returns protocol, schema version, boot ID, instance ID, and readiness.
- `app.identify` returns app identity, PID, bundle ID, selected workspace, selected tab, focused pane, and endpoint capabilities.
- `app.capabilities` returns supported endpoint intents, allowlisted action IDs, and schema version.
- `context.current` returns the addressed or selected action context with canonical handles and context generation.
- Validate protocol/schema and source before target resolution, allowlist checks, availability, or dispatch.
- Require `source.kind == helper` for `.05`; bound `source.tool` and validate it against source policy before diagnostics use it.
- Map peer UID mismatch, missing or malformed source, untrusted source, and authorization policy rejection to `unauthorized_source`.
- Map otherwise authorized but unsupported `source.kind` or helper `source.tool` for the requested intent/action to `unsupported_source`.
- `action.availability` runs target resolution, freshness validation, allowlist policy, payload normalization, and dispatcher availability without running the handler.
- `action.run` runs the same validation path, then dispatches through `ActionDispatcher` with source `local_control` and `ActionDispatchConfirmation.none`.
- Dispatch allowlisted workspace-tab and pane actions through a target-scoped dispatcher, registry, handler set, or equivalent app-owned path that uses the resolved `WorkspaceTabStore` owner and existing operation handlers.
- Explicit non-active targets must not use the global selected-state dispatcher path currently bound to `resolvedWorkspaceStore().selectedTabStore`; they route through the resolved owner or fail before dispatch.
- Helper dispatch does not invoke command-palette `recordUsage`, `CommandUsageStore.recordUse`, or command-palette frecency updates.
- Helper dispatch does not auto-confirm destructive or confirmation-required actions.
- Rejected invalid JSON, malformed, invalid, unauthorized, stale, unsupported, unavailable, and confirmation-required requests return stable JSON failure envelopes.
- Rejected requests do not dispatch; requests rejected before target resolution do not resolve targets.
- Accepted and rejected requests emit bounded runtime traces with request ID, bounded source kind/tool/instance ID, intent kind, action ID, app boot ID, canonical target handles when available, control error code, nested dispatcher diagnostic code when available, and lifecycle failures.
- Traces do not include credentials, terminal buffers, command output, file contents, or unbounded helper payloads.

**Required Evidence:**

- Add tests proving endpoint-owned intents return the required fields.
- Add tests proving invalid JSON, malformed request, `invalid_request`, unsupported protocol/schema, `unauthorized_source`, `unsupported_source`, peer rejection, source-policy rejection, and no-dispatch behavior.
- Add live socket tests proving an allowlisted pane focus request routes through `ActionDispatcher` and existing pane operation handlers.
- Add component tests with at least two workspaces and tabs proving an explicitly addressed non-active workspace-tab or pane action dispatches against the addressed owner and does not mutate the selected workspace, or returns a stable pre-dispatch error when that target shape is unsupported.
- Add tests proving supported active selectors still route through selected workspace and selected tab state.
- Add tests proving `action.availability` does not run handlers.
- Add tests proving a confirmation-required dispatcher result returns `confirmation_required` with no confirmed retry.
- Add tests proving endpoint calls do not record command usage.
- Add trace tests proving accepted and rejected requests record bounded fields and omit raw payload content.
- Passing focused checks:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
swift test --filter IbudoCommandsSwiftPMTests
```

**Implementation Guidance:**

- Reuse `RuntimeLaunchBootstrap.dispatchWithTrace` only if it can be parameterized without recording user dispatch activity or command usage. Otherwise call `ActionDispatcher` directly and record local-control traces separately.
- Preserve the dispatcher as the only path to action handlers.
- Keep endpoint-owned read intents separate from `ActionRegistry`; do not register fake app-control actions.

**Allowed Freedom:**

- A small test-only endpoint harness may inject a custom `ActionDispatcher` to prove confirmation mapping for `workspace_tab.close` without changing production tab-close confirmation policy.

**Do Not Change:**

- Do not bypass `ActionRegistry` validation.
- Do not mutate stores directly from the endpoint.
- Do not alter command-palette usage ranking.

**Replan If:**

- The existing dispatch tracing helper cannot be reused or bypassed without losing required local-control traces or adding user-dispatch side effects.

## Task 6: App Bootstrap, Terminal Environment, And Degraded Operation

**Goal:** The running app owns endpoint startup/shutdown and newly launched terminal-like panes receive helper identity values only when appropriate.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `Ibudo/TerminalRuntimeBootstrap.swift`
- Modify: `Ibudo/SessionPayloads.swift`
- Test: `IbudoTests/TerminalRuntimeBootstrapTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests.swift`
- Test: `IbudoTests/LocalControlEndpointTests.swift`

**Contract Delta:**

- Generate one app boot ID and one endpoint instance ID per runtime startup.
- Start the endpoint after runtime dependencies needed for target resolution and dispatch exist.
- Stop the endpoint and clean discovery/socket files on app/runtime shutdown.
- Inject these environment values into newly launched local and SSH terminal-like panes when the endpoint is available:
  - `IBUDO_SOCKET_PATH`
  - `IBUDO_APP_BOOT_ID`
  - `IBUDO_WORKSPACE_ID`
  - `IBUDO_WORKSPACE_TAB_ID`
  - `IBUDO_PANE_ID`
  - `IBUDO_PANE_INDEX`
- Continue injecting workspace tab, pane, and pane index identity even when the endpoint fails to start.
- Omit `IBUDO_SOCKET_PATH` when no compatible endpoint is available.
- Add `IBUDO_APP_BOOT_ID` to restore environment denied keys so stale boot identity is not persisted.
- Preserve normal terminal launch, tmux, and nvim behavior when endpoint startup is disabled, degraded, or failed.

**Required Evidence:**

- Add tests proving local terminal launch environment includes socket, boot, workspace, tab, pane, and pane index values after endpoint startup.
- Add tests proving SSH terminal launch environment receives the same helper identity values.
- Add tests proving endpoint startup failure does not block terminal launch and omits unusable socket identity.
- Add tests proving restore sanitization removes `IBUDO_APP_BOOT_ID`.
- Passing focused checks:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
```

**Implementation Guidance:**

- Prefer passing a small environment context into `TerminalRuntimeBootstrap` over global mutable state.
- Keep app lifecycle cleanup idempotent so tests can start and stop runtimes repeatedly.
- Keep discovery and socket failures observable through traces, not fatal startup errors.

**Allowed Freedom:**

- If `RuntimeLaunchBootstrap` can own complete cleanup, `IbudoApp.swift` does not need a direct edit.

**Do Not Change:**

- Do not persist socket path or boot identity in session restore.
- Do not require the public CLI for endpoint startup.
- Do not block terminal launch because local control is unavailable.

**Replan If:**

- Terminal environment injection requires changing `IbudoTerminalRuntime` contracts in a way that would affect adapter behavior outside environment key delivery.

## Task 7: Completion Evidence And Tracker Closeout

**Goal:** The tracked `command-system.05` work has repo-local completion evidence without expanding product scope.

**Files / Ownership:**

- Create: `docs/specs/2026-07-02-ibudo-command-system-05-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

**Contract Delta:**

- Record completed behavior and verification evidence for `.05`.
- Mark `command-system.05` complete in the central tracker with links to the design, plan, and completion artifacts.
- Keep deferred work routed to its owning future task by name only where the tracker/spec already does so.

**Required Evidence:**

- Docs whitespace check:

```sh
git diff --check -- docs/specs/2026-07-02-ibudo-command-system-05-completion.md docs/specs/2026-06-02-ibudo-task-completion.md
```

- Vague-filler scan:

```sh
pattern="$(printf '%s' 'T' 'BD|TO' 'DO|FIX' 'ME|un' 'clear|\\?\\?|place' 'holder|may' 'be|should ' 'decide')"
rg -n "$pattern" docs/specs/2026-07-02-ibudo-command-system-05-completion.md docs/specs/2026-06-02-ibudo-task-completion.md
```

The scan must produce no matches.

**Implementation Guidance:**

- Keep completion evidence factual and bounded to `.05`.
- Do not convert deferred work into implementation tasks.

**Allowed Freedom:**

- The completion doc may group evidence by SwiftPM, component, runtime, and source-scan checks.

**Do Not Change:**

- Do not edit the task catalog in this closeout task.
- Do not mark `.06`, terminal-context tasks, or activity-diagnostics tasks complete.

**Replan If:**

- The implementation lands without meeting one of the source spec completion evidence lines.

## Final Verification

Run the smallest set that proves the accepted `.05` contract:

```sh
swift test --filter IbudoCommandsSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just build-debug-app
```

Run generated-project verification after component test membership changes:

```sh
just generate
git diff -- project.yml Ibudo.xcodeproj
```

The generated-project diff must contain only expected target membership or generated project changes.

Run source scans scoped to the new local-control implementation and tests, excluding docs/spec text:

```sh
rg -n "ArgumentParser|CompletionScript|CommandLine|NDJSON|event_stream|sequence_cursor|nvim|tmux|scrollback|terminal byte|browser automation|loopback|http" Ibudo/LocalControl IbudoCommands/LocalControl SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControl* IbudoTests/LocalControl*
```

Expected result: no matches except test names or literals that explicitly assert excluded behavior is rejected.

Run docs checks when Task 7 is complete:

```sh
git diff --check
pattern="$(printf '%s' 'T' 'BD|TO' 'DO|FIX' 'ME|un' 'clear|\\?\\?|place' 'holder|may' 'be|should ' 'decide')"
rg -n "$pattern" docs/plans/2026-07-02-ibudo-command-system-05.md docs/specs/2026-07-02-ibudo-command-system-05-design.md docs/specs/2026-07-02-ibudo-command-system-05-completion.md docs/specs/2026-06-02-ibudo-task-completion.md
```

The scan must produce no matches.

## Replan Triggers

- The Unix socket implementation cannot verify peer UID in the app or component-test host.
- Endpoint startup cannot degrade without breaking terminal launch.
- Target resolution requires terminal-context, tmux, nvim, remote SSH, file-preview, or public CLI behavior outside `.05`.
- Allowlist coverage requires action IDs whose owning tasks are not complete.
- Existing dispatcher confirmation or availability behavior would need endpoint-specific bypasses.
- The app target needs a new module dependency direction that violates current `Package.swift` or `project.yml` boundaries.
