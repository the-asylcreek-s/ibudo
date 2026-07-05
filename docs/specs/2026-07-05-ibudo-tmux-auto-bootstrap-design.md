# Ibudo Tmux Auto Bootstrap Design

Date: 2026-07-05

Task: remove the normal manual `ibudo.tmux bootstrap` step after making
`ibudo-tmux` a real tmux plugin.

## Goal

Loading the tmux plugin from a user's tmux config should be enough for Ibudo
tmux context to register and stay fresh when the attached tmux client has Ibudo
identity available.

Expected normal user config:

```tmux
set -g @ibudo-tmux-enabled on
run-shell -b '/path/to/ibudo-tmux/ibudo.tmux'
```

Manual bootstrap remains available only as a diagnostic fallback:

```sh
/path/to/ibudo-tmux/ibudo.tmux bootstrap
```

## Current Behavior

`ibudo.tmux` currently installs hooks and heartbeat on load. Identity sync still
requires an explicit `ibudo.tmux bootstrap` command from an Ibudo-launched shell.
That command reads:

- `IBUDO_SOCKET_PATH`
- `IBUDO_APP_BOOT_ID`
- `IBUDO_WORKSPACE_ID`
- `IBUDO_WORKSPACE_TAB_ID`
- `IBUDO_PANE_ID`

It stores bounded per-client tmux options under `@ibudo-tmux-client-*`, then
triggers the existing `register` sync path.

Without that mapping, `sync.sh`, `heartbeat.sh`, and unregister hooks no-op by
design.

## Decision

Add plugin-owned auto-bootstrap.

On plugin load and client lifecycle hooks, the plugin should attempt to seed the
same per-client mapping that manual bootstrap seeds today. If Ibudo identity is
not available, it exits successfully and leaves the current no-op behavior
intact.

The per-client `@ibudo-tmux-client-*` mapping remains the authoritative tmux-side
identity model. `update-environment` helps make `IBUDO_*` variables available to
tmux sessions, but global or session environment alone is not trusted as the
long-lived identity source.

## Scope

Included:

- Extend `Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux` with auto-bootstrap.
- Preserve and extend tmux `update-environment` with the required `IBUDO_*`
  variables without clobbering existing user values.
- Attempt auto-bootstrap on plugin load for currently attached clients.
- Attempt auto-bootstrap from client hooks before normal register/update sync
  when no mapping exists.
- Keep manual `bootstrap` as a debug fallback.
- Update `sync.sh` only if needed to share or call the auto-bootstrap path before
  giving up on a missing mapping.
- Add smoke regressions for automatic mapping and missing-identity no-op.
- Update `README.md` so normal setup does not include a bootstrap step.

Excluded unless tests prove a real integration gap:

- Swift app or local-control changes.
- Database schema changes.
- File preview changes.
- Xcode project configuration changes.
- Remote SSH tmux behavior.
- Status line mutation or `status-right` polling.
- Directional tmux navigation or helper-originated `tool.tmux.*` actions.

## Auto Bootstrap Model

`ibudo.tmux` should add a function that performs the bootstrap logic without
requiring a user command.

The function should:

1. Respect `@ibudo-tmux-enabled`.
2. Run the existing hook-index and supported-surface gates before writing state.
3. Resolve bounded Ibudo identity from the current attached tmux client context.
4. Resolve tmux identity from the same facts manual bootstrap uses today:
   `socket_path`, `pid`, client name, client tty, session id, window id, pane id,
   and pane tty.
5. Store the same primary, tty, and pane aliases in `@ibudo-tmux-client-*`.
6. Append the primary client proof to `@ibudo-tmux-clients`.
7. Trigger the existing `scripts/sync.sh register` path.

Auto-bootstrap must be idempotent. Repeated plugin reloads or repeated client
hooks must refresh the mapping without duplicate client entries or duplicate
heartbeat loops.

## Identity Availability

The plugin should preserve existing `update-environment` entries and add the
required Ibudo variables when absent:

```text
IBUDO_SOCKET_PATH
IBUDO_APP_BOOT_ID
IBUDO_WORKSPACE_ID
IBUDO_WORKSPACE_TAB_ID
IBUDO_PANE_ID
```

This is a convenience path so tmux can import Ibudo identity from an attached
Ibudo client. It is not enough by itself for active context sync. The plugin must
still seed per-client mapping before hook sync and heartbeat use the identity.

If tmux exposes enough client process information on the supported surface,
auto-bootstrap may prefer the attached client's process environment for
per-client identity. Session/global environment is acceptable only as a bounded
availability source for the active attached client, not as a substitute for the
stored per-client mapping.

Missing or malformed values must no-op successfully and record only bounded
diagnostics when useful.

## Hook Flow

Plugin load:

1. Set option defaults.
2. Extend `update-environment`.
3. Run the existing load gates.
4. Install hooks as today.
5. Try auto-bootstrap for currently attached clients.

Client hooks:

- `client-attached`
- `client-active`
- `client-session-changed`

Before running normal sync, these hooks should try auto-bootstrap for the hook
client when no mapping exists. If auto-bootstrap succeeds, normal sync proceeds
through existing mapping resolution. If it fails because identity is absent, the
hook no-ops as it does today.

Pane/window/session hooks should keep their current behavior. They may rely on
the client hooks or `sync.sh` fallback to establish the initial mapping.

## `sync.sh` Fallback

`scripts/sync.sh` may add one narrow fallback:

When `resolve_client_proof` fails, call a shared auto-bootstrap path once for the
current hook client, then retry `resolve_client_proof`.

Rules:

- Do not duplicate bootstrap logic in multiple shell scripts if a shared helper
  can keep behavior consistent.
- Do not change successful update, heartbeat refresh, or unregister behavior.
- Do not turn missing mapping into an error.
- Do not trust global/session identity after a mapping has already been seeded
  for a different client.

## Diagnostics

Manual bootstrap remains useful for diagnosis and explicit recovery. README
should label it that way.

Suggested bounded diagnostics:

- `supported`
- `disabled`
- `hook-index-conflict`
- `unsupported-tmux-surface`
- `missing-identity`
- `auto-bootstrap-complete`

Diagnostics must not include raw environment data, socket paths, or unbounded
command output.

## Files

Expected touched files:

- `Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux`
- `Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh`
- `scripts/ibudo-tmux-smoke.sh`
- `Ibudo/tool-integrations/ibudo-tmux/README.md`

Expected untouched files:

- Swift app runtime and local-control code.
- Database migrations or schema files.
- File preview code.
- Xcode project config.

If implementation evidence requires touching an expected-untouched area, pause
and document the observed gap before expanding scope.

## Tests

Add smoke coverage in `scripts/ibudo-tmux-smoke.sh`:

- Plugin load can establish client mapping without explicit `ibudo.tmux
  bootstrap` when Ibudo identity is available.
- Client attach can establish mapping without explicit bootstrap.
- Missing Ibudo identity still no-ops and does not seed mapping.
- Repeated plugin reload remains idempotent.
- Existing manual bootstrap path still works.
- Existing hook, heartbeat, unregister, unsupported-surface, and hook-conflict
  regressions continue to pass.

Focused verification:

```sh
sh -n Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh
sh -n scripts/ibudo-tmux-smoke.sh
ruby -c Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux
scripts/ibudo-tmux-smoke.sh
git diff --check
```

Build verification is only needed if implementation touches packaging or bundled
resources beyond existing files.

## Acceptance

Confirmed working:

- User config only needs plugin load and optional `@ibudo-tmux-enabled`.
- Reloading tmux config from an Ibudo-launched tmux client registers context
  without running manual bootstrap.
- Attaching an Ibudo-launched client to an existing supported tmux server can
  register context without running manual bootstrap, when Ibudo identity is
  available to that client.
- Tmux pane/window changes continue to update active context.
- Heartbeat continues to refresh and degrade stale mappings as today.
- Missing identity still no-ops without disrupting tmux.

Intentionally deferred:

- Remote tmux over SSH.
- Mutating user tmux config files.
- Status line integration.
- New app-side tmux features.
