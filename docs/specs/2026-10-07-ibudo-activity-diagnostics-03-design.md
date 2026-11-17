# Activity diagnostics panel

Date: 2026-10-07
Updated: 2026-10-09

## Placement and scope

Implement activity-diagnostics.03 in the existing Activity right-sidebar slot, replacing `Diagnostics store pending`. The heartbeat status-bar control remains its entry point. Activity uses app-global context and data across native workspace-tab windows.

There is no separate diagnostics window, normal pane, captured pane, target selector, or per-workspace/tab/pane diagnostics store. This placement supersedes earlier prose excluding Activity from the sidebar.

## Activity history is the default

The existing sidebar opens to app-wide persisted activity history. The prior report-first design was rejected because it hid what happened behind a state dump. The durable activity store already owns meaningful summaries, outcomes and recovery information.

- Show newest events first across every status: started, succeeded, failed, blocked and recovered.
- Each compact row shows its human summary, available target labels, outcome, category and time. Expand it for available host, terminal, repository/directory, target/source/destination names, message, recovery explanation, diagnostic code, duration and precise time.
- Load a bounded page and offer older history. Update visible history when persisted events change. Stop observation when the sidebar closes.
- Preserve prior rows on read failure and show retry feedback. Empty history differs from unavailable storage.
- No workspace, tab or pane filters, target selectors, raw metadata viewer or new window.

Stored summaries and messages are intentional activity content. Sanitize them again for presentation and bound their length. Keep legitimate Git, file and other diagnostic codes; a remote-error enum allowlist is not the activity vocabulary. Do not render arbitrary metadata, raw remote payloads or terminal output.

This presentation follows the distinction seen in [t3code's activity log](https://github.com/pingdotgg/t3code/blob/12069eefd707f78eafc27812027c994eea0613cf/docs/user/activity-log.md): human descriptions and precise outcomes, with useful details behind disclosure controls. It does not adopt t3code's thread model or event-sourcing architecture.

## Secondary diagnostic report

A clearly labelled control opens diagnostics inside the same sidebar. Diagnostic sections begin collapsed. The captured-time report retains refresh and safe copy actions:

- Action and terminal context: focus-role relationships, winning cwd provider, requested/reported/effective cwd presence and relationships, provider status, capabilities, and unavailability reasons.
- Remote state: observed SSH capability state, bridge freshness and selection state, bounded registration counts, and connection/helper/tool-generation presence.
- Database: schema and applied migrations, owned-table counts, recovery state, and explicit unavailable/error state.
- Recent activity failures: bounded newest-first app-wide rows with safe categorical context.
- Service health: actual available owner state, clearly distinguished from historical failures and unknown state.
- Lifecycle: bounded global evidence of remote invalidation/replacement and restore clearing.

Opening and refreshing inspect current state without launching tools, reconnecting helpers, or changing terminal selection. Refresh does not pin a target or retarget the sidebar to a workspace. `diagnostics.copy_action_context` retains the context captured by the invoking command.

## Privacy

Diagnostic report display and copying use the same explicit safe projections. Activity history uses a separate bounded presentation model that preserves sanitized human event text and explicit target context. History may show human host/profile labels, terminal titles, repository/directory paths and allowlisted target/source/destination names. These fields do not enter diagnostic report copying or server trace output. Raw snapshots and stored log/event dictionaries are not presentation models.

Remote reports exclude hosts, paths, raw IDs, tokens, payloads, registrations, terminal output, arbitrary request strings and unclassified error messages. Generation presence, enum states/reasons, bounded counts, and timestamps provide evidence without exposing identity. Local focus/cwd relationships remain diagnosable through presence/equality and provider information without arbitrary titles or free-form strings.

Activity persistence redaction and OSLog privacy do not replace this report boundary. Unknown diagnostic snapshot fields are omitted rather than presumed safe because their syntax or length looks acceptable. This restriction does not erase the activity store's purpose-built summary and message fields.

## Ownership and lifecycle

Core/Commands own pure report projection. Storage owns async GRDB reads. App composition combines runtime snapshots and provides a reader to the AppShell controller/view. The UI does not access SQLite or parse raw trace files.

Activity observation runs only while its history is visible, with bounded pages and stale-response protection. Diagnostics reads occur on selecting diagnostics and explicit refresh. Hidden diagnostics does not poll. Lifecycle retention occurs independently of panel visibility so opening it after an invalidation still explains the observed transition.

## Observability

Opening, reading, refreshing, loading older history, navigating to diagnostics, and copying produce bounded runtime spans with result, safe reason codes, counts, and duration. Explicit copies and failures produce low-volume activity evidence where useful. Refresh success does not append an activity row each time, and diagnostic recording must not recursively record its own failures.

Existing bridge tracing remains intact. Diagnostic reports retain observed process/helper/cwd state without inferring authentication or trust prompts from terminal content.

## Verification

Pure tests prove all activity outcomes, ordering, paging, observation, redaction, privacy, bounds, provider selection, cwd/focus relationships, failure queries, and safe serialization. Runtime/component tests prove lifecycle history, service projection, asynchronous refresh behavior and UI wiring. IbudoDebug inspection verifies the existing sidebar, readable event rows, expanded details, live updates, older history, secondary diagnostics and refresh/copy feedback, focus, tab switching and close/reopen. Completion evidence distinguishes live checks from automated coverage.

## Exclusions

No new schema, archive export, CLI/event streaming, notifications, maintenance actions, or startup recovery policy changes. Activity retention remains the existing 10,000-event/30-day default.
