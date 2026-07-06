# Ibudo Terminal Context 05 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Implement `terminal-context.05` by routing `pane.focus_left/right/up/down` through an app-owned navigation broker that can move across nvim splits, tmux panes, and Ibudo panes without coupling the helpers to each other.

**Architecture:** Keep Ibudo keymaps and existing `pane.focus_*` action IDs as the public entrypoint. Add pure navigation contracts in core, extend tmux context with bounded active-window geometry, extend the registered nvim RPC with navigation requests, and wire an app-runtime broker into the existing pane action dispatcher and Bonsplit surface operations.

**Tech Stack:** Swift 6, SwiftPM module tests, XCTest component tests, XcodeGen `project.yml`, Bonsplit pane surfaces, Foundation/Darwin Unix sockets, Lua nvim plugin resource, bundled Ruby/shell tmux helper resources, Ibudo `just` recipes.

**Source Spec:** `docs/specs/2026-07-05-ibudo-terminal-context-05-design.md`

---

## Repo Reconciliation

- Verified: the unstaged source spec is `docs/specs/2026-07-05-ibudo-terminal-context-05-design.md` and maps to catalog task `terminal-context.05: Tool Pane Navigation And Helper Integration`.
- Verified: `docs/specs/2026-06-02-ibudo-task-catalog.md` has an unstaged `.05` catalog update whose exit criteria require app-owned broker navigation, bundled nvim/tmux edge reporting, no third-party pane-navigation dependency, routing into tmux and nvim targets, helper decoupling, validation, and diagnostics.
- Verified: `docs/specs/2026-06-02-ibudo-task-completion.md` marks `terminal-context.03`, `terminal-context.04`, `command-system.05`, and `panes-layout.04` complete, and marks `.05` not started.
- Verified: ADR 27 keeps tmux and nvim as terminal tool contexts, not first-class Ibudo pane transports; resolver precedence is nvim, tmux, shell, requested cwd.
- Verified: ADR 28 defines directional navigation across nvim, tmux, and Ibudo panes, keeps app shortcuts owned before terminal passthrough, and excludes a broad public CLI or automatic config mutation.
- Verified: `PaneActionHandlers.storeBacked` wires `pane.focus_left/right/up/down` to `focusAdjacentHandler`, which currently calls `dispatchFocusAdjacent`.
- Verified: `PaneActionRuntimeAvailability.adjacentPaneAvailability` currently requires a Bonsplit adjacent pane and returns `pane_adjacent_target_missing` before dispatch when no adjacent Ibudo pane exists.
- Verified: `BonsplitWorkspaceTabSurface.performFocusAdjacent`, `performFocus`, and `hasAdjacentPane` are the existing app-shell focus surfaces. The broker must keep using those surfaces instead of mutating `WorkspaceTabStore` or Bonsplit internals directly.
- Verified: `IbudoCore` does not depend on Bonsplit. Any core navigation direction or result contract must stay independent from Bonsplit's `NavigationDirection`, with conversion at the app boundary.
- Verified: `TmuxTerminalContextProviderSnapshot` already carries tmux identity, active session/window/pane, selectable sessions/windows/panes, client identity, freshness, and switch capabilities, but does not carry pane geometry or zoom state.
- Verified: `TmuxFormatParser.parsePanes` currently parses nine fields. `TmuxContextProvider` queries `display-message`, `list-clients`, `list-windows`, and `list-panes`, and publishes selectable panes without geometry.
- Verified: runtime tmux selection already executes `switch-client`, `select-window`, and `select-pane -t <id>` through argv via `TmuxCommandRunner`, traces selection lifecycle, and refreshes tmux context after success.
- Verified: `NvimRPCClient` currently supports only `tool.nvim.open_file`; `ibudo.nvim` currently handles only open-file RPC and nvim-to-Ibudo file preview commands.
- Verified: `LocalControlActionAllowlist` already allows `pane.focus_left/right/up/down` and nvim file actions, but does not allow `tool.tmux.*` or `tool.nvim.*` navigation actions. This plan preserves that boundary.
- Verified: bundled helper resources are already app resources through `Ibudo/tool-integrations` folder membership in `project.yml`.
- Verified: `IbudoComponentTests` explicitly lists component test files in `project.yml`; adding a new component test file requires updating `project.yml` and running `just generate`.
- Verified: SwiftPM test target membership is folder-based in `Package.swift`; adding SwiftPM tests under existing `SwiftPMTests/<TargetName>SwiftPMTests/` folders does not require `Package.swift` changes.
- Verified: smoke scripts already exist at `scripts/ibudo-nvim-smoke.lua` and `scripts/ibudo-tmux-smoke.sh`.

