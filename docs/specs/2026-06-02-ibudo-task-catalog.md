# Ibudo Task Catalog

Date: 2026-06-02

This catalog is dependency ordered. It is not a priority list, release plan, or first-vs-future split.

## Layer 0: Product And Architecture Contracts

### product-contracts.01: Product Boundary Contract

Track: App Shell
Size: M
Technical risk: low
UX risk: medium

Purpose: Define Ibudo's product boundary: local-first desktop cockpit, not an editor, not an agent-first IDE, and not a cloud workspace.

Explicit prerequisites: Existing product brief and architecture docs.

Depends on: none

Exit criteria / evidence:

```text
Product goals and non-goals are documented.
Pane types and panel types are listed.
Scope exclusions are explicit enough to reject unrelated features.
```

Unblocks: app-shell.01, command-system.01, panes-layout.01

Reference notes: Zed clarifies what Ibudo should not become: a full editor. Warp clarifies what Ibudo should not inherit: agent-first and cloud-first scope.

### architecture-contracts.01: Native Architecture Contract

Track: App Shell
Size: M
Technical risk: medium
UX risk: low

Purpose: Lock the native macOS shell direction and embedded web surface policy.

Explicit prerequisites: Product boundary contract.

Depends on: product-contracts.01

Exit criteria / evidence:

```text
Native shell, Swift/AppKit/SwiftUI, libghostty, WKWebView, SQLite, TOML, JSONC, git CLI, gh CLI, and system ssh roles are documented.
The ownership boundary between native shell and embedded renderers is explicit.
```

Unblocks: app-shell.01, terminal.01, git-changes.04, browser.01

Reference notes: cmux and muxy support native macOS plus libghostty. cmux supports bundled WebKit renderers for rich views.

### architecture-contracts.02: Pane And Context Contract

Track: Panes and Layout
Size: L
Technical risk: medium
UX risk: high

Purpose: Define the workspace-aware hierarchy, workspace tabs, split layouts, pane contents, focused pane, last focused terminal-like pane, and panel retargeting rules. Current UI exposes one predefined workspace while keeping room for future workspace management controls.

Explicit prerequisites: Product boundary contract.

Depends on: product-contracts.01

Exit criteria / evidence:

```text
Hierarchy from app state to pane contents is documented.
Each pane type owns its context fields.
Focus rules distinguish focused pane from cwd-driving terminal-like pane.
Panel retargeting rules are unambiguous.
```

Unblocks: panes-layout.01, terminal.02, file-preview.01, git-changes.01, composer.01

Reference notes: Muxy separates split tree, tab areas, and terminal cwd. cmux uses stable workspace, pane, and surface identity for command routing.

### architecture-contracts.03: Storage And Restore Contract

Track: Storage and Restore
Size: M
Technical risk: medium
UX risk: medium

Purpose: Define SQLite, TOML, JSONC, Keychain, session restore, cache, and recovery boundaries.

Explicit prerequisites: Product boundary contract.

Depends on: product-contracts.01

Exit criteria / evidence:

```text
Storage ownership table exists.
Resettable session state is separated from user-authored data.
Derived caches are identified as rebuildable.
Restore limitations are documented.
```

Unblocks: storage-restore.01, settings-keymaps.01, activity-diagnostics.01, ssh.05

Reference notes: t3code keeps local trace artifacts inspectable. cmux and muxy show restore snapshots, but Ibudo uses SQLite because more app-owned data shares the store.

### architecture-contracts.04: Git And Changes Contract

Track: Git and Changes
Size: L
Technical risk: high
UX risk: high

Purpose: Define repo-scoped Git ownership, operation queues, Git sidebar, Changes pane, reusable diff renderer, and PR boundaries.

Explicit prerequisites: Product boundary contract and pane/context contract.

Depends on: product-contracts.01, architecture-contracts.02

Exit criteria / evidence:

```text
Git state is owned by repo models and services, not views.
Changes panes capture repo root and do not retarget on focus change.
Diff renderer ownership is reusable and native-hosted.
PR review panes are excluded.
Destructive Git operations require confirmation.
```

Unblocks: git-changes.01, git-changes.04, composer.05

Reference notes: Muxy source control informs the surface split. cmux diff viewer informs bundled renderer ownership.

## Layer 1: Native App Foundation

### app-shell.01: Buildable macOS App Skeleton

Track: App Shell
Size: L
Technical risk: medium
UX risk: medium

Purpose: Create a buildable native macOS app shell with the agreed app/package structure.

Explicit prerequisites: Native architecture contract.

Depends on: architecture-contracts.01

Exit criteria / evidence:

```text
App builds from a clean checkout.
App launches to one native window.
Window lifecycle logs startup and close.
No product surface depends on placeholder global state.
```

Unblocks: app-shell.02, storage-restore.01, command-system.01

Reference notes: Warp's framework breadth is a caution. Keep the shell narrow and native.

### app-shell.02: Main Window And App Chrome

Track: App Shell
Size: M
Technical risk: medium
UX risk: high

Purpose: Establish the main window, base navigation regions, native titlebar tab chrome, pane area, sidebars, composer area, and single predefined workspace surface.

Explicit prerequisites: Buildable macOS app skeleton.

Depends on: app-shell.01

Exit criteria / evidence:

```text
Main window opens consistently.
Window frame and app lifecycle events are observable.
Base regions can be shown without content overlap at desktop sizes.
The current product shows one predefined workspace without a visible workspace sidebar or breadcrumb header.
Native macOS titlebar tabs are the primary visible tab chrome.
```

Unblocks: panes-layout.01, command-system.02, settings-keymaps.02, ssh.07

Reference notes: Muxy and cmux both make panes central to the visible app shell. Ghostty's native titlebar tabs inform the current tab chrome, while durable tab identity remains in the workspace-tab runtime.

### app-shell.03: App Module Boundaries

Track: App Shell
Size: M
Technical risk: medium
UX risk: low

Purpose: Define source modules for app shell, pane runtime, command system, storage, services, diagnostics, and embedded web assets.

Explicit prerequisites: Buildable app skeleton.

Depends on: app-shell.01

Exit criteria / evidence:

```text
Module boundaries are documented in the repo.
Initial targets compile independently where practical.
No product surface owns cross-cutting state directly.
```

Unblocks: terminal.01, git-changes.01, browser.01, activity-diagnostics.01

Reference notes: Zed and Warp show modularity matters, but Ibudo should keep module count aligned to its smaller product scope.

## Layer 2: Identity, Actions, Storage, Diagnostics

### storage-restore.01: SQLite Store And Migration Runner

Track: Storage and Restore
Size: L
Technical risk: medium
UX risk: medium

Purpose: Add the app-owned SQLite store, migration tracking, corruption handling, and typed store boundary.

Explicit prerequisites: Storage and restore contract, buildable app skeleton.

Depends on: architecture-contracts.03, app-shell.01

Exit criteria / evidence:

```text
Database is created at the agreed Application Support path.
Migrations run once and record schema version.
A diagnostic action or test can report schema version and row counts.
Corrupt database recovery moves bad state aside and records recovery.
```

Unblocks: storage-restore.02, activity-diagnostics.01, command-system.03, ssh.06, ssh.08

Reference notes: Ibudo chooses SQLite because session state, snippets, activity, command usage, recent locations, and caches share app-owned persistence.

### settings-keymaps.01: Config And Keymap Loading

Track: Settings and Keymaps
Size: L
Technical risk: medium
UX risk: high

Purpose: Load TOML app config and JSONC keymaps with diagnostics and fallback behavior.

Explicit prerequisites: Storage and restore contract.

Depends on: architecture-contracts.03

Exit criteria / evidence:

```text
Default config loads when user config is absent.
Invalid TOML or JSONC produces visible diagnostics without crashing.
Keymap source remains editable JSONC.
Config source remains editable TOML.
```

Unblocks: command-system.02, settings-keymaps.02, terminal.03

Reference notes: Warp shows settings must remain discoverable through commands. cmux shows config reload needs explicit diagnostics.

### settings-keymaps.02: Settings Surface And Config Editing

Track: Settings and Keymaps
Size: M
Technical risk: medium
UX risk: high

Purpose: Expose the first Ibudo settings surface backed by the TOML config and JSONC keymap sources created by `settings-keymaps.01`.

Explicit prerequisites: Config/keymap loading, main window and app chrome.

Depends on: settings-keymaps.01, app-shell.02

Exit criteria / evidence:

```text
The settings surface opens from app chrome.
Supported Ibudo TOML settings can be inspected and edited without introducing a second settings source of truth.
The config and keymap source paths are visible, and users can open the editable source files.
Config/keymap diagnostics from bootstrap or reload are visible from the settings surface.
Valid config edits apply through the existing configuration reload path.
```

Unblocks: settings-keymaps.03

Reference notes: This task does not implement a rich keybinding editor, shortcut recorder, shortcut conflict UI, file watchers, or Ghostty terminal config refresh. Those require later command routing, palette, and terminal config work.

### command-system.01: Stable Action Registry

Track: Command System
Size: XL
Technical risk: high
UX risk: high

Purpose: Implement central action identity, metadata, availability, context capture, and dispatch contracts.

Explicit prerequisites: Pane/context contract, app skeleton.

Depends on: architecture-contracts.02, app-shell.01

Exit criteria / evidence:

```text
Actions have stable IDs.
Views expose actions but do not own action definitions.
Dispatcher revalidates availability before execution.
Failures return user-facing reasons and activity diagnostics.
Unit tests cover action registration, lookup, availability, and dispatch failure.
```

Unblocks: command-system.02, panes-layout.03, terminal.04, git-changes.03, file-preview.03

Reference notes: cmux command contracts and Warp command discoverability both argue for a visible control plane.

### command-system.02: Key Routing And Shortcut Resolution

Track: Command System
Size: XL
Technical risk: high
UX risk: high

Purpose: Route shortcuts across app surfaces while respecting terminal focus, text input, IME, modals, and palette state.

Explicit prerequisites: Stable action registry, config/keymap loading, main window.

Depends on: command-system.01, settings-keymaps.01, app-shell.02

Exit criteria / evidence:

```text
Context-aware conflicts are detected.
Terminal receives unclaimed keys.
App shortcuts win only when their context owns the key.
IME and marked text do not trigger accidental actions.
Tests cover terminal focus, text inputs, modal state, and palette state.
```

Unblocks: command-system.03, terminal.04, composer.02, settings-keymaps.03

Reference notes: Terminal-heavy apps fail quickly if shortcut ownership is retrofitted.

### command-system.03: Command Palette Foundation

Track: Command System
Size: L
Technical risk: medium
UX risk: high

Purpose: Add command palette invocation, action search, context snapshot, dispatch, and recent usage recording.

Explicit prerequisites: Stable action registry, key routing, SQLite store.

Depends on: command-system.01, command-system.02, storage-restore.01

Exit criteria / evidence:

