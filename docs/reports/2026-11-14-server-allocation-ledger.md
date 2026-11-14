# Server allocation ledger

Status: server improvements committed, installed and stress-tested. Stop further
optimization at this checkpoint; residual VM attribution limits remain below.
App memory is deferred.
The user authorizes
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

## Allocation owners and remaining limits

This table reflects the final implementation. Later sections preserve earlier
measurements and corrections in order; historical pending/deployment statements
are superseded by the final acceptance checkpoint.

| Owner | Lifetime and current evidence |
| --- | --- |
| Ghostty terminal pages | Native mappings tagged App-Specific Tag 1; retained for live or exited-but-open terminals, freed when closed and exited. Default scrollback cap stays 10 MB. |
| Snapshot buffers | Canonical replay sizes then writes directly into exact Go storage. No native growable payload allocation or payload copy. JSON streaming uses a bounded unpooled buffer above 64 KiB. Large replay costs about 4-6 ms more in the measured text/image cases. |
| Viewer output queues | Bounded per viewer; lag drops stale events and resynchronizes. Deadline and backpressure regression suite retained. |
| Go heap/runtime | Current objects, free spans, released spans, stacks and metadata are measured separately in disposable probes. Full floor mappings locate excess charge in the Go arena; ZER/COW mapping retention is supported by independent probes. Why initial Go heap mappings become ZER remains unknown. HeapReleased counts advice, not guaranteed physical reclamation. |
| libc malloc | Live bytes/blocks return to baseline in terminal and image probes. Full allocation/free traces name snapshot formatter growth and image loading growth/final buffers. Direct snapshot formatting removes the former. Freed image pages remain charged; eight cycles did not establish a flat emptySmall floor. |
| OS threads | cgo creates worker threads; native stack dirty/swapped pages measured separately from Go goroutine stacks. Virtual stack reservations are not live memory. |
| SQLite | Connections close inside each storage operation. Disposable unbound probe reports zero SQLite allocation. Production Activity operations and health are checked separately; no claim of byte-exact production SQLite attribution. |
| Git | Receipt output expires after five minutes, inputs now after one idle minute; leases expire. Repository tokens are bounded, stable service bindings. |
| Files | Cursors bounded to eight/32 MiB and now autonomously expire; FSEvents streams have explicit stop/invalidate/release lifecycle. |
| SSH | Closed transport/client/startup references are released; receipt recovery and bindings remain valid. Pinned-toolchain churn retains 3,590 bytes/close over the last 100 cycles, then 1.28 MiB total heap after receipt expiry. Status/replay records and terminal tombstones intentionally remain. |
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

## Toolchain correction and native formatter candidate

Fable caught a toolchain confound: `go.mod`'s toolchain is a minimum, and the
build script's `go` mode inherited Homebrew Go 1.27.4, while production builds
explicitly use Go 1.26.5. The first SSH after-probe used 1.27.4; its numerical
before/after difference is not a controlled production-toolchain result. A fresh
fixed probe explicitly built with `GOTOOLCHAIN=go1.26.5` is running. The initial
source reproduction remains valid, but the measured savings require that rerun.

Fable read native stack logs and identified snapshot formatter `realloc` growth
as the large transient malloc owner. Its standalone growth-chain probe reproduced
empty malloc region retention. These live-set logs do not establish exclusivity
of that owner. Full floor vmmap separates the Go arena from off-heap mappings;
released-but-dirty arena pages are observable, not live Go objects. Fork/COW is
an expert hypothesis with standalone supporting evidence, not yet an exclusive
server attribution. A new pinned-Go reproduction did not initially show the same
fork/no-fork split, and is being investigated rather than treated as settled.

An ignored direct-buffer prototype uses the existing formatter size-query API,
then writes into one Go-owned snapshot buffer. The first prototype correctly
failed cursor/alternate-screen/placement regressions: our native replay patch
covered `format_alloc`, but not `format_buf`. A proposed `0004` patch applies the
same canonical `replayTerminal` to both buffer output and size-counting fallback.
Patched snapshot/image/continuation/backpressure checks pass. Sol and Fable find
no source-correctness blockers; no production installation yet.

Same-binary Go1.26.5 byte-equality benchmarks, three runs per path: text618kB
4.31-4.37ms allocating vs8.46-8.50ms direct; text plus1024x1024 RGB image,
4.80MB snapshot, quiet rerun7.34-7.53ms vs12.63-13.19ms. Go bytes and allocation
counts are unchanged; the candidate removes native growable-buffer allocation
and the native-to-Go payload copy. An earlier35ms image outlier coincided with
starting the24-terminal stress batch and is not silently discarded: a separate
quiet repeat is recorded. The time cost is real, so adoption requires a clear
native-floor improvement and actual post-install responsiveness verification.

