# IBD-131 terminal-server output measurements

Phase 1, based on `b18033de`. Only Go measurement tests were added. The measurements used standalone PTYs and an in-process test server path. No Xcode commands or running Ibudo processes were involved.

## Machine and commands

MacBook Pro `MacBookPro18,1`, Apple M1 Pro, 8 performance cores and 2 efficiency cores, 16 GiB RAM, macOS 27.2.1 (26B131), Go 1.27.4 darwin/arm64. Other work ran on the machine during the series. The load averages were 65.85, 26.87, and 13.39 near the start. Each cell reports the median of five serial runs and the observed min–max range.

```sh
sysctl hw.model machdep.cpu.brand_string hw.physicalcpu hw.logicalcpu hw.memsize
sysctl hw.perflevel0.name hw.perflevel0.physicalcpu hw.perflevel1.name hw.perflevel1.physicalcpu
sw_vers
go version
shasum -a 256 ./.build/terminal-server/vt/lib/libghostty-vt.1.0.0.dylib
uptime

cd TerminalServer
CGO_ENABLED=1 \
CGO_CFLAGS=-I../.build/terminal-server/vt/include \
CGO_LDFLAGS="-L../.build/terminal-server/vt/lib -lghostty-vt -Wl,-rpath,$PWD/../.build/terminal-server/vt/lib" \
IBUDO_BENCH=1 go test -run '^(TestOutputPipelineMeasurement|TestSnapshotMeasurement)$' -count=5 -v \
  > ~/.cache/ibudo-research/2026-11-21-ibd-89/ibd-131-raw.log 2>&1
```

The libghostty-vt dylib SHA-256 was `7eaba84a0a2e046fe89f978e702e9acaf3d7d793cf319ad62d7e823a4fbd78a9`. The linker emitted duplicate library and rpath warnings.

## Method

- `yes` piped through `head -c 4194304`, producing about 6 MiB at the PTY with ONLCR. `cat` read a roughly 50 MiB file with synthetic build diagnostics, ANSI SGR, wrapping, tabs and Unicode. The trickle used 160 writes of a colored prompt and short status line, paced 5 ms apart by a single subprocess. All ran in a 100×30 PTY. Sizes and rates use captured PTY bytes, including line discipline. Bulk byte counts varied slightly and stayed within 0.1% of the expected ONLCR-expanded counts.
- The test mirrors the 32 KiB hot loop in `server.read` and calls production emulator, event, viewer, resync and NDJSON writer methods. The attached case uses a 128-event queue and a Unix socketpair with a peer that drains promptly. Sequence increments count generated output events even when detached. The attached writer measures delivered output and resync snapshots separately.
- Per-call parser wall timing includes cgo and any scheduling delay inside the measured interval. Process CPU includes the timed Go path, PTY syscalls, read capture, allocation/GC, and for one viewer the writer and the socket drain goroutine. Child CPU and Swift client parse/render are outside that measurement. Parser CPU is estimated with a separate replay of the same bytes and read boundaries into a fresh emulator, timed with process `getrusage`. The resulting share is an estimate. Replay has no PTY waits or concurrent viewer and can differ from live CPU under scheduling and thermal load. Short paced writes are particularly sensitive to timer and wakeup overhead.
- Full scrollback is demonstrated by eviction of an oldest-line marker and stabilization of snapshot bytes (within 2%) after adding roughly another quarter of the initial fill. A PTY read completed under `terminal.mu` just before formatting. Its time to acquire that lock measures how long the reader has a chunk pending. A high-volume producer can also block on the kernel PTY queue during that pause. The reported lock time covers production snapshot formatting plus event metadata, and NDJSON sizing uses production encoding after release.

## 1. PTY read batching

Read percentiles are calculated within each run, then summarized across runs. Generated events per MiB are also reads per MiB.