```text
Palette opens from global shortcut.
Palette captures context on open.
Palette dispatches actions through the same registry as menus and buttons.
Recent usage is persisted.
Unavailable actions are hidden or disabled according to design.
```

Unblocks: panes-layout.04, snippets.02, git-changes.08, settings-keymaps.03, terminal-context.03, ssh.07

Reference notes: Ibudo should borrow Raycast-style density but not Raycast feature scope.

### settings-keymaps.03: Keybinding Editor And Shortcut Hints

Track: Settings and Keymaps
Size: L
Technical risk: medium
UX risk: high

Purpose: Add the user-facing keybinding editor, shortcut conflict feedback, and visible shortcut hints using the active keymap and action registry.

Explicit prerequisites: Settings surface, key routing, command palette foundation.

Depends on: settings-keymaps.02, command-system.02, command-system.03

Exit criteria / evidence:

```text
The settings surface lists registered actions with their resolved active shortcuts.
Users can change, disable, and restore supported keybindings by writing keymap.jsonc.
Shortcut conflicts are detected before saving and explain the overlapping contexts.
Rejected shortcut recordings keep capture active and preserve the previous keymap.
Command palette rows and local hint surfaces display resolved user shortcuts.
Tests cover conflict reporting, disable/restore behavior, recorder rejection, and resolved shortcut labels.
Non-directional remote tool bridge shortcuts are available only for the owning live
SSH connection and tool generation.
```

Unblocks: settings-keymaps.04

Reference notes: This task builds on command routing and palette metadata. Remote
bridge action descriptors arrive with terminal-context.06 and remain unavailable
outside their registered SSH generation. They expose explicit context and tool
actions, not directional movement. This task should not add file watchers, terminal
config refresh, global hotkeys, key sequences, or base keymap presets.

### command-system.04: Ibudo CLI And Control Contract

Track: Command System
Size: M
Technical risk: medium
UX risk: medium

Purpose: Define the local CLI/control surface and helper-facing app control endpoint before implementing automation or external tool integrations deeply.

Explicit prerequisites: Stable action IDs and pane/context contract.

Depends on: command-system.01, architecture-contracts.02

Exit criteria / evidence:

```text
Window, workspace tab, pane, and pane content handles are specified.
Help/version behavior is defined without requiring app control connection.
Initial command families are listed.
JSON output policy is defined for scripting commands.
Control errors have stable codes.
Helper-facing endpoint requests have source identity, addressing, authorization, and stale-request rules.
```

Unblocks: command-system.05, activity-diagnostics.04

Reference notes: cmux CLI contract is the primary reference. ADR 28 defines why tmux/nvim helpers depend on a narrow local endpoint contract, not on the full user-facing CLI.

### activity-diagnostics.01: Activity Event Store

Track: Activity and Diagnostics
Size: M
Technical risk: medium
UX risk: medium

Purpose: Persist deliberate user/debug-visible activity events separately from verbose runtime logs.

Explicit prerequisites: SQLite store and storage contract.

Depends on: storage-restore.01, architecture-contracts.03

Exit criteria / evidence:

```text
Activity events append to SQLite.
Events include action dispatch failures, config failures, surface failures, and Git/SSH failures.
Terminal byte streams and high-volume events are excluded.
Diagnostic query can list recent events.
```

Unblocks: activity-diagnostics.02, command-system.01, terminal.02, git-changes.03

Reference notes: t3code separates human logs, traces, and provider event artifacts. Ibudo should keep activity events deliberate.

### activity-diagnostics.02: Runtime Trace And Log Policy

Track: Activity and Diagnostics
Size: M
Technical risk: medium
UX risk: low

Purpose: Define and implement local runtime logs/traces for startup, pane lifecycle, async services, and failures.

Explicit prerequisites: Activity event store.

Depends on: activity-diagnostics.01

Exit criteria / evidence:

```text
Runtime traces/logs are written outside SQLite.
Startup, pane lifecycle, action dispatch, and async service spans are inspectable.
Failure records include correlation IDs or related task/context IDs.
```

Unblocks: activity-diagnostics.03, terminal.05, git-changes.06, ssh.04, ssh.06, ssh.08, ssh.09

Reference notes: t3code local NDJSON trace files are a useful model for inspectable async behavior.

## Layer 3: Pane And Layout Runtime

### panes-layout.01: Workspace Tab Model

Track: Panes and Layout
Size: L
Technical risk: medium
UX risk: high

Purpose: Implement workspace tabs as containers for split layout, pane contents, composer draft, sidebar state, and focus state.

Explicit prerequisites: Pane/context contract, main window.

Depends on: architecture-contracts.02, app-shell.02

Exit criteria / evidence:

```text
Workspace tabs can be created, selected, renamed, and closed.
Each tab owns independent layout and focus state.
Tab identity remains stable while indexes may change.
```

Unblocks: panes-layout.02, storage-restore.02, composer.01

Reference notes: Muxy uses worktree-owned split trees. Ibudo uses workspace tabs as the container.

### panes-layout.02: Split Tree Runtime

Track: Panes and Layout
Size: XL
Technical risk: high
UX risk: high

Purpose: Implement split tree creation, resizing, nested splits, pane slots, and stable pane IDs.

Explicit prerequisites: Workspace tab model.

Depends on: panes-layout.01

Exit criteria / evidence:

```text
Panes split right and down.
Nested layouts resize predictably.
Pane IDs remain stable across focus and resize changes.
Layout can be serialized as versioned state.
Desktop screenshots show no overlap at common window sizes.
```

Unblocks: panes-layout.03, storage-restore.02, terminal.02, browser.02, file-preview.02

Reference notes: Muxy layout schema and cmux pane/surface tree both support stable nested layout.

### panes-layout.03: Pane Focus And Lifecycle

Track: Panes and Layout
Size: L
Technical risk: high
UX risk: high

Purpose: Make panes the unit of focus, lifecycle, context, close behavior, replacement, and action dispatch.

Explicit prerequisites: Split tree runtime and action registry.

Depends on: panes-layout.02, command-system.01

Exit criteria / evidence:

```text
Focused pane content drives action context.
Last focused terminal-like pane is tracked separately.
Closing, replacing, and moving panes update focus deterministically.
Focus changes emit activity or trace evidence when useful.
```

Unblocks: terminal.02, ssh.02, git-changes.02, file-preview.02, composer.02, command-system.05

Reference notes: Ibudo docs already define focused pane and last focused terminal-like pane as separate state.

### panes-layout.04: Pane Operations

Track: Panes and Layout
Size: L
Technical risk: medium
UX risk: high

Purpose: Add user-facing pane actions: split, close, move, focus, rename, maximize, and tab-level navigation.

Explicit prerequisites: Pane lifecycle and command palette foundation.

Depends on: panes-layout.03, command-system.03

Exit criteria / evidence:

```text
Pane operations work from shortcuts, palette, menus, and visible controls.
Dispatcher confirmations apply consistently where needed.
Pane titles and indexes remain clear enough to disambiguate duplicates.
```

Unblocks: storage-restore.03, terminal.06, browser.03, file-preview.03, command-system.05, terminal-context.05

Reference notes: Muxy has rename, pin, color, close, split, maximize, focus, and drag behavior. Ibudo can stage these by dependency.

### workspace.01: Workspace Runtime Model

Track: Panes and Layout
Size: L
Technical risk: high
UX risk: medium

Purpose: Add a real workspace runtime layer above `WorkspaceTabStore` while preserving existing tab, pane, terminal, composer, and sidebar ownership.

Explicit prerequisites: Workspace tab model, pane operations, action registry.

Depends on: panes-layout.01, panes-layout.04, command-system.01

Exit criteria / evidence:

```text
WorkspaceStore owns workspace list, selected workspace, indexes, and default workspace invariants.
base always exists, has index 1, and cannot be renamed or deleted.
Each workspace owns its own WorkspaceTabStore.
Existing tab, pane, and terminal actions operate inside the selected workspace.
Deleting a non-default workspace closes owned tab/pane/runtime state through existing lifecycle paths.
```

Unblocks: workspace.02, workspace.03

Reference notes: ADR 26 defines workspace as the tmux-session equivalent and workspace tab as the tmux-window equivalent. The runtime layer should sit above `WorkspaceTabStore`, not turn `WorkspaceTabStore` into the whole app state model.

### workspace.02: Workspace Actions And Header Switcher

Track: App Shell
Size: L
Technical risk: medium
UX risk: high

Purpose: Expose workspace create/select/rename/delete/next/previous through stable actions and a compact title/header switcher.

Explicit prerequisites: Workspace runtime model, main window chrome, command palette foundation.

Depends on: workspace.01, app-shell.02, command-system.03

Exit criteria / evidence:

```text
workspace.create, workspace.rename, workspace.select, workspace.delete, workspace.next, and workspace.previous route through ActionRegistry.
ActionContextSnapshot includes workspace ID, index, and name.
base supports only selection in the switcher and rejects rename/delete availability.
The header switcher appears beside the traffic lights and before workspace tabs.
Create Workspace appears at the bottom of the switcher list.
Selecting a workspace swaps the visible workspace-tab strip to that workspace's tabs.
```

Unblocks: workspace.03, command-system.04

Reference notes: The switcher should use the local Thelm macOS SwiftUI popover pattern and dispatch actions instead of mutating state directly. `workspace.goto` and default workspace shortcuts are deferred.

## Layer 4: Core Interactive Surfaces

### terminal.01: libghostty Integration Decision And Build Path

Track: Terminal
Size: XL
Technical risk: high
UX risk: medium

Purpose: Establish how Ibudo builds, links, configures, and updates libghostty.

Explicit prerequisites: Native architecture contract and app module boundaries.

Depends on: architecture-contracts.01, app-shell.03

Exit criteria / evidence:

```text
libghostty integration path is documented.
A minimal terminal surface can be compiled or stubbed behind a clear boundary.
Fork or upstream dependency policy is explicit.
Ghostty config import boundary is documented.
```

Unblocks: terminal.02, terminal.03

Reference notes: cmux ghostty fork notes show the cost of fork-only APIs. Ibudo should isolate that risk.

### terminal.02: Local Terminal Pane Lifecycle

Track: Terminal
Size: XL
Technical risk: high
UX risk: high

Purpose: Create local terminal pane contents whose native surfaces are owned by pane lifecycle, not transient SwiftUI view mounting.

Explicit prerequisites: libghostty build path, pane focus/lifecycle, activity diagnostics.

Depends on: terminal.01, panes-layout.03, activity-diagnostics.01

Exit criteria / evidence:

```text
Terminal pane creates a shell at requested cwd.
Surface waits for real window and non-zero size.
Resize does not create blank or stale-frame regressions in manual testing.
Closing pane releases terminal surface.
Shell exit follows configured last-pane behavior.
Lifecycle transitions are logged or traced.
```

Unblocks: terminal.03, terminal.04, storage-restore.03, composer.02, git-changes.02

