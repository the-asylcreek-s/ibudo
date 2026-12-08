# Ibudo Terminal 03 Design

Date: 2026-06-16

Task: `terminal.03: Terminal Config Sandwich`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The remaining ambiguity is technical: `terminal.03` must apply the agreed terminal configuration order without reopening terminal lifecycle, key routing, terminal metadata, settings UI, or file watcher work.

One local precedence wrinkle is resolved here: Ibudo's built-in terminal defaults are fallback defaults, while imported Ghostty config must remain honored unless an explicit Ibudo TOML or pane override replaces a value. That keeps the catalog's "Ghostty font, theme, cursor, and shell integration settings are honored where supported" criterion compatible with the documented sandwich order.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `terminal.03` scope, dependencies, exit criteria, and exclusions implied by neighboring terminal tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed prerequisites and later terminal tasks.
- `docs/specs/2026-06-13-ibudo-terminal-01-design.md` for the libghostty boundary, config import boundary, generated config isolation, and fork policy.
- `docs/specs/2026-06-13-ibudo-terminal-02-design.md` and completion evidence for pane-owned terminal lifecycle, runtime bootstrap, and exclusions.
- `docs/specs/2026-06-03-ibudo-settings-keymaps-01-design.md` and completion evidence for TOML config loading, explicit reload, diagnostics, and last-valid fallback.
- `docs/architecture-decisions/06-terminal-shell-integration.md`, `11-settings-config-and-theme-architecture.md`, `12-keymaps-and-shortcut-routing-architecture.md`, `18-pane-identity-titles-indexes-and-terminal-metadata.md`, and `23-testing-strategy.md`.
- Current code in `IbudoStorage`, `IbudoTerminalRuntime`, `Ibudo`, `IbudoCore`, and nearby tests.
- Local references in `Documents/{macterm,muxy,cmux,ghostty,warp,zed,t3code}` for Ghostty config wrapper files, app-owned versus Ghostty-owned settings, runtime config diagnostics, explicit-versus-default provenance, generated file isolation, and reload behavior.

## Decision

Implement `terminal.03` as a source-aware terminal configuration resolver plus runtime reload path.

The selected model is a generated Ghostty-compatible config sandwich:

```text
Ibudo terminal defaults
imported Ghostty config
Ibudo TOML terminal profile overrides
pane-specific overrides
app-required runtime overrides
```

The conceptual layer order above is represented by split executable slices. `EffectiveTerminalConfiguration.contents` remains the human-readable conceptual sandwich. `preRecursiveContents` contains Ibudo defaults plus the configured Ghostty `config-file` line. `postRecursiveContents` contains explicit Ibudo TOML profile overrides, pane overrides, and app-required runtime overrides. The Ghostty adapter loads the pre-recursive slice, asks libghostty to follow recursive `config-file` imports, then loads the post-recursive slice so Ibudo-owned overrides remain last even when the user's Ghostty config imports more files.

The resolver should produce an adapter-facing `EffectiveTerminalConfiguration` for each local terminal pane. The Ghostty-backed adapter validates the rendered config through libghostty before applying it. Successful config reload updates live terminal surfaces without recreating pane runtime handles. Failed reload keeps the previous live config, reports diagnostics, and does not change shell lifecycle state.

This task should route through `terminal.02` by using the existing `TerminalRuntimeBootstrap`, `TerminalRuntimeRegistry`, `LocalTerminalLaunchRequest`, and `GhosttyTerminalRuntimeAdapter` seams. It should not add new pane ownership, new terminal processes, new key routing, or terminal metadata behavior.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Generate one Ghostty-compatible sandwich per effective pane config | Selected | It preserves Ghostty parser semantics, allows libghostty diagnostics, keeps app-required overrides last, and fits the current adapter seam. |
| Parse Ghostty config into Ibudo-owned typed settings | Rejected | It would duplicate Ghostty config semantics and fail on options Ibudo does not understand. |
| Apply only Ibudo TOML profile fields and ignore imported Ghostty config | Rejected | It violates the catalog requirement to honor Ghostty font, theme, cursor, and shell integration settings where supported. |
| Add file watchers and live reload in this task | Deferred | Architecture wants hot reload eventually, but completed settings work only provides explicit reload. Watching belongs to later settings/keymap work. |

## Layer Semantics

