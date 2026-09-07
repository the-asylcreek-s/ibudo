# Remote Tmux And Neovim Context Bridge Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Resolve remote tool context and route explicit tool actions through the owning SSH helper.

**Architecture:** The helper owns private ingress, registration capabilities, remote adapters and tool execution. Swift validates generation-bound snapshots, publishes separate remote providers, and routes typed actions through the owning capability session.

**Tech Stack:** Go helper, Swift actors and provider stores, Lua Neovim adapter.

**Source Spec:** `docs/specs/2026-06-02-ibudo-task-catalog.md`, terminal-context.06; `docs/architecture-decisions/33-remote-tmux-and-nvim-tool-bridge.md`.

## 1. Helper bridge

Modify `RemoteHelpers/ibudo-remote/` and its tests. Configure bridge identity through authenticated control stdio; use private owner-only ingress and bounded typed registration, context update, heartbeat, unregister and current-context requests. Bind capability session, pane, connection, instance and tool generations. Reject replay, unknown fields/methods, excessive sizes, expired capabilities and cross-generation requests. Publish bounded snapshots without RPC/socket paths. Execute allowlisted tmux selection and Neovim file-open modes through remote-only adapters. Install versioned integration assets atomically with integrity verification; leave user configuration untouched. Failure must preserve native terminal/tool operation.

Evidence: `just remote-helper-test`, helper permissions/lifecycle/protocol/action tests and adapter smoke checks. Replan if existing framing cannot isolate bridge failure from trusted shell cwd.

## 2. Swift transport and lifecycle

Create core bridge wire types; modify `IbudoTerminalRuntime/SSH/` and focused SwiftPM tests. Configure and validate snapshots against the live helper session, carry local receive freshness, bound pending work, and clear registrations and actions on lifecycle termination. Preserve existing cwd framing. Expose a narrow registry callback and typed action API to the app.

Evidence: focused `IbudoTerminalRuntimeSwiftPMTests` and core bridge tests covering replacement, stale events/actions, malformed input and independent cwd behavior. Split only cohesive transport responsibilities if file length requires it.

## 3. Resolved context

Modify `IbudoPaneRuntime/TerminalContext/TerminalContextProviderStore.swift`, resolver and core resolved contracts; add focused SwiftPM tests. Keep remote providers separate from local providers. Resolve fresh remote Neovim, tmux, trusted shell, requested cwd in that order. Include locality, session, connection and tool generation in context identity. Do not persist live registrations. Remote paths never enter local file services.

Evidence: precedence, freshness, equal-path generation changes, restore and local-provider separation tests. Replan if pane lifecycle cannot establish current ownership.

## 4. App actions and wiring

Modify app runtime bindings, `IbudoCommands/` and relevant tests. Publish remote snapshots, enumerate explicit remote palette targets and dispatch typed requests through the helper. Revalidate captured registration identity before and after dispatch. Context equality includes the typed target. No directional, generic app action or local endpoint forwarding is added.

Evidence: remote palette/action routing tests, stale action rejection and app build. Use IbudoDebug runtime interaction where a configured SSH target is available.

## Final verification

Run focused SwiftPM tests for the changed contracts, resolver, runtime and actions; helper tests and race checks; `just generate`; `swiftlint lint --no-cache --only-rule file_length`; `just remote-helper-sync` and `just remote-helper-verify`; app build using shared DerivedData. Xcode tests use coverage disabled and serial workers via existing recipes. Check `git diff --check`, generated membership and forbidden method boundaries. Report automated evidence separately from any unavailable live SSH acceptance. Do not commit. Do not expand into remote file panes, composer, remote Git or tool movement.

## Verification results

