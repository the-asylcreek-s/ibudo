# IBD-15: SSH close recovery

2026-11-12, branch `feat/server-panel-services`, following `fb00a465`.

Parent: https://kaneo.asylcreek.xyz/dashboard/workspace/vuXrguO6gC9SwhW2E4k1YpgtZxJlec9x/project/wea193uincvl4g1r1d2al2h1/task/ljga3rz9tbu8hrp6n1ac98xe
Follow-up: https://kaneo.asylcreek.xyz/dashboard/workspace/vuXrguO6gC9SwhW2E4k1YpgtZxJlec9x/project/wea193uincvl4g1r1d2al2h1/task/qu9gg8k5d1neu5osizvo60qd

## Confirmed causes and corrections

- Native close rejected an old process epoch before reading the durable connection ledger. Added close-only reconciliation: require the same installation and every immutable resource field, then accept only closed/lost/disconnected/failed old resources. Ordinary reads, attachment and operations retain strict epoch checks.
- Pending close now uses the current envelope identity to resolve the original durable operation. Missing receipt requires a second missing durable lookup. Conflicting replacement-run receipts are never released. Go reset follows the same absence rule; no connect replay.
- Actual live mini close delivered process exit before the owner acknowledgement. Exit routing removed the pane, causing the waiting command to report `stale_pane_close`. Exit routing now retains layout/surface while durable `closePending` is set; the explicit acknowledged command owns removal.
- A real post-close session save failed with SQLite error 5 while the server and GUI shared the DB. GRDB defaults to immediateError. A two-connection regression reproduced the failure; native opening now uses the same bounded five-second busy timeout as the Go owner. No schema or global journal-mode change.
- Pane/tab/workspace Activity diagnostics now distinguish close-intent persistence failure, original-owner mismatch, invalid response and uncertain acknowledgement. Existing action and session-write traces record successful close/save.

## Verification

- Swift service red: `.build/ibd15-swift-red.log` (old pending operation rejected).
- Go reset red: `.build/ibd15-go-red.log` (absent receipt rejected).
- Exit-before-ack red: `.build/ibd15-exit-red.log` (premature removal and stale result).
- Contention red: `.build/ibd15-contention-red.log` (SQLite busy at BEGIN IMMEDIATE).
- Final Swift: `.build/ibd15-final-swift.log`: nine service tests plus the shared database contention regression passed.
- Go race: `.build/ibd15-go-green.log`: focused managed reset tests passed.
- Native component: `.build/ibd15-final-component.log`: 60 close-policy tests passed, covering pane/tab/workspace retention, durable intent, restore, cancellation and exit-before-ack.
- Signed build: `.build/ibd15-final-build.log`, `just build-debug-app`; deep/strict signature verification passed.
- Formatting: touched Swift files use `.build/server-panel-swift-format.json`; Go files gofmt; repository file_length and diff checks passed.
- Two independent Sol Medium reviews approved the close reconciliation and subsequent exit/contention corrections. No recursive delegation.

## Computer-use acceptance

Final signed IbudoDebug, existing mini profile, production untouched:

1. Connect mini, observe Ready, close with native pane Close.
2. Connect mini again, quit Debug GUI, terminate only its identified server, reopen Debug and observe restored unavailable pane.
3. Open a fresh mini connection alongside the old pane. Close the old pane; fresh connection remains Ready. Close the fresh pane.
4. Independent final SQLite/ledger/trace inspection: three successful pane.close actions, three successful session writes (3/4/3 ms), no close-error Activity rows, one saved local terminal, zero live managed SSH resources.

Evidence: `.build/ibd15-final-native-evidence.json` and `.build/ibd15-final-native-start.txt`. Earlier `.build/ibd15-native-evidence.json` deliberately preserves the discovered false stale errors and busy save, before their fixes. Old lost ledger entries remain as history; they are not live connections.

Native pane interactions were exercised directly; tab/workspace close policies were verified through the native component suite. Broad UI parity remains a separate requested audit, not a completion claim here.

## Audit handoff

Launch a separate top-level GPT-6.1-Sol Medium thread, standard speed (`serviceTier: default`), existing project root checkout, passing the parent task. Audit all six panels and workflows with computer use against IbudoDebug, including mini, restart/reconnect/close/reset, Git/PRs, transfers, errors, Activity and traces. No Linux parity or new worktree. Preserve credentials/profiles and production. Use only disposable test files/workspaces and record cleanup.

Before the final contention fix, Profiles temporarily showed a refresh error after restart; the final restart loaded profiles normally. Stress this in the audit. Historical 16:09 current-epoch `managed_ssh_close_unconfirmed` was not independently isolated; do not retroactively attribute it to SQLite. Fresh/mixed final checks passed. Audit wider concurrent/restore workflows and report remaining evidence-backed defects instead of assuming earlier done statuses prove parity.
