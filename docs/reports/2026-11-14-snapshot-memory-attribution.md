# Snapshot encoding memory attribution

Status: bounded streaming implemented, verified and committed at this checkpoint;
not yet installed in production. Sol review approved. Production remains on implementation commit
`59cb0444`. This report follows the
[post-install retest](2026-11-14-post-install-memory-retest.md).

## Confirmed cause

Large terminal snapshots passed through `encoding/json.Encoder`, which builds a
complete base64 JSON frame in a shared `sync.Pool` buffer. Ordinary output and
small events can reuse those oversized buffers. Closing the terminal does not
remove the pooled buffers immediately.

A disposable server running the real server entrypoint reproduced the growth.
After three 24-terminal cycles and 60 seconds idle it held 200 MiB physical
footprint and 138.06 MiB HeapAlloc. Diagnostic GC reduced those to 119 MiB and
51.78 MiB. The post-GC profile attributed approximately 51.20 MB to
`bytes.growSlice` through the terminal writer's JSON encoding, mostly
`encodeByteSlice`. A second diagnostic collection with `debug.FreeOSMemory`
reduced footprint to 41 MiB and HeapAlloc to 4.50 MiB.

The first post-GC profile is valid evidence of retained encoding buffers.
Profiles taken without a fresh collection reflect the preceding GC and must not
be described as the current live heap. The buffers survive one collection as a
pool victim cache; this is not evidence of permanent object leakage.

Fable 5.2 Medium independently reviewed the source and measurements, confirmed
this attribution and recommended streaming. It correctly rejected attributing
production's entire 166 MiB footprint to this probe alone. Its required longer
idle comparison and Swift compatibility checks are completed below.

## Change

`TerminalServer/event_writer.go` uses ordinary JSON encoding for data up to
64 KiB. Larger events marshal only metadata, then stream the unchanged padded
base64 payload through an unpooled 32 KiB buffer into the same newline-terminated
JSON object. All metadata still comes from the existing event schema.

The existing five-second connection deadline covers the entire event. Write,
base64 padding-flush and final-flush failures terminate the writer as before.
The Swift client assembles newline-delimited frames, parses a JSON dictionary
and reads `data` by key, so field order has no significance.

Restarting or clearing local state cannot prevent the next large snapshot from
repopulating the shared pool. Avoiding that allocation in the encoding path is
therefore justified. No GC tuning, periodic forced collection, allocator change,
scrollback reduction or native snapshot-copy optimization was added.

## Ordinary recovery A/B

Both probe binaries use Go 1.26.5 and the same libghostty-vt build, five live
sentinel PTYs printing one short line per second, and five cycles of 24 terminals
each printing 20,000 styled lines. There are zero explicit snapshot requests and
one reconnect per cycle. Each cycle closes only its own 24 terminals.

These are separate processes on the same device. The older process was already
in its idle phase while the fixed workload ran. Other device activity and GC
scheduling were not controlled. This is a repeated workload comparison, not a
claim that every sample or resync count is deterministic.

No forced GC, page release or induced memory pressure occurred in either A/B
run. Both completed successfully and returned to five terminals and 23 Go
runtime goroutines, matching their baselines. Footprint is physical footprint,
not RSS. Loaded values are samples, not guaranteed instantaneous peaks.

| Cycle | Old loaded MiB | Fixed loaded MiB | Old cleanup MiB | Fixed cleanup MiB |
| --- | ---: | ---: | ---: | ---: |
| 1 | 422 | 268 | 197 | 35 |
| 2 | 456 | 293 | 160 | 34 |
| 3 | 388 | 304 | 164 | 35 |
| 4 | 399 | 303 | 174 | 79 |
| 5 | 421 | 296 | 196 | 71 |

| After final cleanup | Old footprint MiB | Fixed footprint MiB | Old HeapAlloc MiB | Fixed HeapAlloc MiB |
| --- | ---: | ---: | ---: | ---: |
| Baseline before load | 8.02 | 8.05 | 1.17 | 1.18 |
| 60 seconds idle | 197 | 72 | 147.74 | 34.84 |
| 180 seconds idle | 136 | 42 | 52.03 | 1.56 |
| 300 seconds idle | 66 | 41 | 20.94 | 2.97 |

