# Native Titlebar Tab Chrome Design

## Summary

Ibudo will adopt Ghostty-like native macOS titlebar tab chrome as an app-shell UI refinement.

This work is limited to the visible window chrome and a narrow app-shell bridge between native tab windows and the existing workspace-tab actions. It does not migrate Ibudo's durable workspace-tab model, session persistence, pane ownership, or action routing to native `NSWindowTabGroup` semantics.

## Catalog Alignment

This belongs to `app-shell.02: Main Window And App Chrome`.

It supports the catalog goal of establishing main window chrome for workspaces, tabs, pane area, sidebars, and composer area. It must not consume the deeper ownership work reserved for:

- `panes-layout.01: Workspace Tab Model`
- `storage-restore.02: Structural Session Persistence`
- later terminal, restore, and command-control tasks

## Completed Foundations To Reuse

This UI pass should tie into completed catalog work instead of creating parallel paths.

- `architecture-contracts.01`: keep the native Swift/AppKit/SwiftUI shell boundary; use a narrow AppKit bridge for window chrome.
- `app-shell.02`: preserve the existing main window regions and its no-overlap visual contract.
- `app-shell.03`: keep window chrome work inside `IbudoAppShell`; do not move cross-cutting state into views.
- `command-system.02`: preserve main-window scoped shortcut routing and AppKit passthrough behavior while the titlebar is active.
- `command-system.03`: keep command palette overlay behavior working above the revised shell chrome.
- `activity-diagnostics.02`: emit lifecycle warnings through the existing OSLog and runtime trace bridge.
- `panes-layout.01`: respect the existing in-memory `WorkspaceTabStore` and action context projection; do not reinterpret these as native-tab ownership in this pass.

## Ghostty Evidence

Ghostty's `macos-titlebar-style = tabs` uses native macOS tabbing as the visual and interaction primitive.

Observed implementation shape:

- Each tab is a real `NSWindow` in an `NSWindowTabGroup`.
- Each tab window has its own controller and per-tab surface state.
- The app runtime is shared across tab controllers.
- Tab selection uses `tabGroup.windows` and `makeKeyAndOrderFront`.
- Tab close behavior distinguishes closing one tab from closing a whole tab group.
- The titlebar style changes when AppKit exposes or removes the native tab bar.

For Ibudo's current catalog phase, only the chrome behavior is adopted.

## Product Contract

When there is one visible tab:

- The window shows a centered title in the native titlebar area.
- No app-owned SwiftUI tab strip is visible.
- Traffic lights remain native and visually aligned with the titlebar.
- The main app content begins below the titlebar without overlap.

When there is more than one visible tab:

- The native macOS tab bar is visible in the titlebar area.
- The standalone centered title is hidden.
- Traffic lights remain native.
- The app content still begins below the titlebar/tab-bar region without overlap.

The UI should feel like Ghostty's `tabs` titlebar style, but Ibudo does not yet need Ghostty's full per-native-tab runtime model.

## Scope

### In Scope

- Configure the main window for native macOS tab chrome.
- Add a narrow app-shell window chrome adapter for title visibility and titlebar/tab-bar presentation.
- Hide or remove the app-owned SwiftUI tab strip from the main content surface for this chrome mode.
- Keep an in-memory `WorkspaceTabID <-> NSWindow` bridge so native AppKit tab selection can dispatch the existing workspace-tab selection action.
- Clean up the in-memory native-window bridge when a native tab window closes.
- Keep a meaningful logical window title for accessibility and system menus.
- Preserve the existing pane canvas, composer drawer, right inspector, status bar, command palette, and window material background.
- Verify the one-tab and multi-tab visual states in a running app.

### Out Of Scope

- Replacing `WorkspaceTabStore` with `NSWindowTabGroup`.
- Persisting native tab groups.
- Restoring native tabs after restart.
- Rewriting `workspace_tab.*` action semantics around AppKit windows.
- Creating durable `WorkspaceTabID <-> NSWindow` ownership or persistence.
- Supporting close-tab, drag-out, merge-all, or tab reordering as product behavior.
- Reworking pane, composer, sidebar, or focus ownership.
- Changing database tables or session restore rules.

## Architecture

### `WindowAppearanceController`

Extend the existing window appearance boundary to own titlebar/tab chrome configuration.

Responsibilities:

- Keep `window.title` set to the logical title.
- Enable native titlebar transparency and full-size content behavior where needed.
- Configure native tabbing mode for the main window.
- Choose whether the title is visibly shown or hidden.
- Avoid scattering AppKit titlebar mutations through SwiftUI views.

### App Shell Content

The app shell should not draw a duplicate top tab row when native titlebar tabs are active.

`AppShellView` should present the main content stack as:

- pane canvas
- composer drawer
- status bar
- right inspector
- command palette overlay

Any existing SwiftUI workspace tab strip can remain in code for later non-native/fallback use, but it should not be the primary visible tab chrome in this mode.

### Native Tab State

For this UI-only phase, native tab presence is allowed to be shallow.

The implementation may create native tab windows from successful `workspace_tab.create` dispatches and may keep an in-memory mapping between `WorkspaceTabID` and `NSWindow` for synchronization. That mapping is an app-shell runtime bridge only. It must be removed when the native window closes and must not be persisted or treated as the durable product tab model.

