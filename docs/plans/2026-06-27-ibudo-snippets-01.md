# Ibudo Snippets 01 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Add passive, app-global snippet contracts and a typed SQLite store so snippets can be created, read, updated, deleted, preserved across database reopen, and preserved by session reset.

**Architecture:** Keep snippet domain contracts in `IbudoCore` so future UI, command, and composer work can consume them without importing storage. Implement `SnippetStore` in `IbudoStorage` over the existing `snippets` table, using GRDB transactions and timestamp parsing consistent with current storage stores. Keep this task non-visual and non-runtime: no snippets panel, command palette source, actions, paste routing, composer behavior, or migrations.

**Tech Stack:** Swift 6, SwiftPM, Swift Testing, GRDB, SQLite, `just`.

**Source Spec:** `docs/specs/2026-06-27-ibudo-snippets-01-design.md`

---

## Constraints

- Do not commit unless explicitly requested.
- Keep the work inside `snippets.01: Snippet Store And Model`.
- Satisfy the catalog exit criteria: snippets can be created, read, updated, and deleted; snippet data survives app restart; snippet user data is not cleared by session reset.
- Do not implement `snippets.02` or `composer.03`.
- Do not add snippets panel UI, command palette snippet rows, `snippet.*` actions, action dispatch handlers, copy, paste, terminal send, SSH send, composer insertion, paste target resolution, or terminal-safe paste behavior.
- Do not add hand-editable snippet files, import/export, sync, tags, folders, aliases, favorites, placeholder expansion, executable saved commands, startup-command templates, snippet scopes, workspace scope, cwd scope, repo scope, terminal scope, or SSH scope.
- Do not add or edit migrations or schema files in `snippets.01`. The existing `snippets` table is the storage contract. If evidence shows the table shape is wrong or CRUD cannot be satisfied without schema change, stop and replan.
- Keep snippets passive user-authored text. A snippet does not execute, request approval, carry trust, capture cwd, or carry environment variables.
- Keep storage below UI and command surfaces. Future entrypoints must route through a domain store or action handler, not write the SQLite table directly.
- Code should be self-documenting; do not add explanatory comments instead of clearer names and structure.
- Run Swift/Xcode/`just` commands with elevated permissions when the executor environment supports explicit escalation.
- Xcode tests are not expected for this task. Run `just generate` after adding production Swift files so Xcode target membership is refreshed through the repo-native generator. `Ibudo.xcodeproj/project.pbxproj` may change as generated output. If `Package.swift` or `project.yml` changes become necessary, stop and replan.
- Leave unrelated dirty or untracked files untouched.

## Repo Reconciliation

- Verified unstaged source spec: `docs/specs/2026-06-27-ibudo-snippets-01-design.md`.
- Verified catalog entry: `docs/specs/2026-06-02-ibudo-task-catalog.md` defines `snippets.01` as persisting reusable text snippets as app/global user-authored data, with CRUD, restart survival, and session-reset preservation evidence.
- Verified downstream boundaries: `snippets.02` owns the snippets panel, palette source, snippet paste/copy/edit actions, and panel persistence flows; `composer.03` owns paste targeting and snippet sends.
- Verified completion tracker state: `docs/specs/2026-06-02-ibudo-task-completion.md` marks `snippets.01`, `snippets.02`, and `composer.03` as not started.
- Verified SwiftPM package shape: `Package.swift` already has `IbudoCore`, `IbudoStorage`, `IbudoCoreSwiftPMTests`, and `IbudoStorageSwiftPMTests`; new files under the existing target paths do not require a package target change.
- Verified XcodeGen shape: `project.yml` includes `IbudoCore` and `IbudoStorage` as directory sources; new production files under those directories should not require `project.yml` changes, but `just generate` may refresh `Ibudo.xcodeproj/project.pbxproj`.
- Verified storage seam: `IbudoStorage/AppDatabase.swift` wraps a GRDB `DatabaseQueue`; stores in `IbudoStorage` can use that queue internally.
- Verified schema: `IbudoStorage/InitialSchemaMigration.swift` creates `snippets (id TEXT PRIMARY KEY, title TEXT NOT NULL, body TEXT NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL)`.
- Verified migration list: `DatabaseMigration.defaultMigrations` includes the initial schema, command usage, activity events, and workspace session schema. No snippet migration exists or is needed by the spec.
- Verified reset behavior: `SessionStore.resetSessionRestore()` deletes only `session_*` rows. Existing session tests seed `snippets` as a preserved non-session table, but `snippets.01` still needs focused snippet-store evidence.
- Verified timestamp precedent: storage stores use ISO-8601 text with fractional seconds for writes; `ActivityEventStore` and `CommandUsageStore` throw GRDB-backed errors for invalid persisted timestamps, while `SessionStore` has restore-specific timestamp tolerance. Snippet reads should follow the stricter activity/command pattern from the spec.
- Verified test style: SwiftPM tests use Swift Testing with `@Suite`, `@Test`, and `#expect`.

