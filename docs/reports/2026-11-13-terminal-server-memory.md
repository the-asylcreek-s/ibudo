# Terminal server memory investigation

## Finding

The installed server retained six remote-helper catalogs, each containing the
Linux amd64, Linux arm64, and macOS arm64 executable bytes. Those 18 buffers
accounted for about 178 MiB of live Go heap. They were unrelated to how much
terminal text was visible.

`LoadCatalog` read every executable into `Artifact.Bytes`. `Install` kept the
catalog and selected artifact in its returned `Installation`, which helper
sessions and transport callbacks can retain. Selecting one artifact also kept
the catalog's backing array and the other platforms' executable bytes alive.

This is normal SSH bootstrap behavior, so clearing state or restarting only
removes the current copies. Later connections can allocate them again.

## Evidence

Live inspection on November 13, 2026:

- Installed server PID 81257, Go 1.26.5, source fingerprint
  `6c622469b1c4552997172ea6ef546173981d91341fc1b18451e5ef400a4fbcad`.
- Initial physical footprint about 313 MiB, with most memory in untagged VM
  regions. Ordinary malloc allocations totaled only about 0.4 MiB.
- Native debugger read the GC counters: approximately 183.5 MiB marked live,
  with only about 3 MiB of pointer-containing heap.
- Heap-span inspection identified 18 large byte buffers referenced by six
  artifact arrays. Their sizes match six copies of the installed manifest's
  10,788,682-byte, 10,059,159-byte, and 10,294,354-byte executables, rounded to
  Go allocation pages.
- Debugger snapshots detached afterward. The installed server was neither
  replaced nor restarted.

An isolated reproduction using the installed artifact bundle retained six
`Installation` objects after compatible-helper probes. Both runs used Go
1.26.5 and the same artifact files. Heap measurements followed an explicit GC.

| Measurement | Before | After |
| --- | ---: | ---: |
| Additional retained Go heap | 178.254 MiB | 0.032 MiB |
| Total Go allocations for six catalogs | 401.391 MiB | 0.839 MiB |
| Probe process physical footprint | 258 MiB | 5.392 MiB |

The before heap profile attributes about 178.22 MiB to `io.ReadAll` called from
`sshclient.LoadCatalog`. These are isolated catalog measurements, not a claim
that the running production server has already shrunk to 5 MiB.

A separate terminal-only test at 185 columns by 91 rows, with six terminals,
20,000 styled output lines per terminal, and 60 snapshots, measured about
72 MiB. Closing the terminals reduced it to about 13 MiB. This test also used
Go 1.26.5. An earlier Go 1.27.4 probe was excluded from the comparison.

## Change

Catalog validation still checks every artifact's path, permissions, size, and
SHA-256 digest, but streams the digest instead of retaining binary contents.
Artifacts retain a verified source path and metadata. Only an upload reads the
selected platform's bytes, rechecks the size and digest, and releases those
bytes after use. An already compatible remote helper needs no binary read.

No global cache, garbage-collector tuning, terminal-history reduction, or
protocol change was added.

## Verification

- Memory regression reproduced before the change: validating one 8 MiB helper
  allocated about 16.3 MiB and failed the 1 MiB allocation budget.
- The same regression passes after the change.
- Coverage includes missing local binaries during reuse versus upload, changed
  binary contents after initial validation, and real helper install/reuse.
- `GOTOOLCHAIN=go1.26.5 go test -race -count=1 ./sshclient` passed.
- `GOTOOLCHAIN=go1.26.5 go test -count=1 ./...` passed for the remote helper.
- `GOTOOLCHAIN=go1.26.5 go vet ./...` passed for the remote helper.
- `GOTOOLCHAIN=go1.26.5 just terminal-server-test` passed with the race detector.
- `GOTOOLCHAIN=go1.26.5 just terminal-server-lint` passed.
- `python3 TerminalServer/smoke.py` passed bidirectional PTY traffic, detached
  output replay, resize, and shutdown cleanup.
- The bounded-allocation regression also passed five consecutive runs.
- `git diff --check` passed. No Swift files changed.
- Local profiling evidence is retained under `.build/server-memory/`.

## Production update

The user subsequently requested installation. On November 13, 2026:

- `just build` succeeded using the shared DerivedData directory.
- Remote-helper bundle freshness and shipping-bundle comparison passed.
- Strict, deep signature validation passed before and after installation.
- Ibudo quit normally, the atomic installer updated `/Applications/Ibudo.app`,
  the production server restarted, and the installed app reopened.
- New production server PID 43071 reported build fingerprint
  `2654c978453bbc48d6dc018a534a0aef8eb47ade1183e816d4330690f51b1c52`,
  matching the current source build. Its installed binary hash matched the
  signed build product.
- App PID 43074 was running. The old app and server processes had exited.
- Two local panes had automatically recreated their shells.
- The fresh production server measured about 15 MiB physical footprint; the
  app measured about 253 MiB. This snapshot had two local terminals and no
  connected managed SSH helper, so it is not a workload-matched comparison
  with the earlier session. The subsequent live stress test below includes a
  connected managed SSH helper.
- No commit was created.

