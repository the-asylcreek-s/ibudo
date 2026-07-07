# Ibudo Ports 01 Design

Date: 2026-07-07
Task: `ports.01: Local Port Detection Service`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The catalog, completion tracker, product boundary, pane/context rules,
right-sidebar architecture, completed diagnostics and terminal metadata work,
completed terminal-context resolver work, current `IbudoServices` shape, and
local reference scans answer the product questions. The remaining choices are
technical boundaries for the first local port detection service.

This design resolves them as follows:

- Scan the user's Mac for local TCP listeners, not only the focused terminal's
  process tree.
- Use focused or last terminal-like context only as optional correlation for the
  scan request and diagnostics.
- Put stable Ports value contracts in `IbudoCore`.
- Put scanning, parsing, coalescing, cancellation, snapshot storage, and
  diagnostics in `IbudoServices`.
- Use `/usr/sbin/lsof` machine-readable `-F` output as the primary macOS
  listener source with block avoidance and warning suppression, plus optional
  bounded `/bin/ps` metadata enrichment.
- Keep Ports panel UI, browser opening, kill actions, remote port detection,
  port-forwarding, automatic file watching, and user settings out of `.01`.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `ports.01` purpose,
  dependencies, exit criteria, and downstream `ports.02` and `browser.04`.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed
  `activity-diagnostics.02`, `terminal.05`, and terminal-context work.
- `docs/specs/2026-06-02-ibudo-product-boundary-contract-design.md`.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md`.
- `docs/architecture-decisions/16-right-sidebar-panel-architecture.md`.
- `docs/architecture-decisions/27-terminal-tool-context-and-capabilities.md`.
- `docs/architecture-decisions/28-tool-pane-navigation-and-local-integration-endpoint.md`.
- `docs/specs/2026-06-05-ibudo-activity-diagnostics-02-design.md` and
  completion evidence for runtime traces, async service spans, redaction, and
  bounded logs.
- `docs/specs/2026-06-18-ibudo-terminal-05-design.md` and completion evidence
  for terminal metadata and downstream Ports routing.
- `docs/specs/2026-07-03-ibudo-terminal-context-02-design.md` and completion
  evidence for resolved local vs remote terminal context.
- `docs/specs/2026-07-06-ibudo-browser-01-design.md` for local URL and browser
  handoff boundaries that `browser.04` will own later.
- Current code around `IbudoCore` terminal context contracts,
  `TerminalContextResolver`, `WorkspaceTabActionContextProjection`,
  `RuntimeTraceRecorder`, `AsyncServiceTraceRecorder`, `ExternalOperationTraceRecorder`,
  `GitProcessCommandRunner`, `GitRepositoryRefreshService`,
  `GitRepositoryStore`, and `FilePreviewRuntimeModel`.
- Local references under `Documents/{cmux,t3code,muxy,zed,warp,macterm,ghostty}`.
  The useful port-specific references were `cmux` `PortScanner` and `t3code`
  `PortDiscovery`; broader lessons came from t3code coalescing workers,
  diagnostics, and reference panel boundaries.

## Decision

Implement `ports.01` as a local port discovery service:

```text
refresh request
  -> LocalPortDiscoveryStore actor
     -> coalesce or cancel in-flight scan
     -> LocalPortScanner
        -> /usr/sbin/lsof -b -w -nP -iTCP -sTCP:LISTEN -Fpcn
        -> LocalPortLsofParser
        -> optional /bin/ps metadata enrichment by PID
        -> LocalPortSnapshot
     -> stale-result guard
     -> snapshot publication for later Ports consumers
     -> runtime trace diagnostics