## Local Command Policy

- Do not commit unless the user explicitly requests it.
- Use repo `just` recipes for Xcode workflows so shared DerivedData, serial testing, and `-enableCodeCoverage NO` are preserved.
- Run SwiftPM checks with `swift test --filter <TargetOrSuite>` or `just swiftpm-test`; use focused filters while iterating.
- Run Xcode-focused checks with `just focused-test <scheme> <test-selector>`.
- Run `just generate` after adding Xcode test files or changing `project.yml`.
- Do not put reusable build state under `/private/tmp`; remove disposable `/private/tmp/ibudo-*` artifacts created during verification.

## File / Ownership Map

- Create: `IbudoCore/TerminalContext/ToolPaneNavigationContracts.swift`
  Preferred shape; adapt to existing file organization if a small extension is clearer. Owns broker direction values, tool navigation request/result values, exact diagnostic case values, and nvim navigation capability values.
- Modify: `IbudoCore/TerminalContext/TmuxTerminalContextContracts.swift`
  Owns bounded tmux active-window pane geometry, zoom state, and parser support for tmux navigation data.
- Modify: `IbudoCore/TerminalContext/ResolvedTerminalContextContracts.swift`
  Owns provider snapshot additions for tmux geometry and nvim navigation capabilities if they are not cleaner in the two files above.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/TmuxTerminalContextSwiftPMTests.swift`
  Proves geometry parsing, bounds, Codable/default behavior, zoom state, malformed-row rejection, and preservation of current tmux contracts.
- Create/Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ToolPaneNavigationSwiftPMTests.swift`
  Preferred shape. Proves exact direction, result, diagnostic, and capability raw values.
- Modify: `Ibudo/Tmux/TmuxContextProvider.swift`
  Owns querying and publishing bounded active-window pane geometry; continues to own tmux format strings and direct tmux query behavior.
- Modify: `Ibudo/Tmux/TmuxRuntimeTraceRecorder.swift`
  Owns tmux navigation movement traces or delegates to a shared navigation trace recorder.
- Modify: `Ibudo/Nvim/NvimRPCClient.swift`
  Owns app-to-nvim navigation RPC requests for try-move and focus-edge, while preserving open-file behavior.
- Modify: `Ibudo/Nvim/NvimRuntimeTraceRecorder.swift`
  Owns nvim navigation RPC traces or delegates to a shared navigation trace recorder.
- Create: `Ibudo/Navigation/ToolPaneNavigationBroker.swift`
  Preferred shape; adapt to `RuntimeLaunchBootstrap` helpers if a separate file adds unnecessary indirection. Owns cross-surface ordering, source validation, helper calls, Ibudo pane focus, target-entry behavior, and final broker result mapping.
- Create: `Ibudo/Navigation/ToolPaneNavigationTraceRecorder.swift`
  Preferred shape. Owns bounded diagnostics for handled, unhandled, unavailable, rejected, and failed navigation outcomes.
- Modify: `Ibudo/PaneActionRuntimeHandlers.swift`
  Routes existing `pane.focus_left/right/up/down` handlers through the broker while preserving `ActionDispatcher` and pane operation tracing.
- Modify: `Ibudo/PaneActionRuntimeAvailability.swift`
  Keeps missing workspace/tab/pane/surface failures, but allows broker-handled tool navigation when no adjacent Ibudo pane exists.
- Modify: `Ibudo/PaneActionRuntimeDispatch.swift`
  Exposes existing focus helpers as broker-callable app-surface operations if needed; does not add direct store mutation paths.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Wires the broker, tmux movement execution, nvim RPC client, provider refresh, terminal runtime focus, and diagnostics into the runtime.
- Test: `IbudoTests/RuntimeLaunchBootstrapTests+PaneActions.swift`
  Preserves existing adjacent Ibudo pane focus behavior and updates outer-edge expectations to the new explicit unhandled result.
- Create/Test: `IbudoTests/RuntimeLaunchBootstrapNavigationTests.swift`
  Preferred shape; add to `project.yml` if created. Proves broker ordering, nvim/tmux/Ibudo movement, target-entry behavior, and non-mutation on stale/unavailable/failed helper states.
- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapTmuxTests.swift`
  Proves directional tmux movement uses argv `select-pane` flags, compares active pane before and after movement, refreshes providers, reports edge when unchanged, and does not unzoom or alter layouts.
- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapNvimTests.swift`
  Proves app-to-nvim try-move and focus-edge calls, handled/edge/unavailable/stale/failed results, and identity validation.
- Modify/Test: `IbudoTests/RuntimeLaunchBootstrapTraceTests.swift`
  Proves required navigation diagnostic cases and bounded/redacted attributes.
