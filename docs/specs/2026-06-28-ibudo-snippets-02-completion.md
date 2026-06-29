# snippets.02 Completion Evidence

Date: 2026-06-29

Task: `snippets.02` Snippets Panel And Palette Source

## Completed Scope

- Added registered snippet actions for paste, copy, create, edit, update, and delete with typed payload validation and destructive delete confirmation.
- Added snippet root-search rows and merged them into command palette search alongside normal action rows.
- Added selected-tab snippets sidebar state, including toggle behavior, explicit show behavior for edit, session persistence, and action-context projection.
- Added terminal paste delivery through the terminal runtime paste adapter, using clipboard paste binding rather than direct terminal text injection.
- Added the storage-free AppShell snippets panel, model state, editor/delete flows, load/error states, and selected snippet action context.
- Wired runtime-backed snippets through `SnippetStore`, command palette rows, panel refresh, copy-to-pasteboard, terminal paste, and edit intent.
- Kept snippets storage schema and migrations unchanged.

## Verification Commands

```sh
just swiftpm-test
just generate
just focused-test IbudoUnitTests IbudoUnitTests/AppShellSnippetsPanelTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/WorkspaceTabActionContextTests
just focused-test IbudoComponentTests IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSnippetsTests
git diff --check
git diff -- IbudoStorage/Snippets/SnippetStore.swift IbudoStorage/InitialSchemaMigration.swift IbudoStorage/DatabaseMigration.swift
rg -n "PasteTarget|snippet_fts|snippet_tags|snippet_folders|SnippetTag|SnippetFolder|startup_command|workflow_argument" Ibudo IbudoAppShell IbudoCommands IbudoCore IbudoPaneRuntime IbudoTerminalRuntime IbudoStorage Package.swift project.yml
rg -n "snippet\\.(ssh|insert|execute)|composer.*snippet|snippet.*composer|ssh.*snippet" Ibudo IbudoAppShell IbudoCommands IbudoCore IbudoPaneRuntime IbudoTerminalRuntime IbudoStorage Package.swift project.yml
git diff -- IbudoTerminalRuntime Ibudo | rg "sendText\\("
git diff -- IbudoCore IbudoStorage/Snippets/SnippetStore.swift IbudoStorage/InitialSchemaMigration.swift IbudoStorage/DatabaseMigration.swift
```

Results:

- `just swiftpm-test`: exited 0; Swift Testing reported 650 tests in 66 suites passed.
- `just generate`: exited 0 and regenerated `Ibudo.xcodeproj` from `project.yml`.
- `just focused-test IbudoUnitTests IbudoUnitTests/AppShellSnippetsPanelTests`: exited 0; 19 tests, 0 failures.
- `just focused-test IbudoIntegrationTests IbudoIntegrationTests/WorkspaceTabActionContextTests`: exited 0; 11 tests, 0 failures.
- `just focused-test IbudoComponentTests IbudoComponentTests/IbudoAppDispatchSupportSessionPersistenceTests`: exited 0; 12 tests, 0 failures.
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSnippetsTests`: exited 0; 11 tests, 0 failures.
- `git diff --check`: exited 0 with no output.
- Storage/schema diff command printed no output.
- Both excluded-scope `rg` commands returned no matches.
- Direct snippet-path `sendText(` diff scan returned no matches.
- `IbudoCore` plus snippet storage/schema diff command printed no output; `RightSidebarTabState` defaults remain in `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`.

## Evidence Map

- Command contracts and handlers: `IbudoCommands/BuiltInActions.swift`, `IbudoCommands/Snippets/SnippetActionHandlers.swift`, and `SwiftPMTests/IbudoCommandsSwiftPMTests/SnippetActionSwiftPMTests.swift`.
- Root search and palette rows: `IbudoCommands/RootSearch/SnippetRootSearchSource.swift`, `Ibudo/RuntimeLaunchBootstrap.swift`, and `SwiftPMTests/IbudoCommandsSwiftPMTests/SnippetRootSearchSourceSwiftPMTests.swift`.
- Sidebar state and restore behavior: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`, `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+TabLifecycle.swift`, and `IbudoTests/IbudoAppDispatchSupportSessionPersistenceTests.swift`.
- Action context projection and selected snippet context: `Ibudo/WorkspaceTabActionContextProjection.swift`, `IbudoTests/PaneRuntime/WorkspaceTabActionContextTests.swift`, and `IbudoTests/AppShellSnippetsPanelTests.swift`.
- Terminal paste delivery: `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`, `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`, and `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalRuntimeRegistrySwiftPMTests.swift`.
- AppShell panel and runtime wiring: `IbudoAppShell/Snippets/SnippetsPanelModels.swift`, `IbudoAppShell/Snippets/SnippetsPanelView.swift`, `Ibudo/IbudoApp.swift`, `Ibudo/RuntimeLaunchBootstrap.swift`, and `IbudoTests/RuntimeLaunchBootstrapSnippetsTests.swift`.
- Input design and plan: `docs/specs/2026-06-27-ibudo-snippets-02-design.md` and `docs/plans/2026-06-28-ibudo-snippets-02.md`.

Specific acceptance evidence:

- `selectedPanelItemID` is covered by `AppShellSnippetsPanelTests.testDispatchingSelectionFeedsSelectedSnippetIntoActionContext`.
- Visible snippets sidebar context is covered by `WorkspaceTabActionContextTests.testActionContextIncludesSnippetsPanelModeWhenSidebarIsVisible`.
- Hidden snippets sidebar context is covered by `WorkspaceTabActionContextTests.testActionContextOmitsActivePanelModeWhenSidebarIsHidden`.
- Restored hidden snippets sidebar behavior is covered by `WorkspaceTabStoreSwiftPMTests.testRestoredHiddenSidebarStaysHiddenUntilToggled`.
- Runtime edit opens the snippets sidebar without toggle semantics through `WorkspaceTabStore.showSidebarMode` and `RuntimeLaunchBootstrapSnippetsTests.testSnippetEditSendsPrefilledEditorIntent`.

## Deferred Scope

- User-owned UI verification is not claimed here.
- Composer insertion, general paste-target service, SSH paste behavior, placeholders, tags, folders, scopes, import/export/sync, executable snippets, startup commands, workflow arguments, FTS tables, and schema migrations remain out of scope.
