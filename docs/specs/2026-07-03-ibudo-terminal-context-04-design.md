# Ibudo Terminal Context 04 Design

Date: 2026-07-03

Task: `terminal-context.04: nvim Trusted Context And File Routing`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The catalog, completion tracker, ADR 27, ADR 28, completed
`terminal-context.02`, `command-system.05`, and `file-preview.02` work answer the
product boundary. Local references help with trust, stale socket handling,
path routing, helper identity, and degradation, but they do not change the task
scope.

This design resolves the remaining implementation choices as follows:

- Use `ibudo.nvim` as the only trusted nvim source.
- Extend local control with nvim-owned endpoint intents for registration,
  heartbeat/update, and unregister.
- Extend nvim provider snapshots with instance identity, buffers, RPC address,
  and freshness metadata.
- Route app-to-nvim file opens through a registered nvim RPC address supplied by
  the plugin, never blind socket scanning.
- Route nvim-to-Ibudo file-pane requests through existing `file_preview.open`
  after trusted instance and path validation.
- Defer line/column routing, helper installation, public CLI behavior, tmux,
  and cross-tool directional navigation.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `terminal-context.04`
  scope, dependencies, exit criteria, and downstream tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed
  `terminal-context.02`, `command-system.05`, and `file-preview.02`.
- `docs/architecture-decisions/27-terminal-tool-context-and-capabilities.md`.
- `docs/architecture-decisions/28-tool-pane-navigation-and-local-integration-endpoint.md`.
- `docs/specs/2026-07-03-ibudo-terminal-context-02-design.md` and completion
  evidence.
- `docs/specs/2026-07-02-ibudo-command-system-05-design.md` and completion
  evidence.
- `docs/specs/2026-07-01-ibudo-file-preview-02-design.md` and completion
  evidence.
- Current code around `NvimTerminalContextProviderSnapshot`,
  `TerminalContextProviderStore`, `TerminalContextResolver`,
  `LocalControlEnvelope`, `LocalControlTargetResolver`,
  `LocalControlActionAllowlist`, `FilePreviewActionHandlers`, and
  `WorkspaceTabStore.createOrFocusLocalFilePreviewPane`.
- Local references under
  `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`.

## Reference Lessons

| Reference | Lesson for `.04` |
| --- | --- |
| Warp local control | Discovery is not authority; validate source, instance, action, and target at dispatch time. |
| cmux socket/file-open paths | Treat stale sockets and invalid file paths as explicit failure states, and reuse existing file surfaces where possible. |
| Zed open-path handling | Position parsing is useful but not required for baseline file routing. |
| Muxy helper identity | Pass pane/workspace/socket identity through terminal environment and revalidate permissions before dispatch. |
| Macterm/Ghostty | Treat terminal-derived hints as degraded context, not hard authority. |
| T3 Code contracts | Keep app APIs, terminal APIs, and filesystem APIs separated by explicit IDs and structured errors. |

## Decision

Implement `.04` as a narrow trusted nvim context and file-routing layer:

```text
ibudo.nvim
  -> reads IBUDO_SOCKET_PATH / IBUDO_APP_BOOT_ID / pane identity
  -> registers nvim instance context with local control
  -> sends heartbeat/update/unregister
  -> asks Ibudo to open trusted local files in file preview panes

Ibudo
  -> validates helper source, instance, pane, app boot, and freshness
  -> records nvim provider state in TerminalContextProviderStore
  -> lets TerminalContextResolver keep nvim as highest cwd precedence
  -> opens app-initiated files in registered nvim through plugin-provided RPC
  -> dispatches nvim-originated preview requests through file_preview.open
```

