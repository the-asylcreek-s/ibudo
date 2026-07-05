# Ibudo Tmux Auto Bootstrap Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Loading `ibudo.tmux` from tmux config registers Ibudo tmux context without a normal manual `ibudo.tmux bootstrap` step.

**Architecture:** Keep the existing per-client `@ibudo-tmux-client-*` mapping as the authoritative identity model. Add a plugin-owned auto-bootstrap path that extends `update-environment`, discovers bounded Ibudo identity for attached clients, seeds the same mapping as manual bootstrap, invokes the existing `scripts/sync.sh register` path on plugin load, and then lets existing sync, heartbeat, and unregister behavior continue.

**Tech Stack:** POSIX shell tmux plugin scripts, Ruby helper CLI, disposable tmux smoke tests.

**Source Spec:** `docs/specs/2026-07-05-ibudo-tmux-auto-bootstrap-design.md`

---

## Local Constraints

- Do not commit unless explicitly requested.
- Keep changes scoped to tmux plugin shell code, smoke tests, and README unless runtime evidence proves a real integration gap.
- Do not mutate user tmux config files. Runtime tmux options are allowed.
- Preserve existing no-op behavior for missing identity, unsupported tmux surfaces, disabled plugin state, and hook-index conflicts.
- Tests can take minutes; prefer focused shell syntax checks and `scripts/ibudo-tmux-smoke.sh` for this work.
- If Swift/Xcode scope becomes necessary, replan before touching it and use the project `just` recipes with `-enableCodeCoverage NO`.

## File / Ownership Map

- Modify: `Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux`
  Owns option defaults, hook installation, manual bootstrap, and new auto-bootstrap seeding.
- Modify: `Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh`
  Owns lifecycle sync after a mapping exists and the narrow missing-mapping auto-bootstrap fallback.
- Test: `scripts/ibudo-tmux-smoke.sh`
  Owns disposable tmux regressions for plugin load, attach, no-op, idempotence, and manual fallback.
- Modify: `Ibudo/tool-integrations/ibudo-tmux/README.md`
  Owns user-facing plugin config and diagnostic bootstrap instructions.
- Do not modify by default: Swift app/runtime/local-control code, database schema, file preview code, `project.yml`.

## Task 1: Add Failing Smoke Coverage

**Goal:** The smoke suite describes the intended auto-bootstrap behavior before implementation.

**Files / Ownership:**

- Modify: `scripts/ibudo-tmux-smoke.sh`

**Contract Delta:**

- Add a regression where plugin load establishes `@ibudo-tmux-client-*` mapping and sends a tmux register lifecycle request without explicitly running `ibudo.tmux bootstrap`.
- Add a regression where a client attach/update hook establishes mapping without explicit bootstrap.
- Add a repeated plugin reload regression proving mapping refresh stays idempotent: no duplicate `@ibudo-tmux-clients` entries and no duplicate heartbeat loops or schedules.
- Add a regression where missing Ibudo identity still leaves no client mapping and sends no lifecycle request.
- Keep existing manual bootstrap, heartbeat, unregister, unsupported-surface, disabled, and hook-conflict regressions intact.

**Required Evidence:**

- Before implementation, the new auto-bootstrap mapping regressions should fail for missing mapping or missing register request.
- Existing smoke setup should still be able to run to the new expected failure point without leaving a tmux server behind.

**Implementation Guidance:**

- Reuse the existing disposable tmux server, fake local-control endpoint, lifecycle request counters, and mapping assertions already present in the smoke script.
- Simulate Ibudo identity in the tmux client environment or session environment in the same bounded shape used by manual bootstrap.
- Assert no-op behavior by checking both lifecycle request count and absence of `@ibudo-tmux-client-*` state.
- Assert reload idempotence by checking the client proof appears once in `@ibudo-tmux-clients` and heartbeat scheduling remains singular after repeated loads.

**Allowed Freedom:**

- Add helper assertions inside the smoke script if they reduce duplicated option checks.

**Do Not Change:**

