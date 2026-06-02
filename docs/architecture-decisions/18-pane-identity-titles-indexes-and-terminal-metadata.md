# Pane Identity, Titles, Indexes, And Terminal Metadata

Decision:

- Ibudo has workspace tabs, Ibudo panes, and Bonsplit split areas.
- User-facing Ibudo panes correspond to Bonsplit tabs/content.
- Bonsplit split areas are layout containers only.
- Bonsplit split areas do not get user-facing indexes.
- Workspace tabs get subtle visible indexes.
- Ibudo panes get subtle visible indexes.
- Pane indexes are attached to Ibudo panes, not split areas.
- Multiple panes in the same split area each show their own pane index in that split area's tab strip.
- User-facing UI should say `Pane`, not `Bonsplit tab`.

Index lifecycle:

| Event | Workspace tab index | Pane index |
| --- | --- | --- |
| Created during session | Next unused session index | Next unused session index |
| Reordered | Unchanged | Unchanged |
| Moved between split areas | Not applicable | Unchanged |
| Closed during session | Retired for session | Retired for session |
| App restart / restore | Recreated from restored order | Recreated from restored order |

Rules:

- Indexes are stable during the running session.
- Indexes are not identity.
- Internal IDs remain the source of truth.
- Indexes can have gaps during a running session.
- Restart/restore compacts indexes by recreating them from restored order.
- Command palette and composer targeting use indexes as user-facing handles backed by internal IDs.

Pane title priority:

| Priority | Source |
| --- | --- |
| 1 | User override |
| 2 | Program-set terminal/SSH title via OSC/title event |
| 3 | cwd/process-derived fallback |
| 4 | Pane type fallback |

Workspace tab title priority:

| Priority | Source |
| --- | --- |
| 1 | User override |
| 2 | Focused pane effective title |
| 3 | App/context fallback |

Title rules:

- Terminal and SSH panes can update their own titles through program-set title events.
- Program-set pane title updates bubble to the workspace tab only when that pane is focused.
- Program-set pane title updates do not affect a workspace tab with a user title override.
- User pane title overrides stay in effect until cleared.
- User workspace tab title overrides stay in effect until cleared.
- Provide commands to rename and clear title overrides for panes and workspace tabs.

Breadcrumb and switchers:

- Breadcrumbs include visible indexes to disambiguate duplicate titles.
- Switchers include visible indexes to disambiguate duplicate titles.
- The breadcrumb keeps title, cwd, and branch as separate context.

Example breadcrumb:

```text
workspace > 2 api-server > 4 npm dev > ~/Documents/thelm > dev
```

Meaning:

| Segment | Meaning |
| --- | --- |
| `workspace` | Workspace name |
| `2 api-server` | Workspace tab index and effective title |
| `4 npm dev` | Focused pane index and effective title |
| `~/Documents/thelm` | Focused terminal/SSH cwd |
| `dev` | Git branch for focused cwd/repo |

CWD tracking:

- CWD is tracked separately from title.
- CWD comes from Ghostty/libghostty events first.
- Shell hooks provide a fallback for contexts where native cwd events are unavailable.
- CWD is shown separately where there is room.
- Compact UI can expose cwd as a subtitle or tooltip.

Terminal environment:

Ibudo injects identity into terminal and SSH pane environments:

```text
IBUDO_WORKSPACE_ID
IBUDO_WORKSPACE_TAB_ID
IBUDO_PANE_ID
IBUDO_PANE_INDEX
IBUDO_SOCKET_PATH
```

Rules:

- `IBUDO_PANE_ID` is stable programmatic identity.
- `IBUDO_PANE_INDEX` is display metadata only.
- Automation, hooks, notifications, and CLI integration should use stable IDs.
- Prompts and debug output may use the pane index.

Terminal metadata:

| Signal | Use |
| --- | --- |
| Title OSC/title event | Pane title |
| PWD event / shell hook | CWD context |
| OSC notification | Activity log, pane badge, optional macOS notification |
| Progress/status OSC | Pane status, workspace-tab aggregate badge, activity log |
| Command finished event | Activity log, completion badge, optional notification |

Notification rules:

- Terminal notifications are recorded in the activity log even when the pane is focused.
- macOS notifications are suppressed when the originating pane is currently focused.
- Notification clicks focus the originating workspace tab and pane.
- Notification payloads carry stable navigation context.

Notification context:

```text
workspaceId
workspaceTabId
paneId
```

Status badges:

- Pane tab badges show exact status for that pane.
- Workspace tab badges aggregate attention/status from panes inside the tab.
- Activity log entries include pane index, pane title/cwd, event type, timestamp, and relevant status.
- Command-finished activity entries include exit code and duration, but not full command output by default.

Reference lessons:

- muxy injects pane/project/worktree/socket identity into terminal environments for routing.
- muxy tracks title via Ghostty title callbacks and cwd via `GHOSTTY_ACTION_PWD`.
- muxy treats custom titles as overrides over OSC-derived titles.
- muxy's visible shortcut indexes are display metadata, not identity.
- Macterm keeps stable pane UUIDs for focus, notifications, and restore.
- Macterm routes Ghostty set-title, pwd, desktop notification, and command-finished callbacks to pane state.
- cmux shows shortcut hints only while relevant modifiers are held, which keeps chrome quiet.
- Warp's summary model separates title, working directory, and branch metadata instead of collapsing them into one ambiguous string.
