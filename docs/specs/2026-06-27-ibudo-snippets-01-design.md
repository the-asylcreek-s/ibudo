# Ibudo Snippets 01 Design

Date: 2026-06-27

## Purpose

This document defines the design for `snippets.01: Snippet Store And Model`.

No user-facing clarifying questions remain after the project docs, completion
tracker, current code, and local reference scan. The unresolved choices are
internal storage/model defaults, and this spec fixes them so implementation can
proceed without expanding the task.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for the `snippets.01`,
  `snippets.02`, and `composer.03` boundaries.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed dependencies
  and downstream incomplete tasks.
- `docs/specs/2026-06-02-ibudo-storage-and-restore-contract-design.md` and
  `docs/architecture-decisions/20-data-model-and-storage-architecture.md` for
  SQLite ownership, user-authored data protection, and reset boundaries.
- `docs/specs/2026-06-02-ibudo-storage-restore-01-design.md` and completion
  evidence for the existing `IbudoStorage` target, migration runner, app-owned
  SQLite path, and initial `snippets` table.
- `docs/specs/2026-06-21-ibudo-workspace-03-design.md` and completion evidence
  for session-reset behavior that preserves non-session tables.
- `docs/specs/2026-06-04-ibudo-command-system-03-design.md` and
  `docs/architecture-decisions/05-command-and-action-registry.md` for the
  deferred Root Search `snippet` source and action dispatch boundary.
- `docs/ibudo-decisions.md`, `docs/ibudo-surfaces.md`,
  `docs/architecture-decisions/10-composer-and-paste-targeting-architecture.md`,
  and `docs/architecture-decisions/16-right-sidebar-panel-architecture.md` for
  product intent.
- Local references under `Documents/{zed,warp,muxy,cmux,macterm,t3code}` for
  lessons on passive snippets, saved commands, palette sources, and persistence
  boundaries. `/Users/asyl/Documents/ghostty` was not present.

## Decision

Implement `snippets.01` as a passive, app-global, SQLite-backed snippet model
and typed store.

The existing `snippets` table is sufficient for this task:

```text
id TEXT PRIMARY KEY
title TEXT NOT NULL
body TEXT NOT NULL
created_at TEXT NOT NULL
updated_at TEXT NOT NULL
```

No migration is required for CRUD, restart persistence, or reset-preservation
evidence. Fields such as tags, scopes, prefixes, descriptions, soft-delete
state, FTS indexes, and placeholder metadata remain out of scope until a later
task proves it needs them.

## Scope

In scope:

- Add pure snippet contracts that downstream UI, command, and composer code can
  consume without importing `IbudoStorage`.
- Add `SnippetStore` over the existing SQLite table.
- Support create, read, update, delete, and list operations.
- Persist writes immediately in SQLite transactions.
- Prove snippet rows survive app database reopen.
- Prove session restore reset does not delete snippet rows.
- Keep snippets app-global, not workspace-, cwd-, repo-, terminal-, or SSH-scoped.

Out of scope:

- Snippets panel UI.
- Command palette snippet source.
- `snippet.*` action descriptors or dispatch handlers.
- Copy, paste, terminal send, SSH send, or composer insertion behavior.
- Paste target resolution and terminal-safe paste mechanics.
- Composer draft or composer history persistence.
- Hand-editable snippet files, import/export, sync, tags, folders, aliases,
  favorites, placeholder expansion, or executable saved commands.

## Module Boundary

| Target | Responsibility |
| --- | --- |
| `IbudoCore` | `SnippetID`, `Snippet`, `SnippetDraft`, validation result/error values. |
| `IbudoStorage` | `SnippetStore`, SQL, transactions, timestamp encoding/decoding. |
| `IbudoAppShell` | No change in this task. Existing snippets sidebar placeholder remains inert. |
| `IbudoCommands` | No change in this task. Existing `.snippet` Root Search kind remains reserved for `snippets.02`. |
| `Ibudo` | No runtime wiring unless implementation needs a retained store factory for tests or future assembly. No visible UI change. |

Views, palette rows, action handlers, and composer workflows must not write the
`snippets` table directly. Future entrypoints call a domain store or action
handler that routes through this store.

## Snippet Model

`SnippetID` is a stable raw-value identity. It is not derived from the title, so
renames do not break future references.

```text
Snippet
  id: SnippetID
  title: String
  body: String
  createdAt: Date
  updatedAt: Date

SnippetDraft
  title: String
  body: String
```

Validation:

- `title` is trimmed for storage and must be non-empty.
- `body` is stored exactly as authored and must contain at least one
  non-whitespace character.
- Duplicate titles are allowed.
- Snippets are passive text. They do not run commands, imply trust, capture cwd,
  carry environment variables, or request resume approval.
