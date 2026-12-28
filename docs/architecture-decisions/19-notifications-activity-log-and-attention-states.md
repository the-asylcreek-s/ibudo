# Notifications, Activity Log, And Attention States

Decision:

- Ibudo separates notifications, attention state, and activity log.
- Notifications are explicit attention requests.
- Notifications are not general error reporting.
- Activity log is diagnostic-only.
- The existing Activity right-sidebar mode shows app-wide event history by default, with diagnostics available as a secondary view in the same sidebar.
- Activity log is not a normal pane.
- Attention state is the current visual state attached to panes, workspace tabs, and the dock badge.

Systems:

| System | Purpose | Normal UI |
| --- | --- | --- |
| Notifications | Explicit attention requests from terminal/SSH OSC or `ibudo notify` socket/CLI | Notifications right-sidebar mode |
| Attention state | Current visual state on panes, workspace tabs, and dock badge | Pane ring, pane tab badge, workspace tab dot, dock badge |
| Activity log | Debug/diagnostic timeline | Activity diagnostics sidebar; diagnostic copy/export entry points |

Notification producers:

| Producer | Creates notification? |
| --- | --- |
| Terminal OSC notification | Yes |
| SSH terminal OSC notification | Yes |
| `ibudo notify` socket/CLI | Yes |
| Manual mark pane unread | No; creates attention marker |
| Terminal/SSH command failure | No, unless explicit OSC/socket/hook notification |
| Git/GitHub action failure | No |
| File tree action failure | No |
| Settings/config failure | No |
| App operation failure | No |

Rules:

- Notifications require a valid pane target.
- External producers can send title, body, status, category, dedupe key, and constrained effects.
- External producers cannot reorder tabs, mutate layout, or bypass app-level notification settings.
- Initial notification click behavior only focuses the originating workspace tab and pane.
- Exact OSC/socket payload schema is deferred to implementation design.

Notification records:

- Notification records live in SQLite.
- Keep the latest 200 notification records by default.
- Notification settings live in TOML.
- Read notification records persist across app restarts.
- Unread notification records persist across app restarts if their pane target still exists.
- If a pane target cannot be restored, keep the record as stale and do not attach pane attention.

TOML settings:

```toml
[notifications]
macos_enabled = true
sound_enabled = false
dock_badge_enabled = true
```

Notifications sidebar:

```text
Needs Attention
Stale Targets
Recent
```

Rules:

- The UI mode is called Notifications.
- Needs Attention includes unread explicit notifications and manual attention markers.
- Manual attention markers use a distinct icon/source label.
- Stale Targets includes notifications whose pane target no longer exists.
- Recent includes read explicit notifications only.
- Recent does not include cleared manual attention markers.
- Items are ordered newest first.
- Jump to latest unread uses timestamp order only.
- Status/severity styling does not affect jump order.

Initial filters:

```text
All
Current Tab
Current Pane
Terminal
SSH
Manual
```

Clearing:

| Action | Effect |
| --- | --- |
| Clear Recent | Removes read explicit notification records from the Notifications UI |
| Clear All Attention | Clears unread notifications and manual attention markers after confirmation |
| Clear All Attention | Clears pane rings, pane badges, workspace-tab aggregate dots, and dock badge state |
| Clear Recent | Does not affect activity log entries |

Read behavior:

- Focusing the originating pane marks explicit notifications for that pane read.
- Jumping to latest unread marks it read only after focus succeeds.
- Clicking a notification marks it read only after navigation/focus succeeds.
- If a workspace tab has multiple unread panes, focusing the tab clears only the focused pane.
- If navigation fails, the notification remains visible and becomes stale.

Manual attention:

- Mark Pane Unread is supported.
- Mark Pane Read is supported.
- Manual mark pane unread creates attention state, not a notification record.
- Manual attention markers appear in Needs Attention.
- Manual attention markers clear when the pane is focused or manually marked read.
- Cleared manual attention markers do not remain in Recent.

Dedupe:

- Dedupe applies only to active unread/stale explicit notifications.
- A new matching event after a notification was read creates a new unread notification.
- Dedupe key is `pane + producer + category + dedupe_key`.
- If no dedupe key is supplied, normalized title is the fallback.
- Body is not part of the dedupe key.
- Dedupe updates latest timestamp and latest details.
- Dedupe increments a repeat count.
- Activity log stores every event even when notification records dedupe.

Statuses:

```text
info
warning
error
blocked
```

Rules:

- External notification producers can set status.
- Status affects icon/color in Notifications and pane badges.
- `blocked` is distinct from `error`.
- `blocked` means waiting on user/input or otherwise unable to proceed.
- `error` means failed.