Reference notes: cmux and macterm lessons in Ibudo docs emphasize pane-owned terminal lifecycle and delayed surface creation.

### terminal.03: Terminal Config Sandwich

Track: Terminal
Size: L
Technical risk: medium
UX risk: high

Purpose: Apply Ibudo defaults, imported Ghostty config, Ibudo TOML config, pane overrides, and app-required runtime overrides in the agreed order.

Explicit prerequisites: libghostty integration and config loading.

Depends on: terminal.01, settings-keymaps.01

Exit criteria / evidence:

```text
Config layers apply in documented order.
Ghostty font, theme, cursor, and shell integration settings are honored where supported.
Ibudo owns window/layout/keymap behavior.
Config reload reports success or diagnostics.
```

Unblocks: settings-keymaps.04, terminal.07

Reference notes: Muxy terminal docs show Ghostty config reuse. cmux Ghostty fork notes show generated config should be isolated.

### settings-keymaps.04: Config Watchers And Live Reload

Track: Settings and Keymaps
Size: L
Technical risk: high
UX risk: medium

Purpose: Add file watchers and live reload coordination for Ibudo TOML, keymap JSONC, and the configured Ghostty config path.

Explicit prerequisites: Terminal config sandwich, keybinding editor, activity diagnostics.

Depends on: terminal.03, settings-keymaps.03, activity-diagnostics.01

Exit criteria / evidence:

```text
External Ibudo TOML edits reload, validate, and apply supported live settings without restarting.
External keymap JSONC edits reload through the active keymap path and preserve the last valid keymap on failure.
External Ghostty config edits trigger terminal config reload for existing terminal panes without recreating pane lifecycle state.
Reload success and failure are visible in settings diagnostics and recorded as low-volume activity events.
Watcher failures degrade to explicit reload without corrupting config or keymap files.
Tests cover valid reloads, invalid reload preservation, deleted source fallback, Ghostty config reload coordination, and watcher failure diagnostics.
```

Unblocks: terminal.07, hardening.01

Reference notes: This task connects the explicit reload paths from `settings-keymaps.01` and `terminal.03` to file-system observation. It should keep user-authored files untouched on parse or validation failure.

### terminal.04: Terminal Key And Clipboard Behavior

Track: Terminal
Size: L
Technical risk: high
UX risk: high

Purpose: Implement terminal copy, paste, selection, send interrupt, search shortcut entry, and unclaimed key passthrough.

Explicit prerequisites: Terminal lifecycle and key routing.

Depends on: terminal.02, command-system.02

Exit criteria / evidence:

```text
Cmd-C copies selection when selection exists.
Ctrl-C sends interrupt.
Cmd-V pastes into focused terminal.
Unclaimed keybindings reach the terminal.
Manual verification covers terminal focus and text input focus.
```

Unblocks: terminal.06, composer.03, ssh.09, ssh.11

Reference notes: Muxy terminal docs specify copy/paste behavior expected in terminal-first apps.

### settings-keymaps.05: Leader Key Shortcut Sequences

Track: Settings and Keymaps
Size: L
Technical risk: high
UX risk: medium

Purpose: Add bounded leader-key shortcut sequences to the existing JSONC keymap and shortcut routing system.

Explicit prerequisites: Config/keymap loading, key routing, terminal key passthrough behavior.

Depends on: settings-keymaps.01, command-system.02, terminal.04

Exit criteria / evidence:

```text
Keymap JSONC accepts regular shortcuts and leader bindings in the same bindings object.
Leader bindings support one or two keys after <leader> and reject longer sequences.
Leader routing dispatches unambiguous matches immediately and waits only for incomplete or ambiguous matches.
Timeout, escape, focus change, modal state, palette state, native input, and context change cancel pending leader state correctly.
Leader conflicts are validated across overlapping contexts, including exact duplicate and prefix-overlap cases.
Terminal panes receive unclaimed keys, and canceled leader sequences are not replayed into Ghostty.
Shortcut labels, menu suffixes, command palette rows, and hint surfaces can display leader sequences.
Tests cover parsing, effective-map resolution, route decisions, timeout behavior, terminal focus, text input, and display labels.
```

Unblocks: none

Reference notes: ADR 25 defines the v1 model: bounded Vim-like leader sequences, not tmux key tables and not QMK timer-only capture. Full Vim-style arbitrary sequences, remapping, `<nowait>`, `localleader`, and non-leader sequences remain out of scope.

### terminal.05: Terminal Metadata Signals

Track: Terminal
Size: L
Technical risk: high
UX risk: high

Purpose: Track terminal cwd, title, focus, process exit, progress, and notification signals through Ghostty/libghostty where available.

Explicit prerequisites: Terminal lifecycle and runtime trace/log policy.

Depends on: terminal.02, activity-diagnostics.02

Exit criteria / evidence:

```text
requested_cwd, reported_cwd, and effective_cwd are visible in diagnostics.
Title updates are debounced and ignored when empty/noisy.
Focus updates affect focused pane and last focused terminal-like pane correctly.
Process exit closes pane according to policy.
```

Unblocks: git-changes.02, file-preview.04, ports.01, storage-restore.03, ssh.03, terminal-context.01, terminal-context.02

Reference notes: cmux uses Ghostty PWD, title, and focus events. Muxy tracks cwd from shell integration.

### ssh.01: SSH Architecture Boundary

Track: SSH
Size: L
Technical risk: high
UX risk: medium

Purpose: Define system ssh terminal sessions, remote cwd shape, and app-owned SSH/SFTP helper boundaries.

Explicit prerequisites: Native architecture contract and pane/context contract.

Depends on: architecture-contracts.01, architecture-contracts.02

Exit criteria / evidence:

```text
System ssh owns terminal sessions.
Remote cwd is structured, not treated as a local path.
SFTP/helper responsibilities are separated from terminal PTY.
Remote Git day-one limitation is visible.
```

Unblocks: ssh.02, ssh.04, ssh.05, terminal-context.01

Reference notes: cmux remote/session docs support separating terminal attach from remote helper capabilities.

### terminal-context.01: Terminal Tool Context Architecture Boundary

Track: Terminal Context
Size: S
Technical risk: medium
UX risk: medium

Purpose: Record the architectural boundary for tmux/nvim awareness as terminal helper/capability integrations, not first-class pane transports.

Explicit prerequisites: Terminal metadata, SSH architecture boundary, tmux/nvim awareness spike.

Depends on: terminal.05, ssh.01

Exit criteria / evidence:

```text
tmux/nvim are documented as tool contexts on terminal-like panes.
The relationship to SSH's helper/capability layer is explicit.
The effective cwd precedence is documented.
nvim plugin-first trust and file-routing responsibilities are documented.
The local endpoint and helper-navigation boundary is documented.
```

Unblocks: terminal-context.02, terminal-context.03, terminal-context.04, terminal-context.05

Reference notes: ADR 27 and ADR 28 capture the decision. The tmux/nvim awareness spike proved tmux can report active nvim launched through an alias and that trusted nvim context can come from plugin-owned integration.

### ssh.02: SSH Terminal Pane

Track: SSH
Size: XL
Technical risk: high
UX risk: high

Purpose: Add SSH terminal pane contents using the same pane lifecycle model as local terminals.

Explicit prerequisites: SSH boundary, pane lifecycle, local terminal lifecycle.

Depends on: ssh.01, panes-layout.03, terminal.02

Exit criteria / evidence:

```text
SSH pane can launch a system ssh session.
SSH pane closes and restores as fresh context.
Local terminal metadata logic does not misclassify remote cwd as local cwd.
Exit and close behavior matches terminal policy.
```

Unblocks: ssh.03, ssh.04, ssh.05, ssh.09, ssh.12, file-preview.06

Reference notes: Ibudo docs make SSH panes first-class, not embedded afterthoughts.

### ssh.05: SSH Profile And OpenSSH Ownership Architecture Boundary

Track: SSH
Size: L
Technical risk: high
UX risk: high

Purpose: Define app-owned SSH profiles, OpenSSH config import, Keychain credential
ownership, system-OpenSSH protocol ownership, evidence-backed process lifecycle, and
explicit user-initiated secret insertion boundaries.

Explicit prerequisites: Storage ownership contract, SSH architecture boundary, and
SSH terminal pane.

Depends on: architecture-contracts.03, ssh.01, ssh.02

Exit criteria / evidence:

```text
SQLite profile ownership and Keychain secret ownership are explicit.
OpenSSH config is an import source, not a second live profile store.
OpenSSH owns host trust, authentication negotiation, challenges, and terminal failures.
Ibudo projects only lifecycle facts proven by its process and pane boundaries.
Credential purpose belongs to profile links rather than Keychain item identity.
Login, key-passphrase, and administrator insertion remain separate explicit actions.
Prompt detection, askpass brokerage, automatic submission, and secret-bearing diagnostics are excluded.
```

Unblocks: ssh.06, ssh.08

Reference notes: ADR 29 defines profile storage and import. ADR 34 defines OpenSSH
protocol ownership. ADR 35 defines Keychain-backed credentials. ADR 36 defines
profile-scoped secret insertion.

### ssh.06: SSH Profile Store And OpenSSH Config Import

Track: SSH
Size: XL
Technical risk: high
UX risk: medium

Purpose: Add the SQLite-backed SSH profile model and explicit, previewed,
all-or-nothing import of supported OpenSSH `Host` blocks without modifying source
configuration.

Explicit prerequisites: SSH profile architecture boundary, SQLite store, and runtime
trace policy.

Depends on: ssh.05, storage-restore.01, activity-diagnostics.02

Exit criteria / evidence:

```text
Profiles use immutable UUIDs and persist complete non-secret structured fields.
Import previews accepted, warned, and rejected blocks.
One unsupported or conflicting directive rejects the complete Host block.
Every selected import candidate creates a fresh profile UUID, including repeated imports.
Source provenance remains informational and does not deduplicate or reconcile profiles.
Source SSH config and included files remain unchanged.
Import commits transactionally or leaves the profile store unchanged.
Profile metadata and credential references are absent from diagnostics.
```

Unblocks: ssh.07, ssh.09, ssh.12

Reference notes: OpenSSH config is conditional and order-sensitive. Ibudo imports a
strict typed subset instead of claiming lossless profile equivalence.

### ssh.08: SSH Keychain Credential Store

Track: SSH
Size: L
Technical risk: high
UX risk: high

Purpose: Add local-device-only Keychain storage for reusable credentials and integrate
typed profile-purpose links for SSH login passwords, private-key passphrases, and
remote administrator passwords into the SSH Profiles panel.

Explicit prerequisites: SSH credential architecture boundary, SSH Profiles panel,
SQLite credential references, Keychain ownership contract, and runtime trace policy.

Depends on: ssh.05, ssh.07, storage-restore.01, activity-diagnostics.02

Exit criteria / evidence:

```text
Secrets use generic-password Keychain items keyed by credential UUID in one versioned namespace.
Profile links assign login-password, private-key-passphrase, or administrator-password purpose.
One credential may serve multiple purposes without duplicating its Keychain item.
SQLite contains credential metadata and purpose-bearing references but never secret values.
Keychain synchronization is disabled and every credential embeds
`kSecAttrAccessibleWhenUnlockedThisDeviceOnly` in `SecAccessControl` with
`.userPresence`: system authentication is required when used.
Keychain items add no label, comment, description, profile, or purpose presentation
metadata; SQLite also stores no credential label.
Keychain item attributes, not SQLite metadata or separate app verification, authorize retrieval.
Validated SQLite metadata and purpose links project only Configured; profile, form,
panel, Root Search, and startup loading make zero Keychain calls or presence claims.
Exact Keychain truth is discovered only when retrieve/use, replace/restore, or delete executes.
Create, update, rotation, sharing, deletion, denial, lock, cancellation, and orphan states are covered.
Real signed-host Keychain evidence supplements unit-test fakes.
Backups, exports, diagnostics, and crash metadata exclude secrets.
```

Unblocks: ssh.10, ssh.11

Reference notes: ADR 35 makes Keychain the storage and retrieval-enforcement boundary.
Credential purpose remains profile-owned and does not form Keychain identity.
The approved `ssh.08` design supersedes the earlier per-credential unlocked/authenticated
policy choice: there is no protection selection or later policy change.

### ssh.09: OpenSSH-Owned Trust And Evidence-Backed Lifecycle

Track: SSH
Size: M
Technical risk: high
UX risk: medium

Purpose: Keep host trust and authentication interaction inside system OpenSSH while
projecting only lifecycle facts Ibudo can prove from its own pane and process
boundaries.

Explicit prerequisites: SSH profile store, SSH terminal pane, terminal input
behavior, and runtime trace policy.

Depends on: ssh.06, ssh.02, terminal.04, activity-diagnostics.02

Exit criteria / evidence:

```text
Unknown, changed, and revoked host-key interaction remains visible in the OpenSSH terminal.
System known_hosts remains canonical and is never edited or interpreted by Ibudo.
Ibudo does not parse terminal output to infer trust, authentication, connection, or remote-shell state.
Not-started, launching, running, exited, cancelled, and launch-failed states are proven locally.
Running means only that the local OpenSSH process is alive; UI does not label it connected.
Launch failure and user cancellation remain distinct from an unclassified OpenSSH exit.
Manual panes preserve native OpenSSH config while profile panes preserve isolated typed config.
```

Unblocks: ssh.07, ssh.10, ssh.12

Reference notes: ADR 34 keeps OpenSSH authoritative for protocol interaction. Precise
trust, authentication, and remote-session callbacks require a separately approved
protocol ownership decision.

### ssh.10: SSH Profile Login And Key-Passphrase Insertion

Track: SSH
Size: L
Technical risk: high
UX risk: high

Purpose: Add explicit profile-scoped actions that insert a linked SSH login password
or private-key passphrase into the focused live SSH pane without interpreting or
submitting the terminal prompt.

Explicit prerequisites: SSH Profiles panel, Keychain credential store, evidence-backed
OpenSSH process lifecycle, command palette, and direct terminal input.

Depends on: ssh.07, ssh.08, ssh.09, terminal.04, command-system.03

Exit criteria / evidence:

```text
ssh_profile.insert_login_password and ssh_profile.insert_key_passphrase are registered actions.
Profile launch enters the existing SSH pane runtime with typed .profile(...) identity.
Profile launch uses -F /dev/null and supported typed options without automatic credential delivery.
Actions are available only for a focused live .profile(...) SSH pane with one matching purpose link.
Availability does not retrieve the Keychain item or trigger its access policy.
Execution retrieves one exact item and revalidates pane, profile, generation, focus, and purpose afterward.
Secret delivery uses a dedicated terminal-runtime path rather than pasteboard, composer, snippets, or action payloads.
Actions never inspect terminal output, select a purpose from prompt text, or send Enter.
Manual SSH panes and plain ssh commands inside local terminals remain ineligible.
Possible partial delivery is never retried automatically.
Secrets are absent from SQLite, argv, environment values, pasteboard, app-authored diagnostics, persistent files, crash annotations, and crash metadata.
```

Unblocks: ssh.11

Reference notes: ADR 36 makes timing and submission user-owned. An inserted outcome
does not claim that OpenSSH consumed or accepted the secret.

### ssh.07: SSH Profiles Panel And Profile Editing

Track: SSH
Size: XL
Technical risk: medium
UX risk: high

Purpose: Replace the SSH sidebar placeholder with app-global profile discovery,
search, filtering, editing, import, and connection actions.

Explicit prerequisites: SSH profile store, evidence-backed OpenSSH process lifecycle,
main-window sidebar host, and command palette foundation.

Depends on: ssh.06, ssh.09, app-shell.02, command-system.03

Exit criteria / evidence:

```text
SSH sidebar lists SQLite-backed profiles and no longer shows the pending placeholder.
Search covers display name, address, username, imported alias, and flat tags.
Favorites, tags, local process state, and recency are visible.
Create, edit, duplicate, delete, import, connect, and manual-connect actions route through typed actions.
Profile connect routes through the existing first-class SSH pane lifecycle with profile launch identity.
Manual connect preserves the existing picker and native OpenSSH config behavior.
Process state never claims remote connection, trust, authentication, or shell milestones.
Loading, empty, no-results, invalid, and local process states are explicit.
Credential creation, purpose links, Keychain state, and secret insertion remain deferred to ssh.08 and ssh.10.
Final visual and interaction verification is user-owned.
```

Unblocks: ssh.08, ssh.10

Reference notes: ADR 16 keeps SSH app-global in the shared right-sidebar slot. ADR 32
keeps both profile and manual-picker panes eligible for later remote capabilities.
Nested groups and inherited settings remain deferred. ssh.08 adds credential management
to this panel, and ssh.10 adds focused-pane secret insertion after credential links
exist.

### ssh.11: SSH Profile Administrator-Password Insertion

Track: SSH
Size: M
Technical risk: high
UX risk: high

Purpose: Add an explicit profile-scoped action that inserts the linked remote
administrator password into the focused live SSH pane without detecting a prompt or
claiming which remote process will receive it.

Explicit prerequisites: Keychain credential store, login and key-passphrase insertion
infrastructure, terminal input behavior, and evidence-backed OpenSSH process lifecycle.

Depends on: ssh.08, ssh.10, terminal.04

Exit criteria / evidence:

```text
ssh_profile.insert_administrator_password is a separately registered action.
The administrator-purpose link may reuse the login credential or reference a different credential.
The action never observes terminal output, detects sudo or su, or surfaces prompt-derived offers.
Keychain enforces the credential's fixed
`kSecAttrAccessibleWhenUnlockedThisDeviceOnly` embedded in `SecAccessControl` with
`.userPresence` construction;
administrator purpose does not alter it.
Execution reuses the same focus, pane, profile, generation, purpose, and direct-delivery safeguards as ssh.10.
Delivery never mutates the pasteboard or sends Enter.
Manual SSH panes and plain ssh commands inside local terminals remain ineligible.
Inserted status never claims password correctness, authentication, or elevated privilege.
Final action naming, keybinding, discoverability, and perceived safety verification is user-owned.
```

Unblocks: none

Reference notes: Administrator password describes the user's intended remote use, not
an SSH authentication method. ADR 36 leaves prompt interpretation and submission to
the user.

### file-preview.01: File Surface Boundary

Track: File Tree and Preview
Size: M
Technical risk: medium
UX risk: medium

Purpose: Define file tree and file preview ownership, supported file types, no-editor boundary, and local/remote source contexts.

Explicit prerequisites: Pane/context contract.

Depends on: architecture-contracts.02

Exit criteria / evidence:

```text
File preview is explicitly read/reference-oriented.
No full editing workflow is implied.
Local and remote source contexts are modeled separately.
Preview actions and file tree panel responsibilities are listed.
```

Unblocks: file-preview.02, file-preview.04

Reference notes: Zed reinforces the editor boundary. Ibudo should preview, not edit.

### file-preview.02: Local File Preview Pane

Track: File Tree and Preview
Size: L
Technical risk: medium
UX risk: high

Purpose: Add pane-hosted local file previews with captured path and source context.

Explicit prerequisites: File surface boundary and pane lifecycle.

Depends on: file-preview.01, panes-layout.03

Exit criteria / evidence:

```text
Preview pane opens for a local file path.
Preview pane does not retarget when terminal focus changes.
Missing, binary, and oversized files show explicit states.
Preview actions dispatch through the action registry.
```

Unblocks: file-preview.03, composer.04, git-changes.04, terminal-context.04

Reference notes: Ibudo docs specify file preview panes own file path and source context.

### composer.01: Composer Ownership Model

Track: Composer
Size: M
Technical risk: medium
UX risk: high

Purpose: Implement composer draft ownership per workspace tab and target semantics.

Explicit prerequisites: Workspace tab model and pane/context contract.

Depends on: panes-layout.01, architecture-contracts.02

Exit criteria / evidence:

```text
Each workspace tab owns one composer draft.
Composer target resolves from focused pane rules.
Draft state does not leak across workspace tabs.
```

Unblocks: composer.02, storage-restore.04

Reference notes: Ibudo docs make composer global-per-tab, not per-pane.

### composer.02: Basic Composer UI And Send Targets

Track: Composer
Size: L
Technical risk: medium
UX risk: high

Purpose: Add basic composer input and dispatch to focused terminal or SSH target.

Explicit prerequisites: Composer ownership, terminal lifecycle, key routing.

Depends on: composer.01, terminal.02, command-system.02

Exit criteria / evidence:

```text
Composer opens and focuses predictably.
Text can be sent to focused terminal-like target.
Non-terminal targets produce a clear unavailable state or target choice.
Keyboard behavior does not conflict with terminal input.
```

Unblocks: composer.03, composer.04, composer.05

Reference notes: Muxy rich input is a useful reference, but Ibudo composer is not agent-first.

### browser.01: Browser Pane Policy

Track: Browser
Size: M
Technical risk: medium
UX risk: medium

Purpose: Define WKWebView hosting, profile storage, navigation ownership, browser action scope, and system-browser handoff policy.

Explicit prerequisites: Native architecture contract.

Depends on: architecture-contracts.01

Exit criteria / evidence:

```text
Browser pane owns URL, profile ID, and title.
Browser contexts are scoped and documented.
External opening policy is explicit.
Browser actions are listed even if deferred.
```

Unblocks: browser.02, git-changes.09

Reference notes: cmux exposes browser controls through command contracts. Ibudo can add command support after the browser action contract exists.

### browser.02: Basic Browser Pane

Track: Browser
Size: L
Technical risk: medium
UX risk: high

Purpose: Add WKWebView browser panes with URL navigation, title tracking, and pane lifecycle ownership.

Explicit prerequisites: Browser policy and split tree runtime.

