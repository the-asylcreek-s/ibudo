# Tmux Substrate Spike Completion

Date: 2026-06-25

## Summary

Implemented an env-gated tmux substrate behind `IBUDO_TERMINAL_BACKEND=tmux`.

- Added non-destructive terminal host release without destroying live terminal state.
- Added a tmux command runner, session coordinator, and tmux-backed runtime adapter.
- Wired backend selection through launch bootstrap.
- Released hidden terminal host views when app-managed workspace tab visibility changes.
- Added bounded tmux text capture and terminal-runtime trace events.
- Kept default app launch on Ghostty unless the tmux backend is explicitly requested.

## Runtime Evidence

Debug app build:

```sh
just build-debug-app
```

Result: build succeeded.

Tmux-backed launch used LaunchServices with the user launch environment:

```sh
launchctl setenv IBUDO_TERMINAL_BACKEND tmux
open -n ~/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app
```

Observed tmux state:

```text
tmux -L ibudo-spike list-windows -t ibudo-spike -F '#{window_id} #{pane_id} #{pane_pid} #{pane_current_command}'
@0 %0 81354 zsh
@1 %1 81427 zsh
@2 %2 81460 zsh
@3 %3 81522 zsh
@4 %4 88657 zsh
@5 %5 7557 zsh
@6 %6 8005 zsh
```

Memory sample from the tmux-backed run after tab navigation:

```text
IbudoDebug RSS: 137152 KB
tmux server RSS: 4320 KB
combined observed RSS: 141472 KB
```

Default backend comparison on the same restored local session:

```text
IBUDO_TERMINAL_BACKEND: unset
IbudoDebug RSS: 166640 KB
tmux -L ibudo-spike list-sessions: no server running
```

This is evidence from one local dev run, not a controlled benchmark. The restored session had seven panes by the time the final sample was taken.

Hidden-shell survival check:

```text
before %4 88657 zsh
IBUDO_TMUX_SURVIVAL_1782394679
hidden %4 88657 zsh
IBUDO_TMUX_SURVIVAL_1782394679
```

The marker remained in pane `%4` after app-level tab switching hid the host view, and the tmux pane PID stayed `88657`.

Hidden-pane capture check:

```sh
tmux -L ibudo-spike capture-pane -p -t %4 -S - -E - | rg 'IBUDO_TMUX_SURVIVAL_1782394679'
```

Result:

```text
IBUDO_TMUX_SURVIVAL_1782394679
```

Trace evidence came from:

```text
/Users/asyl/Library/Logs/IbudoDebug/runtime.trace.ndjson
```

Relevant observed trace events:

- `terminal.tmux.prepare` with `diagnostic.code=tmux_prepare_succeeded`
- `terminal.tmux.reattached` with stable `tmux.session_id`, `tmux.window_id`, and `tmux.pane_id`
- `terminal.tmux.host_released`
- `terminal.lifecycle.host_view_released`
- `workspace_tab.operation.navigate`

Cleanup:

```sh
launchctl unsetenv IBUDO_TERMINAL_BACKEND
tmux -L ibudo-spike kill-server
tmux -L ibudo-spike list-sessions
```

Result: `no server running on /private/tmp/tmux-501/ibudo-spike`.

## Recommendation

Do not design or commit to a full mux abstraction from this spike alone.

The spike proves that tmux can preserve hidden terminal state, reattach visible host views, expose bounded text capture, and reduce local RSS in one restored dev session. It does not yet prove product-ready behavior for native AppKit tab windows, multiple visible tmux clients, or a nonblocking process boundary.

Recommended next step: keep the tmux backend env-gated and run a narrow follow-up spike on multi-visible-pane behavior, process timeouts or async tmux execution, and controlled memory measurements before writing an ADR for a real mux layer.

## Verification

Passed:

```sh
just swiftpm-test
```

Result: 627 SwiftPM tests passed.

Passed:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeBootstrapTests
```

Result: 27 tests passed.

Passed:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests
```

Result: 15 tests passed.

Passed:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeClosePolicyTests
```

Result: 37 tests passed.

Passed:

```sh
just build-for-testing IbudoComponentTests
```

Result: test build succeeded.

Passed:

```sh
git diff --check
```

## Deferred

- Native AppKit tab-window visibility release remains outside this spike. The implemented release path is app-managed workspace tab visibility.
- The memory evidence should be repeated with a controlled pane count before using it for a product decision.
- `ProcessTmuxCommandRunner` is synchronous. Productizing the backend should add timeouts or move tmux execution off main-actor UI paths.
- The tmux backend remains env-gated and should stay out of the default launch path until the substrate decision is made.
