# Ibudo Command System 05 Design

Date: 2026-07-02

Task: `command-system.05: Local App Control Endpoint`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The open points in the docs are implementation choices owned by `.05`. This design resolves them as follows:

- Transport: one-request Unix domain socket, not loopback HTTP or XPC.
- Discovery: private same-user discovery record with no bearer credential.
- Authorization: socket ownership, peer UID validation, source validation, freshness checks, and an explicit action allowlist.
- Initial command surface: helper-only app identity/current-context requests plus allowlisted ActionRegistry dispatch for completed-owner action groups.
- Usage recording: no command-palette frecency writes from endpoint calls.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `.05`, `.06`, `terminal-context.02` through `.05`, and `activity-diagnostics.04`.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed `command-system.01` through `.04`, `panes-layout.03`, `panes-layout.04`, `terminal.05`, `workspace.03`, and `terminal-context.01`.
- `docs/specs/2026-06-30-ibudo-command-system-04-design.md` and completion evidence for handles, selectors, helper envelopes, JSON policy, control errors, authorization semantics, and stale request rules.
- `docs/specs/2026-06-11-ibudo-panes-layout-03-design.md` and `.04` design/completion docs for focused pane state and dispatcher-backed pane operations.
- `docs/specs/2026-06-13-ibudo-terminal-02-design.md` and `terminal.05` for terminal environment identity and the deferred `IBUDO_SOCKET_PATH` boundary.
- `docs/architecture-decisions/05-command-and-action-registry.md`, `27-terminal-tool-context-and-capabilities.md`, and `28-tool-pane-navigation-and-local-integration-endpoint.md`.
- Current code in `IbudoCore`, `IbudoCommands`, `IbudoPaneRuntime`, `IbudoTerminalRuntime`, `IbudoDiagnostics`, and the app bootstrap.
- Local references in `Documents/{warp,cmux,zed,muxy,t3code,ghostty,macterm}` for local-control discovery, socket framing, target resolution, stale socket cleanup, and helper trust boundaries.

## Decision

Implement `.05` as a narrow local helper endpoint:

```text
helper process
  -> private discovery record or IBUDO_SOCKET_PATH
  -> Unix domain socket
  -> control request decoder
  -> source, freshness, target, and allowlist checks
  -> endpoint-owned identity/current-context response
     or ActionDispatcher dispatch preserving dispatcher confirmation policy
  -> one JSON response
```

The endpoint is a callable contract for helpers running inside or near Ibudo terminal-like panes. It is not a public `ibudo` CLI, a scripting engine, a diagnostics event stream, a tmux/nvim integration implementation, or a raw RPC server.

All action-like requests must resolve to stable `ActionID` values and route through `ActionRegistry` and `ActionDispatcher`. The endpoint must never mutate pane focus, split state, tab state, or runtime state through a private shortcut around existing pane operation handlers.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Same-user Unix domain socket with private discovery | Selected | Matches helper use from shell, tmux, and nvim; avoids network exposure; keeps implementation small; fits `.04` local-only requirements. |
| Warp-style broker plus loopback HTTP | Deferred | Strong reference for browser-origin hardening, but excessive before Ibudo has a public CLI or browser-facing control needs. |
| XPC service | Rejected for `.05` | Better for bundled Apple clients, worse for shell, tmux, and nvim helpers that need a simple local endpoint. |
| cmux-style broad control socket | Rejected | Too much CLI/event/control surface for a task that should only unblock helper integration. |

## Scope

Included:

- Start and stop one local control endpoint with the app runtime.
- Publish and clean up a private discovery record for the running app instance.
- Add `IBUDO_SOCKET_PATH`, `IBUDO_APP_BOOT_ID`, `IBUDO_WORKSPACE_ID`, `IBUDO_WORKSPACE_TAB_ID`, `IBUDO_PANE_ID`, and the existing pane index identity where relevant to newly launched terminal-like panes once the endpoint is available.
- Parse and encode `command-system.04` helper envelopes and JSON success/failure envelopes.
- Parse canonical `window:`, `workspace:`, `tab:`, `slot:`, and `pane:` handles.
- Resolve the initial selector set: `window:main`, `workspace:active`, `tab:active`, `pane:focused`, `pane:last_terminal`, and scoped display-index selectors already defined by `.04`.
- Validate same-user access, source identity shape, origin pane, app boot identity, workspace identity, workspace tab identity, pane identity, and context generation freshness for stale-sensitive helper requests.
- Implement an explicit helper control allowlist.
- Support endpoint-owned `app.ping`, `app.identify`, `app.capabilities`, and `context.current`.
- Support `action.availability` and `action.run` only for the explicit initial allowlist.
- Map request, authorization, target, availability, confirmation, and dispatch failures to stable control error codes.
- Emit bounded runtime traces for accepted and rejected control requests.

Excluded:

- Public `ibudo` binary, command parser, completions, packaging, shell help, and human CLI output.
- Durable event stream, NDJSON subscription, sequence cursors, resume gaps, and CLI-readable diagnostics snapshots.
- nvim registration, nvim file routing, tmux context querying, tmux/nvim edge navigation, helper installation, or helper config mutation.
- Browser automation, raw RPC, arbitrary action dispatch, terminal byte streaming, scrollback capture, process restore, or terminal mux ownership.
- Remote SSH helper endpoint calls.
- Persisting credentials or endpoint state in SQLite, TOML, or JSONC.
- Command palette recent-usage/frecency writes for endpoint calls.

## Module Boundary

| Area | Responsibility |
| --- | --- |
| `IbudoCore` | Reuse existing action IDs, payloads, workspace IDs, tab IDs, pane IDs, and diagnostics value types. Add only stable handle wrappers if sharing outside `IbudoCommands` requires it. |
| `IbudoCommands` | Control envelope models, handle parser, selector parser, control error codes, allowlist policy, and ActionDispatchResult-to-control-error mapping. |
| `IbudoPaneRuntime` | Remains the owner of workspace, tab, pane, focus, and topology state. It should expose only the query helpers the resolver needs. |
| `IbudoTerminalRuntime` | Continues to launch terminal-like panes with environment values supplied by the app. It does not own the endpoint. |
| `IbudoDiagnostics` | Reuse runtime trace recording and redaction. Do not add durable event-stream behavior here. |
| `Ibudo` | Unix socket listener, discovery publisher, app boot ID, runtime target resolver, endpoint dispatcher bridge, terminal environment injection, and lifecycle cleanup. |

Do not add a new SwiftPM target unless implementation shows the control models make `IbudoCommands` materially less coherent.

## Transport And Discovery

The endpoint uses a Unix domain stream socket.

Framing:

- One request per connection.
- Client writes one UTF-8 JSON object, then half-closes the write side or otherwise sends write EOF while keeping the read side open.
- Server reads up to a bounded byte limit, returns one UTF-8 JSON response object, then closes.
- Client reads the response before fully closing.
- No multi-request session, no event stream, and no NDJSON.

Discovery record:

```json
{
  "protocol": "ibudo-control",
  "schema_version": 1,
  "app_boot_id": "boot_...",
  "instance_id": "instance_...",
  "pid": 12345,
  "bundle_id": "dev.asyl.ibudo",
  "socket_path": "/.../ibudo-control/instance_.../control.sock",
  "started_at": "2026-07-02T12:00:00+01:00",
  "capabilities": ["app.ping", "app.identify", "context.current", "action.run"],
  "actions": [
    "pane.focus",
    "pane.focus_left",
    "pane.focus_right",
    "pane.focus_up",
    "pane.focus_down",
    "pane.split_right",
    "pane.split_down",
    "pane.rename",
    "pane.toggle_maximize",
    "pane.close",
    "workspace_tab.create",
    "workspace_tab.select",
    "workspace_tab.rename",
    "workspace_tab.close",
    "workspace_tab.goto",
    "ssh.open_new_pane_modal",
    "ssh.new_pane",
    "diagnostics.copy_action_context"
  ]
}
```

Rules:

- Store discovery and socket files under an owner-only per-user runtime directory.
- Write discovery atomically after the socket is bound and accepting.
- Remove discovery and socket files on clean shutdown.
- On startup, remove only stale Ibudo-owned socket files after validating file type, owner, and liveness. Never unlink an unknown non-socket path.
- Discovery records contain no bearer token.
- `IBUDO_SOCKET_PATH` points to the socket path for terminal helpers. `IBUDO_APP_BOOT_ID` lets helpers reject stale inherited environments. `IBUDO_WORKSPACE_ID`, `IBUDO_WORKSPACE_TAB_ID`, `IBUDO_PANE_ID`, and the existing pane index value identify the helper's originating workspace, tab, and pane when the helper runs inside a terminal-like pane.

Helper client/probe failure contract:

- `.05` owns a narrow helper-side discovery probe used by terminal environment checks, isolated listener tests, and future helper wrappers.
- The probe reads `IBUDO_SOCKET_PATH` first, then the private discovery record, validates owner, schema, app boot ID when supplied, endpoint freshness, process liveness, socket file type, and connectability.
- No compatible running endpoint, a missing socket, a dead process, or stale discovery that cannot connect returns the stable `.04` JSON failure envelope with `error.code = "app_unavailable"`.
- A reachable endpoint whose local control service is disabled, degraded, or refuses the request because control is unavailable returns `error.code = "control_unavailable"`.
- An observable protocol or schema mismatch returns `error.code = "unsupported_protocol"`.
- A malformed local discovery record returns `unsupported_protocol` when schema or protocol compatibility can be read and rejected; otherwise it returns `app_unavailable`.
- This probe is not the public `ibudo` CLI, does not parse human commands, does not provide shell help/completions, and does not launch the app. Public CLI no-app behavior remains owned by `.06`.

## Request Model

Requests use the `.04` envelope and keep helper metadata outside `ActionPayload`.

```json
{
  "protocol": "ibudo-control",
  "schema_version": 1,
  "request_id": "req_123",
  "source": {
    "kind": "helper",
    "tool": "nvim",
    "version": "0.1.0",
    "instance_id": "nvim-instance-1"
  },
  "address": {
    "window": "window:main",
    "workspace": "workspace:base",
    "workspace_tab": "tab:...",
    "pane": "pane:...",
    "app_boot_id": "boot_...",
    "context_generation": 42
  },
  "intent": {
    "action_id": "pane.focus_left",
    "payload": {}
  }
}
```

Action intents must accept the `.04` shape of `intent.action_id` plus `intent.payload`. `intent.kind` is optional metadata for endpoint-owned intents; when `intent.action_id` is present and `intent.kind` is omitted, the endpoint treats the request as `action.run`. If `intent.kind` is present with `intent.action_id`, it must be `action.run` or `action.availability`; otherwise the request returns `invalid_request`. Existing `.04` action requests without `intent.kind` remain valid.

Endpoint-owned intents use `intent.kind` without `intent.action_id`.

Endpoint-owned intents:

| Intent | Behavior |
| --- | --- |
| `app.ping` | Returns protocol, schema, app boot ID, instance ID, and readiness. |
| `app.identify` | Returns app identity, pid, bundle ID, selected workspace, selected tab, focused pane, and endpoint capabilities. |
| `app.capabilities` | Returns supported endpoint intents, allowlisted action IDs, and schema version. |
| `context.current` | Returns the current addressed or selected action context with canonical handles and context generation. |
| `layout.get` | Lists the main window, workspaces, tabs, split trees, slots, and panes. |
| `ssh.profiles.list` | Lists SSH profile metadata and the addresses of running panes for each profile. |
| `action.availability` | Resolves the target and returns dispatcher availability for an allowlisted action. |
| `action.run` | Resolves the target and dispatches an allowlisted action through the dispatcher without helper-side confirmation. |

Initial allowlisted action groups:

- endpoint-owned read snapshots for app, window, workspace, tab, and pane context
- pane focus and directional focus from `panes-layout.03`
- pane split, rename, close, and maximize actions from `panes-layout.04`
- workspace-tab create, select, rename, close, and goto actions from completed workspace-tab owners
- SSH picker and SSH new-pane actions from completed SSH owners
- diagnostics copy and snapshot actions where their owning tasks are complete and the actions are already registered