`ibudo.nvim` establishes trust. Ibudo must not infer product behavior from blind
nvim socket scans, process-title guesses, terminal output, or current command
strings.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Plugin-first registration plus registered RPC | Selected | Matches ADR 27, keeps trust explicit, supports app-to-nvim and nvim-to-Ibudo routing, and reuses `.02`/`.05`/`.02 file-preview` seams. |
| Blind nvim socket scanning | Rejected | Contradicts ADR 27 and cannot bind an editor instance to an Ibudo pane safely. |
| Terminal byte injection into nvim | Rejected | Fragile, bypasses nvim state, and cannot reliably reuse buffers or report errors. |
| Full public `ibudo` CLI plugin integration | Rejected for `.04` | `command-system.06` owns public CLI packaging and human command behavior. |
| Wait for tmux/navigation tasks | Rejected | `.04` is unblocked now and is independent from tmux context and edge navigation. |

## Scope

Included:

- Add nvim registration/update/unregister endpoint intents under the local
  control protocol.
- Require `source.kind = helper`, `source.tool = nvim`, and bounded
  `source.instance_id` for all nvim-specific requests.
- Validate app boot, workspace, tab, origin pane, and context generation for
  nvim helper requests.
- Extend nvim provider contracts with instance ID, trusted cwd, current file,
  bounded buffer list, supported open modes, registered RPC address, last-seen
  time, and stale deadline.
- Record trusted nvim provider state through `TerminalContextProviderStore`.
- Keep `TerminalContextResolver` as the only precedence owner.
- Add app action `tool.nvim.open_file` for opening a local file in the
  registered nvim instance with mode `current_window`, `vertical_split`, or
  `horizontal_split`.
- Add nvim helper action `tool.nvim.open_file_in_ibudo` for opening the current
  buffer, a selected/path-under-cursor path, or an explicit path in an Ibudo
  file preview pane.
- Reuse existing file-preview create-or-focus behavior for Ibudo file panes.
- Return stable unavailable/stale/untrusted reasons without breaking terminal or
  nvim behavior.
- Add bounded diagnostics for accepted, rejected, stale, and failed nvim helper
  requests.
- Add a minimal manually loadable `ibudo.nvim` plugin resource/client that can
  talk to the local endpoint and registered nvim RPC.

Excluded:

- Blind nvim socket discovery.
- Automatic mutation of user nvim config or plugin manager setup.
- Public `ibudo` CLI commands, parser, completions, packaging, and help output.
- tmux detection, tmux palette actions, tmux helpers, or tmux navigation.
- Directional navigation across Ibudo, tmux, and nvim edges.
- File tree panel, file search, file watching, Composer chips, Git integration,
  or file-preview rendering changes.
- Editing inside Ibudo file previews.
- Remote SSH nvim helpers, remote file preview, remote filesystem reads, or
  remote RPC routing.
- Line/column routing. Baseline `.04` routes files only; positions can be added
  after trusted path routing is stable.
- Process/session restore, terminal mux ownership, command replay, scrollback
  capture, or terminal byte streaming.

## Module Boundary

| Area | Responsibility |
| --- | --- |
| `IbudoCore` | Extend nvim provider and add nvim registration/file-routing value contracts. |
| `IbudoPaneRuntime` | Continue owning provider store and resolver behavior; add stale nvim normalization where needed. |
| `IbudoCommands` | Add nvim local-control intents, stable errors, nvim action descriptors, payload validation, and allowlist entries. |
| `Ibudo` | Validate local-control nvim requests, record provider state, bridge app-to-nvim RPC, dispatch nvim-to-Ibudo preview opens, and record diagnostics. |
| `IbudoAppShell` | Expose only existing action/palette affordances if needed; no new editor UI. |
| `IbudoDiagnostics` | Reuse runtime trace redaction for bounded nvim provider and helper events. |
| `Ibudo/tool-integrations` | Host the manually loadable `ibudo.nvim` plugin resource without installing it into user config. |

Do not add a new SwiftPM target unless the implementation plan finds that nvim
protocol/client types make an existing target incoherent.

## Trusted Registration