| Workload / attached | PTY MiB | Min B | p50 B | p95 B | p99 B | Max B | Events/MiB |
| --- | --- | --- | --- | --- | --- | --- | --- |
| yes/attached=false | 6.000 | 2 | 12 | 15 (15–45) | 36 (24–114) | 1,024 | 78,417 (53,733–84,930) |
| yes/attached=true | 6.000 | 2 | 15 | 30 (30–51) | 57 (51–192) | 1,024 | 57,370 (40,696–59,308) |
| cat/attached=false | 50.569 | 102 (26–106) | 1,024 | 1,024 | 1,024 | 1,024 | 1,027 (1,026–1,027) |
| cat/attached=true | 50.569 | 110 (39–163) | 1,024 | 1,024 | 1,024 | 1,024 | 1,027 |
| trickle/attached=false | 0.010 | 67 | 67 | 67 | 67 | 67 | 15,650 |
| trickle/attached=true | 0.010 | 67 | 67 | 67 | 67 | 67 | 15,650 |

The attached viewer received these output events and snapshots. Skipped output is replaced by resync snapshots.

| Workload / attached | Delivered outputs | Skipped output % | Resync snapshots | Wire MiB |
| --- | --- | --- | --- | --- |
| yes/attached=true | 344,217 (179,858–355,179) | 0.36 (0.00–26.34) | 6 (0–235) | 66.65 (48.87–68.66) |
| cat/attached=true | 51,925 (49,309–51,926) | 0.00 (0.00–5.01) | 0 (0–18) | 76.36 (76.36–90.54) |
| trickle/attached=true | 160 | 0.00 | 0 | 0.04 |

## 2. Snapshot size and lock hold

| History budget | Raw bytes | NDJSON bytes | NDJSON MiB | Share of 64 MiB cap | Snapshot lock ms | Pending PTY lock wait ms |
| --- | --- | --- | --- | --- | --- | --- |
| 10 MB default | 799,048 | 1,065,566 | 1.02 | 1.59 | 4.93 (4.73–5.26) | 4.94 (4.74–5.28) |
| 512 MiB | 43,776,410 | 58,368,714 | 55.66 | 86.98 | 260.08 (259.93–330.52) | 260.09 (259.94–330.54) |
| 768 MiB | 65,721,666 | 87,629,054 | 83.57 | 130.58 | 410.61 (391.76–590.65) | 410.62 (391.77–590.65) |

## 3. Server emulation and CPU cost

| Workload / attached | Parse wall ms/MiB | Parse wall MiB/s | Replay CPU MiB/s | Replay CPU / path CPU % |
| --- | --- | --- | --- | --- |
| yes/attached=false | 23.35 (20.36–44.30) | 42.82 (22.57–49.10) | 64.2 (56.5–67.2) | 3.25 (3.05–4.18) |
| yes/attached=true | 22.39 (20.64–48.48) | 44.66 (20.63–48.46) | 69.9 (58.0–71.1) | 1.24 (1.17–2.17) |
| cat/attached=false | 2.52 (2.45–6.23) | 395.99 (160.45–408.28) | 496.6 (408.9–503.1) | 19.36 (9.72–20.12) |
| cat/attached=true | 2.80 (2.70–6.84) | 357.31 (146.28–369.84) | 494.4 (448.8–502.1) | 5.71 (4.97–5.93) |
| trickle/attached=false | 101.38 (54.16–308.12) | 9.86 (3.25–18.46) | 154.9 (144.0–179.4) | 0.46 (0.22–0.57) |
| trickle/attached=true | 110.98 (42.48–242.28) | 9.01 (4.13–23.54) | 170.4 (162.3–179.4) | 0.23 (0.11–0.30) |

Process CPU can exceed 100% of one core because the writer and PTY reader run concurrently.

