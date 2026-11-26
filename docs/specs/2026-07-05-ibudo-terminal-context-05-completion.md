# Ibudo Terminal Context 05 Completion Evidence

Date: 2026-07-05

Task: `terminal-context.05` Tool Pane Navigation And Helper Integration

Design: `docs/specs/2026-07-05-ibudo-terminal-context-05-design.md`

Plan: `docs/plans/2026-07-05-ibudo-terminal-context-05.md`

## Completed Scope

- Added pure core contracts for directional tool-pane navigation, result
  statuses, diagnostics, nvim navigation capabilities, and bounded tmux active
  window pane geometry.
- Extended tmux provider refresh to publish active-window geometry and zoom
  state, and added broker-callable tmux directional movement through argv-only
  `select-pane` with a fresh preflight before source movement.
- Extended registered nvim RPC with `tool.nvim.try_move` and
  `tool.nvim.focus_edge`, including Lua split movement, edge detection,
  identity validation, update acknowledgement, update-success reporting, and
  headless smoke coverage. Handled navigation responses no longer wait
  indefinitely on lifecycle update callbacks once nvim focus has moved.
- Extended nvim smoke coverage for handled `try_move` when lifecycle update
  never responds or exceeds the fallback deadline; the RPC still returns
  `ok=true`, `result="handled"`, and preserves moved nvim focus.
- Updated tmux navigation classification to use geometry and
  `activeWindowPanes` fallback when `clientIdentity` is unavailable, so source
  movement can still be detected when cached active pane IDs are stale.
- Added an app-owned navigation broker for existing `pane.focus_left`,
  `pane.focus_right`, `pane.focus_up`, and `pane.focus_down` actions.
- Preserved existing Bonsplit pane focus surfaces and routed navigation in
  order: nvim split, tmux pane, adjacent Ibudo pane, explicit outer edge.
- Added target-entry behavior for adjacent terminal panes: tmux edge-pane
  selection when geometry is sufficient and nvim incoming-edge focus when
  available. Target entry refreshes and preflights tmux provider state before
  choosing/selecting the edge pane, refreshes tmux provider state after
  mutation, and re-resolves target context before nvim edge focus after a
  successful tmux selection.
- Hardened direct async tmux movement so `moveTmuxPane` performs a fresh,
  geometry-normalized tmux preflight before `select-pane`, then uses the fresh
  effective active pane as both the select target and post-move comparison
  baseline.
- Preserved local-control boundaries: existing `pane.focus_*` action requests
  remain validated through target resolution, and helper navigation actions were
  not added to the allowlist.
- Added bounded navigation diagnostics for handled, unhandled, unavailable,
  rejected, and failed outcomes.
- Added helper documentation for app-owned navigation and non-mutating helper
  setup.

## Implemented Files

- `IbudoCore/TerminalContext/ToolPaneNavigationContracts.swift`
- `IbudoCore/TerminalContext/TmuxTerminalContextContracts.swift`
- `IbudoCore/TerminalContext/ResolvedTerminalContextContracts.swift`
- `Ibudo/Tmux/TmuxContextProvider.swift`
- `Ibudo/Tmux/TmuxRuntimeTraceRecorder.swift`
- `Ibudo/Nvim/NvimRPCClient.swift`
- `Ibudo/Nvim/NvimRuntimeTraceRecorder.swift`
- `Ibudo/Navigation/ToolPaneNavigationBroker.swift`
- `Ibudo/Navigation/ToolPaneNavigationTraceRecorder.swift`
- `Ibudo/PaneActionRuntimeHandlers.swift`
- `Ibudo/PaneActionRuntimeAvailability.swift`
- `Ibudo/PaneActionRuntimeDispatch.swift`
- `Ibudo/RuntimeLaunchBootstrap.swift`
- `Ibudo/LocalControl/` tests and command allowlist tests
- `Ibudo/tool-integrations/ibudo.nvim/`
- `Ibudo/tool-integrations/ibudo.nvim/README.md`
- `Ibudo/tool-integrations/ibudo-tmux/README.md`
- `scripts/ibudo-nvim-smoke.lua`
- `project.yml`
- Focused SwiftPM and component tests under `SwiftPMTests/` and `IbudoTests/`.

## Verification Commands

