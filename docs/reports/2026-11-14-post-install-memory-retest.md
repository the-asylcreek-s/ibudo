# Post-install stress acceptance

Status: installed-build retest complete; sustained memory acceptance remains incomplete.

Production contains implementation commit `59cb0444`. The installed binary's
source fingerprint is `2deb3068d6ad7cd6ae85c8dd4b39fbc798c24275a999e65b90e740dc3f3dd1d1`.
The same production server PID 20379 and app PID 20445 were used throughout.
No restart, debugger, forced GC, cache purge, reduced scrollback, or induced
memory pressure was used. Raw scripts and measurements are under
`.build/post-install-stress/`.

## Coverage and preservation

- Five cycles of 24 terminals, each printing 20,000 styled lines, 2.4 million
  lines total. Zero explicit snapshot requests. One reconnect per cycle
  verified the original PTY PID.
- 200 bounded Files/Ports/Activity operations with four workers, consuming all
  file-search pages and checking returned content.
- 50 sequential managed SSH connect/helper-ready/remote-read/close cycles.
- Actual production GUI: all six panels cycled five times each in remote
  terminal, local terminal and owned Markdown-preview contexts, 90 switches.
- Owned fixture preview rendered Markdown. Three splits produced four native
  terminals, which printed 80,000 additional styled lines. Five native
  workspace create/delete cycles exercised session cleanup.
- Deleted only the generated workspace resources and local fixture tree.
  All five baseline PTY IDs/PIDs and all baseline workspace, tab, pane and layout
  IDs were checked after cleanup. The original SSH pane is Ready.

## Memory observations

All measurements below are physical footprint in MiB, not RSS. The fresh baseline
immediately before this retest was server 21 MiB, app 310 MiB, five live PTYs.

| Cycle | Loaded server | Ten-second cleanup server |
| --- | ---: | ---: |
| 1 | 435 | 210 |
| 2 | 436 | 211 |
| 3 | 454 | 231 |
| 4 | 437 | 212 |
| 5 | 443 | 218 |

The five cleanup samples show no monotonic increase. Server FD-line counts
returned to the same baseline value of 37 after each cycle and after SSH churn.
These are the original script's `lsof -Ff` line counts, not numeric-FD counts.
The later idle observer separately counts numeric FDs.

During the scripted terminal workload, app footprint stayed approximately
310 MiB. SSH/native panel cycling increased it to 345 MiB. Four loaded native
split terminals sampled server 202 MiB and app 379 MiB. Immediately after all
native fixture cleanup the samples were server 167 MiB, app 396 MiB. At two
minutes idle they were 170 MiB and 344 MiB; numeric FDs remained server 28, app
31, and all original session identities matched.

| Idle after native cleanup | Server MiB | App MiB |
| --- | ---: | ---: |
| 0 seconds | 167 | 396 |
| 60 seconds | 168 | 342 |
| 120 seconds | 170 | 344 |
| 180 seconds | 168 | 349 |
| 240 seconds | 167 | 350 |
| 300 seconds | 166 | 350 |
| 420 seconds | 165 | 351 |
| 540 seconds | 166 | 364 |
| 600 seconds | 166 | 364 |

The ten-minute observer exited successfully. The same server and app PIDs remained
alive, every original PTY ID/PID matched, all session IDs matched, and numeric FDs
stayed at server 28 and app 31. Final physical footprint was server 166 MiB and
app 364 MiB, respectively 145 MiB and 54 MiB above the fresh retest baseline.
Final Activity health remained five failures, last code `timeout`, with pending,
dropped and traceFailures zero.

The startup footprint did not survive this load. This retest establishes bounded
behavior across these five cycles, not complete memory recovery or absence of
all leaks. Residual footprint is not fully attributed. No live Go heap profile
was captured in this run. Previous Go counters from another runtime state must
not be reused as the current heap measurement.

## Read-only allocation evidence

Post-cleanup `vmmap -summary` reported server malloc allocations of 522 KiB
and 18.8 MiB unused dirty/swapped malloc space. Its VM summary included
32.5 MiB dirty and 135.5 MiB swapped mappings. The untagged mappings remain
incompletely attributed.

App malloc allocations were 101.3 MiB with 64.9 MiB fragmentation. Default-zone
allocations were 71.8 MiB with 71.2 MiB fragmentation; WebKit allocations were
27.5 MiB. The earlier post-install snapshot showed total allocations 85.6 MiB
and fragmentation 11.8 MiB. Allocator retention is material, but these snapshots
do not explain every byte or establish the absence of retained objects.
No allocator tuning was introduced from this evidence alone.

## Unexpected errors

Activity persistence health changed from zero failures to five with last code
`timeout`, pending/dropped/traceFailures zero. Five matching
`activity.record_failed` trace records were captured. Direct read-only SQLite
checks found two `ssh.helper.ready` records absent and three SSH connect records
still at `ssh.connection.accepted`/`started` although connections and remote reads
succeeded. The 250 ms recording deadline and serialized writer are confirmed in
source; the precise lock/latency cause has not been reproduced independently.

Tracked as [IBD-30](https://kaneo.asylcreek.xyz/dashboard/workspace/vuXrguO6gC9SwhW2E4k1YpgtZxJlec9x/project/wea193uincvl4g1r1d2al2h1/task/jijrbfz62nz06rqd0742mavr).
This is lost/stale Activity evidence, not evidence that SSH operations failed.

Three `files.search` failures occurred while rapidly deleting owned workspaces.
Ordinary watcher/Git request cancellations were also traced during panel changes;
two `git.watch` requests reported `invalid_repository`. These remain observations,
not separately established product defects. No server panic or queue-overflow
entry appeared; 128 viewer-lag/resync log entries occurred under burst output.

No application code was changed in this retest. [IBD-24](https://kaneo.asylcreek.xyz/dashboard/workspace/vuXrguO6gC9SwhW2E4k1YpgtZxJlec9x/project/wea193uincvl4g1r1d2al2h1/task/hjzai2h4y3bjw1vyb04vd9cl)
remains open because lower sustained memory and complete attribution have not
been demonstrated.
