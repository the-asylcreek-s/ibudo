# IBD-89 · Server/client architecture production check

Source review of Ibudo `478c36b1` against tmux, Rex, shpool, dtach, abduco, Zed, T3 Code, WezTerm, Zellij, mosh, Eternal Terminal, Ghostty and kitty. Six researchers each wrote one report. This document combines them. No experiments were run against the running app or server. Earlier work this builds on: [October spike](../spikes/2026-10-27-multi-machine-server-architecture.md), [October design](../specs/2026-10-27-ibudo-server-architecture-design.md).

## Verdict

The core design holds up against every tool studied:
- one detached PTY owner with headless Ghostty;
- snapshot and output subscription taken under one terminal lock;
- slow viewers resynced from a canonical snapshot without blocking the PTY reader;
- lost and exited tombstones;
- build fingerprint, installation identity and epoch.

Upstream tools that do better in one area are mostly weaker in another. Zed's queues are unbounded and it has no remote terminal reattach. Ghostty ships no reattach daemon. T3 replays transcript text, not emulator state.

The gaps are in the edges: unbounded queues, a half-finished attach, a single bad record that blocks startup, and missing locks. Fix those first. Measure the output pipeline before changing its design. Do not rewrite the wire format.

## Verified locally

These were checked by reading the source on `main`, beyond what the researchers reported.

| Claim | Evidence |
|---|---|
| A failed attach leaves the connection half-attached. `t` is assigned by `s.get`, then appearance validation or snapshot can fail. The handler `continue`s with `t` still set and without registering the viewer. Later attaches get `already attached`, input still reaches the PTY, and no output arrives. | `TerminalServer/main.go:549-600` |
| A stale viewer's deferred non-output events have no limit. | `TerminalServer/main.go:85,119-122` |
| The startup lock is released when `--ensure` returns. The serving process loads the ledger and binds without holding any owner lock. | `TerminalServer/service.go:127-142`, `TerminalServer/main.go:752-760` |
| A managed-SSH record that fails restore stops startup. Only JSON syntax errors are quarantined. | `TerminalServer/ledger.go:48-80`, `TerminalServer/main.go:756` |
| `PROTOCOL.md` documents protocol 2. The code says 3. | `TerminalServer/PROTOCOL.md:55`, `TerminalServer/service.go:18` |
| Closing the helper session closes primary, filesystem and Git together. | `TerminalServer/ssh_helpers.go:35-53` |

## Recommendations

### 1. Correctness fixes, small and independent

| # | Change | Size | Sources |
|---|---|---|---|
| 1.1 | **Make attach a commit point.** Mark the connection attached only after appearance validation and the snapshot succeed. On failure, clear `t` and send a typed retryable error. The Swift session retries with its existing backoff. | S | WezTerm, tmux/Rex, baseline |
| 1.2 | **Bound each viewer's backlog by bytes.** Cap the deferred slice and coalesce polled `status` replies, keeping only the latest. Keep correlated replies and lifecycle events (`exited`, `terminated`). Over budget, close that viewer only, and the client reattaches through the snapshot path. tmux caps at 64 MiB, Rex at 8 MiB, and T3 counts pending bytes. | S–M | all six reports |
| 1.3 | **Quarantine an invalid managed record instead of failing startup.** Log it, mark that ID lost, and keep serving. | S | baseline |
| 1.4 | **Hold an owner lock for the server's lifetime.** Take an exclusive `flock` on a state-directory lock before `newHostServices`/`loadLedger`, and hold it until exit. A second owner then fails fast instead of competing for the ledger. Keep the separate startup lock and the conservative socket probe. | S | T3, tmux |
| 1.5 | **Fix `PROTOCOL.md`** to say protocol 3. | S | tmux, WezTerm |

### 2. SSH remote helper

| # | Change | Size | Sources |
|---|---|---|---|
| 2.1 | **Check helper liveness on idle.** After the primary channel has been inactive, call the existing `control.health` with a deadline. Mark the generation unavailable after N consecutive misses. Today OpenSSH keepalive only proves the SSH master is alive, not the helper. | S | Zed (5 s ping, 5 misses) |
| 2.2 | **Recover helper channels without dropping the pane.** On a transient primary or filesystem failure, retry with bounded backoff over the same authenticated master and generation. Re-handshake and republish capabilities. Stop on an incompatible artifact, owner exit or exhausted retries. | M | Zed, T3 supervisor |
| 2.3 | **Record why the helper failed.** Add the stage (probe / upload / self-check / handshake / health / transport exit), reason code, duration and generation to the existing trace. Raw stderr stays out of logs. | S | Zed |

### 3. Measure, then decide

Do not change the design of these until there are numbers.