- Modify/Test: `IbudoTests/LocalControlEndpointTests.swift`
  Proves existing helper-originated `action.run` paths for `pane.focus_*` remain validated by app boot, context generation, source, target, and focused or recently focused terminal context when used; proves no new helper navigation action allowlist is added.
- Modify: `Ibudo/tool-integrations/ibudo.nvim/lua/ibudo/init.lua`
  Owns nvim split movement, edge detection, focus-edge behavior, and RPC responses. It must not call tmux, source tmux plugins, or install default keybindings.
- Modify: `Ibudo/tool-integrations/ibudo.nvim/plugin/ibudo.lua`
  Only if plugin setup needs to expose additional commands; do not add default mappings.
- Create/Modify: `Ibudo/tool-integrations/ibudo.nvim/README.md`
  Documents Ibudo keymap ownership, optional advanced commands, and no automatic config mutation.
- Modify: `Ibudo/tool-integrations/ibudo-tmux/README.md`
  Documents app-owned navigation, tmux-local capability behavior, no default keybindings, and no nvim dependency.
- Modify: `scripts/ibudo-nvim-smoke.lua`
  Proves nvim try-move/focus-edge RPC behavior and fallback safety.
- Modify: `scripts/ibudo-tmux-smoke.sh`
  Keeps lifecycle smoke coverage and adds only bounded checks needed for helper docs or capability metadata if implementation changes helper-visible behavior.
- Modify: `project.yml`
  Only if new component test files are created.
- Generated: `Ibudo.xcodeproj/project.pbxproj`
  Changes only through `just generate` when `project.yml` changes.
- Documentation closeout after implementation: `docs/specs/2026-07-05-ibudo-terminal-context-05-completion.md` and `docs/specs/2026-06-02-ibudo-task-completion.md`
  Records accepted evidence after implementation is complete.

## Explicit Non-Goals

- Do not depend on, detect, source, or target smart-splits, vim-tmux-navigator, `@pane-is-vim`, or other third-party pane-navigation plugins.
- Do not mutate user nvim, tmux, shell, TPM, Home Manager, package-manager, or dotfile configuration.
- Do not add global keyboard shortcuts.
- Do not add a public general-purpose `ibudo` CLI behavior or a user-facing `navigation.move` action.
- Do not make helper-originated navigation a required v1 workflow.
- Do not add arbitrary helper action allowlist entries for `tool.tmux.*` or `tool.nvim.*` navigation.
- Do not implement remote SSH tmux/nvim navigation or remote helper calls.
- Do not implement copy-mode navigation, resize bindings, swap/move-pane behavior, split creation, kill-pane behavior, tmux resource creation, `previous` traversal, wrapping, MRU traversal, or broad geometry negotiation beyond directional edge movement.
- Do not inject terminal bytes, parse scrollback, replay commands, restore processes, or add hidden tmux backend behavior.
- Do not change file routing, line/column routing, file tree/search, Git, Ports, Composer, browser, or file-preview behavior.

## Contract Values

Exact supported directions:

```text
left
right
up
down
```

Exact existing action IDs that remain the public app action surface:

```text
pane.focus_left
pane.focus_right
pane.focus_up
pane.focus_down
```

Exact tmux directional argv mapping:

```text
left  -> select-pane -L
right -> select-pane -R
up    -> select-pane -U
down  -> select-pane -D
```

Exact required navigation diagnostic cases:

```text
navigation.handled.ibudo_pane
navigation.handled.tmux_pane
navigation.handled.nvim_split
navigation.unhandled.outer_edge
navigation.unhandled.surface_edge
navigation.rejected.stale_request
navigation.rejected.source_mismatch
navigation.unavailable.helper
navigation.unavailable.endpoint
navigation.failed.tmux_command
navigation.failed.nvim_rpc
```

Broker result statuses must distinguish:

```text
handled
edge
unhandled
unavailable
stale
rejected
failed
```

Preferred nvim RPC request kinds; adapt names only if both Swift and Lua tests preserve the same contract:

```text
tool.nvim.try_move
tool.nvim.focus_edge
```

## Dangerous Operations