The allowlist is explicit over concrete `ActionID` values and must only include actions whose owning task is complete and whose dispatcher confirmation behavior is already defined. Destructive or external-state actions keep dispatcher confirmation requirements; helper calls cannot auto-confirm them. If a close action such as `workspace_tab.close` requires confirmation, the endpoint must return the stable `confirmation_required` control error instead of confirming on behalf of the helper.

Deferred from the `.05` initial allowlist:

- helper-specific file-open and tool-context actions until their terminal-context owners exist
- `pane.clear_title`, `workspace_tab.next`, and `workspace_tab.previous` until their owning task, target requirements, and helper freshness behavior are named
- remote SSH helper endpoint calls
- arbitrary `ActionRegistry` actions
- user-facing CLI-only command families from `.06`

Future tasks can extend the allowlist deliberately by naming the owning task, action IDs, target requirements, and confirmation behavior.

## Standalone CLI discovery

1. Use `IBUDO_SOCKET_PATH` when set. Otherwise read `/tmp/ibudo-<uid>/<namespace>/endpoint.json`, validate that it belongs to the intended app, and connect to its `socket_path`. The helper defaults to `Ibudo` and accepts an explicit namespace, which `IBUDO_NAMESPACE` overrides. Use one JSON request per connection with `protocol: "ibudo-control"`, `schema_version: 1`, a request ID, and a source such as `{"kind":"helper","tool":"ibudo-cli"}`. After writing, shut down the write side and read the reply.
2. Use `app.identify` for the current `data.app_boot_id`. Use `layout.get` for concrete handles and `data.context_generation`, or `context.current` for a single addressed context. Both inventory intents are advertised by `app.capabilities`.
3. In `action.run` and `action.availability`, send that boot ID and generation in `address`. Concrete `workspace`, `workspace_tab`, and (for pane actions) `pane` can also provide the origins. If targeting by selector, explicitly supply the concrete `origin_workspace`, `origin_workspace_tab`, and, when required, `origin_pane`. An origin pane must belong to the origin tab, and the tab must belong to the origin workspace.
4. On `stale_request` with `context_generation_mismatch`, reread the layout and verify the target before retrying. On `app_boot_id_mismatch`, also reread `app.identify`. The app can adopt the terminal server’s boot ID during startup. Refresh the generation after a successful mutation before sending a follow-up action.

The `layout.get` intent takes no payload. Omit the address to list all workspaces and tabs. Optional filters use concrete handles in `address.workspace` and `address.workspace_tab`. A tab handle alone finds that tab across workspaces. If both are supplied, the tab must belong to the workspace. The read does not require freshness fields.

```json
{"protocol":"ibudo-control","schema_version":1,"request_id":"read-layout","source":{"kind":"helper","tool":"ibudo-cli"},"address":{"workspace":"workspace:base"},"intent":{"kind":"layout.get"}}
```

A one-pane layout can return the following data. The window's `focused_pane` is the layout selection in the active tab. Each tab and each slot also report their local selection. Slot handles are scoped to the tab and identify leaves within its tree.

```json
{"context_generation":42,"windows":[{"handle":"window:main","focused_pane":"pane:p1","workspaces":[{"handle":"workspace:base","index":1,"name":"base","selected":true,"tabs":[{"handle":"tab:t1","index":1,"title":"Terminal","selected":true,"selected_slot":"slot:s1","selected_pane":"pane:p1","maximized_pane":null,"split_tree":{"kind":"leaf","slot":"slot:s1"},"slots":[{"handle":"slot:s1","selected_pane":"pane:p1","panes":[{"handle":"pane:p1","index":1,"kind":"terminal","title":"Terminal"}]}]}]}]}]}
```

A split node has `kind: "split"` and carries `id`, `axis`, `ratio`, `first`, and `second`. The last two fields are child nodes. The socket returns `response_too_large` with the original `request_id` when a response exceeds 64 KiB. Use a workspace or tab filter to narrow an oversized layout response.

