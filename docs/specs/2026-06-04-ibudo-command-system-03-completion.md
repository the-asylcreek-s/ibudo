# Ibudo Command System 03 Completion Evidence

Date: 2026-06-04

## Completed Scope

- Added Root Search models, fuzzy matching, sectioning, context boosts, frecency boosts, scores, and match ranges in `IbudoCommands`.
- Added action-registry-backed search source with keymap shortcut metadata and availability filtering.
- Added SQLite-backed command usage store over the existing `command_usage` migration.
- Added shell-backed command actions for opening the palette and copying action context.
- Added retained runtime launch wiring for storage, routing, usage persistence, and command palette state.
- Added Liquid Glass command palette overlay using the approved Spotlight base plus Raycast-style bottom action panel.
- Added focused XCTest coverage for storage, search ranking, source mapping, shell actions, controller behavior, overlay rendering, runtime bootstrap, shortcut routing, and shortcut monitor passthrough.

## Subagent Review

Subagents were used for implementation and review as required by the plan. Review findings were addressed:

- Palette navigation events now pass through native input while the palette is open.
- Command usage timestamps are stored as ISO-8601 text and still read legacy numeric values.
- Root Search rows now expose `score` and `matchedRanges`.
- Root Search applies current-surface boosts and de-duplicates section rows.
- Runtime shell actions avoid unsafe off-main-thread `MainActor.assumeIsolated` use.
- Route context now captures shell workspace/sidebar state instead of only window identity.
- Action-ID exact/prefix matches rank above title-prefix matches.
- Palette success dispatch closes the overlay before running the selected command.

## Verification

Passed:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-reviewfix4 CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/CommandUsageStoreTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/ShortcutRouterTests -only-testing:IbudoTests/AppShortcutMonitorTests -only-testing:IbudoTests/RootSearchEngineTests
```

Passed:

```bash
just format
```

Passed with non-serious SwiftLint warnings only:

```bash
just lint
```

Passed:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-full-final CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Passed after final review fixes:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-routefix3 CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/AppShortcutMonitorTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapRouteTests
```

Passed after final review fixes:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command03-full-final3 CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Passed:

```bash
git diff --check
```

## Known Constraint

The current app runtime retains one command palette controller for the current main shell. The app already disables the New Window command, and route context is installed for the resolved main window. If Ibudo later supports multiple live main windows, palette state should move to a per-window runtime boundary.