- Tmux directional movement mutates the active tmux pane. It must preflight a fresh local terminal tmux context, run argv commands only, capture active pane identity before and after movement, and report edge when the pane is unchanged.
- Tmux movement must not call shell strings, unzoom windows, force layout changes, create resources, or select sessions/windows except through existing app-owned target-entry paths.
- Tmux command failure must not change Ibudo pane focus. Evidence must prove command failures record `navigation.failed.tmux_command` and leave focused Ibudo pane state unchanged.
- Nvim RPC movement mutates nvim window focus. It must use only the registered RPC address and matching instance/pane identity. RPC timeout, unavailable, rejected, or stale identity must not mutate Ibudo focus or tmux state.
- Moving into an adjacent Ibudo terminal pane may focus the Ibudo pane before asking nvim to focus the incoming edge split. If that nvim focus-edge RPC fails, the Ibudo pane focus remains changed and the failure is diagnostic only.
- Rejected or stale helper-originated local-control requests must leave Ibudo focus, tmux state, nvim state, and provider state unchanged.
- Bundled helper docs and smoke scripts must not write user config, install hooks outside the current helper setup, alter default keymaps, or start background processes outside the active nvim/tmux session.
- If implementation requires deletion, migration, process shutdown, persistent helper credentials, filesystem writes outside bundled resources, or changes to user dotfiles, stop and replan before changing code.

## Observability

- Emit bounded diagnostics for every required navigation diagnostic case listed above.
- Diagnostic attributes may include direction, source tool, workspace ID, workspace tab ID, pane ID, provider status, context generation, app boot ID presence, bounded nvim instance ID, bounded tmux session/window/pane IDs, and high-level result status.
- Diagnostics must not include raw terminal buffers, raw command output, file contents, selected text, credentials, token-like values, unbounded environment values, or full local paths beyond existing redacted terminal-context diagnostics.
- Normal terminal, tmux, and nvim behavior must continue when the local endpoint, helper RPC, provider state, or tmux executable is unavailable.

## Task 1: Core Navigation Contracts And Tmux Geometry

**Goal:** Core types can represent directional tool navigation results and bounded tmux active-window geometry without importing app or Bonsplit dependencies.

**Files / Ownership:**

