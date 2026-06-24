# Ibudo Settings Keymaps 05 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Add bounded symbolic `<leader>` shortcut sequences to config, keymap loading, effective shortcut resolution, routing, terminal host policy, and existing shortcut-label surfaces.

**Architecture:** Keep regular one-stroke shortcuts on the existing `Shortcut` path and add a separate symbolic leader-sequence trigger beside it. `config.toml` supplies the physical leader shortcut and timeout, `keymap.jsonc` supplies symbolic leader bindings, `IbudoCommands` resolves and routes active leader sequences, and the app target owns AppKit event/timer integration without changing workspace persistence or restore ownership.

**Tech Stack:** Swift 6, Foundation, AppKit, Swift Testing, XCTest, `IbudoCore`, `IbudoStorage`, `IbudoCommands`, `IbudoAppShell`, XcodeGen, `just`.

**Source Spec:** `docs/specs/2026-06-22-ibudo-settings-keymaps-05-design.md`

---

## Constraints

- Do not commit unless explicitly requested.
- Keep this task inside `settings-keymaps.05: Leader Key Shortcut Sequences`.
- Preserve regular shortcut behavior: one-stroke bindings dispatch immediately when no leader state is active.
- Preserve completed `terminal.04` behavior: terminal and SSH panes receive unclaimed keys, and `ctrl-,` reaches Ghostty when no active leader binding can claim it.
- Preserve native text input, marked text, modal, command-palette, composer, and shortcut-recorder ownership above leader routing.
- Use the existing config/keymap reload fallback: invalid leader config or leader keymap input must preserve the previous valid runtime state.
- Do not rewrite existing user config files. The starter template may include `[keymap]`, but existing user-authored files remain untouched.
- Do not add settings surface changes, keybinding editor UI, shortcut recorder UI, visible shortcut hint UI, base keymap presets, global hotkeys, file watchers, or live reload beyond the existing explicit reload path.
- Do not add arbitrary non-leader key sequences, leader sequences longer than two keys after `<leader>`, modifier chords after `<leader>`, Vim recursive mappings, expression mappings, `<nowait>`, `localleader`, tmux key tables, terminal search UI, Ghostty keybind changes, or QMK-style timer-only capture.
- Do not add new actions for this task. Leader bindings may reference only actions already present in the registry and valid for shortcut routing.
- Do not change workspace.03 persistence or restore ownership: no `session_workspaces`, `selected_workspace_id`, workspace restore planner shape, workspace restart restore, workspace UI, workspace native menus, workspace command-palette rows, or workspace action additions.
- UI verification is user-owned. Agent evidence is tests, traces/log messages, source scans, and focused runtime/AppKit checks; do not claim visual interaction signoff.
- Code should be self-documenting; do not add explanatory comments instead of clear names and structure.
- Run Swift/Xcode/`just` commands with elevated permissions when the executor environment supports explicit escalation.
- Xcode tests must use `-enableCodeCoverage NO`, serial execution, and the shared DerivedData path from `justfile`; `just focused-test` already does this.
- If new source files are added under directory-backed SwiftPM targets, `Package.swift` usually needs no change. If new Xcode test/source files are added to explicit target lists, update `project.yml` and run `just generate`.
- Leave unrelated dirty or untracked files untouched.
- Scope verification is task-local. In a dirty checkout, capture a pre-task path baseline and subtract it; unrelated pre-existing edits are not findings for this plan.

## Repo Reconciliation

- Verified unstaged source spec: `docs/specs/2026-06-22-ibudo-settings-keymaps-05-design.md`.
- Verified task catalog: `docs/specs/2026-06-02-ibudo-task-catalog.md` defines `settings-keymaps.05` as bounded leader-key shortcut sequences depending on `settings-keymaps.01`, `command-system.02`, and `terminal.04`.
- Verified completion tracker: `settings-keymaps.01`, `command-system.02`, and `terminal.04` are complete; `settings-keymaps.05` is not started.
- Verified ADR: `docs/architecture-decisions/25-leader-key-shortcut-sequences.md` selects symbolic `<leader>` bindings, one or two post-leader keys, longest-match routing, timeout cancellation/dispatch, and terminal passthrough preservation.
- Verified adjacent boundary: `workspace.03` is complete and owns workspace-aware session schema, restore planning, reset rows, and restore persistence. This plan must not alter that surface.
- Verified config model: `IbudoStorage/Configuration/IbudoConfig.swift` currently has appearance, Ghostty, terminal, session, storage, and notifications sections, but no `keymap` section.
- Verified config loader: `IbudoConfigLoader` applies known TOML keys through `appliers`, ignores unknown keys, rejects invalid known values with diagnostics, and returns defaults on failure.
- Verified config reload: `ConfigurationBootstrapper.reload(previousValid:)` keeps previous valid config/keymap values when reload diagnostics exist.
- Verified starter templates: `ConfigurationTemplateWriter.configTemplate` currently omits `[keymap]` and never overwrites existing config/keymap files.
- Verified keymap model: `IbudoCore/Keymaps/KeymapContracts.swift` models `IbudoKeymap` as `[KeymapBinding]`, and each `KeymapBinding` currently has `context`, `shortcut: Shortcut`, and `value`.
- Verified keymap parsing: `IbudoKeymapLoader` preserves JSONC binding order, parses `String`/`null`/`[actionID, payload]` values, keeps the later duplicate in the same context, warns on duplicates, and rejects invalid regular shortcuts.
- Verified shortcut model: `Shortcut` canonicalizes regular one-stroke shortcuts and requires modifiers for printable keys. Leader strokes after `<leader>` need a separate parser because unmodified printable post-leader keys are valid.
- Verified effective map: `EffectiveShortcutMap.build(keymap:registry:)` currently validates action IDs/payloads, deprecated aliases, disabled bindings, eligibility, and regular shortcut conflicts across `ShortcutContextGraph.dayOne`.
- Verified routing: `ShortcutRouter` is currently stateless and prioritizes shortcut recorder, modal, command palette, composer, marked text, native text input, regular bindings, terminal passthrough, and AppKit passthrough.
- Verified host policy: `HostShortcutPolicy` maps route decisions to host ownership and currently leaves `ctrl-,` as terminal input when the router returns terminal passthrough.
- Verified terminal key-equivalent query: `CommandRoutingLaunchBootstrap.shouldDeferTerminalKeyEquivalentToHost(event:runtime:routeContext:)` currently calls the router and host policy. Leader support needs a non-mutating preview path here.
- Verified command dispatch seam: `CommandRoutingLaunchBootstrap.dispatchShortcutEvent(...)` is the app-owned shortcut dispatch path that can own leader-state mutation, timer scheduling, dispatch tracing, confirmation, and keyboard-menu fallback suppression.
- Verified menu/display helpers: `IbudoApp.menuShortcutSuffix`, `nativeMenuShortcutDescriptor`, and `displayLabel(for:)` currently accept regular `Shortcut` values only.
- Verified command-palette labels: `RuntimeLaunchBootstrap.shortcutLabels(from:)` currently builds `[ActionID: String]` from regular effective bindings using normalized shortcut strings.
- Verified tests: SwiftPM targets cover configuration, effective shortcut maps, router, host shortcut policy, root search, and modifier hints. In `project.yml`, `CommandPaletteControllerTests` remains in `IbudoUnitTests`; command-routing route, keyboard, runtime, and `RuntimeLaunchBootstrapTests+CommandPalette` coverage is in `IbudoComponentTests`; ViewMenu and `NativeShortcutBridgeTests` coverage is in `IbudoIntegrationTests`. `IbudoUnitTests` explicitly excludes `CommandRoutingLaunchBootstrapTests*`, `CommandRoutingLaunchBootstrapRouteTests.swift`, `NativeShortcutBridgeTests.swift`, and `RuntimeLaunchBootstrapTests*`.
- Verified command recipes: `justfile` defines `swiftpm-test`, `focused-test`, `unit-test`, `component-test`, `build-for-testing`, and Xcode recipes with shared DerivedData and `-enableCodeCoverage NO`.