- `SnippetStore.create` and `SnippetStore.update` must validate drafts before
  writing so invalid snippets cannot be persisted through the typed store.

Timestamps:

- Create sets `createdAt` and `updatedAt` to the same injected or current clock
  value.
- Update preserves `createdAt` and replaces `updatedAt`.
- Store timestamps as ISO-8601 text with fractional seconds, matching existing
  storage stores.
- Reads should tolerate legacy non-fractional ISO-8601 timestamps.
- Invalid snippet timestamps are store corruption for this domain and should
  throw a typed or GRDB-backed read error instead of silently inventing dates.

## SnippetStore API

The store should be a small `Sendable` value over `AppDatabase`, matching
existing storage store patterns.

```text
SnippetStore(database: AppDatabase)

create(id: SnippetID, draft: SnippetDraft, at: Date) throws -> Snippet
snippet(id: SnippetID) throws -> Snippet?
listSnippets() throws -> [Snippet]
update(id: SnippetID, draft: SnippetDraft, at: Date) throws -> Snippet?
delete(id: SnippetID) throws -> Bool
```

Defaults:

- Callers supply IDs. This keeps tests deterministic and lets later action/UI
  flows decide where IDs are minted.
- `create` fails without overwriting when the supplied ID already exists.
- `update` returns `nil` when the row does not exist.
- `delete` returns whether a row was deleted.
- `listSnippets` orders by `updated_at DESC`, then case-insensitive `title ASC`,
  then `id ASC`.
- Search and filtering are not part of `.01`; `snippets.02` can filter the list
  in memory or add a deliberate storage API if UI evidence requires it.

## Reset And Recovery Boundaries

Snippets are user-authored app data. They are not resettable session state.

`diagnostics.reset_session_restore` and `SessionStore.resetSessionRestore()`
must continue deleting only resettable `session_*` rows. `snippets.01` should
add focused evidence that snippet rows remain after that reset path.

Whole-database corruption recovery still follows the storage contract: the bad
database is moved aside and a fresh database is created. This task does not add
snippet-specific backup, export, merge, or recovery UI.

## Downstream Contracts

`snippets.02` may use this model/store to build:

- an app-global snippets panel,
- a command palette snippet source,
- snippet create/edit/delete actions,
- snippet copy actions,
- snippet paste actions that target the focused composer or terminal according
  to action context.

`composer.03` may build on those actions for broader paste targeting and snippet
sends. Large-paste bounds, terminal-focus side effects, terminal encoding, and
composer draft effects belong there, not in `snippets.01`.

Future snippet palette rows must use stable snippet IDs in payloads. Because
generic action rows hide required-payload actions today, snippet palette rows
will need a snippet-specific Root Search source rather than relying only on
parameterized `snippet.paste` action descriptors.

## Testing And Evidence

Pure core tests should cover:

- `SnippetID` identity is stable and title-independent.
- `SnippetDraft` validation trims titles, rejects empty titles, rejects
  whitespace-only bodies, preserves body text, and allows duplicate titles.

Storage SwiftPM tests should cover:

- `create` inserts and returns a snippet with expected timestamps.
- `create` with an existing ID fails and preserves the original row.
- `snippet(id:)` reads a created row.
- `listSnippets` returns deterministic updated-first ordering.
- `create` and `update` reject invalid drafts before writing rows.
- `update` changes title/body/`updatedAt` while preserving `createdAt`.
- `delete` removes only the requested row and reports whether a row was deleted.
- Reopening the same temp SQLite database preserves snippet rows.
- `SessionStore.resetSessionRestore()` preserves snippet rows.
- Invalid persisted timestamps fail read clearly.

Focused verification should run:

```text
just swiftpm-test
git diff --check
```

If implementation touches Xcode target membership or project generation, run the
repo-native generation/build check required by that change.

## Completion Evidence

`snippets.01` is complete when:

```text
Snippet contracts exist in a non-UI target.
SnippetStore exposes typed CRUD over the existing SQLite snippets table.
Snippet data persists across database reopen.
Snippet rows survive session restore reset.
No snippets panel, palette source, paste action, composer behavior, or executable command behavior is added.
Focused SwiftPM storage/core tests pass.
```

## Explicit Exclusions

This task does not implement:

- sidebar snippets panel behavior
- command palette snippet rows
- snippet action registration
- snippet copy/paste/send flows
- terminal, SSH, or composer targeting
- snippet placeholders or tab stops
- snippet scopes, folders, tags, aliases, favorites, import/export, sync, or
  hand-editable snippet files
- saved executable commands or startup-command templates
- migrations beyond the existing table
- diagnostics panel UI or visible reset UI changes
