# snippets.01 Completion Evidence

Date: 2026-06-27

Task: `snippets.01` Snippet Store And Model

## Completed Scope

- Added core snippet contracts in `IbudoCore`: `SnippetID`, `Snippet`, `SnippetDraft`, and typed `SnippetValidationError`.
- Added typed GRDB-backed `SnippetStore` over the existing `snippets` table.
- Supported create, read, list, update, and delete for app-global passive snippets.
- Enforced title trimming, non-empty title, non-whitespace body, exact body preservation, duplicate title allowance, duplicate ID preservation, and delete-by-ID only.
- Wrote timestamps as ISO-8601 text with fractional seconds and read fractional and non-fractional ISO strings.
- Kept invalid persisted timestamps failing with GRDB-backed read errors rather than fallback dates.
- Proved snippets persist across reopening the same SQLite file.
- Proved snippets survive `SessionStore.resetSessionRestore()` while session rows are cleared.
- Kept UI, command palette/source, actions, paste/composer/terminal/SSH routing, scopes, tags/folders/aliases/favorites, placeholders, import/export/sync, executable commands, startup commands, migrations, and schema changes out of scope.

## Verification Commands

```sh
swift test --filter SnippetContractSwiftPMTests
swift test --filter SnippetStoreSwiftPMTests
just generate
just swiftpm-test
git diff --check
git diff -- IbudoStorage/InitialSchemaMigration.swift IbudoStorage/DatabaseMigration.swift project.yml Package.swift
sed -n '1,40p' IbudoCore/Snippets/SnippetContracts.swift
sed -n '1,40p' IbudoStorage/Snippets/SnippetStore.swift
rg -n "SnippetsPanel|CommandPalette|PaletteSource|RootSearch|ActionRegistry|ActionDispatcher|registerAction|dispatchAction" IbudoCore/Snippets IbudoStorage/Snippets
rg -n "paste|composer|terminal|ssh|workspaceID|workspace_id|SnippetScope|tags|folders|aliases|favorites|placeholder|startup|savedCommand|importSnippets|exportSnippets|syncSnippets" IbudoCore/Snippets IbudoStorage/Snippets
git status --short
git diff --name-only --cached
git diff --name-only
git ls-files --others --exclude-standard
```

Results:

- `swift test --filter SnippetContractSwiftPMTests`: passed with 8 tests in 1 suite.
- `swift test --filter SnippetStoreSwiftPMTests`: passed with 15 tests in 1 suite.
- `just generate`: exited 0, generated project, and left no `Ibudo.xcodeproj/project.pbxproj` diff in path inspection.
- `just swiftpm-test`: exited 0, 609 tests in 64 suites passed.
- Final `git diff --check` after docs/tracker edits exited 0.
- Schema/package/project-spec guard printed no output.
- Import review confirmed core contracts import only `Foundation`, and storage store imports only `Foundation`, `GRDB`, and `IbudoCore`.
- Both focused source scans returned no matches.
- Path inspection before completion docs showed no staged files, no tracked diffs, and untracked paths only for the four task-owned code/test files plus the two pre-existing input docs.
- Final path inspection after docs/tracker edits showed:
  - `git status --short`: modified tracker, untracked four code/test files, the new completion doc, and the two pre-existing input docs.
  - `git diff --name-only --cached`: no output.
  - `git diff --name-only`: only `docs/specs/2026-06-02-ibudo-task-completion.md`.
  - `git ls-files --others --exclude-standard`: four code/test files, the completion doc, and the two pre-existing input docs.

## Evidence Map

- Core contracts: `IbudoCore/Snippets/SnippetContracts.swift`.
- Storage implementation: `IbudoStorage/Snippets/SnippetStore.swift`.
- Core contract coverage: `SwiftPMTests/IbudoCoreSwiftPMTests/SnippetContractSwiftPMTests.swift`.
- Storage coverage: `SwiftPMTests/IbudoStorageSwiftPMTests/SnippetStoreSwiftPMTests.swift`.
- Input design and plan: `docs/specs/2026-06-27-ibudo-snippets-01-design.md` and `docs/plans/2026-06-27-ibudo-snippets-01.md`.

The design and plan documents were pre-existing untracked input docs in the pre-work baseline and are linked as evidence.

## Deferred Scope

- UI, command palette/source, actions, paste/composer/terminal/SSH routing, scopes, tags/folders/aliases/favorites, placeholders, import/export/sync, executable commands, startup commands, migrations, and schema changes remain out of scope.
- User-owned UI verification is not claimed by this task.