Depends on: browser.01, panes-layout.02

Exit criteria / evidence:

```text
Browser pane opens a URL.
Navigation updates URL and title metadata.
Pane close releases the web view.
Browser pane does not retarget cwd-dependent panels.
```

Unblocks: browser.03, git-changes.09

Reference notes: Ibudo docs treat browser as a pane type, not a global browser.

### snippets.01: Snippet Store And Model

Track: Snippets
Size: M
Technical risk: low
UX risk: medium

Purpose: Persist reusable text snippets as app/global user-authored data.

Explicit prerequisites: SQLite store.

Depends on: storage-restore.01

Exit criteria / evidence:

```text
Snippets can be created, read, updated, and deleted.
Snippet data survives app restart.
Snippet user data is not cleared by session reset.
```

Unblocks: snippets.02, composer.03

Reference notes: Ibudo docs list snippets as an expected panel and command palette source.

### git-changes.01: Git Service Foundation

Track: Git and Changes
Size: XL
Technical risk: high
UX risk: medium

Purpose: Add repo-scoped Git service/model foundation using Git CLI and structured parsing.

Explicit prerequisites: Git/changes contract and app module boundaries.

Depends on: architecture-contracts.04, app-shell.03

Exit criteria / evidence:

```text
Repo root resolution works for local paths.
Status parsing uses stable Git formats where possible.
Per-repo model owns branch, status, history, stash, and cache state.
Git failures produce structured errors.
```

Unblocks: git-changes.02, git-changes.03, git-changes.06

Reference notes: Muxy source control shows the target surface. Ibudo should prefer CLI and native ownership.

## Layer 5: Context-Aware Services

### command-system.05: Local App Control Endpoint

Track: Command System
Size: L
Technical risk: high
UX risk: medium

Purpose: Implement the minimal callable local endpoint that helper integrations can use to reach the running Ibudo app without requiring the full user-facing CLI.

Explicit prerequisites: CLI/control contract, pane focus/lifecycle, pane operations.

Depends on: command-system.04, panes-layout.03, panes-layout.04

Exit criteria / evidence:

```text
The endpoint accepts local helper requests without requiring the public CLI command set.
Requests can identify source tool, workspace/window/pane context, and optional tool instance identity.
Explicit `pane.focus` and safe action requests route through the ActionRegistry and existing pane operation paths.
Directional `pane.focus_*` actions remain internal to Ibudo and absent from endpoint discovery and helper allowlists.
Stale, unauthorized, malformed, and unavailable-app requests return stable error codes.
Endpoint unavailability does not break normal terminal, tmux, or nvim behavior.
```

Unblocks: terminal-context.04, terminal-context.05, terminal-context.06, command-system.06

Reference notes: ADR 28 defines the endpoint as the shared contract for `ibudo.nvim`, `ibudo-tmux`, and future helper integrations. This task should not implement the full scripting CLI.

### terminal-context.02: Resolved Terminal Context Snapshot

Track: Terminal Context
Size: L
Technical risk: high
UX risk: high

Purpose: Add the app-side resolver that turns shell, tmux, nvim, SSH, and requested-cwd signals into one effective terminal context snapshot for panels and actions.

Explicit prerequisites: Terminal metadata and terminal tool context boundary.

Depends on: terminal.05, terminal-context.01

Exit criteria / evidence:

```text
Resolved snapshots include effective cwd, cwd source, tool contexts, capabilities, and unavailable reasons.
Cwd precedence is nvim plugin context, tmux active pane, shell context, then requested cwd.
Context-aware panels read the resolved snapshot instead of provider-specific details.
Unavailable or stale provider data degrades without breaking terminal usage.
Diagnostics can show which provider supplied the current cwd.
```

Unblocks: terminal-context.03, terminal-context.04, terminal-context.05, git-changes.02, file-preview.03, ports.01

Reference notes: ADR 27 defines the snapshot model and provider precedence.

### terminal-context.03: tmux Context And Palette Actions

Track: Terminal Context
Size: L
Technical risk: high
UX risk: medium

Purpose: Detect tmux in terminal-like panes, read active tmux session/window/pane
context, and expose explicit tmux session/window/pane selection actions through Ibudo.

Explicit prerequisites: Resolved terminal context snapshot and command palette foundation.

Depends on: terminal-context.02, command-system.03

Exit criteria / evidence:

```text
Ibudo can identify tmux context for a focused terminal-like pane.
tmux session, window, pane, active state, current command, current path, and pane pid are available in diagnostics.
The resolver can use tmux active pane cwd when no trusted nvim cwd is active.
The command palette can switch tmux session, window, and pane when a tmux context is active.
tmux command failures and missing tmux state degrade explicitly without breaking the terminal pane.
```

Unblocks: terminal-context.05, terminal-context.06

Reference notes: ADR 27 keeps baseline tmux context as direct tmux queries. ADR 28
keeps directional movement tool-owned; these are explicit palette selection actions,
not pane-edge movement.

### terminal-context.04: nvim Trusted Context And File Routing

Track: Terminal Context
Size: XL
Technical risk: high
UX risk: high

Purpose: Add plugin-first nvim context registration and file routing between Ibudo and the registered nvim instance.

Explicit prerequisites: Resolved terminal context snapshot, local app control endpoint, local file preview pane.

Depends on: terminal-context.02, command-system.05, file-preview.02

Exit criteria / evidence:

```text
`ibudo.nvim` can register a trusted nvim instance with cwd, current file, buffers, and capabilities.
Ibudo does not rely on blind nvim socket scanning for product behavior.
Ibudo can open files in the registered nvim instance in current window, vertical split, or horizontal split.
If the target file is already open in nvim, the existing buffer is reused.
`ibudo.nvim` can request that Ibudo open current buffer, selected/path-under-cursor, or explicit path in an Ibudo file pane.
Ibudo focuses an existing matching file pane instead of creating a duplicate.
Out-of-context or untrusted file-routing requests return explicit unavailable reasons.
```

Unblocks: terminal-context.05, terminal-context.06, composer.04

Reference notes: ADR 27 defines plugin-first nvim trust, nvim file-open modes, buffer reuse, and nvim-to-Ibudo file-pane requests.

### terminal-context.05: Tool Movement Ownership And Helper Integration

Track: Terminal Context
Size: XL
Technical risk: high
UX risk: high

Purpose: Separate Ibudo pane focus from terminal-tool movement while retaining the
non-navigation context, file-routing, lifecycle, and explicit tool capabilities that
Ibudo consumes.

Explicit prerequisites: tmux context, nvim trusted context, local app control endpoint, pane operations.

Depends on: terminal-context.03, terminal-context.04, command-system.05, panes-layout.04

Exit criteria / evidence:

```text
Tool-navigation keys reach local terminal programs and SSH sessions unchanged.
Neovim, tmux, and user configuration own movement within and between terminal tools.
Separate `pane.focus_*` shortcuts move only between Ibudo panes.
Focusing an Ibudo terminal pane preserves its active tmux pane and Neovim split.
Directional app actions are absent from local-control discovery and helper allowlists.
`ibudo.nvim` exposes only required context and file-routing capabilities.
`ibudo-tmux` exposes only required lifecycle, identity, and context capabilities.
Normal Neovim, tmux, SSH, and terminal behavior does not depend on an Ibudo movement
protocol.
```

Unblocks: none

Reference notes: ADR 28 defines tool-owned movement, app-only pane focus, terminal
passthrough, and the surviving non-navigation local endpoint boundary. Historical
task artifacts remain evidence of the removed navigation-broker design.

### storage-restore.02: Structural Session Persistence

Track: Storage and Restore
Size: XL
Technical risk: high
UX risk: high

Purpose: Persist workspace tabs, pane contents, layout snapshots, active pane, sidebar state, and window metadata.

Explicit prerequisites: SQLite store, workspace tab model, split tree runtime.

Depends on: storage-restore.01, panes-layout.01, panes-layout.02

Exit criteria / evidence:

```text
Structural actions write immediate session transactions.
Saved layout can be inspected in SQLite.
Restored indexes are compacted while stable IDs remain meaningful.
Reset session restore clears only session tables.
```

Unblocks: storage-restore.03, storage-restore.04, panes-layout.04

Reference notes: cmux and muxy use snapshots. Ibudo stores snapshots in SQLite.

### workspace.03: Workspace Session Persistence

Track: Storage and Restore
Size: XL
Technical risk: high
UX risk: high

Purpose: Extend structural session persistence from the single-workspace `storage-restore.02` shape to user-managed workspaces with selected workspace and per-workspace selected tab state.

Explicit prerequisites: Workspace runtime model and structural session persistence.

Depends on: workspace.01, storage-restore.02

Exit criteria / evidence:

```text
Session persistence stores workspace list, order, names, default flag, selected workspace, and each workspace's selected tab.
Existing workspaceID = "default" session data migrates into base.
Restore planning returns selectedWorkspaceID and workspace restore records instead of a flat selectedTabID/tabs shape.
Invalid or missing base recovers to a usable base workspace with one tab and one local terminal pane.
Session restore reset clears workspace session rows with other resettable session state.
```

Unblocks: storage-restore.03, hardening.01

Reference notes: `storage-restore.02` has no `session_workspaces` table and keeps `workspaceID` as payload-only metadata. Workspace persistence should add a real workspace row/list instead of leaning harder on payload-only IDs.

### storage-restore.03: Terminal And Pane Restore

Track: Storage and Restore
Size: L
Technical risk: high
UX risk: high

Purpose: Restore open terminal and SSH panes as fresh sessions from saved effective cwd/context.

Explicit prerequisites: Structural persistence, terminal lifecycle, terminal metadata.

Depends on: storage-restore.02, terminal.02, terminal.05

Exit criteria / evidence:

```text
App restart restores pane layout and open terminal-like panes.
Restored terminals launch fresh processes from saved effective cwd.
Running processes and scrollback are not restored.
Invalid cwd falls back safely with diagnostics.
```

Unblocks: ssh.03, ssh.12, activity-diagnostics.03

Reference notes: Muxy restores terminal tabs and cwd while filtering risky command replay. Ibudo does not restore processes initially.

### file-preview.03: File Tree Panel Foundation

Track: File Tree and Preview
Size: L
Technical risk: medium
UX risk: high

Purpose: Add local file tree panel scoped to focused terminal-like effective cwd.

Explicit prerequisites: File preview pane, pane operations, terminal metadata.

Depends on: file-preview.02, panes-layout.04, terminal.05

Exit criteria / evidence:

```text
File tree follows last focused terminal-like pane.
Focusing browser, file preview, or changes pane does not retarget file tree.
Open/reveal actions dispatch through action registry.
Large directories show loading or bounded behavior.
```

Unblocks: file-preview.04, command-system.03, composer.04

Reference notes: Ibudo panel retargeting depends on last focused terminal-like pane, not any focused pane.

### file-preview.04: File Watching And Preview Refresh

