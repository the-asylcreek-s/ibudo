# panes-layout.04 Completion

Date: 2026-06-13

Task: `panes-layout.04` Pane Operations

## Completed

- Added pane operation models for title mutation, slot reorder, split drop edge, and session-only maximize state.
- Added `WorkspaceTabStore` mutations for pane rename, clear title, maximize, slot reorder, pane move, close, focus, and Bonsplit snapshot reconciliation.
- Registered pane operation actions with payload validation, request-aware availability, default shortcuts, and hidden drag/drop-only action rows.
- Wired runtime handlers for split, close, focus, move, reorder, move-to-slot, split-with-pane, rename, clear title, maximize, and workspace-tab navigation.
- Added Bonsplit surface operation methods and Ibudo-owned pane chrome controls that dispatch `ActionRequest` values before mutating layout.
- Added pane Root Search rows with pane index and effective title, while keeping rename and drag/drop-only actions out of ordinary command rows.
- Added native View menu pane/workspace-tab commands, effective-keymap shortcut labels, and request-aware enabled-state refresh.
- Added native menu shortcut routing support so SwiftUI menu key equivalents can render while dispatching once through Ibudo routing with window context.
- Kept unsupported Bonsplit affordances hidden or disabled for `.04`; Bonsplit tab reordering and cross-pane drag/drop remain disabled in the Ibudo configuration.

## Evidence

- `PaneOperationTests` verifies title mutation, title clearing, maximize state, and slot reorder behavior.
- `WorkspaceTabStoreTests` verifies pane focus, close, move, replace, snapshot, maximize, and layout reconciliation behavior.
- `PaneActionTests`, `ActionDispatcherTests`, and `EffectiveShortcutMapTests` verify pane action descriptors, payload validation, request-aware availability, and shortcut lookup.
- `RootSearchEngineTests` and `ActionRootSearchSourceTests` verify pane rows, command rows, hidden drag/drop-only actions, and shared availability.
- `AppShellBonsplitLayoutAdapterTests` and `AppShellWorkspaceTabIntegrationTests` verify Bonsplit adapter operations, visible controls, disabled Bonsplit affordances, projection refresh, and surface/store synchronization.
- `RuntimeLaunchBootstrapTests` verifies dispatcher-backed pane operations, operation trace spans, root search context, workspace-tab navigation, and menu placement.
- `CommandRoutingLaunchBootstrapTests`, `CommandRoutingLaunchBootstrapRouteTests`, and `NativeShortcutBridgeTests` verify native menu shortcut descriptors, exactly-once shortcut routing, fallback suppression, and window-context routing.
- Design and primary plan: `docs/specs/2026-06-11-ibudo-panes-layout-04-design.md`; `docs/plans/2026-06-11-ibudo-panes-layout-04.md`.
- Supplemental plans completed as part of this task: `docs/plans/2026-06-12-ibudo-menu-shortcut-source-of-truth.md`; `docs/plans/2026-06-12-ibudo-native-menu-shortcut-routing.md`; `docs/plans/2026-06-12-native-shortcut-bridge.md`; `docs/plans/2026-06-12-native-view-menu-availability-refresh.md`; `docs/plans/2026-06-12-shared-request-aware-availability.md`.

Current verification:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-panes-layout-04-final CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/PaneOperationTests -only-testing:IbudoTests/WorkspaceTabStoreTests -only-testing:IbudoTests/PaneActionTests -only-testing:IbudoTests/RootSearchEngineTests -only-testing:IbudoTests/ActionRootSearchSourceTests -only-testing:IbudoTests/AppShellBonsplitLayoutAdapterTests -only-testing:IbudoTests/AppShellWorkspaceTabIntegrationTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapRouteTests -only-testing:IbudoTests/NativeShortcutBridgeTests -only-testing:IbudoTests/EffectiveShortcutMapTests -only-testing:IbudoTests/ActionDispatcherTests
```

Result: passed on June 13, 2026, with exit status 0.

Formatter and diff hygiene:

```sh
swift-format format --in-place --parallel <changed Swift files>
swift-format lint --parallel <changed Swift files>
swiftlint lint --fix --no-cache --quiet <changed Swift files>
git diff --check
```

Result: `swift-format format`, `swift-format lint`, `swiftlint --fix`, and `git diff --check` completed successfully. `swiftlint lint --no-cache --quiet <changed Swift files>` exits 2 on structural rules for large files and vendor files, including file length, type length, function length, complexity, and short geometry identifiers; no autocorrectable violations remain.

## Notes

- Drag/drop-only action descriptors and adapter methods are present, but user drag/drop remains disabled through `allowTabReordering: false` and `allowCrossPaneTabMove: false`.
- Real terminal, SSH, browser, file preview, Changes, persistence/restore, and file/drop runtime behavior remain later tasks.
- Visual screenshot evidence was not captured for this completion file.
- Post-review follow-ups were intentionally left for the next change: rejected `pane.split_with_pane` rollback hardening, maximize availability alignment to slot count, and target-pane trace kind attribution.