Core navigation and tmux contracts:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter TmuxTerminalContextSwiftPMTests
```

Results: passed during implementation review. The exact
`IbudoCoreSwiftPMTests/TmuxTerminalContextSwiftPMTests` filter selected zero
tests on this toolchain, so the executable suite selector was used for tmux
contract evidence.

Command/local-control boundaries:

```sh
swift test --filter LocalControlAllowlistSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
```

Results: passed; allowlist coverage kept `navigation.move`, `tool.tmux.move_*`,
and `tool.nvim.move_*` rejected, and endpoint coverage proved rejected helper
`pane.focus_*` requests did not dispatch or mutate focus/provider state.

Runtime navigation:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testPaneFocusLeftReturnsUnhandledAtBoundaryAndKeepsFocus
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNvimTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
```

Results: passed during implementation review and final regression rerun. The
latest `RuntimeLaunchBootstrapNavigationTests` run executed 17 tests with 0
failures. Coverage includes nvim handled short-circuiting, nvim edge to tmux
fallback, fresh tmux source preflight, tmux edge to Ibudo fallback, explicit
outer-edge unhandled results, target-entry tmux/nvim behavior, target-entry from
fresh preflight, target-entry tmux provider refresh, stale/rejected/failed source
non-mutation, bounded diagnostics, and tmux movement classification through
geometry/`activeWindowPanes` fallback when `clientIdentity` is unavailable.

