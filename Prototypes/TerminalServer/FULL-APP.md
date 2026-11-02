# Local server in the full Ibudo app

`just terminal-server-app` builds and launches `IbudoServerLab`, using the existing
full app target template. `--build-only` builds without opening the app;
`--no-build` starts the previously built version; `--stop` stops this app and its
private terminal server. No production application is stopped.

The app is staged at `.build/terminal-server-app/IbudoServerLab.app`. Its server
and Ghostty VT libraries are embedded and signed under `Contents/Helpers`, with
an executable-relative library search path. Opening the app directly starts or
reuses its server; the development launcher is only needed to build/seed settings.
No login service is installed. The server remains running when the viewer exits.
A compatible existing server is reused even after rebuilding the viewer. An
incompatible answering endpoint is preserved and reported, never replaced over
live sessions.

All writable settings, SQLite state and diagnostics live under
`~/Library/Application Support/IbudoServerLab`. This root is compiled into the
lab target, so opening the app directly cannot select the production settings
root through `IBUDO_DEBUG_SETTINGS_ROOT`. The server uses `server/server.sock`;
local-control discovery uses `control/endpoint.json` within this root.

On first launch the script copies only `config.toml` and `keymap.jsonc` from the
normal Ibudo configuration into the lab's `config` folder as regular files. It
never copies the production database or credentials. The ordinary Ibudo loader
then reads and reloads these files. Any Ghostty configuration paths in the copied
TOML continue to be read by the ordinary Ghostty loader; they are not copied into
an appearance JSON file. Editing the lab's Ibudo settings affects its own copy.

The bundle identifier is `com.ibudo.app.server-lab`; UserDefaults and the signed
keychain entitlement use that identity. Development signing may create a profile
for this new identifier through the same `-allowProvisioningUpdates` workflow as
the existing development build. This does not test remote or SSH behavior.

The launcher reuses an already open viewer. After rebuilding a running app, quit
it normally and reopen the staged app to load the new executable. Prefer normal
app Quit for relaunch fidelity checks. The explicit `--stop` operation terminates
the viewer and server; it does not exercise a graceful quit flush.

## Integration

The existing `GhosttyTerminalRuntimeAdapter` accepts an optional local server
socket. Only `IbudoServerLab` supplies it. The adapter keeps Ibudo's native views,
input routing, shell integration, title/CWD metadata, configuration loader and
layout lifecycle. Each pane uses its persisted `PaneContentID` as its terminal ID.
New lab panes use UUIDs so a closed terminal ID cannot be reused after relaunch.

The server owns each PTY and headless Ghostty parser. View disposal and app quit
detach; accepted pane/tab closure terminates the corresponding terminal. Real
child exit enters the existing exit policy. A connection failure does not pretend
the shell exited. Reattach applies the latest resolved appearance before replaying
the snapshot, while retaining application-controlled cursor and terminal modes.

### Resolved launch configuration

The lab launcher builds an arm64 native Ghostty artifact from the same v1.3.1
revision as the previous prebuilt library. The numbered vendor patch adds one
owned JSON export from Ghostty's finalized configuration. Ibudo therefore uses
the existing recursive imports and configuration sandwich for commands,
environment variables and cursor colors. It does not implement another parser.
The local artifact is ignored by Git and selected only in this isolated checkout;
without it the package keeps using its original remote artifact.

New PTYs receive the resolved command and environment. Shell commands retain
Ghostty's shell expansion and login-shell invocation; `direct:` retains the exact
native argument array. Configured environment values override the inherited
environment. Ghostty's `env =` reset and `env = KEY=` removal semantics are
resolved before transmission. Reconnecting to an existing terminal ignores new
launch settings: its process, environment and working directory stay alive.

Cursor RGB defaults are shared with the headless parser. Cell-relative cursor
colors and cursor text remain native-renderer settings. Snapshots restore
application OSC12 overrides, and live configuration updates clear stale replay
colors. OSC112 clears the canonical override so later defaults can take effect.