## File And Ownership Map

- Create: `IbudoCore/Snippets/SnippetContracts.swift`
  Owns `SnippetID`, `Snippet`, `SnippetDraft`, normalized draft output, and validation error/result values.
- Create: `SwiftPMTests/IbudoCoreSwiftPMTests/SnippetContractSwiftPMTests.swift`
  Proves identity stability, validation, title normalization, body preservation, and duplicate-title allowance at the pure model layer.
- Create: `IbudoStorage/Snippets/SnippetStore.swift`
  Owns typed CRUD over the existing `snippets` table, GRDB transactions, row mapping, timestamp encoding/decoding, duplicate-ID failure behavior, and delete/update return semantics.
- Create: `SwiftPMTests/IbudoStorageSwiftPMTests/SnippetStoreSwiftPMTests.swift`
  Proves storage CRUD, ordering, invalid-draft write refusal, duplicate-ID preservation, database reopen persistence, session-reset preservation, and invalid timestamp read failure.
- The four planned create paths above are mandatory for this plan. If different file placement becomes necessary, stop and replan before changing the expected task-owned path set.
- Generated/config output: `Ibudo.xcodeproj/project.pbxproj` may change when `just generate` refreshes the project for the new production files.
- Replan condition: `Package.swift`, `project.yml`
  Keep them unchanged. If current target path assumptions prove false, stop and replan before any package or project spec edit.
- Do not modify: `IbudoAppShell/**`, `IbudoCommands/**`, `Ibudo/**`, `IbudoTerminalRuntime/**`, `IbudoPaneRuntime/**`, command catalog files, app chrome descriptors, composer code, terminal code, or paste routing code.
- Do not modify: `IbudoStorage/InitialSchemaMigration.swift`, `IbudoStorage/DatabaseMigration.swift`, or other schema/migration files. If repository evidence contradicts the verified table shape, stop and replan.

## Contract Shapes

Preferred public contract shape; adapt only to existing repo conventions if the implementation finds a stronger local pattern:

```swift
public struct SnippetID: Hashable, Sendable, RawRepresentable, ExpressibleByStringLiteral

public struct Snippet: Equatable, Sendable {
  public let id: SnippetID
  public let title: String
  public let body: String
  public let createdAt: Date
  public let updatedAt: Date
}

public struct SnippetDraft: Equatable, Sendable {
  public let title: String
  public let body: String
}
```

Preferred store surface from the spec; keep the observable behavior if small signature adjustments are required by existing conventions:

```swift
public struct SnippetStore: Sendable {
  public init(database: AppDatabase)
  public func create(id: SnippetID, draft: SnippetDraft, at: Date) throws -> Snippet
  public func snippet(id: SnippetID) throws -> Snippet?
  public func listSnippets() throws -> [Snippet]
  public func update(id: SnippetID, draft: SnippetDraft, at: Date) throws -> Snippet?
  public func delete(id: SnippetID) throws -> Bool
}
```

Validation is contractual:

```text
stored title = draft.title trimmed of surrounding whitespace
stored body = draft.body exactly as authored
invalid title = trimmed title is empty
invalid body = body has no non-whitespace character
duplicate titles = allowed
```

List ordering is contractual:

```text
updated_at DESC, title case-insensitive ASC, id ASC
```

## Dangerous Operations