The durable tab model remains the existing workspace-tab runtime until `panes-layout.01` or a later explicit plan changes it.

## Interaction Rules

### One Tab

The top chrome behaves like a single-document native macOS window:

- centered title visible
- no visible app tab strip
- no duplicate tab labels inside the content

### Multiple Tabs

The top chrome behaves like a native tabbed macOS window:

- native tab bar visible
- centered title hidden
- content starts below the tab chrome

If AppKit tab creation is not yet connected to Ibudo's tab actions, the UI pass may expose only a development path for creating a second native tab during verification. Product-facing tab commands should not be misrepresented as complete native tab behavior.

In the implemented pass, AppKit tab creation is connected to successful `workspace_tab.create` dispatches. Native tab selection must dispatch `workspace_tab.select` for the mapped `WorkspaceTabID`, and programmatic workspace-tab selection may bring the mapped native tab window forward. Native close behavior remains AppKit/window lifecycle behavior only; logical close-tab product semantics are deferred.

## Error Handling

If native tab chrome cannot be configured on a given macOS version:

- keep the logical title intact
- keep the window usable
- fall back to the current app-shell content layout
- record a lifecycle warning through the existing lifecycle recorder if the failure is observable

The fallback must not leave duplicate overlapping titlebars or an unusable drag region.

## Events And Logging

This UI pass should use the app's existing lifecycle logging path.

The existing `AppLifecycleRecording` boundary already records lifecycle events to OSLog. In the running app, `DiagnosticLifecycleRecorder` also converts those lifecycle events into runtime trace spans. `WindowAppearanceController` already depends on `AppLifecycleRecording`, so titlebar-tab chrome setup should stay behind that same boundary.

Expected lifecycle warnings:

- `window_appearance_missing_window` when no `NSWindow` is available
- `window_appearance_tab_chrome_unavailable` when native tab chrome setup cannot be applied
- `window_appearance_tab_chrome_fallback` when the app intentionally falls back to current chrome
- `native_tab_selection_missing_mapping` when native selection is observed for an unmapped window
- `native_tab_selection_missing_window` when app-level selection has no mapped native window
- `native_tab_window_registered` and `native_tab_window_unregistered` around in-memory native-window bridge lifecycle
- `native_tab_selection_observed`, `native_tab_selection_dispatched`, and `native_tab_selection_already_current` around native selection synchronization

This work should not emit workspace-tab lifecycle events directly. `WorkspaceTabLifecycleRecording` is reserved for durable tab create/select/rename/close behavior owned by the workspace-tab runtime. Native selection may still cause the existing `workspace_tab.select` action to dispatch, which records normal workspace-tab lifecycle traces through the existing runtime path.

This work should not emit pane lifecycle events. `PaneLifecycleTraceRecorder` is reserved for pane create, mount, focus, close, and surface-failure behavior.

Activity events are not required for passive chrome setup. They remain appropriate for command dispatch outcomes and user-visible diagnostics.

## Testing And Evidence

### Unit Tests

Add or update focused tests around appearance planning where practical:

- default logical title remains `Ibudo`
- native tab chrome preference is represented in the appearance plan
- tab chrome configuration does not imply storage or workspace-tab persistence changes
- lifecycle warnings are recorded when native tab chrome setup is unavailable or falls back
- native window selection dispatches `workspace_tab.select` for the mapped `WorkspaceTabID`
- native window bridge registrations are removed on unregister and `NSWindow.willCloseNotification`

### Runtime Verification

Use a running app to verify:

- one-tab state shows centered title and no SwiftUI tab strip
- multi-tab state shows native titlebar tabs
- traffic lights are visible and aligned
- content does not overlap titlebar/tab-bar chrome
- command palette, inspector, composer, and status bar remain visible and usable
- runtime trace output contains lifecycle warnings for fallback/error paths when those paths are exercised
- runtime trace output contains `workspace_tab.select` dispatches with `action.source` set to `native_tab_selection` after native tab selection

Runtime observations are required before calling the implementation complete. Screenshot/user acceptance remains the final visual fidelity signal for this UI pass.

## Acceptance Criteria

- The main window uses native macOS titlebar/tab chrome for the top tab presentation.
- With one tab, the centered title is visible and the app-owned tab strip is not visible.
- With more than one tab, the native tab bar is visible and the standalone title is hidden.
- The existing main content regions still render without top overlap.
- No persistence, database, or workspace-tab runtime migration is introduced.
- Native tab selection updates the existing workspace-tab selection through `workspace_tab.select`.
- The in-memory native-window bridge is cleaned up when native tab windows close.
- The spec remains compatible with `app-shell.02` and defers durable tab ownership to later catalog tasks.

## Deferred Decisions

- Whether `WorkspaceTabStore` becomes a native-tab-backed coordinator.
- Whether the current in-memory `WorkspaceTabID <-> NSWindow` bridge becomes a durable ownership model.
- How native tabs participate in session restore.
- How close-tab, close-window, drag-out, merge, and tab reorder should behave.
- Whether Ibudo needs Ghostty-style private `NSTabBar` customization or can rely on public AppKit/SwiftUI window APIs for the first pass.