## Verification on 2026-10-27

Evidence is in `evidence/full-app-2026-10-27/`. This is the full application, not
the standalone terminal demonstration. The final server was PID 38033.

| Scenario | Observed result | Evidence |
| --- | --- | --- |
| Tabs and nested splits | Three independently addressed terminals; distinct shell PIDs and CWDs | `nested-splits-inventory.json`, `nested-splits.png` |
| Focus and resize | Commands reached the focused split; opening the file sidebar resized terminal columns; tab switching/reordering retained terminals | `file-preview.png`, runtime trace in the isolated state directory |
| Busy pane close | Cancel preserved the terminal; confirm ended only that terminal | `after-busy-close.json` |
| Whole-tab close | Existing local-control action closed both terminals in the addressed tab; siblings retained their PIDs | `whole-tab-close-response.json`, `before-whole-tab-close.json`, `after-whole-tab-close.json` |
| Natural exit | `exit 37` reported code 37 and applied the configured last-pane/tab-close policy | `final-natural-exit.json` |
| Normal quit/relaunch | Same server, terminal IDs and shell PIDs, no duplicate shells; nested layout, CWD and title restored | `final-before-reconnect.json`, `final-viewer-offline.json`, `final-after-reconnect.json` |
| Shell state and Vim | `C_PERSISTED` remained set in PID 41680; Vim remained alive in the other split across relaunch | `final-restored-state-detail.png`, `process-start-times.txt` |
| Accumulated history | Canonical snapshot retained markers 1–319 in order; native first-page crop had zero differing pixels after reconnect; final lines remained visible | `final-checks.json`, `history-before-detail.png`, `history-after-detail.png`, `final-restored-state-detail.png` |
| Cursor | Configured blinking bar rendered in the native view, including visible/hidden phases; reconnect query returned `5 q` | `cursor-final-phases.png`, `after-live-reload.json` |
| Offline configuration change | Reattach picked up temporary foreground `#abcdef` without replacing the shell | `after-offline-config.json` |
| Live configuration reload | Ibudo's Reload Terminal Config restored original Gruvbox foreground `#ebdbb2`, background `#1d2021`, and blinking bar | `after-live-reload.json` |
| New pane after relaunch | New UUID/PID did not collide with any closed server terminal; idle close did not prompt | `new-pane-after-relaunch.json` |
| Nonterminal pane | File sidebar followed the shell-reported CWD and opened/closed `fixture.txt` beside the terminal | `file-preview.png` |

The cursor check found and fixed an actual replay defect: native Ghostty's RIS
reset changed a configured bar to a block. The snapshot now emits the canonical
cursor shape and blink state, including TUI overrides. Native regression tests
cover the reset and restoration; eight server cases cover cursor variants.

The quality review also found and prompted fixes for reused numbered pane IDs,
stale appearance on reattach, and incorrect signal numbers. The final Go race
suite passes, quit-policy tests pass 5/5, and native cursor/configuration tests
pass 2/2. The final signed Xcode build succeeds. Repository file-length lint has
66 warnings and zero errors; thresholds were not changed.

The quality review rechecked the fixes and runtime evidence and found no
remaining blocking findings for this isolated local integration.

Production Ibudo configuration/keymap hashes remained unchanged. The lab's
control socket and signed keychain group are separate. The production endpoint
record changed during the run and belongs to a separate production app process;
the lab publishes only its own endpoint. No production database was copied.

## Configuration gap verification on 2026-10-27

Evidence is in `evidence/config-gaps-2026-10-27/`.

