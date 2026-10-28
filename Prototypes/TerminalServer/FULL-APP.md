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
- The server must remain alive for process continuity. Server restart recovery,
  durable PTY history and orphan reconciliation are not implemented.
- The lab does not install Ibudo's nvim/tmux helper integrations into the user's
  configuration. The terminal's own shell integration and local-control endpoint
  are present; remote/tool-provider behavior is not claimed by these checks.
- The helper now ships inside the isolated development app. Release artifact
  publication, notarization and persistent server-instance reconciliation remain
  separate work. The runtime replacement guard uses a process ID, not a durable
  server identity across viewer launches or PID reuse.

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
