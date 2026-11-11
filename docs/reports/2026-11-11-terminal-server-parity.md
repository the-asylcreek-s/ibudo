# Ibudo terminal-server parity check

Follow-up: [November 12 image replay and session reset fixes](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/docs/reports/2026-11-12-image-replay-session-reset.md). The findings below describe the pre-fix audit.

2026-11-11. Candidate `340ba047` on `feat/terminal-server-prototype`. Required workflows include local terminals, tabs/splits, recovery, Git/files, managed SSH and remote files.

**Recommendation: start the daily-driving trial in IbudoDebug.** The mixed local/SSH workflow and local quit/relaunch checks now have direct acceptance evidence. Keep the existing production app available. This audit does not establish complete replacement parity: Kitty image replay is incomplete, Reset Session Restore lacks server reconciliation, and installation/update/rollback against production data was not exercised.

The first version of this report stopped before the mixed-workflow acceptance pass. This revision records that pass, performed in the actual Debug app. No application source was changed and nothing was committed, merged or installed.

## What was compared

- Installed production `/Applications/Ibudo.app`, bundle `com.ibudo.app`, version 1.0/1. It has no bundled terminal server. It remained running throughout the acceptance work, with PID 83970.
- Actual `IbudoDebug.app` from shared DerivedData, plus this checkout. Its running helper reports protocol 2 and build `4ccd1acf65b75f2092dcd948275384b175323602ca41c6c8875a8bc6f08146eb`, matching the current source fingerprint.
- Source baseline `main` at `ccd92795`, an ancestor of the candidate. The installed app contains no Git revision in Info.plist, so its exact source revision is unknown.
- This is candidate runtime acceptance plus production/source comparison. The same scripted scenarios were not rerun inside the user's production sessions. Source similarity is not reported as a runtime pass.

## Current acceptance results

| Workflow | Observed candidate result | Status and scope |
|---|---|---|
| Local cwd and Files | GUI terminal input changed cwd to a disposable repository; Files followed that exact directory | Passed |
| Local preview | Opened text preview, changed the fixture externally, refreshed to the new contents | Passed |
| Local Git | Staged and unstaged the disposable change through the GUI; checked the actual index | Passed; final index clean |
| Local multiline paste | File contained exactly `PARITY_PASTE_A` and `PARITY_PASTE_B` on separate lines | Passed |
| Managed SSH | Connected using existing mini profile; terminal input changed cwd; Files followed | Passed |
| Remote preview | Opened and refreshed remote text to `IBUDO_REMOTE_UPDATED` | Passed, including after reconnection |
| Remote Git | GUI stage, displayed staged diff, and unstage; verified remote index | Passed; final index clean |
| Remote multiline paste | Remote file contained both expected lines | Passed |
| Upload and download | GUI copy in both directions reported `1 copied / 0 failed`; source, remote and downloaded content matched | Passed; SHA-256 `2d8a068f45867be363a6295aab3d52b7e151231493bcc144327e60237c3133dd` |
| tmux and Neovim input | Real configured tmux, clean Neovim; End/Down/Up/Home, insertion, append and save produced exactly `UP_NAV_ABC\nSECOND_DOWN\n` | Passed for these keys and editing operations |
| Splits and width changes | Split Right while Neovim was running; subsequent sidebar opening narrowed both panes; text remained intact | Passed for this fixture; arbitrary divider dragging was not verified |
| Tab switching | Switched away to original Tab 5 and back to test Tab 6 | Passed |
| Local quit/relaunch | Same helper, original shell, test shells, running Python job and tmux/Neovim survived; split layout returned | Passed; process IDs checked before and after |
| Numbered scrollback | Printed 240 lines, relaunched, observed tail through line 240/end marker, scrolled back to line 001 | Passed for this history size |
| Mixed-session quit warning | Cancel kept the workspace; Quit exited the GUI while local jobs survived | Passed |
| Busy-pane close | Cancel preserved Python PID 42422; Confirm removed that job and shell PID 31487 while the other local shells remained | Passed |
| Managed SSH relaunch | Pane reconnected automatically; new remote shell started at home. A new `cd` restored fixture cwd, Files and preview | Reconnection passed; last remote cwd was not retained |
| Test cleanup | Test tab/panes, dedicated tmux server, local and remote repositories removed; original Debug shell PID 58963 and helper PID 58961 preserved | Passed |