| # | Question | Measure | Act if |
|---|---|---|---|
| 3.1 | PTY read batching | read sizes, events per MiB, parser time under `yes`/large `cat` | many tiny events → bounded drain by bytes and time before parse/fan-out, skipping fan-out copies when no viewer is attached (Ghostty uses four 64 KiB buffers with a ~3 ms window) |
| 3.2 | App main-thread cost | time for main-actor JSON/base64 decode plus Ghostty feed per MiB | material → decode off the main actor and feed coalesced output in bounded slices. Keep the palette/mailbox workaround until a burst with palette changes proves larger slices safe |
| 3.3 | Snapshot size and lock hold | snapshot bytes and `t.mu` hold time at max scrollback | approaching Swift's 64 MiB receive cap → enforce a shared limit with an explicit failure, then consider chunking |
| 3.4 | Double emulation | server parse vs app parse vs transport, after 3.1/3.2 | server parse still significant → only then prototype render-state transport (L) |
| 3.5 | libghostty-vt 1.0.1 | rebase 4 patches, compare RSS on line-limited output, resize, image replay | no regressions → adopt (page reuse, resize fixes) |

Also add counters for resync count and cause, snapshot bytes and overflow closes, so 3.1–3.3 can be read from traces.

### 4. Design decisions that need an owner call

| # | Decision | Notes |
|---|---|---|
| 4.1 | **Should shells survive a server upgrade?** | This is the largest user-visible loss (baseline risk 1). Today restart means every shell is lost. Options: (a) keep it as is and make the loss explicit and rare, which it already is; (b) preflight a restart by checking the candidate is compatible before stopping the old owner, which T3 does (M); (c) move PTYs into a separate long-lived holder so the server can be replaced underneath them, as Eternal Terminal's PTY worker or dtach-per-session do (L). Recommend (b) now and (c) only if upgrades become frequent for users. |
| 4.2 | **Who controls terminal size when several viewers are attached?** | Every attach or resize changes the shared PTY size today. tmux uses policies (latest, largest, smallest), Rex and abduco use an owner. Only matters once multi-viewer is real. Until then, have the last active viewer win, and send the effective size to all viewers. |
| 4.3 | **Accept an older protocol on the local pair?** | tmux's researcher argues for additive capabilities. WezTerm, ET and Ibudo's current behaviour use an exact match. Recommend keeping the exact match locally, since app and server ship together. Use capability negotiation only for independently deployed remote owners. |

## Do not do now

These would be over-engineering for a single-user local app with SSH remotes.

- Binary or Protobuf wire format: no measured bottleneck, and base64 streaming already handles large frames.
- Screen-diff protocol or predictive local echo (WezTerm, mosh).
- Roaming UDP transport (mosh). SSH keepalive plus reconnect is enough.
- Resume from sequence number on the local socket. Revisit only for a remote owner if WAN snapshot cost is measured.
- Replaying unacknowledged keystrokes after reconnect: risks running commands twice.
- Per-session worker processes, unless owner crashes are actually observed.
- Persistent transcript or mutation receipts (T3). Only build them if lost output or uncertain writes become a reported problem.

## Already as good or better: keep

- Ordered snapshot followed by live output under one lock. `TerminalServer/main.go:564`
- Slow-viewer resync without blocking the PTY reader, covered by a burst test. `TerminalServer/main.go:74`, `TerminalServer/backpressure_test.go:11`
- Ghostty snapshot with parser continuation, which restores more than raw replay or a transcript.
- Lost/exited tombstones and the atomic ledger write.
- Startup lock, conservative stale-socket handling, and the server launched as its own app through LaunchServices.
- Remote helper verification: bundled upload, digest, handshake transcript, bounded queues and write deadlines.
- Host services identity, epoch and an invalidation cursor.

## Researcher reports

Full findings with pinned upstream commits and file:line citations are in `~/.cache/ibudo-research/2026-11-21-ibd-89/`:

| Report | Upstream pins |
|---|---|
| `ibudo-baseline.md` | Ibudo `478c36b1` |
| `tmux-rex-shpool.md` | tmux `3032aa3e`, shpool `238b9fb5`, dtach `b027c27b`, abduco `8c32909a`, Rex API rev 7 captures |
| `zed-remote.md` | Zed `2f808b3c` |
| `t3code.md` | T3 Code `59351577` |
| `wezterm-zellij-mosh.md` | WezTerm `ee6f3044`, Zellij `62cfa6c3`, mosh `decd9b70`, ET `bba566ba` |
| `ghostty-kitty.md` | Ghostty `6d244209` (libghostty-vt 1.0.1 `108cacb1`), kitty `aecc38dc` |
