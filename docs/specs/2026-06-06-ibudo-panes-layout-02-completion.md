# panes-layout.02 Completion

Date: 2026-06-11

Task: `panes-layout.02` Split Tree Runtime

## Completed

- Added versioned workspace tab layout snapshots for split roots, slot records, selected slots, and geometry frames.
- Integrated Bonsplit 1.1.1 as the split tree/runtime engine.
- Added a Bonsplit adapter that maps Bonsplit panes/tabs to stable Ibudo pane slot and content IDs.
- Wired the app shell to render a Bonsplit-backed pane surface for the active workspace tab.
- Persisted split-right, split-down, nested split, focus, and geometry snapshots back into `WorkspaceTabStore`.
- Added pane-layout trace spans for split, reconcile, and validation-failure paths.

## Evidence

- `WorkspaceTabLayoutSnapshotTests` verifies versioned serialization and validation.
- `WorkspaceTabStoreTests` verifies stable pane/slot allocation, snapshot application, rejection, and targeted tab updates.
- `AppShellBonsplitLayoutAdapterTests` covers right/down splits, nested splits, divider resize clamping, stable content IDs, focus reconcile, and validation tracing callbacks.
- `AppShellWorkspaceTabIntegrationTests` covers the selected workspace tab owning the Bonsplit surface, split state storage, and recreated surface preservation of stored split layouts.
- `RuntimeLaunchBootstrapTests.testRuntimeWorkspaceTabRecorderEmitsPaneLayoutSpans` covers runtime trace spans and split correlation attributes.
- Desktop screenshot captured from a signed local build at `/tmp/ibudo-panes-layout-02-desktop.png`; it shows the initial Bonsplit pane surface, inspector, composer, and activity regions without visible overlap at one desktop viewport.

Current verification:

```sh
just test
```

Result: passed on June 11, 2026.

## Notes

- Additional screenshot capture was intentionally skipped per the June 11, 2026 acceptance direction; the current evidence is the passing project test recipe and the provided nested Bonsplit layout screenshot.