## File And Ownership Map

- Modify: `IbudoCore/Keymaps/KeymapContracts.swift`
  Owns neutral keymap trigger contracts for regular shortcuts and leader sequences.
- Modify: `IbudoStorage/Configuration/IbudoConfig.swift`
  Owns leader shortcut and timeout defaults in a new `keymap` config section.
- Modify: `IbudoStorage/Configuration/IbudoConfigLoader.swift`
  Owns TOML parsing/validation for `keymap.leader` and `keymap.leader_timeout_ms`.
- Modify: `IbudoStorage/Configuration/ConfigurationTemplateWriter.swift`
  Owns starter `[keymap]` template rendering without overwriting existing user files.
- Modify: `IbudoStorage/Configuration/IbudoKeymap.swift`
  Owns default keymap compatibility if the `IbudoKeymap` initializer or binding shape changes.
- Modify: `IbudoStorage/Configuration/IbudoKeymapLoader.swift`
  Owns symbolic `<leader>` binding parsing, validation, ordering, duplicate warnings, and diagnostics.
- Modify: `IbudoCommands/ShortcutResolution.swift`
  Owns effective regular and leader binding resolution, action validation, conflict diagnostics, and primary binding lookup.
- Modify: `IbudoCommands/ShortcutRouter.swift`
  Owns pure leader route decisions, pending-state contract, timeout behavior, and cancellation semantics.
- Modify: `IbudoCommands/HostShortcutPolicy.swift`
  Owns host ownership mapping for any new leader-consumed route decisions while preserving terminal passthrough.
- Modify or create: `IbudoCommands/ShortcutDisplayLabel.swift`
  Preferred home for sequence-aware display labels if keeping label construction outside `IbudoApp` reduces duplication. Adapt to existing conventions if a better existing file emerges.
- Modify: `IbudoCommands/RootSearch/ActionRootSearchSource.swift`
  Owns command-palette shortcut-label input only if the current `[ActionID: String]` shape cannot represent leader labels cleanly.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/KeymapContractSwiftPMTests.swift`
  Proves keymap trigger contracts and regular shortcut compatibility.
- Test: `SwiftPMTests/IbudoConfigurationSwiftPMTests/IbudoConfigLoaderSwiftPMTests.swift`
  Proves leader config defaults, valid overrides, invalid values, diagnostics, and unchanged files.
- Test: `SwiftPMTests/IbudoConfigurationSwiftPMTests/ConfigurationTemplateWriterSwiftPMTests.swift`
  Proves starter config includes `[keymap]` and still loads as defaults.
- Test: `SwiftPMTests/IbudoConfigurationSwiftPMTests/IbudoKeymapLoaderSwiftPMTests.swift`
  Proves mixed regular/leader JSONC parsing and invalid leader syntax.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/EffectiveShortcutMapSwiftPMTests.swift`
  Proves leader action validation, conflicts, conflict deactivation, prefix overlap, disabled bindings, and primary lookup.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ShortcutRouterSwiftPMTests.swift`
  Proves pure leader state, longest-match routing, timeout, cancellation, native input, and terminal-focus decisions.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/HostShortcutPolicySwiftPMTests.swift`
  Proves host ownership for leader-consumed decisions, `ctrl-,` passthrough when unclaimed, and `.sshPane` terminal-like ownership.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionRootSearchSourceSwiftPMTests.swift`
  Proves command rows can receive symbolic leader shortcut labels.
- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
  Owns app integration for mutable leader routing, timer scheduling, non-mutating terminal query preview, dispatch tracing, confirmation preservation, and cancellation hooks.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Owns command-palette shortcut-label generation from sequence-aware effective bindings.
- Modify: `Ibudo/IbudoApp.swift`
  Owns menu suffix labels, regular-only native descriptors, and app display-label adapters.
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift` through `IbudoComponentTests`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+Activity.swift` through `IbudoComponentTests`
  Proves actual keydown leader dispatch, timer dispatch, cancellation, and confirmation/dedup preservation.
- Test: `IbudoTests/CommandRoutingLaunchBootstrapRouteTests.swift` through `IbudoComponentTests`
  Proves terminal key-equivalent query uses a non-mutating preview and preserves terminal and SSH terminal-like passthrough.
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+ViewMenu.swift` through `IbudoIntegrationTests`
  Proves menu suffixes can show leader labels and native menu descriptors ignore leader sequences.
- Test: `IbudoTests/RuntimeLaunchBootstrapTests+CommandPalette.swift` through `IbudoComponentTests`
  Proves the real runtime command-palette row path shows symbolic leader-only labels.
- Test: `IbudoTests/NativeShortcutBridgeTests.swift` through `IbudoIntegrationTests`
  Proves native key-equivalent bridge behavior remains routed through the app shortcut path.
- Test: `IbudoTests/CommandPaletteControllerTests.swift` through `IbudoUnitTests`
  Proves command-palette controller selection/dispatch behavior remains compatible with row labels.
- Generated/config: `project.yml`
  Modify only if new Xcode files are created or target membership changes.
- Discovery: `IbudoAppShell/**`, `SwiftPMTests/IbudoCommandsSwiftPMTests/ModifierHintStateSwiftPMTests.swift`
  Confirm whether any existing hint surface needs label input changed; do not add visible hint UI.
- Discovery-only/test: `IbudoTests/CommandPaletteOverlayTests.swift`
  Confirm the overlay render model displays supplied shortcut labels. No edits are expected for `settings-keymaps.05` because label production is owned by `ActionRootSearchSource` and `RuntimeLaunchBootstrap`; if this file must change, first add it to ownership, both allowed path regexes, and focused evidence.

## Contract Shapes

The config shape is contractual:

```toml
[keymap]
leader = "ctrl-,"
leader_timeout_ms = 500
```

The keymap JSONC shape is contractual:

```jsonc
[
  {
    "context": "Workspace",
    "bindings": {
      "cmd-p": "command_palette.open",
      "<leader> c": "workspace_tab.create",
      "<leader> w": ["workspace_tab.close", { "workspace_tab_id": "tab-1" }],
      "<leader> w c": "pane.close"
    }
  }
]
```

Example bindings must pass both action ID and payload validation through `ActionRegistry`. The `<leader> w` example keeps the source-spec `workspace_tab.close` action ID and uses the required `[actionID, payload]` form because `ActionRegistry` requires a string `workspace_tab_id` payload. Tests must prove both string action values and `[actionID, payload]` array values are validated.

The core trigger concepts are contractual. Preferred names; adapt to local naming if needed:

```text
KeymapBindingTrigger
  regular(Shortcut)
  leader(LeaderSequence)

LeaderSequence
  strokes: [LeaderKeyStroke]

LeaderKeyStroke
  normalized key token
```

Effective-map concepts are contractual. Preferred names; adapt to local naming if needed:

```text
ResolvedShortcut
  context
  shortcut
  actionID
  payload

ResolvedLeaderBinding
  context
  sequence
  actionID
  payload
```

Leader route behavior is contractual:

```text
leader key with active leader bindings -> consume and enter pending state
unambiguous complete sequence -> dispatch immediately
complete sequence that is also a prefix -> wait for next stroke or timeout
prefix without complete match -> wait for next stroke or timeout
timeout with complete match -> dispatch
timeout without complete match -> cancel
escape while pending -> cancel and consume
non-matching next key while pending -> cancel and consume
terminal query preview -> never mutate pending state and never dispatch
```

Any route-decision/API names introduced to represent consumed leader state, timeout scheduling, or preview decisions are adaptable, but the observable behavior above is not.

## Task 1: Add Leader Config Defaults And Validation

**Goal:** `IbudoConfig` exposes leader shortcut and timeout defaults, validates user TOML, and renders starter config templates without rewriting existing files.

**Files / Ownership:**

- Modify: `IbudoStorage/Configuration/IbudoConfig.swift`
- Modify: `IbudoStorage/Configuration/IbudoConfigLoader.swift`
- Modify: `IbudoStorage/Configuration/ConfigurationTemplateWriter.swift`
- Test: `SwiftPMTests/IbudoConfigurationSwiftPMTests/IbudoConfigLoaderSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoConfigurationSwiftPMTests/ConfigurationTemplateWriterSwiftPMTests.swift`

**Contract Delta:**

- Add `IbudoConfig.Keymap` or equivalent with:
  - `leader = Shortcut("ctrl-,")` or an equivalent validated regular shortcut value.
  - `leaderTimeoutMilliseconds = 500`.
- Parse `keymap.leader` with the same regular one-stroke shortcut syntax and validation as existing regular keymap shortcuts.
- Parse `keymap.leader_timeout_ms` as an integer in `1...5000`.
- Missing `[keymap]`, missing `leader`, and missing `leader_timeout_ms` use defaults.
- Unknown TOML keys remain ignored.
- Invalid known leader config values reject the config load with an error diagnostic and preserve the file unchanged.
- `ConfigurationBootstrapper.reload(previousValid:)` keeps the previous valid config on invalid leader reload through the existing fallback behavior.
- Starter config includes `[keymap]` with the contractual defaults.
- Existing user-authored config files are not rewritten.

**Required Evidence:**

- Red first:

```sh
swift test --filter IbudoConfigurationSwiftPMTests
```

- Expected red evidence: new tests fail because the config model and template do not expose `[keymap]`.
- Green after implementation:

```sh
swift test --filter IbudoConfigurationSwiftPMTests
```

**Implementation Guidance:**

- Reuse or extract the regular shortcut validation already present in `IbudoKeymapLoader`; do not keep two divergent validators if a small shared helper is cleaner.
- Keep `IbudoConfig.defaults` equal to loading `ConfigurationTemplateWriter.configTemplate`.
- Preserve `ConfigurationSourcePresence` behavior for known leader keys.

**Allowed Freedom:**

- The stored leader value may be `Shortcut`, a small validated wrapper, or a normalized string if callers cannot depend on `IbudoCore` differently than they do today.

**Do Not Change:**

- Do not add live reload watchers, settings UI, or a migration that edits existing config files.
- Do not change terminal, appearance, session, storage, or notification config semantics.

**Replan If:**

- The shared shortcut validator cannot live in `IbudoStorage` without creating a dependency cycle; then add a neutral parser in `IbudoCore`.

## Task 2: Parse Symbolic Leader Bindings Beside Regular Shortcuts

**Goal:** JSONC keymap loading accepts regular shortcuts and symbolic leader bindings in the same `bindings` object while preserving ordering, duplicate behavior, and existing binding values.

**Files / Ownership:**

- Modify: `IbudoCore/Keymaps/KeymapContracts.swift`
- Modify: `IbudoStorage/Configuration/IbudoKeymap.swift`
- Modify: `IbudoStorage/Configuration/IbudoKeymapLoader.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/KeymapContractSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoConfigurationSwiftPMTests/IbudoKeymapLoaderSwiftPMTests.swift`

**Contract Delta:**

- Add a binding trigger model that can represent regular `Shortcut` triggers and symbolic `LeaderSequence` triggers.
- Preserve existing regular shortcut behavior and compatibility for callers that only consume regular bindings.
- Parse leader binding keys only when the first token is exactly `<leader>` after normal whitespace trimming.
- Accept one or two post-leader tokens.
- Reject zero post-leader tokens.
- Reject more than two post-leader tokens.
- Reject `<leader>` unless it is the first token.
- Reject arbitrary non-leader sequences.
- Reject modifier tokens after `<leader>`, including `cmd-c`, `ctrl-x`, `shift-a`, and aliases such as `command-c`.
- Reject `escape` after `<leader>` because Escape cancels pending leader state.
- Accept supported printable keys and supported non-Escape control key names after `<leader>`, normalized through `ShortcutKeyName.canonicalKey`.
- Preserve binding values: action string, `null`, and `[actionID, payload]`.
- Preserve mixed object order across regular and leader bindings so later duplicate keys win.
- Same-context duplicate leader sequences keep the later binding and emit the existing warning style.
- Same-context regular duplicates keep existing behavior.
- Same-context regular and leader bindings are distinct unless Task 3 identifies an effective conflict with the configured leader shortcut.

**Required Evidence:**

- Red first:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoConfigurationSwiftPMTests
```

- Expected red evidence: leader trigger and parser tests fail because `KeymapBinding` only stores regular `Shortcut`.
- Green after implementation:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoConfigurationSwiftPMTests
```

**Implementation Guidance:**

- Keep `Shortcut` focused on one-stroke shortcuts. Do not turn `Shortcut` into a general sequence type.
- Prefer a computed regular-binding accessor for existing consumers rather than making every caller manually switch over leader triggers.
- Keep diagnostic `location` equal to the raw binding key so users can find invalid leader entries.

**Allowed Freedom:**

- The internal storage may be `KeymapBinding.trigger` or separate `regularBindings` and `leaderBindings` collections on `IbudoKeymap`, as long as loaders preserve source order for duplicate resolution and consumers do not reinterpret raw strings.

**Do Not Change:**

- Do not add default leader bindings to `IbudoKeymap.defaults` unless the source spec is changed to require defaults.
- Do not add keybinding editor data structures or UI-only metadata.

**Replan If:**

- Existing consumers depend on `KeymapBinding.shortcut` too widely for a direct field replacement; then keep `KeymapBinding` source-compatible and add leader bindings as an additional typed collection on `IbudoKeymap`.

## Task 3: Resolve Leader Bindings In The Effective Map

**Goal:** Effective keymap resolution validates leader bindings beside regular shortcuts, detects conflicts across overlapping contexts, allows prefix overlap, and exposes sequence-aware primary bindings.

**Files / Ownership:**