- Create: `IbudoCore/TerminalContext/ToolPaneNavigationContracts.swift`
- Modify: `IbudoCore/TerminalContext/TmuxTerminalContextContracts.swift`
- Modify: `IbudoCore/TerminalContext/ResolvedTerminalContextContracts.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/TmuxTerminalContextSwiftPMTests.swift`
- Create/Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ToolPaneNavigationSwiftPMTests.swift`

**Contract Delta:**

- Add core direction values for `left`, `right`, `up`, and `down` without depending on Bonsplit.
- Add result/status values that let the app distinguish handled movement, tool edge, outer edge, unavailable helper, stale request, source mismatch, and failed tool action.
- Add exact diagnostic case values from the Contract Values section.
- Add nvim navigation capability values for try-move and focus-edge without changing existing open-file capability values.
- Extend tmux pane snapshots or add a dedicated active-window geometry snapshot with bounded pane id, window id, left, top, width, height, active state, and zoom state.
- Extend tmux parser support for geometry fields while keeping existing tmux snapshot decoding source-compatible.
- Reject malformed tmux geometry rows, invalid numeric values, control characters, and oversized field lists.
- Preserve existing selectable session/window/pane behavior, cwd normalization, and current tmux action capability values.

**Required Evidence:**

- Before implementation, add focused SwiftPM tests that fail because navigation contracts and geometry fields do not exist.
- After implementation:

```sh
swift test --filter IbudoCoreSwiftPMTests
```

- Expected passing evidence: tests prove exact raw values, Codable/default compatibility, parser acceptance for valid geometry rows, parser rejection for malformed geometry rows, bounded list/string behavior, and no Bonsplit dependency from `IbudoCore`.

**Implementation Guidance:**

- Follow the existing value-type style in `ResolvedTerminalContextContracts.swift` and `TmuxTerminalContextContracts.swift`.
- Keep geometry as provider context only. Do not persist tmux geometry snapshots.
- Preferred shape; adapt to local naming if clearer: `ToolPaneNavigationDirection`, `ToolPaneNavigationResult`, `ToolPaneNavigationDiagnosticCase`, and `TmuxActiveWindowPaneSnapshot`.

**Allowed Freedom:**

- Extend `TmuxPaneSnapshot` directly if that is simpler than a separate geometry type, as long as existing selectable pane behavior and Codable compatibility remain intact.
- Keep zoom state on each active-window pane row or at the provider/window level, provided broker tests can prove zoom-aware degraded behavior.

**Do Not Change:**

- Do not add app, Bonsplit, diagnostics, or runtime dependencies to `IbudoCore`.
- Do not change cwd precedence or resolver behavior.
- Do not add remote tmux/nvim concepts.

**Replan If:**

- tmux geometry cannot be represented without breaking existing tmux Codable/source compatibility.
- Core contracts require app or Bonsplit imports.

## Task 2: Tmux Context Refresh And Directional Movement Runtime

**Goal:** The runtime can refresh bounded tmux geometry and attempt native directional tmux pane movement as a broker-called capability.

**Files / Ownership:**

- Modify: `Ibudo/Tmux/TmuxContextProvider.swift`
- Modify: `Ibudo/Tmux/TmuxRuntimeTraceRecorder.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTmuxTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTraceTests.swift`

**Contract Delta:**

- Extend tmux format queries to include active-window pane geometry and zoom state needed for target-entry selection.
- Keep `TmuxContextProvider` as the owner of direct tmux query behavior.
- Add a runtime seam that the broker can call to attempt directional movement inside the active tmux window.
- Directional tmux movement must:
  - require a fresh local terminal tmux provider and usable identity hint
  - capture current active pane ID before movement
  - execute `select-pane -L/-R/-U/-D` through argv
  - refresh or query active pane ID after movement
  - return handled when pane ID changed
  - return edge when pane ID is unchanged
  - return unavailable/stale/failed without changing Ibudo focus
- Preserve existing `tool.tmux.select_session`, `tool.tmux.select_window`, and `tool.tmux.select_pane` action behavior.
- Do not unzoom tmux windows, force layout changes, create panes/windows/sessions, or run shell strings.

**Required Evidence:**

- Before implementation, add focused component tests that fail because directional tmux movement and geometry are missing.
- After implementation:

```sh
swift test --filter IbudoCoreSwiftPMTests/TmuxTerminalContextSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
```

- Expected passing evidence: fake tmux runner records `select-pane -L/-R/-U/-D` argv, provider geometry is published and bounded, active pane change returns handled, unchanged pane returns edge, command failure records `navigation.failed.tmux_command`, and existing tmux selection tests still pass.

**Implementation Guidance:**

- Reuse `TmuxCommandRunner`, `TmuxRuntimeServerSelector`, `currentTmuxProvider`, and post-command provider refresh patterns already used for selection.
- Prefer a broker-facing method on `IbudoRuntime` or a small runtime collaborator over adding tmux movement actions to `IbudoCommands`.
- Keep command execution asynchronous only if the broker can still produce deterministic result evidence. If current async selection patterns make exact handled-vs-edge timing ambiguous, add a broker-specific async seam and component tests around it before wiring the action handler.

**Allowed Freedom:**

- Use a targeted `display-message -p -t <pane> ...` after movement or a full context refresh to determine the new active pane, as long as tests prove before/after comparison.
- Reuse existing tmux trace recorder if adding a separate navigation trace recorder would duplicate formatting.

**Do Not Change:**

- Do not expose a new `tool.tmux.move_*` or `navigation.move` action.
- Do not add tmux helper keybindings.
- Do not alter tmux session/window selection semantics.

**Replan If:**

- tmux cannot reliably distinguish edge from command failure with argv-only commands and bounded identity.
- Movement completion cannot be made testable without changing the action dispatcher contract.

## Task 3: Nvim Navigation RPC And Helper Edge Detection

**Goal:** The registered `ibudo.nvim` instance can move within nvim splits, report split edges, and focus an incoming edge split when the broker enters a nvim-backed terminal.

**Files / Ownership:**

- Modify: `Ibudo/Nvim/NvimRPCClient.swift`
- Modify: `Ibudo/Nvim/NvimRuntimeTraceRecorder.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/tool-integrations/ibudo.nvim/lua/ibudo/init.lua`
- Modify: `Ibudo/tool-integrations/ibudo.nvim/plugin/ibudo.lua` only if setup needs command registration changes
- Modify: `scripts/ibudo-nvim-smoke.lua`
- Test: `IbudoTests/RuntimeLaunchBootstrapNvimTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTraceTests.swift`

**Contract Delta:**

- Extend Swift nvim RPC client with broker-callable try-move and focus-edge requests using the registered `rpcAddress`, pane ID, and instance ID.
- Preserve `tool.nvim.open_file` RPC behavior and tests.
- `ibudo.nvim` try-move behavior:
  - validates instance and pane identity
  - captures current nvim window ID
  - runs native split movement for the requested direction
  - captures current nvim window ID again
  - returns handled when the window changes
  - returns edge when the window is unchanged
  - returns unavailable/rejected/failed without calling tmux or Ibudo local control
- `ibudo.nvim` focus-edge behavior:
  - validates instance and pane identity
  - chooses the split nearest the incoming edge using nvim window layout state
  - returns handled when a target split is selected
  - returns edge or unavailable when no usable split can be selected
- Update provider context after successful nvim movement or edge focus.
- Do not install or expect default nvim keybindings.

**Required Evidence:**

- Before implementation, add focused component and smoke tests that fail because nvim navigation RPC is missing.
- After implementation:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNvimTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
nvim --headless -u NONE -i NONE -n -S scripts/ibudo-nvim-smoke.lua +qa
```

