# Ibudo Tmux Plugin Context Completion Evidence

Date: 2026-07-04

Task: `ibudo-tmux` plugin context productization

Design: `docs/specs/2026-07-04-ibudo-tmux-plugin-context-design.md`

Plan: `docs/plans/2026-07-04-ibudo-tmux-plugin-context.md`

## Completed Scope

- Extended local-control tmux lifecycle payload decoding to accept bounded explicit plugin facts while preserving the legacy `TMUX` payload.
- Kept plugin lifecycle requests scoped to helper source validation and kept helper-originated `tool.tmux.*` actions disallowed.
- Added a real tmux plugin entrypoint with direct `run-shell -b` loading, TPM root-file compatibility, option defaults, startup surface probing, idempotent hook install, disabled reload cleanup, bootstrap, heartbeat, and unregister behavior.
- Added a Ruby helper CLI plus compatibility wrapper, with bounded request construction and local-control socket timeout handling.
- Added disposable tmux smoke coverage for headless plugin load, unsupported surfaces, idempotent hooks, disabled hook cleanup, bootstrap mapping, multi-client isolation, fallback heartbeat, endpoint-unavailable shutdown, recovery, and hung local-control sockets.
- Added cwd-sensitive tmux preflight before Open Local File Preview, command palette/context-copy paths, and local-control `context.current` reads.
- Preserved nonblocking `currentActionContext()` behavior outside those cwd-sensitive entrypoints.
- Added bounded tmux lifecycle rejection traces for malformed identity and instance-mismatch paths.
- Moved `RuntimeLaunchBootstrapSnippetsTests.swift` out of component tests and into integration tests because it imports `IbudoDebug`.
- Documented manual loading and options in `Ibudo/tool-integrations/ibudo-tmux/README.md`.
- Verified `tool-integrations/ibudo-tmux` is copied into the debug app bundle with executable bits preserved.

## Deferred Scope

- No `terminal-context.05` directional edge navigation.
- No helper-originated `tool.tmux.*` action execution.
- No status-line polling or `status-right` mutation.
- No mutation of user tmux, TPM, shell, Home Manager, or Nix configuration.
- No remote SSH tmux behavior.
- Running-app UI acceptance remains user-owned.

## Implemented Files

- `IbudoCommands/LocalControl/LocalControlEnvelope.swift`
- `IbudoCommands/FilePreview/FilePreviewActionHandlers.swift`
- `Ibudo/LocalControl/LocalControlEndpoint.swift`
- `Ibudo/LocalControl/LocalControlSocketServer.swift`
- `Ibudo/RuntimeLaunchBootstrap.swift`
- `Ibudo/Tmux/TmuxRuntimeTraceRecorder.swift`
- `Ibudo/tool-integrations/ibudo-tmux/README.md`
- `Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux`
- `Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux`
- `Ibudo/tool-integrations/ibudo-tmux/ibudo-tmux`
- `Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh`
- `Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh`
- `Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh`
- `scripts/ibudo-tmux-smoke.sh`
- Focused SwiftPM and component tests under `SwiftPMTests/` and `IbudoTests/`.
- `project.yml`

## Verification Commands

Command payloads, allowlists, shell-context formatting, and local-control envelopes:

```sh
swift test --filter IbudoCommandsSwiftPMTests
```

Result: passed; 305 tests.

Pane-runtime provider precedence and terminal context fallback:

```sh
swift test --filter IbudoPaneRuntimeSwiftPMTests
```

Result: passed; 158 tests.

Local-control endpoint behavior:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
```

Result: passed; 87 tests.

Tmux runtime preflight and context behavior:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
```

Result: passed; 53 tests.

Open Local File Preview cwd preflight behavior:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests
```

Result: passed; 21 tests.

Runtime trace coverage:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
```

Result: passed; 14 tests.

Disposable tmux plugin smoke:

```sh
scripts/ibudo-tmux-smoke.sh
```

Result: passed; printed `ibudo-tmux smoke passed`.

Debug app generation and build:

```sh
just generate
just build-debug-app
```

Result: passed.

Bundled plugin resource inspection:

```sh
find /Users/asyl/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/tool-integrations/ibudo-tmux -maxdepth 3 -type f | sort
test -x /Users/asyl/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/tool-integrations/ibudo-tmux/ibudo.tmux
test -x /Users/asyl/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/tool-integrations/ibudo-tmux/bin/ibudo-tmux
test -x /Users/asyl/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/tool-integrations/ibudo-tmux/ibudo-tmux
test -x /Users/asyl/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/tool-integrations/ibudo-tmux/scripts/sync.sh
test -x /Users/asyl/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
test -x /Users/asyl/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/tool-integrations/ibudo-tmux/scripts/unregister.sh
```

Result: passed; bundled files were `README.md`, `ibudo.tmux`, `ibudo-tmux`, `bin/ibudo-tmux`, `scripts/sync.sh`, `scripts/heartbeat.sh`, and `scripts/unregister.sh`.

Source executable checks:

```sh
test -x Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
test -x Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux
test -x Ibudo/tool-integrations/ibudo-tmux/ibudo-tmux
test -x Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
test -x Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
test -x Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh
```

Result: passed.

Syntax and whitespace checks:

```sh
sh -n Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh
sh -n scripts/ibudo-tmux-smoke.sh
ruby -c Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux
```

Result: passed; Ruby printed `Syntax OK`.

Snippet target membership rerun:

```sh
just focused-test IbudoIntegrationTests IbudoIntegrationTests/RuntimeLaunchBootstrapSnippetsTests
```

Result: passed after moving the snippets test into `IbudoIntegrationTests` and marking the app-owned internal module dependencies as compile-only for the hosted test bundle. The run executed 12 tests with 0 failures.

## Post-Implementation Fixes

Two running-app issues were found during manual Open Local File Preview testing and fixed.

Heartbeat proof propagation:

- Symptom: Open Local File Preview fell back to `/Users/asyl` after tmux registration.
- Evidence: `runtime.trace.ndjson` showed `tool_context.tmux.register` succeeding, followed by `tool_context.tmux.heartbeat` failing with `tmux_instance_mismatch`.
- Cause: `heartbeat.sh` did not pass `IBUDO_TMUX_CLIENT_PROOF` into the helper, so heartbeat computed a different `source.instance_id` from register/update.
- Fix: `heartbeat.sh` now forwards `IBUDO_TMUX_CLIENT_PROOF` before invoking `bin/ibudo-tmux`.

Active-pane mapping refresh:

- Symptom: Open Local File Preview worked after restart, then failed after navigating/switching away from the first `/tmp` tmux pane.
- Evidence: logs showed a successful update from tmux pane `%0` to `%1`, then a later heartbeat with the old `%0` instance id invalidated the tmux provider.
- Cause: `sync.sh update` sent the new tmux pane to Ibudo but did not persist the new pane, pane tty, session/window facts, or pane-proof alias for future heartbeats.
- Fix: `sync.sh` now refreshes the primary client mapping and pane/tty aliases after successful lifecycle sync, then schedules the next heartbeat against the refreshed mapping.

Regression coverage added to `scripts/ibudo-tmux-smoke.sh`:

- Heartbeat `source.instance_id` must match the preceding register/update identity.
- After an active tmux pane change, `sync.sh update` must persist the replacement pane mapping.
- A heartbeat scheduled after that update must use the replacement pane identity, not the stale pane identity.

Post-fix verification:

```sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
sh -n scripts/ibudo-tmux-smoke.sh
scripts/ibudo-tmux-smoke.sh
just build-debug-app
git diff --check
```

Result: passed. `just build-debug-app` recopied `tool-integrations` into the debug app bundle, and bundle inspection confirmed the patched `sync.sh` and `heartbeat.sh` were present.

Post-retest log and database confirmation:

- Since `2026-07-04T22:35:00Z`, File Preview actions resolved through `cwd_source=tmux_active_pane` with `selected=tmux`.
- `tmux query_succeeded`: 12.
- `tmux heartbeat succeeded`: 7.
- `tmux heartbeat failed`: 0.
- `tmux_instance_mismatch`: 0.
- `tmux_stale_context`: 0.
- SQLite `command_usage` recorded `file_preview.choose_local_file` last used at `2026-07-04T22:36:48.335Z`.
- `session_pane_tabs` still persisted shell cwd as `/Users/asyl`; logs confirmed File Preview did not use that fallback while tmux was available.

