# command-system.02 Completion Evidence

Date: 2026-06-03
Updated: 2026-06-04

Implemented `command-system.02: Key Routing And Shortcut Resolution`.

## Scope Completed

- Moved shared keymap contracts into `IbudoCore`.
- Added registry-backed effective shortcut map validation.
- Added context-aware shortcut conflict detection.
- Added pure shortcut routing for recorder, modal, palette, composer, native input, app actions, terminal passthrough, and AppKit passthrough.
- Added text input and marked-text safety checks.
- Added AppKit event normalization and idempotent shortcut monitor installation.
- Added app launch assembly for registry, dispatcher, active keymap, and shell-context routing bridge.
- Added launch-bridge warnings for claimed shortcuts whose dispatch result is unavailable, failed, or requires confirmation.
- Added pure modifier hint state for future visible shortcut hints.
- Added tombstone handling so disabled context-specific shortcuts block broader fallback.
- Added main-window scoped routing and focused route-context injection for app shell events.
- Added unavailable-action reservation so claimed shortcuts remain consumed while diagnostics are recorded.
- Added native text-input safety for printable, navigation, marked-text, Option/dead-key, Backspace, and Delete input.
- Centralized shortcut normalization across loader, core contracts, and AppKit event adapter, including named keys, punctuation, hyphen keys, and keypad fallback names.
- Preserved boundaries: storage parses JSONC, commands does not import storage, and views do not define action metadata.

## Verification

Focused command-system tests passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command02-final-command CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/EffectiveShortcutMapTests -only-testing:IbudoTests/ShortcutContextGraphTests -only-testing:IbudoTests/ShortcutRouterTests -only-testing:IbudoTests/ModifierHintStateTests -only-testing:IbudoTests/CommandBoundaryTests
```

Focused storage/core/app-shell tests passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command02-final-storage CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/KeymapContractTests -only-testing:IbudoTests/IbudoKeymapLoaderTests -only-testing:IbudoTests/ConfigurationTemplateWriterTests -only-testing:IbudoTests/AppShellShortcutEventAdapterTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests
```

Full test suite passed before and after formatting:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command02-final-full CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-command02-final-full-after-format CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Post-review shortcut normalization checks passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-punctuation-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -parallel-testing-enabled NO -only-testing:IbudoTests/AppShellShortcutEventAdapterTests/testPrintablePunctuationKeysMatchLoaderCanonicalShortcuts -only-testing:IbudoTests/AppShellShortcutEventAdapterTests/testPrintableKeyCodeFallbackHandlesEmptyCharacterEvents -only-testing:IbudoTests/KeymapContractTests/testShortcutNormalizesHyphenKey -only-testing:IbudoTests/KeymapContractTests/testShortcutKeyNamesOwnPrintableKeyCodeFallbacks
```

Post-review focused shortcut/keymap suites passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-punctuation-focused CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -parallel-testing-enabled NO -only-testing:IbudoTests/AppShellShortcutEventAdapterTests -only-testing:IbudoTests/KeymapContractTests -only-testing:IbudoTests/IbudoKeymapLoaderTests -only-testing:IbudoTests/ShortcutRouterTests
```

Post-review full suite passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-punctuation-full CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -parallel-testing-enabled NO
```

Format, lint, and whitespace checks passed:

```sh
just format
just lint
git diff --check
```

`just lint` exited 0 with warnings only.

## Notes

- Several earlier focused `xcodebuild test` attempts hit app-host test bootstrap or LaunchServices hangs. Re-running with fresh derived data paths produced passing results.
- `just format` and `just lint` emitted sandbox-related SwiftPM/Xcode cache warnings while still completing successfully.
- The installed launch bridge now defaults to workspace/workspace tab contexts and accepts focused runtime context injection for pane, Git panel, palette, composer, modal, and native text-input state.
- Local reference review against `cmux`, `muxy`, and `macterm` did not identify more required command-system.02 runtime fixes. Deferred learnings for future tasks: layout-aware keyboard translation, richer responder-chain forwarding, shortcut recorder physical-key capture, browser editable forwarding, and extension conflict auto-unassignment.
