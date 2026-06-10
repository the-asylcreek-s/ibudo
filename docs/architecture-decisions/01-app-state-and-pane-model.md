# App State And Pane Model

Status: agreed.

- Ibudo has one main window.
- A workspace is a container for saved layout and app state.
- The current product starts with one predefined workspace and hides workspace creation/management controls.
- The model keeps room for user-created workspaces when those controls are introduced later.
- Workspaces are not bound to a single cwd.
- A workspace contains workspace tabs.
- A workspace tab contains a split/pane layout, one composer draft, sidebar state, and focus state.
- Panes are the unit of context, focus, lifecycle, and restore.
- Panels are sidebar/tool surfaces driven by the focused terminal or SSH cwd.
- Panes do not automatically retarget when focus changes elsewhere.
- Panels do retarget based on the focused terminal or SSH pane.

Core hierarchy:

```text
AppState
  Workspaces[]
    WorkspaceTabs[]
      SplitLayout
      PaneSlots[]
      PaneContents[]
      ComposerDraft
      ActivePaneContentID
      LastFocusedTerminalLikePaneContentID
      SidebarState
```

Context rules:

- Terminal pane content owns its cwd, env, startup command, and terminal profile.
- SSH pane content owns its SSH host/config, remote cwd if known, and startup command.
- Browser pane content owns its URL, profile id, and title.
- File preview pane content owns its file path and source context.
- Changes pane content owns the repo path, selected file, and diff mode captured when created.
- File tree panel follows the focused terminal or SSH cwd.
- Git panel follows the nearest Git repo from the focused terminal or SSH cwd.
- Snippets panel is app/global.
- Ports panel is local-machine scoped.
- Composer belongs to the current workspace tab and sends to the focused target.

Focus rules:

- `focusedPaneContentID` is the pane content receiving app-level actions.
- `lastFocusedTerminalLikePaneContentID` is the terminal or SSH pane used for cwd-dependent panels.
- Focusing file preview, changes, browser, or another non-terminal pane does not change cwd-dependent panel context.
