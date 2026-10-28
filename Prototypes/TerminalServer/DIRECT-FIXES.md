# Direct Ghostty fidelity fixes — 2026-10-27

The three requested fixes pass in the isolated native prototype. Direct Ghostty passes the full selected fidelity suite with both single-buffer and per-line history output. Both backends pass the original 16 checks after those runs, on the same server with accumulated history.

## Changes

- **Snapshot reconstruction:** rebuild cells and retained primary-screen history before restoring modes, margins, tab stops and the final cursor. Preserve blank physical rows and pending wrap, including wide characters. Patches apply only to the pinned build-local Ghostty source.
- **Native attachment:** wait until Ghostty's processed resize acknowledgment matches the view's requested grid before opening the attachment. Runtime traces caught 250×76 snapshots entering a renderer still at 49×19. The later resize had already lost the intended placement. The handshake fixes this without a timer.
- **Mode-aware input:** AppKit navigation keys now go through Ghostty's key encoder. The native Up-key fixture receives `SS3 A` in application-cursor mode, before and after reconnect; bracketed paste remains correct.
- **Canonical query replies:** the server handles DECRQSS, palette/default/cursor color queries and character dimensions. It uses canonical state and remains the reply owner while detached. Unsupported termcap requests receive a negative reply.

## Observed results

| Check | Direct Ghostty | Private tmux 3.8 |
| --- | --- | --- |
| Vim unsaved buffer, same process, cursor edit, resize and exact saved file | Pass | Pass |
| Vim visible cell text after reconnect | Pass | Pass |
| less selected page, navigation and return to shell | Pass | Pass |
| Native history access, normal and per-line output | 319/319 before and after | 75/319 before and after |
| Wrapped viewport restored exactly | Pass | Pass |
| `REPLAY_ANCHOR_TAIL` at the restored cursor | Pass | Pass |
| Native application-cursor Up and bracketed paste | Pass | Pass |
| Selected query matrix, attached and detached | 15/15 | 12/15 |
| Original checks after accumulated history | 16/16 | 16/16 |

Server PID **38101**, direct shell **38119**, and tmux shell **38324** remained unchanged across the normal run (app **41826**), burst run (app **42683**) and subsequent baseline. The server was not reset between these acceptance runs. No queue overflow was logged during the final burst; this finite fixture is not a sustained-load guarantee.

- [Normal fidelity results](evidence/direct-fixes-2026-10-27/normal/fidelity.json)
- [Per-line burst results](evidence/direct-fixes-2026-10-27/burst/fidelity.json)
- [Baseline after accumulated history](evidence/direct-fixes-2026-10-27/accumulated-baseline/verification.json)
- [Build identity](evidence/direct-fixes-2026-10-27/build-identity.json) and [verification logs](evidence/direct-fixes-2026-10-27/checks)

Tmux's remaining query differences are DECRQSS SGR (explicit unsupported reply) and kitty keyboard push/query/pop. Its native-history gap concerns this attachment path; it does not mean tmux lost its own stored history.

## Measurement corrections and retained failures

Vim's raw text comparison still distinguishes explicitly printed spaces from empty cells in the final blank row. The fixture now compares padded cell text without removing content, internal rows or overlong lines, and preserves the raw `viewportRestoredExactly` diagnostic. Native PNG comparison found identical tmux images and only a cursor-region difference for direct Ghostty; the final blank row is pixel-identical. [Pixel comparison](evidence/direct-fixes-2026-10-27/normal/vim-pixel-comparison.json).

An intermediate run exposed three history markers joined into a logical soft-wrapped line. All three occupied correct physical rows in the PNG, and that same soft-wrap representation existed in the snapshot before and after reconnect. The history probe now separately reports exact marker accessibility/order, hard-line rows and before/after logical structure. Both final runs have all 319 hard-line rows as well. The cause of that intermediate soft-wrap state was not established; its [raw snapshot, captures and result](evidence/direct-fixes-2026-10-27/history-diagnostic) remain available.

The [first fixed native failure](evidence/direct-fixes-2026-10-27/first-native-failure) and [resize-race trace](evidence/direct-fixes-2026-10-27/bootstrap-failure) are preserved, alongside the original [pre-fix comparison](FIDELITY.md). The successful assertions do not replace those records.

## Verification and recommendation

The native Xcode build passed. The Go suite passed, covering fragmented query requests, changed SGR/colors/dimensions, ten placement/mode cases and a 250×76 replay with 420 history rows. The 24 native key-routing tests passed. PTY smoke checks passed, including simultaneous 128 KiB input / 256 KiB output. Repository file-length lint passed with 66 warnings and no errors. Python and shell syntax checks passed.

The quality reviewer checked the implementation, retained failure evidence, final normal/burst/baseline results and build hashes. No implementation findings remained. Its final documentation correction was applied to the README's obsolete pre-fix summary.

Use **server-owned PTYs with headless Ghostty** as the preferred backend for the next prototype slice, keeping tmux as the reference. The tested native scrolling and protocol behavior now favor the direct path. This is not complete terminal-state serialization: arbitrary saved cursor state, per-cell hyperlinks, graphics, other queries, multi-viewer control and sustained transport pressure still need their own coverage. No production migration is included.

Reproduce on the same disposable lab server, in this order:

```sh
just terminal-prototype --verify-fidelity
just terminal-prototype --verify-fidelity-burst
just terminal-prototype --verify
```

Wait for each evidence JSON to report `complete: true` before starting the next. Inspect per-backend results: the aggregate fidelity result remains false because tmux retains the documented gaps. The isolated app, runtime resources and worktree remain separate from production Ibudo. No commits were made.