- Do not relax existing smoke assertions.
- Do not remove manual bootstrap coverage.

**Replan If:**

- Disposable tmux cannot expose client identity in a way the plugin can read on the supported local tmux version.

## Task 2: Add Shared Auto-Bootstrap Seeding

**Goal:** `ibudo.tmux` can seed per-client mapping without a user command.

**Files / Ownership:**

- Modify: `Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux`

**Contract Delta:**

- Preserve existing option defaults and load gates.
- Extend `update-environment` with these variables when absent, without dropping existing entries:
  - `IBUDO_SOCKET_PATH`
  - `IBUDO_APP_BOOT_ID`
  - `IBUDO_WORKSPACE_ID`
  - `IBUDO_WORKSPACE_TAB_ID`
  - `IBUDO_PANE_ID`
- Refactor manual bootstrap internals so manual bootstrap and auto-bootstrap share one mapping seeding path.
- On plugin load, auto-bootstrap each currently attached client by seeding its mapping and invoking the existing `scripts/sync.sh register` path for that client.
- Add a private seed-only path only for `sync.sh` fallback. Preferred shape; adapt names to fit the current shell structure:
  - seed mapping only
  - return success when mapping was seeded
  - return success with no state changes when identity is unavailable
  - do not send lifecycle requests in seed-only mode
- Keep public `bootstrap` behavior as a diagnostic fallback that seeds mapping and triggers immediate `register`.

**Required Evidence:**

```sh
sh -n Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
scripts/ibudo-tmux-smoke.sh
```

Expected task-local result after this task may still include failures for hook-driven fallback until Task 3 is complete, but manual bootstrap regressions must still pass.

**Implementation Guidance:**

- Use the existing bounded value checks before storing any identity.
- For plugin load, iterate currently attached clients, seed each client independently, then call existing register sync for that seeded client.
- Resolve tmux facts from hook/client-targeted formats where possible: socket path, pid, client name, client tty, session id, window id, pane id, and pane tty.
- Prefer attached client process environment when available through `client_pid`; use session/global tmux environment only as a bounded availability source, never as long-lived authority.
- Store exactly the same primary, tty, and pane aliases that manual bootstrap stores today.
- Do not make missing identity a plugin load failure.

**Allowed Freedom:**

- The seed-only command name and helper function names may differ from the preferred shape if the resulting shell flow is clearer.
- If process environment inspection is not portable enough for the local smoke, use tmux session environment imported through `update-environment` for the smoke path, while preserving the per-client mapping requirement.

**Do Not Change:**

- Do not change `@ibudo-tmux-helper` semantics.
- Do not add status-line polling or `#(...)` integration.
- Do not write user config files.

**Replan If:**

- Auto-bootstrap requires app-side identity APIs not currently available to tmux plugin code.
- Multi-client mapping cannot be kept isolated with available tmux facts.

## Task 3: Wire Auto-Bootstrap Into Sync Hooks

**Goal:** Client lifecycle hooks can establish mapping before normal sync, while existing update/heartbeat behavior remains unchanged.

**Files / Ownership:**

- Modify: `Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh`
- Modify if needed: `Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux`

**Contract Delta:**

- When `resolve_client_proof` fails for `register` or `update`, call the shared seed-only auto-bootstrap path once for the current hook/client context, then retry `resolve_client_proof`.
- If seeding succeeds, continue through the existing sync path.
- If seeding fails because identity is absent, no-op exactly as today.
- Do not run auto-bootstrap for unregister.
- Preserve existing successful update behavior: mapping refresh, heartbeat failure reset, heartbeat scheduling, and instance-id consistency.

**Required Evidence:**

```sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
scripts/ibudo-tmux-smoke.sh
```

Expected result: smoke passes the new load/client attach auto-bootstrap regressions and all existing regressions.

**Implementation Guidance:**