Send `{"kind":"ssh.profiles.list"}` as the intent with no payload or address. Its data includes `snapshot_state` and `profiles`. A failed refresh can return the last loaded snapshot with state `refresh_failed`. Initial loading or a failed load without a previous snapshot returns `control_unavailable`. Revisions are decimal strings. Invalid profiles with known IDs have `usable: false` and null display metadata. A usable profile is structurally valid, and connection availability is checked at dispatch.

```json
{"snapshot_state":"loaded","profiles":[{"profile_id":"00000000-0000-0000-0000-000000000001","display_name":"Build host","host_summary":{"host":"build.example","port":null},"favorite":true,"revision":"1","usable":true,"live_panes":[{"window":"window:main","workspace":"workspace:base","workspace_tab":"tab:t1","pane":"pane:p1"}]}]}
```

Pass the returned `profile_id` in the action payload for `ssh.connect_profile`. Inventory includes only host and port in the host summary.

Successful `workspace_tab.create`, `pane.split_right`, `pane.split_down`, and `terminal.new_pane` results add `data.created_handles`. The existing `target` envelope still identifies the original action target. Use the returned window, workspace, tab, and pane fields as applicable to address follow-up actions. The `slot` field identifies the new pane's layout slot.

```json
{"ok":true,"schema_version":1,"request_id":"create","target":{"window":"window:main","workspace":"workspace:base","workspace_tab":"tab:t1"},"data":{"receipt":{"action_id":"workspace_tab.create"},"created_handles":{"window":"window:main","workspace":"workspace:base","workspace_tab":"tab:t2","pane":"pane:p2","slot":"slot:s2"}}}
```

## Authorization And Freshness

Authorization layers:

1. The socket and discovery directory are owner-only.
2. The accepted connection peer UID must match the app process UID.
3. `protocol` and `schema_version` must match supported values.
4. `source.kind` must be `helper` for `.05`.
5. `source.tool` must be a bounded identifier used for policy and diagnostics, not authorization by itself.
6. Action dispatch must pass the helper allowlist; allowlisting authorizes the helper to request dispatch, not to satisfy confirmation.
7. Helper requests that originate inside a terminal-like pane must include or resolve an origin `pane`.
8. Endpoint-owned non-context requests such as `app.ping`, `app.identify`, and `app.capabilities` do not require pane freshness fields unless they address a pane.
9. Helper `action.run` and `action.availability` requests that depend on focused terminal/tool context, `pane:focused`, `pane:last_terminal`, directional focus, edge delegation, or an originating pane must include enough freshness data to prove the request came from the current pane context: app boot ID when available from environment or discovery, workspace ID, workspace tab ID, pane ID, and context generation.
10. Missing required freshness data returns `invalid_request` before dispatch.
11. Mismatched app boot ID, workspace ID, workspace tab ID, pane ID, context generation, or required focus freshness returns `stale_request`.

Freshness rules:

- An explicit existing `pane:<id>` target remains valid even if focus moved, unless the supplied boot or generation is stale.
- Stale-sensitive helper action requests must never dispatch when required boot, workspace, tab, pane, or generation data is omitted.
- Edge-delegation style focus requests from helpers require the origin pane to be focused or recently focused within the `.04` two-second window.
- `pane:focused` and `pane:last_terminal` selectors resolve at request time and return `target_not_found` if no valid target exists.
- Ambiguous selector resolution returns `ambiguous_target`; the endpoint must not pick the first candidate silently.
- Rejected stale, unauthorized, malformed, or unsupported requests do not affect terminal, tmux, or nvim behavior.

## Target Resolution

Target resolution produces canonical handles before any action dispatch.

Default scope:

```text
window:main
  -> selected workspace
  -> selected workspace tab
  -> focused pane or supplied pane selector
```

Rules:

- Canonical handles win over selectors.
- `window:main` is the only accepted window handle in `.05`.
- `workspace:active`, `tab:active`, `pane:focused`, and `pane:last_terminal` are selectors, not persisted identity.
- `workspace:#<index>`, `tab:#<index>`, and `pane:#<index>` require their containing scope.
- `pane:<id>` means `PaneContentID`.
- `slot:<id>` parses as a handle but is not accepted as an action target unless a future action explicitly needs slot identity.
- Bonsplit IDs are never accepted as public handles.

