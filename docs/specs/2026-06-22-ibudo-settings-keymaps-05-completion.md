# settings-keymaps.05 Completion Evidence

Date: 2026-06-24

Task: `settings-keymaps.05` Leader Key Shortcut Sequences

## Completed Scope

- Added `[keymap]` config support for a physical leader shortcut and timeout.
- Kept the default leader key as `ctrl-,` with a 500 ms timeout.
- Extended JSONC keymaps with symbolic `<leader>` bindings while preserving regular one-stroke bindings.
- Restricted leader sequences to one or two unmodified post-leader keys.
- Preserved ordered binding behavior, duplicate warnings, disabled bindings, action ID validation, payload validation, and reload fallback.
- Added effective shortcut resolution for regular and leader bindings, including conflict diagnostics across overlapping contexts.
- Added configured-leader conflict handling so a regular binding cannot also claim the physical leader key in overlapping contexts.
- Added stateful leader routing with pending state, longest-match behavior, timeout cancellation, context-change cancellation, lifecycle cancellation, and dispatch tracing.
- Preserved routing priority for shortcut recorder, modals, command palette, composer, marked text, and native text input.
- Preserved terminal passthrough for unclaimed keys and the configured leader key when no active leader binding can claim it.
- Updated terminal host key policy so handled leader events are not replayed into Ghostty `keyDown`.
- Added leader-aware command-palette shortcut labels while keeping symbolic labels such as `<leader> c`.
- Kept settings UI, keybinding editor UI, shortcut recorder UI, visible hint UI, file watchers, live reload, global hotkeys, arbitrary key sequences, recursive mappings, and Ghostty keybind changes out of scope.

## Verification Commands

```sh
rg -n "LeaderConsoleDiagnostics|\[IbudoLeader\]|source: \"local-monitor\"|source: \"native-key-equivalent\"|source: \"keyboard-menu-fallback\"|source: String = \"direct\"|duplicate-consumed" Ibudo IbudoTests vendor/libghostty-spm/Sources vendor/libghostty-spm/Tests
just swiftpm-test
just unit-test
just component-test
just integration-test
swift test --package-path /Users/asyl/Documents/ibudo/vendor/libghostty-spm --filter TerminalHardwareKeyRouterTests
xcodebuild build -project /Users/asyl/Documents/ibudo/Ibudo.xcodeproj -scheme IbudoDebug -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -derivedDataPath /Users/asyl/Library/Developer/Xcode/DerivedData/ibudo-dev
```

Results:

- Temporary leader console diagnostics scan: passed with no matches.
- `just swiftpm-test`: passed, 586 Swift Testing tests in 62 suites.
- `just unit-test`: passed, 95 tests, 0 failures.
- `just component-test`: passed, 431 tests, 2 skipped, 0 failures.
- `just integration-test`: passed, 117 tests, 0 failures.
- `swift test --package-path vendor/libghostty-spm --filter TerminalHardwareKeyRouterTests`: passed, 22 tests.
- `xcodebuild build ... -scheme IbudoDebug`: passed.

The Xcode commands used `-enableCodeCoverage NO`, serial test execution through the `just` recipes, and the shared DerivedData path.

## User Runtime Evidence

- User configured leader key `ctrl-.` and exercised leader bindings in `IbudoDebug`.
- User observed leader mappings dispatching successfully.
- User observed that the post-leader key was initially still reaching the terminal.
- The terminal replay path was fixed by deferring Ghostty `keyDown` through the host policy for events already handled by Ibudo.
- User then confirmed the app-side behavior looked good.

All visual and interaction acceptance was owned by the user.

## Evidence Map

- Config evidence: `IbudoConfig`, `IbudoConfigLoader`, `ConfigurationTemplateWriter`, and configuration SwiftPM tests cover leader defaults, TOML parsing, timeout validation, starter templates, and invalid reload fallback.
- Keymap evidence: `IbudoKeymapLoader`, keymap contracts, and keymap SwiftPM tests cover symbolic `<leader>` parsing, one/two-key sequence limits, duplicate handling, disabled bindings, ordering, and mixed regular/leader bindings.
- Effective-map evidence: `ShortcutResolution`, `ShortcutDisplayLabel`, and command SwiftPM tests cover leader action validation, payload validation, conflicts, configured-leader conflicts, disabled-context overrides, labels, and primary shortcut lookup.
- Routing evidence: `ShortcutRouter`, `CommandRoutingLaunchBootstrap`, `HostShortcutPolicy`, and component tests cover pending leader routing, longest-match behavior, timeout dispatch/cancel, context cancellation, terminal/SSH ownership, and native key-equivalent suppression.
- Terminal-host evidence: `AppTerminalView+Input` and `TerminalHardwareKeyRouterTests` cover host policy checks before Ghostty terminal input and key-equivalent handling.
- Command-palette evidence: `ActionRootSearchSource`, `RuntimeLaunchBootstrap`, and component tests cover leader shortcut labels in palette rows.

## Deferred Scope

- Settings UI and keybinding editor UI remain deferred to later settings-keymaps tasks.
- Visible shortcut hints remain deferred.
- Config watchers and live reload remain deferred to `settings-keymaps.04`.
- Arbitrary multi-key sequences, recursive mappings, `localleader`, `<nowait>`, terminal search UI, global hotkeys, and Ghostty keybind changes remain out of scope.