The fixed build uses 25 MiB less physical footprint at five minutes, approximately
38%, and recovers much sooner. It still does not return to its 8 MiB baseline.
The larger number of ordinary collections in the fixed run, 186 versus 58 at the
final sample, is consistent with a smaller retained heap and heap goal.

A warmed 4 MiB encode-to-discard microbenchmark measured 2.23-2.26 ms before and
2.42-2.48 ms with streaming. This is a modest encoding throughput tradeoff,
roughly 8-11%, rather than a latency win. It does not measure socket throughput.
The old warmed benchmark benefits from the oversized shared pool being reused;
its amortized allocated bytes are not a bound on retained buffer size.

## Native client and app allocation checks

A copy of the installed app used its own bundle identifier and
`IbudoMemoryAttribution` storage namespace. The first ad-hoc launch failed due to
copied restricted signing entitlements; removing them only from this disposable
copy allowed launch. The user requested retrying a denied Documents permission.
Only this copy's Documents decision was reset; its Files panel then loaded.

All six native panels were switched five times each in terminal and rendered
Markdown-preview contexts, 60 switches. No recorded panel state showed a load or
connection-unavailable error. The owned preview was closed and sidebar hidden.

Native heap snapshots showed a substantial home-directory Files search index:
20.56 MB of FileSearchRecord arrays and 29.23 MB of Swift string storage. After switching to the small fixture root, record arrays shrank to 384 bytes
and Swift string storage to 101,680 bytes. Total
malloc allocations were 84.5 MiB at baseline and 68.2 MiB after panel cleanup;
fragmentation rose from 11.3 to 23.6 MiB. Footprint was approximately 207 and
212 MiB. These observations do not establish an app-side leak or explain all of
production's app footprint. No Swift code was changed.

The normal embed script packaged the freshly built server into this copy, and
strict deep signature verification passed. After replacing only its disposable
server, the app displayed the restored terminal. The server then accumulated a
1.08 MiB canonical snapshot. Quitting and reopening the GUI preserved the PTY
and caused native reattachment through the streaming path. GUI-entered
`printf 'NATIVE_STREAM_%s\n' OK` reached the same shell and produced
`NATIVE_STREAM_OK`; server snapshot inspection verified it and the final loaded
history line. Native input is gated on receiving the snapshot in the Swift
session, so this checks the actual client path beyond source inspection.

## Production boundaries and remaining work

Read-only production `vmmap` still measured 165.9 MiB on PID 20379. Ghostty's
application-specific terminal pages were 64 KiB dirty plus 752 KiB swapped;
untagged mappings were 14.9 MiB dirty plus 126 MiB swapped. Malloc allocations
were 521 KiB with 18.8 MiB fragmentation. Therefore the whole footprint cannot be
explained as live scrollback. There is no current production Go heap profile;
untagged mappings remain incompletely attributed.

No production server/app restart, debugger attachment or forced collection was
performed. Production savings remain unverified. The new Activity timeout defect
remains tracked separately as IBD-30; this encoding change does not fix it.
IBD-24 stays open for production verification and remaining footprint analysis.

## Verification and evidence

- The bounded-write regression failed before streaming: a 4 MiB payload produced
  one 5,592,479-byte write. It passes with the 32 KiB encoding bound.
- Round trips cover threshold boundaries, all three base64 padding residues,
  escaped metadata and exact newline framing. Write-failure and stalled-reader
  deadline checks pass, as do existing slow-viewer/resync tests.
- Full Go race suite passed in 47.456 seconds; `go vet` passed. Normal server
  build, source fingerprint checks, signed embedding and strict verification
  passed. `git diff --check` passed.
- Sol reviewed the implementation, relevant callers, Swift compatibility and
  supplied runtime evidence. One round returned APPROVE with no blockers or
  should-fix findings. It did not independently rerun workloads.
- Temporary profiling hooks exist only in a Go test overlay under the ignored
  evidence directory, not in the product server.

Raw evidence and scripts: `.build/memory-attribution/`. The chart and compact
comparison are `comparison.html` and `comparison.json` there. Disposable apps,
processes and storage are removed after verification; source scripts, profiles
and small reports are retained. This checkpoint commits the reviewed streaming fix and reports. Production
installation remains pending.
