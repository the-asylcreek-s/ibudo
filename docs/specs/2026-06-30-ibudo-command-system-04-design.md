# Ibudo Command System 04 Design

Date: 2026-06-30

## Purpose

This document defines the design for `command-system.04: Ibudo CLI And Control Contract`.

The task freezes Ibudo's local CLI/control contract before the app exposes helper integrations or a broad public CLI. It specifies handles, selectors, no-app behavior, command families, JSON output, error codes, helper request identity, authorization semantics, and stale-request rules.

No clarifying questions remain from the project docs or local reference pass.

## Reference Contracts

This design cites:

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `command-system.04`, `command-system.05`, `command-system.06`, `activity-diagnostics.04`, and `hardening.05`.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed upstream work.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md` for workspace tab, pane slot, pane content, focus, terminal-like context, and stale async identity.
- `docs/specs/2026-06-03-ibudo-command-system-01-design.md` for `ActionID`, `ActionRequest`, payload validation, availability, confirmation, and dispatch failures.
- `docs/specs/2026-06-03-ibudo-command-system-02-design.md` for app-owned key routing, terminal passthrough, modal state, and route context.
- `docs/specs/2026-06-04-ibudo-command-system-03-design.md` for Root Search, captured action context, action metadata, and recent usage.
- `docs/architecture-decisions/05-command-and-action-registry.md` for the central registry and stable action ID model.
- `docs/architecture-decisions/13-activity-log-and-diagnostics-architecture.md` and `docs/architecture-decisions/22-error-handling-and-recovery-model.md` for diagnostics and recovery vocabulary.
- `docs/architecture-decisions/27-terminal-tool-context-and-capabilities.md` and `docs/architecture-decisions/28-tool-pane-navigation-and-local-integration-endpoint.md` for the helper endpoint boundary.
- `docs/architecture-decisions/18-pane-identity-titles-indexes-and-terminal-metadata.md` for stable IDs, display indexes, and terminal environment identity.

Local references reviewed:

- cmux: CLI contract, no-socket help behavior, handle selectors, JSON/events, and socket routing.
- Muxy: current-pane environment identity and local socket control.
- Warp local control: finite action catalog, target selectors, stable error envelopes, and allowlisted local control.
- Ghostty: CLI action organization, help/version/config probes without app state.
- Zed: open-path CLI behavior and command-palette/action separation.
- Macterm: internal app-command catalog as an action-source reference, not an external control contract.
- T3 Code: structured orchestration/event code as a caution against ad hoc argument parsing.

## Decision

Define a transport-neutral local control contract with stable, tagged handles and a narrow helper-facing request envelope.

`command-system.04` does not implement a socket, XPC service, helper binary, or public `ibudo` command. It defines the contract that `command-system.05` must implement for helpers and that `command-system.06` must expose through the user-facing CLI.

The canonical automation surface is tagged stable IDs. Display indexes are selectors only, never identity. All action-like requests route through the existing `ActionRegistry` and `ActionDispatcher`, so availability, payload validation, and confirmation policy are not bypassed.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Transport-neutral contract with strict handles | Selected | Satisfies the catalog now while leaving `.05` free to choose Unix socket, XPC, or helper-wrapper mechanics. |
| Implement endpoint and CLI together | Rejected | Crosses into `command-system.05` and `.06`, and would overfit before helper trust and stale rules are stable. |
| Copy cmux-style broad CLI surface | Rejected | Ibudo is not a general automation engine; browser automation, raw RPC, tmux compatibility, and hook breadth are out of scope. |

## Contract Boundary

| Layer | Owner |
| --- | --- |
| `command-system.04` | Contract for handles, selectors, JSON envelopes, error codes, helper identity, authorization semantics, stale rules, and command-family names. |
| `command-system.05` | Local endpoint implementation, discovery, transport, request parsing, authorization enforcement, live target resolution, and ActionDispatcher bridge. |
| `activity-diagnostics.04` | Event stream, monotonic sequence, boot identity, resume gaps, heartbeats, snapshot catch-up, and CLI-readable diagnostics. |
| `command-system.06` | Public `ibudo` binary, parser, completions, human output, packaging, and broad CLI command execution. |
| `hardening.05` | Terminal mux ownership, hidden pane/session behavior, scrollback/text inspection, and PTY scale. |

## Handle Model

Canonical handles are tagged strings in JSON and endpoint requests.

| Object | Canonical handle | Source |
| --- | --- | --- |
| Window | `window:main` | Current single main window contract. |
| Future window | `window:<window_id>` | Future Ibudo-owned `WindowID`, not `NSWindow.windowNumber`. |
| Workspace | `workspace:<workspace_id>` | `WorkspaceID`. |
| Workspace tab | `tab:<workspace_tab_id>` | `WorkspaceTabID`. |
| Pane slot | `slot:<pane_slot_id>` | `PaneSlotID`, layout identity. |
| Pane content | `pane:<pane_content_id>` | `PaneContentID`, product pane identity. |

Rules:

- `pane:<id>` means `PaneContentID`, not `PaneSlotID`.
- Bonsplit IDs are never public control handles.
- Raw IDs are not accepted in JSON contracts without a tag.
- `window:main` is the only valid window handle until Ibudo has multiple live main windows.
- Future multi-window support must preserve `window:main` as a selector for the active/main window while adding stable `window:<id>` handles.
- Display indexes may appear in human CLI output, but JSON output always includes canonical handles.

## Selectors

Selectors resolve to canonical handles before dispatch.

| Selector | Meaning |
| --- | --- |
| `workspace:active` | Active workspace in the addressed window. |
| `workspace:#<index>` | Workspace display index in the addressed window. |
| `tab:active` | Active workspace tab in the addressed workspace. |
| `tab:#<index>` | Workspace-tab display index in the addressed workspace. |
| `pane:focused` | Focused pane content in the addressed workspace tab. |
| `pane:last_terminal` | Last focused terminal-like pane content in the addressed workspace tab. |
| `pane:#<index>` | Pane display index in the addressed workspace tab. |