## Post-Review Hook Identity Fix

Two blind reviewers found that installed tmux hooks did not carry hook-scoped target identity into background scripts. The plain `run-shell -b` commands let `sync.sh` and `unregister.sh` rediscover current tmux state later, which could no-op or affect a surviving client for `client-detached`, `window-unlinked`, and `session-closed`.

Fix:

- Hook commands now pass bounded hook-time tmux facts and a hook scope into the shell environment.
- `sync.sh` and `unregister.sh` prefer those bounded hook facts over live `display-message` rediscovery.
- Teardown hooks resolve by client, pane, window, or session target according to hook scope; explicit `IBUDO_TMUX_CLIENT_PROOF` remains authoritative for manual paths.
- `sync.sh unregister` no longer refreshes aliases or schedules heartbeat after sending an unregister lifecycle request.

Regression coverage added to `scripts/ibudo-tmux-smoke.sh`:

- Actual `client-detached` hook firing unregisters only the detached client's Ibudo mapping without injected `IBUDO_TMUX_CLIENT_PROOF`.
- Actual `window-unlinked` and `session-closed` hook firing unregister only the affected stored target mapping and preserve the unrelated mapped client.
- Existing direct/manual invocation paths with explicit proof continue to work.

Post-review verification:

```sh
sh -n Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh
sh -n scripts/ibudo-tmux-smoke.sh
scripts/ibudo-tmux-smoke.sh
git diff --check
```

Result: passed. `scripts/ibudo-tmux-smoke.sh` printed `ibudo-tmux smoke passed`.

## Second Blocking Review Fixes

Three blocking review findings were fixed.

Hook-index base reload cleanup:

- `ibudo.tmux` now persists the installed hook base in `@ibudo-tmux-installed-hook-index-base`.
- Reload and disabled cleanup remove plugin-owned hooks from the persisted base and current base before installing or finishing disabled cleanup.
- Hook removal checks the stored hook command belongs to this plugin path before unsetting an indexed hook entry.

Pane/window/session sync target resolution:

- `sync.sh` keeps explicit `IBUDO_TMUX_CLIENT_PROOF` as the first authority.
- Hook-scoped sync now prefers hook/live client identity (`hook_client`, `client_name`, `client_tty`) before stored window/session scans.
- Pane, window, and session sync scopes fall back to live hook-time facts (`pane_id`, `window_id`, `session_id`) when the hook target format is empty.

Regression coverage added to `scripts/ibudo-tmux-smoke.sh`:

- Reloading at base `7700`, changing `@ibudo-tmux-hook-index-base` to `8800`, and reloading leaves only one plugin hook per hook family.
- A real `window-pane-changed` hook syncs the selected pane without injected `IBUDO_TMUX_CLIENT_PROOF`.
- A pane-scoped sync with empty `IBUDO_TMUX_HOOK_PANE` uses `IBUDO_TMUX_PANE_ID`.
- Window/session sync with multiple mappings on the same stored target chooses the hook client mapping without injected proof.

Second-review verification:

```sh
sh -n Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
sh -n scripts/ibudo-tmux-smoke.sh
scripts/ibudo-tmux-smoke.sh
git diff --check
```

Result: passed. `scripts/ibudo-tmux-smoke.sh` printed `ibudo-tmux smoke passed`.

## Third Blocking Review Fix

A third review found that `unregister.sh` selected the right stored proof but
`sync.sh unregister` could still recompute the helper `source.instance_id` from
live tmux facts before falling back to stored mapping fields.

Fix:

- `sync.sh unregister` now keeps explicit `IBUDO_TMUX_CLIENT_PROOF`
  authoritative for mapping selection, then uses the stored mapping fields for
  the helper environment that computes `source.instance_id`.
- Register and update still prefer hook/live facts before stored fallback.

Regression coverage added to `scripts/ibudo-tmux-smoke.sh`:

- A stored mapping is first accepted through `sync.sh update`.
- `unregister.sh` is then invoked with the same explicit proof but deliberately
  different live tmux facts.
- The smoke asserts the unregister `source.instance_id` matches the preceding
  accepted update identity for the same Ibudo pane/proof before mapping cleanup.