- Final focused SwiftPM run: 146 tests in 14 suites passed, including bridge, registry ordering, Go wire fixture, resolver, actions, SSH cwd/transport and file-watcher rerun.
- Full SwiftPM run: 2,764 tests; one failure in `LocalFileWatchServiceSwiftPMTests.stopIsIdempotentAndFinishesStream`. That suite passed in the isolated final run. No file-watcher implementation changes were made.
- Uncached Go race suite: all six packages passed. Real Neovim RPC edit/vertical/horizontal splits and real tmux selection passed without skips.
- Canonical Neovim plugin registered through installed remote adapter, reporter CLI and authenticated private ingress while the local socket was deliberately invalid.
- Replay, expiration, malformed/nested duplicate messages, bounded snapshot admission, cwd flood isolation, stalled-client capacity, and deployment permissions/symlink checks passed.
- `just remote-helper-sync`, source bundle verification, final debug app build and built-app helper bundle verification passed.
- Repository SwiftLint `file_length`: exit 0, no serious violations. `git diff --check` passed.
- Live SSH UI verification was subsequently performed in IbudoDebug against the user-authorized lasyl-book target; details follow. No commits were made.


## Live verification and diagnostics follow-up

- Added typed, bounded `remote_tool` traces for configure, registration/context changes, expiry/invalidation, snapshot rejection, and native actions. The app recorder whitelists enum/count/duration fields and discards paths, identities, sockets, credentials, and payloads. Heartbeat-only events are sampled.
- Two Xcode component trace-redaction tests passed. The focused Swift bridge/resolver/diagnostics run passed 85 tests; the subsequent retained-revision diagnostic regression run passed 18 tests. Repository file-length lint passed with no errors.
- Live Neovim 0.12.5 exposed a detached-core foreground bug. The helper now verifies the attached terminal UI process against the core parent and user before selecting context. A real PTY regression passes; headless and unrelated UI processes remain unavailable.
- Live tmux 3.7c exposed the noninteractive SSH PATH difference. Native tmux actions now use the existing PATH, with fixed Homebrew executable fallbacks. Regression and actual tmux action tests passed.
- In the rebuilt app, remote Neovim became the CWD source, and palette edit/vertical/horizontal split actions were exercised. Remote tmux pane selection changed the actual active pane and emitted a successful action trace. Resolver traces show `nvim_plugin`, `tmux_active_pane`, and trusted `ssh_remote` sources with remote resolution true and local resolution false.
- Pausing the disposable editor allowed its heartbeat to expire. A previously captured palette action then reported unavailable/stale; resuming the editor produced a new registration. Exiting/detaching tools removed their palette actions while the native SSH shell remained usable. SSH reconnect produced owning-ended invalidation and fresh configuration.
- Helper bundle source and built-app verification passed. Adapter refresh after replacing a running development helper required reconnect; the refreshed adapter digest matched the newly embedded asset.
- Sanitized evidence is retained under `.build/verification/terminal-context-06-live-traces.ndjson` and `.build/verification/terminal-context-06-live-context-sources.json`. Go foreground/race evidence is in `.build/verification/terminal-context-06-nvim-foreground-tests.log`; app build evidence is in `.build/terminal-context-06-live-rebuild.log`.

- Nested-tool boundary: an existing tmux server does not automatically inherit client environment, and an already-running shell cannot gain new wrapper functions. Explicit `ibudo-tmux new-session` now provisions a scoped, ephemeral channel-file reference and installed launcher. The real existing-server regression and live IbudoDebug nested-Neovim workflow passed. Attach and `new-session -A` must not overwrite a shared session with another SSH client's channel; nested Neovim remains unavailable when no valid scoped adapter environment is present.

- Live nested verification: `ibudo-nvim --clean` launched by name inside the new tmux session, both provider capabilities appeared, and a palette vertical split succeeded. Native Ctrl-W l/h moved between Neovim windows. Terminating only the owning helper transport removed bridge actions while native Neovim movement and the surrounding SSH/tmux shells continued working.
- Rapid detach/reattach reproduced duplicate tmux reporters. The helper now rejects a second live registration for the same socket/client; duplicate reporters exit immediately. A real PTY regression verifies one unchanged current registration. Final uncached Go race suite passed all six packages: `.build/verification/terminal-context-06-final-helper-tests.log`.