The resolver builds an `ActionContextSnapshot` from the resolved workspace, tab, and pane, then calls the existing dispatcher.

Payload normalization:

- Before `ActionRegistry` validation, the endpoint bridge must synthesize required target payload keys from the resolved canonical handles for allowlisted actions whose existing descriptors require them.
- For `pane.focus`, the bridge supplies `workspace_tab_id` and `pane_id` from the resolved target unless the request already supplies the same values.
- If supplied payload target keys disagree with the resolved canonical handles, the endpoint returns `invalid_payload` with a bounded diagnostic code such as `target_payload_mismatch`; it must not dispatch.
- The bridge must not synthesize non-target business payload fields or bypass descriptor validation.

## Dispatch Bridge

`action.run` dispatches as:

```text
ActionRequest(id, payload)
ActionContextSnapshot(resolved target)
ActionDispatchConfirmation.none
source = "local_control"
```

`ActionDispatchConfirmation.none` means the helper supplied no confirmation grant. The dispatcher still owns confirmation policy, and any required close confirmation must surface as `confirmation_required`.

`action.availability` follows the same target resolution, payload normalization, allowlist, and validation path, but stops at dispatcher availability and never runs the handler.

Mapping rules:

| Dispatcher result | Control result |
| --- | --- |
| `succeeded` | `ok: true` with receipt and target handles. |
| `unavailable` | `ok: false`, `code: action_unavailable`, nested dispatcher diagnostic code. |
| `requiresConfirmation` | `ok: false`, `code: confirmation_required`. Helpers never confirm. |
| `failed` with unknown action | `ok: false`, `code: unknown_action`. |
| `failed` with invalid payload | `ok: false`, `code: invalid_payload`. |
| other failure | `ok: false`, `code: internal_error` unless a more specific `.04` code applies. |

The endpoint must preserve dispatcher validation and availability behavior. It may not pre-run handler code, mutate stores directly, or suppress confirmation-required results.

## Responses And Errors

Use the `.04` JSON envelope:

```json
{
  "ok": false,
  "schema_version": 1,
  "request_id": "req_123",
  "error": {
    "code": "stale_request",
    "message": "The request context is stale.",
    "diagnostic_code": "context_generation_mismatch"
  }
}
```

Required error mappings:

| Condition | Code |
| --- | --- |
| unreadable or invalid JSON | `invalid_json` |
| malformed envelope | `invalid_request` |
| unsupported protocol or schema | `unsupported_protocol` |
| missing socket, unreachable endpoint, bind failure observed by a helper, or no compatible running endpoint | `app_unavailable` |
| reachable endpoint with disabled, degraded, or refused local control | `control_unavailable` |
| peer UID, source, or policy rejection | `unauthorized_source` |
| unsupported helper kind/tool for a request | `unsupported_source` |
| invalid handle or selector syntax | `invalid_selector` |
| missing target | `target_not_found` |
| ambiguous selector | `ambiguous_target` |
| stale handle that used to refer to a known target | `stale_target` |
| boot, generation, or focus freshness failure | `stale_request` |
| unknown action ID | `unknown_action` |
| payload schema failure | `invalid_payload` |
| dispatcher unavailable or hidden result | `action_unavailable` |
| dispatcher requires confirmation | `confirmation_required` |
| bounded read, resolve, or dispatch deadline exceeded | `timeout` |
| unexpected endpoint failure | `internal_error` |

## Diagnostics

Runtime traces should include:

- request ID
- source kind, tool, and instance ID when present
- intent kind when present
- action ID when present
- app boot ID
- canonical target handles after resolution
- control error code
- nested dispatcher diagnostic code when present
- socket bind/listen/start/stop failures
- discovery publish and cleanup failures

Do not log:

- credentials, if a future transport adds them
- raw terminal buffers
- command output
- file contents
- unbounded helper payloads

Endpoint unavailability is degraded behavior. The app should continue to launch terminals, tmux, and nvim normally if the listener cannot start.

## Verification

Prefer SwiftPM tests for pure protocol and policy:

