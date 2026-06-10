# Ibudo Panes Layout 01 Design

Date: 2026-06-05

## Purpose

This document defines the design for `panes-layout.01: Workspace Tab Model`.

The task replaces the inert single workspace-tab shell context with a real in-memory workspace tab model. A workspace tab becomes the owner of tab identity, tab title, placeholder layout state, pane content records, composer draft state, right-sidebar state, and focus state.

No open product questions remain after reviewing the docs and local references.

## Reference Contracts

This design cites:

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `panes-layout.01` purpose, dependencies, exit criteria, and downstream tasks.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md` for the app state hierarchy, focus rules, terminal-like context, capture rules, and creation/inheritance rules.
- `docs/specs/2026-06-02-ibudo-product-boundary-contract-design.md` for approved pane and panel types, restore limits, and non-goals.
- `docs/specs/2026-06-02-ibudo-app-shell-02-design.md` and completion evidence for the existing inert app chrome.
- `docs/specs/2026-06-02-ibudo-app-shell-03-design.md` for `IbudoCore`, `IbudoAppShell`, `Ibudo`, and the future `IbudoPaneRuntime` boundary.
- `docs/architecture-decisions/01-app-state-and-pane-model.md` for workspace, workspace tab, pane, panel, composer, and focus ownership.
- `docs/architecture-decisions/02-bonsplit-integration.md` for the rule that Bonsplit owns geometry while Ibudo owns product identity.
- `docs/architecture-decisions/03-persistence-and-restore-model.md` for session state that will persist later and session-only composer draft behavior.
- `docs/architecture-decisions/04-pane-content-lifecycle.md` for separating pane records from runtime handles.
- `docs/architecture-decisions/14-app-shell-and-navigation-architecture.md` for main-window regions and breadcrumb responsibilities.
- `docs/architecture-decisions/15-workspace-tab-and-pane-operations-architecture.md` for tab, pane, focus, close, and persistence rules.
- `docs/architecture-decisions/16-right-sidebar-panel-architecture.md` for per-tab right-sidebar state.
- `docs/architecture-decisions/17-composer-and-bottom-drawer-architecture.md` for per-tab composer draft and target rules.
- `docs/architecture-decisions/18-pane-identity-titles-indexes-and-terminal-metadata.md` for stable IDs, display indexes, title overrides, and action context handles.
- `docs/architecture-decisions/05-command-and-action-registry.md` and command-system specs for `ActionContextSnapshot` integration.
- `docs/specs/2026-06-05-ibudo-activity-diagnostics-02-design.md` for pane lifecycle trace recorder boundaries.

Local references reviewed:

- Muxy: worktree-owned split trees, separate reducers for tab, split, and focus operations, and persisted tab metadata independent of runtime terminal state.
- cmux: one Bonsplit controller per workspace-like surface, pruned restore snapshots, focus-history invalidation when panes/tabs close, and batched close confirmation lessons.
- Macterm: stable pane UUIDs, recency-based focus restoration, zoom as session-only state, and focused-pane tests.
- Zed: compact pane/worktree context in chrome, project/worktree distinction, panel layout switching, and trust/context surfaces.
- Warp: flat pane-layout configs with stable user-authored pane IDs, root-first layout validation, and one focused pane invariant.
- T3Code: explicit package boundaries and contract-first state projection, with shared contracts separate from runtime implementation.

## Decision

Implement `panes-layout.01` as a narrow in-memory workspace tab runtime in a new `IbudoPaneRuntime` target.

The first model should support workspace tabs that can be created, selected, renamed, and closed. Each tab owns independent state for placeholder layout, pane content records, composer draft, sidebar state, and focus. The app shell should render real tab titles and selection state instead of hard-coded inert chrome, and command routing should receive the selected tab's real `WorkspaceTabContext`.

User-facing workspace-tab mutations must enter through the completed command-system path. Shell controls, command palette rows, menus, shortcuts, and future CLI control should all use the same registered action IDs instead of mutating tab state directly.

Bonsplit integration, nested split geometry, pane operations, terminal/browser/file/changes runtime handles, SQLite session snapshots, restore, command bindings for pane operations, and close confirmations stay out of this task.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| In-memory `IbudoPaneRuntime` tab model with shell binding | Selected | Satisfies the catalog evidence, replaces fake shell context, and creates the owner that later Bonsplit/storage tasks can extend. |
| Add Bonsplit now with one controller per tab | Rejected | Crosses into `panes-layout.02`; it would mix tab ownership with split tree mechanics before the workspace tab model is testable. |
| Store workspace tabs in SQLite now | Rejected | Crosses into `storage-restore.02`; this task should define runtime ownership without adding restore behavior. |

## Module Boundary

| Target | Responsibility |
| --- | --- |
| `IbudoCore` | Stable identifiers and neutral contracts already shared by commands, storage, diagnostics, and shell. |
| `IbudoCommands` | Stable action descriptors for workspace-tab create, select, rename, and close, plus dispatcher metadata and payload validation. |
| `IbudoPaneRuntime` | In-memory workspace tab records, tab collection state, title/index allocation, focus/sidebar/composer state values, pure tab operations, and action context derivation. |
| `IbudoAppShell` | Rendering selected-tab context projection and unavailable pane canvas from runtime state. Current visible tab chrome is native titlebar tabs; breadcrumb/header chrome is hidden. Composer/right-sidebar/status rendering remains on default/static behavior in this task. |
| `Ibudo` | Runtime assembly, action handlers that call the workspace tab store, and injection of selected-tab context into the app shell and command route context provider. |

`IbudoPaneRuntime` may depend on `IbudoCore`, Foundation, and `IbudoDiagnostics` only if trace recorder injection is needed. It must not depend on SwiftUI, AppKit, Bonsplit, GRDB, WebKit, libghostty, shell commands, storage implementations, or `IbudoCommands`.

## State Model

`WorkspaceTabStore` is the main runtime object.

```text
WorkspaceTabStore
  tabs: [WorkspaceTabRecord]
  selectedTabID: WorkspaceTabID
  tabIndexAllocator