- `SnippetStore.delete(id:)` is the only feature-level data deletion in this task.
- It must issue a single-row delete constrained by snippet ID and return whether one row was deleted.
- It must not delete by title, body, updated timestamp, workspace, cwd, repo, terminal, SSH host, or broad table predicate.
- Tests must seed at least two snippets, delete one, and prove the other remains.
- Failed creates, invalid creates, invalid updates, duplicate-ID creates, and missing-row updates must preserve preexisting rows.
- No schema deletion, table reset, migration rollback, process shutdown, external service write, or filesystem cleanup is part of this task.

## Observability

- No runtime logs, traces, metrics, audit events, notifications, or UI diagnostics are required by `snippets.01`.
- Completion evidence is automated SwiftPM tests plus focused review that excluded UI/action/paste/scope work was not added.

## Pre-Work Status Baseline

Before editing implementation files, record the current dirty tree in the implementation notes:

```text
git status --short
```

Do not clean, revert, or stage unrelated paths. Final path review compares task-owned changes against this baseline and explicitly ignores documented pre-existing unrelated paths.
- Do not add app runtime trace events for passive snippet CRUD unless a later task introduces a user-visible workflow that needs them.

## Task 1: Pure Snippet Contracts

**Goal:** Add non-UI snippet domain contracts in `IbudoCore`.

**Files / Ownership:**

- Create: `IbudoCore/Snippets/SnippetContracts.swift`
- Create: `SwiftPMTests/IbudoCoreSwiftPMTests/SnippetContractSwiftPMTests.swift`

**Contract Delta:**

- Add `SnippetID` as a stable raw-value identity that is independent of title.
- Add `Snippet` with ID, normalized title, body, `createdAt`, and `updatedAt`.
- Add `SnippetDraft` with title/body input and a pure validation/normalization path.
- Reject empty trimmed titles.
- Reject whitespace-only bodies.
- Preserve body text exactly, including leading/trailing whitespace and newlines, when the body has non-whitespace content.
- Allow duplicate titles at the model layer.
- Preserve existing `IbudoCore` dependency direction; do not import `IbudoStorage`, GRDB, SwiftUI, AppKit, `IbudoCommands`, UI/runtime modules, storage modules, or runtime targets.

**Required Evidence:**

- Before implementation, a focused test file that references `SnippetID`, `Snippet`, and `SnippetDraft` should fail to compile:

```text
swift test --filter SnippetContractSwiftPMTests
```

- After implementation, the same focused command passes.
- Expected passing assertions:
  - `SnippetID("id-1").rawValue == "id-1"`.
  - Two snippets with the same title can be represented with different IDs.
  - A draft with `"  Deploy  "` stores the title `"Deploy"`.
  - A draft with body `"  echo hi\n"` preserves that exact body.
  - A blank title and whitespace-only body each produce a validation failure.

**Implementation Guidance:**

- Follow the raw-value identity style in `IbudoCore/Identity/IdentityTypes.swift`.
- Prefer a small validation result or throwing normalization function in `IbudoCore`; keep validation reusable by `SnippetStore`.
- Keep validation errors typed and equatable so tests can prove the failure reason.

**Allowed Freedom:**

- Use the exact planned contract and test file paths from this plan. Helper names may adapt to existing `IbudoCore` organization.
- The validation API may be throwing or result-based if it remains pure, typed, and easy for `SnippetStore` to consume.

**Do Not Change:**

- Existing identity types.
- Existing pane, keymap, action, diagnostic, or terminal contracts.
- Command identifiers or Root Search result kinds.

**Replan If:**

- `IbudoCore` already contains snippet contracts not found during reconciliation.
- Existing module-boundary tests require central registration for new public contract groups.
- The preferred validation API conflicts with a stronger existing core validation pattern.

## Task 2: Typed SnippetStore CRUD

**Goal:** Add `SnippetStore` in `IbudoStorage` over the existing SQLite `snippets` table.

**Files / Ownership:**

- Create: `IbudoStorage/Snippets/SnippetStore.swift`
- Create: `SwiftPMTests/IbudoStorageSwiftPMTests/SnippetStoreSwiftPMTests.swift`
- Discovery: `IbudoStorage/CommandUsage/CommandUsageStore.swift`
- Discovery: `IbudoStorage/Activity/ActivityEventStore.swift`

**Contract Delta:**

