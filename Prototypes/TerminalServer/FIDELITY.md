# Full-screen, scrollback and protocol comparison

This is the preserved pre-fix report. See [DIRECT-FIXES.md](DIRECT-FIXES.md) for the subsequent fixes and current evidence.

The extended comparison completed on 2026-10-27 in the isolated lab. **Neither backend passes the complete fidelity suite.** The earlier 16-check feasibility result remains valid for its narrower scope.

The accepted extended run used app PID 29114 and the existing server PID 17901. Both shell PIDs remained unchanged. [Machine-readable results](evidence/fidelity-2026-10-27/fidelity.json) retain individual checks, raw child-observed protocol bytes, and process IDs. Text captures and selected native PNGs are alongside them. Native screenshots of reconnected Vim and less were inspected.

## What worked and what did not

| Check | Direct Ghostty | Private tmux 3.8 |
| --- | --- | --- |
| Real Vim: unsaved buffer survives reconnect | Pass | Pass |
| Same Vim process, cursor edit, resize, exact saved file | Pass | Pass |
| Vim viewport text exactly identical | Fail: bottom rows differ | Fail: bottom rows differ |
| Real less: reopen at line 120, navigate to 160, exit | Pass, same process | Pass, same process |
| less viewport text restored exactly | Pass | Pass |
| All 319 numbered lines accessible through native scrolling before and after reconnect | Pass, 319/319 both times | Fail, 75/319 both times |
| Wrapped viewport text restored exactly after resize | Fail | Pass |
| Next output continues at the restored cursor | Fail | Pass |
| Native Up key in application-cursor mode | Fail before and after reconnect | Pass before and after reconnect |
| Native bracketed paste | Pass before and after reconnect | Pass before and after reconnect |

Vim used `/usr/bin/vim` 9.1 with configuration, swap and history disabled. It held `alpha/beta/gamma` only in memory, then reconnected. Deleting the second character and appending after resize saved exactly `apha_RECONNECTED/beta/gamma`. That proves editor cursor and buffer continuity. It does not prove that the rendered cursor or every blank row is restored exactly. The viewport comparison remains failed for both backends.

less used `/usr/bin/less` 668 against a disposable 240-line file. Its selected page, subsequent navigation and return to the shell passed. No user files or configurations were loaded by either program.

Native scrollback was measured with `scroll_to_top`, page-down and page-up actions followed by viewport reads. The direct backend exposed every numbered line in order before and after reconstruction. This proves access and ordering, not absence of all possible duplicate rows. Tmux's existing attachment uses its own screen and history; those older rows were not available through the native renderer's scrolling. We did not substitute tmux copy mode or `capture-pane` for native scrollback, and this result does not imply tmux discarded its stored history.

The direct wrapped-output replay replaced the visible wrap fixture with older history rows. This happened twice. No terminal content was reissued during reconnect. The native viewport result is a failure even if the text remains somewhere in stored history.

## Protocol results

Each of 15 queries ran with the native viewer attached and with it detached. The fixture entered raw mode, recorded the actual reply bytes and required one complete matching response. Both runs gave the same support pattern for each backend.

| Query family | Direct Ghostty | Tmux |
| --- | --- | --- |
| Status and known cursor position | Pass | Pass |
| Primary and secondary device attributes | Pass | Pass |
| Bracketed paste and mouse mode on/off reports | Pass | Pass |
| DECRQSS SGR status | No response | Explicit unsupported response |
| Set/query foreground and palette colors | No response | Pass |
| Kitty keyboard flags push/query/pop | Pass | No response |
| Terminal version | Pass | Pass |
| Character dimensions | No response | Pass |

Direct passed 11/15 requested query checks; tmux passed 12/15. These counts describe this selected matrix, not general protocol compliance. Device identity values were allowed to differ. The tmux DECRQSS result `DCS 0 $ r ST` is a valid negative response, not a malformed positive response.

The native input fixture separately enabled application-cursor mode and bracketed paste, destroyed and recreated the native surface, then recorded Up followed by a paste. Direct sent `CSI A` instead of `SS3 A` both before and after reconnect; paste delimiters were correct. Tmux delivered `SS3 A` and correct paste delimiters in both phases. This direct input defect predates reconnect. Mouse encoding and kitty key encoding were not tested; their rows above cover mode/query behavior only.

