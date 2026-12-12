# Ibudo Settings Keymaps 01 Design

Date: 2026-06-03

## Purpose

This document defines the design for `settings-keymaps.01: Config And Keymap Loading`.

The task adds Ibudo's first config/keymap loading subsystem: starter editable files, TOML app config parsing, JSONC keymap parsing, typed effective state, diagnostics, fallback behavior, and a narrow app launch bridge.

## Reference Contracts

This design cites:

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for the `settings-keymaps.01` purpose, dependencies, and exit criteria.
- `docs/architecture-decisions/11-settings-config-and-theme-architecture.md` for TOML config ownership, initial config shape, Ghostty config path, and appearance ownership.
- `docs/architecture-decisions/12-keymaps-and-shortcut-routing-architecture.md` for keymap JSONC shape, contexts, `null` unbinding, parameterized bindings, and fallback behavior.
- `docs/architecture-decisions/20-data-model-and-storage-architecture.md` for TOML, JSONC, SQLite, and Keychain storage boundaries.
- `docs/architecture-decisions/21-startup-and-app-bootstrap-flow.md` for startup phase ordering and config/keymap fallback behavior.
- `docs/architecture-decisions/22-error-handling-and-recovery-model.md` for preserving invalid user-authored config and keymap files.
- `docs/architecture-decisions/23-testing-strategy.md` for config, keymap, diagnostics, and persistence test expectations.
- `docs/specs/2026-06-02-ibudo-app-shell-03-design.md` for the `IbudoStorage` ownership boundary.

## Decision

Implement config/keymap loading as a bootstrap and explicit reload subsystem in `IbudoStorage`.

`settings-keymaps.01` should create starter editable files when missing, parse and validate known config/keymap structure, return typed diagnostics, and keep the app usable with defaults or the last valid state when user-authored files are invalid.

This task should not implement file watchers, settings UI, keybinding recorder UI, action registry validation, shortcut routing, Activity Log persistence, Ghostty terminal refresh, or command palette integration.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Bootstrap only | Rejected | It would satisfy launch defaults but make explicit reload, diagnostics, and later settings commands harder to integrate. |
| Bootstrap plus explicit reload service | Selected | It matches the catalog scope, supports startup and later commands, and avoids pulling in watcher/UI/routing behavior early. |
| Full live reload now | Rejected | It crosses into settings UI, Activity Log, terminal refresh, command routing, and watcher behavior that belong to later tasks. |

## Module Boundary

Most implementation belongs in `IbudoStorage` because the agreed module boundary assigns config/keymap loading there. Shared primitive types may remain in or be added to `IbudoCore` only when later command-system work needs them.

| Target | Responsibility |
| --- | --- |
| `IbudoStorage` | Path resolution, starter templates, TOML loading, JSONC loading, validation, effective state, reload results, config/keymap diagnostics. |
| `IbudoCore` | Existing shared primitives such as `ActionID`, `DiagnosticDomain`, `DiagnosticSeverity`, and `RecoveryKind`. |
| `Ibudo` | Narrow launch bridge that invokes configuration bootstrap and records sanitized lifecycle messages. |

`IbudoStorage` must not import SwiftUI or AppKit. UI surfaces must not read or write TOML/JSONC directly.

## Components

| Component | Responsibility |
| --- | --- |
| `ConfigurationPathResolver` | Resolves `~/.config/ibudo/config.toml` and `~/.config/ibudo/keymap.jsonc`; supports injected roots for tests. |
| `ConfigurationTemplateWriter` | Creates starter files only when missing. Existing files are never overwritten by bootstrap. |
| `IbudoConfigLoader` | Parses TOML, validates known config keys, ignores unknown sections and keys, and returns effective config or diagnostics. |
| `IbudoKeymapLoader` | Parses JSONC, validates known keymap structure, contexts, shortcuts, `null`, and payload shape. |
| `ConfigurationBootstrapper` | Creates missing starter files, loads config/keymap, applies fallback behavior, and returns a single bootstrap result. |
| `ConfigurationBootstrapResult` | Reports effective config, effective keymap, source paths, fallback state, and diagnostics. |
| `ConfigurationLaunchBootstrap` | App target bridge that logs concise lifecycle details without exposing full local paths. |

The explicit reload API should accept previous valid state and return either a swapped effective state or the previous state plus diagnostics.

## Config File

Ibudo owns:

```text
~/.config/ibudo/config.toml
```

The starter template should be:

```toml
[appearance]
theme_source = "ghostty"
theme = "gruvbox"
background_opacity = 0.5
background_glass = "regular"

[ghostty]
config_path = "~/.config/ghostty/config"
read_user_config = true

[terminal.profile.global]
font_family = "Maple Mono"
font_size = 13
shell_integration = true

[terminal.profile.per_pane]
enabled = true

[session]
restore_on_startup = "last_session"
restore_terminal_scrollback = false
restore_composer_draft = "crash_only"

[storage]
composer_sent_limit = 50
recent_locations_limit = 100
github_cache_ttl_minutes = 10
runtime_log_retention_days = 7

[notifications]
macos_enabled = true
sound_enabled = false
keep_recent = 200
dock_badge_enabled = true
```