- Add `SnippetStore(database: AppDatabase)` as a small `Sendable` value.
- `create(id:draft:at:)` validates before writing, inserts one row, returns the inserted snippet, sets `createdAt == updatedAt == at`, and fails without overwriting when the ID already exists.
- `snippet(id:)` returns the row for that ID or `nil`.
- `listSnippets()` returns all snippets ordered by `updated_at DESC`, case-insensitive `title ASC`, then `id ASC`.
- `update(id:draft:at:)` validates before writing, returns `nil` when missing, preserves `createdAt`, changes title/body, and sets `updatedAt` to `at`.
- `delete(id:)` deletes only the requested row and returns whether a row was deleted.
- Writes must use GRDB write or transaction APIs so each operation leaves the database coherent on failure.
- Timestamps are written as ISO-8601 text with fractional seconds.
- Reads accept fractional and non-fractional ISO-8601 timestamps.
- Invalid snippet timestamps throw a typed or GRDB-backed read error instead of inventing fallback dates.
- Keep imports to `IbudoCore`, GRDB, and Foundation as needed. Do not import SwiftUI, AppKit, `IbudoCommands`, `IbudoAppShell`, `IbudoPaneRuntime`, `IbudoTerminalRuntime`, or app/runtime UI modules.

**Required Evidence:**

- Before implementation, focused storage tests that reference `SnippetStore` should fail to compile:

```text
swift test --filter SnippetStoreSwiftPMTests
```

- After implementation, the same focused command passes.
- Expected passing assertions:
  - Create returns the expected ID, normalized title, preserved body, and matching timestamps.
  - Direct SQL inspection of a created row shows raw `created_at` and `updated_at` values are SQLite `text` values in ISO-8601 format with fractional seconds.
  - Different IDs can create snippets with the same normalized title, and both rows remain readable.
  - Updating one snippet to another snippet's existing normalized title succeeds and preserves both rows.
  - Duplicate-ID create throws and the original row remains unchanged.
  - Read by ID returns a created row and returns `nil` for a missing ID.
  - List ordering follows updated time, case-insensitive title, then ID.
  - Invalid create and invalid update throw before adding or changing rows.
  - Update changes title/body/`updatedAt` and preserves `createdAt`.
  - Missing update returns `nil` and does not create a row.
  - Delete removes one requested row, preserves other rows, returns `true` for existing and `false` for missing.
  - Non-fractional ISO-8601 timestamps inserted directly through SQL can be read.
  - Invalid persisted timestamps inserted directly through SQL fail reads clearly.

**Implementation Guidance:**

- Follow `CommandUsageStore` and `ActivityEventStore` for queue access, SQL execution, row mapping, timestamp formatting, and GRDB-backed read errors.
- Validate drafts before opening a write transaction when the operation can fail purely from input.
- For duplicate IDs, rely on the primary-key constraint or explicitly detect the row; either approach is acceptable if tests prove the original row is preserved.
- Use `SELECT changes()` or GRDB row-count behavior for `delete(id:)`.

**Allowed Freedom:**

- SQL can use positional arguments or local helper constants matching existing style.
- Row mapping helpers can be private static functions or small private types.
- Error case names may differ from the preferred shape if they remain typed and testable.

**Do Not Change:**

- Do not alter `InitialSchemaMigration`.
- Do not edit any snippet schema or migration file in this task.
- Do not add `snippet_fts`, tag tables, folder tables, indexes, or new columns.
- Do not wire `SnippetStore` into app launch, command dispatch, Root Search, sidebars, panes, terminals, SSH, or composer code.

**Replan If:**

- The existing `snippets` table is absent after `DatabaseMigration.defaultMigrations`.
- GRDB access patterns prevent a `Sendable` store from matching existing storage conventions.
- Tests reveal the table shape cannot satisfy required CRUD or ordering without a migration or schema edit.

## Task 3: Persistence And Reset Boundaries

**Goal:** Prove snippet rows persist across database reopen and survive session restore reset.

**Files / Ownership:**

- Create or extend: `SwiftPMTests/IbudoStorageSwiftPMTests/SnippetStoreSwiftPMTests.swift`
- Discovery: `SwiftPMTests/IbudoStorageSwiftPMTests/StorageTestFixture.swift`
- Discovery: `IbudoStorage/Session/SessionStore.swift`

