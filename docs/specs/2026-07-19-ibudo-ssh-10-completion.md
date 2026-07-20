# Ibudo ssh.10 Completion Evidence

Date: 2026-07-20

Task: `ssh.10` SSH Profile Login And Key-Passphrase Insertion

Design: `docs/specs/2026-07-19-ibudo-ssh-10-design.md`

Plan: `docs/plans/2026-07-19-ibudo-ssh-10.md`

Status: **Complete**

## Implemented Scope

- Added the payload-free **Insert SSH Login Password** and **Insert SSH Key
  Passphrase** actions for command-palette and configured-keybinding invocation.
- Limited availability to the keyboard-focused, running, profile-backed SSH pane with
  one exact valid purpose link, credential metadata, process generation, active app
  window, and supported direct-delivery runtime.
- Added exact Keychain retrieval on the existing protected credential path, followed
  by authoritative revalidation of the pane, profile, purpose link, credential,
  generation, focus, and runtime after system authentication returns.
- Added one in-flight insertion per pane generation so concurrent or delayed retrieval
  cannot reorder delivery.
- Added a dedicated result-bearing terminal-runtime delivery path that writes only the
  retrieved secret bytes to the existing host-managed SSH PTY.
- Added bounded unavailable, cancelled, authentication-denied, missing-credential,
  delivery-failed, and possible-partial-delivery feedback without exposing secret or
  target identity.
- Added privacy-bounded diagnostics and explicit exclusion from generic action traces,
  Activity Events, Local Control, persistence, restoration, argv, environment, and
  pasteboard paths.
- Added action, coordinator, direct-delivery, real-PTY, command-palette, runtime,
  production-composition, privacy, and opt-in signed-host acceptance coverage.

## Boundary Held

- Ibudo does not inspect prompt text, terminal output, scrollback, echo state,
  authentication mode, or effective OpenSSH configuration before inserting a secret.
- OpenSSH remains authoritative for prompt presentation, authentication negotiation,
  submission, acceptance, failure, and remote readiness.
- Delivery sends no Enter, carriage return, line feed, bracketed-paste marker, or other
  submission byte. The user decides when to invoke the action and when to submit.
- Manual SSH panes and plain `ssh` processes inside local terminal panes remain
  ineligible.
- No administrator-password insertion action was added; that remains `ssh.11`.
- No askpass helper, broker, socket, helper process, generic raw-input API, clipboard
  workaround, default shortcut, prompt detector, retry loop, or success history was
  introduced.
- Secret bytes never enter generic action payloads, Codable state, diagnostics,
  persistence, accessibility output, argv, environment, or the pasteboard.

## Accepted Follow-up Corrections

Direct interaction and merged-suite verification produced the following accepted
corrections:

- removed historical `target_changed` tracking from the insertion decision path;
  after Keychain returns, the current authoritative state alone determines whether the
  exact captured target is still valid;
- preserved insertion when the Keychain authentication sheet temporarily changes app
  focus and the original palette-owned pane is valid again when authentication ends;
- retained fail-closed final revalidation for real pane, profile, purpose, credential,
  generation, window, focus, or runtime changes;
- renamed implementation and test identifiers from task-number names to the
  capability-owned `SSHSecretInsertion` and `SSHProfiles` vocabulary; and
- corrected merged-suite expectations, target dependencies, test-window lifetime, and
  asynchronous runtime teardown so the complete test matrix runs without host
  restarts or database teardown races.

## Exit-Criteria Evidence Map

