# terminal-context.03 Completion Evidence

Date: 2026-07-04

Implemented `terminal-context.03: tmux Context And Palette Actions` as a
bounded tmux context provider, identity helper, and command-palette switching
workflow for local Ibudo terminal panes.

## Scope Completed

- Added a bundled, manually loadable `ibudo-tmux` helper that reports only
  bounded tmux identity through local control.
- Added local-control lifecycle payloads for tmux identity register, update,
  heartbeat, and unregister without granting the helper tmux query or action
  authority.
- Added pure tmux terminal-context contracts for sessions, windows, panes,
  active state, current command, current path, pane pid, diagnostics, and client
  proof identity.
- Added direct tmux query parsing and failure classification for display,
  session, window, pane, and client rows.
- Added tmux identity storage and provider freshness handling scoped to local
  Ibudo terminal panes.
- Added resolved-context precedence so fresh tmux active-pane cwd participates
  below nvim context and above shell/requested fallback context.
- Added command actions and root-search rows for tmux session, window, and pane
  switching with payload validation and current-provider target checks.
- Added runtime execution for tmux switching through bounded argv, off the main
  actor, with provider refresh after success and guarded palette reopen after
  failure.
- Added cleanup so closed panes, destroyed panes, and closed workspace tabs
  remove tmux provider and identity state.
- Added bounded diagnostics and Copy Action Context tmux output without terminal
  buffers, raw tmux command output, arbitrary environment, credentials, or full
  repo root paths.
- Hardened helper update replacement so changed `TMUX`, `TMUX_PANE`, or proof
  values replace pane-scoped identity while heartbeat and unregister remain
  instance-guarded.
- Switched helper tty proof to pane-tty client matching, requiring fresh
  unambiguous current client proof before recording session rows or enabling
  tmux session switching.
- Omitted session rows and session switching when current client proof is
  missing, mismatched, or ambiguous, even if a previous provider had a proven
  client target.
- Preserved valid long local cwd values at construction and decoding while
  still omitting empty, relative, or control-character cwd candidates.
- Preserved available tmux provider details when pane cwd rows are invalid
  while omitting invalid cwd candidates from `tmux_active_pane` resolution.
- Stopped helper identity fallback from publishing fresh `tmux_active_pane`
  cwd unless the display target is tied to proven client proof or the immediate
  post-session-switch preferred client target.
- Invalidated only the tmux provider for a pane when tmux identity changes,
  leaving unrelated nvim provider state intact.
- Added focused SwiftPM and component tests across contracts, local control,
  resolver/store behavior, command actions, root search, runtime switching, and
  trace bounds.

## Catalog Criteria

| Criterion | Evidence |
| --- | --- |
| Tmux provider contracts include bounded session, window, pane, active-state, current-command, current-path, and pane-pid fields. | `TmuxTerminalContextContracts` defines bounded snapshots, diagnostics, selectable rows, active fields, and client identity values with SwiftPM coverage. |
| `ibudo-tmux` can register, update, heartbeat, and unregister bounded identity. | The helper resource, local-control envelope support, endpoint handling, allowlist entries, and helper smoke script cover the identity lifecycle only. |
| Tmux identity hints are scoped to local Ibudo terminal panes. | Runtime identity registration requires addressed local terminal panes and removes identity/provider state when panes close. |
| Direct tmux parsing and failure classification are covered. | Focused tests cover malformed rows, missing socket identity, no-server, missing target, timeout, parse failure, stale hints, and command failure states. |
| Fresh tmux active-pane cwd participates in resolved context with correct precedence. | Resolver tests cover tmux precedence below nvim and above shell/requested context. |
| Stale, invalid, missing, and failed tmux state degrade safely. | Provider-store and runtime tests prove stale or unavailable tmux providers do not block terminal use or fallback context. |
| Palette rows can switch tmux session, window, and pane. | Command and runtime tests cover session, window, and pane payloads, target validation, and tmux runner argv. |
| Tmux actions validate payloads, verify current provider state, run asynchronously, and refresh after success. | Runtime tests cover malformed/out-of-scope payload refusal, stale-provider refusal, nonblocking execution, success refresh, and closed-pane success guards. |
| Diagnostics remain bounded. | Trace and Copy Action Context tests cover bounded tmux diagnostics, stable diagnostic codes, and no full repo root path exposure. |