### Corrected same-toolchain SSH result

Both binaries built with Go1.26.5. Fixed HeapAlloc at0/50/100/200 closes was
528,960/1,066,128/1,287,800/1,646,800 bytes. Old200-close HeapAlloc was
4,249,240 bytes. The retained slope from100 to200 was3,590 bytes/connection,
below Fable's5KiB stopping threshold. There were8goroutines, no live terminals,
80,848 native malloc bytes/867blocks and zero Git reserved bytes. These samples
still include the normal five-minute acknowledged receipt TTL; post-expiry
observation is running. The first toolchain-confounded after run is superseded.

### Kernel release mechanism: facts and limit

Fable's saved release probes span31 observations per toolchain/mode. Stuck runs
with Go1.26.5 were13/31 without fork and19/31 with fork; with1.27.4,11/31 and
23/31. Runtime Darwin release code is byte-identical. `HeapReleased` rises in
both outcomes. Raw `MADV_FREE_REUSABLE` and `MADV_DONTNEED` return success without
reducing the stuck footprint. Outcome tracks vmmap PRV versus ZER/COW sharing.
Fork is sufficient to reproduce retention in C, but is not necessary in Go.
Why Go's initial heap mappings become ZER is not established. This replaces the
previously too-narrow fork-only explanation. Sources and logs are preserved in
`.build/server-accounting/release-probe/FINDINGS.md`; the earlier expert's
/private/tmp reproduction files were removed.

In the first direct-buffer floor sample, full vmmap locates11.906MiB of dirty+
swapped pages in the Go heap/stack arena, including8.984MiB COW, versus5.922MiB
unreleased by the matching runtime counters. Other untagged mappings account for
4.125MiB. About6MiB is therefore located in the Go arena; the mapping state and
standalone kernel probes support failed physical reclamation, but are not a
proof of an exclusive server mechanism. Neither periodic GC nor changing
GOGC/GOMEMLIMIT fixes kernel refusal of already-issued page-release advice.
No runtime or allocator policy is shipped.

The first direct-buffer3×24terminal run reached25MiB after300seconds natural
idle, with HeapAlloc2.78MiB, native154,000bytes/917blocks. Diagnostic GC/release
then reached23MiB and live Go1.31MiB; native relief again returned zero. A second
long run and randomized10-per-side short diagnostic comparison remain pending.
Pinned Go1.26.5 full product race passed48.232s, vet and signed build succeeded;
Sol approved the final scoped source including the output-size guard.

The second direct-buffer long run also passed: natural idle60/180/300seconds
68/48/22MiB, then diagnostic release21MiB. The first was67/35/25MiB, then23MiB.
Both returned to23goroutines/five sentinel terminals, live Go1.31MiB and native
baseline allocations. The randomized diagnostic matrix is still running; these
long-run totals remain individual outcomes under macOS sharing variability.

The pinned SSH post-expiry checkpoint passed: all200 retained connections are
closed, jobs/inputs/leases/reserved output/uploads/pastes are zero, goroutines8,
HeapAlloc1,343,056bytes, native80,848bytes/867blocks. Kept connection records are
status/replay history; output buffers and closed transport state are gone.

A separate four-terminal image probe sent1024x1024 RGB Kitty images, reattached
each terminal, verified unchanged PID and canonical snapshot over4,000,000bytes
containing image replay. It passed. Native bytes grew80,800→13,250,656 while
images were live, then returned exactly80,800bytes/867blocks after terminal close;
Go live heap after cleanup629,184bytes, with four intentional ID tombstones.
The final production harness includes these four real image detach/attach cases.

## Image allocation ownership and intentionally declined candidate

Fable matched full malloc allocation/free events to clean vmmap regions. For each
1024x1024 RGB image, `LoadingImage.addData` grows a native ArrayList through15
allocations4736→9344→…→1,447,040→2,175,104→3,267,200bytes. The final capacity has
about121KiB slack above3,145,728pixels. Full image buffers are freed by
`ImageStorage.deinit`/`Image.deinit` on terminal close. Four final buffers explain
12MiB emptyLarge dirty pages; growth intermediates explain about8MiB emptySmall.
APC chunk staging contributes only about200KiB. Image replay base64 uses a bounded
stack buffer. There is no retained live image after terminal cleanup in the probe.