| Workload / attached | Elapsed ms | PTY MiB/s incl. producer pacing | Process CPU ms | Process CPU ms/MiB | Process % of one core |
| --- | --- | --- | --- | --- | --- |
| yes/attached=false | 3,041.5 (2,762.1–5,348.7) | 1.97 (1.12–2.17) | 2,761.4 (2,541.6–2,978.5) | 460.2 (423.6–496.4) | 94.54 (47.52–99.97) |
| yes/attached=true | 2,913.1 (2,665.9–5,369.0) | 2.06 (1.12–2.25) | 6,810.6 (4,774.4–7,209.2) | 1,135.1 (795.7–1,201.5) | 247.47 (88.92–261.54) |
| cat/attached=false | 605.1 (558.8–2,385.0) | 83.57 (21.20–90.50) | 526.1 (499.6–1,189.4) | 10.4 (9.9–23.5) | 85.99 (44.93–89.41) |
| cat/attached=true | 961.2 (885.1–2,426.3) | 52.61 (20.84–57.14) | 1,791.0 (1,705.3–2,269.1) | 35.4 (33.7–44.9) | 182.04 (93.52–198.10) |
| trickle/attached=false | 912.0 (906.4–921.5) | 0.01 | 15.1 (10.4–29.4) | 1,476.9 (1,019.3–2,880.5) | 1.66 (1.15–3.20) |
| trickle/attached=true | 909.7 (907.4–910.5) | 0.01 | 27.4 (18.8–52.5) | 2,680.1 (1,841.8–5,136.1) | 3.01 (2.08–5.77) |

## Decisions

1. **Act on burst batching.** Use 128 generated events/MiB (8 KiB average reads) as the trial threshold for sustained output. Both bulk workloads clear it in every run. With one viewer, median process CPU per MiB rose 2.47× for `yes` and 3.40× for `cat`. Start with a single drain capped at 64 KiB and 3 ms, flush immediately when the PTY has no more bytes ready, and parse and frame once per drain. Keep parsing while detached and skip the event allocation, data copy and metadata construction when the viewer map is empty. Preserve sequence monotonicity. Ghostty can stage up to four 64 KiB buffers and uses a ~3 ms window for busy streams. Target under 128 events/MiB for sustained `cat` and at most 1 ms added p95 latency for the paced case before shipping. Trickle's high events/MiB reflects tiny paced writes and does not justify delaying them.
2. **Act on large snapshots.** Use 80% of the receive cap or a 16.7 ms lock hold as intervention thresholds. Default history clears both. Both stress cases exceed both thresholds and 768 MiB produces a frame too large for the client. The 64 MiB client cap includes base64, JSON metadata and the newline, so 48 MiB raw is an upper bound. Add an explicit oversized-snapshot protocol error before allocating the replay buffer, with a 60 MiB encoded-frame budget. That guard protects the connection. To address the measured PTY pause, try selecting a bounded recent-history tail before the first formatter pass and validate that it preserves screen state and unfinished VT sequences. Preserve full replay at the default limit. Tune the tail against the lock budget and verify attach and stale-viewer resync together. The guard alone still leaves time in the sizing pass.
3. **Defer replacing server emulation.** Revisit if the server parser accounts for at least 25% of attached mixed-output CPU after batching, or if separate Swift measurements show a user-visible bottleneck from the second parse. Mixed output replay reached about 494 MiB per CPU second with an attached-path share of 5.71%. Even the short-row `yes` case had parse capacity well above its observed PTY rate. These numbers justify reducing event overhead first. They cover the server only and cannot quantify combined app and server CPU.

Existing resync, event-encoding and deep-scrollback tests also passed. The three harness entry points skipped with `IBUDO_BENCH` unset (the trickle helper has its own subprocess gate).

```sh
# Run from TerminalServer with the CGO settings above.
env -u IBUDO_BENCH go test -run '^(TestOutputPipelineMeasurement|TestSnapshotMeasurement|TestOutputMeasurementTrickleChild|TestSlowViewerResynchronizesInsteadOfDisconnecting|TestResyncWaitsForQueuedOutput|TestEventWriterRoundTrip|TestSnapshotKeepsDeepScrollback)$' -count=1 -v
```