Latest follow-up verification:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
```

Results: passed after the nvim handled-response and tmux classification fixes.
The latest orchestrator-confirmed rerun passed with 17
`RuntimeLaunchBootstrapNavigationTests` and 63 `RuntimeLaunchBootstrapTmuxTests`,
with 0 failures in both suites.

Helper checks:

```sh
sh -n Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh
ruby -c Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux
scripts/ibudo-tmux-smoke.sh
nvim --headless -u NONE -i NONE -n -S scripts/ibudo-nvim-smoke.lua +qa
```

Results: passed; tmux syntax and lifecycle smoke checks exited zero, and latest
nvim smoke exited zero. The nvim smoke covered registration, open-file, fallback
safety, try-move handled/edge, handled try-move with rejected lifecycle update,
handled try-move with a stalled lifecycle update, focus-edge handled/edge,
update acknowledgement, and malformed RPC rejection. It still prints bounded
stale/unavailable diagnostics for negative cases.

Whitespace and scope checks:

```sh
git diff --check
rg -n "smart-splits|vim-tmux-navigator|@pane-is-vim" Ibudo/tool-integrations Ibudo/Navigation Ibudo/Nvim Ibudo/Tmux Ibudo/RuntimeLaunchBootstrap.swift Ibudo/PaneActionRuntimeHandlers.swift Ibudo/PaneActionRuntimeAvailability.swift Ibudo/PaneActionRuntimeDispatch.swift SwiftPMTests/IbudoCoreSwiftPMTests SwiftPMTests/IbudoCommandsSwiftPMTests IbudoTests/RuntimeLaunchBootstrapNvimTests.swift IbudoTests/RuntimeLaunchBootstrapTmuxTests.swift scripts
rg -n "navigation\\.move|tool\\.tmux\\.move|tool\\.nvim\\.move" Ibudo/tool-integrations Ibudo/Navigation Ibudo/Nvim Ibudo/Tmux Ibudo/RuntimeLaunchBootstrap.swift Ibudo/PaneActionRuntimeHandlers.swift Ibudo/PaneActionRuntimeAvailability.swift Ibudo/PaneActionRuntimeDispatch.swift SwiftPMTests/IbudoCommandsSwiftPMTests IbudoTests/LocalControlEndpointTests.swift scripts
rg -n "copy-mode|resize-pane|select-pane -l|last-pane|split-window|kill-pane|new-window|new-session" Ibudo/tool-integrations Ibudo/Navigation Ibudo/Nvim Ibudo/Tmux Ibudo/RuntimeLaunchBootstrap.swift scripts
```

Results:

- `git diff --check` passed during task verification and latest follow-up
  verification.
- The third-party pane-navigation scan produced no output.
- The helper-navigation action scan produced only negative allowlist assertions
  in `LocalControlAllowlistSwiftPMTests.swift`, where those action IDs are
  explicitly rejected.
- The deferred tmux operation scan produced only existing tmux smoke harness
  setup commands in `scripts/ibudo-tmux-smoke.sh`, such as temporary
  `new-session`, `new-window`, and `split-window` calls used to construct smoke
  test fixtures. No production implementation path was added for deferred
  copy-mode, resize, previous traversal, wrapping, split creation, or kill-pane
  behavior.

## Review Evidence

- Task 1 spec review: PASS. Quality review: PASS.
- Task 2 spec review: PASS after tmux active-pane targeting fix. Quality
  review: PASS.
- Task 3 spec review: PASS after focus-edge evidence was added. Quality review:
  PASS after restoring open-file diagnostics, waiting for nvim update
  acknowledgement, and improving focus-edge tie breaking.
- Task 4 spec review: PASS after tmux before/after verification and ambiguous
  target-entry rejection were added. Quality review: PASS after source failure
  non-mutation, endpoint diagnostics, and bounded tmux refresh waiting were
  added.
- Task 5 spec review: PASS after all four focus actions and stale window/source
  mismatch evidence were added. Quality review: PASS.
- Task 6 spec review: PASS. Quality review: PASS.
- Final integrated spec review: PASS. Final integrated quality review findings
  were fixed with fresh tmux source preflight, refreshed target-entry context,
  post-selection target tmux provider refresh, and bounded broker refresh waits.
- Follow-up fixes preserved handled nvim navigation after a successful window
  move even when the lifecycle update callback rejects, exposed lifecycle update
  success separately, and refreshed/preflighted tmux target-entry provider state
  before edge-pane selection.
- Latest follow-up fixes preserved handled nvim navigation after a successful
  window move even when lifecycle update never responds or exceeds the fallback
  deadline, while still attempting the update and exposing update success
  separately. Tmux source movement classification now falls back through
  geometry and `activeWindowPanes` when `clientIdentity` is unavailable, so stale
  cached active pane IDs do not hide source movement.
- Final P2 fixes hardened direct async tmux movement with a fresh,
  geometry-normalized preflight before `select-pane`, using the fresh effective
  active pane as target and baseline, and refreshed target-entry context after
  successful tmux selection before nvim edge focus.

## Manual Runtime Acceptance

Manual running-app acceptance was user-owned and user-reported after the latest
fixes. The implementer did not independently perform UI verification.

User-reported accepted behavior:

- Ibudo-to-tmux movement no longer stays trapped in tmux wrapping.
- nvim-in-tmux split movement works.
- nvim-in-tmux edge movement falls through to tmux movement.
- tmux edge movement falls through to adjacent Ibudo pane movement.

The local trace at `/Users/asyl/Library/Logs/IbudoDebug/runtime.trace.ndjson` and
the activity database, now at
`/Users/asyl/Library/Application Support/IbudoDebug/server.sqlite`, corroborated:

- `2026-07-05T23:15:46.557Z` and `2026-07-05T23:15:54.778Z` recorded
  `navigation.handled.nvim_split` for `nvim-55204-114189222`.
- `2026-07-05T23:15:47.761Z` recorded nvim `tool_edge`, followed by
  `navigation.handled.tmux_pane` to tmux pane `%9` at
  `2026-07-05T23:15:47.915Z`.
- `2026-07-05T23:15:52.246Z` and `2026-07-05T23:15:53.142Z` recorded tmux
  movement between `%10`/`zsh` and `%8`/`nvim`.
- `2026-07-05T23:16:32.055Z` recorded tmux `%9`/`zsh` `tool_edge`, followed by
  `navigation.handled.ibudo_pane` to `pane-2` at
  `2026-07-05T23:16:32.065Z`.
- Since `2026-07-05T23:10:00Z`, persisted activity contained only three
  `navigation.unhandled.outer_edge` rows, ending at
  `2026-07-05T23:11:13.352Z`, and zero persisted stale-context failures.

The trace also showed transient nvim lifecycle `context_generation_mismatch`
responses around successful split movement. These matched the designed recovery
path: the first `tool_context.nvim.update` was rejected with stale generation,
`context.current` refreshed the helper generation, and the retried
`tool_context.nvim.update` succeeded immediately afterward.

## Deferred Scope

- Default helper keybindings, copy-mode bindings, resize, wrapping, previous
  traversal, split creation, kill-pane behavior, and remote helper calls remain
  out of scope.
- No third-party pane-navigation plugin dependency was added.
