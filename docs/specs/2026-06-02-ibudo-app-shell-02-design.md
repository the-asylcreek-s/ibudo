# Ibudo App Shell 02 Design

Date: 2026-06-02

## Purpose

This document defines the design for `app-shell.02: Main Window And App Chrome`.

The task replaces the buildable skeleton card with Ibudo's first real native app chrome. It establishes the main window regions for workspaces, tabs, pane area, sidebars, composer, and status without adding real workspace state, pane runtime, storage, restore, command routing, or panel retargeting.

Current status note: later app-shell work keeps the workspace-aware architecture but hides workspace creation/management controls behind one predefined workspace. Native macOS titlebar tabs are now the primary visible tab chrome; the earlier left workspace sidebar and breadcrumb/header are no longer current UI guidance.

## Decision

Ibudo should implement `app-shell.02` as polished inert product chrome with explicit empty and unavailable states.

This is stronger than a structural wireframe because `app-shell.02` has high UX risk. The shell needs realistic region density, labels, controls, and desktop spacing to prove the base layout can hold the product shape without overlap.

This is narrower than a prototype state model because state ownership belongs to later tasks. The chrome should feel like Ibudo, but it must not invent fake persisted workspaces, fake pane content, or placeholder global product state.

## Reference Contracts

This design cites:

- `2026-06-02-ibudo-product-boundary-contract-design.md` for the local-first desktop cockpit boundary and approved pane and panel types.
- `2026-06-02-ibudo-native-architecture-contract-design.md` for native Swift/AppKit/SwiftUI shell ownership.
- `2026-06-02-ibudo-pane-and-context-contract-design.md` for the hierarchy of workspaces, workspace tabs, pane contents, sidebars, composer, and focus state.
- `2026-06-02-ibudo-app-shell-01-design.md` for the existing SwiftUI app lifecycle, AppKit window boundary, static theme, and lifecycle logging.
- `docs/architecture-decisions/14-app-shell-and-navigation-architecture.md` for the main window region map.
- `docs/architecture-decisions/16-right-sidebar-panel-architecture.md` for right-sidebar modes and status-bar toggles.
- `docs/architecture-decisions/17-composer-and-bottom-drawer-architecture.md` for composer drawer placement and empty target behavior.

## Architecture

`MainWindowView` should stop rendering the skeleton card and become the native root for real shell composition.

Initial units from the original implementation pass:

| Unit | Responsibility |
| --- | --- |
| `MainWindowView` | Owns window background, window accessor, and top-level shell mount. |
| `AppShellView` | Lays out all app-owned chrome regions. |
| `WorkspaceSidebarView` | Superseded left workspace navigation surface from the original inert shell pass. |
| `ContextHeaderView` | Superseded top breadcrumb region from the original inert shell pass. |
| `WorkspaceTabStripView` | Superseded app-owned tab strip from the original inert shell pass. |
| `PaneCanvasView` | Central pane canvas with an explicit pane-runtime-pending state. |
| `RightSidebarView` | Right-sidebar mode shell and selected-mode unavailable state. |
| `ComposerDrawerView` | Bottom composer drawer with no valid terminal target. |
| `StatusBarView` | Focused-surface status and compact right-sidebar mode toggles. |
| `ShellRegionDescriptor` | Pure values for tests to verify region identity and ordering. |
| `RightSidebarModeDescriptor` | Pure values for mode IDs, labels, default mode, and width bounds. |
| `ComposerEmptyState` | Pure value for target availability and disabled send state. |

The implementation should keep region components small and self-documenting. It should not introduce comments to explain view intent; names and structure should carry that meaning.

## Main Window Layout

The native window should render these regions:

```text
┌──────────────┬──────────────────────────────────────────────┬──────────────────┐
│ Workspaces   │ Workspace > Tab                              │ Right Sidebar    │
│              ├──────────────────────────────────────────────┤                  │
│              │ Workspace tabs                               │ Files / Git /    │
│              ├──────────────────────────────────────────────┤ Snippets / Ports │
│              │ Pane canvas                                  │ Activity / SSH   │
│              │                                              │                  │
│              ├──────────────────────────────────────────────┤                  │
│              │ Composer drawer                              │                  │
│              ├──────────────────────────────────────────────┤                  │
│              │ Status bar + right-sidebar mode toggles      │                  │
└──────────────┴──────────────────────────────────────────────┴──────────────────┘
```

The header breadcrumb should render only context that exists at this task boundary. A minimal breadcrumb such as `Workspace > Tab` is valid because no terminal cwd, remote cwd, or branch context exists yet.

The pane area should be central and visually dominant. It should communicate that Bonsplit and pane runtime are pending, not absent from the product.

## Behavior

The app should still open consistently to one native macOS window through the existing `IbudoApp`, `WindowAccessor`, and `WindowAppearanceController` path.

Initial visible behavior:

| Region | Behavior |
| --- | --- |
| Left sidebar | Historical: showed workspace navigation chrome without persisted workspace data. Current UI hides workspace controls. |
| Header | Historical: showed a minimal breadcrumb without cwd or branch segments. Current UI has no visible breadcrumb/header. |
| Tab strip | Historical: showed one inert current-tab region without tab operations. Current UI uses native titlebar tabs. |
| Pane canvas | Shows an explicit pending state for pane runtime and layout engine work. |
| Right sidebar | Shows stable modes and one selected mode with context unavailable. |
| Composer drawer | Shows compact composer chrome with target unavailable and send disabled. |
| Status bar | Shows shell-ready status and compact right-sidebar mode toggles. |

The default right-sidebar mode should be Files unless implementation evidence shows Git better exercises the layout. Files is the conservative default because the pane/context contract defines Files as a cwd-following panel, and the empty state `No terminal context` is easy to evaluate.

No right-sidebar toggle needs to mutate durable state in this task. If local ephemeral selection is added to preview the selected mode, it must remain view-local and must not become a product model.

## Empty And Unavailable States

Empty states should be explicit and truthful:

| Surface | State |
| --- | --- |
| Pane canvas | Pane runtime pending. |
| Files mode | No terminal context. |
| Git mode | No repo context. |
| Snippets mode | Snippets storage pending. |
| Ports mode | Port detection pending. |
| Activity mode | Diagnostics store pending. |
| SSH mode | SSH profile loading pending. |
| Composer | No terminal target; send disabled. |

These states should not include fake file paths, fake repo names, fake branches, fake terminal panes, fake activity rows, or fake snippets.

## Layout Constraints

The shell is a desktop macOS layout. It should prove normal desktop sizes, not phone-sized responsiveness.

Expected constraints:

| Region | Constraint |
| --- | --- |
| Window | Keep a practical minimum size. |
| Left sidebar | Stable narrow navigation width. |
| Header | Fixed-height compact breadcrumb band. |
| Tab strip | Fixed-height compact tab band. |
| Pane canvas | Flexible primary area. |
| Right sidebar | Stable width with min and max bounds. |
| Composer drawer | Compact fixed height for this task. |
| Status bar | Fixed-height dense status band. |

Text must fit inside its region at normal desktop widths. Region dimensions should prevent hover or selected states from changing layout size.

## AppKit And Theme Boundaries

`app-shell.02` should preserve the existing AppKit window boundary:

- lifecycle logging remains observable
- window close/reopen behavior remains unchanged
- titlebar and transparent window policy remain centralized in `WindowAppearanceController`
- shell views do not directly mutate `NSWindow`

The existing Gruvbox/Maple Mono baseline remains the visual foundation. This task may add shell-specific color, spacing, and typography tokens if they are static and theme-owned. It should not add a theme picker, config loading, or persistence.

## Exclusions

Excluded from `app-shell.02`:

- Bonsplit integration
- real workspace models
- real workspace tab models
- terminal or SSH runtime
- browser, file preview, Changes, or captured panel panes
- storage, SQLite, migrations, restore, or session state
- command/action registry
- keymaps
- real sidebar panel data
- right-sidebar retargeting
- composer paste/send behavior
- Activity Log persistence or diagnostics UI
- settings
- legacy private compositor blur

## Testing

Tests should focus on stable pure values and existing lifecycle/window behavior:

| Area | Coverage |
| --- | --- |
| Shell regions | Region IDs and order match the app shell architecture. |
| Right-sidebar modes | Stable IDs, labels, default mode, width bounds, and context strategies. |
| Composer empty state | No target disables send and exposes a clear unavailable label. |
| Window appearance | Existing default appearance plan remains valid. |
| Lifecycle logging | Existing launch, close, and terminate events remain stable. |
| Theme | Existing Gruvbox/Maple Mono tokens remain stable. |

Runtime evidence should come from building, testing, and launching the actual app.

## Completion Evidence

`app-shell.02` is complete when:

```text
Main window opens consistently.
Window frame and app lifecycle events remain observable.
Base regions for workspaces, tabs, pane area, right sidebar, composer, and status bar render without content overlap at normal desktop sizes.
Empty and unavailable states are truthful and do not invent fake product state.
Tests cover shell region descriptors, right-sidebar mode descriptors, composer empty target state, and preserved app-shell.01 behavior.
```

Implementation notes should record:

- test command and result
- build command and result
- launch observation
- lifecycle/window log evidence
- screenshot or direct visual observation that regions do not overlap at desktop sizes

## Relationship To Adjacent Tasks

This task unblocks:

- `panes-layout.01`, which can replace the inert pane canvas with Bonsplit-owned split mechanics and Ibudo-owned pane content identity.
- `command-system.02`, which can bind app chrome affordances to stable actions.
- `settings-keymaps.02`, which can later expose settings and keymap-driven shell behavior.

This task should not absorb `app-shell.03`. Source files may be split enough to keep app-shell.02 maintainable, but formal module boundaries are owned by the next app-shell task.
