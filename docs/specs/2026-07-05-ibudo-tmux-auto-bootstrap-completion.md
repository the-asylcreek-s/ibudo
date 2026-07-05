# Ibudo Tmux Auto Bootstrap Completion Evidence

Date: 2026-07-05

Task: `ibudo-tmux` auto-bootstrap follow-up for `terminal-context.03`

Design: `docs/specs/2026-07-05-ibudo-tmux-auto-bootstrap-design.md`

Plan: `docs/plans/2026-07-05-ibudo-tmux-auto-bootstrap.md`

## Completed Scope

- Loading `ibudo.tmux` now extends tmux `update-environment` with the bounded
  `IBUDO_*` identity variables without dropping existing entries.
- Plugin load attempts to seed per-client `@ibudo-tmux-client-*` mappings for
  currently attached clients when Ibudo identity is available.
- Manual `ibudo.tmux bootstrap` and plugin auto-bootstrap now share the same
  client mapping seed path.
- The plugin can resolve identity from the attached client process environment,
  then bounded caller, session, or global tmux environment fallbacks when
  allowed.
- `scripts/sync.sh` retries register/update once through the seed-only path when
  no client proof exists, while unregister keeps the existing no-op behavior.
- Auto-bootstrap invokes the existing `scripts/sync.sh register` path after
  seeding so lifecycle requests keep the existing helper protocol.
- Repeated plugin loads refresh mapping without duplicate
  `@ibudo-tmux-clients` entries or duplicate heartbeat schedules.
- Missing Ibudo identity, disabled plugin state, hook-index conflicts, and
  unsupported tmux surfaces still exit successfully without disrupting tmux.
- README normal setup now shows only plugin enablement and plugin load; manual
  bootstrap is documented as diagnostic recovery.
- Command palette tmux session, window, and pane dispatch now refresh stale
  provider snapshots before dispatch when the tmux identity is still valid.
- Stale/invalid protection remains in place for mismatched identities and
  targets that disappear after refresh.

## Verification

Syntax checks:

```sh
sh -n Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh
sh -n scripts/ibudo-tmux-smoke.sh
ruby -c Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux
```

Result: passed; Ruby printed `Syntax OK`.

Disposable tmux smoke:

```sh
scripts/ibudo-tmux-smoke.sh
```

Result: passed; printed `ibudo-tmux smoke passed`.

Debug app build:

```sh
just build-debug-app
```

Result: passed; `IbudoDebug.app` built successfully under the shared DerivedData
path.

Whitespace hygiene:

```sh
git diff --check
```

Result: passed with no output.

Command palette tmux staleness regression:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteControllerTests
swift test --filter IbudoCommandsSwiftPMTests
```

Result: passed. The focused tmux suite ran 56 tests, the command palette
controller selector ran 30 tests, and the SwiftPM command suite ran 305 tests.
The stale-open-palette regression test failed before the fix with
`tmux_stale_context` and passed after the dispatch-context preflight was added.

Scope checks:

```sh
git diff --name-only -- Ibudo IbudoCore IbudoCommands SwiftPMTests IbudoTests project.yml Package.swift
rg -n "status-right|#\\(|tool\\.tmux\\.|remote tmux|SFTP|control-mode|hidden tmux" Ibudo IbudoCore IbudoCommands SwiftPMTests IbudoTests project.yml scripts
```

Result: implementation diffs stayed within the tmux plugin files and smoke
script. The broad pattern scan reported existing tmux action IDs and Swift/test
interpolation from completed `terminal-context.03` work; this follow-up did not
add status-line polling, remote tmux, SFTP, control-mode, hidden tmux, Swift app,
database, file preview, project config, or package changes.

## Evidence Map

- Plugin entrypoint and auto-bootstrap seed path:
  `Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux`.
- Register/update missing-proof fallback:
  `Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh`.
- Disposable tmux regression coverage: `scripts/ibudo-tmux-smoke.sh`.
- User setup documentation: `Ibudo/tool-integrations/ibudo-tmux/README.md`.
- Command palette stale-context dispatch fix:
  `IbudoAppShell/CommandPalette/CommandPaletteController.swift` and
  `Ibudo/RuntimeLaunchBootstrap.swift`.
- Command palette tmux stale-context regression coverage:
  `IbudoTests/RuntimeLaunchBootstrapTmuxTests.swift`.

## Deferred Scope

- Running-app UI acceptance remains user-owned.
- Remote SSH tmux behavior remains deferred.
- Status-line integration and `status-right` mutation remain deferred.
- Helper-originated `tool.tmux.*` actions and directional tmux navigation remain
  deferred to later terminal-context work.