**Contract Delta:**

- A snippet created through `SnippetStore` must be readable after opening a new `AppDatabase` against the same SQLite file.
- `SessionStore.resetSessionRestore()` must not delete or mutate snippet rows.
- Reset evidence must use the real reset method, not a duplicate SQL approximation.
- The reset test must include at least one session row before reset so it proves the reset path executed.

**Required Evidence:**

- Focused command passes:

```text
swift test --filter SnippetStoreSwiftPMTests
```

- Expected passing assertions:
  - Reopened database returns the created snippet with the same ID, title, body, `createdAt`, and `updatedAt`.
  - After seeding a current session and a snippet, `resetSessionRestore()` clears session rows and the snippet remains readable.
  - The reset preservation test is designed so a future reset path that deletes snippets would fail.

**Implementation Guidance:**

- Use `DatabaseBootstrapper` or `StorageTestFixture.migratedDatabase()` patterns to apply real migrations.
- For reopen evidence, create a specific temporary database URL, write through one `AppDatabase`, then open a second `AppDatabase` at the same URL and read through a new `SnippetStore`.
- Reuse `SessionRowSnapshot.fixture()` if available to seed session rows; otherwise use the smallest existing session-store fixture that exercises `resetSessionRestore()`.

**Allowed Freedom:**

- Reopen and reset assertions may live in the same `SnippetStoreSwiftPMTests` suite as CRUD tests.
- Temporary SQLite files may use the existing fixture path strategy; remove temporary files in the test if the final implementation creates non-disposable artifacts outside the fixture pattern.

**Do Not Change:**

- Do not change reset implementation unless the focused test exposes a real bug.
- Do not add visible reset UI, diagnostics panel UI, or confirmation behavior.
- Do not add snippet-specific backup, export, merge, or recovery UI.

**Replan If:**

- `SessionRowSnapshot.fixture()` or equivalent session test fixtures are unavailable to the new SwiftPM test target.
- The real reset path already fails existing preservation guarantees for non-session tables.
- Reopen tests are flaky because of database lifetime or queue ownership and need a small test fixture improvement.

## Task 4: Final Verification, Completion Evidence, And Tracker

**Goal:** Last task. Record completion only after behavior evidence, import boundary review, focused source review, and task-owned path inspection pass.

**Files / Ownership:**

- Create: `docs/specs/2026-06-27-ibudo-snippets-01-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`
- Discovery: `docs/specs/2026-06-02-ibudo-task-catalog.md`

**Contract Delta:**

- After all final verification commands, import boundary review, focused source review, schema/package guard, and task-owned path inspection pass, add a concise completion note that lists the files changed and the exact verification commands/results.
- After those checks pass, mark only `snippets.01` as complete in the tracker.
- After those checks pass, link completion evidence for `snippets.01`.
- Leave `snippets.02` and `composer.03` as not started.

**Required Evidence:**

- Completion doc includes the exact successful final verification commands.
- Tracker diff changes only the `snippets.01` row.
- Path inspection shows only task-owned paths changed, plus any documented pre-existing unrelated paths from the pre-work baseline.
- Scoped diff inspection shows no status changes for `snippets.02` or `composer.03`:

```text
git diff -- docs/specs/2026-06-02-ibudo-task-completion.md
```

**Implementation Guidance:**

- Keep the completion note factual and short.
- Do not create the completion doc or edit the tracker before final automated evidence, import boundary review, focused source review, schema/package guard, and task-owned path inspection pass.
- After completion doc/tracker edits, rerun `git diff --check` and the task-owned path inspection.
- If the implementation is intentionally stopped before all acceptance evidence passes, leave the tracker unchanged.

**Allowed Freedom:**

- If repo maintainers no longer want completion notes for tasks, skip the completion file and keep the tracker unchanged, but state that explicitly in final implementation notes.

**Do Not Change:**

- Do not edit task-catalog definitions.
- Do not mark downstream tasks complete or in progress.
- Do not add AI attribution or process-provenance text.

**Replan If:**

- The repo has a newer completion-evidence convention not visible in the verified tracker.
- Final verification cannot be completed in the executor environment.

## Final Verification

Run these after all implementation tasks are complete:

```text
just generate
just swiftpm-test
git diff --check
```

Run this schema/package/project-spec guard and expect no output:

```text
git diff -- IbudoStorage/InitialSchemaMigration.swift IbudoStorage/DatabaseMigration.swift project.yml Package.swift
```

If this command prints a schema, package, or project spec diff, stop and replan. `Ibudo.xcodeproj/project.pbxproj` may be present as generated output from `just generate`; review it as generated/config output, not as a hand-authored project spec edit.

Inspect import boundaries:

```text
sed -n '1,40p' IbudoCore/Snippets/SnippetContracts.swift
sed -n '1,40p' IbudoStorage/Snippets/SnippetStore.swift
```

Expected import review:

- `IbudoCore/Snippets/SnippetContracts.swift` imports only Foundation if an import is needed. It must not import `IbudoStorage`, GRDB, SwiftUI, AppKit, `IbudoCommands`, UI/runtime modules, storage modules, or runtime targets.
- `IbudoStorage/Snippets/SnippetStore.swift` imports only `IbudoCore`, GRDB, and Foundation as needed. It must not import SwiftUI, AppKit, `IbudoCommands`, `IbudoAppShell`, `IbudoPaneRuntime`, `IbudoTerminalRuntime`, or app/runtime UI modules.

Run two focused source scans and review any matches:

```text
rg -n "SnippetsPanel|CommandPalette|PaletteSource|RootSearch|ActionRegistry|ActionDispatcher|registerAction|dispatchAction" IbudoCore/Snippets IbudoStorage/Snippets
rg -n "paste|composer|terminal|ssh|workspaceID|workspace_id|SnippetScope|tags|folders|aliases|favorites|placeholder|startup|savedCommand|importSnippets|exportSnippets|syncSnippets" IbudoCore/Snippets IbudoStorage/Snippets
```

Expected source review:

- No snippets panel, command palette/source, root search, action registration/dispatch, paste, composer, terminal/SSH, workspace scope, snippet scope, tags, folders, aliases, favorites, placeholders, startup/saved-command behavior, import/export, sync, trust, approval, or executable behavior was added.
- If a scan prints a match, inspect it directly. A real downstream feature means stop and replan; an obvious harmless test name or contract word can be documented in the completion evidence.

Inspect changed paths:

```text
git status --short
git diff --name-only --cached
git diff --name-only
git ls-files --others --exclude-standard
```

Expected task-owned paths:

- `IbudoCore/Snippets/SnippetContracts.swift`
- `IbudoStorage/Snippets/SnippetStore.swift`
- `SwiftPMTests/IbudoCoreSwiftPMTests/SnippetContractSwiftPMTests.swift`
- `SwiftPMTests/IbudoStorageSwiftPMTests/SnippetStoreSwiftPMTests.swift`
- `Ibudo.xcodeproj/project.pbxproj` if `just generate` updates it
- `docs/specs/2026-06-27-ibudo-snippets-01-completion.md`
- `docs/specs/2026-06-02-ibudo-task-completion.md`

Documented pre-existing unrelated paths from the pre-work baseline may still appear in `git status --short`; leave them untouched. Any new change outside the task-owned paths means stop before completion docs/tracker updates and resolve the scope issue without broad cleanup.

Expected command results:

- `just generate` exits 0. Any `Ibudo.xcodeproj/project.pbxproj` diff is generated/config output from XcodeGen.
- `just swiftpm-test` exits 0.
- `git diff --check` exits 0.
- The schema/package/project-spec guard prints no output.
- Import boundary review shows the core contract has no storage/UI/runtime dependency and the storage store has only core, GRDB, and Foundation dependencies.
- Path inspection shows only task-owned paths changed, plus documented pre-existing unrelated paths from the baseline.

Completion-defining evidence:

```text
Snippet contracts exist in IbudoCore.
SnippetStore exposes typed CRUD over the existing SQLite snippets table.
Snippet data persists across database reopen.
Snippet rows survive SessionStore.resetSessionRestore().
No snippets panel, palette source, paste action, composer behavior, executable command behavior, scopes, tags, folders, aliases, import/export, sync, placeholders, or migrations are added.
Focused SwiftPM tests and full SwiftPM tests pass.
```
