# Ibudo Test File-Length Deepening Design

Date: 2026-07-15

Status: approved direction

## Goal

Eliminate the 23 error-level SwiftLint `file_length` findings in `IbudoTests`
under the approved 1,000-line maximum without changing what the tests exercise,
assert, or report.

## Scope

- Split only the 23 test files currently over 1,000 lines.
- Leave the 21 warning-only test files between 501 and 1,000 lines unchanged.
- Do not change production Swift sources.
- Do not change `.swiftlint.yml`, test behavior, product behavior, or public APIs.
- Update `project.yml` only for required component-test peer membership.

## Chosen Design

Keep every existing XCTestCase type and every existing test method name. Move
cohesive method families into adjacent `TestClass+Topic.swift` extensions.
Move family-specific helpers with their tests. Put genuinely shared fixtures in
one `TestClass+Support.swift` peer with collision-safe internal names.

This preserves test selector identity while improving locality. Test method
bodies, assertions, fixtures, expected values, setup/teardown order, actor
isolation, async timing, and failure messages remain exact except for formatting
required by moving declarations between files.

### Rejected alternatives

- New XCTestCase subclasses are rejected because they change selector identity
  and suite organization.
- Mechanical line-number chunks are rejected because they obscure behavior
  families and create brittle helper dependencies.
- SwiftLint exclusions, suppressions, and another threshold increase are
  rejected because they do not deepen test ownership.

## Target Membership

Five unit-test files are covered by the `IbudoTests` source glob. Their adjacent
peers need no `project.yml` change.

Eighteen component-test files are explicitly managed. Every new component peer
must be added to `IbudoComponentTests.sources` and to the `IbudoUnitTests`
exclusion list. Run `just generate` after each component membership batch.

## Ownership Groups

### 1. Unit test presentation and restore

- `AppShellBonsplitLayoutAdapterTests`
- `CommandPaletteControllerTests`
- `CommandPaletteOverlayTests`
- `FocusTransitionCoordinatorTests`
- `SessionRestorePlannerTests`

Split by rendering/selection, keyboard/focus, claims/restoration, workspace
recovery, pane payloads, layouts, metadata, and shared support.

### 2. Component presentation, persistence, and terminal policy

- `AppShellWorkspaceTabIntegrationTests`
- `FileTreePanelViewTests`
- `FileWatchRefreshCoordinatorTests`
- `RuntimeLaunchBootstrapTraceTests`
- `SessionPersistenceCoordinatorTests`
- `TerminalRuntimeBootstrapTests`
- `TerminalRuntimeClosePolicyTests`

Split by workspace projection, tree/search presentation, tree/preview watching,
trace domains, persistence policy/reset, terminal launch/host repair, close
source, and shared support.

### 3. Existing command/workspace extension families

- `CommandRoutingLaunchBootstrapTests+KeyboardDispatch`
- `RuntimeLaunchBootstrapTests+WorkspaceTabs`

Continue the existing peer-extension convention with topical keyboard, leader,
workspace CRUD, navigation, tracing, and support files.

### 4. Preview, restore, Nvim, and navigation runtime tests

- `RuntimeLaunchBootstrapFilePreviewTests`
- `RuntimeLaunchBootstrapNavigationTests`
- `RuntimeLaunchBootstrapNvimTests`
- `RuntimeLaunchBootstrapSessionRestoreTests`

Split by chooser/load/watch lifecycle, Nvim/tmux routing and failures, RPC/open
actions, restore/persistence, and shared support.

### 5. File-search runtime tests

- `FileSearchRuntimeTests`

Split snapshot reconciliation, cache/pending state, index lifecycle,
watcher/rebuild, reset/actions, and shared concurrency support.

### 6. File-tree runtime tests

- `RuntimeLaunchBootstrapFileTreeTests`

Split presentation/root, failure/retarget, refresh/workspace cache,
restoration/revalidation, actions/filters, directory watch/search, and support.

### 7. Git and tmux runtime tests

- `RuntimeLaunchBootstrapGitContextTests`
- `RuntimeLaunchBootstrapTmuxTests`

Split focused context, mutation/refresh, commit, failure/staleness, provider
navigation, cwd context, identity proof, dispatch/palette, cleanup, and support.

### 8. Local-control endpoint tests

- `LocalControlEndpointTests`

Split socket lifecycle, context/dispatch, Nvim lifecycle, tmux lifecycle,
Nvim actions/selectors, freshness validation, directional actions, and support.

## Access and Support Rules

- Keep helpers `private` when used by one peer.
- Move a helper with the only test family that uses it.
- Widen shared test support only to module-internal access and only when two or
  more peers require it.
- Prefix shared support names when the test target already contains a colliding
  private declaration.
- Do not duplicate mutable harness state across peers.
- Preserve `@MainActor`, `Sendable`, `@unchecked Sendable`, teardown, task
  cancellation, continuation, and timeout semantics.

## Verification

After every ownership group:

- run `just generate` when component peers changed;
- run each affected XCTestCase through `just focused-test`;
- run SwiftLint `file_length` against every original and new test file;
- confirm test method names and assertion-bearing bodies were moved rather than
  rewritten;
- run specification review followed by code-quality review.

Final verification runs serially:

```sh
just format
just generate
just unit-test
just component-test
just integration-test
just swiftpm-test
just session-restore-sqlite-inspection-test
just session-persistence-sqlite-inspection-test
just build-debug-app
just lint
```

Acceptance requires:

- zero error-level test `file_length` findings;
- every original and new in-scope test file at or below 1,000 lines;
- the 21 warning-only test files unchanged;
- unchanged test count, selector identity, assertions, fixtures, and behavior;
- no production-source diff;
- no new non-`file_length` lint rule count;
- all required suites and builds passing;
- no staged files or implementation commit unless explicitly requested.

## Replan Conditions

Replan if a split requires a new XCTestCase type, changes a selector, changes an
assertion or fixture value, duplicates mutable harness state, alters actor or
task lifetime, requires a lint suppression, or needs production-code changes.