- Modify: `IbudoCommands/ShortcutResolution.swift`
- Modify: `IbudoCommands/ShortcutContextGraph.swift` only if the existing overlap graph needs a public helper; prefer no behavior change.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/EffectiveShortcutMapSwiftPMTests.swift`

**Contract Delta:**

- `EffectiveShortcutMap.build(...)` or an equivalent builder receives neutral leader settings, such as `Shortcut` plus timeout or an `IbudoCore` value type. `IbudoCommands` must not import `IbudoStorage` or accept `IbudoConfig`; app/bootstrap code translates storage config into the neutral input.
- Regular resolved shortcuts continue to validate and conflict exactly as before.
- Leader bindings validate action IDs, deprecated aliases, payloads, disabled bindings, and shortcut-routing eligibility with the same rules as regular shortcuts.
- Disabled leader bindings do not dispatch, start pending leader state, or claim terminal input.
- Disabled leader bindings preserve the existing null-binding override behavior: a narrower `.terminalPane` or `.sshPane` disabled leader entry blocks broader workspace-level leader fallback and lets the key continue to terminal passthrough when terminal-like focus is active.
- Deprecated aliases on leader bindings emit diagnostics and resolve to canonical action IDs.
- Invalid leader action IDs or payloads emit diagnostics and do not become active.
- Exact same leader sequence in non-overlapping contexts is valid.
- Exact same leader sequence across overlapping contexts is a conflict, and conflicting leader bindings do not become active.
- Prefix overlap is valid and does not emit a conflict.
- A regular binding for the configured leader shortcut conflicts with any active leader binding in an overlapping context, because it would make one path unreachable.
- Regular-vs-configured-leader conflicts remove both conflicting sides from active routing and sequence-aware primary-label lookup after emitting diagnostics.
- Existing regular shortcut conflicts remain unchanged.
- Expose leader bindings for route lookup by active context chain.
- Expose sequence-aware primary lookup for action IDs and action requests so labels can prefer a regular shortcut when present and otherwise use a leader sequence.

**Required Evidence:**

- Red first:

```sh
swift test --filter IbudoCommandsSwiftPMTests.EffectiveShortcutMapSwiftPMTests
```

- Expected red evidence: leader effective-map tests fail because no leader binding output, neutral configured-leader input, leader conflict diagnostics, or conflict deactivation exists.
- Green after implementation:

```sh
swift test --filter IbudoCommandsSwiftPMTests.EffectiveShortcutMapSwiftPMTests
```

- Expected green evidence includes disabled leader coverage: `.terminalPane` and `.sshPane` disabled leader bindings block broader workspace-level leader fallback without dispatching.
- Expected green conflict evidence includes regular-vs-configured-leader overlap: diagnostics are emitted, the regular shortcut does not dispatch, the leader sequence does not route, and sequence-aware primary lookup returns no shortcut label for either conflicted action until the conflict is removed.

**Implementation Guidance:**

- Reuse `ShortcutContextGraph.dayOne` for context overlap; do not invent a separate leader context graph.
- Keep module boundaries intact: `IbudoStorage` may depend on keymap/config contracts, but `IbudoCommands` stays independent of storage-owned config models.
- Keep diagnostics structured enough for `CommandRoutingLaunchBootstrap.recordShortcutDiagnostics` to include diagnostic codes for:
  - invalid leader action ID
  - invalid leader payload
  - deprecated leader alias
  - exact leader conflict
  - regular shortcut conflict with configured leader key
- Keep prefix detection separate from conflict detection so `<leader> w` and `<leader> w c` can coexist.

**Allowed Freedom:**

- Diagnostic enum names may change if that reduces duplication, but existing regular diagnostic tests must keep passing.
- Primary lookup order may prefer regular bindings over leader bindings for native/menu compatibility, as long as leader-only actions get leader labels.

**Do Not Change:**

- Do not make `diagnostics.reset_session_restore` routeable through leader bindings.
- Do not change `ActionRegistry`, action descriptors, or action availability except to reuse existing validation.

**Replan If:**

- Payload-specific primary lookup cannot be represented with the current map API without ambiguity; then add a sequence-aware binding descriptor rather than collapsing everything to `[ActionID: String]`.

## Task 4: Add Pure Leader Routing State

**Goal:** The command-routing layer can start, advance, dispatch, timeout, and cancel pending leader sequences without involving views or terminal runtime.

**Files / Ownership:**

- Modify: `IbudoCommands/ShortcutRouter.swift`
- Modify: `IbudoCommands/HostShortcutPolicy.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ShortcutRouterSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/HostShortcutPolicySwiftPMTests.swift`

**Contract Delta:**

- Leader activation happens only after shortcut recorder, modal, command palette, composer, marked text, and native text input ownership checks.
- Shortcut-recorder ownership wins before leader activation, including when the configured leader shortcut is pressed.
- Pressing the configured leader shortcut enters pending leader state only when `routeContext.activeContexts` contains at least one active leader binding.
- Routing uses the configured leader shortcut, not a hard-coded default. Tests must include a non-default leader shortcut and prove the old default `ctrl-,` is not special after config changes.
- A terminal-focused context chain with an active workspace-level leader binding still consumes the configured leader shortcut before terminal passthrough.
- `.sshPane` is terminal-like for leader routing: it can own SSH-specific leader bindings, inherits terminal-like passthrough behavior, and must not replay canceled pending leader keys to the host.
- If no active leader binding exists in `routeContext.activeContexts`, the leader shortcut follows existing routing. With terminal or SSH focus, `ctrl-,` remains terminal passthrough.
- Entering pending leader state consumes the leader key.
- Native text input and marked text do not start or advance pending leader state.
- Pending state records active contexts and entered leader strokes.
- An unambiguous complete sequence dispatches immediately.
- A complete sequence that is also a prefix waits for another key or timeout.
- A prefix with no complete match waits for another key or timeout.
- A non-matching next key cancels and consumes the pending sequence.
- Timeout dispatches the pending sequence only when it is a complete match.
- Timeout cancels when no complete match exists.
- Escape cancels pending leader state and is consumed.
- Focus change, modal activation, command palette activation, native text input takeover, first-responder marked text, active context change, app deactivation, and key-window change cancel pending leader state.
- Regular shortcut behavior remains stateless and immediate when no leader state is active.
- Host policy maps consumed leader decisions to app consumption and does not convert them into terminal input.

**Required Evidence:**

- Red first:

```sh
swift test --filter IbudoCommandsSwiftPMTests.ShortcutRouterSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.HostShortcutPolicySwiftPMTests
```

- Expected red evidence: tests for pending leader state, timeout, and cancellation fail because `ShortcutRouter` is stateless.
- Green after implementation:

```sh
swift test --filter IbudoCommandsSwiftPMTests.ShortcutRouterSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.HostShortcutPolicySwiftPMTests
```

- Expected green evidence includes shortcut-recorder precedence, terminal-focused workspace-level leader binding coverage, and `.sshPane` coverage: unclaimed `ctrl-,` reaches the terminal host, active SSH leader bindings are consumed by Ibudo, disabled terminal/SSH leader bindings block broader fallback, and canceled SSH leader sequences are not replayed.
- Expected configured-leader evidence: pure-router and host-policy tests configure a non-default leader such as `ctrl-.`, prove that configured leader starts pending leader state when active bindings exist, and prove `ctrl-,` no longer starts leader state or receives leader-specific host ownership when it is not configured.

**Implementation Guidance:**

- Keep the pure state machine deterministic and testable without AppKit timers.
- Prefer explicit route effects such as "consume", "dispatch", "schedule timeout", and "cancel timeout" over hidden side effects.
- Make terminal key-equivalent preview possible without mutating pending state; Task 5 wires it into AppKit.
- Treat post-leader printable keys as leader strokes even when `ShortcutKeyEvent.isTextInput` is true, unless native text input or marked text owns the event.

**Allowed Freedom:**

- `ShortcutRouter` may remain value-typed with a separate mutable `LeaderRoutingSession`, or it may gain a small mutable session wrapper owned by app runtime.
- Timeout may be represented as an explicit route effect or as a separate `timeout(now:)` entrypoint.

**Do Not Change:**

- Do not route pending leader keys through terminal replay after cancel or timeout.
- Do not add visible leader-mode UI or hint overlays.

**Replan If:**

- App-side cancellation signals cannot be represented by the pure router API; add a small cancellation API before touching AppKit integration.

## Task 5: Wire Leader Routing Into App Dispatch And Terminal Queries

**Goal:** Actual shortcut dispatch mutates leader state and schedules timeouts, while terminal key-equivalent queries preview ownership without dispatching or mutating state.

**Files / Ownership:**

- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Modify: `Ibudo/NativeShortcutBridge.swift` only if the existing handler cannot call the new preview/actual split cleanly; prefer no behavior change.
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift` through `IbudoComponentTests`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapRouteTests.swift` through `IbudoComponentTests`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+Activity.swift` through `IbudoComponentTests`
- Test support: `IbudoTests/CommandRoutingLaunchBootstrapTests+Support.swift`