Track: File Tree and Preview
Size: M
Technical risk: medium
UX risk: medium

Purpose: Refresh file tree and previews when local files change, without blocking UI.

Explicit prerequisites: File tree panel and terminal metadata.

Depends on: file-preview.03, terminal.05

Exit criteria / evidence:

```text
File changes coalesce refreshes.
Focused preview updates or shows stale/deleted state.
Watcher failures are visible in activity diagnostics.
UI thread does not run expensive scans.
```

Unblocks: file-preview.05, git-changes.06

Reference notes: t3code async worker and receipt patterns apply to file watching.

### file-preview.05: Local Search And File Index

Track: File Tree and Preview
Size: L
Technical risk: medium
UX risk: medium

Purpose: Add rebuildable local file search/index records for file tree filtering, quick file lookup, and future merged search.

Explicit prerequisites: File watching and SQLite store.

Depends on: file-preview.04, storage-restore.01

Exit criteria / evidence:

```text
Search/index records are rebuildable and not source of truth.
Large roots index off the UI thread.
Index reset/rebuild is available through diagnostics.
Stale index results are discarded when root context changes.
```

Unblocks: command-system.03, hardening.03

Reference notes: Ibudo storage docs list file_tree_index and search_records as rebuildable derived data.

### git-changes.02: Focused Repo Resolution

Track: Git and Changes
Size: L
Technical risk: medium
UX risk: high

Purpose: Resolve nearest Git repo from focused local terminal effective cwd while handling non-local and non-repo contexts.

Explicit prerequisites: Git service foundation and terminal metadata.

Depends on: git-changes.01, terminal.05

Exit criteria / evidence:

```text
Git panel resolves repo root from focused local terminal cwd.
Non-repo cwd shows no-repo state.
SSH-focused context shows remote Git unavailable.
Changes pane creation captures repo root.
```

Unblocks: git-changes.03, git-changes.04

Reference notes: Ibudo docs specify Git panel follows nearest Git repo from focused local terminal cwd.

### git-changes.03: Git Sidebar Panel

Track: Git and Changes
Size: XL
Technical risk: high
UX risk: high

Purpose: Add compact Git sidebar with repo header, branch, sync, staged/unstaged/untracked buckets, commit box, history preview, stashes, and PR entry points.

Explicit prerequisites: Focused repo resolution, action registry, activity events.

Depends on: git-changes.02, command-system.01, activity-diagnostics.01

Exit criteria / evidence:

```text
Git panel retargets only from focused local terminal repo.
Status buckets are correct for staged, unstaged, and untracked files.
File-level stage/unstage works through Git operation queue.
Commit is enabled only with staged changes and required message.
Git command failures show actionable feedback and activity events.
```

Unblocks: git-changes.04, git-changes.05, git-changes.06, git-changes.08

Reference notes: Muxy source control informs the surface. Ibudo intentionally keeps remote Git unavailable initially.

### git-changes.04: Reusable Diff Renderer Host

Track: Git and Changes
Size: XL
Technical risk: high
UX risk: high

Purpose: Add native pane host and bundled web diff renderer for Changes pane, commit diffs, stash diffs, and future diff surfaces.

Explicit prerequisites: Git/changes contract, local file preview pane, native embedded web policy.

Depends on: architecture-contracts.04, file-preview.02, architecture-contracts.01

Exit criteria / evidence:

```text
Diff renderer loads from bundled app resources.
Renderer receives structured diff payloads.
Large diff loading has visible progress or bounded fallback.
Renderer lifecycle is owned by native pane host.
```

Unblocks: git-changes.05, git-changes.07, composer.05

Reference notes: cmux diff viewer and Ibudo docs point to bundled WebKit plus Svelte/Pierre-style rendering.

### git-changes.05: Changes Pane

Track: Git and Changes
Size: XL
Technical risk: high
UX risk: high

Purpose: Add spacious Changes pane with captured repo root, selected file, diff mode, and file staging.

Explicit prerequisites: Git sidebar panel and reusable diff renderer host.

Depends on: git-changes.03, git-changes.04

Exit criteria / evidence:

```text
Changes pane captures repo root at creation.
Focusing another terminal does not retarget the pane.
Unified and split modes work if included.
File-level stage/unstage updates status after completion.
```

Unblocks: composer.05, git-changes.07, git-changes.10

Reference notes: Muxy supports tabbed diff viewer and source control. Ibudo uses captured Changes panes.

### ports.01: Local Port Detection Service

Track: Ports
Size: M
Technical risk: medium
UX risk: medium

Purpose: Detect local listening ports and expose them to a Ports panel.

Explicit prerequisites: Terminal metadata and runtime trace policy.

Depends on: terminal.05, activity-diagnostics.02

Exit criteria / evidence:

```text
Ports scan runs off the UI thread.
Detected local ports include process or command metadata where available.
Failures are visible in diagnostics.
Refreshes are cancellable or coalesced.
```

Unblocks: ports.02, browser.04

Reference notes: Ibudo docs list Ports as local-machine scoped.

### snippets.02: Snippets Panel And Palette Source

Track: Snippets
Size: M
Technical risk: low
UX risk: medium

Purpose: Add snippets panel and command palette source for paste/copy/edit snippet actions.

Explicit prerequisites: Snippet store and command palette foundation.

Depends on: snippets.01, command-system.03

Exit criteria / evidence:

```text
Snippets panel lists app-global snippets.
Palette can find snippets.
Snippet paste targets focused terminal according to action context.
Snippet create/edit/delete actions persist changes.
```

Unblocks: composer.03

Reference notes: Ibudo docs list snippets as app/global and command palette source.

## Layer 6: Cross-Surface Workflows

### composer.03: Paste Targeting And Snippet Sends

Track: Composer
Size: L
Technical risk: medium
UX risk: high

Purpose: Route pasted text, snippet text, and composer sends to the correct focused target.

Explicit prerequisites: Basic composer, terminal key/clipboard behavior, snippets panel.

Depends on: composer.02, terminal.04, snippets.02

Exit criteria / evidence:

```text
Paste target is explicit for composer, terminal, and text inputs.
Snippet paste targets focused composer according to action context.
Snippet paste works without stealing terminal focus unexpectedly.
Large paste behavior is bounded or confirmed where needed.
SSH sends remain terminal input and never silently retarget into remote tmux/nvim RPC.
Dispatch captures pane and SSH connection generation; reconnect produces a stale-target result.
```

Unblocks: composer.04, composer.06

Reference notes: Ibudo docs call out composer and paste targeting as its own
architecture concern. Remote tool context may refine cwd and explicit tool
capabilities without changing the terminal-like composer delivery target.

### composer.04: File Preview Selection Chips

Track: Composer
Size: L
Technical risk: medium
UX risk: high

Purpose: Create ephemeral composer context chips from selected local file preview lines.

Explicit prerequisites: Composer targeting and file tree/preview.

Depends on: composer.03, file-preview.03

Exit criteria / evidence:

```text
Selected file lines can create a composer chip.
Chip stores local path, line range, selected text where useful, and user comment text.
Chips live in active draft and clear on send/discard.
Unsent draft restore behavior follows storage rules.
Remote file preview chips are excluded and owned by composer.06.
```

Unblocks: composer.05, composer.06

Reference notes: Ibudo docs define chips as composer-owned ephemeral context, not durable annotations.

### composer.05: Diff Selection Chips

Track: Composer
Size: L
Technical risk: high
UX risk: high

Purpose: Create ephemeral composer chips from selected local diff lines or ranges.

Explicit prerequisites: Changes pane and reusable diff renderer.

Depends on: composer.04, git-changes.05

Exit criteria / evidence:

```text
Diff selections create chips with file path, side, and line range.
Chips do not become GitHub comments or persistent review threads.
Renderer and native host agree on selected range payload shape.
Chips clear on send/discard.
```

Reference notes: Thelm/Pierre-style diff comments influence the renderer interaction,
but Ibudo chips remain composer-owned. Remote diff chips are owned by composer.06
through the completed remote Git service and are not part of this task.

### browser.03: Browser Pane Actions

Track: Browser
Size: M
Technical risk: medium
UX risk: medium

Purpose: Add browser back, forward, reload, open URL, copy URL, focus webview, and open externally actions.

Explicit prerequisites: Basic browser pane and pane operations.

Depends on: browser.02, panes-layout.04

Exit criteria / evidence:

```text
Browser actions dispatch through action registry.
Navigation actions respect focused browser pane.
Unavailable browser actions are hidden or disabled outside browser context.
```

Unblocks: browser.04, git-changes.09

Reference notes: cmux browser command family shows useful automation targets.

### browser.04: Port To Browser Workflow

Track: Browser
Size: M
Technical risk: medium
UX risk: medium

Purpose: Let users open detected local ports in browser panes or system browser.

Explicit prerequisites: Browser actions and port detection.

Depends on: browser.03, ports.01

Exit criteria / evidence:

```text
Ports panel can open selected port in browser pane.
URL construction is predictable.
Unavailable/stale ports show clear feedback.
```

Unblocks: ports.02

Reference notes: Ibudo has browser preview and local ports as expected surfaces.

### git-changes.06: Git Refresh And File Watch Coordination

Track: Git and Changes
Size: L
Technical risk: high
UX risk: medium

Purpose: Coordinate file watcher, Git index, HEAD changes, manual refresh, operation completion, and cancellable status refresh.

Explicit prerequisites: Git sidebar, file watching, runtime trace policy.

Depends on: git-changes.03, file-preview.04, activity-diagnostics.02

Exit criteria / evidence:

```text
Git status refreshes are coalesced.
Mutations trigger targeted refresh.
Stale async results are discarded when focus/repo changes.
Stale guards include resolved context generation and source pane for sidebar work.
Remote SSH/tool contexts never start local watchers or Git commands.
Trace evidence shows refresh timing and cancellation.
```

Unblocks: git-changes.07, hardening.02

Reference notes: t3code ordered async work and receipts are directly relevant.
Remote tmux or nvim cwd remains typed remote context; a future remote Git service
must not reuse the local watcher or `git -C` path.

### git-changes.07: History And Stash Workflows

Track: Git and Changes
Size: L
Technical risk: medium
UX risk: high

Purpose: Add recent commit diffs, stash list, stash create/apply/pop/drop, and stash diff viewing.

Explicit prerequisites: Changes pane and Git refresh coordination.

Depends on: git-changes.05, git-changes.06

Exit criteria / evidence:

```text
Recent commits can open captured diff views.
Stash list shows newest first.
Apply/pop confirms when working tree is dirty.
Drop always confirms.
Status refreshes after stash operations.
```

Unblocks: git-changes.08, git-changes.10

Reference notes: Muxy source control includes history and stashes as daily Git workflows.

### git-changes.08: Branch Workflows

Track: Git and Changes
Size: L
Technical risk: medium
UX risk: high

Purpose: Add branch picker, switch, create, delete, rename current branch, and remote branch checkout.