### 1. Ibudo Terminal Defaults

Ibudo defaults are fallback renderer defaults, not a reason to erase the user's Ghostty config.

They should include only stable values Ibudo needs for a usable first-run terminal. Values that are also present in Ghostty config are overwritten by later layers.

### 2. Imported Ghostty Config

If `IbudoConfig.ghostty.readUserConfig` is true, expand and check `IbudoConfig.ghostty.configPath`, then emit it as a Ghostty `config-file` directive in the pre-recursive slice. Ibudo checks existence and readability; libghostty parses the file contents.

Rules:

- Missing or unreadable imported Ghostty config is non-fatal.
- If the path is missing, continue with Ibudo defaults and emit a warning diagnostic.
- If libghostty reports diagnostics for the imported file or anything it includes (unknown key, invalid value, missing theme, failed include), apply the parsed config: the imported lines libghostty accepted, plus Ibudo TOML, pane and runtime overrides. Record one warning Activity Event, `terminal_config_import_warning`, with libghostty's messages. Launch and reload behave the same; this matches Ghostty, which skips only the bad lines.
- Diagnostics from Ibudo's generated layers are application bugs. At launch, follow Runtime Flow step 8. On reload, keep the previous live config and report `terminal_config_runtime_rejected`.
- Attribution: when the full load reports diagnostics, the adapter loads the generated slices alone, without recursive `config-file` loading. Diagnostics there are generated-layer failures; all others belong to the import.
- `~` expansion is supported; environment expansion is not added in this task.
- The imported file remains user-owned and is never rewritten by Ibudo.
- Ghostty `config-file` includes must be interpreted by libghostty, preserving optional include, relative path, recursive include, cycle, and diagnostic behavior.
- Ibudo post-recursive overrides must be loaded after libghostty recursive config loading so nested Ghostty imports cannot erase Ibudo-owned runtime overrides.

Ghostty-owned options include font, theme/colors, cursor, shell integration settings, and non-conflicting terminal keybindings where libghostty supports them.

### 3. Ibudo TOML Terminal Profile

Ibudo TOML is the app settings source of truth, but `terminal.03` should not let built-in defaults silently override imported Ghostty values.

The config loader should expose source presence for terminal profile keys, or an equivalent source-aware result, so the sandwich can distinguish:

```text
fallback Ibudo default
user-authored Ibudo TOML override
```

This provenance matters even when the effective `IbudoConfig` value equals the built-in default. Clearing an Ibudo override should let the imported Ghostty value win again instead of making defaults indistinguishable from user intent.

Apply these Ibudo TOML keys after Ghostty config only when they are explicitly present in the loaded config source:

```text
terminal.profile.global.font_family
terminal.profile.global.font_size
terminal.profile.global.shell_integration
```

`terminal.when_last_pane_exits` remains an Ibudo lifecycle policy from `terminal.02`; it is not rendered into Ghostty config.

### 4. Pane Overrides

Use the existing `TerminalPaneContext.terminalProfileID` as the profile selection hook.

For `terminal.03`, pane override support is intentionally narrow:

- If per-pane profiles are enabled, a pane may select a profile ID.
- Unknown profile IDs fall back to the global effective profile and emit a warning diagnostic.
- Defining named profile storage or settings UI is out of scope unless the current TOML shape already supports it during implementation.
- Pane environment overrides keep flowing through the existing environment path.

### 5. App-Required Runtime Overrides

Runtime overrides always win and are generated by Ibudo, not edited by users:

```text
background-opacity = 0
background-blur = 0
env = IBUDO_WORKSPACE_TAB_ID=...
env = IBUDO_PANE_ID=...
env = IBUDO_PANE_INDEX=...
```

The background overrides prevent double opacity and blur because Ibudo owns native window opacity and glass. Identity environment values continue to use the sanitization added in `terminal.02`.

Ibudo-owned window layout, workspace tabs, splits, pane identity, and app keymap behavior are not delegated to Ghostty config. Terminal key passthrough and app shortcut conflict behavior remain `terminal.04`.

## Components