Third-review verification:

```sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
sh -n scripts/ibudo-tmux-smoke.sh
scripts/ibudo-tmux-smoke.sh
git diff --check
```

Result: passed. The regression failed before the `sync.sh` fix with an
update/unregister instance-id mismatch, then passed after the fix.

## Fourth Review Hook Ownership Fix

A fourth review found that hook probing and install still wrote the configured
hook indexes without first proving those entries were empty or already owned by
the Ibudo plugin.

Fix:

- `ibudo.tmux` now checks every configured hook index before probing or
  installing hooks.
- A conflicting non-Ibudo hook range records
  `@ibudo-tmux-diagnostic=hook-index-conflict`, marks plugin load complete, and
  exits without installing over user hooks.
- Hook install still supports empty ranges and Ibudo-owned reloads, including
  cleanup when changing `@ibudo-tmux-hook-index-base`.
- Disabled cleanup continues to remove only Ibudo-owned hooks.

Regression coverage added to `scripts/ibudo-tmux-smoke.sh`:

- A non-Ibudo `client-attached[7700]` hook at the configured base is preserved.
- The plugin reports `hook-index-conflict` and does not install an Ibudo hook
  over the occupied index.
- Disabled reload with that conflicting hook preserves the unrelated hook.

Fourth-review verification:

```sh
sh -n Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
sh -n scripts/ibudo-tmux-smoke.sh
scripts/ibudo-tmux-smoke.sh
git diff --check
```

Result: passed. The regression failed before the `ibudo.tmux` fix with
`expected hook-index-conflict diagnostic, got supported`, then passed after the
hook ownership gate.

## Fifth Review Bootstrap Surface Gate Fix

A fifth review found that direct `ibudo.tmux bootstrap` bypassed the
supported-surface gate, so unsupported tmux surfaces could seed mappings and
attempt identity sync even though plugin load would no-op.

Fix:

- `ibudo.tmux bootstrap` now checks the configured hook range and runs
  `probe_surface` before storing client mappings or invoking `sync.sh register`.
- Unsupported bootstrap records
  `@ibudo-tmux-diagnostic=unsupported-tmux-surface` and exits successfully.
- The probe preserves already installed plugin-owned hooks when bootstrap runs
  after plugin load.

Regression coverage added to `scripts/ibudo-tmux-smoke.sh`:

- The unsupported-surface fake tmux path now exercises direct bootstrap.
- Unsupported bootstrap must record the bounded diagnostic, send no lifecycle
  requests, and avoid seeding client mappings.

Fifth-review verification:

```sh
sh -n Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
sh -n scripts/ibudo-tmux-smoke.sh
scripts/ibudo-tmux-smoke.sh
git diff --check
```

Result: passed. The regression failed before the `ibudo.tmux` fix with
`unsupported bootstrap missing client_tty did not record diagnostic`, then
passed after bootstrap started using the surface gate.

## Review Evidence

- Implementation subagents completed the bounded payload, plugin/helper, smoke, preflight, file-preview, and fresh-context tasks.
- Spec review found an addressed-pane freshness bug for non-focused tmux panes; a regression test was added and the tmux component suite passed.
- Quality review found headless tmux load, disabled hook cleanup, and helper socket-timeout gaps; all were fixed and covered by smoke checks.

## Manual Acceptance

Manual running-app UI acceptance was user-owned. The user retested after
rebuilding/restarting Ibudo and tmux and reported the flow working, including
after the second fix. After the post-review hook identity, hook ownership, and
unsupported-surface fixes, the user rebuilt and retested the running app again
on 2026-07-05 and reported that it worked fine.

Confirmed by user retest plus logs/db:

- Loading/bootstrap from the rebuilt debug app bundle.
- Open Local File Preview starting from the active tmux cwd.
- Changing/navigating away from the original `/tmp` pane without reintroducing stale tmux context.
- File Preview actions resolved through `cwd_source=tmux_active_pane` with `selected=tmux` after the final retest.
- Tmux query and heartbeat events succeeded after the final retest.
- No post-retest `tmux_instance_mismatch` or `tmux_stale_context` failures in logs.
- Persisted shell cwd did not determine File Preview while tmux context was available.