| Criterion | Evidence | State |
| --- | --- | --- |
| Both payload-free actions are registered with closed purposes. | `SSHSecretInsertionActionHandlers`; `BuiltInActions`; Commands tests. | Verified |
| Availability requires the exact focused live profile pane and performs no Keychain read. | `SSHSecretInsertionRuntimeComposition`; runtime and privacy suites. | Verified |
| Retrieval is exact and the authoritative target is revalidated afterward. | `SSHSecretInsertionCoordinator`; composition and race coverage. | Verified |
| One operation per pane generation prevents queued or reordered insertion. | Coordinator in-flight gate and SwiftPM concurrency tests. | Verified |
| Delivery uses a dedicated generation-bound path and sends no submission data. | `SSHSecretDeliveryContracts`; `SSHSecretPTYWriter`; direct and real-PTY tests. | Verified |
| Possible partial delivery is not retried and produces bounded recovery guidance. | Delivery result mapping, feedback, and runtime tests. | Verified |
| Manual panes and local-terminal SSH processes remain ineligible. | Action availability and production-composition coverage. | Verified |
| Generic observation, persistence, remote invocation, and pasteboard paths contain no secret. | Privacy analyzer, sentinels, integration coverage, and source scans. | Verified |
| Administrator insertion remains outside this task. | Registered-action assertions and `ssh.11` tracker state. | Verified |

## Recorded Verification

### Complete automated matrix

The merged `main` tree was verified on 2026-07-20:

- `just swiftpm-test`: 1,845 tests passed across 175 suites.
- `just unit-test`: 395 tests passed.
- `just component-test`: 1,220 tests passed.
- `just integration-test`: 198 tests executed, with 196 passed, 2 explicit opt-in
  protected/signed-host tests skipped, 0 failures, and no test-host restart.
- `just environment-test`: the target built successfully; all 18 environment-owned
  tests skipped because their explicit OpenSSH, watcher, or database opt-ins were not
  supplied.

The two skipped integration tests require explicit protected-Keychain or signed-host
configuration. The default full-suite result does not claim those selectors ran.

### Repository quality gates

- `just format` completed after the merged-suite corrections.
- `swiftlint lint --no-cache --only-rule file_length` checked 840 Swift files and
  exited successfully with 23 warning-level findings and 0 serious findings.
- `git diff --check` passed before the implementation stabilization commit.
- The completed implementation and test stabilization were pushed to `origin/main`,
  with local `HEAD` matching the remote before this documentation change.

### User-owned Keychain and terminal interaction

The user connected through a real SSH profile, opened the command palette, invoked
**Insert SSH Login Password**, authenticated through the macOS Keychain sheet by
clicking **OK**, and observed that the original implementation incorrectly reported
the operation as cancelled while the palette remained open.

After historical `target_changed` tracking was removed and final authoritative
revalidation became the sole target decision, the user repeated the interaction and
reported that it was materially better. The user then requested formatting,
publication, and this completion closeout. This records acceptance of the real
profile-backed palette, system-authentication, focus-return, and insertion path. It
does not claim a separate user-owned VoiceOver or key-passphrase interaction run;
those paths are supported by the shared implementation and automated evidence.

## Publication State

The implementation, accepted correction, capability-name cleanup, merge, and final
suite stabilization are present on `main` through:

- `b425d30d` `feat(ssh): add secret insertion actions`
- `760895fa` `fix(ssh): preserve insertion after authentication`
- `75ae3da6` `refactor(ssh): remove ssh10 identifiers`
- `9b7b4526` `feat(ssh): merge secret insertion`
- `e2c996be` `fix(test): stabilize full suite execution`

These commits are pushed to `origin/main`. This completion-document and tracker
change remain uncommitted until explicitly requested.

## Tracker Gate

`docs/specs/2026-06-02-ibudo-task-completion.md` marks only `ssh.10` as `Complete`
and links the design, plan, and this completion record. `ssh.11` remains `Not
started`.

## Current Assessment

**COMPLETE.** Explicit Login-password and Private-key-passphrase actions now retrieve
one exact protected credential, revalidate the focused profile-backed SSH target, and
deliver only the secret bytes through the generation-bound PTY path without Enter or
protocol interpretation. The privacy boundary, failure classification, full default
test matrix, merged-suite stability, and user-owned real Keychain interaction are
recorded, while administrator insertion remains deferred to `ssh.11`.