| Component | Responsibility |
| --- | --- |
| `TerminalConfigLayer` | Represents defaults, imported Ghostty source, Ibudo TOML overrides, pane overrides, and runtime overrides. |
| `TerminalConfigSandwichResolver` | Builds effective config for a pane from `ConfigurationBootstrapResult`, pane context, cwd, environment, and profile ID. |
| `EffectiveTerminalConfiguration` | Adapter-facing value containing rendered config text or config source, diagnostics, config fingerprint, and safe debug summary. |
| `TerminalConfigReloadCoordinator` | Applies a new configuration result to live terminal handles through the runtime registry and records success/failure. |
| `TerminalRuntimeConfigurationReloadingAdapter` | Narrow adapter protocol for applying effective config to existing handles without recreating shells. |
| `GhosttyTerminalRuntimeAdapter` implementation | Validates and applies config using `TerminalViewState`/`TerminalController`; preserves previous config on failure. |

`IbudoStorage` owns TOML parsing and source-presence data. `IbudoTerminalRuntime` owns Ghostty-compatible config rendering, validation, runtime application, and Ghostty diagnostics. `Ibudo` wires configuration bootstrap/reload into runtime bootstrap.

## Runtime Flow

Launch:

1. App bootstrap loads `ConfigurationBootstrapResult`.
2. `RuntimeLaunchBootstrap` passes it to `TerminalRuntimeBootstrap.registry`.
3. The terminal adapter is constructed with a `TerminalConfigSandwichResolver` or receives one through a provider.
4. `TerminalRuntimeBootstrap.prepare` passes pane ID, cwd, environment, and profile ID as it does today.
5. The adapter resolves the effective config for that pane before creating `TerminalViewState`.
6. If validation succeeds, the terminal starts with the effective config.
7. If libghostty reports diagnostics for the imported Ghostty config at initial launch, the pane starts with the parsed config, runtime overrides included, and the diagnostics are recorded as a warning.
8. If Ibudo-generated runtime overrides fail validation, the pane remains visible in a failed terminal state because that indicates an application bug or unsupported runtime.

Explicit reload:

1. Caller obtains a new `ConfigurationBootstrapResult` through `ConfigurationBootstrapper.reload(previousValid:)`.
2. `TerminalConfigReloadCoordinator` computes new effective configs for live terminal panes.
3. The registry asks the adapter to apply the new config to each live handle.
4. Handles that accept the config update in place.
5. Handles that reject the config (a generated-layer failure) keep their previous rendered config and report diagnostics. Import diagnostics never cause a rejection.
6. Reload result reports counts for applied, unchanged, failed, and skipped panes.

No file watcher is added in this task. The reload path should be command/API-ready so later settings work can call it from hot reload, settings UI, or command palette work.

Expose explicit reload as the action ID `terminal.reload_config`. This action is command-palette visible and has no default keymap in `terminal.03`; default shortcut policy and terminal key conflict behavior remain later settings/keymap and `terminal.04` work.

## Diagnostics And Activity

Config reload reports must distinguish:

```text
terminal_config_reload_succeeded
terminal_config_reload_unchanged
terminal_config_import_missing
terminal_config_import_unreadable
terminal_config_import_warning
terminal_config_generated_write_failed
terminal_config_runtime_rejected
terminal_config_unknown_profile
```

Rules:

- Config validation errors are configuration diagnostics, not terminal lifecycle failures.
- Surface creation failures keep using terminal lifecycle diagnostics from `terminal.02`.
- Activity Events are low-volume: failed initial config, failed reload, and successful explicit reload with changed live panes, and imported Ghostty config warnings (one per launch or reload).
- Runtime traces include pane ID, workspace tab ID, config fingerprint, layer names, diagnostic code, and reload source.
- Do not record full config text, full environment, terminal output, or secrets.

## Generated Config Isolation

Generated Ghostty config must be private to Ibudo and clearly separate from user-authored files.

Rules:

- User Ghostty config is read-only from Ibudo's perspective.
- Generated config files, if used instead of in-memory generated config, live under Ibudo application support or another Ibudo-owned support directory.
- Generated config filenames include no user path fragments.
- Stale generated files are cleaned when superseded where the underlying API does not already manage cleanup.
- `/private/tmp` must not be used for durable generated config state.

The rendered sandwich uses Ghostty `config-file` directives for user-owned Ghostty config, but the executable config must be split around libghostty recursive loading. The implementation must preserve the documented layer order and validate through libghostty either way.

Use this executable shape:

```text
pre-recursive generated config:
ibudo defaults
config-file = "/expanded/user/ghostty/config"

libghostty recursive config loading:
user Ghostty config
nested Ghostty config-file imports

post-recursive generated config:
ibudo-toml-overrides
pane-overrides
ibudo-runtime-overrides
```

A single wrapper file with Ibudo overrides after the initial `config-file` directive is not sufficient. libghostty can apply nested imports after that wrapper line, so Ibudo-owned overrides must be loaded in a separate post-recursive pass.

Generated files should be marked as generated and not user-editable. Users edit Ibudo TOML or Ghostty config, never generated sandwich artifacts.

## Route Through Completed Work

`terminal.03` should reuse completed foundations:

- Use `ConfigurationBootstrapResult` and `ConfigurationBootstrapper.reload(previousValid:)`.
- Add command-palette routing for `terminal.reload_config` without adding a default keymap binding.
- Preserve `terminal.when_last_pane_exits` behavior from `terminal.02`.
- Use `PaneContentID` keyed runtime handles and do not recreate handles on config reload.
- Keep `TerminalRuntimeBootstrap.prepare` as the request construction point.
- Keep Ghostty imports isolated to `IbudoTerminalRuntime`.
- Keep Activity Events and runtime traces routed through completed diagnostics foundations.
- Keep app shortcut behavior and terminal passthrough decisions for `terminal.04`.

## Exclusions

`terminal.03` must not add:

- settings UI
- config file watchers or hot reload daemon
- keymap editor or shortcut recorder
- terminal copy, paste, selection, interrupt, search, or clear behavior
- terminal metadata signals for cwd, title, progress, or notifications
- SSH terminal config behavior
- process restore, scrollback restore, or command replay
- new pane lifecycle ownership
- Ghostty fork-only APIs unless runtime evidence proves upstream/libghostty-spm cannot apply config safely

## Testing And Evidence

Focused tests should cover:

- Sandwich order is defaults, imported Ghostty, explicit Ibudo TOML overrides, pane overrides, runtime overrides.
- Imported Ghostty font, theme, cursor, and shell integration settings survive when no explicit Ibudo override replaces them.
- Explicit Ibudo TOML font, font size, and shell integration override imported Ghostty config.
- Runtime overrides always win for background opacity, blur, and Ibudo identity environment.
- Missing Ghostty config path produces a warning and keeps terminal launch usable.
- Unreadable Ghostty config reports diagnostics and preserves the previous live config on reload. A Ghostty config with a typo, an unknown key or a missing theme applies its remaining settings and runtime overrides at launch and on reload, and reports a warning.
- Unknown pane profile ID falls back to global config and reports a warning.
- Config reload updates existing handles without changing `PaneContentID`, requested cwd, focus state, or lifecycle state.
- Failed reload keeps the previous rendered config.
- Diagnostics and traces are redacted.
- Ghostty imports remain isolated to `IbudoTerminalRuntime`.

Runtime acceptance should cover:

- App launches with an interactive terminal using the effective config.
- Changing Ghostty font/theme/cursor config and triggering explicit reload updates live terminal surfaces where libghostty supports it.
- A Ghostty config with a bad line reports a warning, and the terminal uses the rest of the config.
- Pane split/focus/close behavior from `terminal.02` remains unchanged after config reload.

Verification command shape:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-03-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO
```

Temporary derived data under `/tmp` should be removed after verification unless preserved intentionally for debugging.

## Exit Criteria Mapping

| Catalog criterion | Design answer |
| --- | --- |
| Config layers apply in documented order. | `TerminalConfigSandwichResolver` emits the ordered defaults, imported Ghostty config, explicit Ibudo TOML overrides, pane overrides, and runtime overrides. |
| Ghostty font, theme, cursor, and shell integration settings are honored where supported. | Imported Ghostty config is validated and applied through libghostty; Ibudo defaults do not silently override it. |
| Ibudo owns window/layout/keymap behavior. | App-required overrides neutralize terminal background effects; pane/window/layout/keymap ownership remains in Ibudo and later key routing work. |
| Config reload reports success or diagnostics. | `TerminalConfigReloadCoordinator` applies explicit reloads, preserves previous config on failure, and records diagnostics, traces, and low-volume Activity Events. |

## Completion Tracker

This design is not completion evidence for `terminal.03` implementation. The task remains incomplete until implementation evidence proves the exit criteria above.
