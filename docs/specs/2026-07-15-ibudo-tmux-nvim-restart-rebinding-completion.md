# Ibudo tmux And Neovim Restart Rebinding Completion Evidence

Date: 2026-07-17

Follow-up: automatic tmux and same-process Neovim rebinding after Ibudo restart

Design: `docs/specs/2026-07-15-ibudo-tmux-nvim-restart-rebinding-design.md`

Plan: `docs/plans/2026-07-15-ibudo-tmux-nvim-restart-rebinding.md`

Status: automated evidence passed; user-owned running-app acceptance pending.

## Automated Scope

- Added immutable tmux server identity and pane-scoped Neovim surface identity.
- Added runtime-only multi-surface Neovim registration and exact active-surface routing.
- Added strict tmux/Neovim registration validation against live tmux pane identity.
- Added epoch-guarded tmux recovery with bounded leases, retries, suspension, cancellation, and fail-closed identity discovery.
- Added same-process Neovim re-registration through the current pane binding while preserving the Neovim instance and RPC address.
- Added bounded recovery diagnostics and active-provider navigation routing.
- Documented that ordinary Ibudo restart needs no tmux config source or Neovim restart, while manual bootstrap remains diagnostic fallback.
- Regenerated the Xcode project and verified both recovery helpers in the debug app bundle.

## Verification Commands

Helper syntax and recovery smoke checks:

```sh
sh -n Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/recovery.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh
sh -n scripts/ibudo-tmux-smoke.sh
ruby -c Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux
scripts/ibudo-tmux-smoke.sh
nvim --headless -u NONE -i NONE -n -S scripts/ibudo-nvim-smoke.lua +qa
```

Results: passed. The tmux fixture published an attached client's new socket,
boot, pane, and binding epoch before registration, retained only the valid prior
committed identity until acknowledgement, and left a failed successor published
for recovery retry. The Neovim fixture preserved
the process instance and RPC address, registered against the new boot and pane,
committed the acknowledged generation, and resumed lifecycle traffic only on
the recovered route. The full tmux smoke passed three consecutive runs with an
identical seven-file SHA-256 manifest.

Pure module suites:

```sh
swift test --filter IbudoCoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
```

Results: passed with 256, 208, and 378 tests respectively.

Focused component suites:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNvimTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
```

Results: passed with 103, 29, 35, 63, and 17 tests respectively.

Project generation, file length, whitespace, and debug build:

```sh
just generate
swiftlint lint --no-cache --only-rule file_length
git diff --check
just build-debug-app
```

Results: passed. SwiftLint inspected 443 files with 8 warning-level findings
and 0 serious violations. `IbudoDebug.app` built successfully with the shared
DerivedData path.

## Bundle Evidence

Build settings resolved the product to:

```text
/Users/asyl/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app
```

The bundle contains byte-identical copies of both recovery helpers:

```text
Contents/Resources/tool-integrations/ibudo-tmux/scripts/recovery.sh
SHA-256 846201392e74d6981d619f886ebf0f9a3a7f1972dfcd6562443157f25af84a45

Contents/Resources/tool-integrations/ibudo.nvim/lua/ibudo/recovery.lua
SHA-256 7a4d03a884ebbf4fc3bb4e64b33cc80a876b694e7f09b0c8705fb1b2fa42dd40
```

## Automated Trace Evidence Map

| Required evidence | Automated fixture |
| --- | --- |
| `terminal.context.tmux.recovery_started` then `terminal.context.tmux.rebound` | Local-control recovery tests accepted the new boot and restored pane identity; tmux smoke rejected stale route completion. |
| `terminal.context.nvim.rebind_started` then `terminal.context.nvim.rebound` | Local-control and Neovim smoke fixtures registered the existing instance against the new boot, pane, and acknowledged generation. |
| `navigation.handled.nvim_split` after rebound | Navigation component coverage selected the recovered active provider and recorded the handled Neovim split outcome. |
| Bounded recovery attributes | Trace component coverage asserted exact event names and rejected socket- or payload-named attributes. |

The automated trace fixtures contain no raw socket path or complete binding
payload. Rejected and failed transitions do not emit a rebound event.

## Scope Scan Evidence

The plan's four scoped `rg` scans completed.

- Process-creation and tmux mutation matches are confined to the smoke harness used to create and remove test fixtures.
- `tool_context.nvim.rebind` appears only in a negative protocol assertion.
- Existing `IBUDO_SOCKET_PATH` and `IBUDO_APP_BOOT_ID` names remain in the session payload environment allowlist; no live Neovim provider or RPC address was added to persistence.
- No endpoint discovery or per-user latest-endpoint adoption was added to either helper.

## Completion Tracker

`docs/specs/2026-06-02-ibudo-task-completion.md` is intentionally unchanged.
This follow-up may be added to the existing `terminal-context.03`,
`terminal-context.04`, and `terminal-context.05` evidence cells only after the
user reports the running-app result below.

## User-Owned Running-App Acceptance

Pending. Automated fixtures, trace checks, and a successful debug build do not
substitute for this result.

1. Open Neovim with two splits inside a tmux pane in Ibudo.
2. Confirm navigation across Neovim splits and tmux panes.
3. Restart Ibudo without sourcing tmux config, restarting Neovim, or killing tmux.
4. Wait for bounded automatic recovery.
5. Confirm the existing Neovim splits navigate again.
6. Repeat with Neovim in two tmux panes and confirm the active pane selects the correct instance.

## Deferred Scope

- Recovery after tmux server termination remains unsupported.
- Multiple Ibudo-owned Neovim instances in one tmux pane remain unsupported.
- Persistence, per-user latest-endpoint adoption, remote helper routing, config mutation, process recreation, and navigation expansion remain out of scope.
