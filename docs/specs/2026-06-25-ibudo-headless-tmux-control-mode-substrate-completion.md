# Headless tmux Control-Mode Substrate Completion

Date: 2026-06-25

## Status

Implemented an environment-gated `tmux-control` terminal backend for the spike.

The implementation is compiled and covered by new SwiftPM tests, but runtime app proof is unresolved because the local debug app currently stops in dyld before project code runs.

## Implemented

- `IBUDO_TERMINAL_BACKEND=tmux-control` selects `TmuxControlTerminalRuntimeAdapter`.
- The backend creates an isolated tmux server on socket `ibudo-control-spike`.
- tmux control-mode records are parsed into typed records.
- A process bridge owns `tmux -C attach-session`, parses stdout, writes commands, reports typed failures, and cancels subscriptions.
- A coordinator maps `PaneContentID` to tmux session/window/pane IDs, creates one tmux window per pane, captures text, resizes panes, closes mapped windows, and stops/kills the owned server when idle.
- The visible host view is an AppKit text view, not Ghostty and not a visible `tmux attach-session` client.
- The host view forwards typed literal text and basic named keys to tmux via `send-keys`.
- The adapter stores control-mode output in a bounded screen buffer and refreshes that buffer from coordinator `capture-pane` results.
- The coordinator checks bridge health before reusing an existing control client.

## Evidence

Build and compile checks:

- `swift build`: passed.
- `swift build --build-tests`: passed.
- `just build-for-testing IbudoComponentTests`: passed.
- `just build-debug-app`: passed after the final review fixes.
- `git diff --check`: passed.

Earlier before the final review fixes:

- Direct `swift test`: passed once with 674 tests in 66 suites.
- Focused tmux-control SwiftPM suites passed.
- `just build-debug-app`: passed.
- `just focused-test IbudoComponentTests ...TerminalRuntimeBootstrapTests` built but hung after `Testing started`.

After the final review fixes:

- Focused `swift test --filter TmuxControlTerminalRuntimeAdapterSwiftPMTests` built, then the SwiftPM helper blocked while loading the test bundle in dyld before test execution.
- The sample showed `swiftpm-xctest-helper` under `NSBundle loadAndReturnError` / `dyld4::APIs::dlopen`.
- No assertion failure was observed after the final fixes.

Manual tmux control-mode proof:

- A direct `tmux -L ibudo-control-spike -C attach-session` transcript emitted `%output` records.
- `send-keys -t %0 "echo CONTROL_OK" C-m` produced external capture containing `CONTROL_OK`.
- `list-panes` reported `ibudo-control-spike:@0:%0:120x40:zsh:0/50000`.
- The direct tmux server RSS sample was about 4176 KB.

App runtime proof:

- `launchctl setenv IBUDO_TERMINAL_BACKEND tmux-control` was set.
- Signed `IbudoDebug.app` verified as valid on disk.
- Launching `IbudoDebug.app` did not create an `ibudo-control-spike` tmux server.
- Sampling the launched app showed it parked at `_dyld_start` with a tiny footprint, before project code ran.
- No reliable app screenshot, input proof, resize proof, or app memory comparison was possible from that state.

Cleanup:

- No `ibudo-control-spike` tmux server was left running.
- No `IbudoDebug` or SwiftPM helper process was left running.

## Remaining Risk

- The control backend is still a spike behind `IBUDO_TERMINAL_BACKEND=tmux-control`.
- App-level acceptance is blocked by the local dyld launch issue, not by observed tmux-control behavior.
- `captureText` remains a synchronous API; it returns the current buffer immediately and refreshes from tmux capture asynchronously.
- Key input currently covers literal text, Enter, Tab, and Backspace. Full terminal key semantics are not complete.

## Recommendation

Keep the backend as an opt-in spike and use it to continue runtime proof once the local debug app/test runner dyld issue is resolved. Do not write a tmux-backed mux ADR yet; the spike has compile and direct tmux protocol evidence, but not app-level UX, memory, and screenshot evidence.