```

The snapshot is local-machine scoped. It should include every detectable local
TCP listener that the current user can inspect, including wildcard, loopback,
and interface-bound listeners. It must not filter to the focused pane or current
cwd. A focused local terminal context may be attached to the refresh request so
diagnostics and future panels can explain which workspace/tab/pane asked for the
scan, but absence of terminal context must not prevent detection.

For `.01`, process attribution means best-effort process metadata from system
inspection: PID, lsof command name, executable path or basename where available,
and a redacted/truncated command summary where safe. It does not mean shell
command history, terminal output parsing, agent process ownership, or reliable
mapping from arbitrary listener PID back to an Ibudo terminal pane.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Whole local-machine listener snapshot with optional context correlation | Selected | Matches the product and pane contracts that Ports are local-machine scoped first, while still using completed terminal context for diagnostics. |
| TTY or focused-terminal-only scanning | Rejected | Useful in cmux, but it would hide servers started outside the focused pane and contradict Ibudo's local-machine Ports boundary. |
| Curated common dev-port probing fallback | Rejected for `.01` | Useful in cross-platform t3code fallback paths, but Ibudo is macOS-first and needs failure visibility rather than a partial allowlist that looks authoritative. |
| Network.framework-only scanning | Rejected | It can probe reachability but cannot provide process metadata and would miss the task's metadata criterion. |
| Implement the Ports panel and browser open workflow together | Rejected | `ports.02` owns visible panel rows/actions and `browser.04` owns URL opening and stale-port feedback. |

## Scope

Included:

- Add `IbudoCore` Ports contracts for listener snapshots, endpoints, process
  metadata, refresh identity, freshness, and structured diagnostics.
- Add `IbudoServices` port scanner, lsof parser, optional ps metadata enricher,
  discovery actor/store, and diagnostics wrapper.
- Run scans off the main actor with utility priority.
- Use bounded process output and timeouts for external probes.
- Parse machine-readable `lsof -F` output, not human column output.
- Detect wildcard, loopback, IPv4, IPv6, and interface-bound TCP listeners.
- Deduplicate repeated IPv4/IPv6 rows where they describe the same logical
  listener without losing endpoint detail.
- Include process name and PID where available.
- Include redacted command metadata only when available and safe.
- Expose the last accepted snapshot plus status for future panel consumers.
- Model unavailable, partial, cancelled, timed-out, and stale-result states with
  stable diagnostic codes.
- Coalesce repeated refresh requests and cancel or discard superseded scans.
- Record runtime traces for refresh lifecycle, command failures, stale results,
  and metadata-enrichment failures.
- Prove parser, scanner, coalescing, cancellation, stale-result, and diagnostics
  behavior with focused tests.

Excluded:

- Ports panel UI, row layout, filters, empty states, buttons, and sidebar
  wiring.
- Opening a port in an Ibudo browser pane or system browser.
- URL construction policy beyond exposing enough endpoint data for later tasks.
- Kill process, stop server, restart server, or process-management actions.
- Remote ports over SSH, remote `localhost`, port forwarding, reverse tunnels,
  or SSH helper scans.
- Mapping listener PIDs to Ibudo terminal panes by process tree.
- Agent-specific process tracking.
- Shell prompt parsing, shell command history, terminal output inspection, or
  command-block intelligence.
- Persistent SQLite storage for port snapshots.
- A public CLI or local-control command for ports.
- User settings for polling cadence, ignored ports, process allowlists, or
  custom scanner commands.
- Activity Log UI or diagnostics export changes.

## Module Boundary

| Area | Responsibility |
| --- | --- |
| `IbudoCore` | Pure Ports value contracts: snapshot, listener, endpoint, process metadata, refresh request, freshness, status, and diagnostic code types. |
| `IbudoServices` | lsof/ps process runner, output parsers, scan service, discovery actor/store, coalescing/cancellation, and port diagnostics. |
| `IbudoDiagnostics` | Existing runtime trace recorder, async service spans, external-operation spans, redaction, and bounded trace persistence. |
| `IbudoPaneRuntime` | No ownership change. It remains the source of resolved terminal context through existing resolver/projection APIs. |
| `IbudoCommands` | No new action descriptors in `.01`. |
| `Ibudo` | Runtime assembly only: create the service with a trace recorder and pass optional selected/last terminal-like context to refresh calls when available. |

`IbudoServices` must not import SwiftUI, AppKit UI, WebKit, storage, command
registry, pane runtime, or terminal runtime for this task. If app assembly needs
pane context, `Ibudo` should adapt the existing resolved context into a small
Ports request context before calling the service.

## Ports Contracts

Core contracts should stay panel-neutral:

```text
LocalPortSnapshot
  request_id
  generation
  scanned_at
  status
  listeners[]
  diagnostics[]

LocalPortListener
  id
  protocol = tcp
  port
  endpoints[]
  process
  first_seen_at
  last_seen_at
  freshness

LocalPortEndpoint
  bind_address
  address_family
  scope = loopback | wildcard | interface | unknown

LocalPortProcessMetadata
  pid
  name
  executable_label
  command_summary
  metadata_quality

LocalPortRefreshRequest
  request_id
  generation
  reason
  requested_at
  context

LocalPortRequestContext
  workspace_id
  workspace_tab_id
  pane_content_id
  local_cwd
  remote_context_state
