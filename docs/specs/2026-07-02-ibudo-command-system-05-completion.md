# Ibudo Command System 05 Completion

Date: 2026-07-02

Task: `command-system.05` Local App Control Endpoint

## Completed Scope

- Added the helper-only local control protocol models, canonical handle and selector parsing, source validation, JSON response envelopes, helper discovery records, and probe classification in `IbudoCommands/LocalControl`.
- Added the explicit `.05` helper action allowlist and stable dispatcher-result mapping for action success, unavailable actions, invalid payloads, confirmation-required results, unknown actions, and internal failures.
- Added the app-owned local control runtime identity, target resolver, dispatch bridge, discovery store, Unix-domain socket server, endpoint runtime, peer-UID rejection, lifecycle cleanup, and bounded runtime traces under `Ibudo/LocalControl`.
- Wired runtime startup so endpoint failures degrade through startup traces and do not block app or terminal launch.
- Wired helper dispatch through the existing command-routing runtime with `ActionDispatchConfirmation.none`, `source = "local_control"`, no command-palette usage recording, and the normal session persistence observer.
- Added freshness invalidation for durable session actions and descriptor-marked session mutations, including `workspace_tab.select`.
- Routed local-control addressed `workspace_tab.*` and `ssh.new_pane` dispatch through the resolved action context owner instead of silently using selected runtime state.
- Injected helper environment identity into initial, restored, and later terminal-like panes launched after endpoint startup: `IBUDO_SOCKET_PATH`, `IBUDO_APP_BOOT_ID`, `IBUDO_WORKSPACE_ID`, `IBUDO_WORKSPACE_TAB_ID`, `IBUDO_PANE_ID`, and `IBUDO_PANE_INDEX`.
- Preserved tab, pane, and pane-index environment values when the endpoint is disabled or degraded, and omitted socket, boot, and workspace identity when no endpoint is available.
- Added `IBUDO_APP_BOOT_ID` to restore environment sanitization.
- Published endpoint capability strings separately from allowlisted action IDs, including `action.run` and `action.availability`.
- Preflighted unknown and non-allowlisted actions before target resolution so they return stable `unknown_action` and `action_unavailable` envelopes.
- Validated helper origin freshness independently from explicit action targets, preserving selector fallbacks as insufficient origin proof.
- Returned `stale_target` for syntactically valid explicit handles that no longer resolve while keeping selector no-match as `target_not_found`.
- Preserved recently focused origin panes through the production focus transition path for the `.04` two-second directional-focus freshness window.
- Matched the `.04` JSON success envelope by encoding payloads under top-level `data` and canonical target handles under top-level `target`.
- Added a helper-facing discovery probe factory with environment-first socket probing and private discovery-record fallback defaults in `IbudoCommands`.

## Deferred Scope

- Public `ibudo` binary, parser, completions, packaging, shell help, and human CLI output remain owned by `command-system.06`.
- Durable event streams, CLI diagnostics snapshots, nvim registration, tmux context, file routing, remote SSH helper calls, terminal byte streaming, and browser automation remain outside `.05`.

## Verification

- `swift test --filter IbudoCommandsSwiftPMTests` passed with 259 tests.
- `just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests` passed with 60 tests.
- `just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeBootstrapTests` passed with 27 tests.
- `just focused-test IbudoComponentTests IbudoComponentTests/SessionRestorePlannerTests` passed with 45 tests.
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests` passed with 103 tests.
- `just build-debug-app` passed.

## Review Evidence

- Spec-adherence review of the Task 5 blocker fixes reported clean.
- Quality review found stale `workspace_tab.select` freshness; implementation now uses the session persistence durable-action boundary plus descriptor session mutations, and `LocalControlEndpointTests.testRuntimeContextGenerationAdvancesAfterLocalControlWorkspaceTabSelect` covers the real local-control dispatch path.
- Final spec review found addressed endpoint-owned app requests skipped pane freshness and real stale socket cleanup had no liveness PID. `LocalControlEndpointTests.testEndpointOwnedPaneAddressRequiresFreshness` and `testDefaultStaleCleanupUsesDiscoveryRecordPIDForOwnedSocket` now cover those paths; the reviewer re-check reported clean.
- Five blind reviewers reviewed the final implementation against the `.05` plan/design and imported `.04` envelope contract; all five reported clean.