- Expected passing evidence: fake RPC tests prove request shape, identity validation, handled/edge/unavailable/stale/failed mapping, no Ibudo focus mutation on failed try-move, and smoke tests prove actual Lua split movement and focus-edge behavior in headless nvim.

**Implementation Guidance:**

- Extend the current JSON-over-Unix-socket protocol in `NvimUnixRPCClient`; keep bounded response parsing and timeout behavior.
- Reuse existing nvim provider trust checks from open-file routing before creating RPC requests.
- Keep Lua implementation small and local to nvim APIs such as `wincmd` and `nvim_tabpage_list_wins`; do not inspect terminal bytes.

**Allowed Freedom:**

- Return a stable textual result from Lua or a structured result object. Choose the shape that keeps Swift parsing explicit and tests readable.
- If focus-edge exact split choice is ambiguous for equal geometry, use a deterministic nearest-edge rule and cover it in smoke tests.

**Do Not Change:**

- Do not add nvim-to-tmux calls.
- Do not add line/column file routing.
- Do not change nvim file-preview fallback behavior.

**Replan If:**

- Headless nvim cannot exercise split movement reliably enough for smoke coverage.
- Nvim focus-edge requires terminal geometry or byte-stream inspection.

## Task 4: App Navigation Broker And Pane Focus Action Integration

**Goal:** Existing `pane.focus_left/right/up/down` actions route through the broker and produce correct movement across nvim, tmux, and Ibudo panes.

**Files / Ownership:**

- Create: `Ibudo/Navigation/ToolPaneNavigationBroker.swift`
- Create: `Ibudo/Navigation/ToolPaneNavigationTraceRecorder.swift`
- Modify: `Ibudo/PaneActionRuntimeHandlers.swift`
- Modify: `Ibudo/PaneActionRuntimeAvailability.swift`
- Modify: `Ibudo/PaneActionRuntimeDispatch.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapTests+PaneActions.swift`
- Create/Test: `IbudoTests/RuntimeLaunchBootstrapNavigationTests.swift`
- Modify: `project.yml` if `RuntimeLaunchBootstrapNavigationTests.swift` is created

**Contract Delta:**

- Keep `pane.focus_left`, `pane.focus_right`, `pane.focus_up`, and `pane.focus_down` as the only public app action IDs for this workflow.
- Route these actions through the broker while preserving `ActionDispatcher`, action request context, pane operation tracing, Bonsplit surface operations, local-control target resolution, and terminal runtime focus.
- Broker order for focused local terminal panes:
  - ask fresh registered nvim to try split movement first
  - if nvim reports edge/unavailable/not applicable, ask fresh tmux context to move panes
  - if tmux reports edge/unavailable/not applicable, focus adjacent Ibudo pane when one exists
  - if no adjacent Ibudo pane exists, return explicit unhandled outer-edge result and leave state unchanged
- Broker entry into adjacent Ibudo terminal panes:
  - focus the adjacent Ibudo pane through existing Bonsplit/app-shell focus surfaces
  - if target has fresh tmux geometry, select the appropriate target tmux pane for the incoming edge when geometry is sufficient
  - if target has fresh registered nvim context, ask nvim to focus the incoming edge split
  - if target helper entry fails, preserve the Ibudo focus change and record degraded diagnostics
- Availability behavior:
  - missing workspace tab, missing focused pane, missing pane surface, and pane not found remain unavailable
  - focused panes with an available pane surface return available for `pane.focus_*` so dispatch reaches the broker
  - when no tool can participate and no adjacent pane exists, the handler returns explicit outer-edge/unhandled and leaves state unchanged
- Claimed Ibudo keybindings do not pass through to nvim or tmux.

**Required Evidence:**

