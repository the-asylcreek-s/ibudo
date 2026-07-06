# Ibudo Composer 01 Completion Evidence

Date: 2026-07-06

Task: `composer.01` Composer Ownership Model

Design: `docs/specs/2026-07-06-ibudo-composer-01-design.md`

Plan: `docs/plans/2026-07-06-ibudo-composer-01.md`

## Completed Scope

- Added pure core composer contracts for draft, presentation, target
  availability, target metadata, and target capabilities.
- Made workspace tab composer state explicit and tab-owned, with a compatibility
  string draft accessor and focused mutations.
- Added pure composer target resolution from the selected or explicit tab's last
  valid terminal-like pane.
- Added read-only selected-tab composer projection with draft, presentation, and
  target availability.
- Strengthened session snapshot tests to assert normal payloads exclude composer
  body, presentation, maximized pane, and runtime-only state.
- Kept composer-only mutations from updating persisted tab metadata
  `updatedAt`.

## Implementation Evidence

Core contracts:

```sh
swift test --filter IbudoCoreSwiftPMTests.ComposerContractSwiftPMTests
```

Result: passed 7 tests after implementation. The slash-style plan filter
selected 0 tests in this SwiftPM setup, so the selecting dot filter was used as
the real evidence.

Pane runtime store:

```sh
swift test --filter WorkspaceTabStoreSwiftPMTests
```

Result: passed 77 tests after Task 4 fixes. Earlier dot filters for the fully
qualified suite also passed; the slash-style plan filter selected 0 tests.

Workspace isolation:

```sh
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceStoreSwiftPMTests
```

Result: passed 32 tests after Task 2.

Snapshot persistence boundary:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/SessionSnapshotProjectionTests/testProjectionDoesNotPersistComposerDraftOrMaximizedPane
```

Result: passed after Task 4 fixes.

Whitespace check during implementation:

```sh
git diff --check
```

Result: clean for changed implementation and test files during Task 4. Final
full verification remains separate from this completion note.

## Deferred Scope

- No visible composer UI.
- No send or paste delivery.
- No bracketed paste encoding, terminal runtime writes, SSH helper calls,
  browser or native input targeting, target picker, or target pinning.
- No snippets, chips, attachments, history, output preview, close confirmation,
  or crash-recovery persistence.
- No storage schema, session payload, or restore planner composer draft
  hydration changes.