```

`WorkspaceTabRecord` owns:

```text
id
displayIndex
userTitleOverride
fallbackTitle
layoutState
paneContents
composerState
sidebarState
focusState
createdAt
updatedAt
```

Initial nested state:

| State | Day-one shape |
| --- | --- |
| `WorkspaceTabLayoutState` | Placeholder layout identity plus one pending pane slot, not a Bonsplit tree. |
| `PaneContentRecord` | Stable pane content ID, display index, kind, title fallback, optional title override, and no runtime handle. |
| `ComposerTabState` | Empty draft, compact drawer state, no valid target. |
| `RightSidebarTabState` | Active mode, visible/collapsed state, and per-mode width values. |
| `WorkspaceTabFocusState` | Focused pane content ID, last focused terminal-like pane ID, and focus history. Day one may contain no valid pane focus because real pane runtime is pending. |

The initial selected workspace tab should start with one placeholder `terminal` pane content record so tab, focus, and action-context paths can be exercised without launching a shell. The visible pane canvas must still say pane runtime is pending; the placeholder record is product state, not a fake running terminal.

## Tab Identity And Titles

Workspace tab IDs are stable programmatic identity.

Workspace tab display indexes are session metadata:

- created tabs receive the next unused index
- reordering is out of scope
- closing a tab retires its index for the running session
- app restart compaction is deferred to restore work

Title priority:

| Priority | Source |
| --- | --- |
| 1 | User title override |
| 2 | Focused pane effective title |
| 3 | `Tab <index>` fallback |

`panes-layout.01` implements rename and clear-title behavior in the model if useful, but only rename is required by catalog evidence. Program-set pane title updates wait for terminal metadata tasks.

## Behavior

Initial app launch creates one workspace tab and selects it.

All user-facing operations below are exposed as registered actions. The shell may also call the store in tests, but production UI affordances should dispatch `ActionRequest` values through `ActionDispatcher`.

| Action ID | Payload | Rule |
| --- | --- | --- |
| `workspace_tab.create` | none | Creates and selects a new workspace tab. |
| `workspace_tab.select` | `workspace_tab_id` | Selects an existing workspace tab. |
| `workspace_tab.rename` | `workspace_tab_id`, `title` | Sets a non-empty title override. |
| `workspace_tab.close` | `workspace_tab_id` | Closes an existing workspace tab unless it is the last tab. |

Tab operations:

| Operation | Rule |
| --- | --- |
| Create tab | Creates a new tab after the current tab, selects it, allocates stable ID and display index, and initializes independent layout, composer, sidebar, and focus state. |
| Select tab | Updates `selectedTabID`; restores that tab's state into shell rendering and action context. |
| Rename tab | Sets or replaces `userTitleOverride`; empty trimmed titles are rejected by the model. |
| Close tab | Removes the tab if more than one tab exists, then selects the nearest surviving tab by previous order. |
| Close last tab | Rejected in this task; app/window close policy remains separate. |

Per-tab independence evidence:

- changing active right-sidebar mode in one tab does not affect another tab
- each tab keeps its own composer state
- each tab keeps its own focus state
- selecting a tab updates `ActionContextSnapshot.workspaceTab`
- pane canvas remains explicit about pending pane runtime

## Shell Integration

`AppShellView` should receive a workspace tab store or an observable shell model derived from it.

Current status note: later app-shell work keeps workspace-tab runtime ownership but uses native macOS titlebar tabs for visible tab chrome and hides workspace creation/management controls behind one predefined workspace.

Visible changes:

- workspace sidebar remains hidden while workspace management controls are deferred
- no app-owned context breadcrumb/header is visible in the primary chrome path
- native titlebar tabs render real tabs in the primary chrome path
- create/select/rename/close controls can be plain shell affordances until command bindings arrive
- pane canvas keeps the truthful `Pane runtime pending` state
- composer drawer and right sidebar remain on static/default render paths for now
- status bar stays on the default/static path and does not reflect selected-tab right-sidebar mode live

The existing hard-coded `AppShellRouteContextProvider.currentActionContext` closure should derive its workspace tab context from `WorkspaceTabStore`. Focused pane and terminal-like context can remain nil until `panes-layout.03` and terminal runtime tasks provide real focused surfaces.

## Command And Menu Integration

`panes-layout.01` should register workspace-tab action descriptors in `IbudoCommands` and bind their handlers during runtime assembly.

Descriptor rules:

| Action | Context | Side effects | Availability |
| --- | --- | --- | --- |
| `workspace_tab.create` | `Workspace` | `mutatesSession` | Available when workspace tab runtime is installed. |
| `workspace_tab.select` | `WorkspaceTab` | none | Available when payload references an existing tab. |
| `workspace_tab.rename` | `WorkspaceTab` | `mutatesSession` | Available when payload references an existing tab and title is non-empty. |
| `workspace_tab.close` | `WorkspaceTab` | `mutatesSession` | Available when payload references an existing tab and more than one tab exists. |

Action handlers should translate `WorkspaceTabStore` mutation results into `ActionDispatchResult` values with stable diagnostic codes. They should not write SQLite, manipulate Bonsplit, create terminal runtimes, or bypass dispatcher confirmation policy.

Initial shell controls should dispatch these actions. Full menu placement, default shortcuts, palette child flows, and text-input flows can stay minimal if existing command-system surfaces do not yet support the required payload entry cleanly. The action IDs and dispatch path still need to exist so later menus, keymaps, command palette sources, and CLI control do not invent separate mutation paths.

## Diagnostics

The tab model should emit lightweight lifecycle traces when a recorder is available:

| Event | Span |
| --- | --- |
| Create workspace tab | `workspace_tab.lifecycle.create` |
| Select workspace tab | `workspace_tab.lifecycle.select` |
| Rename workspace tab | `workspace_tab.lifecycle.rename` |
| Close workspace tab | `workspace_tab.lifecycle.close` |

Routine create, select, rename, and close successes are trace-only in this task. Activity Events are reserved for meaningful failures or recovery-relevant outcomes, such as failed action dispatch, invalid payload, close-last-tab rejection from a user action, or future restore/layout recovery. When an Activity Event is recorded, its context should include workspace tab ID and pane context when available, plus trace ID and span ID.

If adding traces makes the initial runtime wiring larger than the tab model itself, keep tracing behind a tiny protocol and cover it with pure tests. Do not introduce diagnostics UI.

## Error Handling

Errors should be model-level results, not thrown view failures.

| Case | Result |
| --- | --- |
| Select missing tab | No state mutation; return not found. |
| Rename missing tab | No state mutation; return not found. |
| Rename with empty title | No state mutation; return validation failure. |
| Close missing tab | No state mutation; return not found. |
| Close last tab | No state mutation; return last-tab rejection. |
| Selected tab becomes unavailable after close | Select nearest surviving tab by previous order. |

The UI should present failures locally and quietly where an affordance was used. Runtime trace records may include diagnostic codes, tab IDs, and action IDs; they must not include large payloads.

## Testing

Unit tests should cover:

- default store creates one selected workspace tab
- create tab allocates stable ID and session display index
- create tab selects the new tab
- select tab restores independent sidebar state
- select tab restores independent composer state
- rename tab sets the title override
- empty rename is rejected
- close non-selected tab preserves selected tab
- close selected tab selects nearest surviving tab
- close last tab is rejected
- tab IDs remain stable while indexes are display metadata
- `ActionContextSnapshot.workspaceTab` reflects the selected tab
- workspace-tab actions are registered in `ActionRegistry`
- workspace-tab action handlers mutate only `WorkspaceTabStore`
- failed workspace-tab action dispatch returns stable diagnostic codes
- workspace-tab mutation traces include tab ID and action/source context where available
- shell descriptors still expose the expected app regions

App-shell tests should cover:

- tab strip renders one default tab from runtime state
- creating a tab updates visible tab count and selected tab label
- selecting a tab updates breadcrumb and sidebar state
- shell tab controls dispatch registered actions rather than mutating state directly
- pane canvas still shows pending runtime instead of fake terminal output
- existing command palette, shortcut routing, storage, diagnostics, and app shell tests continue to pass

Runtime evidence should include:

```text
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
Launched app shows selectable workspace tabs without overlapping existing shell regions.
```

## Completion Evidence

`panes-layout.01` is complete when:

```text
Workspace tabs can be created, selected, renamed, and closed.
Each tab owns independent layout, composer, sidebar, and focus state.
Tab identity remains stable while indexes may change.
The shell no longer uses a hard-coded workspace-tab action context.
Workspace-tab mutations are registered action-backed dispatches.
Workspace-tab mutation traces and relevant failed/blocked Activity Events carry workspace-tab context.
Pane canvas remains truthful that pane runtime is pending.
Tests cover model behavior and shell/action-context integration.
Build, test, and launch evidence are recorded.
```

## Exclusions

Excluded from `panes-layout.01`:

- Bonsplit integration
- nested split creation, resizing, and movement
- real terminal, SSH, browser, file preview, Changes, or captured panel runtime
- pane focus and lifecycle behavior beyond placeholder records
- pane operation command bindings
- storage snapshots, SQLite writes, and restore
- terminal cwd inheritance from live panes
- right-sidebar panel data loading
- composer send behavior
- close confirmations for running processes or unsent drafts
- workspace creation and workspace switching beyond the existing single-window shell
- full menu hierarchy, default shortcuts, and palette text-input flows for every tab action
- drag and drop
- maximized pane state
- UI polish beyond what is needed to prove tab ownership

## Relationship To Adjacent Tasks

This task unblocks:

- `panes-layout.02`, which can replace placeholder layout state with Bonsplit split tree runtime.
- `storage-restore.02`, which can persist workspace tabs, pane records, sidebar state, and layout snapshots.
- `composer.01`, which can attach real per-tab draft and target behavior to the tab model.

This task should not absorb those responsibilities. Its job is to create the first honest owner for workspace tab state and wire the shell to it.