- Before implementation, add focused component tests that fail because existing actions do not call nvim/tmux and outer edge is only `pane_adjacent_target_missing`.
- After implementation:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testFocusAdjacent
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
```

- If test names differ, use the final test selectors that cover the same files.
- Expected passing evidence: adjacent Ibudo panes still focus through existing dispatcher and pane operation path; outer edge returns explicit unhandled without wrapping/splitting/mutating; nvim handled stops before tmux/Ibudo; nvim edge in tmux tries tmux before Ibudo; tmux edge focuses adjacent Ibudo pane; target-entry tmux selects the edge pane when geometry is fresh; target-entry nvim sends focus-edge after Ibudo focus.

**Implementation Guidance:**

- Keep cross-surface decisions in one broker collaborator to avoid duplicated nvim/tmux/Ibudo ordering in action handlers.
- Convert between Bonsplit `NavigationDirection` and core direction values at the app boundary.
- Prefer injected closures for nvim RPC, tmux movement, surface focus, provider snapshot reads, and terminal runtime focus so component tests can prove ordering.
- Reuse `BonsplitWorkspaceTabSurface.hasAdjacentPane`, `performFocusAdjacent`, and `performFocus`; do not mutate Bonsplit controller state behind the surface except through established app-shell methods.

**Allowed Freedom:**

- Implement the broker as a separate struct or as small runtime-scoped helpers if that keeps dependencies simpler.
- Keep broker result mapping inside the action handler if no other caller needs it, provided diagnostics still receive structured results.

**Do Not Change:**

- Do not add new user-facing actions.
- Do not change move, split, close, rename, maximize, workspace, tab, file preview, composer, browser, or Git actions.
- Do not bypass pane close confirmation or terminal lifecycle policies.

**Replan If:**

- Existing action dispatcher contracts cannot represent unhandled edge without conflating it with action failure.
- Bonsplit adjacency information is insufficient to route entry into target panes without direct layout internals.

## Task 5: Local-Control Validation Boundaries

**Goal:** Existing helper-originated local-control paths remain safe without adding a required helper-originated navigation workflow.

**Files / Ownership:**

- Modify/Test: `IbudoTests/LocalControlEndpointTests.swift`
- Modify/Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlAllowlistSwiftPMTests.swift`
- Modify: `IbudoCommands/LocalControl/LocalControlAllowlist.swift` only if tests expose a mismatch with the spec
- Modify: `Ibudo/LocalControl/LocalControlTargetResolver.swift` only if tests expose a real validation gap

**Contract Delta:**

- Keep existing `action.run` for `pane.focus_left/right/up/down` validated through local-control target resolution.
- Do not add `navigation.move`, `tool.tmux.move_*`, `tool.nvim.move_*`, or other helper navigation actions to the allowlist.
- Prove local-control action requests from helpers reject stale app boot, stale context generation, unsupported source tool, source/target mismatch, missing pane, and stale pane/window contexts without mutating focus.
- Preserve `.04` nvim file-routing local-control behavior and tmux lifecycle endpoint behavior.
- If a helper-originated broker intent appears necessary, stop and replan because the spec says it is not required for v1.

**Required Evidence:**

- Before any implementation change in this area, add or identify focused tests that show the current validation behavior.
- After implementation:

```sh
swift test --filter IbudoCommandsSwiftPMTests/LocalControlAllowlistSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
```

- Expected passing evidence: allowlist tests prove no new helper navigation actions are exposed; endpoint tests prove stale/rejected helper requests leave focus and provider state unchanged.

**Implementation Guidance:**

- Treat this as validation hardening and evidence, not a new endpoint design.
- Reuse `LocalControlTargetResolver` freshness requirements and current source policy before adding any new validation path.

**Allowed Freedom:**

- If existing tests already cover a validation case exactly, add a targeted assertion to that test instead of creating a duplicate.

**Do Not Change:**

- Do not add required helper keybindings.
- Do not make nvim or tmux helpers call each other.
- Do not widen local-control endpoint capability strings beyond `.05` needs.

**Replan If:**

- Broker correctness cannot be verified without a new local-control endpoint intent.

## Task 6: Helper Documentation And Smoke Coverage

**Goal:** Bundled helper docs and smoke checks reflect the v1 navigation ownership model and prove helper behavior without mutating user configuration.

**Files / Ownership:**

- Create/Modify: `Ibudo/tool-integrations/ibudo.nvim/README.md`
- Modify: `Ibudo/tool-integrations/ibudo.nvim/lua/ibudo/init.lua`
- Modify: `Ibudo/tool-integrations/ibudo-tmux/README.md`
- Modify: `scripts/ibudo-nvim-smoke.lua`
- Modify: `scripts/ibudo-tmux-smoke.sh`

**Contract Delta:**

- Document that Ibudo keymaps are the expected default way to navigate across nvim, tmux, and Ibudo panes while inside Ibudo.
- Document that when Ibudo binds a chord in terminal context, nvim/tmux do not receive that chord.
- Document that users who want raw terminal/nvim/tmux handling can unbind or remap Ibudo `pane.focus_*` actions.
- Document that copy-mode bindings and default helper keybinding snippets are out of scope for v1.
- Keep helper setup manual and non-mutating.
- Nvim smoke proves registration still works, `tool.nvim.open_file` still works, try-move reports handled/edge, focus-edge selects an expected split, and unavailable endpoint fallback remains safe.
- Tmux smoke remains focused on lifecycle/bootstrap safety unless implementation changes helper-visible tmux behavior.