**Contract Delta:**

- `CommandRoutingRuntime` owns the mutable leader routing session or injected state holder.
- Local keydown and native key-equivalent dispatch paths use the mutating route path.
- Terminal key-equivalent query uses the non-mutating preview route path.
- App dispatch and terminal key-equivalent query use the configured leader shortcut from runtime config/effective map, not a default literal.
- Terminal key-equivalent query never dispatches, starts, advances, times out, or cancels pending leader state.
- Entering pending leader state schedules exactly one timeout using the configured `leader_timeout_ms`.
- Advancing a prefix refreshes the timeout.
- Dispatch, cancel, focus/context takeover, and timeout clear the scheduled timeout.
- Timeout dispatch uses the same `dispatchUserActionWithConfirmation(...)` path as regular shortcuts, preserving confirmation prompts, action tracing, activity recording, post-dispatch observers, and keyboard-menu fallback suppression where applicable.
- Immediate leader dispatch and timeout-dispatched leader actions record the normal `action.dispatch` trace with `action.source=shortcut`; any activity event created from the result keeps the trace ID/span ID linkage used by regular shortcut dispatch.
- Native key-equivalent and menu fallback paths treat consumed non-dispatch leader decisions as handled: entering pending, advancing a prefix, Escape cancel, and non-matching cancel return handled and suppress menu fallback.
- `ctrl-,` with terminal focus and no active leader binding in `routeContext.activeContexts` returns terminal passthrough.
- `ctrl-,` with terminal focus and an active workspace-level or terminal-level leader binding is consumed by Ibudo leader routing.
- `ctrl-,` with SSH focus and an active `.sshPane` leader binding is consumed by Ibudo leader routing.
- With a non-default leader configured, the non-default leader owns active leader routing and `ctrl-,` follows ordinary routing, including terminal passthrough when unclaimed.
- Canceled leader and SSH leader sequences are not replayed into Ghostty.
- Before processing a pending leader follow-up key, app dispatch compares the current route context with the pending leader context and cancels if focus or active context changed.
- Modal activation, command-palette activation, native text input takeover, first-responder marked text, and composer focus takeover cancel pending leader state before they can be interpreted as leader strokes.
- App deactivation and key-window changes cancel pending leader state through explicit app/window lifecycle hooks owned by `CommandRoutingLaunchBootstrap`.
- Every non-key cancellation source invalidates the current timeout token; a stale timeout callback after focus, context, app, or key-window cancellation is a no-op and must not dispatch.

**Required Evidence:**

- Red first:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
```

- Expected red evidence: new app integration tests fail because runtime dispatch has no leader state or timer.
- Expected red lifecycle evidence: non-key cancellation tests fail because pending leader state is only key-event-driven.
- Expected red trace evidence: leader-dispatched actions, including timeout dispatch if synthetic, do not yet prove the regular `action.dispatch` trace and activity linkage.
- Green after implementation:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
```

