# Server allocation ledger

Status: investigation in progress. App memory is deferred. The user authorizes
server restarts, checkpoint commits, coder-memory-test SSH workloads and safe reductions;
application behavior must remain intact.

## Stable checkpoints

- `905ccf77`: helper catalogs retain metadata instead of binary contents.
- `59cb0444`: bound server Git streams and autonomously expire abandoned results.
- `d090a9bb`: stream large terminal events without full-size pooled base64 frames.

## New reproduced retention

Normal cancellation can abandon a paged Files listing or a Git upload before
command submission. Existing cleanup ran only on later service requests. A
restart or new search clears the buffers but cannot prevent recurrence.

Clock-controlled regression tests fail before the changes and pass afterward.
Files pages now expire after their existing one-minute lifetime. Git input uses
its existing one-minute idle lifetime, renewed by successful chunks. Timers
capture only IDs, and deletion and renewal checks use the existing mutexes.
Successful paging and command submission are unchanged.

A real isolated service probe uploads two 4 MiB Git inputs and creates eight
Files result sets totaling about 6.9 MiB, then abandons them. Diagnostic collection
is used only to measure retained data, never as product policy.

| Sample | Before HeapAlloc MiB | Fixed HeapAlloc MiB |
| --- | ---: | ---: |
| Baseline | 0.50 | 0.50 |
| Abandoned | 17.01 | 16.86 |
| After 65 seconds and collection | 16.90 | 0.65 |

All eight old Files sets remain after expiry; all fixed sets are gone. Both
processes return to eight goroutines. These are live Go allocation measurements,
not claims of identical physical-footprint savings or production attribution.

## Snapshot copy

The native formatter already owns its output until the deferred native free.
`C.GoBytes` made an intermediate Go copy before append copied it again. Appending
from `unsafe.Slice` copies directly into the returned Go-owned snapshot while
the native allocation is still valid. No native lifetime, ordering, history or
scrollback limit changes.

A byte-equality benchmark of the same approximately 618 kB canonical snapshot
measured three runs per build:

| Build | Go bytes per snapshot | Allocations | Time ms |
| --- | ---: | ---: | ---: |
| Before | 1,245,256-1,245,310 | 11 | 4.385-4.392 |
| Copy once | 622,667-622,688 | 10 | 4.286-4.322 |

This halves Go allocation for this snapshot and is slightly faster in the
microbenchmark. It does not establish a sustained physical-footprint reduction.

## Allocation owners under investigation

| Owner | Lifetime and current evidence |
| --- | --- |
| Ghostty terminal pages | Native mappings tagged App-Specific Tag 1; retained for live or exited-but-open terminals, freed when closed and exited. Default scrollback cap stays 10 MB. |
| Snapshot buffers | Native formatter allocation plus one necessary returned Go copy; JSON streaming uses a bounded unpooled buffer above 64 KiB. |
| Viewer output queues | Bounded per viewer; lag drops stale events and resynchronizes. Deadline and backpressure regression suite retained. |
| Go heap/runtime | Untagged mappings are located but not fully explained. Current objects, uncollected garbage, free spans, released spans, goroutine stacks, GC metadata and profiler metadata measured separately. Released span virtual size is not physical footprint. |
| libc malloc | In the three-cycle probe, live bytes and allocation count return exactly to baseline: 150,720 bytes, 912 blocks. Empty malloc zones retain dirty/compressed pages. The pages are located, but the transient allocation owner is not yet explained. |
| OS threads | cgo creates worker threads; native stack dirty/swapped pages measured separately from Go goroutine stacks. Virtual stack reservations are not live memory. |
| SQLite | Connections close inside each storage operation. Disposable unbound probe reports zero SQLite allocation; production storage workloads still require verification. |
| Git | Receipt output expires after five minutes, inputs now after one idle minute; leases expire. Repository tokens are bounded, stable service bindings. |
| Files | Cursors bounded to eight/32 MiB and now autonomously expire; FSEvents streams have explicit stop/invalidate/release lifecycle. |
| SSH | Closed records and terminal tombstones preserve status and replay protection. Need quantify their per-cycle cost and retained helper/Git state. |
| Exchanges | Bounded request/receipt records; ten-minute timers; large snippets/results use unlinked spool files. |
| Activity/trace | SQLite-backed history and bounded trace files; IBD-30 persistence timeouts remain a separate defect. |

## Verification

Full Go race suite passed in 44.802 seconds; vet and diff checks pass. Sol approved
the expiry changes and native snapshot copy separately, with no blockers or
should-fix findings. Reviews used source and supplied evidence; reviewers did not
rerun workloads. Replacement-ID timer protection is covered by the clock-controlled regression
committed as `ea8ba767`. It passed with the original timer deadline while the
replacement input remained live.

