# settings-keymaps.01 Completion Evidence

Date: 2026-06-03

Implemented `settings-keymaps.01: Config And Keymap Loading`.

Commit: `7194ab4 feat(configuration): add settings and keymap loading`

## Scope Completed

- Added production and test config path resolution for `~/.config/ibudo/config.toml` and `~/.config/ibudo/keymap.jsonc`.
- Added starter TOML and JSONC template creation for missing user files.
- Added runtime defaults and template equivalence coverage so starter files match effective defaults.
- Added TOML config loading with a known-key whitelist, typed validation, typed diagnostics, fallback defaults, and last-valid reload preservation.
- Added JSONC keymap loading with ordered binding parsing, duplicate-shortcut diagnostics, alias normalization, explicit disable bindings, typed action IDs, and payload parsing.
- Added invalid TOML, invalid JSONC, malformed shortcut, duplicate shortcut, JSON escape, and unknown-key/unknown-field coverage.
- Added configuration bootstrap orchestration and app-launch lifecycle logging with redacted diagnostic details.
- Added reload behavior that keeps the previous valid state for invalid reloads and returns defaults when config/keymap files are deleted.

## Verification

Focused settings/keymaps tests passed:

```sh
xcodebuild -quiet test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-settings-keymaps-focused CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ConfigurationPathResolverTests -only-testing:IbudoTests/ConfigurationTemplateWriterTests -only-testing:IbudoTests/IbudoConfigLoaderTests -only-testing:IbudoTests/IbudoKeymapLoaderTests -only-testing:IbudoTests/ConfigurationBootstrapperTests -only-testing:IbudoTests/ConfigurationLaunchBootstrapTests -only-testing:IbudoTests/ConfigurationBoundaryTests
```

Full test suite passed:

```sh
xcodebuild -quiet test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-review-fixes-full-active CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Architecture regression check passed without `ONLY_ACTIVE_ARCH`:

```sh
xcodebuild -quiet test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-arch-check CODE_SIGNING_ALLOWED=NO -only-testing:IbudoTests/IbudoKeymapLoaderTests/testEscapedActionIDUsesJSONStringDecoding
```

Format and lint recipes passed:

```sh
just format
just lint
```

Focused config-loader tests passed after lint refactoring:

```sh
xcodebuild -quiet test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-format-lint-config-tests CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/IbudoConfigLoaderTests
```

Whitespace check passed:

```sh
git diff --check
```

## Known Warnings

`just lint` exits with status `0` and reports warnings only. Remaining warnings are not serious violations under the current SwiftLint configuration.

Xcode emits the existing traditional headermap warning during builds/tests.

## Explicit Exclusions

The task intentionally does not implement settings UI, keymap editor UI, filesystem watchers, command/action registry validation, key routing, command palette integration, Activity Log persistence, diagnostics panel UI, Ghostty config sandwich application, terminal refresh, or shortcut recording.
