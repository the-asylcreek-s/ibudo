# Ibudo ssh.12 Completion Evidence

Date: 2026-07-22

Task: `ssh.12` Remote Capability Transport And Pane Launch Identity

Status: **Complete**

## Implemented Scope

- Added generation-bound remote-capability launch, state, session, helper-manifest,
  protocol, and process contracts beside the existing interactive SSH terminal.
- Preserved immutable profile launch snapshots and captured supported manual OpenSSH
  configuration graphs into owner-only generation snapshots.
- Added isolated OpenSSH probe, upload, bootstrap, cleanup, primary-helper, and
  filesystem-transport process roles without sharing the interactive PTY or process.
- Added the authenticated, versioned, bounded `ibudo-remote` protocol, helper bundle,
  atomic bootstrap flow, primary and filesystem transports, and session-private
  remote-tool ingress.
- Connected capability generation and session ownership to `TerminalRuntimeRegistry`,
  pane projection, close/exit/replacement invalidation, persistence stripping, and
  bounded diagnostics.
- Added controlled real-OpenSSH evidence for immutable post-drift-check child launch,
  pre-check drift refusal, registry generation and session-ID rotation, process-group
  termination, and ingress socket cleanup.

## Boundary Held

- System OpenSSH continues to own visible trust, authentication, prompts, terminal
  output, and pre-helper failure truth.
- Capability processes do not receive stored secrets, credential links, app sockets,
  an interactive PTY, or the interactive SSH process's state.
- Manual `Match exec`, unsupported dynamic Include expansion, effective
  `ProxyJump`, and effective `ProxyCommand` remain capability-unavailable without
  changing the interactive pane.
- Capability failure does not close, retarget, relabel, or weaken the interactive
  terminal.
- Live capability generations, session IDs, processes, pipes, requests, frames,
  sockets, secrets, and readiness are not persisted or restored.
- Remote cwd, remote Files operations/UI, tmux/nvim semantics, remote Git, remote
  ports, browser proxying, and arbitrary remote execution remain assigned to later
  catalog tasks.
- No visible UI or copy changed. Manual UI signoff was therefore not required.

## Final Review Corrections

- The post-drift-check race now installs an idempotent resume defer immediately after
  pause confirmation. It proves callback-worker exit and descriptor FIFO removal.
- Acceptance write-block observation has a five-second default deadline and releases
  blocked writers on timeout or cancellation. Fixture-owned synchronous processes
  have a 15-second default deadline, bounded SIGTERM/SIGKILL windows, deterministic
  reaping, and file-backed output that cannot block the deadline on a full pipe.
- Real OpenSSH capability startup routes through the production
  `TerminalRuntimeRegistry` lifecycle seam. Replacement, accepted close, and terminal
  exit terminate the exact primary/filesystem process groups and remove or rotate
  ingress sockets.
- The capability store allocates a bounded session ID when authenticated readiness is
  accepted. The registry projects it only for the matching pane and capability
  generation, clears it on end/replacement, and rejects late projections from a stale
  generation.
- A replacement generation receives a distinct session ID. Controlled registry
  acceptance proves that rotation alongside distinct child identities and ingress
  paths.
- Pane and snapshot sanitizers strip the live session ID and reset capability state on
  persistence and restoration.
- Final whole-stack review approved the corrected source and evidence.

## Exit-Criteria Evidence Map

| Criterion | Evidence | State |
| --- | --- | --- |
| Manual and profile panes receive immutable generation-bound capability launches. | Launch contracts, manual graph tests, profile launch tests, and component coverage. | Verified |
| Every capability process is isolated from the interactive terminal and other roles. | Process contracts and controlled process-group observations. | Verified |
| Pre-check drift refuses a child while later mutation cannot retarget it. | Config-race controlled acceptance. | Verified |
| Helper bootstrap preserves the previous helper and verifies platform integrity. | Bootstrap, manifest, script, Go, and bundle suites. | Verified |
| Primary and filesystem transports authenticate and enforce bounded protocol state. | Shared protocol fixtures and Swift/Go transport suites. | Verified |
| Session identity is allocated, projected, rotated, and stale-safe. | State/store, registry, pane projection, persistence, restore, and controlled registry evidence. | Verified |
| Registry replacement, close, and terminal exit terminate real transports. | Registry SwiftPM/component tests and controlled OpenSSH registry acceptance. | Verified |
| Ingress is private, generation-bound, rotated, and removed on termination. | Helper ingress tests and controlled registry acceptance. | Verified |
| Persistence and diagnostics retain only bounded non-secret state. | Projection, restore, privacy, and trace tests. | Verified |
| Interactive SSH remains usable when capabilities are unavailable. | Runtime integration and controlled acceptance. | Verified |

## Recorded Verification

### Final controlled OpenSSH acceptance

- The controlled acceptance suite, now invoked with
  `just ssh-remote-capability-acceptance-test`: 12 tests passed with 0 failures in
  162.531 seconds;
  Xcode completed in 166.952 seconds.
- The exact suite includes 9 end-to-end OpenSSH cases, 2 config-race/bounded-wait
  cases, and 1 real registry lifecycle case.
- The registry case proves fresh session-ID allocation, projection to the matching
  pane/generation, distinct replacement-session rotation, stale rejection, process
  termination, and ingress removal.

### Latest Task 6 and session-identity evidence

- SSH remote-capability aggregate: 51 tests passed.
- Transport/store focus: 19 tests passed.
- Registry focus: 28 tests passed across the registry and cohesive capability
  lifecycle suites after the test-only split.