**Required Evidence:**

```sh
sh -n Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh
ruby -c Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux
scripts/ibudo-tmux-smoke.sh
nvim --headless -u NONE -i NONE -n -S scripts/ibudo-nvim-smoke.lua +qa
```

- Expected passing evidence: syntax checks pass; smoke checks exit zero; captured helper requests remain bounded and do not include config mutation; nvim RPC navigation cases pass.

**Implementation Guidance:**

- Keep README guidance concise and operational.
- Avoid adding default keymap snippets. If optional advanced command examples are useful, make clear they are opt-in and not required for Ibudo-owned navigation.

**Allowed Freedom:**

- Add a dedicated nvim smoke section rather than a separate script if keeping one script is simpler.

**Do Not Change:**

- Do not edit user config or generated dotfiles.
- Do not add default helper keybindings.
- Do not introduce third-party plugin dependency language.

**Replan If:**

- Smoke tests require installed user plugins or user dotfiles.

## Task 7: Completion Evidence

**Goal:** Record accepted implementation evidence once code, tests, and smoke checks pass.

**Files / Ownership:**

- Create: `docs/specs/2026-07-05-ibudo-terminal-context-05-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

**Contract Delta:**

- Completion notes link the design spec, this plan, final implementation evidence, and focused verification commands.
- The task completion tracker marks `terminal-context.05` complete only after all acceptance-critical checks pass.

**Required Evidence:**

- The final verification commands in this plan pass or documented runtime/manual acceptance remains explicitly user-owned.
- `git diff --check` passes.

**Implementation Guidance:**

- Keep completion notes factual and evidence-based.
- Include manual running-app acceptance as user-owned if not executed by the implementer.

**Allowed Freedom:**

- If repo completion conventions have changed, follow the current completion file format.

**Do Not Change:**

- Do not update unrelated task statuses.
- Do not claim manual UX acceptance unless it was actually performed.

**Replan If:**

- Any `.05` exit criterion cannot be verified with the implemented behavior.

## Final Verification

Run the acceptance-critical checks after all tasks are complete:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNvimTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests
sh -n Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh
ruby -c Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux
scripts/ibudo-tmux-smoke.sh
nvim --headless -u NONE -i NONE -n -S scripts/ibudo-nvim-smoke.lua +qa
git diff --check
```

If `RuntimeLaunchBootstrapNavigationTests.swift` is not created, replace that selector with the final focused selector that proves broker behavior.

Run scoped exclusion scans outside docs/spec files:

```sh
rg -n "smart-splits|vim-tmux-navigator|@pane-is-vim" Ibudo/tool-integrations Ibudo/Navigation Ibudo/Nvim Ibudo/Tmux Ibudo/RuntimeLaunchBootstrap.swift Ibudo/PaneActionRuntimeHandlers.swift Ibudo/PaneActionRuntimeAvailability.swift Ibudo/PaneActionRuntimeDispatch.swift SwiftPMTests/IbudoCoreSwiftPMTests SwiftPMTests/IbudoCommandsSwiftPMTests IbudoTests/RuntimeLaunchBootstrapNvimTests.swift IbudoTests/RuntimeLaunchBootstrapTmuxTests.swift scripts
rg -n "navigation\\.move|tool\\.tmux\\.move|tool\\.nvim\\.move" Ibudo/tool-integrations Ibudo/Navigation Ibudo/Nvim Ibudo/Tmux Ibudo/RuntimeLaunchBootstrap.swift Ibudo/PaneActionRuntimeHandlers.swift Ibudo/PaneActionRuntimeAvailability.swift Ibudo/PaneActionRuntimeDispatch.swift SwiftPMTests/IbudoCommandsSwiftPMTests IbudoTests/LocalControlEndpointTests.swift scripts
rg -n "copy-mode|resize-pane|select-pane -l|last-pane|split-window|kill-pane|new-window|new-session" Ibudo/tool-integrations Ibudo/Navigation Ibudo/Nvim Ibudo/Tmux Ibudo/RuntimeLaunchBootstrap.swift scripts
```

Expected scan evidence:

- No production dependency on third-party pane-navigation plugins.
- No new user-facing navigation action or helper navigation allowlist outside existing `pane.focus_*`.
- No implementation of deferred copy-mode, resize, previous traversal, wrapping, split creation, or kill-pane behavior.

Manual running-app acceptance remains user-owned unless explicitly performed during implementation:

- Load bundled `ibudo.nvim` and `ibudo-tmux` in a local Ibudo terminal.
- Verify navigation across nvim splits, tmux panes, and Ibudo panes in all four directions.
- Verify endpoint unavailable, stale helper, and no-adjacent-target behavior.
