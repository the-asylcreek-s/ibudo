# Ibudo Dependency Roadmap Design

Date: 2026-06-02

## Purpose

This document defines how Ibudo's implementation roadmap is organized.

The roadmap is not a priority list, release plan, or first-vs-future split. It is a dependency map. It shows what needs to exist before other work can be done safely, while keeping all known goals visible so priorities can be chosen over time.

The task catalog lives separately in:

```text
docs/specs/2026-06-02-ibudo-task-catalog.md
```

## Roadmap Contract

Ibudo uses dependency layers with explicit prerequisites per task.

Each task belongs to the first layer where its prerequisites can reasonably exist. A task can still be chosen by current priority, but the roadmap should make missing dependencies clear before work begins.

Tasks are grouped by product-surface and foundation tracks, not by engineering-only subsystems. Cross-cutting foundations remain visible as their own tracks because they are real deliverables.

## Task Schema

Each catalog task should use this shape:

```text
ID
Layer
Track
Size
Technical risk
UX risk
Purpose
Explicit prerequisites
Depends on
Exit criteria / evidence
Unblocks
Reference notes
```

Task size labels:

```text
S = narrow, low integration
M = one subsystem or clear integration
L = multi-subsystem
XL = foundational or high-risk
```

Risk labels:

```text
low
medium
high
```

Risk is split into:

```text
Technical risk
UX risk
```

## Layer Semantics

### Layer 0: Product And Architecture Contracts

Decisions, boundaries, schemas, accepted non-goals, and local reference lessons.

This layer reduces ambiguity before implementation. It should answer what Ibudo is, what it is not, and which ownership boundaries must stay stable.

### Layer 1: Native App Foundation

Buildable macOS app, app lifecycle, window shell, base package structure, and native runtime choices.

This layer proves the app can launch, render a native shell, and host future surfaces without relying on temporary structure.

### Layer 2: Identity, Actions, Storage, Diagnostics

Stable IDs, app state identity, action registry, config and keymap loading, SQLite storage, activity events, and debug surfaces.

This layer comes before broad pane work because identity, command dispatch, persistence, and diagnostics are expensive to retrofit after multiple surfaces exist.

### Layer 3: Pane And Layout Runtime

Workspace tabs, split tree, pane focus, pane lifecycle, pane movement, and restore-safe layout state.

This layer makes panes a reliable unit of context, focus, lifecycle, and restore.

### Layer 4: Core Interactive Surfaces

Terminal, SSH terminal, file preview, Git panel, browser pane, composer, snippets, and initial panels.

This layer adds usable product surfaces on top of the app and pane runtime.

### Layer 5: Context-Aware Services

Cwd and repo scoping, file watching, Git refresh, SSH/SFTP reads, port detection, search, indexing, and background service coordination.

This layer makes surfaces follow the right context without retargeting incorrectly.

### Layer 6: Cross-Surface Workflows

Composer chips, diff comments, paste targeting, Git-to-composer context, browser/file/Git handoffs, and richer command flows.

This layer depends on multiple surfaces being stable enough to coordinate.

### Layer 7: Hardening, Packaging, Scale

Performance, recovery, accessibility pass, packaging, crash diagnostics, large repo behavior, large diff behavior, and production readiness.

This layer validates the product under real use and failure modes.

## Tracks

Use these tracks:

```text
App Shell
Panes and Layout
Terminal
SSH
File Tree and Preview
Git and Changes
Composer
Browser
Snippets
Ports
Activity and Diagnostics
Settings and Keymaps
Storage and Restore
Command System
```

## Reference Lessons

### Muxy

Muxy shows that terminal context, split layout, source control, file tree, rich input, and session restore are connected but separately owned surfaces. Ibudo should borrow the dependency lesson: layout and terminal context must be reliable before Git and richer cross-surface workflows can feel coherent.

### cmux

cmux shows the value of stable IDs, command contracts, event streams, surface health diagnostics, and bundled WebKit-rendered diff surfaces. Ibudo should define control contracts and event/debug behavior early, even if the CLI and automation surface are implemented after the contract exists.

### t3code

t3code shows that typed boundaries, ordered pushes, readiness gates, queue-backed workers, and local trace artifacts make async systems testable. Ibudo should use the same principle for Git refreshes, file watching, SSH/SFTP, port scanning, and diagnostics.

### Warp

Warp shows that a custom runtime can work but carries significant framework, locking, feature-flag, and cross-platform complexity. Ibudo should keep model ownership and setting discoverability disciplined without adopting unnecessary framework breadth.

### Zed

Zed shows the value of modular structure and high-performance native architecture, but Ibudo should remain narrower than a code editor. File views should stay preview/reference surfaces, not become an editor.

## How To Use The Roadmap

Use the catalog to choose work by priority, but check prerequisites before starting.

When a task is selected:

1. Confirm every listed dependency exists.
2. Verify the prerequisite behavior with evidence when possible.
3. Implement the smallest reversible step that satisfies the task.
4. Validate the exit criteria directly.
5. Mark newly unblocked tasks as available.

If a dependency is missing, either do that dependency first or explicitly split the selected task into a smaller task whose prerequisites exist.

## Evidence Standard

Exit criteria should use observable evidence. Acceptable evidence includes:

```text
Passing tests
Runtime logs
Trace or event output
Screenshots
Manual reproduction notes
Persisted state inspection
CLI command output
Crash or recovery artifact inspection
```

Code that looks correct is not enough for UX, performance, scrolling, rendering, timing, state restore, terminal lifecycle, focus routing, or async service behavior.

## Scope Rules

The roadmap should not hide foundation work under product tasks.

The roadmap should not convert dependency order into priority.

The roadmap should not introduce first-vs-future categories.

The roadmap should keep non-goals visible where they prevent scope creep:

```text
No full code editor
No cloud sync
No multi-user collaboration
No agent orchestration as the core product
No public plugin API initially
No PR review panes
No process/session restore after app restart initially
```

## Open Questions

These questions can be resolved separately without changing the roadmap structure:

```text
Exact Swift package/module boundaries
Exact first CLI command set
Exact theme/config UI scope
Exact Browser pane policy defaults
Exact SSH/SFTP helper implementation details
Exact large-diff thresholds
```