`ibudo.nvim` registers through an endpoint-owned local-control intent, not an
`ActionPayload`.

Request shape:

```json
{
  "protocol": "ibudo-control",
  "schema_version": 1,
  "request_id": "req_123",
  "source": {
    "kind": "helper",
    "tool": "nvim",
    "version": "0.1.0",
    "instance_id": "nvim-1"
  },
  "address": {
    "window": "window:main",
    "workspace": "workspace:base",
    "workspace_tab": "tab:...",
    "pane": "pane:...",
    "origin_pane": "pane:...",
    "app_boot_id": "boot_...",
    "context_generation": 42
  },
  "intent": {
    "kind": "tool_context.nvim.register",
    "payload": {
      "cwd": "/Users/asyl/project",
      "current_file": "/Users/asyl/project/Sources/App.swift",
      "buffers": ["/Users/asyl/project/Sources/App.swift"],
      "rpc_address": "/var/folders/.../nvim.sock",
      "capabilities": ["open_current_window", "open_vertical_split", "open_horizontal_split"]
    }
  }
}
```

Rules:

- `source.tool` must be exactly `nvim` for nvim-specific intents.
- `source.instance_id` is required and is part of the trusted instance identity.
- `address.pane` or `address.origin_pane` must resolve to an existing local
  terminal pane.
- SSH terminal panes are rejected for `.04` nvim registration.
- `cwd`, `current_file`, and buffers must be local absolute paths when present.
- `cwd` is required for the provider to contribute `cwdSource = nvim_plugin`.
- `current_file` and buffers may be accepted as context only when local and
  bounded. Invalid current-file or buffer entries are dropped and reported
  diagnostically; invalid or missing `cwd` prevents the provider from supplying
  nvim cwd.
- `rpc_address` must come from the registered plugin. Ibudo never scans for it.
- Capabilities are descriptive and do not bypass action availability,
  local-control allowlists, or dispatcher validation.
- Registration, context-changing update, and unregister advance provider
  generation and local-control context generation so `context.current` and
  action availability refresh. Responses include the current context generation
  for the plugin to use on the next request.

## Freshness

Nvim provider state is live only while the plugin keeps it fresh.

Rules:

- Registration and update carry the current app boot ID, pane identity, and the
  latest context generation known to the plugin.
- A registration/update for a stale app boot, missing pane, wrong workspace/tab,
  missing instance ID, or mismatched context generation returns a stable error and
  does not mutate provider state.
- A focused-pane edge freshness window is not required for registration. That
  two-second rule remains for `.05` directional edge delegation.
- Successful registration/update responses return the accepted context
  generation. The plugin must use the returned generation for later
  registration, update, and file-routing requests.
- Heartbeat carries app boot, pane identity, and instance ID. It refreshes
  `lastSeenAt` without advancing local-control context generation unless it
  revives a provider previously marked stale or unavailable.
- The provider stores `lastSeenAt` and `staleAfter`.
- The plugin should send a heartbeat or update every 5 seconds while nvim is
  running inside an Ibudo terminal pane.
- Ibudo treats the provider as stale after 15 seconds without heartbeat/update.
- Stale nvim context is skipped by the resolver, allowing tmux, shell, or
  requested cwd fallback.
- `tool_context.nvim.unregister` removes the registered provider only when the
  instance ID matches the recorded instance for the pane.
- Pane close/removal removes nvim provider state through the existing provider
  cleanup path.

## Trusted File Path Rule

For app-to-nvim file opens and nvim-to-Ibudo file-pane requests, a normalized
local absolute path is trusted when it satisfies at least one rule:

- It is inside the registered nvim cwd.
- It is inside an accepted workspace root available from the resolved app
  context.
- It exactly matches the registered current file.
- It exactly matches one entry in the bounded registered buffer list.

Paths outside this trusted context return an explicit unavailable error. Ibudo
does not infer new trusted roots from the requested path.

## App To Nvim File Open

