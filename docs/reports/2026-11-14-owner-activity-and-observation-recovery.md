# Owner Activity and managed SSH observation recovery

Both findings were reproduced before changing application code. The reviewed
changes were installed with `just copy-app`. The running production owner was
preserved, so it continues using its previous build until a later restart.

## IBD-30: Activity persistence

A disposable SQLite fixture held a competing `BEGIN IMMEDIATE` transaction while
the real SSH owner producers published connected and helper-ready transitions.
Before the fix, both writes failed and health reported `pending=0`: the final
connection receipt and helper-ready event were lost. This reproduces the loss
mechanism, but does not establish the exact source of the earlier production
contention.

The writer previously retained only bootstrap failures. It now retains sanitized
evidence after timeouts, cancelled writes, unavailable storage, and SQLite
busy/locked errors. Recovery uses the existing 256-entry queue and idempotent
event IDs. A serial retry burst makes at most six attempts with exponential delay.
After exhaustion, evidence remains pending for the next owner write or storage
binding. Retries never execute SSH or other host operations.

Conflicting pending receipts report a failure and leave foreign rows untouched,
while allowing unrelated evidence to drain. Existing bootstrap coalescing and
started-to-final receipt semantics remain intact.

Verification:

- The real SQLite contention regression failed before the fix and passed after it.
- Additional tests cover retry exhaustion, recovery on the next write, and a
  conflicting foreign row followed by unrelated evidence.
- The full Go server suite passed with `-race -count=1`; `go vet ./...` passed.
- The debug owner completed 50 successful managed SSH connect/helper-ready/read/
  close cycles using only `coder-memory-test`. The first 46 successes ran with
  repeated 350 ms competing SQLite transactions.
- One further attempt remained authenticating beyond the harness's 60-second
  limit and was closed. The user reported switching internet networks during
  this run. Network interruption is plausible; the cause was not independently
  established. Four final success cycles ran without forced writer contention.
- Direct SQLite inspection found connected and helper-ready outcomes for all
  50 successes, a blocked final receipt for the interrupted attempt, and no
  remaining started receipts for any of these attempts.
- Final Activity health recorded 26 failed write attempts, `pending=0`,
  `dropped=0`, and `traceFailures=0`. Failed writes were recovered rather than
  hidden by resetting counters.
- A separate four-worker check completed 200 Files/Ports/Activity reads. The
  original concurrent panel harness referenced a removed audit fixture and did
  not supply valid panel acceptance evidence; the separate check used a new
  disposable fixture.

SQLite's existing five-second busy timeout can outlast the 250 ms write context.
This change recovers evidence; it does not impose a new wall-clock write bound.
Pending evidence remains memory-only and is not guaranteed across owner exit.

## IBD-29: managed SSH observation

Before the fix, pausing a disposable owner for 83.3 seconds exhausted observation
retries. Resuming the same owner restored authoritative connected/helper-ready
state, but the native GUI retained "Remote services unavailable" after pane
switching.

The preparation runtime now continues observing the exact existing resource after
transient timeout, disconnected, or transport errors. It retains the existing
500 ms polling delay. Authoritative stale/missing/invalid resources still stop
observation, and explicit close cancels and awaits the observation task. Initial
preparation behavior is unchanged.

Verification:

- The focused runtime regression failed at the old retry limit, then passed with
  twelve consecutive unanswered reads followed by recovery.
- All 62 terminal close-policy component tests passed. The subsequently
  strengthened test also passed with a read blocked in flight during close;
  cancellation finished within its two-second assertion and polling stopped.
- Six SSH service tests passed, including owner and immutable-resource checks.
- Native acceptance used the standard `IbudoDebug` app with an isolated storage
  namespace and disposable owner. After a 180.7-second owner pause, the same GUI
  process, owner epoch, resource, helper generation/session, and PTY PIDs remained.
- A command entered through the native terminal printed
  `IBUDO_OBSERVATION_RECOVERED`; changing directory to `/tmp` updated the native
  Files panel. No GUI restart or new SSH connection occurred during this check.

## Review, cleanup, and evidence

Independent read-only reviews found no shipping-blocking issues in either fix.
Targeted Swift formatting passed. Repository-wide SwiftLint `file_length` passed
with warning-level findings only. Xcode project membership was regenerated.

The renamed test app created initially was deleted at the user's request. All
subsequent native testing used `IbudoDebug`. Its disposable GUI, owner, PTYs, and
storage namespace were cleaned up; the six existing saved debug panes were kept.
The standard debug storage namespace was restored and rebuilt successfully. The
test workspace was returned to its original stopped state. Final checks confirmed
the production owner and all three originally live production PTYs were unchanged.

Local raw evidence is in `.build/bug-recovery/`, including
`activity-workload-result.json`, `panel-read-result.json`,
`observation-pre-fix-pause-resumed.json`, `observation-native-result.json`,
`cleanup.json`, and build/test/lint logs. These artifacts are ignored by Git.

## Installation and post-install verification

`just copy-app` completed successfully. SHA-256 checks confirmed that the
installed app executable and nested server match the built production bundle.
The Debug server used for acceptance contains the same build fingerprint,
`1680d04f5f0e7c30d494246bf2de543e87db8efb203d972562aab7bf423dc6ed`.

An isolated owner using only the nested server from `IbudoDebug` completed two
batches of 24 terminals with filled output, resize, snapshot, and reconnect PID
continuity, plus 200 Files/Ports/Activity reads. SQLite inspection confirmed all
48 successful creation events and their 48 forced-exit outcomes. The harness's
initial final assertion incorrectly expected successful exits after deliberate
termination. Corrected validation checked the completed fixture's matching
resource IDs and `exit_code=-1`; no application change was needed.

Activity health remained at zero failures, pending, dropped, and trace failures.
The owner remained responsive with zero terminals at the 0/30/60-second idle
checks. Measured footprint peaked at 99 MiB and ended at 25 MiB, compared with
7.7 MiB before the workload. These are bounded workload observations, not a
general memory limit. The disposable owner exited and its empty state was removed.

The original production owner ID, PID, and build remained unchanged after
installation, as did all three originally live production PTY IDs and PIDs.
This verifies preservation and installation on disk; it does not claim that the
running production owner has adopted the new build. Post-install evidence is
in `.build/copy-app-acceptance/`, including `result.json`, `production-before.json`,
`production-after.json`, `installed-hashes.json`, and the build and workload logs.

The requested Sol review loop completed one round with `APPROVE` and no findings.
Its local ledger is `.build/sol-loop-2026-11-14/ledger.md`.