| Scenario | Observed result |
| --- | --- |
| Shell command and environment | Native configuration expanded the quoted environment argument to `phase-a with spaces`; literal quotes, dollar signs and equals signs remained intact; removed override was absent. |
| Direct command | Native `direct:` parsing delivered `["direct", "", "tail"]`, including the empty argument. |
| Reconnect and changed launch settings | Server 64723 and shell PIDs 64744–64746 survived reconnects. An existing pane retained phase A while a new pane received phase B. Direct-command PID 77102 also survived; no duplicate launches occurred. |
| Cursor RGB and text | Cyan cursor/red text survived reconnect with zero differing pixels in the compared native crop. Offline configuration change applied the second RGB color without replacing the process. |
| Cell-relative cursor | Live reload rendered the current cell's green foreground as the cursor fill, retaining red cursor text; reconnect preserved that rendering. |
| Same-path imported-file reload | After the reload fix, the same PTY reported theme → cyan → second RGB → theme through explicit reloads, including an edit without changing the import path. |
| Restore original configuration | Lab TOML was restored byte-for-byte. Final cursor query was `#ebdbb2` and blinking bar (`5 q`), identical before and after viewer reconnect. Production config/keymap hashes were unchanged. |

The checks found two additional configuration reload defects: the native
controller retained its original base source after a reload, and matching source
fingerprints skipped edits within imported files. Explicit reload now rereads
imports and updates the base source only after successful validation. Both native
regressions failed before the fix and passed afterward. Cursor replay now also
restores application OSC12 colors, and canonical OSC112 clears the override
instead of retaining a stale default.

Six focused native tests, twelve existing theme regression tests, the focused
adapter reload test, and the Go race suite pass. The signed full-app build
succeeds; file-length lint reports 66 warnings
and zero errors. The quality reviewer checked the implementation and final
runtime evidence and found no remaining blocking findings.

Test-only tabs were closed. The server was then deliberately restarted to replace
the temporary fixture shells with normal login shells. This cleanup is separate
from the reconnect proofs. The final server is PID 90862; shell PIDs 90906, 90907
and 90908 remain unchanged across the final viewer reconnect. The app is left
open with its original three tabs and nested split layout, normal configuration,
and theme-following cursor. Server-restart process continuity is still not claimed.

## Current boundary

- This proves the local server works inside Ibudo's existing app structure.
  Remote transport and managed SSH integration remain outside this slice.
