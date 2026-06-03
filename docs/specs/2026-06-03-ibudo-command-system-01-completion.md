# command-system.01 Completion Evidence

Date: 2026-06-03

Implemented `command-system.01: Stable Action Registry`.

## Scope Completed

- Added the `IbudoCommands` target as a Foundation-only command-system module over `IbudoCore`.
- Added stable action descriptors, categories, contexts, side-effect flags, availability states, dispatch receipts, confirmation prompts, and structured dispatch failures.
- Added synthetic `ActionContextSnapshot` values for availability and dispatch tests.
- Added `ActionRegistry` registration, duplicate rejection, lookup, canonical alias resolution, request validation, and descriptor-backed validation success.
- Added `ActionDispatcher` lookup, payload validation, availability revalidation, confirmation gating, canonical request dispatch, and diagnostic failure shaping.
- Added built-in descriptors for every current default keymap action ID.
- Kept shortcut ownership in `IbudoStorage` keymaps; descriptors do not expose default shortcut bindings.
- Reused `IbudoCore.ActionPayload` for keymap payload parsing and template rendering so keymap and action request payloads do not drift.
- Added command boundary tests proving `IbudoCommands` only imports `Foundation` and `IbudoCore`, and `IbudoStorage` does not import `IbudoCommands`.
- Added coverage for registration, lookup, aliases, payload validation, unavailable actions, hidden actions, confirmation gating, canonical alias dispatch, built-in action metadata, Git availability, and terminal-like pane availability.

## Verification

Format passed:

```sh
just format
```

Focused command/core/keymap/config tests passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS' -only-testing:IbudoTests/ActionRegistryTests -only-testing:IbudoTests/ActionDispatcherTests -only-testing:IbudoTests/CommandBoundaryTests -only-testing:IbudoTests/BuiltInActionCatalogTests -only-testing:IbudoTests/CoreContractTests -only-testing:IbudoTests/IbudoKeymapLoaderTests -only-testing:IbudoTests/ConfigurationTemplateWriterTests
```

Build-for-testing passed:

```sh
xcodebuild build-for-testing -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS'
```

Full test suite passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS'
```

App build passed:

```sh
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS'
```

Lint passed with warnings only:

```sh
just lint
```

Whitespace check passed:

```sh
git diff --check
```

Final code review subagent reported no actionable findings after the shared payload and descriptor-backed validation fixes.

## Known Warnings

`just lint` exits with status `0` and reports warnings only. Remaining warnings are existing storage/config/test style warnings under the current SwiftLint configuration.

Xcode emits the existing traditional headermap warning during builds/tests.

One focused app-hosted test invocation hung before XCTest output while a stale `Ibudo.app` host remained. After terminating the stale host, the full scheme test passed and included `BuiltInActionCatalogTests.testTerminalClearIsRuntimeUnavailableWithFocusedSSHTerminalPane`.

## Explicit Exclusions

The task intentionally does not implement key routing, shortcut conflict resolution, command palette UI, menus, toolbar wiring, settings UI, keybinding recorder UI, pane runtime operations, terminal runtime operations, Git execution, Activity Log persistence, confirmation modal UI, CLI/control socket behavior, or live keymap reload wiring.
