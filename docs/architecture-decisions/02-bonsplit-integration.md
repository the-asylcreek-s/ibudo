# Bonsplit Integration

Status: agreed.

- Ibudo will use Bonsplit for in-tab split layout mechanics.
- Bonsplit controls where panes are.
- Ibudo controls what panes are.
- Ibudo will not use Bonsplit as the app state model.
- Ibudo will wrap Bonsplit with its own workspace, tab, pane slot, and pane content records.
- Use one `BonsplitController` per workspace tab.
- Bonsplit pane IDs map to Ibudo pane slots.
- Bonsplit tab IDs map to Ibudo pane contents.
- Bonsplit layout snapshots/tree snapshots can be used for layout persistence and diagnostics.
- Bonsplit delegate callbacks bridge layout, focus, tab, and pane changes back into Ibudo state.

Bonsplit configuration lives in
`IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface+Configuration.swift`. Splits are on,
`contentViewLifecycle` is `.keepAllAlive`, and empty panes close automatically. Closing tabs,
reordering them, and moving them between panes are off in Bonsplit's configuration: Ibudo takes
those requests through `onTabCloseRequest` and `onLocalTabDrop` and runs them as its own actions.

Terminology:

| Ibudo Term | Bonsplit Term |
| --- | --- |
| Workspace tab | Owns a `BonsplitController` |
| Pane slot | Bonsplit pane |
| Pane content | Bonsplit tab |
| Pane content id | Mapped from Bonsplit `TabID` |
| Pane slot id | Mapped from Bonsplit `PaneID` |

Recommended shape:

```text
Workspace
  WorkspaceTab
    BonsplitController
    PaneSlot map
    PaneContent map
    ComposerDraft
    SidebarState
```

Risks and mitigations:

- Bonsplit `TabID` and Ibudo pane IDs can become confusing, so Ibudo should wrap Bonsplit IDs immediately.
- `keepAllAlive` uses more memory, but it is required for terminal and browser correctness.
- Ibudo should persist pane content records separately from Bonsplit layout geometry.
- Terminal and browser content must own stable native views so SwiftUI/Bonsplit view updates do not destroy live runtime state.