Resolution rules:

- Explicit canonical handles win over selectors.
- Index selectors require a containing scope. If none is supplied, they resolve under the active window, active workspace, and active workspace tab.
- A missing explicit handle returns `target_not_found`.
- An explicit handle that was valid for the provided boot or context generation but is no longer present returns `stale_target`.
- An index selector that matches nothing returns `target_not_found`.
- Ambiguous selectors return `ambiguous_target`; the first matching target is never chosen silently.
- Title/name selectors are not part of the initial contract.

## No-App Behavior

These commands must not require a running Ibudo app or a control connection:

| Command family | Contract |
| --- | --- |
| `help`, `--help`, `-h` | Print top-level or subcommand help. |
| `version`, `--version`, `-v` | Print CLI/build version metadata available in the binary. |
| `completions` | Generate shell completions once `.06` implements the public CLI. |
| `docs` | Print local documentation pointers when `.06` adds docs commands. |
| `config paths` | Print config/keymap path references when `.06` adds config commands. |

Runtime commands that require a live app must return `app_unavailable` in JSON mode instead of falling back to UI scraping or launching hidden behavior.

## Initial Command Families

This task names the first command families. `.05` and `.06` decide which names are helper-only, user-facing, or both.

| Family | Initial verbs | Boundary |
| --- | --- | --- |
| `app` | `ping`, `status`, `identify`, `capabilities` | Runtime identity and protocol metadata. |
| `window` | `current`, `list`, `focus` | `window:main` only until multi-window exists. |
| `workspace` | `current`, `list` | User-managed workspace mutation remains gated by workspace tasks. |
| `tab` | `current`, `list`, `create`, `select`, `rename`, `close`, `goto` | Routes through workspace-tab action handlers. |
| `pane` | `current`, `list`, `tree`, `focus`, `focus-left/right/up/down`, `split-right`, `split-down`, `rename`, `close`, `toggle-maximize` | Routes through pane operation handlers and close policy. |
| `action` | `list`, `inspect`, `availability`, `run` | `run` is allowlisted control dispatch, not arbitrary private method access. |
| `ssh` | `open-picker`, `new-pane` | Mirrors existing action IDs; public `ibudo ssh <host>` is deferred to `.06`. |
| `helper` | `focus`, `tool-context register`, `file open-in-ibudo` | Helper-facing endpoint shape for `ibudo.nvim` and `ibudo-tmux`. |
| `diagnostics` | `copy-action-context`, future snapshots | Event streaming is deferred to `activity-diagnostics.04`. |

