# Ibudo Command System 01 Design

Date: 2026-06-03

## Purpose

This document defines the design for `command-system.01: Stable Action Registry`.

The task adds Ibudo's native command-system foundation: stable action descriptors, registry lookup, availability evaluation, context snapshots, dispatch contracts, confirmation gating, payload validation, and structured failure diagnostics.

## Reference Contracts

This design cites:

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for the `command-system.01` purpose, dependencies, and exit criteria.
- `docs/architecture-decisions/05-command-and-action-registry.md` for stable action IDs, descriptor metadata, central dispatch, availability, command palette derivation, and side-effect policy.
- `docs/architecture-decisions/12-keymaps-and-shortcut-routing-architecture.md` for the rule that keymaps bind shortcuts to stable action IDs.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md` for focused pane, terminal-like pane, panel, repo, and context snapshot semantics.
- `docs/specs/2026-06-02-ibudo-native-architecture-contract-design.md` for native ownership of command routing, confirmations, and renderer intent validation.
- `docs/specs/2026-06-03-ibudo-settings-keymaps-01-design.md` for JSONC keymap ownership and the earlier deferral of action ID validation until a registry exists.
- `docs/architecture-decisions/13-activity-log-and-diagnostics-architecture.md` and `docs/architecture-decisions/22-error-handling-and-recovery-model.md` for dispatch failure diagnostics and later Activity Log integration.
- `docs/specs/2026-06-02-ibudo-app-shell-03-design.md` and `IbudoCore.ModuleBoundaryDescriptor.futureModules` for the `IbudoCommands` module boundary.

## Decision

Implement the command-system foundation as a pure native module, `IbudoCommands`.

`IbudoCommands` owns action descriptors, registry behavior, context snapshots, availability checks, dispatch results, confirmation gating, and built-in action registration. Views, menus, key routing, command palette UI, pane runtime, terminal runtime, and Git services remain outside this task.

The registry should register the action IDs already present in the default keymap so future keymap validation, shortcut routing, menus, and palette work can use real metadata immediately. Actions whose backing runtime does not exist yet return `unavailable(reason:)` through the dispatcher.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Real descriptors with unavailable-by-default handlers | Selected | Provides stable action identity and dispatch evidence without pulling in UI, pane, terminal, or Git runtime work. |
| Registry shell only | Rejected | It leaves current keymap action IDs abstract and weakens lookup, validation, and dispatch evidence. |
| Full initial action implementations | Rejected | It crosses into key routing, command palette, pane runtime, terminal runtime, and Git tasks. |

## Module Boundary

| Target | Responsibility |
| --- | --- |
| `IbudoCommands` | Action descriptor catalog, registry, availability, context snapshot values, payload validation, dispatch contracts, confirmation gating, and command-system tests. |
| `IbudoCore` | Shared primitives that other modules already need, including `ActionID`, `ActionRequest`, diagnostics primitives, identity types, and pane context enums. |
| `IbudoStorage` | TOML/JSONC loading. It should not import `IbudoCommands` in this task. |
| `IbudoAppShell` and `Ibudo` | No command-system UI or menu wiring in this task. |

`IbudoCommands` should import only `Foundation` and `IbudoCore`. It should not import SwiftUI, AppKit, SQLite, WebKit, libghostty, or external process APIs.

## Descriptor Model

`ActionDescriptor` is the registry source of truth for action identity and behavior metadata.

Descriptor fields:

| Field | Purpose |
| --- | --- |
| `id` | Stable persisted action ID, using lowercase `namespace.snake_case`. |
| `title` | User-facing title for later menus, settings, and palette rows. |
| `category` | Grouping for later settings and command palette UI. |
| `context` | Leaf action context such as `Workspace`, `TerminalPane`, or `GitPanel`. |
| `payloadSchema` | Allowed payload keys and primitive value types. |
| `sideEffects` | Flags for session, config, external state, and diagnostics behavior. |
| `requiresConfirmation` | Whether dispatch must stop for confirmation before handler execution. |
| `recordsActivity` | Whether meaningful results should be eligible for later Activity Log persistence. |
| `availability` | Evaluates whether the action can run in a supplied context snapshot. |
| `handler` | Executes the action after lookup, payload validation, availability, and confirmation checks. |

`ActionDescriptor` must not contain shortcut bindings. JSONC keymaps own shortcut bindings. Shortcut display later comes from resolved keymap bindings, not descriptor metadata.

If settings or palette UI later needs to show default shortcuts, it should compare the active keymap against `IbudoKeymap.defaults`.

## Action Context Snapshot

`ActionContextSnapshot` is a value captured by the caller and passed into availability checks and dispatch.

Initial fields should be optional and synthetic-test friendly:

| Layer | Fields |
| --- | --- |
| App/window | focused window ID when available, modal state, config state, keymap state. |
| Workspace tab | workspace tab ID, index, title. |
| Focused pane | pane content ID, index, kind, title, local cwd, remote cwd. |
| Terminal-like pane | last focused terminal-like pane ID, local cwd, remote cwd. |
| Panel | active panel mode and selected item summary. |
| Repo | repo root, branch, staged state, unstaged state. |

Most fields are nil until pane, terminal, panel, and Git runtime tasks exist. This is intentional. The dispatcher still has a stable contract, and tests can use synthetic snapshots to prove availability behavior.

## Availability

`ActionAvailability` has three states:

| State | Meaning |
| --- | --- |
| `available` | Dispatcher may proceed to confirmation and handler execution. |
| `unavailable(reason, diagnosticCode)` | Action exists but cannot run in the supplied context. |
| `hidden(reason, diagnosticCode)` | Action exists but should not appear in normal discovery for the supplied context. |

The dispatcher only executes `available` actions. Future-surface actions use `unavailable(reason:)`, not a separate implementation-pending status.

The user-facing result should describe the current context, not Ibudo's roadmap. Examples:

- `No focused terminal pane is available.`
- `Pane runtime is not available yet.`
- `No Git repository is available for the focused context.`

## Dispatch Model

`ActionDispatcher` is a small service over an `ActionRegistry`.

Dispatch flow:

1. Look up descriptor by `ActionRequest.id`.
2. Validate payload against the descriptor schema.
3. Evaluate availability against the supplied `ActionContextSnapshot`.
4. Return `unavailable` without executing if the action is unavailable or hidden.
5. Return `requiresConfirmation` without executing if confirmation is required and not confirmed.
6. Execute the handler.
7. Return success or failure with user-facing message and diagnostic metadata.

`ActionDispatchResult` states:

| State | Meaning |
| --- | --- |
| `succeeded(receipt)` | Handler completed and may report changed state or diagnostic metadata. |
| `unavailable(reason, diagnosticCode)` | Action was known but could not run in the supplied context. |
| `requiresConfirmation(prompt)` | Dispatcher blocked a confirmation-required action before handler execution. |
| `failed(message, diagnostic)` | Handler or validation failed with user-facing and diagnostic details. |

Confirmation gating belongs in the dispatcher so shortcuts, palette rows, menus, buttons, renderer intents, and future CLI/debug entrypoints cannot bypass destructive-action policy.

## Payload Validation

Payload validation should be intentionally small for this task.

Supported payload value types:

- string
- number
- bool
- null

Validation rules:

- Unknown action IDs fail before availability or handler execution.
- Unknown payload keys fail before availability or handler execution unless the schema explicitly allows passthrough.
- Wrong primitive payload types fail before availability or handler execution.
- Missing required payload keys fail before availability or handler execution.
- Parameterized keymap bindings already parse into typed payload values; command-system validation should validate those values against descriptor schema later when a caller bridges keymap bindings into `ActionRequest`.

## Built-In Action Catalog

`command-system.01` should register descriptors for the current default keymap action IDs:

| Action ID | Context | Day-one behavior |
| --- | --- | --- |
| `command_palette.open` | `Workspace` | Registered, unavailable until palette UI exists. |
| `settings.open` | `Workspace` | Registered, unavailable until settings UI exists. |
| `pane.split_right` | `TerminalPane` | Registered, unavailable until pane runtime exists unless a synthetic test handler is injected. |
| `pane.split_down` | `TerminalPane` | Registered, unavailable until pane runtime exists unless a synthetic test handler is injected. |
| `terminal.clear` | `TerminalPane` | Registered, unavailable without a focused terminal pane. |
| `pane.close` | `TerminalPane` | Registered, unavailable until pane runtime exists. |
| `git.commit` | `GitPanel` | Registered, unavailable without repo context. |
| `git.discard_selected` | `GitPanel` | Registered, confirmation-required, unavailable without repo context and a selected target. |

Side-effect policy:

| Action ID | Policy |
| --- | --- |
| `pane.split_right`, `pane.split_down`, `pane.close` | `mutatesSession = true`. |
| `terminal.clear` | Terminal context only; does not mutate persisted session by itself. |
| `git.commit` | `mutatesExternalState = true`, `recordsActivity = true`. |
| `git.discard_selected` | `mutatesExternalState = true`, `requiresConfirmation = true`, `recordsActivity = true`. |
| `command_palette.open`, `settings.open` | App/UI actions; no external mutation. |

## Registry Validation Bridge

`ActionRegistry` should expose validation helpers for later keymap and settings tasks:

- `contains(id:)`
- `descriptor(for:)`
- `allDescriptors()`
- `validate(request:)`
- `canonicalID(for:)`

Deprecated aliases are not required in day-one built-ins, but the model should support them. Renamed action IDs should later load with diagnostics instead of hard failure.

`IbudoStorage` should not be changed to depend on `IbudoCommands` in this task. The safer boundary is to keep keymap parsing independent and let `command-system.02` or a later settings integration task wire registry-backed action ID validation during effective keymap reload.

## Diagnostics

Dispatch failures should carry structured diagnostics but should not write SQLite Activity Log entries in this task.

Failure diagnostics should include:

- action ID
- `DiagnosticDomain`
- `DiagnosticSeverity`
- `RecoveryKind`
- concise user-facing message
- diagnostic code
- relevant context identifiers when available

Later `activity-diagnostics.01` can persist dispatch failures and recovery events using this result shape.

## Testing

Unit tests should cover:

- duplicate action registration is rejected
- lookup by stable ID works
- built-in descriptors include every current default keymap action ID
- descriptors do not own shortcut bindings
- unknown action dispatch returns a user-facing failure
- invalid payload fails before handler execution
- unavailable action does not execute its handler
- confirmation-required action returns `requiresConfirmation` before handler execution
- confirmed action executes
- handler failure includes diagnostic fields
- synthetic context snapshots can make test actions available

Focused verification should run command-system tests first, then the full suite.

## Explicit Exclusions

This task does not implement:

- key event routing
- shortcut conflict resolution
- command palette UI, search, ranking, or recent usage
- menu or toolbar wiring
- SwiftUI command surfaces
- settings UI or keybinding recorder UI
- file watchers or live keymap reload wiring
- pane runtime operations
- terminal runtime operations
- Git or GitHub execution
- Activity Log persistence
- runtime trace files
- confirmation modal UI
- CLI/control socket behavior

## Completion Evidence

`command-system.01` is complete when:

- actions have stable IDs and descriptors
- views do not own action definitions
- dispatcher revalidates availability before execution
- confirmation-required actions cannot execute without dispatcher confirmation
- failures return user-facing reasons and structured diagnostic metadata
- the current default keymap action IDs are registered
- unit tests cover registration, lookup, availability, payload validation, confirmation gating, and dispatch failure