Fable recommends stopping rather than adding a speculative fifth native patch.
A bounded exact-size reservation might reduce growth intermediates, but an
unbounded header-based reservation lets a40byte dimension header reserve400MB
per loading slot before payload arrives. The existing320MB image-storage budget
applies only after image completion. A new allocation cap would be a policy change
in a hostile-input path; it would still not release freed final-buffer pages.
That candidate is intentionally declined to preserve behavior and allocation
limits. Three image load/reconnect/close cycles plus a later idle mapping sample
are being measured to check whether the native floor accumulates.

Raw image stack evidence: `.build/server-accounting/images-stacks/`.

## Direct-buffer acceptance checkpoint

Randomized same-toolchain matrix passed all20 disposable processes: ten allocating
and ten direct-buffer runs, each with five sentinels and one24terminal batch,
20,000styled lines per terminal, zero explicit snapshots. Diagnostic GC/page
release is used here only to separate live objects from allocator/VM residue.
All runs returned to five terminals/23goroutines and native baseline allocations.

| Diagnostic floor | Allocating min/median/max MiB | Direct buffer min/median/max MiB |
| --- | ---: | ---: |
| Physical footprint |31/33.5/39|21/26.5/36|
| Empty native Small pages |8.484/9.920/15.200|0.016/0.227/0.328|

The median total floor is7MiB lower, about21%. Ranges overlap because Go VM
retention varies by mapping, so this is not a guarantee of7MiB in every process.
The targeted native reduction is repeatable across all ten runs and is not an
inference from total RSS. Data: `.build/server-accounting/matrix.log`.
Together with natural five-minute22/25MiB long-run floors, byte-equal replay,
image/deadline tests and independent Sol/Fable review, this justifies the scoped
buffer change despite the measured4-6ms extra work on these large snapshots.
Native app responsiveness and final installed stress remain mandatory gates.

Eight additional four-image cycles all restored images across reconnect and
returned live native allocations exactly to80,800bytes/867blocks. Final-image
emptyLarge regions stayed exactly12MiB across all cycles and65seconds idle,
with identical reused addresses. EmptySmall grew8.45→14.0MiB across cycles, with
virtual extent24→28MiB; it did not strictly plateau during these eight cycles.
Do not claim a flat physical image floor. This is located allocator fragmentation
of freed growth intermediates, not live image retention. New dimension-driven
preallocation remains declined for the memory-amplification and policy reasons
above. Source and raw mappings are under `images-many/`.

### Small live-heap increase in the image probe

The image probe's collected HeapAlloc increased from613,336bytes after cycle0
to713,360bytes after the last65second idle. This is100,024bytes, separate from
freed native pages. Sol found that this disposable server had no storage binding:
32created and32exited terminal events each produced `storage_unavailable`.
`hostActivity.write` retains sanitized bootstrap records, capped at256events.
The source explains bounded live state beyond ID tombstones. Observed size-class
deltas for56additional records and pending-slice growth total about34.7kB;
roughly65kB remains unprofiled. The cap was not reached, so boundedness is a
source property, not an observed plateau. Neither an unbounded image leak nor
complete byte attribution is established. Fable accepted this correction and
withdrew its per-close extrapolation. Production is storage-bound and its pending
Activity counter is checked separately.

Closed terminal IDs remain one intentional map entry each for replay protection.
Closed SSH status records also remain small but nonzero per connection. These
are not claims of a zero-growth server over an unlimited process lifetime.

## Final production deployment

Implementation checkpoint `b6f17cab` contains direct snapshot formatting and its
canonical native replay patch; `5d202df5` releases closed SSH transports.
`just build` completed and the normal atomic installer updated `/Applications/Ibudo.app`.
Strict deep code-signature validation passed. Installed nested server SHA256
matches the signed build:
`1091615e67b635e6332a70786c01cab3424eee305a437779b13a5199a7e3e117`.
`scripts/build-terminal-server.sh --check` confirms source/build agreement.

The explicit production socket/state paths were used to activate the nested
`IbudoTerminalServer.app` executable. Server PID15771, GUI PID17984, protocol3,
server epoch `300b5aeb6518f7f076f276830492133a`. Earlier attempts to use the obsolete
helper location or omit explicit paths failed before activation and were corrected.
Native `coder-memory-test` reconnect reached Ready. A GUI-entered `printf` produced
`IBUDO_NATIVE_POST_INSTALL_OK` and a fresh prompt. Remote shell startup also emitted
`compinit:489: bad math expression: operand expected at end of string`; command
execution still worked. That shell-configuration warning is recorded, not attributed
to the server or silently fixed by this memory audit.

The mandatory post-install workload is a new run with a fresh manifest. It includes
five24-terminal batches and2.4million styled lines,200 local Files/Ports/Activity
operations, four1024x1024 RGB image loads with same-PID canonical replay, and50
managed coder-memory-test helper/remote Files/Git discovery/ack/close cycles.
Zero explicit snapshots, forced collections, induced pressure or history changes.
The original three terminal IDs/PIDs are checked throughout. Only manifest-owned
resources are terminated. Natural idle samples run through600seconds.

