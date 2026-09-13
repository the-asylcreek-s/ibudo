# Plugin remote bridge implementation plan

**Goal:** Configured canonical plugins publish remote context with ordinary `tmux` and `nvim`, without alternate launch commands.

**Architecture:** Keep authenticated transport and remote action execution in `ibudo-remote`. Reuse tmux plugin hooks to initiate client-scoped remote publication. Keep Neovim remote publication in the canonical plugin, with explicit ownership discovery for nested tools.

## Ownership

- Implementation worker owns `RemoteHelpers/ibudo-remote`, canonical plugin code, and affected integration tests.
- Orchestrator owns documentation, helper bundle regeneration, IbudoDebug build, and live validation.
- Independent reviewers check contract coverage and correctness after implementation.

## Required behavior

- Ordinary tmux startup and attach work with the configured plugin, including existing servers and explicit sockets.
- Ordinary Neovim with the configured canonical plugin works directly in SSH and inside tmux.
- Remote routing uses the current client identity, never a shared session's inherited channel as authority.
- Ambiguous nested ownership is unavailable. Detach, reconnect, and expired channels cannot route actions to a replacement client.
- Local integrations and native tool movement remain intact.
- Remove alternate shell launch functions, the standalone Neovim launcher, and the duplicated deployed Lua adapter. Retain only helper operations necessary for authenticated transport, discovery, and lifecycle state.

## Verification

- Run affected Go integration tests using real tmux and Neovim, followed by `just remote-helper-test`.
- Run canonical tmux and Neovim smoke checks, including startup behavior.
- Review plain-command coverage, existing-server behavior, repeated hooks, disconnect/reconnect, named sockets, and multi-client ownership.
- Regenerate and verify bundled helpers, then build IbudoDebug using shared DerivedData.
- On lasyl-mini, use the existing tmux server without restarting it and the updated plugins to verify ordinary tmux/nvim produce palette context in IbudoDebug. Exercise selection/open actions and inspect fresh traces.
- Remove disposable test files, preserve remote configuration backups, and retain the installed plugin updates. Preserve user sessions and release app configuration.
- Run repository file-length lint if Swift files change. No commits or pushes.

## Verification recorded

- Full uncached Go suite passed across all seven packages with no skips, including the final locale and service-PATH regressions.
- Canonical Neovim local/remote smoke checks and both tmux smoke suites passed.
- Spec and correctness review findings were resolved, including reload cleanup, inherited local environment, background panes, and action-time ownership validation.
- Helper bundles were regenerated and verified. IbudoDebug built successfully, and its helper bundle matches the shipping artifacts.
- The approved SSH `AcceptEnv IBUDO_REMOTE_CWD_CHANNEL` prerequisite is installed and verified. The existing Debug profile address was corrected to `10.0.10.10`; no additional profile was saved.
- Live testing found and corrected a local-only Neovim plugin loading condition. Original remote plugin files and configuration are backed up under `~/.ibudo/plugin-bridge-validation/backup/`.
- Live testing also exposed stale inherited helper paths and locale-dependent process identity. The canonical Neovim plugin prefers current helper discovery inside tmux, and process identity reads use a fixed locale. Regression tests cover both cases.
- Ownership checks reuse the existing tmux executable resolver so SSH services with a minimal PATH can find Homebrew tmux. The real Neovim action regression exercises that PATH.
- Final IbudoDebug live validation passed on lasyl-mini: ordinary tmux and Neovim published palette context; Neovim open succeeded in 64 ms and tmux pane selection succeeded in 50 ms. Backend inspection confirmed pane 0 was selected. No locale override or alternate launch command was used.
- Disposable remote test files were removed; configuration backups remain. The user's tmux server and sessions were preserved. Final traces and build/test logs are in `.build/plugin-bridge-validation/`.
- A follow-up live lifecycle audit verified reconnect with surviving editors, ambiguous two-client ownership and recovery, editor switching with rejected stale dispatch, and helper loss/retry with native editor input preserved. The audit saved 64 redacted events and observations in `.build/plugin-bridge-validation/lifecycle-traces.ndjson` and `lifecycle-audit.md`. Old rows may remain briefly until expiry; a captured stale action was rejected in 4 ms. Helper retry recovery included detach/reattach.