- Expected app cancellation evidence: focused tests prove pending leader state cancels on focus change, active context change, modal activation, command-palette activation, native text input takeover, first-responder marked text, composer focus takeover, app deactivation, and key-window change.
- Expected timeout-safety evidence: after each non-key cancellation source, advancing the injected scheduler or firing a captured stale timeout does not dispatch, does not record `action.dispatch`, and leaves no pending timeout.
- Expected dispatch tracing evidence: immediate leader dispatch and timeout-dispatched leader actions both record an `action.dispatch` span with `action.source=shortcut`, the dispatched action ID, result attributes, and any activity event trace ID/span ID linked to that span.
- Expected synthetic timeout dispatch evidence: timeout dispatch reaches `dispatchUserActionWithConfirmation(...)` without requiring an `NSEvent` identity and without bypassing confirmation, action observation suppression, post-dispatch observers, activity append, or keyboard-menu fallback suppression.
- Expected configured-leader dispatch evidence: focused app-dispatch tests configure a non-default leader such as `ctrl-.`, prove it enters pending state and dispatches an active leader binding, and prove `ctrl-,` does not start, advance, or dispatch leader state when it is not configured.
- Focused terminal query proof after green:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapRouteTests
```

- Expected terminal query route evidence: route tests prove `ctrl-,` passthrough when no active leader binding in `routeContext.activeContexts` can claim it, terminal-focused workspace-level leader bindings defer to Ibudo, `.sshPane` leader bindings defer to Ibudo, canceled SSH leader sequences are not replayed, and terminal key-equivalent preview does not mutate leader state or dispatch actions.
- Expected configured-leader terminal-query evidence: route tests configure a non-default leader, prove terminal and SSH previews defer to Ibudo for that configured key when active leader bindings exist, and prove `ctrl-,` is not treated as a leader key after the config change.
- Expected native key-equivalent fallback evidence: entering pending, advancing a prefix, Escape cancel, and non-matching cancel through native key-equivalent dispatch all return handled and suppress menu fallback without dispatching an action.

**Implementation Guidance:**

- Use an injectable scheduler/clock in tests. Do not rely on wall-clock sleeps.
- Keep the actual timeout callback on the main actor when it can dispatch UI/app actions.
- Treat focus, context, modal, palette, composer, native-input, marked-text, app-deactivation, and key-window cancellation as explicit signals, not as side effects of the next key event.
- Centralize timeout-token invalidation so every dispatch, cancel, and context takeover path clears or supersedes the scheduled callback.
- Keep the existing dispatch deduplicator for physical key events; synthetic timeout dispatch should be covered separately so it does not require an `NSEvent` identity.
- If a native key-equivalent preview says the host should defer to Ibudo, the eventual actual dispatch path must still own the mutation and dispatch.

**Allowed Freedom:**

- The scheduler can be a lightweight closure pair if a formal scheduler abstraction would be excessive.
- Cancellation hooks may be centralized in `CommandRoutingLaunchBootstrap` if existing app lifecycle code has no better owner.

**Do Not Change:**

- Do not change terminal runtime, Ghostty integration, terminal config, terminal search, or host clipboard behavior.
- Do not add workspace persistence, workspace restore, or workspace action handling.

**Replan If:**

- AppKit event delivery makes timeout dispatch race with native key-equivalent fallback; then add explicit tests around the observed ordering before changing dispatch suppression.
- Non-key cancellation requires files outside `CommandRoutingLaunchBootstrap.swift`, `NativeShortcutBridge.swift`, or existing command-routing test/support files; update ownership, both allowed path regexes, and focused evidence before adding those files.

## Task 6: Add Sequence-Aware Labels Without Faking Native Key Equivalents

**Goal:** Existing shortcut label surfaces can show symbolic leader sequences, while native menu key-equivalent descriptors stay regular-shortcut only.

**Files / Ownership:**

- Modify or create: `IbudoCommands/ShortcutDisplayLabel.swift`
- Modify: `IbudoCommands/RootSearch/ActionRootSearchSource.swift` only if label input shape changes.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionRootSearchSourceSwiftPMTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests+CommandPalette.swift` through `IbudoComponentTests`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+ViewMenu.swift` through `IbudoIntegrationTests`
- Discovery/test: `SwiftPMTests/IbudoCommandsSwiftPMTests/ModifierHintStateSwiftPMTests.swift`
- Discovery-only/test: `IbudoTests/CommandPaletteOverlayTests.swift`

**Contract Delta:**

- Regular shortcuts keep current display labels.
- Leader bindings display symbolic labels such as `<leader> c` and `<leader> w c`.
- Leader labels stay distinguishable from the expanded configured leader shortcut plus the post-leader key.
- Command palette rows use sequence-aware effective binding labels.
- Menu suffix helpers can return leader labels.
- Native menu key-equivalent descriptors are produced only from regular one-stroke shortcuts.
- Leader sequences are not converted into fake native descriptors.
- Existing hint surfaces that already render shortcut labels use the same sequence-aware label source where applicable.
- No new visible hint UI is added.
- `IbudoTests/CommandPaletteOverlayTests.swift` remains discovery-only unless implementation evidence shows the overlay render model itself needs to change; the final allowed path regex intentionally rejects edits to that file.

**Required Evidence:**

- Red first:

```sh
swift test --filter IbudoCommandsSwiftPMTests.ActionRootSearchSourceSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testCommandPaletteRowsUseLeaderOnlySymbolicShortcutLabel
just focused-test IbudoIntegrationTests IbudoIntegrationTests/CommandRoutingLaunchBootstrapTests/testMenuShortcutSuffixUsesLeaderOnlySymbolicShortcutLabel
just focused-test IbudoIntegrationTests IbudoIntegrationTests/CommandRoutingLaunchBootstrapTests/testNativeMenuShortcutDescriptorReturnsNilForLeaderOnlyBinding
```

- Expected red evidence: root-search and runtime command-palette row-path tests fail because leader-only bindings produce no label or a raw/expanded regular shortcut instead of a symbolic label such as `<leader> c`; ViewMenu tests under `IbudoIntegrationTests` fail until leader-only menu suffixes display symbolic labels and native descriptors return `nil` for leader-only bindings.
- Green after implementation:

```sh
swift test --filter IbudoCommandsSwiftPMTests.ActionRootSearchSourceSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testCommandPaletteRowsUseLeaderOnlySymbolicShortcutLabel
just focused-test IbudoIntegrationTests IbudoIntegrationTests/CommandRoutingLaunchBootstrapTests
```

**Implementation Guidance:**

- Avoid duplicating label formatting across `IbudoApp` and `RuntimeLaunchBootstrap`.
- Keep command-palette label storage simple, but do not lose payload-specific lookup if Task 3 added it.
- Keep `IbudoApp.nativeMenuShortcutDescriptor(for:shortcutMap:)` returning `nil` when an action is only leader-bound.

**Allowed Freedom:**

- It is acceptable for regular and leader labels to share one `ShortcutBindingLabel` value object, or for display helpers to return `String` if no stronger type is needed.

**Do Not Change:**

- Do not add keybinding editor labels, shortcut-recorder labels, or modifier-hold hint overlays beyond existing surfaces.
- Do not change menu titles or command-palette row filtering.

**Replan If:**

- A visible hint surface is discovered that cannot consume sequence labels without adding UI state; keep it out of this plan and document the exact blocker before proceeding.

## Task 7: Diagnostics, Reload Preservation, And Scope Proof

**Goal:** Leader diagnostics are observable through existing bootstrap/reload paths, invalid reloads preserve previous valid state, and final source scans prove the implementation did not drift into workspace.03 or excluded UI/workflow scope.

**Files / Ownership:**

- Modify: `Ibudo/CommandRoutingLaunchBootstrap.swift`
- Test: `SwiftPMTests/IbudoConfigurationSwiftPMTests/ConfigurationBootstrapperSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/EffectiveShortcutMapSwiftPMTests.swift`
- Test: `IbudoTests/CommandRoutingLaunchBootstrapTests+Runtime.swift` through `IbudoComponentTests`
- Generated/config: `project.yml` only if earlier tasks added Xcode files.

**Contract Delta:**

- Config diagnostics cover invalid leader shortcut and invalid leader timeout.
- Keymap diagnostics cover only syntax-level leader failures: invalid leader binding syntax, too-short/too-long sequence, unsupported token, and modifier token after `<leader>`.
- Effective-map diagnostics cover invalid leader action IDs, invalid leader payloads, exact leader conflicts across overlapping contexts, and regular shortcut conflict with the configured leader key.
- Bootstrap lifecycle logging records leader shortcut diagnostics through the existing command routing diagnostic channel.
- Explicit reload with invalid leader config or keymap preserves the previous valid config/keymap and active runtime state.
- Final diff/source scans prove no added workspace.03/storage-restore/session schema/restore implementation and no excluded UI/workflow additions.

**Required Evidence:**

- Red first:

```sh
swift test --filter IbudoConfigurationSwiftPMTests.ConfigurationBootstrapperSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.EffectiveShortcutMapSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
```

- Expected red evidence: new diagnostics/reload preservation tests fail before leader diagnostics and state preservation are wired.
- Green after implementation:

```sh
swift test --filter IbudoConfigurationSwiftPMTests.ConfigurationBootstrapperSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests.EffectiveShortcutMapSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
```

- Scope scans before completion:

```sh
# Optional in a dirty checkout, captured once before implementation:
# { git diff --name-only HEAD; git ls-files --others --exclude-standard; } | sort -u > /tmp/settings-keymaps-05-baseline-paths.txt
baseline_paths_file="${SETTINGS_KEYMAPS_05_BASELINE_PATHS:-}"
current_paths="$( { git diff --name-only HEAD; git ls-files --others --exclude-standard; } | sort -u )"
if [ -n "$baseline_paths_file" ] && [ -f "$baseline_paths_file" ]; then
  task_changed_paths="$(printf '%s\n' "$current_paths" | grep -vxFf "$baseline_paths_file" || true)"
else
  task_changed_paths="$current_paths"
fi

if [ -n "$task_changed_paths" ]; then
  if ! git diff HEAD --check -- $task_changed_paths; then exit 1; fi
fi

