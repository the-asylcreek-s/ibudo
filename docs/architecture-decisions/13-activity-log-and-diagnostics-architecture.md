# Activity Log And Diagnostics Architecture

The [activity-diagnostics.03 design](../specs/2026-10-07-ibudo-activity-diagnostics-03-design.md) places app-wide event history and secondary diagnostics in the existing Activity sidebar. ADR 19 owns current activity retention and notification policy; older descriptions below do not add per-pane activity views or assign archive export to .03.

Decision:

- Ibudo keeps activity logging, diagnostics logging, and user notifications as separate systems.
- The Activity Log is user-visible and records important app operations.
- Diagnostics logs are for troubleshooting and export, not normal daily UI.
- Toasts and notifications are immediate attention surfaces, not the durable activity history.
- All systems are local-only.
- No telemetry is sent out of the app.

Layers:

| Layer | Purpose | Storage | Surface |
| --- | --- | --- | --- |
| Activity Log | User-visible record of important app operations | SQLite | Global Activity Log surface and relevant pane/panel |
| Diagnostics Log | Runtime/debug troubleshooting data | Rotating files and OSLog | Diagnostics menu/export |
| Notifications/Toasts | Immediate attention UI | Session state initially | Toasts, badges, relevant surface |

Activity event shape:

| Field | Meaning |
| --- | --- |
| `id` | Stable event UUID |
| `timestamp` | Event time |
| `severity` | `info`, `success`, `warning`, or `error` |
| `category` | `terminal`, `ssh`, `git`, `github`, `config`, `keymap`, `composer`, `file_tree`, `browser`, or `system` |
| `action_id` | Stable action ID when caused by an action |
| `scope` | Tab, pane, cwd, repo path, SSH host, or surface context when applicable |
| `title` | Short user-readable summary |
| `message` | Optional user-readable detail |
| `status` | `started`, `succeeded`, or `failed` |
| `duration_ms` | Duration for command/action events |
| `metadata` | Redacted structured JSON |

Initial activity events:

| Area | Events |
| --- | --- |
| Terminal | Pane created, shell launch failed, process exited unexpectedly |
| SSH | Connect, disconnect, bootstrap failed, `.ssh/config` parse warning |
| Git | Fetch, pull, push, commit, stash success/failure |
| GitHub | `gh` command success/failure |
| Config | TOML reload success/failure, Ghostty config reload warning |
| Keymaps | Reload success/failure, shortcut conflicts |
| Composer | Send success/failure, target unavailable |
| File tree | File operation success/failure |
| Restore | Pane/layout restore warnings |
| Browser | Navigation/load failure |

Retention:

| Store | Retention |
| --- | --- |
| Activity Log | SQLite, default 30 days or 20k events |
| Diagnostics files | Rotating bounded files |
| Debug-only event logs | Debug builds or diagnostics-enabled sessions only |

User-facing behavior:

- Successful operations are quiet by default and visible in Activity Log.
- Failures in the focused surface appear in the relevant pane or panel.
- Cross-surface failures may show a toast and are recorded in Activity Log.
- Configuration and keymap failures appear in settings/config surfaces and Activity Log.
- Debug detail stays out of normal UI unless exported through diagnostics.
- Activity entries should preserve enough context to jump back to the relevant pane, panel, repo, cwd, or host when still available.
- Activity entries should avoid storing full command output by default.
- Secrets, tokens, and large payloads must be redacted or truncated before persistence.

Diagnostics behavior:

- Ibudo exposes a Diagnostics menu.
- Diagnostics includes `Export Diagnostics...`.
- Diagnostics includes `Reveal Logs Folder`.
- Diagnostic exports include app/build version, macOS version, recent activity entries, recent diagnostics logs, config summaries, and relevant runtime state.
- Diagnostic exports should redact secrets and avoid full terminal buffers unless explicitly included by the user.
- Startup and crash-adjacent breadcrumbs are allowed, but should be bounded and redacted.

Reference lessons:

- cmux's event bus provides a useful structured event model with categories, bounded replay, JSONL audit output, and payload redaction.
- cmux's debug event log shows the value of redaction tests for URLs, paths, payloads, and tokens.
- muxy's notification store keeps pane/worktree context so notifications can navigate back to the originating surface.
- muxy's diagnostics menu is a good baseline for export/reveal-log operations.
- Warp separates rotated app logs, network/debug logs, and workspace toasts.
- Zed keeps notification storage and toast presentation separate from normal workspace state.
