# Workspace, Tab, And Pane Operations Architecture

Decision:

- Bonsplit owns layout mechanics.
- Ibudo owns product state, pane content identity, runtime lifecycle, context, persistence, close policy, and activity logging.
- Use one `BonsplitController` per workspace tab.
- Maximize/zoom is session-only per workspace tab.
- Pane geometry is persisted after meaningful layout changes.
- Pane geometry is not written continuously for every divider-drag frame.
- Current runtime behavior uses one predefined workspace; users manage tabs inside it.
- Future/deferred behavior introduces user-created workspaces, list ordering, and user-level workspace switching/deletion while preserving existing internal models.

Core objects:

| Object | Meaning |
| --- | --- |
| Workspace | Current: fixed single workspace container for current product; Future: user-created container for saved app/layout state |
| Workspace tab | Owns one Bonsplit controller, composer draft, right-sidebar state, focus state |
| Pane slot | Bonsplit pane/leaf |
| Pane content | Terminal, SSH, browser, changes, file preview, activity, settings, etc. |
| Focused pane content | Drives status context and composer target |
| Last focused terminal-like pane | Drives cwd-dependent right-sidebar panels |

Operations:

| Operation | Rule |
| --- | --- |
| New workspace (deferred) | Creates workspace with one tab and one terminal pane |
| New workspace tab | Creates tab with one terminal pane inheriting cwd from focused terminal/SSH pane |
| New pane content | Opens in focused pane slot unless action says split |
| Split right/down | Creates new pane slot and new terminal pane inheriting cwd |
| Open panel as pane | Creates pane content with captured current context |
| Move pane content | Runtime follows content ID and must not be recreated |
| Reorder content tabs inside pane | Bonsplit handles order; Ibudo persists mapping |
| Drag center | Moves content into target pane slot |
| Drag edge | Splits target pane and moves content into the new split |
| Close pane content | Closes that content/runtime |
| Close last content in pane slot | Collapses slot when possible |
| Close pane slot | Closes or moves contained contents according to the explicit user action |
| Focus direction | Uses Bonsplit adjacent-pane navigation |
| Maximize pane | Temporarily shows only that pane; not persisted |
| Resize panes | Persists geometry after drag ends or coalesced geometry changes |

Drag and drop zones:

```text
top    -> split above
bottom -> split below
left   -> split left
right  -> split right
center -> move into pane
```

Close behavior:

| Case | Behavior |
| --- | --- |
| Terminal/SSH with running process | Confirm before close |
| Browser with normal page | Close without confirmation |
| Composer draft exists | Closing workspace tab should confirm |
| Changes pane without pending text entry | Close without confirmation |
| Git commit message in progress | Confirm before close |
| Multiple close | One confirmation listing affected risky items |
| Force close | Available from command palette/context menu |

Focus behavior:

| Event | Result |
| --- | --- |
| Focus terminal/SSH | Updates status context, composer target, and right-sidebar cwd context |
| Focus browser/input | Updates composer target and status context; right-sidebar cwd context remains last terminal-like pane |
| Focus changes pane | Status context uses captured repo; right-sidebar cwd context remains last terminal-like pane |
| Split pane | New pane becomes focused |
| Close focused pane | Restore most-recent valid pane, then nearest remaining pane |
| Switch workspace tab | Restore that tab's last focused pane content |
| Move pane content | Focus follows the moved content |

Persistence:

- Workspace list and ordering persistence is deferred until user-managed workspaces are enabled.
- Workspace tabs are persisted.
- Bonsplit layout snapshots are persisted per workspace tab.
- Pane content records are persisted separately from Bonsplit geometry.
- Pane content runtime state is restored as intent, not as live process state.
- Terminal/SSH live processes are not restored.
- Terminal/SSH pane definitions are restored as new sessions according to restore policy.
- Browser pane URL/profile state is restored.
- Changes pane captured repo state is restored and refreshed.
- Composer drafts are session-only.
- Maximize/zoom state is session-only.

Implementation rules:

- Bonsplit `PaneID` and `TabID` are wrapped immediately in Ibudo domain IDs.
- Bonsplit delegate vetoes are used for close/create/split safety checks.
- Bonsplit geometry callbacks update Ibudo layout state through a coalesced persistence path.
- Hidden workspace tabs and hidden pane contents must not intercept input or drag/drop.
- Closing a pane content must go through the pane content lifecycle manager.
- Moving pane content must preserve runtime handles.
- AppKit-backed content must be hidden/unfocused before removal.
- File/browser/terminal/native views must not be destroyed by incidental SwiftUI tree reshapes.

Reference lessons:

- Bonsplit already provides tab create/select/move/reorder/close, pane split/close, focus navigation, zoom, delegate vetoes, and geometry callbacks.
- cmux treats Bonsplit as layout mechanics while the app owns panel/runtime lifecycle.
- muxy's reducers separate tab operations, split operations, and focus operations clearly.
- muxy's drag model maps center to move and edges to split.
- Macterm's focus history and close-after-running-process confirmation are good baselines.
- Macterm treats zoom as transient and keeps split state untouched while zoomed.
- cmux close batching shows that close-many should produce one confirmation when any affected content is risky.