Managed SSH remains app-owned. It does not gain the local server's process persistence. Production SSH implementation files have no changes relative to the source baseline; the remote-home result is not established as a new regression. A raw `ssh` command inside a persistent local shell has a different lifecycle from an Ibudo-managed SSH pane.

Two apparent failures were fixture/configuration issues. Git initially rejected a new file outside the sparse-checkout patterns; expanding only the disposable fixture's patterns allowed staging. Configured Neovim intentionally blocked arrow keys through `hardtime.nvim`; clean Neovim accepted them. A duplicated terminal paste after an automation error caused a shell parse error and is excluded from product findings.

The dedicated tmux socket loaded the user's session-restoration configuration. It was isolated from the normal socket and was stopped during cleanup. No existing tmux server was stopped.

## Remaining findings

1. **Kitty images do not survive production ANSI snapshot replay.** The fresh packaged-helper probe emitted a quiet raw RGB image and text marker. Live output contained the Kitty image command; the snapshot retained the text but omitted the image command and begins with a terminal reset. The experimental binary snapshot path does not establish production restoration. Fix before relying on image continuity across reattach. [Probe](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/parity-audit/graphics-probe.py), [result](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/parity-audit/graphics-result.json), [implementation](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/TerminalServer/ghostty.go:108).

2. **Reset Session Restore can orphan the GUI's references to live jobs.** Current code deletes GUI session rows without reconciling the server inventory. This is a source-confirmed lifecycle gap, not a destructive reset performed against the user's sessions. Avoid this command during the trial. Define whether reset terminates or preserves server sessions, then implement and verify that behavior. [Coordinator](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/Ibudo/SessionPersistenceCoordinator.swift:322), [store](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/IbudoStorage/Session/SessionStore.swift:83).

3. **The installation/update boundary is not accepted yet.** Both packaged targets pass the helper lifecycle checks, and the production target builds and passes signature verification. The installed production app was deliberately preserved. Consequently this report makes no claim about a production-data migration, old-build/new-build GUI restart prompt, or rollback. These are rollout checks, not reasons to repeat the successful mixed-workflow tests. A helper restart terminates local jobs/history; merely replacing the GUI does not stop the old helper. Preserve the app and a consistent session database backup when performing that replacement.

## Limits of the result

- The normal text and Neovim resize/relaunch scenario passed. Earlier dense-output resize/reflow divergence was not reproduced by this fixture, but this small pass does not disprove every historical stress case. A two-line editor buffer is not a comprehensive terminal-emulation test. [Historical evidence](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/terminal-server-app/handoff-7.md:288), [replay path](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/IbudoTerminalRuntime/LocalServer/LocalServerTerminalSession.swift:344).
- Earlier graphics duplicate replies were not reproduced with the native renderer during this audit. They remain unverified, separate from the confirmed missing-image snapshot. [Filter](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/IbudoTerminalRuntime/LocalServer/LocalServerQueryFilter.swift:64).
- No current latency benchmark was collected. November 2 reports of roughly 0.3-second dense replay pauses and 3–5-second launch delays are historical, not measurements of this build. Do not use tool-call elapsed time as UI latency.
- A second GUI window was not established through the attempted shortcut/menu path. Multi-window update behavior is unverified, not failed. No production server restart was forced to manufacture that state.
- Force Quit and helper SIGTERM/SIGKILL recovery have November 11 GUI evidence from earlier work, not a fresh repetition in this pass. Machine reboot/logout was not performed.
- Browser panes, snippets, ports, Activity, file search, mouse reporting, agent-specific TUIs and a full shortcut matrix did not receive exhaustive GUI acceptance. Related source continuity and focused tests do not constitute a full-app runtime pass.
- Client regression coverage remains thin around lost/recreate/retry, partial frames and query filtering. Hosted XCTest substitutes a headless adapter, so it cannot alone prove real-server behavior. [Adapter selection](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/Ibudo/LocalTerminalServer.swift:18).
- Helper startup gates workspace presentation, including SSH-only workspaces. No startup failure occurred here. The ledger has no explicit schema version; version it before an incompatible change. Neither observation is evidence of a current user-visible failure.