Explicit prerequisites: Git sidebar and command palette foundation.

Depends on: git-changes.03, command-system.03

Exit criteria / evidence:

```text
Branch switch refuses unsafe dirty-tree cases according to policy.
Create and rename require explicit names.
Delete confirms and disallows deleting current branch.
Remote branch checkout creates local tracking branch.
```

Unblocks: git-changes.09

Reference notes: Muxy branch/worktree behavior informs the picker shape, but Ibudo worktrees remain separate from Git panel scope.

### git-changes.09: GitHub PR Workflows

Track: Git and Changes
Size: XL
Technical risk: high
UX risk: high

Purpose: Add GitHub PR list, current branch PR, create PR, open PR, checkout PR, close PR, and merge PR through `gh`.

Explicit prerequisites: Branch workflows, browser actions, browser policy.

Depends on: git-changes.08, browser.03, browser.01

Exit criteria / evidence:

```text
gh authentication failure is handled clearly.
Current branch PR metadata is shown when available.
Create PR supports title, body, base, draft, and push/publish as needed.
Merge/close/checkout confirm when high consequence.
PR review comments are not modeled.
```

Unblocks: git-changes.10

Reference notes: Ibudo docs keep PR management in Git panel and exclude PR review panes.

### git-changes.10: Git Network Sync Workflows

Track: Git and Changes
Size: XL
Technical risk: high
UX risk: high

Purpose: Add explicit Fetch, Pull, Push, and Publish workflows to the followed local
repository's Git sidebar. Network actions use exact local branch, remote, and upstream
authority. No action guesses a remote or performs force, automatic, or remote-SSH Git.
Started operations refresh local truth and expose actionable outcomes.

Explicit prerequisites: Completed Git sidebar, refresh coordination, branch workflows,
and GitHub PR workflows.

Depends on: git-changes.03, git-changes.06, git-changes.08, git-changes.09

Exit criteria / evidence:

```text
The followed local Git repository exposes explicit Fetch, Pull, Push, and Publish actions without adding a one-click Sync operation.
Fetch is manual, targets one exact remote, and refreshes locally known upstream state without implicit all/prune/tag behavior.
Pull integrates the exact configured upstream while preserving user Git policy and leaving conflict recovery explicit.
Pull refuses an option-like exact upstream remote before network start with stable setup guidance, while Fetch, Push, Publish, and exact remote readback safely preserve that configured remote through argv end-of-options separation.
Push updates only the exact configured upstream ref without force, and Publish uses an explicitly selected remote and records the same-name upstream.
Every remote operation uses captured context, live final preflight, per-repository queue ownership, bounded non-interactive execution, and post-start truth refresh.
Ambiguous started outcomes are reconciled where possible and otherwise remain visibly unresolved without automatic retry.
Relevant successful operations trigger targeted GitHub refresh without panel-open or idle polling.
Remote contexts start no local Git work, and diagnostics contain no repository, ref, URL, object, output, or credential material.
Focused automated checks and the debug app build pass, while final manual UI and real-host acceptance remain user-owned.
```

Reference notes: The approved `.10` design recovers this boundary from completed `.03`,
`.06`, `.08`, and `.09` work without reviving historical commit scope.

### ssh.12: Remote Capability Transport And Pane Launch Identity

Track: SSH
Size: XL
Technical risk: high
UX risk: high

Purpose: Extend typed manual/profile SSH pane launch identity into persisted immutable
snapshots and generation-bound, non-interactive background channels for helper probe,
bootstrap, upload, and stdio.

Explicit prerequisites: SSH profile store, evidence-backed OpenSSH process lifecycle,
first-class SSH pane, and terminal/pane restore.

Depends on: ssh.06, ssh.09, ssh.02, storage-restore.03

Exit criteria / evidence:

```text
Manual picker and profile panes use distinct typed launch identities and both enter explicit remote-capability availability evaluation.
Profile panes retain UUID provenance and an immutable non-secret launch snapshot.
Manual panes preserve native OpenSSH config; profile panes preserve -F /dev/null typed options.
Probe, upload, helper, and file channels use separate destination OpenSSH processes.
Destination processes disable ControlMaster and ControlPath and never reuse the interactive destination transport.
Manual ProxyJump or ProxyCommand configurations are explicitly unsupported for remote capabilities.
Background channels receive no stored password or passphrase and never open hidden prompts.
Failure before authenticated helper handshake produces unavailable state without a claimed trust, transport, or authentication cause.
Reconnect and restore create fresh connection generations without live helper reuse.
Helper failure degrades remote capabilities without affecting terminal usability.
Existing saved SSH panes decode as manual launch identities by default.
Remote tool bridge ingress is a distinct versioned capability multiplexed over helper stdio.
Connection-generation rotation invalidates remote tool sockets and registrations.
```

Unblocks: ssh.03, ssh.04, terminal-context.06

Reference notes: ADR 32 defines launch identity and background channel isolation.
ADR 33 defines the later remote tool bridge protocol. ADR 34 defines pre-helper
failure and proxy-hop isolation limits. Plain `ssh` inside a local terminal remains
outside remote capability ownership.

### ssh.03: Remote Cwd Tracking

Track: SSH
Size: L
Technical risk: high
UX risk: high

Purpose: Project trusted remote cwd from the owning remote capability session for both
manual-picker and profile SSH panes and expose unavailable states when it is absent.

Explicit prerequisites: Remote capability transport, SSH terminal pane, and
terminal/pane restore.

Depends on: ssh.12, ssh.02, storage-restore.03

Exit criteria / evidence:

```text
Remote cwd is represented as structured remote context.
Remote cwd binds to pane, helper session, and connection generation.
Manual and profile SSH panes consume the same trusted context contract.
Panels do not treat remote cwd as local path.
Unavailable remote cwd shows clear state.
Restore keeps SSH host/context without pretending process restore exists.
Arbitrary remote OSC 7 never becomes trusted cwd.
Reconnect, helper replacement, or launch-identity change invalidates stale cwd.
```

Unblocks: ssh.04, file-preview.06, terminal-context.06

Reference notes: ADR 32 separates helper transport/bootstrap from remote cwd
projection. This task supplies trusted remote shell cwd fallback; terminal-context.06
layers remote tmux and nvim context above it.

### terminal-context.06: Remote Tmux And Nvim Context Bridge

Track: Terminal Context
Size: XL
Technical risk: high
UX risk: high

Purpose: Relay remote tmux/Neovim registration, context, and explicit palette
capabilities through `ibudo-remote` without exposing the local app socket.

Explicit prerequisites: Remote capability transport, trusted remote cwd, local tmux
and Neovim context providers, and local control endpoint.

Depends on: ssh.12, ssh.03, terminal-context.03, terminal-context.04,
command-system.05

Exit criteria / evidence:

```text
Remote tools connect to an owner-only ibudo-remote socket, never the local Ibudo socket.
Bridge messages are typed, allowlisted, bounded, and multiplexed over helper stdio.
Registrations bind capability session, pane, connection, tool instance, and tool generation.
Resolved remote precedence is nvim, then tmux, then trusted remote shell, then requested cwd.
Resolved/action context identity includes locality and remote provider generations, not cwd alone.
Remote tmux/nvim identities never invoke local binaries or local RPC sockets.
Reconnect, restore, connection-generation replacement, helper replacement, and pane close invalidate every registration.
Bridge failure preserves native SSH, tmux, nvim, and terminal behavior.
Directional movement has no bridge method or capability; terminal input reaches the remote tools unchanged.
Arbitrary actions, commands, credentials, clipboard, settings, diagnostics, and local paths are rejected.
```

Unblocks: file-preview.06, terminal-context.07, activity-diagnostics.03, hardening.03

Reference notes: ADR 33 owns the remote bridge, typed remote context target, strict
allowlists, deployment, and degradation behavior. Full tmux output streaming remains
outside this context and capability task.

### activity-diagnostics.03: Diagnostics Panel

Track: Activity and Diagnostics
Size: L
Technical risk: medium
UX risk: medium

Purpose: Add a user/debug-visible diagnostics surface for action context, local and
remote terminal context, database summary, activity events, and service health.

Explicit prerequisites: Activity store, runtime traces, terminal restore, and remote
tool context.

Depends on: activity-diagnostics.01, activity-diagnostics.02, storage-restore.03,
terminal-context.06

Exit criteria / evidence:

```text
Diagnostics can copy redacted action and terminal context.
Diagnostics can show database summary and recent activity failures.
Remote context shows provider kind, capability state, and stale/unavailable reason.
Connection and tool generation presence is visible without raw IDs, paths, hosts, or tokens.
Reconnect and restore invalidation can be verified without exposing remote payloads.
Diagnostics exposes enough bounded data to validate focus, cwd, restore, and bridge issues.
```

Unblocks: activity-diagnostics.04, hardening.01

Reference notes: cmux surface health and t3code trace inspection support early
diagnostics. ADR 33 requires allowlisted remote bridge state rather than raw identity
or payload copying.

### ssh.04: Remote Files Capability Reads

Track: SSH
Size: XL
Technical risk: high
UX risk: high

Purpose: Add authenticated `ibudo-remote` directory listing, stat, and file-read RPC
for remote file tree and previews.

Explicit prerequisites: Remote capability transport, remote cwd tracking, and runtime
trace policy.

Depends on: ssh.12, ssh.03, activity-diagnostics.02

Exit criteria / evidence:

```text
Remote directory listing runs off UI thread.
Remote file preview handles latency and errors.
Every request binds pane, connection generation, helper session, and remote root.
Tool-originated roots and paths also bind tool instance and tool generation.
Manual and profile channels preserve their owning pane launch semantics.
OpenSSH failure before authenticated helper handshake remains unclassified.
After helper handshake, helper, protocol, and read failures remain distinct.
An interactive authentication requirement makes the capability unavailable without a claimed method or cause.
Stale results are discarded after focus, connection-generation, launch-identity, helper, or root changes.
Remote paths and profile, credential, destination, and helper metadata are absent from diagnostics.
```

Unblocks: file-preview.06, terminal-context.07

Reference notes: ADR 7 and ADR 32 make `ibudo-remote` filesystem RPC canonical. SFTP
is a possible future fallback, not the ownership model for this task.

### file-preview.06: Remote File Tree And Preview

Track: File Tree and Preview
Size: XL
Technical risk: high
UX risk: high

Purpose: Expose remote file tree and read-only previews from authenticated remote
capability reads.

Explicit prerequisites: Remote cwd tracking, remote tool context, and remote files
capability reads.

Depends on: ssh.03, ssh.04, terminal-context.06

Exit criteria / evidence:

```text
Remote file tree follows focused SSH pane remote context.
Remote context precedence is nvim, then tmux, then trusted remote shell cwd.
Remote previews show loading, error, unavailable, and oversized states.
Sidebar state follows pane, helper, connection, cwd source, tool instance, and tool generation.
Captured file panes retain immutable remote location provenance and never retarget.
Focus, connection-generation, launch-identity, helper, root, or tool-generation change discards stale results.
Missing profiles or local-device-only credentials after restore show recoverable unavailable state.
Restore begins without tool registrations and may fall back only to fresh trusted shell cwd.
Local file actions are not offered for remote paths unless supported.
Remote paths never enter local file services.
```