```

`LocalPortListener.id` should be stable across equivalent refreshes. A practical
identity is protocol plus port plus PID when a PID exists, falling back to
protocol plus port plus normalized endpoint set when process metadata is absent.

Ports exposes endpoint facts only: bind address, address family, endpoint scope,
port, and listener identity. `browser.04` derives any URL later from those facts
and owns final host choice, scheme choice, stale-port checks, and visible
feedback.

## Scanner Policy

Primary probe:

```text
/usr/sbin/lsof -b -w -nP -iTCP -sTCP:LISTEN -Fpcn
```

Rules:

- Use the absolute `/usr/sbin/lsof` path.
- Use `-b` and `-w` so filesystem stat blocking and warnings do not turn the
  short timeout into false scan failures.
- Use `-F` fields for PID (`p`), command name (`c`), and endpoint (`n`).
- Ignore unsupported `-F` records, including file descriptor (`f`) records,
  while continuing to parse `p`, `c`, and `n` records.
- Do not parse human tabular `lsof` output.
- Treat exit code, timeout, spawn failure, output-limit failure, parse failure,
  and cancellation as distinct diagnostic outcomes.
- Use a short timeout, initially 5 seconds.
- Bound stdout and stderr; 1 MB stdout and 64 KB stderr are sufficient defaults.
- Redact and truncate stderr before traces.
- If lsof is unavailable or fails, report `ports_scan_unavailable` or the more
  specific diagnostic code. Do not silently fall back to a common-port allowlist.

Optional metadata enrichment:

```text
/bin/ps -p <pid-list> -o pid= -o comm= -o command=
```

Rules:

- Run only when the lsof result contains PIDs.
- Bound PID batch size and output.
- Treat ps failure as partial metadata, not scan failure.
- Redact and truncate command summaries before they enter snapshots or traces.
- Prefer process name and executable label for normal consumers. Full raw argv
  must not be persisted.

## Parsing And Normalization

Parser requirements:

- Accept examples like `*:5173`, `127.0.0.1:5173`, `[::1]:5173`,
  `localhost:5173`, and `192.168.1.10:5173`.
- Reject missing, zero, negative, and greater-than-65535 ports.
- Ignore non-TCP or malformed rows.
- Preserve endpoint scope instead of flattening everything to `localhost`.
- Group repeated IPv4/IPv6 rows for the same port and process into one listener
  with multiple endpoints.
- Sort snapshots deterministically by port, process label, PID, and endpoint.
- Keep listeners for privileged or foreign processes when lsof exposes them, but
  allow process metadata to be absent.

The service should not infer application protocol or scheme. A listening TCP
port may be HTTP, HTTPS, WebSocket, Postgres, Redis, or some other protocol.

## Refresh Semantics

`LocalPortDiscoveryStore` owns snapshot state and refresh coordination.

Recommended behavior:

- `refresh(reason:context:)` starts a scan when idle.
- If a scan is already running and the new request is not forced, coalesce it by
  remembering the latest request reason/context and returning the active task.
- If a forced refresh arrives, cancel the running scan and start a newer
  generation.
- Every scan carries a request ID and generation.
- Completion applies only if the generation is still current.
- Superseded completions are discarded and traced as stale results.
- Cancellation must terminate the external process when possible.
- Consumers can read `snapshot` and `status` without triggering a scan.
- Refresh is a service API, not a UI visibility side effect. Callers may be a
  future panel, diagnostics action, or tests.
- `.01` should not add an always-on polling loop or high-frequency broad scan.
  `ports.02` can choose a panel activation cadence once the UI exists.

Statuses should include:

```text
idle
refreshing
ready
empty
failed
partial
cancelled
unavailable
```

`empty` means the scan succeeded and found no listeners. `unavailable` means the
scanner could not run. `partial` means listener detection succeeded but some
metadata enrichment failed.

## Diagnostics

Runtime traces are the primary diagnostic surface.

Suggested spans and events:

```text
ports.scan.refresh
ports.scan.command_failed
ports.scan.metadata_partial
ports.scan.cancelled
ports.scan.stale_result_discarded
```

Trace attributes may include:

```text
request.id
request.generation
request.reason
workspace.id
workspace_tab.id
pane.id
context.local_cwd_source
context.remote_state
scanner.command
scanner.timeout_ms
listener.count
process.count
diagnostic.code
```

Trace attributes must not include raw process output, full command lines,
terminal output, terminal buffers, environment dumps, auth material, cookies, or
unbounded stderr. Process command summaries must be redacted and truncated before
they reach snapshots or traces.

Normal successful scans should not create Activity Events. A user-triggered
refresh failure may create a low-volume Activity Event later if the panel needs
visible failure history, but `.01` can satisfy the catalog by exposing failure
state and runtime traces.

## Route Through Completed Work

`ports.01` should reuse completed foundations:

- Use `IbudoServices` as the service layer already introduced for native Git
  services.
- Use `RuntimeTraceRecorder`, `AsyncServiceTraceRecorder`, and redaction from
  `activity-diagnostics.02`.
- Use `ResolvedTerminalContextSnapshot` only through app-provided request
  context, not by importing pane runtime into the service target.
- Respect terminal-context local/remote boundaries: local terminal cwd may
  annotate a request; SSH remote cwd does not become a local scan root.
- Keep terminal metadata ownership in `terminal.05`; Ports does not mutate
  terminal pane context.
- Keep browser URL policy in `browser.04`; Ports only exposes endpoint facts.

## Reference Lessons Applied

- From cmux: coalescing matters. Multiple refresh kicks should not spawn a burst
  of independent process probes, and process runners must avoid leaking pipes or
  hanging on cancellation.
- From t3code: `lsof -F` is the right stable parse surface, and an environment
  snapshot can carry optional terminal/process attribution without making it the
  filter.
- From t3code coalescing workers: latest-request semantics are easier to test
  than ad hoc timers.
- From Ibudo Git services: external command runners need timeouts, bounded
  output, cancellation, redacted summaries, and fake runners for tests.
- From Ibudo diagnostics: high-volume runtime facts belong in bounded traces,
  not SQLite activity history.

## Testing And Evidence

SwiftPM tests should cover:

- lsof parser accepts wildcard, loopback IPv4, loopback IPv6, localhost, and
  interface-bound listener names.
- parser rejects malformed endpoints and invalid port numbers.
- parser carries PID and process name across `p`, `c`, and `n` records.
- parser fixture uses real-style `p`/`c`/`f`/`n` output to prove unsupported
  fields are ignored without dropping PID, process name, or endpoint records.
- parser deduplicates repeated IPv4/IPv6 endpoint rows without losing endpoints.
- metadata enrichment uses ps output when present and leaves listener detection
  intact when ps fails.
- command summaries are redacted and truncated.
- scanner reports spawn failure, timeout, cancellation, output-limit, and parse
  diagnostics distinctly.
- refresh requests coalesce while a scan is running.
- forced refresh cancels the in-flight scan and applies only the newer
  generation.
- stale scan results are discarded and traced.
- snapshot sorting is deterministic.
- remote-only request context does not attempt a remote scan.
- successful, empty, failed, partial, cancelled, and unavailable statuses are
  visible in the store snapshot.

Focused app/component tests should cover:

- app runtime can construct the port discovery service with the existing
  diagnostics recorder.
- app runtime can pass selected or last terminal-like local context to a refresh
  request without coupling `IbudoServices` to pane runtime.
- no Ports panel UI or browser action is required for the service to refresh and
  publish a snapshot.

Runtime acceptance should cover:

- start a local listener on a random port outside common historical dev-port
  allowlists
- run a service refresh
- confirm the snapshot includes that port
- confirm process metadata appears when the OS exposes it
- stop the listener
- run another refresh
- confirm the port disappears or is marked stale according to the implemented
  freshness policy
- inspect runtime traces for the scan without raw process output

Verification should use repo recipes and stable build state:

```sh
swift test --filter IbudoServicesSwiftPMTests
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoDiagnosticsSwiftPMTests
just build-debug-app
```

Run focused Xcode checks only if app assembly or `project.yml` membership
changes require them. All Xcode checks must keep `-enableCodeCoverage NO`, use
the shared DerivedData path from `justfile`, and keep serial execution through
the existing recipes.

## Exit Criteria Mapping

| Catalog criterion | Design answer |
| --- | --- |
| Ports scan runs off the UI thread. | `LocalPortScanner` runs through an async service path off the main actor with bounded external process execution. |
| Detected local ports include process or command metadata where available. | `LocalPortListener` includes best-effort PID, process name, executable label, and redacted command summary, while preserving rows when metadata is missing. |
| Failures are visible in diagnostics. | Store status, stable diagnostic codes, and runtime trace spans expose scan, command, parse, timeout, cancellation, stale-result, and partial-metadata failures. |
| Refreshes are cancellable or coalesced. | `LocalPortDiscoveryStore` coalesces non-forced requests, cancels forced superseded scans, and discards stale completions by generation. |

## Completion Evidence

Completion evidence should be recorded in a separate completion document after
implementation, and `docs/specs/2026-06-02-ibudo-task-completion.md` should be
updated only when the task is actually complete.