Action ID:

```text
tool.nvim.open_file
```

Payload:

| Field | Required | Meaning |
| --- | --- | --- |
| `path` | yes | Local absolute file path. |
| `mode` | no | `current_window`, `vertical_split`, or `horizontal_split`; default `current_window`. |
| `pane_id` | no | Explicit terminal pane; otherwise use focused or last terminal-like resolved nvim context. |

Behavior:

1. Resolve the addressed terminal pane and its trusted registered nvim instance.
2. Reject missing, stale, untrusted, non-local, or SSH contexts with explicit
   unavailable reasons.
3. Validate `path` as a normalized local absolute path.
4. Apply the Trusted File Path Rule.
5. Call the registered nvim RPC address and plugin function.
6. The plugin reuses an existing buffer for `path` before opening a new buffer.
7. The plugin opens the file in current window, vertical split, or horizontal
   split according to `mode`.
8. RPC failure returns `action_unavailable` or `tool_action_failed` style
   diagnostics without mutating Ibudo panes.

The registered buffer list helps availability and diagnostics, but buffer reuse
is confirmed by the plugin because nvim owns buffer identity.

## Nvim To Ibudo File Pane

Action ID:

```text
tool.nvim.open_file_in_ibudo
```

Request sources:

- current buffer
- selected/path-under-cursor path
- explicit local path

Plugin rules:

- Resolve relative paths against the trusted nvim cwd before sending the request.
- Send a local absolute path to Ibudo.
- If the endpoint is unavailable or rejects the request, fall back to native nvim
  behavior where possible and report a concise nvim command error for explicit
  user-invoked Ibudo commands.

Ibudo rules:

1. Validate source tool, instance ID, app boot, origin pane, workspace tab, and
   context generation.
2. Verify the instance is registered for the addressed pane.
3. Validate the requested path as local, absolute, normalized, and trusted by
   the Trusted File Path Rule.
4. Dispatch `file_preview.open(path:)` through `ActionDispatcher`.
5. Let existing file-preview behavior focus an existing matching preview pane
   instead of creating a duplicate.
6. Return a stable success/failure envelope to the plugin.

No file contents, selected text, or raw nvim buffers are sent to Ibudo for this
request.

## Local Control Extension

`.04` extends the completed `.05` endpoint deliberately:

Endpoint-owned nvim intents:

| Intent | Behavior |
| --- | --- |
| `tool_context.nvim.register` | Register or replace trusted provider state for an instance. |
| `tool_context.nvim.update` | Update cwd/current file/buffers/capabilities and refresh heartbeat. |
| `tool_context.nvim.heartbeat` | Refresh `lastSeenAt` without changing file context. |
| `tool_context.nvim.unregister` | Remove provider state for matching instance. |

Allowlisted action IDs:

| Action ID | Direction |
| --- | --- |
| `tool.nvim.open_file` | Ibudo to registered nvim. |
| `tool.nvim.open_file_in_ibudo` | Registered nvim to Ibudo file preview. |

Stable error codes should reuse `.04`/`.05` codes where possible:

- `invalid_request`
- `invalid_payload`
- `unsupported_source`
- `unauthorized_source`
- `stale_request`
- `stale_target`
- `target_not_found`
- `action_unavailable`
- `timeout`
- `internal_error`

Use nested diagnostic codes for nvim-specific detail such as
`nvim_instance_missing`, `nvim_instance_stale`, `nvim_path_outside_trusted_context`,
`nvim_rpc_unavailable`, and `nvim_rpc_rejected`.

## Diagnostics

Runtime traces:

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

Trace attributes may include:

- request ID
- source tool
- bounded source instance ID
- workspace ID
- workspace tab ID
- pane content ID
- cwd source
- provider status
- open mode
- capability names
- control error code
- nested diagnostic code

Trace attributes must not include:

- file contents
- selected text
- command output
- raw nvim RPC payloads
- unbounded buffer lists
- credentials or token-like values