Config validation uses a whitelist approach:

- Unknown sections and keys are ignored without diagnostics.
- Known booleans, strings, enums, and numbers must have the expected type.
- Known enum values must be one of the documented values.
- Known numeric values must be in simple safe ranges.
- Invalid known values reject the config load.
- Invalid existing files are left untouched.

Initial validation rules:

| Key | Rule |
| --- | --- |
| `appearance.theme_source` | `"ghostty"` initially. |
| `appearance.theme` | Non-empty string. |
| `appearance.background_opacity` | Number from `0.0` through `1.0`. |
| `appearance.background_glass` | One of `"off"`, `"regular"`, or `"clear"`. |
| `appearance.bottom_bar_faded_opacity` | Number from `0.0` through `0.4`. |
| `ghostty.config_path` | Non-empty string. |
| `ghostty.read_user_config` | Boolean. |
| `terminal.profile.global.font_family` | Non-empty string. |
| `terminal.profile.global.font_size` | Number from `6` through `48`. |
| `terminal.profile.global.shell_integration` | Boolean. |
| `terminal.profile.per_pane.enabled` | Boolean. |
| `session.restore_on_startup` | `"last_session"` or `"empty"`. |
| `session.restore_terminal_scrollback` | Boolean. |
| `session.restore_composer_draft` | `"never"` or `"crash_only"`. |
| `storage.composer_sent_limit` | Integer from `0` through `1000`. |
| `storage.recent_locations_limit` | Integer from `0` through `1000`. |
| `storage.github_cache_ttl_minutes` | Integer from `0` through `1440`. |
| `storage.runtime_log_retention_days` | Integer from `0` through `365`. |
| `notifications.macos_enabled` | Boolean. |
| `notifications.sound_enabled` | Boolean. |
| `notifications.keep_recent` | Integer from `0` through `5000`. |
| `notifications.dock_badge_enabled` | Boolean. |

## Keymap File

Ibudo owns:

```text
~/.config/ibudo/keymap.jsonc
```

The starter template should be:

```jsonc
[
  {
    "context": "Workspace",
    "bindings": {
      "cmd-p": "command_palette.open",
      "cmd-,": "settings.open"
    }
  },
  {
    "context": "TerminalPane",
    "bindings": {
      "cmd-d": "pane.split_right",
      "cmd-shift-d": "pane.split_down",
      "cmd-k": "terminal.clear",
      "cmd-w": "pane.close"
    }
  },
  {
    "context": "GitPanel",
    "bindings": {
      "cmd-enter": "git.commit",
      "backspace": ["git.discard_selected", { "target": "selection" }]
    }
  }
]
```

Keymap validation also uses a whitelist approach:

- Unknown group fields are ignored.
- The top-level value must be an array.
- Each group must include a known `context` and a `bindings` object.
- Unknown contexts reject the keymap load.
- Binding keys must use supported shortcut syntax.
- Binding values may be an action ID string, `null`, or `[actionID, payloadObject]`.
- Action IDs are unresolved strings in this task.
- Unknown action IDs are not rejected until the real `ActionRegistry` exists.
- Payload objects must contain string, number, boolean, or null values only.
- Invalid existing files are left untouched.

Supported initial contexts:

```text
Workspace
WorkspaceTab
TerminalPane
SshPane
FilePreviewPane
ChangesPane
GitPanel
FileTreePanel
SnippetsPanel
Composer
Settings
CommandPalette
```

Supported shortcut syntax:

- Modifiers: `cmd`, `command`, `ctrl`, `control`, `shift`, `option`, `opt`, `alt`.
- Separators: `-`.
- Keys: single printable characters plus `tab`, `return`, `enter`, `escape`, `backspace`, `delete`, `space`, `left`, `right`, `up`, and `down`.
- At least one modifier is required except for non-text control keys used in focused non-terminal contexts, such as `backspace`, `escape`, arrows, `tab`, and `return`.
- Key sequences and leader mappings are not supported.

Duplicate handling in this task is intentionally narrow:

- Same normalized shortcut repeated in the same context keeps the later binding and emits a non-fatal diagnostic.
- Duplicate same action, shortcut, and context emits a non-fatal diagnostic.
- Same shortcut in different contexts does not warn here.
- Overlapping context conflict detection belongs to `command-system.02`.

## Fallback And Reload

Startup behavior:

1. Resolve config and keymap paths.
2. Create missing starter files.
3. Load and validate config.
4. Load and validate keymap.
5. Return effective state and diagnostics.

