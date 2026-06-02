# Ibudo App Shell 01 Design

Date: 2026-06-02

## Purpose

This document defines the design for `app-shell.01: Buildable macOS App Skeleton`.

The task creates Ibudo's first buildable native macOS app shell. It proves the app can build, launch one native window, and record lifecycle events without introducing fake product state for later surfaces.

## Decision

Ibudo should start as a hybrid native macOS foundation:

- Xcode macOS app target for the real `.app`, launch behavior, signing settings, assets, and runtime verification.
- Xcode test target for early lifecycle and window policy tests.
- SwiftUI `@main App` for scene and root view composition.
- `@NSApplicationDelegateAdaptor` for AppKit lifecycle hooks.
- A narrow AppKit window boundary for `NSWindow` configuration and future opacity/blur behavior.
- macOS 26 deployment target so the first shell can use Liquid Glass-era window and material behavior directly.
- A static day-one visual baseline using the Gruvbox dark colors and Maple Mono font from the accepted reference image.

This matches the local reference pattern: Macterm, Muxy, and cmux all use SwiftUI for app/view composition while relying on AppKit for window authority.

## Reference Evidence

Macterm uses SwiftUI app lifecycle and an AppKit delegate, but handles window opacity and blur in an AppKit `WindowAppearance` layer. Macterm also overrides Ghostty background opacity and blur so terminal translucency is composited at the window level instead of double-painted by the renderer.

Muxy uses SwiftUI `WindowGroup` and a SwiftUI-to-AppKit window configurator to apply hidden titlebar behavior, full-size content, clear backgrounds, traffic-light handling, and close behavior.

cmux uses SwiftUI app lifecycle with `@NSApplicationDelegateAdaptor`, but routes backdrop, glass, and transparent-window behavior through AppKit window controllers and value-based window appearance plans.

The conclusion is that Ibudo should not become AppKit-first just to support blur. It should be SwiftUI-first for composition, with an explicit AppKit window layer for behavior SwiftUI cannot own cleanly.

## Architecture

The initial app should contain these units:

| Unit | Responsibility |
| --- | --- |
| `IbudoApp` | SwiftUI app entry point, main scene, default size, delegate installation. |
| `AppDelegate` | Launch, close, reopen, termination, and lifecycle logging hooks. |
| `MainWindowView` | Minimal native root view proving the app shell renders. |
| `WindowAccessor` | SwiftUI/AppKit bridge that captures the real `NSWindow`. |
| `WindowAppearanceController` | Applies shell-level window policy through AppKit. |
| `WindowAppearancePlan` | Pure value describing default window policy for tests. |
| `IbudoTheme` | Static Gruvbox/Maple Mono visual baseline for day one. |
| `AppLifecycleLogger` | Protocol-backed lifecycle event recorder. |
| `IbudoTests` | Focused tests for lifecycle logging and window policy. |

The first window should be intentionally minimal. It may identify Ibudo and show that this is the buildable skeleton using the accepted theme/font baseline, but it must not create app chrome, fake workspaces, panes, terminals, storage, command registries, or restore state.

## Theme And Font Baseline

`app-shell.01` should include a static theme baseline so the first native window already feels like Ibudo:

| Token | Value |
| --- | --- |
| Theme name | Gruvbox |
| Accent | `#458588` |
| Background | `#282828` |
| Foreground | `#EBDBB2` |
| UI font | Maple Mono |
| Code font | Maple Mono |
| Translucent sidebar default | Enabled |
| Contrast reference | `60` |

This is not a settings system. There is no import, copy theme, theme picker, or live customization in `app-shell.01`. The theme is a static design token source that later settings work can replace or persist.

If Maple Mono is not installed on the machine running the app, the shell should fall back to the system monospaced font without failing launch.

## Window Appearance Policy

`WindowAppearanceController` should exist from day one because opacity and blur are known product requirements.

For `app-shell.01`, it should only apply public, low-risk setup:

- meaningful window title
- default size
- Liquid Glass-ready material or clear-background setup where needed
- lifecycle-safe `NSWindow` access
- no private compositor calls

The design allows a later isolated `CompositorBlurAdapter` for terminal-grade background blur. Private CGS/compositor blur is allowed by architecture because local terminal references use that level of window control, but `app-shell.01` does not implement it.

Public Liquid Glass or AppKit material usage is allowed in `app-shell.01`. Any custom glass behavior should stay inside `WindowAppearanceController` or theme-backed root surfaces, not spread through unrelated view code.

Fullscreen behavior should be treated as a future rule: terminal/window transparency may need to be disabled in native fullscreen to avoid system grey backgrounds and widget bleed-through. The skeleton only preserves the extension point.

## Data Flow

Launch flow:

1. `IbudoApp` creates the main SwiftUI scene.
2. `AppDelegate.applicationDidFinishLaunching` records startup.
3. `MainWindowView` mounts.
4. `WindowAccessor` captures the hosting `NSWindow`.
5. `WindowAppearanceController` applies the default `WindowAppearancePlan`.
6. Lifecycle logs provide observable evidence that the shell launched.

Close flow:

1. Window close notification or delegate wiring records close.
2. The app does not create replacement product state automatically.
3. `applicationWillTerminate` records termination when the app exits.

No persistent state is read or written in this task.

## Error Handling

The skeleton should stay usable even when window customization cannot run.

- If `WindowAccessor` cannot find a window immediately, retry on the next main-queue turn.
- If appearance setup receives no window, record a warning and leave the window open.
- Lifecycle logging must not crash the app.
- No blocking modals are introduced.
- Recovery, diagnostics UI, and startup warning surfaces are deferred to later tasks.

## Testing

The initial test target should cover the cheapest reliable behaviors:

- lifecycle logger records launch, close, and terminate events in order
- default window appearance plan is public-safe and opaque by default
- theme tokens match the accepted Gruvbox/Maple Mono baseline
- future blur support is represented as an isolated policy boundary, not hardwired into SwiftUI views
- app delegate close/reopen decisions do not require product state

Runtime evidence should come from building and launching the real app, not from code inspection alone.

## Completion Evidence

`app-shell.01` is complete when:

```text
xcodebuild builds the app from a clean checkout.
The test target passes.
The built app launches to one native window.
Startup and close lifecycle events are logged.
No product surface depends on placeholder global state.
```

Implementation notes should record the build command, test command, launch observation, and log evidence used to satisfy the task.

## Scope

Included:

- Xcode macOS app skeleton
- one app target
- one test target
- SwiftUI app lifecycle
- AppKit delegate bridge
- AppKit window appearance boundary
- one native main window
- static Gruvbox/Maple Mono visual baseline
- Liquid Glass-ready window/material boundary
- lifecycle logging
- focused tests

Excluded:

- real app chrome layout
- workspaces, tabs, panes, and Bonsplit integration
- terminal or libghostty integration
- storage, SQLite, migrations, and restore
- command/action registry
- settings and keymaps
- actual opacity and blur controls
- private CGS/compositor blur implementation
- Activity Log or diagnostics UI

## Relationship To Adjacent Tasks

This task unblocks:

- `app-shell.02`, which adds main window regions and product chrome
- `storage-restore.01`, which adds SQLite and migration handling
- `command-system.01`, which adds the stable action registry

`app-shell.01` should not absorb those responsibilities. Its purpose is to establish a buildable native shell with a clean lifecycle and window boundary.