- The server must remain alive for process continuity. Durable PTY history and
  orphan reconciliation are not implemented. A replacement server reports
  earlier terminals as lost instead of respawning them (see "Durable terminal
  identity" below).
- The lab does not install Ibudo's nvim/tmux helper integrations into the user's
  configuration. The terminal's own shell integration and local-control endpoint
  are present; remote/tool-provider behavior is not claimed by these checks.
- The helper now ships inside the isolated development app. Release artifact
  publication and notarization remain separate work.

## Bundled startup and themed loading screen — 2026-10-28

The isolated `.app` now embeds and signs `Contents/Helpers/terminal-server` and
its VT libraries. The app invokes the helper's `--ensure` mode, which serializes
startup across app instances, probes protocol compatibility, and starts a detached
server only when the endpoint is absent or demonstrably stale. It preserves live
incompatible endpoints and refuses to overwrite non-socket files. No external
Python script, backend folder, or login service is required to open the built app.

`LocalServerStartupView` withholds `MainWindowView` until startup succeeds.
`LocalServerStartupScreen` uses the existing IbudoTheme font/colors and
WindowGlassBackground with shared AppAppearanceState. The verified lab settings
were Maple Mono, background opacity 0.3, and regular glass. Startup failure stays
on that screen with Retry. Connection loss after startup uses a per-pane status
overlay, never terminal scrollback. Retries continue with bounded backoff. A
server replacement during an attached viewer reports the process ended rather
than creating a shell under the old ID; the PID check is not durable identity.

Evidence: `evidence/startup-2026-10-28/`.

- Packaged helper: eight concurrent starts produced one server; reuse retained
  its PID; stale-socket recovery, incompatible endpoint preservation, non-socket
  preservation, and replacement-without-shell-creation all passed.
- Opening the `.app` directly started server PID 28715. Quitting and reopening
  preserved that server and shell PIDs 28722, 28724, 28725, 28726 with no duplicates.
- A deliberately held startup lock exposed the loading and failure screens.
  Accessibility inspection showed no terminal views until Retry succeeded.
  The themed Retry restored the three tabs and nested splits with the same PIDs.
- UI command execution printed `BUNDLED_SERVER_OK`; its terminal remained alive
  through subsequent viewer rebuild/relaunch and splash Retry checks.
- Go race tests, final Xcode build, strict deep signature verification and
  file-length lint passed. Lint had 66 warnings and zero serious violations.
- Quality review found a stale async startup-task ownership race and an ended
  session close-state issue; both were corrected and re-reviewed.

The updated app is left open on its existing split workspace. Remote, durable
server-instance identity across viewer launches, workspace reconciliation and
process survival over server death/reboot remain outside this change.

### Splash/titlebar transition correction

The initial themed splash applied `.current` window chrome, which wrote a
negative `additionalSafeAreaInsets.top` onto the shared content view. That inset
survived the swap to the workspace and overlapped terminal headers with its tab
bar. The splash now sets only transparency/title visibility, leaving all titlebar
geometry to the existing workspace coordinator. No second splash window exists.

Fresh-window verification covered immediate readiness and a forced failure/Retry
transition. Both show terminal headers below workspace tabs. Screenshots and
unchanged server/shell inventories are in `evidence/splash-inset-2026-10-28/`.
The independent reviewer inspected both corrected layouts and found no remaining
issues. Build, strict/deep signing verification and file-length lint passed.

## Locale handoff correction — 2026-10-28

The adapter captured the GUI process environment before Ghostty initialized its
macOS locale. Server-owned shells received that stale snapshot as their complete
environment and fell back to `C`, even while the daemon had `en_US.UTF-8`.
With the user's Unicode prompt this reproduced `ls  ls` redraw artifacts; the
same shell/config/input with UTF-8 rendered each command once.

Server launch environment assembly now follows TerminalController construction.
It refreshes LANG from Ghostty's initialized process environment, applies explicit
launch overrides afterward, and retains resolved Ghostty configuration overrides
as the final layer. Existing LC_* values are preserved. Reattaching still retains
the original shell process and environment.

Four focused tests pass, including three missing/empty/stale-LANG cases and locale
override precedence. A terminal created through the rebuilt app had UTF-8 locale,
five clean `ls` prompt lines, and zero duplicate redraws before/after viewer
reconnect. Its PID remained 75450 on server 28715. Evidence is under
`evidence/locale-2026-10-28/`. The verified new terminal is left open in Tab 4;
the original tabs and running shells remain intact with their original environment.

## Hidden terminal graphics memory checkpoint (2026-10-28)

The active layout contained three workspace tabs, eight split slots and nine
terminal sessions. Tab 1 had two split slots with three terminal tabs, Tab 2 had
two terminals, and Tab 3 had four. With Tab 3 selected, five terminals were hidden.
The original viewer footprint was 648.5 MiB, including 380.8 MiB attributed to
IOSurfaces; the daemon was 26.8 MiB, excluding shell/child processes.

Server-backed terminal hosts now report pane-tab visibility and actual window
attachment to Ghostty. The native macOS Metal patch trims hidden swap-chain
render targets to 1x1, keeping the layer's last presented image. It preserves
terminal/parser state, history, selection, viewport, server subscription and
metadata processing. Returning to the pane forces redraw and recreates targets
at their normal dimensions. It does not destroy/reconnect the terminal, unload
font resources, or remove renderer threads. Direct local and SSH handles do not
receive this new host visibility policy.

Trimming acquires GPU permits without waiting and returns every acquired permit
on all paths. It skips busy frames rather than blocking under the draw lock;
there is no deferred trim retry in this checkpoint. Target resizing and direct
AppKit draws use the same mutex. Renderer visibility is restored before drawing.

After visiting all nine terminals, including the nested terminal tab, and
returning to Tab 3, footprint was 386.7 MiB with 109.4 MiB of IOSurfaces. After
additional history, Neovim and output stress tests and removing the disposable
test panes, footprint was 440.7 MiB and IOSurfaces remained 109.4 MiB. These are
same-layout observations, not a matched production-Ibudo benchmark or a claim
that all background memory is freed. Server footprint after the test terminals
was 34.1 MiB; exited-terminal cleanup remains separate work.

Evidence: `evidence/hidden-rendering-2026-10-28/` and the earlier baseline in
`evidence/memory-2026-10-28/`.

- 38 focused component tests passed, including host visibility, window detach
  and stale-host reparenting checks. Native library and full isolated app builds,
  strict/deep signature verification, and file-length lint passed (zero serious
  findings).
- A controlled-rate 3,500-line history run retained the same viewport starting at
  line 0566 and the same text selection across hiding/showing. This is older than
  the daemon's 2,000-line snapshot limit and confirms the client state was kept.
- Neovim retained cursor row 250 and its viewport across repeated workspace
  switching. The captured cursor/viewport region matched exactly. A subsequent
  `j` key moved to row 251 without a focus click. Split creation/removal exercised
  resizing; further switching during background output completed without hangs.
- Background output reached all 80 steps; the persisted title changed to
  BACKGROUND-048 while the terminal was hidden. A separate hidden shell exited
  with code 7 and its pane was removed by the app.
- All pre-existing terminal identities, shell PIDs, tab IDs and pane IDs survived.
  The original Tab 3 is selected; disposable test panes were removed.
- Independent quality review found no confirmed blocker in the change. It
  specifically checked nonblocking permit acquisition, visibility ordering,
  existing metadata delivery and retained terminal state.

An unpaced 3,500-line burst in a visible test pane overflowed the existing
128-event viewer queue and triggered reconnect. The server log records the same
failure before this change at 14:57:10 and 15:09:53, and during this check at
16:09:05. Sustained-output backpressure and preserving history across those
reconnects remain unresolved integration gaps. This memory change does not fix
that transport policy. Remote remains deferred.

### Neovim tab-switch beachball investigation (2026-10-28)

A user-reported delay/beachball after the memory checkpoint was reproduced with
Neovim open in Tab 1. The captured main-thread stack was blocked in
`SessionPersistenceCoordinator.recordDispatch` → `SessionStore.replaceCurrentSession`
→ the shared GRDB `DatabaseQueue`. Its worker was decoding file-search cache rows,
including ISO8601 dates. One 29,765-row load took 14,840 ms, of which 14,066 ms was
materialization. This sample did not implicate renderer trimming or the server.

`FileSearchIndexStore` now fetches a coherent snapshot of root/status/row copies
inside the read transaction, then releases the queue before decoding, search
scoring/sorting, and measurement callbacks. Retained-generation batches retain
their own root identity for validation. Session-save tracing now includes the
actual write duration while preserving separate success/failure event names.

Verification:

- All three concurrent-write regression cases fail on the previous implementation
  and pass with the repair; existing 26 file-search storage tests and all 43
  session-persistence component tests pass. File-length lint has no serious violations.
- Fourteen real tab switches completed without the reproduced stall. Tab-switch
  session saves measured 6–29 ms while a background cache decode took 4,501 ms.
- The local server PID, all ten live PTY identities/PIDs, and the user's Neovim
  processes survived the client restart. The three-tab layout remains intact.
- Independent quality review found no correctness issue in the storage repair.
- Evidence: `evidence/tab-hang-2026-10-28/`, including before/after process samples
  and trace records. The cache was not cleared for this verification.

SQL row fetching still shares the persistence queue; this repair removes the
observed multi-second decoding blockade, not every possible storage delay.
Remote remains deferred. The memory optimization and this repair remain
uncommitted pending user acceptance.

## Sustained-output resync (2026-10-30)

A viewer whose 128-event queue fills is no longer disconnected. The server stops
queueing its output, keeps draining the PTY, and once the queue empties sends one
canonical snapshot followed by later output in sequence order. Deferred status and
exit events follow that snapshot. Viewers without an emulator (control/list and
the tmux comparison) keep the old close-on-overflow behavior. The client resets
its query filter on every snapshot so skipped partial escapes cannot swallow the
snapshot's leading reset. Each lagging viewer connection logs one
`viewer lagging, will resync` line.

Evidence: `evidence/resync-2026-10-30/`.

- `backpressure_test.go` failed on the old server with `viewer queue overflow` and
  EOF; it passes (5/5 repeats) with the resync. Full Go race suite passes.
- Bundled helper on a throwaway socket: 50,000-line burst with a 3 s reader stall
  produced one resync snapshot then 174 ordered output events; still attached.
- In-app after a graceful server restart: a ~38 MB burst (200,000 numbered lines)
  logged one resync for that pane, no overflow or reconnect overlay, workspace tab
  switching stayed responsive, output ended at L200000 and input still worked.
- Server SIGKILL with the app open: every pane showed the "local server restarted"
  overlay; the replacement server created no shells. Quit/reopen restored the
  layout with fresh shells. A SIGTERM stop removed the socket; reopen started a new
  server from the bundled helper.

After the server restarts, live-terminal counts are below the pane count because
panes attach lazily: a shell starts only when its pane is first shown. Tracing
confirmed the lab layout has 9 terminals, and opening the last unvisited tab
raised the count from 6 to 9.

## Headless scrollback (2026-10-30)

The server's headless terminal used `max_scrollback = 2000`. The C header calls
this "lines", but libghostty treats it as bytes (`Screen.zig`, `PageList.zig`),
so history was clamped to its minimum: about 1,100–2,000 lines. The "2,000-line
snapshot limit" noted earlier was this byte limit. The server now uses
10,000,000 bytes, Ghostty's default `scrollback-limit`. That is the same limit the
client's own Ghostty surface keeps. The user's `scrollback-limit` now reaches
the server; see the next section.

- At 80 columns, 10 MB holds about 9,000 lines. A worst-case full-history
  snapshot is about 0.9 MB and is built in about 10 ms. A full terminal uses
  about 18 MB of server RSS.
- `TestSnapshotKeepsDeepScrollback` checks that markers from a 5,000-line history
  are retained; it fails with the old value. The full Go race suite passes.
- Live lab server: markers L00001, L02500 and L05000 survived both a lag-triggered
  resync snapshot and a reconnect snapshot.
- Retained lines depend on width because the limit is in bytes. With a 5,000-line
  history, all lines were kept at 80 and 120 columns. The oldest kept line was
  L01246 at 188 columns and L02069 at 250.
- In-app quit and relaunch with a very wide pane: the history restored down to
  L01010 and ended at `HIST_DONE`. The output was visible about 3–5 s after
  launch, and no unresponsiveness was observed. The replay time was not measured
  separately. Evidence: `evidence/scrollback-2026-10-30/`.

## Configured scrollback limit (2026-11-01)

`attach` carries `scrollbackLimit`, Ghostty's finalized `scrollback-limit`,
exported through `ghostty_config_host_configuration`. `ghostty_config_get`
cannot read `usize` values. The server passes it unchanged as `max_scrollback`.
Omitting it keeps 10,000,000.

- Units: bytes, default 10 MB (`Config.zig`). Ghostty's own `Termio` passes
  the value straight to `max_scrollback`. Retention is page-granular: at 80
  columns every value up to about 1 MB keeps the same minimum of about 790
  lines.
- Creation only, like Ghostty ("only affect new terminal surfaces"). The C API
  has no setter for a running terminal, and a reattach ignores the field.
- Renderer: the native surface applies the same config limit to the replayed
  snapshot, so visible history is the smaller of the server's creation limit
  and the surface's current limit. After a config change and relaunch, an
  older terminal keeps its server limit while its new surface uses the new one.
- `TestScrollbackLimitAppliesOnCreation` covers `0`, the default, and a
  reattach that cannot change the limit.
- Lab check at 253 columns, `seq` of 5,000 lines: a tab created with
  `scrollback-limit = 100000` kept L04808–L05000 on the server, and a tab
  created before the change kept L02218–L05000. With the default config
  restored and the app relaunched, the native views scrolled to the same
  oldest lines. With the renderer at 100 KB, the older tab showed only from
  L04808. Evidence: `evidence/scrollback-limit-2026-11-01/`.

## Durable terminal identity (2026-10-30)

Before this change, attaching an unknown terminal ID created a shell. After the
server died, restored panes silently got fresh shells, and the only guard was the
server's PID (`expectedServerPID` / `server-replaced`). That guard has been
removed.

- The server records each terminal ID in `<state-dir>/terminals.json` before
  spawning it (atomic temp-file plus rename). If the write fails, the attach
  fails and nothing spawns. Terminating an ID removes it.
- At startup, every recorded ID is treated as lost. Attaching a lost ID returns
  `lost` and spawns nothing. Only `recreate: true` starts a fresh shell under the
  same ID. See `TerminalServer/PROTOCOL.md`.
- The client shows a full-pane, themed overlay (`LocalServerPaneStatusView`,
  passed in from the app as a view factory) with a "Start New Shell" button.
  The button focuses that pane's terminal, because the overlay swallows the click
  that would normally focus it.
- This matches tmux semantics: the processes die with the server. Recreating is
  explicit, as with tmux-resurrect.
- Verified: Go race suite; `verify-startup.py` (6/6, including
  `replacement_reports_lost_without_spawning`). In the app:
  - A normal quit and relaunch kept the same server and shell PIDs.
  - Killing the server with SIGKILL (app open or quit) spawned 0 shells, and the
    panes showed the overlay.
  - "Start New Shell" recreated the shell, and typing reached it without a click
    (text-selected, button-only and sibling-pane cases).
  - Evidence: `evidence/identity-2026-10-30/`.
- Reconciliation is lazy, per pane on first attach. There is no startup sweep:
  one that kills whatever the app's layout lacks could kill running sessions.

## Exited terminals and tombstones (2026-11-01)

- A natural exit records its code in the ledger. After a server restart,
  attaching that ID returns `exited` with the code, so the app's exit policy
  closes or replaces the pane, as it would have without the restart.
- The client acknowledges `exited` with `terminate`. Terminating an ID, whether
  from a pane close or an acknowledgement, removes it from `list` and the
  ledger, frees its emulator once the shell has exited, and blocks late
  attaches. Previously every exited or closed terminal kept its emulator
  (about 18 MB) until the server stopped.
- Orphan check: closing a tab that had not been shown since relaunch still
  terminated its shell, because restored panes get runtime entries even though
  they attach lazily. The exit router's sibling `destroy` path only runs for a
  single-pane tab, so it has no sibling to orphan. No orphan path was found.
- Known gap: a pane closed while the server is unreachable keeps its ledger
  entry. That entry is only an ID and never respawns.
- Close confirmation for unshown panes: a pane not shown since relaunch never
  attaches, so it never learned its shell was running, and closing it skipped
  the busy prompt and killed the job. Each session now asks the server for its
  status once at creation, without starting the server. Verified in the app
  after relaunch: a busy unshown tab returned `confirmation_required`, and an
  idle one closed without a prompt. The probe's busy value is not refreshed
  until the pane is shown, so a job that ends while the pane stays hidden
  still prompts, matching how a detached pane is already treated.