- Pass the existing `IBUDO_TMUX_HOOK_*` and `IBUDO_TMUX_*` facts through to the seed-only path so it seeds the intended hook client.
- Keep explicit `IBUDO_TMUX_CLIENT_PROOF` authoritative when it is already present.
- Avoid duplicate lifecycle requests by using seed-only mode from `sync.sh`; let `sync.sh` send the register/update request after retrying mapping resolution.

**Allowed Freedom:**

- If the hook installation flow can call seed-only before `sync.sh` more cleanly than adding fallback inside `sync.sh`, that is acceptable only if missing mapping still no-ops and existing hook identity tests remain covered.

**Do Not Change:**

- Do not change `heartbeat.sh` unless smoke evidence shows it is required.
- Do not change `unregister.sh` unless smoke evidence shows it is required.
- Do not alter Ruby helper request shape.

**Replan If:**

- The seed-only path causes duplicate register/update requests that cannot be avoided without changing helper protocol behavior.

## Task 4: Update User Documentation

**Goal:** README reflects the new normal setup and keeps manual bootstrap as a diagnostic escape hatch.

**Files / Ownership:**

- Modify: `Ibudo/tool-integrations/ibudo-tmux/README.md`

**Contract Delta:**

- Normal config shows only plugin enablement and plugin load:

```tmux
set -g @ibudo-tmux-enabled on
run-shell -b '/path/to/ibudo-tmux/ibudo.tmux'
```

- Remove wording that implies users must run bootstrap normally.
- Document manual `ibudo.tmux bootstrap` only for diagnostics or explicit recovery.
- Keep options table current.

**Required Evidence:**

```sh
git diff --check -- Ibudo/tool-integrations/ibudo-tmux/README.md
```

**Implementation Guidance:**

- Keep the README concise.
- Do not mention unsupported future app work.

**Allowed Freedom:**

- The exact diagnostic wording may differ if it stays accurate.

**Do Not Change:**

- Do not document mutation of user tmux config files beyond the user-owned load snippet.

**Replan If:**

- Implementation requires a different user config contract than the spec.

## Task 5: Final Verification

**Goal:** Prove the implementation meets acceptance without expanding scope.

**Files / Ownership:**

- Verify: tmux plugin scripts, smoke test, README.

**Required Evidence:**

Run syntax checks:

```sh
sh -n Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/sync.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/heartbeat.sh
sh -n Ibudo/tool-integrations/ibudo-tmux/scripts/unregister.sh
sh -n scripts/ibudo-tmux-smoke.sh
ruby -c Ibudo/tool-integrations/ibudo-tmux/bin/ibudo-tmux
```

Run smoke:

```sh
scripts/ibudo-tmux-smoke.sh
```

Smoke must include repeated plugin reload assertions that `@ibudo-tmux-clients` has no duplicate client proof entries and heartbeat loops or schedules are not duplicated.

Run hygiene:

```sh
git diff --check
```

Run excluded-scope scans over production, test, and config paths:

```sh
git diff --name-only -- Ibudo IbudoCore IbudoCommands SwiftPMTests IbudoTests project.yml Package.swift
rg -n "status-right|#\\(|tool\\.tmux\\.|remote tmux|SFTP|control-mode|hidden tmux" Ibudo IbudoCore IbudoCommands SwiftPMTests IbudoTests project.yml scripts
```

Expected final state:

- Reloading plugin config from an Ibudo-launched tmux client registers context without manual bootstrap.
- Client attach establishes mapping without manual bootstrap when Ibudo identity is available.
- Repeated plugin reloads refresh mapping without duplicate `@ibudo-tmux-clients` entries or duplicate heartbeat loops or schedules.
- Missing identity still no-ops with no mapping and no lifecycle request.
- Existing hook, heartbeat, unregister, unsupported-surface, disabled, hook-conflict, and manual bootstrap behaviors still pass smoke coverage.
- README normal setup no longer includes a bootstrap step.
- No Swift app, DB, file preview, or project config files changed unless a replan documented why.

**Replan If:**

- Any acceptance-critical behavior can only be proven by changing app-side Swift code.
- Smoke passes only by weakening existing lifecycle, heartbeat, or unregister assertions.