Unblocks: terminal-context.07, composer.06, hardening.03

Reference notes: ADR 32 binds remote reads to launch identity and helper generation.
ADR 33 adds remote tool identity/generation. Ibudo treats remote context as structured
SSH context, not local filesystem paths.

### terminal-context.07: Remote Nvim To Ibudo File Routing

Track: Terminal Context
Size: L
Technical risk: high
UX risk: high

Purpose: Let a registered remote nvim instance open or focus its current, selected,
or explicit remote file in an Ibudo-owned read-only remote preview pane.

Explicit prerequisites: Remote tool bridge, remote files capability reads, and remote
file tree/preview UI.

Depends on: terminal-context.06, ssh.04, file-preview.06

Exit criteria / evidence:

```text
Remote nvim requests use typed remote file locations bound to tool and connection generation.
Current-buffer, selected-path, and explicit-path requests validate against trusted remote nvim context.
Relative paths resolve remotely against trusted nvim cwd before dispatch.
Existing matching remote preview panes focus by immutable remote provenance.
New requests route through remote Files RPC and never local filesystem or local nvim policy.
Reconnect, unregister, helper replacement, and stale tool generation reject pending requests.
Bridge failure leaves native nvim behavior intact.
```

Unblocks: hardening.03

Reference notes: ADR 33 keeps remote path routing separate from local nvim RPC and
from the low-rate bridge transport itself.

### composer.06: Remote File And Changes Comments

Track: Composer
Size: L
Technical risk: high
UX risk: high

Purpose: Create ephemeral composer comments from selected remote file-preview and
Changes lines without converting remote locations into local paths.

Explicit prerequisites: Local file-preview and diff comments, remote tool context,
remote file tree/preview UI, and the completed remote Git service.

Depends on: composer.04, composer.05, terminal-context.06, file-preview.06;
completed remote Git work documented in `2026-09-29-ibudo-remote-git-completion.md`.

Exit criteria / evidence:

```text
Remote preview selections create chips with typed remote provenance and selected range.
Remote Changes selections use the existing inline comment workflow with captured repository, source, side, and range.
Chip identity includes capability session, connection generation, cwd source, and tool generation when present.
Connection-generation, launch-identity, helper, or tool-generation change marks the chip unavailable.
Unavailable sources retain captured comments for output and deletion without rebinding to a new source.
Summary navigation uses the exact captured remote source and never a local path route.
Chip rendering never reads remote content through local filesystem services.
The existing shared formatter serializes local and remote comments consistently.
Chips remain draft-scoped and clear on send/discard.
```

Unblocks: hardening.03

Reference notes: The user extended this task to remote Changes comments after remote
Git gained an explicit owner. Clipboard work is excluded because formatted Copy
already exists. Design: `2026-09-29-ibudo-composer-06-design.md`.

### ports.02: Ports Panel

Track: Ports
Size: M
Technical risk: medium
UX risk: medium

Purpose: Add visible Ports panel with detected port rows and actions.

Explicit prerequisites: Port detection and port-to-browser workflow.

Depends on: ports.01, browser.04

Exit criteria / evidence:

```text
Ports panel shows local-machine scoped ports.
Rows can copy URL or open in browser.
Stale rows are refreshed or marked clearly.
```

Unblocks: hardening.03

Reference notes: Ibudo docs define Ports as local-machine scoped.

## Layer 7: Hardening, Packaging, Scale

### activity-diagnostics.04: Event Stream And CLI Diagnostics

Track: Activity and Diagnostics
Size: L
Technical risk: medium
UX risk: medium

Purpose: Add local event stream and CLI-readable diagnostics for workspace, pane, surface, action, notification, and service events.

Explicit prerequisites: CLI/control contract and diagnostics panel.

Depends on: command-system.04, activity-diagnostics.03

Exit criteria / evidence:

```text
Events have monotonic sequence and boot identity.
Clients can resume or detect resume gaps.
Snapshot commands exist for catch-up.
Slow consumers are bounded.
CLI can read diagnostics without unstable UI scraping.
Remote tool registration, degradation, and reconnect events remain bounded and redacted.
```

Unblocks: hardening.01, command-system.06

Reference notes: cmux events stream is the main reference. Remote tool events retain
producer pane/session generation for staleness without exposing tool identity, path,
socket, token, or payload.

### command-system.06: User-Facing CLI Implementation

Track: Command System
Size: XL
Technical risk: high
UX risk: medium

Purpose: Implement the user-facing `ibudo` CLI for opening, focusing, listing, and controlling app windows, workspace tabs, panes, and actions.

Explicit prerequisites: Local app control endpoint and event stream.

Depends on: command-system.05, activity-diagnostics.04

Exit criteria / evidence:

```text
ibudo --help and --version work without app connection.
CLI can list the current workspace tab and pane tree, with workspace-level addressing available when workspace controls are introduced.
CLI can focus panes and run safe actions.
JSON output is stable for scripting commands.
Errors use stable codes.
Remote helper shims cannot invoke this generic CLI/action authority through the bridge.
```

Unblocks: hardening.04

Reference notes: cmux CLI contract should guide handle formats and socket/no-socket
behavior. Helper-facing local integration is covered by command-system.05. ADR 33
keeps the remote bridge on a separate restricted protocol without generic CLI access.

### hardening.01: Startup And Recovery Hardening

Track: App Shell
Size: L
Technical risk: high
UX risk: high

Purpose: Harden startup, config failure, DB recovery, restore reset, service readiness, and diagnostics capture.

Explicit prerequisites: Diagnostics panel and event stream.

Depends on: activity-diagnostics.03, activity-diagnostics.04

Exit criteria / evidence:

```text
App starts with invalid config using defaults plus diagnostics.
Corrupt session restore can be reset without deleting user data.
Startup readiness is observable.
Failure paths produce actionable diagnostics.
```

Unblocks: hardening.04

Reference notes: t3code readiness gates and traces inform startup verification.

### hardening.02: Large Repo And Git Scale

Track: Git and Changes
Size: XL
Technical risk: high
UX risk: high

Purpose: Validate Git and Changes behavior on large repos, large diffs, many files, conflicts, and slow operations.

Explicit prerequisites: Git refresh coordination and history/stash workflows.

Depends on: git-changes.06, git-changes.07

Exit criteria / evidence:

```text
Large status refresh does not block UI.
Large diff has bounded rendering behavior.
Conflict bucket/status is detected.
Git lock/auth/hook failures are visible and retryable.
Performance evidence is captured in traces.
```

Unblocks: hardening.04

Reference notes: cmux diff viewer and t3code async traces both support scale hardening.

### hardening.03: Surface UX Pass

Track: App Shell
Size: L
Technical risk: medium
UX risk: high

Purpose: Validate key workflows across terminals, panes, file tree, Git, composer, browser, snippets, ports, and diagnostics.

Explicit prerequisites: Core surfaces and cross-surface workflows.

Depends on: composer.05, composer.06, git-changes.09, ports.02, browser.04,
file-preview.06, terminal-context.06, terminal-context.07

Exit criteria / evidence:

```text
Primary workflows have manual verification notes.
Screenshots cover common desktop sizes.
No visible overlap in primary shell regions.
Keyboard-heavy flows are usable without mouse dependence.
Tool-navigation keys reach local and SSH terminal programs unchanged.
Separate Ibudo pane-focus shortcuts never change tmux pane or Neovim split selection.
Context-aware panels follow remote nvim, tmux, then shell precedence and recover after reconnect.
User-reported awkwardness remains unresolved until revalidated.
```

Unblocks: hardening.04

Reference notes: Ibudo's operating principles require real behavior validation,
especially for UX and interaction quality. Remote bridge wording, shortcut
separation, tool-owned movement, panel fallback, reconnect, and unavailable states
require user-owned verification.

### hardening.05: Terminal Mux Ownership And Scale

Track: Terminal
Size: XL
Technical risk: high
UX risk: high

Purpose: Decide whether Ibudo should own terminal mux responsibilities itself, including live PTY/session lifecycle, renderer attachment and detachment, bounded scrollback, text inspection, and terminal scale behavior.

Explicit prerequisites: Local terminal lifecycle, terminal key/clipboard behavior, terminal metadata, structural restore, workspace restore, CLI/control contract, event stream, and the tmux substrate spike findings.

Depends on: terminal.02, terminal.04, terminal.05, storage-restore.02, workspace.03, command-system.04, activity-diagnostics.04

Exit criteria / evidence:

```text
The chosen terminal-session ownership model is documented.
Hidden terminal panes have measured memory behavior under workspace/tab churn.
Text inspection has a product-owned contract that does not require screenshots.
Full-screen TUI behavior is validated against resize, alternate screen, terminal queries, OSC 52, mouse modes, and hide/show.
Protocol ownership is explicit: terminal replies, user input, renderer state, and PTY/session state have one clear authority.
```

Unblocks: none

Reference notes: `docs/spikes/2026-06-27-ibudo-tmux-substrate-findings.md`
records why tmux attach, tmux-control text-view, and tmux-control Ghostty replay remain
spikes. terminal-context.06 owns remote tool context and explicit capabilities only;
it does not establish tmux transport, renderer, scrollback, movement, or mux
ownership. Ibudo-owned mux work
should not proceed until the app needs this scale boundary more than the remaining
core surfaces.

### hardening.04: Packaging And Distribution Readiness

Track: App Shell
Size: XL
Technical risk: high
UX risk: medium

Purpose: Prepare signing, packaging, updateable bundled resources, local config paths, logs, traces, crash artifacts, and first distribution path.

Explicit prerequisites: Startup hardening, CLI implementation, large repo hardening, surface UX pass.

Depends on: hardening.01, command-system.06, hardening.02, hardening.03

Exit criteria / evidence:

```text
Packaged app launches outside the dev environment.
Bundled web assets load from app resources.
Logs, traces, SQLite, config, and keymap paths resolve correctly.
Signing/notarization path is documented or verified.
Crash/recovery artifacts are discoverable.
```

Unblocks: none

Reference notes: cmux bundled diff assets and macOS packaging practices are directly relevant.

## Deferred By Dependency, Not Priority

These tasks are visible but intentionally depend on earlier layers:

```text
Remote Git in SSH contexts depends on SSH helper depth and Git service abstraction.
Remote diff selection chips are owned by composer.06, using composer.05 and the completed remote Git service.
Line-level staging depends on stable hunk staging and renderer/native range contracts.
Full accessibility audit depends on stable surface behavior.
Process/session restore depends on terminal lifecycle, safety policy, and replay risk decisions.
Public plugin API depends on stable command, event, storage, and UI extension contracts.
```