## Live production stress test

The user authorized disposable programmatic load against the updated app. The
production app and server stayed running throughout. The unrelated Debug
server was left alone. Evidence and the session-specific Python harness are in
`.build/server-stress/`; `events.jsonl` contains the workload samples and cleanup
checks. The harness pins this session's process IDs and should not be run against
a later app instance without refreshing its baseline and ownership manifest.

### Workload exercised

- Created 114 disposable server terminals in six batches: 6, 12, 24, then three
  further batches of 24. Each wrote 20,000 styled lines at 185 columns by 91 rows,
  using the normal default scrollback limit. The first 42 terminals also
  underwent 84 resizes and 42 reattachments that preserved their PTY PIDs.
- Created 12 managed SSH connections in batches of 2, 4, and 6 using the already
  working profile. Every connection reached `connected` with its helper
  `ready`. The maximum was seven SSH connections including the user's original.
- Performed 120 successful remote file reads through the managed helper and
  80 local file reads through host services. Remote reads targeted
  `/etc/hostname`. File workloads were read-only, and credential records were
  not changed.
- Used the native UI to add two workspaces, five workspace tabs, and 15 local
  terminal panes. Those terminals received another 150,000 styled lines.
  The maximum combined server inventory was 42 live terminals, including the
  user's three original terminals.
- Opened Markdown, JSON, a 920,000-byte text file, and a decoded 2048 by 2048 PNG.
  Enabled rendered Markdown, then completed 24 additional preview open/close
  cycles. These were actual native preview views, separate from file-service
  reads.
- Submitted 507 explicit snapshot requests in addition to attachment/resync
  snapshots. Snapshot latency is not reported: the protocol also emits
  unsolicited resync snapshots, and this harness did not correlate those
  responses independently. File-service round trips were measured separately.

The server's terminal and SSH APIs supported bulk work. The GUI local-control
socket refused connections, so workspace, pane, and preview actions used the
native UI. The production control API was not expanded for this test.

### Memory results

These are physical-footprint readings from macOS, not virtual address-space
sizes. Peak values below come from `vmmap` and need not occur at the same time.

| State | Server | App |
| --- | ---: | ---: |
| Initial, with the user's connected SSH helper | 19 MiB | 209 MiB |
| Peak during the test | 640 MiB | 791 MiB |
| Five minutes after UI cleanup | 127 MiB | 330 MiB |
| Final verification | 128 MiB | 330 MiB |

The three equal 24-terminal batches, with the 15 GUI test terminals still open,
sampled server peaks of **637, 631, and 621 MiB**. There was no upward peak trend
across these three runs. This is bounded stress coverage, not proof against
long-duration leaks or every possible workload.

Remote file-read round trips had a 49 ms median, 57 ms p95, and 80 ms maximum.
Local reads had an 8 ms median, 155 ms p95, and 268 ms maximum while GUI terminals
were processing output. No workload API errors, crashes, or cleanup failures
were observed. Native preview automation encountered a selection mismatch
during initial cleanup; fresh UI inspection resolved it before the repeated
cycles, with no app error reported.

Memory did **not** return to the initial physical footprint. A read-only native
debugger snapshot, detached immediately afterward, measured:

| Go runtime counter | MiB |
| --- | ---: |
| Heap marked by the last GC | 5.031 |
| Heap live estimate, including allocation since GC | 6.796 |
| Heap spans in use | 10.727 |
| Heap released by Go to the OS | 330.484 |
| Runtime mapped-ready memory | 29.522 |

The counter layout was checked against the installed Go 1.26.5 runtime source,
including GOGC, memory-limit, minimum-heap, and counter-consistency checks.
No forced GC, allocator purge, app restart, or server restart was used to make
the recovery numbers smaller.

The server's native malloc report showed only about 579 KiB allocated across
its zones, with about 29.7 MiB of unused dirty/swapped allocator space.
That explains part of the remaining footprint. The entire 128 MiB remainder
has not been attributed. The next useful investigation is post-close native
allocation and VM retention, rather than another change to helper catalogs.
The earlier 178 MiB retained Go-heap problem did not recur in this test.

### Cleanup and limits

- All 114 server-only terminals, 15 GUI terminals, 12 managed SSH connections,
  two test workspaces, five test tabs, and preview panes were closed.
- Test output-generator processes were absent, fixture files were removed,
  and no test pane/tab/workspace IDs remained in the saved session database.
- The three original PTYs preserved their exact PIDs. The original SSH
  connection remained `connected` with its helper `ready`.
- The original workspace, Tab 1, and SSH pane were selected again.
- The app automatically selected the pre-existing Tab 2 when closing the test
  tab, starting its two previously inactive saved local panes, `pane-20` and
  `pane-66`. Those user-owned panes were preserved. Final live terminal count
  was therefore five versus three at baseline; the final state is not an
  identical workload comparison.
- This covered one known working SSH destination, up to four split panes per
  tab, native file previews, terminal replay, and repeated creation/cleanup.
  It did not cover failed authentication, network outages, multiple distinct
  SSH hosts, graphical terminal protocols, or an hours-long soak.
- No additional application source changes or commits were made for this run.