Raw evidence and disposable instrumentation: `.build/server-accounting/`.
Profiling/native-accounting hooks exist only in ignored Go source overlays.
No product profiling listener or forced-collection policy is added.

## Recovery and diagnostic release

Three cycles of 24 terminals printing 20,000 styled lines each, five sentinel
terminals printing one line per second, zero explicit snapshots, one reconnect
per cycle. Both test processes returned to five terminals and 23 goroutines.

| Sample | Streaming only MiB | Copy once MiB |
| --- | ---: | ---: |
| 60 seconds idle | 39 | 81 |
| 180 seconds idle | 39 | 62 |
| 300 seconds idle | 41 | 40 |
| Diagnostic GC | 39 | 40 |
| Diagnostic Go page release | 39 | 40 |

The copy reduction does not prove faster idle recovery. Fewer allocations can
change GC timing; at 60 seconds the second run held uncollected garbage. At
180 seconds live HeapAlloc was already 1.53 MiB, but about 31 MiB of free heap
awaited the background scavenger. This is page-release latency after collection. No permanent forced-GC policy has been added.
Post-release HeapAlloc was 1.33/1.37 MiB. Default sampled pprof is too coarse for
exact attribution of these small heaps, and sampled totals must not override
runtime counters.

The macOS native allocator reported 150,720 live bytes and 912 blocks at baseline
and after every terminal batch, with 154,000 bytes/917 blocks during later
mapping-inspection samples. This rules out accumulating live malloc allocations
in this specific terminal workload. It does not cover every service or OS map.
Approximately 15.5 MiB remained fragmented across malloc pages. Apple's documented
`malloc_zone_pressure_relief(NULL, 0)` returned zero in both diagnostic runs and
did not reduce footprint. Go `FreeOSMemory` also did not materially change the
five-minute floor. Both diagnostic APIs remain outside product code.

Production packaging and strict deep-signature checks passed. Installed server
SHA256 equals the signed build:
`7585d650909a9850730e6a742b400ed389953a892cb6db62123588acc9bcc5f8`.
Activated server PID 46512, GUI PID 46968. Native mini reconnect reached Ready.
An attempted native input check hit an automation tab-control mismatch and closed
its newly reconnected tab; input was not validated by that attempt. Reconnect
restored Ready. This is not evidence of an organic product failure.

The user then changed the managed SSH test target to `coder-memory-test`, profile
`F211997D-B0ED-4449-8A2F-C51070CACF0E`, and opened it in Ibudo. This supersedes mini
for managed SSH workloads. Its server-reported helper is Ready, CWD `/home/coder`.
The pending production workload was interrupted before any mini SSH test
connection was created; it had completed two terminal cycles and loaded/closed a
third. Owned connections: zero. Owned terminals: 72, all cleanup attempted by
the harness. The interruption is intentional and not a product failure. A new
run will establish a fresh manifest after the user's workspace change.

## Post-install production stress, copy-once build

The `production-coder` run completed five 24-terminal batches, 200 local service
operations and 50 managed coder-memory-test helper/Files/Git discovery cycles.
The same three original terminal IDs/PIDs survived. No explicit snapshots,
forced collections or memory pressure were used. Server loaded samples were
291-310 MiB; ten-second cleanup was 51-86 MiB. Ten-minute idle footprint was
72 MiB, versus the already-warm 61 MiB baseline. This is not a clean-process A/B
or complete production attribution. Activity failures, pending, dropped and trace
failures were all zero before and after. The scripted workload reported PASS.

## Closed SSH Git transport retention

A disposable process ran 200 connect/helper-ready/Git-discover/ack/close cycles
against coder-memory-test. After two diagnostic collections at each checkpoint,
HeapAlloc was 0.49/1.63/2.48/4.05 MiB at 0/50/100/200 closed connections.
Goroutines returned to eight, native malloc to 80,832 bytes/867 blocks and live
terminals to zero. Completed acknowledged receipts remain until their normal
five-minute expiry; their zero reserved bytes are not leaked output.

The diff profile locates retained sshclient frame queues, process state and
helper-start captures reachable from `sshRemoteGit` through the connection's
retained receipt service. Restarting clears the objects but reconnecting recreates
them. `Close` now drops its client, retired transports and startup closure while
preserving repository bindings for lease release and all host-owned receipts.
Startup copies its closure under the mutex so concurrent closure cannot call nil.

Two regressions failed before the fix. The full Go race suite passed afterward
in 48.972 seconds, including existing post-disconnect receipt/expiry and transport
renewal tests. Vet and diff checks passed. Sol independently APPROVED with no
blocker or should-fix findings; it did not rerun workloads. The identical
200-cycle retained-heap comparison is running before production activation.
