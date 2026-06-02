# Ibudo App Shell 03 Design

Date: 2026-06-02

## Purpose

This document defines the design for `app-shell.03: App Module Boundaries`.

The task establishes Ibudo's first source module boundaries after the buildable shell and inert app chrome exist. It should make future terminal, Git, browser, storage, diagnostics, and command-system work depend on explicit contracts instead of view-local or global shell state.

## Decision

Ibudo should create a small initial module split:

```text
IbudoCore
IbudoAppShell
Ibudo
```

`IbudoCore` contains pure product contracts and identifiers. `IbudoAppShell` contains the native SwiftUI/AppKit shell composition. `Ibudo` remains the executable target that wires the app lifecycle.

Storage, command system, services, diagnostics, pane runtime, and bundled web assets should be documented as future module boundaries in this task, but they should not become empty targets yet. A target should exist when it has real code, tests, and dependency pressure to justify independent compilation.

## Reference Contracts

This design cites:

- `2026-06-02-ibudo-native-architecture-contract-design.md` for native ownership of shell, panes, commands, storage, diagnostics, and authoritative product state.
- `2026-06-02-ibudo-pane-and-context-contract-design.md` for workspace, workspace tab, pane content, focus, panel retargeting, and restore identity.
- `2026-06-02-ibudo-storage-and-restore-contract-design.md` for the rule that UI never writes SQLite, TOML, JSONC, Keychain, or diagnostics directly.
- `2026-06-02-ibudo-app-shell-02-design.md` for the current shell chrome units and the exclusion of product state.
- `docs/architecture-decisions/05-command-and-action-registry.md` for native action registry ownership.
- `docs/architecture-decisions/13-activity-log-and-diagnostics-architecture.md` for activity, diagnostics, and notification separation.
- `docs/architecture-decisions/21-startup-and-app-bootstrap-flow.md` for bootstrap coordinator boundaries.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Documentation-only boundaries | Rejected | It would not satisfy the catalog evidence that initial targets compile independently where practical. |
| Broad target split for every future subsystem | Rejected | Empty targets create churn and pretend architecture before code exists. |
| Small target split with documented future boundaries | Selected | It proves the core app/shell dependency direction now while keeping future subsystem targets demand-driven. |

## Initial Targets

| Target | Responsibility | May depend on | Must not depend on |
| --- | --- | --- | --- |
| `IbudoCore` | Pure contracts, identifiers, descriptors, action request shapes, pane/context enums, diagnostic value shapes. | Foundation and other platform-neutral Apple frameworks when needed. | SwiftUI, AppKit, SQLite/GRDB, WKWebView, libghostty, shell commands, file system side effects. |
| `IbudoAppShell` | Native shell views, AppKit window boundary, static chrome style, theme, shell descriptors, lifecycle display integration. | `IbudoCore`, SwiftUI, AppKit. | Storage implementations, command dispatch execution, terminal runtime, Git services, browser runtime, diagnostics persistence. |
| `Ibudo` | App executable, app delegate, scene setup, dependency assembly, launch wiring. | `IbudoCore`, `IbudoAppShell`, AppKit, SwiftUI. | Direct product-state mutation from views or bypassing service/store boundaries. |

`IbudoTests` may test all three targets. If Xcode target mechanics require separate test bundles later, that split belongs to the implementation plan.

## Core Contracts

`IbudoCore` should start with neutral types that downstream surfaces can share:

| Area | Initial contract examples |
| --- | --- |
| Identity | `WorkspaceID`, `WorkspaceTabID`, `PaneSlotID`, `PaneContentID`, `ActionID`. |
| Pane model | `PaneKind`, `PanelModeID`, `PanelContextStrategy`, terminal-like classification. |
| Shell descriptors | Region and mode descriptors that are pure and testable. |
| Action boundary | `ActionRequest`, action context value shells, action mutation flags. |
| Diagnostics boundary | Diagnostic domain, severity, recoverability, activity category value shells. |
| Module map | Static description of intended module boundaries and dependency rules. |

These types should not include persistence, runtime handles, SQL records, concrete services, AppKit views, SwiftUI views, or renderer bridges.

## App Shell Boundary

`IbudoAppShell` owns the current app chrome:

- `MainWindowView`
- `AppShellView`
- region views
- shell style values
- theme values
- window accessor
- window appearance controller
- lifecycle logger if it remains shell-level

The shell may render controls and inert states. It does not own command execution, storage writes, pane runtime lifecycle, Git refreshes, browser navigation authority, or diagnostics persistence.

Visible controls should dispatch typed action requests once the command system exists. Until then, shell controls may stay inert or use local preview state only.

## Future Module Boundaries

These boundaries should be documented in `app-shell.03` and promoted to targets only when downstream work adds real implementation.