Normal terminal and nvim use must continue when registration, RPC, local control,
or file routing is unavailable.

## Testing

Use the cheapest reliable layer.

SwiftPM coverage:

- Nvim provider contract encodes/decodes instance ID, cwd, current file, bounded
  buffers, RPC address, capabilities, and freshness fields with stable defaults.
- Registration payload validation rejects missing instance ID, unsupported source,
  remote/relative paths, out-of-context file-pane requests, and oversized
  buffers.
- Resolver chooses fresh nvim over tmux, shell, and requested cwd.
- Resolver skips stale nvim and falls back to tmux, shell, or requested cwd.
- Nvim file-open payload validates mode and local absolute path.
- `tool.nvim.open_file` and `tool.nvim.open_file_in_ibudo` are registered action
  IDs with explicit availability behavior.
- Local-control allowlist includes only the nvim-owned action IDs added by `.04`.

Component/app-runtime coverage:

- Local-control nvim registration records provider state, advances freshness, and
  makes `context.current` report `cwd_source = nvim_plugin`.
- Registration from a stale app boot, wrong pane, missing instance, SSH pane, or
  stale context generation returns stable errors and does not mutate provider
  state.
- Heartbeat keeps the nvim provider fresh; missed heartbeat marks it stale and
  resolver falls back.
- App-to-nvim open calls a fake registered nvim RPC client with the requested
  path and mode.
- App-to-nvim open rejects unregistered, stale, out-of-context, invalid-mode, and
  RPC failure cases.
- Nvim-to-Ibudo file-pane request dispatches `file_preview.open` and opens a
  preview pane.
- Repeating the same nvim-to-Ibudo request focuses the existing matching preview
  pane.
- Rejected nvim helper requests do not focus panes, create previews, or change
  provider state.
- Diagnostics record bounded nvim helper and provider events without raw payloads.

Runtime/manual acceptance:

- Manually load the bundled `ibudo.nvim` module in nvim inside an Ibudo terminal
  pane and verify `context.current` shows nvim as the cwd source.
- Change nvim cwd or current buffer and verify Ibudo context updates without
  terminal restart.
- From Ibudo, open a local file in the registered nvim instance in each supported
  mode.
- From nvim, open current buffer and an explicit path in an Ibudo file preview
  pane.
- Stop or unload the plugin and verify context falls back without breaking the
  terminal or nvim session.

Do not add broad file-preview rendering tests here; `file-preview.02` already
owns preview rendering and duplicate focusing behavior.

## Exit Criteria Mapping

| Catalog criterion | Design answer |
| --- | --- |
| `ibudo.nvim` can register a trusted nvim instance with cwd, current file, buffers, and capabilities. | Nvim endpoint intents register bounded instance context through local control and provider store. |
| Ibudo does not rely on blind nvim socket scanning for product behavior. | Registered plugin RPC is the only app-to-nvim transport. |
| Ibudo can open files in the registered nvim instance in current window, vertical split, or horizontal split. | `tool.nvim.open_file` validates trusted context and calls the registered plugin RPC with a mode. |
| If the target file is already open in nvim, the existing buffer is reused. | Buffer reuse is owned by the plugin function running inside nvim. |
| `ibudo.nvim` can request that Ibudo open current buffer, selected/path-under-cursor, or explicit path in an Ibudo file pane. | `tool.nvim.open_file_in_ibudo` validates trusted nvim source and dispatches `file_preview.open`. |
| Ibudo focuses an existing matching file pane instead of creating a duplicate. | Existing `file_preview.open` create-or-focus behavior is reused. |
| Out-of-context or untrusted file-routing requests return explicit unavailable reasons. | Source, instance, pane, freshness, local path, and trusted-path failures map to stable local-control/action errors. |

## Completion Evidence

`terminal-context.04` is complete when implementation evidence shows:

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
