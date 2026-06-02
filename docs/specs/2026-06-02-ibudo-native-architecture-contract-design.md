# Ibudo Native Architecture Contract Design

Date: 2026-06-02

## Purpose

This document defines Ibudo's native architecture contract for `architecture-contracts.01`.

It locks the macOS native shell direction, the approved runtime stack, and the ownership boundary between native app models and embedded renderers.

## Architecture Contract

Ibudo is a native macOS desktop app with selective embedded web surfaces.

Swift, AppKit, and SwiftUI own the app shell, lifecycle, panes, commands, storage, diagnostics, and authoritative product state. Embedded web surfaces are allowed only as generic browser panes or bundled renderers behind native-owned bridges.

External runtimes, CLIs, stores, and renderers are adapters beneath Ibudo domain models. They do not become Ibudo's product state model.

## Runtime Stack

| Runtime piece | Role |
| --- | --- |
| Swift/AppKit/SwiftUI | Native app shell, windows, panes, chrome, menus, settings, command routing, lifecycle. |
| Bonsplit | Split layout mechanics only. |
| libghostty | Local terminal rendering and PTY-backed terminal surfaces where feasible. |
| WKWebView browser pane | Generic browser surface with URL, profile, title, lifecycle, and restore policy owned by native pane records. |
| WKWebView bundled renderers | Rich local rendering, initially diff/Changes rendering with Svelte and Pierre Diffs. |
| SQLite | App-managed state, session restore, activity events, snippets, caches, and indexes. |
| TOML | User-editable app config. |
| JSONC | User-editable keymaps. |
| Keychain | Secrets and tokens. |
| `git` CLI | Local Git operation execution. |
| `gh` CLI | Scoped GitHub PR operation execution. |
| system `ssh` | Interactive SSH terminal sessions. |
| `ibudo-remote` | Optional helper-backed remote filesystem and capability layer. |

## Native Ownership

Native app models and services own:

- app and window lifecycle
- workspace tabs, pane slots, pane contents, focus, and restore intent
- terminal, SSH, browser, file preview, and diff pane runtime lifecycle
- command/action registry, key routing, menus, shortcuts, palette dispatch, and confirmations
- SQLite, TOML, JSONC, Keychain, config loading, validation, reload, and recovery
- Git and GitHub operation queues, parsed state, stale checks, and diagnostics
- local and remote file operation policy, preview decisions, and safety checks
- composer drafts, image attachments, comment chips, paste targets, and outgoing text serialization
- activity events, diagnostics, recovery events, and runtime trace policy
- destructive confirmations, permission boundaries, and user-visible failure routing

Views and renderers may expose controls, but they dispatch through native-owned actions and domain handlers.

## Embedded Renderer Ownership

Embedded renderers may own transient render state:

- local render tree state
- scroll position and viewport state
- visible text or diff selection
- expanded and collapsed visual rows
- syntax highlighting workers and renderer-side virtualization
- browser navigation internals for generic browser panes
- transient affordances that do not change product state

Embedded renderers must not own:

- pane identity
- persisted app or session state
- Git mutations
- file mutations
- composer comment chips
- command dispatch authority
- destructive confirmations
- diagnostics source of truth
- cross-pane retargeting
- storage writes

Renderer-to-native messages are typed intents. Native revalidates every intent before it can mutate state or external resources.

## Embedded Surface Policy

Ibudo allows two WKWebView surface classes.

### Generic Browser Panes

Browser panes may load arbitrary user and navigation URLs. Native pane records own URL, profile ID, title, lifecycle, restore policy, and browser actions.

The detailed browser pane policy is owned by `browser.01`.

### Bundled Renderers

Bundled renderers load app resources, not arbitrary network URLs. The initial bundled renderer is the diff/Changes renderer using Svelte and Pierre Diffs.

Bundled renderers receive typed native payloads and emit typed intents such as:

- selection changed
- create comment chip
- stage hunk
- unstage hunk
- discard hunk
- copy patch
- navigate to file or hunk
- request more diff content

Native owns action availability, stale-state checks, destructive confirmations, operation execution, persistence, and diagnostics for every renderer intent.

Bridge APIs are allowlisted by surface type. Renderer failures degrade the containing pane or surface and record diagnostics.

## Storage And Config Boundaries

SQLite is the app-owned store for session restore, app state, snippets, activity events, caches, and indexes. UI surfaces and embedded renderers never write SQLite directly.

TOML is the source of truth for app config. The settings GUI edits the same TOML-backed model.

JSONC is the source of truth for keymaps.

Keychain owns secrets. SQLite, TOML, and JSONC do not store tokens or credentials.

## External Tool Boundaries

`git` owns local Git execution semantics. Ibudo owns repo models, parsing, operation queues, stale-state checks, confirmations, and UI failure routing.

`gh` owns GitHub API access for scoped PR workflows. Ibudo owns parsing, availability, confirmations, and diagnostics.

system `ssh` owns interactive SSH compatibility. Ibudo owns SSH pane identity, lifecycle, restore intent, and optional helper-backed remote capability state.

`ibudo-remote` is a capability adapter. It is not required for interactive SSH terminal usability.

Downstream surfaces must use app-owned services instead of shelling out directly.

## Downstream Citation Rules

`app-shell.01` should cite this contract for the native app shell direction and initial runtime assumptions.

`terminal.01` should cite this contract for the libghostty role and the rule that terminal lifecycle is native-owned.

`browser.01` should cite this contract for the allowed WKWebView browser pane class.

`git-changes.04` should cite this contract for the bundled renderer class, typed bridge, and native authority over Git mutations and diff safety.

## Exclusions

This contract excludes:

- a web-first app shell
- renderer-owned persistence
- renderer-owned Git or file mutations
- renderer-owned command dispatch authority
- renderer-owned destructive confirmations
- hidden cloud, hosted backend, account, sync, telemetry, or collaboration requirements
- replacing SQLite, TOML, JSONC, `git`, `gh`, or system `ssh` with product-state ownership by external tools

## Completion Evidence

`architecture-contracts.01` is complete when:

- the runtime stack is documented
- native shell and embedded renderer roles are explicit
- the ownership boundary between native models and embedded renderers is explicit
- SQLite, TOML, JSONC, `git`, `gh`, system `ssh`, and `ibudo-remote` roles are documented
- downstream tasks can cite this contract when implementing app shell, terminal, browser, and bundled diff renderer work