## User UI Evidence

Manual running-app tmux acceptance remains user-owned for this task. The
implementation is ready for that pass, but no screenshot or recording artifacts
are committed.

Manual signoff still needs these running-app checks:

- Load the bundled `ibudo-tmux` helper in a local Ibudo terminal pane inside a
  tmux client.
- Confirm command palette/root-search rows show current tmux sessions, windows,
  and panes for that focused terminal.
- Switch tmux session, window, and pane from Ibudo and confirm the tmux client
  changes target.
- Confirm stale, missing, or failed tmux state degrades to lower-precedence
  terminal context without exposing raw command output or environment details.

## Verification

Implementation verification covered pure contracts, local-control envelopes,
command actions, root search, runtime switching, and trace bounds:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter TmuxTerminalContextSwiftPMTests
swift test --filter TmuxRootSearchSourceSwiftPMTests
swift test --filter BuiltInShellActionsSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
ruby -c Ibudo/tool-integrations/ibudo-tmux/ibudo-tmux
scripts/ibudo-tmux-smoke.sh
git diff --check
just generate
git diff --no-index --check /dev/null docs/plans/2026-07-03-ibudo-terminal-context-03.md
git diff --no-index --check /dev/null docs/specs/2026-07-03-ibudo-terminal-context-03-design.md
git diff --no-index --check /dev/null docs/specs/2026-07-03-ibudo-terminal-context-03-completion.md
```

Recorded results:

- `swift test --filter IbudoCoreSwiftPMTests`: 113 tests passed.
- `swift test --filter TmuxTerminalContextSwiftPMTests`: 8 tests passed.
- `swift test --filter TmuxRootSearchSourceSwiftPMTests`: 8 tests passed.
- `swift test --filter BuiltInShellActionsSwiftPMTests`: 8 tests passed.
- `swift test --filter IbudoCommandsSwiftPMTests`: 303 tests passed.
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests`: 36 tests passed.
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests`: 14 tests passed.
- `just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests`: 80 tests passed.
- `ruby -c Ibudo/tool-integrations/ibudo-tmux/ibudo-tmux`: syntax OK.
- `scripts/ibudo-tmux-smoke.sh`: passed.
- `git diff --check`: clean.
- `just generate`: passed.
- Plan, design, and completion doc `git diff --no-index --check` commands:
  clean, with no whitespace diagnostics.

Subagent review results:

- Spec adherence review: PASS.
- Quality review: PASS.

## Evidence Map

- Design: `docs/specs/2026-07-03-ibudo-terminal-context-03-design.md`.
- Plan: `docs/plans/2026-07-03-ibudo-terminal-context-03.md`.
- Helper resource: `Ibudo/tool-integrations/ibudo-tmux/`.
- Helper smoke: `scripts/ibudo-tmux-smoke.sh`.
- Core tmux contracts: `IbudoCore/TerminalContext/TmuxTerminalContextContracts.swift`.
- Provider, identity registry, runner, and trace recorder: `Ibudo/Tmux/`.
- Local-control lifecycle handling: `Ibudo/LocalControl/` and
  `IbudoCommands/LocalControl/`.
- Command descriptors, handlers, and root search: `IbudoCommands/Tmux/` and
  `IbudoCommands/RootSearch/TmuxRootSearchSource.swift`.
- Runtime wiring: `Ibudo/RuntimeLaunchBootstrap.swift`.
- Resolver/store precedence: `IbudoPaneRuntime/TerminalContext/`.
- SwiftPM and component coverage: `SwiftPMTests/` and `IbudoTests/`.

## Deferred Scope

- Full helper-originated tmux action dispatch remains `terminal-context.05`.
- nvim trusted file routing remains `terminal-context.04`.
- Terminal close, paste, focus, layout, and session persistence behavior remain
  unchanged except for tmux provider cleanup on pane close.
