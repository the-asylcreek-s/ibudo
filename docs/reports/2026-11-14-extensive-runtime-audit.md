# Extensive runtime and memory audit

Status: runtime audit and fixes verified; independent review approved, 2026-11-14 WAT.
Initial fix committed before this audit as
`905ccf77d7243277331d20c9171c919baf80c8c3`.

Tracking: [IBD-24](https://kaneo.asylcreek.xyz/dashboard/workspace/vuXrguO6gC9SwhW2E4k1YpgtZxJlec9x/project/wea193uincvl4g1r1d2al2h1/task/hjzai2h4y3bjw1vyb04vd9cl).
Memory: [audit record](https://jotty.asylcreek.xyz/note/2a40fd09-0460-4b16-ae93-bcc52e440f91).

## Method and boundaries

Production app PID 43074, server PID 43071. Preserve all five baseline PTY IDs
and PIDs, the original workspace, and original managed SSH session. No production
server restart, forced GC, cache purge, or history-limit reduction. Disposable fixture
workspace ID `E5C0204A-B9CE-4EF1-8825-4B136852ECFE`. Raw evidence and exact resource
manifests are under `.build/panel-stress/`, which is ignored by Git.

Physical footprint and RSS are different metrics. Fresh baseline was server
130 MiB footprint / approximately 49 MiB RSS, app 339 MiB footprint / approximately
192 MiB RSS. The earlier RSS recovery did not establish footprint recovery.

Claude Fable 5.2 Medium supplied a read-only source critique. Its recommendations
included removing explicit snapshots, comparing repeated floors, testing Git
receipt retention, and distinguishing intentional disconnected-session receipts
from permanently retained output. Source hypotheses require reproduction.

## Runtime coverage

- Five cycles of 24 disposable server terminals, each printing 20,000 styled
  lines. Zero explicit snapshot requests. One attach/reconnect per cycle checked
  the PTY PID. Each cycle terminated only IDs from its manifest.
- 200 bounded service operations with four workers: local list/read/search with
  complete page consumption, port scans, and Activity history. Payload assertions
  checked file text, nonempty search pages, and successful port discovery.
- 50 sequential managed SSH connect/helper-ready/remote-read/close cycles.
- All six native panels opened and switched five times each in an owned remote
  file-preview context and five times each in a local terminal context, 60 panel
  switches total. Native Files and Git followed the remote fixture cwd.
- Owned local Git repository, file search over 240 fixture files, large diff,
  full-diff opening, remote Git status/history, remote Markdown preview, owned
  snippet creation/filter/paste, TCP listener discovery, Activity details and
  Diagnostics, SSH profile filtering and a new owned native connection.
- Isolated signed Debug app with its own bundle ID and storage namespace:
  three splits, four PTYs printing 80,000 additional styled lines, five native
  workspace create/delete cycles, and actual full-diff acceptance after the fix.
- Isolated server only: 50 malformed/unknown/unattached frames, incompatible
  protocol, stale identity, oversized service payload, path escape and stale
  cursor rejection. Exhausted all eight file-search cursors, verified `busy`,
  then successful recovery after 61 seconds. No server restart or panic.

The scripted workload passed. Original PTY identities survived every sample.
Activity health was unchanged across that workload: failures 1 with existing
`activity_conflict`, pending 0, dropped 0, trace failures 0. This is not evidence
that every Activity event was semantically correct.

## Findings ledger

| ID | Status | Evidence and consequence |
| --- | --- | --- |
| AUD-01 | Fixed and native-verified | Full Changes acquisition requests `Int.max` output; the server rejects values above 64 MiB. The live same-command comparison returned `invalid_request` for `Int.max` and succeeded with 64 MiB. Normalize output limits at `ServerGitService` before dispatch, preserving smaller limits and truncation flags. The isolated rebuilt app opens, scrolls and refreshes the same complete diff successfully. |
| AUD-02 | Fixed and regression-verified | Unacknowledged completed local and disconnected-SSH jobs retained 2,228,224 output bytes each without further requests. A completion timer now expires the job autonomously after the existing five-minute receipt TTL. Immediate post-disconnect receipt reads still work. No forced GC or reduced history. |
| AUD-03 | Recorded separately, not fixed | The profiling debugger detached but left PID 43071 stopped. `SIGCONT` restored the same server/epoch and exact PTYs. The client had exhausted ten unanswered reads and kept a stale remote-unavailable state despite authoritative connected/helper-ready status. GUI-only quit/reopen restored Ready on the original resource. Follow-up [IBD-29](https://kaneo.asylcreek.xyz/dashboard/workspace/vuXrguO6gC9SwhW2E4k1YpgtZxJlec9x/project/wea193uincvl4g1r1d2al2h1/task/uk6ogi42mtu5p2ej06et5ups). This was an induced profiling fault, not an organic server crash. |

## Memory results

| Cycle | 24-terminal loaded footprint, MiB | Ten-second cleanup footprint, MiB |
| --- | ---: | ---: |
| 1 | 489 | 264 |
| 2 | 460 | 235 |
| 3 | 472 | 247 |
| 4 | 461 | 236 |
| 5 | 478 | 254 |

No increasing floor across these five cycles. Each printed 480,000 styled lines.
These are sampled footprints, not guaranteed instantaneous peaks. The previous
640 MiB process peak remains the OS lifetime peak from the older snapshot-heavy
run; these new samples must not be described as a controlled attribution of every
byte of that difference. Real output can itself make viewers lag and resync:
120 lag/resync log entries occurred, zero queue-overflow/panic entries.

After native fixture cleanup the server footprint was 173 MiB and app 358 MiB.
Read-only runtime inspection found Go heap live 6.610 MiB, marked 5.254 MiB,
in-use 10.391 MiB, released 330.703 MiB and mapped-ready 29.303 MiB. `vmmap`
reported 583 KiB malloc allocations and 31.4 MiB unused dirty/swapped malloc
space; untagged dirty/swapped mappings are not fully attributed. Do not equate
the whole footprint with retained application objects or claim it is all cache.
After resume and about 28 minutes after terminal-load cleanup, the same server
was 174 MiB footprint. The GUI was relaunched to recover AUD-03, so its later
memory numbers cannot establish post-stress recovery or improvement.

The catalog fix and receipt expiry address confirmed live retention. The residual
server footprint remains incompletely attributed; no GC tuning, custom allocator
or scrollback reduction was introduced.

## Verification and cleanup

- Initial catalog race tests passed before commit.
- Full Go server race suite passed before and after these fixes, 44.743 and
  44.887 seconds. Focused Git/SSH race tests passed, including red/green expiry
  regression for both local and disconnected-SSH large output.
  Final race rerun passed in 45.329 seconds after changing the expiry callback
  to capture only job ID and completion channel, avoiding retention of acknowledged
  output while protecting a replacement job with the same ID. `go vet` passed.
- Swift transport limit regression failed before the fix with the exact
  `Int.max` wire value, then passed. Focused services, managed SSH transport,
  remote runner and Changes acquisition checks passed: 32 XCTest plus 51 Swift
  Testing tests. Direct-helper unlimited-output behavior remains unchanged.
- Fresh signed Debug build succeeded; repository `file_length` lint succeeded
  with zero serious findings, 67 warnings; `git diff --check` passed.
  Final targeted `swift-format` lint and repeated repository `file_length` lint passed.
- Native fixed-app full-diff acquisition, scrolling and refresh passed on the
  actual oversized fixture, not only a stub transport.
- Deleted only the owned workspace, snippet, listener, local/remote fixtures,
  isolated app bundle and isolated server namespace. Preserved 2.4 MiB raw evidence.
  Production final workspace/tab/pane/layout IDs exactly match baseline, as do
  all five original PTY IDs/PIDs. Original SSH remains connected/helper ready.
  Production server PID/epoch unchanged; GUI was reopened only for AUD-03 recovery.

At audit completion these follow-up fixes were uncommitted on
`fix/panel-stress-memory` and not installed into production. The initial catalog
fix was already installed. After review, the user requested committing and
installing these fixes; deployment results are tracked separately.

## Review

GPT-6.1 Sol Medium reviewed the initial catalog commit, scoped uncommitted diff,
untracked files and relevant callers through T3. One round returned APPROVE with
no blocker or should-fix findings. It confirmed streamed catalog validation and
selected-upload verification, server limit clamping, and receipt timer identity
safety without capturing job output. No further code changes were requested.

Coverage gap: replacement-ID timer safety has no dedicated regression test;
source inspection supports correctness. The reviewer did not rerun the runtime
workloads, so approval is independent code review, not independent reproduction.
Fable 5.2 Medium provided one read-only expert critique of the test strategy.

## Production installation

The user explicitly requested committing and installing the reviewed changes,
then authorized restarting production. Implementation commit:
`59cb04446d174c3e97e20ee41cefef430786fd04`.

`just build` succeeded. Strict deep signature validation, shipping remote-helper
comparison and server source-fingerprint checks passed before installation.
The normal atomic installer replaced `/Applications/Ibudo.app`. Installed app,
Swift library and nested server hashes match the signed build, and strict deep
signature validation passed after installation.

The GUI was quit cleanly and the installed helper's `--restart` replaced the
production server. New server PID 20379, epoch
`e4494ad66da4d0abb9b84727535d777f`, source fingerprint
`2deb3068d6ad7cd6ae85c8dd4b39fbc798c24275a999e65b90e740dc3f3dd1d1`.
The installed `--ensure` command reuses this server without an outdated warning.
The reopened production GUI is PID 20445. The separate Debug server was untouched.

The authorized restart ended the old five PTYs. All four original local terminal
IDs now have fresh live shell PIDs; managed SSH reconnected and the native UI
shows Ready. Workspace, workspace-tab and layout IDs are preserved. The SSH pane
tab and connection received new IDs during reconnect, with seven pane-tab records
before and after. Both workspace tabs and local panes were opened after restart.
Only the temporary pre-install database backup was removed after verification;
the production database was not replaced or reset.

Immediately before installation, physical footprint was server 173 MiB, app
183 MiB. With all five fresh PTYs opened after restart, server footprint was
20 MiB and app 309 MiB. These measurements include a restart and fresh terminal
history, so they do not isolate the fixes' memory savings. App footprint initially
increased; an app memory improvement is not established. Repeated idle samples
through approximately five minutes after launch held at server 20 MiB and app
310 MiB with the same five live terminals. The app's RSS fell during idle while
physical footprint did not. Memory acceptance remains incomplete for the app;
IBD-24 stays open for app/residual-footprint investigation. Final idle samples
are recorded in `.build/panel-stress/install/`. No forced GC or memory pressure
was used to produce these numbers.