Attention visuals:

| Surface | Behavior |
| --- | --- |
| Pane content | Ring/outline remains until read or cleared |
| Pane content | Flash is transient and only happens if pane is visible |
| Pane tab | Small status icon/dot |
| Workspace tab | Aggregate status dot, not count |
| Dock badge | The bell's count: affected panes plus ibùdó's own unseen notices |
| Notifications section header | Can show affected pane count |

MacOS notifications and sound:

- macOS notifications are configurable.
- Sounds are configurable.
- A pane alerts only when the user cannot already see it. They can when Ibudo is in front and shows the pane's server, workspace and tab, with no other pane in front of it. (Changed 23 Dec 2026, IBD-800. Before, a focused Ibudo suppressed alerts for every pane.)
- Ibudo is in front when it is the active app and its main window is neither closed nor minimized.
- In front, the alert is words beside the bell plus the optional sound, and never a macOS notification. When Ibudo is not in front, it is a macOS notification with the optional sound. (Changed 28 Dec 2026, IBD-735. Before, a macOS notification could also appear while Ibudo was focused.)
- Turning macOS notifications off covers pane alerts and ibùdó's own notices, and also turns the sound off. The words and rows of the bell still show. The unsaved layout warning is an alert then.
- ibùdó's own notices (Git, uploads, downloads, servers, the search index, refused actions) also show beside the bell in front and as macOS notifications otherwise. They live in memory, are not notification records and need no pane. (28 Dec 2026, IBD-735.)
- Such a notice keeps a row in the bell until seen if it failed, saved a download, could not be confirmed, or ended while Ibudo was not in front. A success or a refusal the user sees happen is only words.
- Each Mac applies this on its own, so a pane alert can show on both the owner and a viewer.
- Remove a delivered notification once its pane no longer needs the user or is gone, for example because its server was turned off. Neither bringing Ibudo to the front nor a lost connection removes it; after a reconnect the server's first status decides.
- Results of an action (paste, copy, download, Git, failed gesture) show only on the Mac that ran it.
- In-app feedback while in front uses the bell and the words beside it, pane flash, pane ring, pane badges, workspace-tab dots, and dock badge.
- There are no in-app toasts. The words beside the bell take their place.

Activity log:

- Activity log entries live in SQLite.
- Activity log persists across app restarts.
- Keep at most 10,000 entries by default.
- Delete entries older than 30 days by default.
- Activity log is a global store. The Activity diagnostics sidebar presents app-wide data without workspace, tab, or pane selectors.
- Activity is diagnostic-only and does not become a normal pane or follow terminal cwd.
- Diagnostics can expose Open Diagnostics, Export Activity Log, Copy Recent Activity, and Clear Activity Log.

Activity entry shape:

```text
id
timestamp
category
eventType
severity
attentionState
workspaceId
workspaceTabId
paneId
paneIndexAtCreation
paneKind
paneTitle
cwd
remoteContext
summary
metadata
```

Severity:

```text
debug
info
success
warning
error
```

Attention state:

```text
none
unread
stale
cleared
```

Categories:

```text
terminal
ssh
git
github
app
manual
```

Rules:

- Every notification creates an activity entry.
- Not every activity entry creates a notification.
- Git, GitHub, file tree, settings, and app-operation failures write activity entries and show inline feedback where relevant.
- Command-finished events write activity entries.
- Command-finished entries do not store terminal output snippets.
- Command-finished entries may store a trusted, truncated command preview when available.
- Terminal output is not stored by default.

Pane index storage:

- Notification/activity records store stable pane ID.
- Records store pane index at creation for historical display.
- UI resolves current pane index dynamically when target still exists.
- UI falls back to stored pane index when target is stale.

SSH metadata:

- SSH notifications use the same read, attention, dedupe, and click behavior as local terminal notifications.
- SSH notifications store remote context metadata.

SSH context:

```text
paneId
paneKind: ssh
sshHostAlias
remoteCwd
```

Reference lessons:

- muxy separates notification records, unread state, click-to-focus navigation, and progress completion state.
- muxy persists a bounded recent notification list.
- muxy marks active-tab notifications read when the app becomes active.
- cmux treats notifications as attention routing for agent-heavy terminal workflows.
- cmux supports jump to latest unread, mark unread/read, pane rings, pane flash, and notification sidebar review.
- cmux's policy effects model is useful, but Ibudo should keep producer effects constrained.
- Macterm suppresses macOS notifications when the originating pane is already focused.
- Warp's agent statuses show why `blocked` should be distinct from `error`.