Fallback rules:

| Situation | Behavior |
| --- | --- |
| Missing `config.toml` | Create starter file and load defaults. |
| Missing `keymap.jsonc` | Create starter file and load defaults. |
| Invalid TOML | Use built-in config defaults and return diagnostics. |
| Invalid JSONC | Use built-in default keymap and return diagnostics. |
| Invalid known config value | Use built-in config defaults or previous valid config on reload. |
| Invalid keymap structure | Use built-in default keymap or previous valid keymap on reload. |
| Valid reload after invalid reload | Apply new effective state and report recovery through returned state. |

Existing invalid files must not be rewritten, repaired, moved aside, or truncated.

Explicit reload behavior:

- Valid config reload swaps the effective config.
- Valid keymap reload swaps the effective keymap.
- Invalid config reload keeps the previous valid config.
- Invalid keymap reload keeps the previous valid keymap.
- Reload returns diagnostics rather than writing Activity Log rows.

File watching is deferred. The reload API should be usable later by file watchers, settings GUI saves, and command actions.

## Diagnostics

Before Activity Log exists, diagnostics are returned as typed values and optionally summarized through launch lifecycle logging.

Each diagnostic should include:

| Field | Purpose |
| --- | --- |
| `domain` | `config` or `keymap`. |
| `severity` | `info`, `warning`, or `error`. |
| `recovery` | `auto_recovered`, `needs_user_action`, or `degraded`. |
| `sourcePath` | Full path in typed result, redacted from public lifecycle detail. |
| `location` | Known key, context, binding, or shortcut when applicable. |
| `summary` | Short user-facing summary. |

Diagnostics are visible to tests and later diagnostics UI. `ConfigurationLaunchBootstrap` should only log safe summaries such as counts and domains, not full local paths or raw file contents.

## App Launch Integration

Add a narrow app launch bridge mirroring `StorageLaunchBootstrap`.

`IbudoApp.init()` should invoke configuration bootstrap before storage bootstrap according to the startup docs. Since this task does not implement a full startup coordinator, launch integration should remain a small bridge and avoid global mutable settings state beyond the returned bootstrap result.

Launch evidence should show:

```text
configuration.bootstrap.loaded.config=ok keymap=ok diagnostics=0
```

or a similarly concise redacted warning when fallback was used.

Config/keymap bootstrap failures should not crash the app when built-in defaults can be used. Failure to create or access the config directory should return diagnostics and keep the app usable with built-in defaults unless the filesystem failure prevents the bridge from representing defaults at all.

## Testing

Unit tests:

- Missing config creates `config.toml` and loads defaults.
- Missing keymap creates `keymap.jsonc` and loads defaults.
- Invalid TOML keeps file untouched and falls back.
- Invalid JSONC keeps file untouched and falls back.
- Unknown TOML keys and sections are ignored.
- Invalid known TOML enum, type, or range rejects config.
- Unknown keymap group fields are ignored.
- Unknown keymap context rejects keymap.
- Invalid shortcut syntax rejects keymap.
- `null` disables a binding in the parsed model.
- Parameterized bindings parse into action ID plus payload.
- Same-context duplicate shortcut emits a non-fatal diagnostic and keeps the later binding.
- Cross-context same shortcut does not warn.
- Explicit reload keeps previous valid state on invalid reload.
- Later valid reload applies and reports recovery state.
- Launch bootstrap lifecycle detail does not expose full local paths.
- `IbudoStorage` has no SwiftUI or AppKit imports.

Integration evidence:

- App launch invokes config/keymap bootstrap.
- Config and keymap starter files are created at `~/.config/ibudo`.
- Invalid user files produce diagnostics without crashing.

Final verification should run:

```text
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

## Completion Evidence

`settings-keymaps.01` is complete when:

```text
Default config loads when user config is absent.
Default keymap loads when user keymap is absent.
Missing config and keymap files are bootstrapped as editable starter files.
Invalid TOML produces typed diagnostics without crashing.
Invalid JSONC produces typed diagnostics without crashing.
Config source remains editable TOML.
Keymap source remains editable JSONC.
Explicit reload APIs preserve last valid state on invalid reload.
App launch performs narrow config/keymap bootstrap and logs redacted lifecycle detail.
Tests cover config defaults, validation, fallback, keymap parsing, duplicate handling, and launch logging.
```

## Exclusions

Excluded from `settings-keymaps.01`:

- filesystem watcher installation
- live hot reload propagation
- settings GUI
- keymap editor
- shortcut recorder
- shortcut hint UI
- command palette integration
- command/action registry implementation
- unknown action ID validation
- context-overlap conflict detection
- key routing and terminal passthrough
- Activity Log persistence
- diagnostics panel
- Ghostty config sandwich application
- terminal surface refresh
- theme picker
- global hotkeys