allowed_path_regex='^(docs/plans/2026-06-22-ibudo-settings-keymaps-05\.md|docs/specs/2026-06-22-ibudo-settings-keymaps-05-design\.md|IbudoCore/Keymaps/KeymapContracts\.swift|IbudoStorage/Configuration/(IbudoConfig|IbudoConfigLoader|ConfigurationTemplateWriter|IbudoKeymap|IbudoKeymapLoader)\.swift|IbudoCommands/(ShortcutResolution|ShortcutContextGraph|ShortcutRouter|HostShortcutPolicy|ShortcutDisplayLabel)\.swift|IbudoCommands/RootSearch/ActionRootSearchSource\.swift|IbudoAppShell/Commands/AppShellRouteContextProvider\.swift|Ibudo/(CommandRoutingLaunchBootstrap|NativeShortcutBridge|RuntimeLaunchBootstrap|IbudoApp)\.swift|SwiftPMTests/Ibudo(Core|Configuration|Commands)SwiftPMTests/[^/]+\.swift|IbudoTests/(AppShortcutMonitorTests|CommandRoutingLaunchBootstrapRouteTests|CommandRoutingLaunchBootstrapTests(\+KeyboardDispatch|\+Activity|\+ViewMenu|\+Support|\+Runtime)?|RuntimeLaunchBootstrapTests\+CommandPalette|NativeShortcutBridgeTests|CommandPaletteControllerTests)\.swift|project\.yml)$'
forbidden_path_regex='^(IbudoStorage/Session/|IbudoStorage/InitialSchemaMigration\.swift|Ibudo/Session[^/]*|Ibudo/AppSessionRestoreBootstrap\.swift|Ibudo/SessionPersistenceCoordinator\.swift|Ibudo/Workspace[^/]*|Ibudo/.*/Workspace[^/]*|Ibudo(AppShell|PaneRuntime|TerminalRuntime)/.*(Workspace|ActionRuntime)|IbudoTests/.*(Restore|Session|WorkspaceAction|WorkspaceTabAction|WorkspaceRuntime|Persistence)|SwiftPMTests/.*(Restore|Session|WorkspaceAction|WorkspaceTabAction|WorkspaceRuntime|Persistence))'
if [ -n "$task_changed_paths" ]; then
  if printf '%s\n' "$task_changed_paths" | rg "$forbidden_path_regex"; then exit 1; fi
  if printf '%s\n' "$task_changed_paths" | rg -v "$allowed_path_regex"; then exit 1; fi
fi

forbidden_content_regex='(workspace_id|session_workspaces|session_workspace_tabs|SessionRowSnapshot|SessionRestorePlan|SessionRestorePlanner|RestorePlan|RestorePlanner|WorkspaceRestore|workspace\.(create|select|rename|delete|next|previous)|workspace[ _-]?(action|actions|ui|menu|keymap)|settings[ _-]?surface|keybinding[ _-]?editor|shortcut[ _-]?recorder[ _-]?UI|visible[ _-]?shortcut[ _-]?hint[ _-]?UI|global[ _-]?hotkey|file[ _-]?watchers?|live[ _-]?reload|base[ _-]?keymap[ _-]?presets?|terminal[ _-]?search|Ghostty[ _-]?keybinds?|QMK[ _-]?style[ _-]?timer[ _-]?only[ _-]?capture|timer[ _-]?only[ _-]?capture)'
added_content_regex="(?i)^\+[^+].*$forbidden_content_regex"
task_scan_paths="$(printf '%s\n' "$task_changed_paths" | rg '^(Ibudo|IbudoCore|IbudoStorage|IbudoCommands|IbudoAppShell|IbudoPaneRuntime|IbudoTerminalRuntime|SwiftPMTests|IbudoTests)/|^(Package\.swift|project\.yml)$' || true)"
if [ -n "$task_scan_paths" ]; then
  ! git diff HEAD -U0 -- $task_scan_paths | rg "$added_content_regex"
fi
untracked_task_paths="$(printf '%s\n' "$task_scan_paths" | while IFS= read -r path; do
  [ -z "$path" ] && continue
  git ls-files --error-unmatch -- "$path" >/dev/null 2>&1 || printf '%s\n' "$path"
done)"
if [ -n "$untracked_task_paths" ]; then
  ! printf '%s\n' "$untracked_task_paths" | xargs rg -n "(?i)$forbidden_content_regex"
