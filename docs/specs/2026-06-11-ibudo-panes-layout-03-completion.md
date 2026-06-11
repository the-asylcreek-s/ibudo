# panes-layout.03 Completion

Date: 2026-06-11

Task: `panes-layout.03` Pane Focus And Lifecycle

## Completed

- Added pane-content focus state with deterministic focus history pruning and separate last terminal-like focus tracking.
- Routed workspace tab action context through the focused pane and last terminal-like pane without changing tab-scoped workspace actions.
- Updated pane close, replace, move, and Bonsplit snapshot application paths so accepted layout changes reconcile focus predictably.
- Projected Bonsplit selected panes back into `WorkspaceTabStore` only after accepted snapshots.
- Added pane lifecycle recording for focus, close, and focus failure diagnostics through runtime trace spans, with the mount recorder seam available for later surface runtimes.

## Evidence

- `PaneFocusReducerTests` verifies focus history, stale focus pruning, fallback behavior, and terminal-like tracking.
- `WorkspaceTabStoreTests` verifies focus initialization, focus changes, close rejection for the last pane, replace/move focus behavior, snapshot focus adoption, and lifecycle recording.
- `WorkspaceTabActionContextTests` verifies focused pane and last terminal-like pane projection.
- `AppShellBonsplitLayoutAdapterTests` and `AppShellWorkspaceTabIntegrationTests` verify Bonsplit focus routing and accepted-snapshot ordering.
- `RuntimeLaunchBootstrapTests` verifies pane lifecycle trace spans and stale focus failure diagnostics.
- `ActivityLaunchRecorderTests` verifies existing workspace-tab activity scope is preserved when a pane is focused.

Current verification:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-03-focused-after-task4-rerun CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -only-testing:IbudoTests/PaneFocusReducerTests -only-testing:IbudoTests/WorkspaceTabStoreTests -only-testing:IbudoTests/WorkspaceTabActionContextTests -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests -only-testing:IbudoTests/RuntimeLaunchBootstrapProjectionTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/PaneLifecycleTraceRecorderTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTraceTests -only-testing:IbudoTests/ActivityLaunchRecorderTests
```

Result: passed on June 11, 2026, with 123 tests and 0 failures.

## Notes

- `just test` was not used because the current recipe does not include `-enableCodeCoverage NO`.
- Full pane operation UI/actions, persistence/restore, and real terminal/browser/file runtimes remain later tasks.