The public CLI may expose friendlier command names in `.06`, but it must translate into these families and stable action IDs.

## Control Allowlist

External control must not expose every registered action by default.

`command-system.05` must add an explicit control allowlist over `ActionID`. Initial allowlisted action groups are:

- read-only app/window/workspace/tab/pane snapshot actions
- pane focus and directional focus
- pane split, rename, close, and maximize actions that already exist in the app
- workspace-tab create/select/rename/close/goto actions
- SSH picker/new-pane actions
- diagnostics copy/snapshot actions
- helper-specific file-open and tool-context actions after their owning tasks exist

Destructive or external-state actions keep dispatcher confirmation requirements. Helper calls cannot auto-confirm destructive actions.

## JSON Output Policy

JSON uses one stable envelope.

Success:

```json
{
  "ok": true,
  "schema_version": 1,
  "request_id": "req_123",
  "data": {},
  "target": {
    "window": "window:main",
    "workspace": "workspace:base",
    "workspace_tab": "tab:...",
    "pane": "pane:..."
  }
}
```

Failure:

```json
{
  "ok": false,
  "schema_version": 1,
  "request_id": "req_123",
  "error": {
    "code": "target_not_found",
    "message": "Pane was not found.",
    "diagnostic_code": "pane_not_found"
  }
}
```

Rules:

- JSON field names use `snake_case`.
- JSON stdout contains only JSON.
- Human output may be concise text; human errors go to stderr.
- Scriptable list/status commands must support `--json` once the public CLI exists.
- Dates use ISO-8601 strings with timezone.
- `ActionRequest.payload` remains scalar-only: string, number, bool, null.
- Nested metadata belongs in the control envelope, not in `ActionPayload`.
- NDJSON is reserved for `activity-diagnostics.04` event streams.

## Stable Error Codes

Control errors use stable snake_case codes.

| Code | Meaning |
| --- | --- |
| `invalid_request` | Request envelope is malformed or missing required fields. |
| `invalid_json` | JSON input could not be parsed. |
| `unsupported_protocol` | Protocol or schema version is unsupported. |
| `app_unavailable` | No compatible running app endpoint is available. |
| `control_unavailable` | App is running, but local control is disabled or degraded. |
| `unauthorized_source` | Source identity or authorization is invalid. |
| `unsupported_source` | Source tool kind is not accepted for the requested operation. |
| `invalid_selector` | Handle or selector syntax is invalid. |
| `target_not_found` | Target does not exist in the current app state. |
| `ambiguous_target` | Selector matched more than one possible target. |
| `stale_target` | Target existed in the caller context but is no longer valid. |
| `stale_request` | Boot identity, context generation, or focus freshness check failed. |
| `unknown_action` | Action ID is not registered. |
| `invalid_payload` | Action payload failed descriptor validation. |
| `action_unavailable` | Dispatcher returned unavailable or hidden. |
| `confirmation_required` | Dispatcher requires confirmation and control source cannot provide it. |
| `timeout` | Endpoint or provider did not respond within the bounded deadline. |
| `internal_error` | Unexpected app/control failure. |

`ActionDispatcher` diagnostic codes remain nested under `diagnostic_code`; the outer `code` is the control contract code.

## Helper Request Envelope

Helper-facing requests use a structured envelope before translating to `ActionRequest`.

Required fields:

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

Source rules:

- `source.kind` is one of `cli`, `helper`, `app`, or `diagnostic`.
- `source.tool` identifies the caller, such as `ibudo-cli`, `nvim`, `tmux`, or `shell`.
- Helper requests from nvim carry `instance_id`.
- Helper requests from tmux carry tmux socket/session/window/pane identity when available.
- Source identity is diagnostic context, not authorization by itself.

Addressing rules:

- Helper requests must include the originating `pane` when the request starts inside a terminal-like pane.
- Requests may include `workspace` and `workspace_tab`; if omitted, `.05` may derive them from `pane`.
- Requests that target file panes include an absolute local path in the helper-specific intent data after the owning file-preview task defines that action payload.
- SSH remote helper requests are out of scope for this contract.

## Authorization Semantics

`command-system.04` stays transport-neutral but fixes authorization requirements:

- The endpoint is local-only and same-user only.
- It must not listen on a network interface.
- Discovery records must not contain bearer credentials.
- Credentials, if used by `.05`, are per-boot or scoped capability tokens, not persisted in SQLite, TOML, or JSONC.
- A connected helper is not authorized for every action. Authorization is scoped by source kind, source tool, originating pane, and action allowlist.
- Helper calls may request focus/navigation and registered tool-context updates. They may not confirm destructive actions.
- CLI calls may request broader user actions in `.06`, but still route through the allowlist and dispatcher.

## Stale Request Rules

Every helper request that depends on focused terminal/tool context must carry enough freshness data to reject stale work:

- `request_id`
- `app_boot_id` when known
- `workspace`
- `workspace_tab`
- `pane`
- `context_generation`
- source tool instance identity when available

Acceptance rules:

- The addressed app boot must match when `app_boot_id` is supplied.
- The addressed pane must exist and still be terminal-like for tool-context helper requests.
- The pane must be focused or have been focused within the last 2 seconds for edge-delegation requests.
- The supplied `context_generation` must match the latest known generation for that pane/tool context when supplied.
- If a follow-mode panel or tool context retargeted before the request arrives, the endpoint returns `stale_request`.
- If a captured pane is addressed explicitly and still exists, focus changes elsewhere do not stale the request.

Rejected stale helper requests are diagnostic events. They must not affect terminal, tmux, or nvim behavior; helpers should fall back to their native behavior.

## Action Dispatch Bridge

All action-like control requests translate to:

```text
ActionRequest(id, payload)
ActionContextSnapshot
ActionDispatchConfirmation.none
```

Rules:

- The endpoint resolves handles/selectors before building `ActionContextSnapshot`.
- Payload validation uses `ActionRegistry.validate`.
- Availability is rechecked by `ActionDispatcher`.
- Confirmation-required results return `confirmation_required` to helpers and non-interactive CLI calls.
- CLI dispatch in `.06` may support interactive confirmations, but helpers must not.
- Successful control dispatch may record command usage only if `.05` or `.06` explicitly defines that policy. Palette frecency remains palette-owned by default.

## Diagnostics

Control diagnostics must include:

- request ID
- source kind/tool/instance when present
- action ID when present
- canonical handles after resolution
- control error code
- nested dispatcher diagnostic code when present
- trace/span IDs when runtime tracing is available

Redaction rules:

- Authorization credentials are never logged.
- Paths may appear when useful, but helper payloads are bounded and redacted.
- Terminal buffers, command output, and file contents are not part of control diagnostics.

The durable event stream, sequence/cursor protocol, and CLI-readable diagnostics snapshots remain owned by `activity-diagnostics.04`.

## Explicit Exclusions

This task does not implement:

- local endpoint transport
- socket/XPC discovery
- public `ibudo` binary
- command parser or shell completions
- event stream or NDJSON subscription
- raw RPC method
- browser automation
- terminal byte streaming, `send`, `read-screen`, or scrollback capture
- tmux compatibility commands
- automatic mutation of tmux or nvim config
- remote SSH helper endpoint calls
- terminal mux/session ownership
- process restore
- arbitrary action dispatch outside the control allowlist
- confirmation UI
- Activity Log persistence changes

## Future Verification

The implementation plan should prefer focused SwiftPM tests for pure contracts and Xcode/component tests only where AppKit/runtime state is required.

Suggested evidence:

- handle parser round-trips canonical `workspace:`, `tab:`, `slot:`, and `pane:` handles
- selector resolution distinguishes pane content from pane slot
- index selectors resolve only within the addressed scope
- missing, ambiguous, and stale targets return stable control error codes
- helper request envelope rejects invalid source identity, stale context generation, and unsupported action IDs
- action dispatch bridge preserves `unknown_action`, `invalid_payload`, unavailable action, and confirmation-required behavior
- JSON success and failure envelopes are stable
- app-unavailable responses do not require a running app
- diagnostics redact auth data and include source/action/handle context

## Completion Evidence

`command-system.04` is complete when:

```text
Window, workspace tab, pane slot, and pane content handles are specified.
Help/version behavior is defined without requiring app control connection.
Initial command families are listed.
JSON output policy is defined for scripting commands.
Control errors have stable codes.
Helper-facing endpoint requests have source identity, addressing, authorization, and stale-request rules.
Out-of-scope implementation work is routed to command-system.05, command-system.06, activity-diagnostics.04, or hardening.05.
```