| Future module | Responsibility | First likely task |
| --- | --- | --- |
| `IbudoCommands` | Action registry, availability, dispatch, confirmations, command palette sources. | `command-system.01` |
| `IbudoStorage` | GRDB stores, migrations, session restore tables, config/keymap loading boundaries. | `storage-restore.01` |
| `IbudoDiagnostics` | Activity events, diagnostics events, redaction, export summaries, startup warnings. | `activity-diagnostics.01` |
| `IbudoPaneRuntime` | Workspace tabs, Bonsplit adapter, pane slots, pane content lifecycle, focus state. | `panes-layout.01` |
| `IbudoTerminalRuntime` | libghostty/Ghostty adapter, PTY lifecycle, cwd/title metadata, terminal surface registry. | `terminal.01` |
| `IbudoServices` | Git, GitHub, SSH, file tree, port scanning, watcher, and async service coordination. | First service-specific task |
| `IbudoBrowserRuntime` | WKWebView browser pane profiles, URL ownership, navigation policy. | `browser.01` |
| `IbudoWebAssets` | Bundled renderer resources, manifest, typed native bridge definitions. | `git-changes.04` or browser renderer work |

Future modules may depend on `IbudoCore`. They should not depend on `IbudoAppShell` unless they are UI-specific adapters. Domain services and stores must stay below views.

## Dependency Rules

Allowed direction:

```text
Ibudo
  -> IbudoAppShell
  -> IbudoCore

Future UI adapters
  -> IbudoCore
  -> relevant future domain modules

Future domain modules
  -> IbudoCore

Future app composition
  -> future domain modules
  -> IbudoAppShell
  -> IbudoCore
```

Disallowed direction:

```text
IbudoCore -> IbudoAppShell
IbudoCore -> Ibudo
Domain stores/services -> SwiftUI shell views
Embedded renderers -> storage or command authority
Views -> SQLite, TOML, JSONC, Keychain, git, gh, ssh, or helper execution directly
```

Cross-cutting state must enter views through typed models, descriptors, bindings, or action requests. Views may present state; they must not become the owner of app-wide state.

## Source Layout

The implementation should use source folders that match target ownership:

```text
IbudoCore/
  Identity/
  PaneContext/
  Actions/
  Diagnostics/
  ModuleBoundaries/

IbudoAppShell/
  AppChrome/
  Theme/
  Windowing/
  Lifecycle/

Ibudo/
  IbudoApp.swift
  AppDelegate.swift

IbudoTests/
  Core/
  AppShell/
  App/
```

Exact filenames can follow the current code where names are already clear. The important evidence is target membership and dependency direction, not folder ceremony.

## Migration From Current Source

Current shell files already have a useful informal split:

| Current file area | New home |
| --- | --- |
| Pure shell descriptors and sidebar mode values | `IbudoCore` if platform-neutral, otherwise `IbudoAppShell` with pure tests. |
| `AppShellView`, region views, style, theme | `IbudoAppShell`. |
| `MainWindowView`, window accessor, appearance controller | `IbudoAppShell`. |
| `IbudoApp`, `AppDelegate` | `Ibudo`. |
| Lifecycle logger | `IbudoAppShell` unless startup diagnostics promote it later. |

If a descriptor needs `CoreGraphics.CGFloat`, it may stay in `IbudoAppShell` or move to `IbudoCore` only if the implementation keeps the dependency acceptable. The implementation plan should prefer simple target correctness over forcing every pure value into core.

## Testing

Tests should prove the boundary, not just the behavior:

| Area | Coverage |
| --- | --- |
| Target compilation | `IbudoCore`, `IbudoAppShell`, and `Ibudo` compile through the scheme. |
| Core purity | Core tests instantiate identity, pane, action, diagnostics, and module-boundary values without SwiftUI/AppKit. |
| Shell dependency | App shell tests use `IbudoCore` values but do not reach storage, terminal, Git, browser, or diagnostics persistence. |
| Module map | Static module-boundary descriptors list current and future modules with allowed dependencies. |
| Existing behavior | Existing app-shell.01 and app-shell.02 tests continue to pass. |

Runtime evidence should still include a launched native window, because target splitting can break bundle setup even when unit tests pass.

## Completion Evidence

`app-shell.03` is complete when:

```text
Module boundaries are documented in the repo.
IbudoCore, IbudoAppShell, and Ibudo compile through the app scheme.
Core contract tests pass without SwiftUI/AppKit dependencies.
Existing shell tests continue to pass.
Future subsystem boundaries are documented without creating empty targets.
No product surface owns cross-cutting state directly.
```

Implementation notes should record:

- test command and result
- build command and result
- launch observation
- target/module list after the split
- confirmation that no empty subsystem targets were created

## Exclusions

Excluded from `app-shell.03`:

- Bonsplit integration
- real workspace tab runtime
- terminal, SSH, browser, Git, file preview, or Changes runtime
- SQLite/GRDB stores and migrations
- TOML and JSONC loading
- command palette UI
- action dispatch execution
- Activity Log persistence
- bundled web renderer implementation
- app packaging changes
- broad refactors unrelated to target membership and dependency direction

## Relationship To Adjacent Tasks

This task unblocks:

- `terminal.01`, which can depend on `IbudoCore` contracts without importing shell views.
- `git-changes.01`, which can define repo context and panel contracts below view code.
- `browser.01`, which can define WKWebView pane ownership without becoming shell state.
- `activity-diagnostics.01`, which can promote diagnostics value shells into durable activity and diagnostics stores.

The next implementation plan should keep the change reversible: move current files into the initial targets, add minimal pure contracts, update target membership, and verify behavior before adding any new subsystem logic.