- Pane projection focus: 1 test passed.
- Task 6/7 component suite: 8 tests passed.
- Controlled real-OpenSSH registry rotation: 1 test passed.
- State contracts: 7 tests passed.
- SSH pane identity contracts: 13 tests passed.
- SSH09 integration: 4 tests passed.
- Session snapshot projection: 19 tests passed.
- Restore planner: 57 tests passed.
- Close policy: 44 tests passed.
- Go server `./...`: all packages passed.
- One concurrent transport fairness test failed once. Full transport and aggregate
  reruns then passed without recurrence; no production or test workaround was added.

### Broader automated evidence

- `just unit-test`: 409 tests passed with 0 failures.
- `just component-test`: the final clean run passed 1,282 tests with 0 failures.
- `just integration-test`: 204 tests passed, with 2 expected skips and 0 failures.
- `just environment-test`: 30 tests produced the 30 expected opt-in skips and no
  failures.
- Manual-config and capability-process SwiftPM focus: 52 tests passed across 2
  suites.
- Credential privacy acceptance: 4 tests passed.
- The broad SwiftPM run initially reported 1 issue among 2,014 tests, but the captured
  stream did not retain the failing test name. An immediate broad failure-filtered
  rerun completed with exit code 0; focused capability suites remained green.

### Helper, build, and bundled-artifact evidence

- `just remote-helper-test` passed all Go tests in the command, ingress, protocol,
  and server packages.
- `just remote-helper-sync` rebuilt the committed bundle, and
  `just remote-helper-verify` accepted its manifest and artifacts.
- The synchronized bundle contains exactly three executable helpers:
  - `linux-amd64`: 4,717,143 bytes,
    SHA-256 `9c3b684ca1e8ea80c697d68b7565feb825c40b7aecd4ef16b684a3f719adcac6`;
  - `linux-arm64`: 4,554,919 bytes,
    SHA-256 `1c89ed7e4857e6e89e532b4eeeeee5f5ba37461b802184128d6c27cbb7e2599d`;
  - `darwin-arm64`: 4,636,610 bytes,
    SHA-256 `22a0a9f795f49def78c77e8657eebbed415a4181ecd38119d914255589474f63`.
- `just build` and `just build-debug-app` each completed with
  `** BUILD SUCCEEDED **`.
- `just remote-helper-verify-app-bundles` passed, as did direct verification of the
  `Ibudo.app` and `IbudoDebug.app` resource bundles.
- Final `swift build -c release` completed successfully after the registry test-suite
  split.

### Unrelated test-only verification stabilizations

- `LocalPortScannerEnvironmentTests` performs one bounded second observation only
  after the first real `lsof`-backed scan confirms that the listener was missed.
- The Git-context component test waits on the expected published snapshot condition
  before dispatching its action assertion.
- The SSH secret-insertion privacy fixture retains its trace writer and uses the
  existing deterministic `flushForTesting()` seam before reading trace bytes.
- The privacy source-inventory expectation moved from 432 to 453 for SSH.12 production
  sources.

These are test/evidence changes only; no unrelated production behavior changed.

### Transient component context

The first full component run failed
`RuntimeLaunchBootstrapGitContextTests.testFreshRuntimeCreationSchedulesFocusedGitReconcileForSelectedTerminal`
because its fresh-runtime branch expectation was `nil` while the observed branch was
`main`. The exact focused rerun passed 1/1 in 0.120 seconds, and the next full
component run passed all 1,282 tests. No change was made in response to that transient
result.

### Static and workspace checks

- `just format` completed successfully.
- `swiftlint lint --no-cache --only-rule file_length` checked 888 Swift files and
  exited successfully with 34 warning-level findings and 0 serious findings.
- `git diff --check` completed without diagnostics.
- All 62 final untracked files passed individual
  `git diff --no-index --check /dev/null <file>` checks after this record was created.

## Cleanup State

- No SSH.12 fixture, loopback SSH, `IbudoRemoteHelperFixture`, bounded-wait child, or
  descriptor FIFO remains.
- `/Users/asyl/.ibudo` is absent.
- No `/private/tmp/i12-*` fixture root remains.
- Ten earlier disposable artifacts remain recoverable in `/Users/asyl/.Trash`:
  - `ibudo-ssh12-accidental-deriveddata-20260721-2234`
  - `ibudo-ssh12-generated-20260721-2218`
  - `ibudo-ssh12-plan-spike`
  - `ibudo-ssh12-stale-ingress-081C825F`
  - `ibudo-ssh12-stale-ingress-9A0457F6`
  - `ibudo-ssh12-task3-file-length-final3-20260721.log`
  - `ibudo-ssh12-task3-file-length-initial-20260721.log`
  - `ibudo-ssh12-task3-file-length-rerun-20260721.log`
  - `ibudo-ssh12-task3-history-file-length-20260721.log`
  - `ibudo-ssh12-task3-starvation-file-length-20260721.log`

## Publication State

The implementation, tests, design amendment, plan, completion record, and tracker
update remain local uncommitted changes. No commit or push was requested or performed.

## Tracker Gate

The canonical tracker marks only `ssh.12` as `Complete` for this closeout and links
the design, plan, and this completion record. `ssh.03`, `ssh.04`, and
`terminal-context.06` remain `Not started`.

## Current Assessment

**COMPLETE.** SSH panes now own isolated, immutable, generation- and session-bound
remote capability runtime with authenticated helper transports, truthful failure
boundaries, registry-owned lifecycle termination, private ingress, non-persistent
session identity, bounded diagnostics, and passing final controlled OpenSSH evidence.