## Build and automated verification

These checks were run earlier in this audit and retained unchanged during the GUI continuation. No source changes occurred afterward.

| Check | Result | Evidence |
|---|---|---|
| Server and GhosttyKit freshness | Passed; live helper fingerprint matches | Current build checks and live hello response |
| Go server suite | 38 top-level tests, race detection enabled, passed | [Log](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/parity-go-tests.log) |
| Go static checks | `go vet ./...` passed | [Log](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/parity-go-vet.log) |
| Focused SwiftPM | 11 test functions across four suites passed, including parameterized cases | [Log](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/parity-swift-tests.log) |
| Packaged Debug helper | All eight startup/lifecycle checks passed using disposable state | [Log](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/parity-startup.log) |
| Production app target | `just build` passed; deep/strict signature verification passed | [Log](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/parity-production-build.log) |
| Production helper | Same eight checks passed; bundled VT 1.0 dylib loaded | [Log](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/parity-production-startup.log) |

The eight helper checks cover concurrent launches, reuse, keeping a current server, stale-socket recovery, replacement/lost reporting, exit-before-restart handling, preservation of incompatible live endpoints, and preservation of non-socket files. They do not exercise the GUI update buttons.

The production target build used the normal recipe's default Debug configuration. It was not a Release/archive or installation test. The complete SwiftPM/Xcode suites were not rerun; earlier baseline failures are not a current all-tests-pass claim.

## Acceptance evidence

- [Recorded workflow results](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/parity-audit/acceptance/results.md)
- [Exact fixture contents and clean index](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/parity-audit/acceptance/fixture-results.json)
- [Before relaunch inventory](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/parity-audit/acceptance/before-relaunch.json) and [after relaunch inventory](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/parity-audit/acceptance/after-relaunch.json)
- [Restored Neovim and history](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/parity-audit/acceptance/after-relaunch-small.png), [earliest numbered scrollback](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/parity-audit/acceptance/scrollback-top-small.jpg), [narrowed panes after relaunch](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/parity-audit/acceptance/narrow-after-relaunch-small.jpg)
- [Final server inventory with only the original shell](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/parity-audit/acceptance/cleanup-server.json)

The `.build` evidence is local and ignored by Git. Disposable repositories were removed after extracting their results. Debug was left on original Tab 5, with the original shell alive; production remained running.

## Dated context

The recall records below supplied historical context, not fresh acceptance claims. Unrepeated observations may be stale.

- [November 10–11 milestones and decisions](memory://knowledge/projects/ibudo/ibudo-local-terminal-server-milestone-list-m0-m7-and-server-roadmap)
- [November 10 shell identity and main merge](memory://knowledge/projects/ibudo/ibudo-local-terminal-server-shell-ids-bound-to-server-and-main-merged)
- [November 11 VT1 migration](memory://knowledge/projects/ibudo/ibudo-terminal-server-libghostty-vt-1.0-migration)
- [November 11 cleanup and shutdown recovery](memory://knowledge/projects/ibudo/ibudo-persistent-server-cleanup-and-graceful-shutdown-recovery)
- [November 11 Force Quit mechanism](memory://knowledge/macos/mac-os-force-quit-kills-an-apps-helper-processes-launch-services-bundle-survives)
- [Earlier quit/relaunch acceptance](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/cleanup-gui/acceptance.md) and [shutdown recovery acceptance](/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/.build/shutdown-gui/acceptance.md)

Remote server ownership, pairing, multi-machine clients, server-owned workspace storage, start-at-login, reboot-persistent history, binary snapshots and distribution notarization need not delay this local trial. The earlier missing XTGETTCAP/DA1/XTVERSION replies and graceful-shutdown pane-loss bug have later fixes and verification; they are not current unresolved findings.