Raw deployment and acceptance evidence: `.build/server-accounting/production-final/`,
`production-final-workload.log`, `final-install.log` and `final-activation.txt`.
The earlier installed production run had no image phase and an already-warm
baseline; totals across those two runs are not a controlled A/B comparison.

### Installed acceptance results

The driver exited0 with `WORKLOAD_PASS`. A separate read-only verifier checked
what the driver only recorded: exact original terminal ID/PID equality, same
server/app PIDs, all124owned terminals absent, all50owned SSH records closed and
disconnected, numeric FDs24→24,200service operations and50SSH cycles completed.
Activity failures/pending/dropped/traceFailures were all0 before, after and at
verification. Its health endpoint does not expose Go heap, goroutines or internal
service-buffer counts; those were measured only in disposable profiled processes.
The post-workload native terminal also executed `IBUDO_AFTER_STRESS_OK` and
returned a prompt. No failure in the tested behavior was observed.

Server log delta contains124expected viewer-lag/resync lines under burst output,
one per stress terminal, and no error/panic/fatal/overflow/formatter-failure lines.
Resync is real product load despite zero explicit snapshot requests.

| Natural idle | footprint tool, rounded MiB | vmmap footprint MiB |
| --- | ---: | ---: |
|60seconds|66|65.6|
|180seconds|56|56.4|
|300seconds|56|56.3|
|600seconds|57|55.6|

The samplers run sequentially; rounded56→57 is not a demonstrated rising floor.
The independent vmmap sequence falls throughout idle. Baseline vmmap18.5MiB;
loaded footprint samples265-298MiB, peak vmmap299.7MiB. Ten-second terminal cleanup
was42/32/73/38/73MiB. The final55.6MiB is one observed outcome, not a bound or full
recovery to baseline. App footprint was189MiB at the final sample; app attribution
and optimization remain deferred.

Final full mapping locates the remaining charge:

| Region | Dirty plus swapped MiB | Interpretation |
| --- | ---: | --- |
|High-address Go arena, COW|36.672|Baseline5.859MiB; live versus released pages not distinguishable by vmmap.|
|High-address Go arena, PRV|5.500|Baseline2.500MiB; no current production Go counters.|
|Other untagged|3.609|Runtime/off-heap mappings; located, not object-by-object attributed.|
|Malloc zones|6.328|479KiB allocated, about6001KiB fragmentation; empty Large image regions gone by180seconds.|
|Native stacks|2.234|51threads versus21at baseline; virtual stack reservations are not physical usage.|
|Ghostty tagged pages|0.422|Original terminal state; same dirty charge as baseline.|

Region charges and total physical footprint use different shared-library/accounting
rules; this is not a byte-exact additive decomposition. Full mappings and parsed
share modes are saved in `final-full-vmmap.txt` and `mapping-sharing-summary.json`.
Most untagged charge lies in arena COW pages. Independent probes demonstrate
failed physical reclamation for such mappings, and profiled disposable runs show
small live heaps and released service buffers. That supports retention as a major
component here; it does not prove that all36.672MiB is freed data in production.

### Stopping decision

Sol and Fable5.2Medium report no blockers and recommend stopping after this
acceptance. Fable rechecked the final mappings and idle trend. Its earlier45MiB
judgement target was exceeded; the higher result is explicitly retained in the
record. Reviews read source/evidence; they did not independently reproduce this
production run. Fable separately reproduced kernel behavior in disposable probes.

Safe measured reductions have landed: catalog payload retention, abandoned service
buffers, large JSON pools, duplicate snapshot copies, closed SSH transports and
native snapshot growth buffers. Further candidates now require kernel/runtime
work, allocator/spawn redesign, weaker replay/history guarantees, or new image
allocation policy. None has a demonstrated safe gain for this branch. No periodic
GC, memory-pressure trick, allocator tuning, history reduction or header-driven
image reservation is shipped.

Remaining uncertainty is deliberate: initial Go ZER mapping behavior, current
production live-versus-retained Go bytes, and about65kB unprofiled in the unbound
image harness. Closed-ID/status metadata grows slowly with process lifetime.
There is no claim that every allocation is explained, that the process cannot
grow, or that its floor will always be55.6MiB. Optional future production heap and
goroutine counters could narrow attribution; they are not needed to justify the
verified reductions or this stopping point. IBD-24 remains open for deferred app
memory work; IBD-30 Activity persistence is a separate existing defect.
