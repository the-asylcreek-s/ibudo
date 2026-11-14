# Server allocation ledger

Status: investigation in progress. App memory is deferred. The user authorizes
server restarts, checkpoint commits, mini SSH workloads and safe reductions;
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
| Go heap/runtime | Current objects, uncollected garbage, free spans, released spans, goroutine stacks, GC metadata and profiler metadata measured separately. Released span virtual size is not physical footprint. |
| libc malloc | In the three-cycle probe, live bytes and allocation count return exactly to baseline: 150,720 bytes, 912 blocks. Empty malloc zones still retain dirty/compressed pages; diagnostic pressure-relief comparison pending. |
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
rerun workloads. Replacement-ID timer protection is source-reviewed; no dedicated
replacement-ID regression exists.

Raw evidence and disposable instrumentation: `.build/server-accounting/`.
Profiling/native-accounting hooks exist only in ignored Go source overlays.
No product profiling listener or forced-collection policy is added.
