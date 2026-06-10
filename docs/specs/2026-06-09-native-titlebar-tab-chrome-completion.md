# Native Titlebar Tab Chrome Completion Evidence

Date: 2026-06-10

Implemented native macOS titlebar tab chrome for the app-shell UI pass.

## Scope Completed

- Configured the main window for native macOS titlebar/tab chrome through the window appearance boundary.
- Removed the SwiftUI workspace-tab strip from the primary app chrome path.
- Wired successful `workspace_tab.create` dispatches to native tab-window creation.
- Wired native tab selection back through `workspace_tab.select` with `action.source=native_tab_selection`.
- Added in-memory `WorkspaceTabID <-> NSWindow` bridge cleanup when native tab windows close.
- Preserved the existing workspace-tab runtime, storage, pane ownership, action routing, and session restore model.
- Updated theme opacity to `0.65` and covered it in tests.

## Explicit Deferrals

- No durable native-tab ownership or persistence.
- No database or session-restore schema changes.
- No workspace-tab runtime migration to `NSWindowTabGroup`.
- No product close-tab, drag-out, merge-all, or tab-reordering behavior.
- No pane, composer, sidebar, or focus ownership rewrite.
- Visual screenshot acceptance remains pending user review.

## Verification

Focused test build passed:

```sh
xcodebuild build-for-testing -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/WindowAppearancePlanTests -only-testing:IbudoTests/AppChromeDescriptorTests -only-testing:IbudoTests/AppShellShortcutEventAdapterTests -only-testing:IbudoTests/AppShortcutMonitorTests -only-testing:IbudoTests/DiagnosticLifecycleRecorderTests -only-testing:IbudoTests/WorkspaceTabWindowActionBridgeTests -only-testing:IbudoTests/IbudoThemeTests
```

Result: `** TEST BUILD SUCCEEDED **`

App build passed:

```sh
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Result: `** BUILD SUCCEEDED **`

Format passed:

```sh
just format
```

Result: exit 0.

Lint passed with warnings only:

```sh
just lint
```

Result: exit 0, `Done linting! Found 10 violations, 0 serious in 135 files.`

Diff hygiene passed:

```sh
git diff --check
```

Result: exit 0, no output.

Scope boundary check passed:

```sh
git diff -- IbudoStorage IbudoPaneRuntime
```

Result: no output.

## Runtime Evidence

- Runtime trace captured native tab selection dispatching `workspace_tab.select` with `action.source=native_tab_selection`.
- Runtime trace did not show `native_tab_selection_missing_mapping` or `native_tab_selection_missing_window` during normal native tab interaction.
- Native tab create/select traces stayed on the app-shell bridge path and did not introduce storage or pane-runtime ownership changes.

## Notes

- Hosted `xcodebuild test` remains unreliable in this environment, so this task uses `build-for-testing`, app build, runtime trace evidence, format/lint, and diff hygiene as verification evidence.
- `-enableCodeCoverage NO` was used for test verification. A plain `xcodebuild build` rejects that flag because it is test-only, so the app build verification omits it.
