# App Shell And Navigation Architecture

Decision:

- Ibudo uses one main native macOS window.
- The left sidebar is for workspace navigation.
- The main content area is for workspace tabs and Bonsplit-managed panes.
- The right sidebar is the home for contextual panels.
- The bottom drawer is the composer.
- The bottom status bar contains focused-surface status and right-sidebar toggles.
- The top header is a context breadcrumb, not an app title.

Main window layout:

```text
┌──────────────┬──────────────────────────────────────────────┬──────────────────┐
│ Workspaces   │ Workspace > Tab > Pane cwd > Branch          │ Right Sidebar    │
│              ├──────────────────────────────────────────────┤                  │
│              │ Workspace tabs                               │ Files            │
│              ├──────────────────────────────────────────────┤ Git              │
│              │ Bonsplit pane grid                           │ Snippets         │
│              │                                              │ Ports            │
│              │                                              │ Activity         │
│              │                                              │ SSH              │
│              ├──────────────────────────────────────────────┤                  │
│              │ Composer bottom drawer                       │                  │
│              ├──────────────────────────────────────────────┤                  │
│              │ Status bar + right-sidebar mode toggles      │                  │
└──────────────┴──────────────────────────────────────────────┴──────────────────┘
```

Regions:

| Region | Responsibility |
| --- | --- |
| Left sidebar | Workspace switcher/list, workspace groups later, minimal metadata |
| Top context header | Breadcrumb for the current workspace, tab, focused pane context, and branch |
| Workspace tab strip | Tabs inside the active workspace |
| Main pane grid | Bonsplit-managed panes and pane content |
| Right sidebar | Context panels driven by the focused terminal/SSH context |
| Bottom drawer | Per-workspace-tab composer |
| Bottom status bar | Focused surface state and right-sidebar mode toggles |
| Command palette | Universal action access |

Top context breadcrumb:

```text
Workspace > Tab > Pane cwd / remote cwd > Branch
```

Examples:

```text
Personal > API servers > ~/code/thelm > dev
Client Work > Prod SSH > ssh:app-01:/var/www > release
Scratch > Logs > ~/Downloads
```

Breadcrumb segment behavior:

| Segment | Click behavior |
| --- | --- |
| Workspace | Opens workspace switcher |
| Tab | Opens tab switcher and tab actions |
| Pane cwd / remote cwd | Opens context/root actions such as copy path, reveal, open terminal here |
| Branch | Opens branch/stash switcher and Git branch actions |

Breadcrumb rendering rules:

| Focused surface | Breadcrumb |
| --- | --- |
| Terminal pane in Git repo | `workspace > tab > cwd > branch` |
| Terminal pane outside Git repo | `workspace > tab > cwd` |
| SSH pane | `workspace > tab > ssh:host:/cwd > branch if known` |
| Browser pane | `workspace > tab > browser title or URL` |
| Changes pane | `workspace > tab > repo root > branch` |
| File preview pane | `workspace > tab > file path` |
| No focused context | `workspace > tab` |

Right sidebar:

- Right sidebar modes include Files, Git, Snippets, Ports, Activity, and SSH.
- The right sidebar is mode-based.
- The active mode owns the visible panel content.
- The active mode can contain stacked internal sections when the domain needs it.
- Git is expected to use stacked internal sections.
- The active right-sidebar mode can be toggled from compact controls in the bottom status bar.
- Clicking the active mode toggle hides the right sidebar.
- Right sidebar panels retarget from the focused terminal/SSH pane context.
- Opening a sidebar panel as a pane captures the current context and stops retargeting.

Git panel shape:

```text
Git
├── Changes | History
├── repo actions: Fetch, Pull, Push
├── changed file tree
├── selected diff/summary area
└── commit box
```

Scope rules:

- Workspaces are not bound to a directory.
- Tabs are not bound to a directory by default.
- Terminal and SSH panes own their current directory context.
- The breadcrumb shows the current focused pane context.
- The right sidebar follows the focused terminal/SSH pane context.
- Focusing a non-terminal pane does not retarget cwd-dependent panels unless that pane has an explicit captured context such as a Changes pane.

Reference lessons:

- The original Ibudo sketch uses left workspaces, central Bonsplit panes, right panels, and a bottom rich input drawer.
- Zed's header/context controls show that workspace, root/worktree, and branch selectors can be compact and highly useful.
- Zed's bottom-right panel toggles are a good model for right-sidebar mode toggles.
- Zed's Git panel shows that Git should be treated as a full working surface, not a tiny status widget.
- cmux's right sidebar shows that contextual panels can also open as panes when the user needs more room.
- muxy's status bar shows the value of surfacing path, worktree, branch, and context-specific controls near the bottom of the window.