- handle parser accepts canonical window, workspace, tab, slot, and pane handles
- selector parser distinguishes canonical handles from active/index selectors
- request decoder rejects invalid JSON, malformed envelopes, and unsupported schema versions
- response encoder preserves the stable success/failure envelope
- control error mapping covers every `.04` error code used by `.05`
- allowlist rejects unknown, unsupported, confirmation-required, and non-allowlisted actions
- allowlist and discovery include `workspace_tab.create`, `workspace_tab.select`, `workspace_tab.rename`, `workspace_tab.close`, and `workspace_tab.goto`
- allowlist and discovery exclude deferred `pane.clear_title`, `workspace_tab.next`, and `workspace_tab.previous`
- action requests without `intent.kind` remain valid and default to `action.run`
- optional `intent.kind` rejects mismatches with `intent.action_id`
- helper discovery probe maps no compatible endpoint, missing socket, dead process, and stale unreachable discovery to `app_unavailable`
- helper discovery probe maps disabled or degraded local control to `control_unavailable`
- helper discovery probe maps observable protocol or schema mismatch to `unsupported_protocol`
- malformed discovery records return stable JSON failures according to the compatibility rule
- helper `action.run` and `action.availability` requests that omit required freshness fields return stable JSON errors and do not dispatch
- payload normalization supplies `workspace_tab_id` and `pane_id` for `pane.focus`
- payload target mismatch returns a stable JSON error before dispatcher validation
- dispatcher result mapping preserves nested diagnostic codes

Use focused Xcode/component tests for app-runtime behavior:

- endpoint startup publishes discovery after the socket is accepting
- shutdown removes only Ibudo-owned discovery/socket files
- stale socket cleanup does not unlink non-socket files
- terminal launch environment includes `IBUDO_SOCKET_PATH`, `IBUDO_APP_BOOT_ID`, `IBUDO_WORKSPACE_ID`, `IBUDO_WORKSPACE_TAB_ID`, `IBUDO_PANE_ID`, and the existing pane index identity where relevant
- live socket request can run `app.ping`
- live socket request can run `pane.focus`, a directional focus action, or another explicitly allowlisted completed-owner action through the dispatcher
- live socket request for `workspace_tab.close` uses dispatcher confirmation policy and returns `confirmation_required` when tab close requires confirmation
- missing helper freshness fields, stale boot ID, stale workspace ID, stale workspace tab ID, stale pane ID, stale generation, unauthorized peer/source, malformed request, unsupported action, unavailable action, and confirmation-required dispatch return stable JSON errors before dispatch where applicable
- endpoint bind failure degrades to normal app behavior without breaking terminal launch

Runtime evidence should include at least one real local socket request/response in the app test host or a narrowly isolated listener test. Code-only inspection is not enough for the socket boundary.

## Completion Evidence

`command-system.05` is complete when:

```text
The running app exposes one local same-user helper endpoint without requiring the public CLI.
The app publishes a private discovery record and injects socket, app boot, workspace, workspace tab, pane, and pane index identity into newly launched terminal-like panes.
Helper requests carry source, address, optional instance identity, app boot, workspace, workspace tab, pane, and context freshness data when stale-sensitive action requests require them.
Canonical handles and supported selectors resolve to ActionContextSnapshot values.
Allowlisted pane focus requests route through ActionRegistry, ActionDispatcher, and existing pane operation handlers.
The endpoint allowlist covers the named initial completed-owner action groups, including workspace-tab create, select, rename, close, and goto, and explicitly defers incomplete-owner and helper-unsafe actions.
Action requests remain compatible with the `.04` `intent.action_id` plus `intent.payload` shape.
The helper-side discovery probe returns `app_unavailable`, `control_unavailable`, or `unsupported_protocol` according to the observed failure class.
The dispatch bridge resolves canonical handles and normalizes required target payload keys before registry validation.
Malformed, unauthorized, stale, unsupported, unavailable-app, unavailable-action, and dispatcher confirmation-required requests return stable JSON error envelopes.
Endpoint failure does not break normal terminal, tmux, or nvim behavior.
Focused SwiftPM and Xcode/component evidence covers parser, policy, dispatch bridge, socket lifecycle, terminal environment, and degradation behavior.
```
