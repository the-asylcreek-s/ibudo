# panes-layout.01 Completion Evidence

Date: 2026-06-05

Implemented `panes-layout.01: Workspace Tab Model`.

## Scope Delivered

- Added an in-memory `IbudoPaneRuntime` workspace-tab model via `WorkspaceTabStore`/records.
- Implemented workspace-tab actions (`create`, `select`, `rename`, `close`) and wired them through the action registry/dispatch path.
- Updated shell projection/adaptation so then-visible tab chrome, breadcrumb/header title, and selected-tab/action-context projection read from runtime-projected workspace-tab state.
- Current status note: later app-shell work keeps this workspace-tab runtime and projection path, but visible tab chrome now lives in native macOS titlebar tabs and workspace management controls remain hidden behind one predefined workspace.
- Status bar behavior remains on the app default/static path (no live selected-tab right-sidebar mode projection in this scope).
- Integrated launch-time action handler wiring so runtime mutations and action context derive from selected tab state.
- Added workspace-tab diagnostics traces and Activity Event context for action outcomes.
- Added workspace-tab create/select/rename/close metadata into command and root-search paths.
- Added dedicated pane/slot identity allocation so IDs are stable; closing middle tabs no longer causes ID reuse and display indices remain compact.
- Updated command-palette create-tab handling to refresh projection via post-dispatch observer to avoid stale UI model data.
- Moved the command-palette projection test into `RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift` to keep lint serious violations at zero.

## Explicit Deferrals

- No Bonsplit integration.
- No terminal runtime (or other pane runtime, SSH, browser, file preview, Changes, diagnostics UI, etc.).
- No SQLite persistence/restore or multi-workspace creation.
- No drag/drop and no full menu UI.
- No pane focus/lifecycle beyond placeholder records.

## Verification

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-full-final-after-lint-split CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO
```

Result: `** TEST SUCCEEDED **`

```sh
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-build-final-after-lint-split CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Result: `** BUILD SUCCEEDED **`

```sh
just lint
```

Result: exit 0, `Found 7 violations, 0 serious in 131 files`.

```sh
git diff --check
```

Result: exit 0, no output.

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-01-projection-focus-after-lint-split CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/RuntimeLaunchBootstrapProjectionTests/testCommandPaletteRootSearchCreateTabRefreshesProjectionModel
```

Result: `** TEST SUCCEEDED **`