- Final verification: reviewed helper changes passed the full uncached Go race suite; final IbudoDebug build, source/built-app bundle checks, repository file-length lint, and whitespace checks passed. The final remote helper SHA-256 matched the bundled binary after normal bootstrap. Captured 113 whitelisted bridge trace spans, including transport-loss invalidation of both providers.
- Cleanup: test editor files and both disposable tmux sessions were removed; the preexisting tmux session remained. All test SSH/helper processes ended. The temporarily changed lasyl-book profile address was restored to its original value. No commits were made.

## Tmux navigation and presentation correction

- Reproduced the reported failure in IbudoDebug against lasyl-book: selecting a pane in another session emitted action_completed while the owning client stayed in its original session. Selection now switches the exact owning client to a fully qualified target and verifies that client's session/window/pane with list-clients. Real tests cover independent clients, active-pane clients, linked windows and detached rejection.
- The first corrected live action exposed a second failure: the helper's locale differed from the interactive shell. Under C locale with TMUX unset, tmux replaced tab delimiters with underscores. Explicit tmux -u now makes monitoring and action output deterministic. The real regression failed before the flag and passed afterward in both client modes.
- Remote palette presentation now follows the local pattern: short pane/window/session names, separate Current pane or Pane N in window subtitles, Switch as the primary action, all sessions, windows in the current session and panes in the current window. Optional subtitles retain strict bounds and backward decoding compatibility.
- Helper action errors now retain only eight allowlisted diagnostic codes; arbitrary payload details remain discarded. Temporary diagnostic substitutions were removed.
- Final live IbudoDebug verification on lasyl-book succeeded for session selection, movement to the other visible pane, and window selection. Remote list-clients state and screenshots confirmed actual navigation. All three emitted action_completed/succeeded traces, retained in .build/verification/terminal-context-06-final-navigation-traces.ndjson.
- Final uncached Go race suite passed all six packages (.build/verification/terminal-context-06-utf8-helper-tests.log). Focused presentation and action checks passed 28 Swift tests; response diagnostics passed two tests. Independent reviews, final Debug build, source/built-app helper verification, repository file-length lint and whitespace checks passed.
- Both disposable navigation sessions and the test SSH connection were removed. The user's existing sessions and current lasyl-book profile address were preserved. Updated IbudoDebug remains installed; no commits were made.

## Remote palette lifetime and naming correction

- Reproduced remote rows disappearing after editing a query in a long-open palette for both Neovim and tmux. The traces showed accepted provider refreshes throughout, but palette.search returned zero results; reopening immediately restored rows. Search reused the opening context's frozen provider receipt, which expired after 15 seconds.
- Searches now overlay fresh provider data for the captured pane and the same remote capability session/connection. Logical provider changes refresh displayed rows and their dispatch context; heartbeat-only updates do not rebuild the palette. Missing, expired, or replaced connections remain unavailable. A palette opened before any bridge identity exists still requires reopening to capture that identity.
- Neovim rows use a filename title, remote parent-path subtitle, and the local Current Window/Vertical Split/Horizontal Split action wording. Tmux titles match local Switch to tmux wording, with Remote in the subtitle. Search still matches remote, neovim, nvim and file paths.
- Live Debug verification kept one palette open beyond the original expiry limit, searched Neovim and tmux successfully, and opened a remote file from that aged palette. A newly created disposable tmux window appeared without editing the query or reopening and dispatched successfully. Evidence: .build/verification/terminal-context-06-palette-expiry-before.ndjson and terminal-context-06-palette-refresh-after.ndjson.
- Focused freshness/action coverage passed 18 tests in three suites; naming/search coverage passed four tests. Independent review, final Debug build, file-length lint and whitespace checks passed. Disposable verification files/session were removed; the user's original tmux/Neovim test session was preserved. No commits were made.