fi
```

- Expected scope evidence: `git diff HEAD --check` reports no whitespace errors; the changed-path check lists no forbidden storage/restore/workspace paths, no restore/session tests, and no files outside the plan ownership map. The source spec path is allowed only as an untracked source contract; implementation should not edit it unless replanning. Tracked diffs and untracked implementation-file content scans return no added workspace.03/session restore/schema tokens or excluded settings/keymap UI/workflow terms covered by `forbidden_content_regex`.
- Required parser-exclusion scope evidence: additions that mention tmux key tables, `localleader`, or `<nowait>` are limited to parser rejection diagnostics/tests and do not add runtime support for those forms.
- Parser-exclusion terms are intentionally manual-checked instead of included in `forbidden_content_regex`, because valid rejection diagnostics/tests must mention them.

- Broad app-file diff review before completion:

```sh
git diff HEAD -- Ibudo/CommandRoutingLaunchBootstrap.swift Ibudo/NativeShortcutBridge.swift Ibudo/RuntimeLaunchBootstrap.swift Ibudo/IbudoApp.swift
```

- Required manual scope evidence: every changed hunk in `Ibudo/CommandRoutingLaunchBootstrap.swift` and `Ibudo/NativeShortcutBridge.swift` is limited to shortcut routing, native key-equivalent handling, keyboard-menu fallback suppression, or leader diagnostics.
- Required manual scope evidence: every changed hunk in `Ibudo/RuntimeLaunchBootstrap.swift` is limited to `commandPaletteController(...)`, `shortcutLabels(from:)`, or command-routing diagnostic integration; there are no hunks in `workspaceStoreLaunchState(...)`, `startupRestoreApplicationState(...)`, `restoredWorkspaceStoreLaunchState(...)`, `restoredWorkspaceRecords(from:)`, `restoredWorkspaceRecord(from:)`, `recordRestoreApplyFailure(...)`, `recordRestoreApply(...)`, or `sessionRestoreResetFailure(...)`.
- Required manual scope evidence: every changed hunk in `Ibudo/IbudoApp.swift` is limited to `nativeMenuShortcutDescriptor(...)`, `menuShortcutSuffix(...)`, `displayLabel(for:)`, or command routing installation; there are no hunks in startup restore planning, session persistence callbacks, workspace action dispatch closures, workspace tab dispatch closures, workspace menu construction, or workspace projection setup.

**Implementation Guidance:**

- Prefer extending existing diagnostic enums and lifecycle message formatting over adding a parallel leader logging path.
- Keep diagnostic codes stable enough for tests; wording may remain user-facing but should not be the only assertion.
- If new Xcode test files were added, run `just generate` and verify generated project membership.

**Allowed Freedom:**

- If existing bootstrap tests already cover diagnostic aggregation, add only the leader-specific assertions needed to prove the new path.

**Do Not Change:**

- Do not update task completion status or catalog rows in this implementation plan.
- Do not add diagnostics panel UI, visible reset UI, or Activity panel behavior.

**Replan If:**

- Scope scans show a necessary change in workspace.03/storage restore files; pause and justify why leader routing cannot be completed without crossing that boundary.

## Final Verification

Run the smallest focused proof after each task, then run this final verification set before declaring `settings-keymaps.05` complete:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoConfigurationSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteControllerTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapRouteTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testCommandPaletteRowsUseLeaderOnlySymbolicShortcutLabel
just focused-test IbudoIntegrationTests IbudoIntegrationTests/CommandRoutingLaunchBootstrapTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/NativeShortcutBridgeTests
# Optional in a dirty checkout, captured once before implementation:
# { git diff --name-only HEAD; git ls-files --others --exclude-standard; } | sort -u > /tmp/settings-keymaps-05-baseline-paths.txt
baseline_paths_file="${SETTINGS_KEYMAPS_05_BASELINE_PATHS:-}"
current_paths="$( { git diff --name-only HEAD; git ls-files --others --exclude-standard; } | sort -u )"
if [ -n "$baseline_paths_file" ] && [ -f "$baseline_paths_file" ]; then
  task_changed_paths="$(printf '%s\n' "$current_paths" | grep -vxFf "$baseline_paths_file" || true)"
else
  task_changed_paths="$current_paths"
fi

if [ -n "$task_changed_paths" ]; then
  if ! git diff HEAD --check -- $task_changed_paths; then exit 1; fi
fi

allowed_path_regex='^(docs/plans/2026-06-22-ibudo-settings-keymaps-05\.md|docs/specs/2026-06-22-ibudo-settings-keymaps-05-design\.md|IbudoCore/Keymaps/KeymapContracts\.swift|IbudoStorage/Configuration/(IbudoConfig|IbudoConfigLoader|ConfigurationTemplateWriter|IbudoKeymap|IbudoKeymapLoader)\.swift|IbudoCommands/(ShortcutResolution|ShortcutContextGraph|ShortcutRouter|HostShortcutPolicy|ShortcutDisplayLabel)\.swift|IbudoCommands/RootSearch/ActionRootSearchSource\.swift|Ibudo/(CommandRoutingLaunchBootstrap|NativeShortcutBridge|RuntimeLaunchBootstrap|IbudoApp)\.swift|SwiftPMTests/Ibudo(Core|Configuration|Commands)SwiftPMTests/[^/]+\.swift|IbudoTests/(CommandRoutingLaunchBootstrapRouteTests|CommandRoutingLaunchBootstrapTests(\+KeyboardDispatch|\+Activity|\+ViewMenu|\+Support|\+Runtime)?|RuntimeLaunchBootstrapTests\+CommandPalette|NativeShortcutBridgeTests|CommandPaletteControllerTests)\.swift|project\.yml)$'
forbidden_path_regex='^(IbudoStorage/Session/|IbudoStorage/InitialSchemaMigration\.swift|Ibudo/Session[^/]*|Ibudo/AppSessionRestoreBootstrap\.swift|Ibudo/SessionPersistenceCoordinator\.swift|Ibudo/Workspace[^/]*|Ibudo/.*/Workspace[^/]*|Ibudo(AppShell|PaneRuntime|TerminalRuntime)/.*(Workspace|ActionRuntime)|IbudoTests/.*(Restore|Session|WorkspaceAction|WorkspaceTabAction|WorkspaceRuntime|Persistence)|SwiftPMTests/.*(Restore|Session|WorkspaceAction|WorkspaceTabAction|WorkspaceRuntime|Persistence))'
if [ -n "$task_changed_paths" ]; then
  if printf '%s\n' "$task_changed_paths" | rg "$forbidden_path_regex"; then exit 1; fi
  if printf '%s\n' "$task_changed_paths" | rg -v "$allowed_path_regex"; then exit 1; fi
fi

forbidden_content_regex='(workspace_id|session_workspaces|session_workspace_tabs|SessionRowSnapshot|SessionRestorePlan|SessionRestorePlanner|RestorePlan|RestorePlanner|WorkspaceRestore|workspace\.(create|select|rename|delete|next|previous)|workspace[ _-]?(action|actions|ui|menu|keymap)|settings[ _-]?surface|keybinding[ _-]?editor|shortcut[ _-]?recorder[ _-]?UI|visible[ _-]?shortcut[ _-]?hint[ _-]?UI|global[ _-]?hotkey|file[ _-]?watchers?|live[ _-]?reload|base[ _-]?keymap[ _-]?presets?|terminal[ _-]?search|Ghostty[ _-]?keybinds?|QMK[ _-]?style[ _-]?timer[ _-]?only[ _-]?capture|timer[ _-]?only[ _-]?capture)'
added_content_regex="(?i)^\+[^+].*$forbidden_content_regex"
task_scan_paths="$(printf '%s\n' "$task_changed_paths" | rg '^(Ibudo|IbudoCore|IbudoStorage|IbudoCommands|IbudoAppShell|IbudoPaneRuntime|IbudoTerminalRuntime|SwiftPMTests|IbudoTests)/|^(Package\.swift|project\.yml)$' || true)"
if [ -n "$task_scan_paths" ]; then
  ! git diff HEAD -U0 -- $task_scan_paths | rg "$added_content_regex"
fi
untracked_task_paths="$(printf '%s\n' "$task_scan_paths" | while IFS= read -r path; do
  [ -z "$path" ] && continue
  git ls-files --error-unmatch -- "$path" >/dev/null 2>&1 || printf '%s\n' "$path"
done)"
if [ -n "$untracked_task_paths" ]; then
  ! printf '%s\n' "$untracked_task_paths" | xargs rg -n "(?i)$forbidden_content_regex"
fi

git diff HEAD -- Ibudo/CommandRoutingLaunchBootstrap.swift Ibudo/NativeShortcutBridge.swift Ibudo/RuntimeLaunchBootstrap.swift Ibudo/IbudoApp.swift
```

Expected final evidence:

- SwiftPM tests pass for core keymap contracts, configuration loading/templates/reload, effective shortcut maps, pure routing, host policy, and root-search labels.
- Focused Xcode tests pass under the schemes that own each file: `IbudoUnitTests` for `CommandPaletteControllerTests`, `IbudoComponentTests` for command-routing route/keyboard/runtime and `RuntimeLaunchBootstrapTests+CommandPalette`, and `IbudoIntegrationTests` for ViewMenu/native bridge behavior.
- Task-local `git diff HEAD --check` reports no whitespace errors across staged and unstaged tracked changes introduced by this task.
- Task-local changed-path scans include staged changes, unstaged changes, and untracked files introduced by this task. Content scans include tracked diffs plus untracked implementation files under the scanned source/test/config paths. They return no forbidden workspace.03/session restore/schema paths, restore/session tests, files outside the plan ownership map except the untracked source spec contract, or added excluded settings/keymap UI/workflow terms covered by `forbidden_content_regex`.
- Parser-exclusion proof shows any tmux key table, `localleader`, or `<nowait>` additions are only parser rejection diagnostics/tests, not runtime support.
- Parser-exclusion terms are intentionally manual-checked instead of included in `forbidden_content_regex`, because valid rejection diagnostics/tests must mention them.
- Manual broad app-file diff review proves changed hunks stay inside the named shortcut routing, native key-equivalent, menu-label, command-palette label, and diagnostic seams, with no hunks in the named restore/session/workspace sections.

`settings-keymaps.05` is complete only when all are true:

- TOML config loads default and custom leader shortcut/timeout values and rejects invalid known values through existing diagnostics/fallback.
- Starter config includes `[keymap]` and existing user config files are not rewritten.
- JSONC keymap loading accepts mixed regular and leader bindings and rejects out-of-scope leader syntax.
- Effective keymap resolution validates leader actions/payloads, detects exact overlapping leader conflicts, allows prefix overlap, and detects regular configured-leader conflicts.
- Leader routing implements bounded longest-match behavior, timeout dispatch/cancel, and all specified cancellation paths.
- Terminal host policy preserves unclaimed terminal and `.sshPane` keys, lets unclaimed `ctrl-,` reach the terminal host, consumes active SSH leader bindings in Ibudo, and does not replay canceled leader or SSH leader sequences.
- Terminal key-equivalent queries are non-mutating previews that preserve no-active-binding terminal passthrough and active-leader Ibudo ownership without dispatch.
- Native key-equivalent and menu fallback paths treat consumed non-dispatch leader decisions as handled for pending entry, prefix advance, Escape cancel, and non-matching cancel.
- Shortcut labels, command-palette rows, menu suffix helpers, and existing hint label surfaces can display symbolic leader sequences.
- Native menu descriptors remain regular-shortcut only.
- No workspace.03/storage restore/schema, workspace action/UI, settings surface, keybinding editor UI, shortcut recorder UI, live watcher, global hotkey, arbitrary sequence, or implementation support for tmux key tables, `localleader`, or `<nowait>` is added beyond parser rejection tests and diagnostics.
