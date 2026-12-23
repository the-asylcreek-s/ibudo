# Right Sidebar Panel Architecture

> **Updated 2026-12-23:** Snippets, SSH profiles and activity events belong to a server,
> not the app. The Snippets, SSH and Activity panels show the data of the selected
> workspace's server. This replaces those three panels' app scopes below.

Decision:

- Use one right sidebar slot with modes.
- Show one right sidebar mode at a time.
- Do not expose pinned/floating/right/bottom panel complexity in the core Ibudo UI.
- Keep the internal host generic enough to support panel placement later.
- Right sidebar modes are switched from the bottom status bar, command palette, and keymaps.
- Clicking the active right-sidebar mode toggle hides the sidebar.
- Each workspace tab owns its active right-sidebar mode and collapsed state.
- Panel widths are stored per mode.
- Context-sensitive modes retarget from the last focused terminal-like pane.
- Non-terminal focus does not retarget cwd-dependent panels.
- Opening a right-sidebar mode as a pane captures the current context and stops following focus.

Modes:

| Mode | Scope | Notes |
| --- | --- | --- |
| Files | Focused terminal/SSH cwd | File tree, filtering, file actions, and read-only preview entry points |
| Git | Focused terminal/SSH repo | Changes, history, branches, stashes, PRs, commit, fetch, pull, push |
| Snippets | App/global first | Reusable text blocks; paste/copy actions |
| Ports | Focused local context first | Local ports first; remote context can show unavailable until SSH support provides it |
| Activity | Workspace/app | Diagnostics and operation log with workspace/context filters |
| SSH | App/global | App-owned profiles, OpenSSH config import, credential state, and connection actions |

State:

| State | Persistence |
| --- | --- |
| Sidebar visible/collapsed | Per workspace tab |
| Active mode | Per workspace tab |
| Mode widths | App-wide per mode |
| Files filters | Per context |
| Git filters and selected section | Per repo/context |
| Snippet filters | App-wide |
| Activity filters | Session or workspace-scoped |
| SSH selection/filter | App-wide |

Internal host model:

| Concept | Meaning |
| --- | --- |
| `PanelModeDescriptor` | Stable mode id, title, icon, width bounds, default width, context strategy, and actions |
| `RightSidebarState` | Visible state, active mode, mode widths, and per-mode UI state |
| `PanelContext` | cwd, repo root, branch, remote identity, selected file, and source pane id |
| `retarget(context)` | Updates mode data when the focused terminal-like context changes |
| `openAsPane()` | Creates captured pane content from the active mode |

Git mode:

- Git is one rich right-sidebar mode with internal structure.
- Git should not be split into multiple top-level sidebar modes.
- Git can contain internal tabs or stacked sections for Changes, History, Branches, Stashes, and PRs.
- The commit area belongs inside Git mode.
- The standalone Diff pane remains separate and captures repo context when opened.

Open as pane:

| Sidebar mode | Captured pane behavior |
| --- | --- |
| Files | Captures root path and file tree filters |
| Git | Captures repo root, branch, selected section, and filters |
| Snippets | Opens the same reusable snippets surface as a pane |
| Ports | Captures the current local/remote context |
| Activity | Captures current workspace/context filter |
| SSH | Opens global SSH management as a pane |

Reference lessons:

- muxy's `PanelHost` uses a slot model: one panel per position/mode slot.
- muxy displaces the existing right attached panel when another right attached panel opens.
- muxy's file tree and VCS panels share the trailing/right attached slot.
- muxy's VCS can route to tab, window, or attached mode, which supports the idea that the same feature can exist at different surface sizes.
- muxy's VCS panel keeps changes, history, PRs, and commit controls inside one rich surface.
- muxy's extension panel system is useful as an internal abstraction, but too complex for Ibudo's core right-sidebar user model.
- Zed's bottom-right toggles are a good external model for switching right-sidebar modes.
- cmux proves that right-sidebar tools can also open as captured panes when more room is needed.