## Confirmed causes and remaining uncertainty

- **Cursor reconstruction is incorrect in the current formatter path.** A separate diagnostic round-tripped the snapshot between two headless instances of the same library, without AppKit, networking or a version mismatch. Appending `_TAIL` did not follow `REPLAY_ANCHOR`, both with and without history. [Raw result](evidence/fidelity-2026-10-27/headless-roundtrip.json). The pinned formatter restores the cursor before reconstructing tab stops; the latter moves it again. History also changes the restored vertical placement in this probe. Reordering cursor restoration alone is not yet proven sufficient for every history case.
- **The existing in-memory key adapter bypasses mode-aware encoding for ordinary arrows.** `TerminalHardwareKeyRouter.routeAppKit` maps Up directly to `ESC [ A`. Tmux translates this to the application's requested cursor mode; the direct PTY path does not. This is an Ibudo embedding issue, not evidence that Ghostty cannot encode application-cursor keys.
- **The direct query gaps match missing headless handling.** The pinned stream handler ignores DCS requests and OSC color queries. The size callback is not installed. The presentation filter suppresses those queries, so the native parser cannot provide a fallback reply. These need explicit server ownership and implementation.
- **The initial burst run was inconclusive for history parity.** Per-line flushed output left the direct viewer at sequence 1027 with only 143 lines; reconnect reached sequence 1173 and all 319. The server closes a connection when its 128-event outgoing queue fills, which is a plausible cause, but there was no contemporaneous queue-overflow log. We preserved [that run](evidence/fidelity-2026-10-27/first-burst-run.json) and made the final history fixture send one buffer, report file completion, and prove the native tail arrived. Burst delivery and disconnect reporting remain unresolved.

The initial source interpretation that `.screen` meant only visible rows was wrong. In this Ghostty implementation, `.screen` spans stored history and active rows. The runtime history result and the `PageList` selection implementation confirm that distinction.

Re-running the original 16-check suite on the same server after these history-heavy tests also exposed the direct replay defect: its baseline restoration, primary-screen return and detached-completion marker visibility failed, while tmux passed all 16. [Post-fidelity baseline](evidence/fidelity-2026-10-27/post-fidelity-baseline.json). The original clean-state success must not be generalized to sessions with accumulated history. This check did not establish that the process stopped while detached; it established that its expected output was not visible after replay.

After explicitly stopping the disposable lab server and starting fresh server PID 30816, both backends again passed all 16 original checks. [Fresh-state baseline](evidence/fidelity-2026-10-27/fresh-state-baseline.json). This preserves the earlier feasibility result while demonstrating why accumulated-history coverage changes the readiness assessment.

## Recommendation

Continue with **direct Ghostty as the intended backend candidate**, keeping tmux as the comparison implementation. Direct already fits native scrollback; the tmux attachment would need a separate history/scrolling integration. The direct failures are concrete work items, not evidence that server-owned PTYs are the wrong architecture.

The next implementation slice should correct snapshot placement and cursor restoration, route native input through mode-aware encoding, and implement the missing server query responses. Re-run these exact cases and the burst case afterward. The current prototype is not ready to become the production backend. Tmux remains a usable fallback for process persistence and full-screen app interaction, with its native-history and query limitations recorded here.

## Reproduce

```sh
just terminal-prototype --verify-fidelity
```

Alternatively launch the lab and press **Fidelity**. The suite writes `fidelity.json`, `fidelity-*` captures and `protocols/*-result.json` under `~/Library/Application Support/IbudoTerminalLab/evidence`. The archived run in this worktree will not be overwritten. The original **Verify both** suite remains available.

The diagnostic in `headless-roundtrip.go.txt` was run alongside a build-local copy of the unchanged `server/ghostty.go`, linked to the same pinned library. It reports the mismatch rather than asserting success. The original feasibility checkpoint is preserved in `.build/terminal-prototype/checkpoints/pre-fidelity.tar.gz`. No production integration or commits were made.

Xcode built the extended lab successfully. Repository `file_length` lint exited successfully with 66 warning-level findings and no errors. Python syntax and shell syntax checks passed. The quality reviewer found no blocking issue with the probes or the evidence-based comparison; the failed fidelity checks remain open implementation work.
