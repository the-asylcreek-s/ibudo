# Retire manual SSH connections

## Approved scope

Saved profiles are the sole entrypoint for new Ibudo-managed SSH panes. The user confirmed there are no existing manual panes to preserve, so this change removes manual identity, restoration and runtime support without a migration layer.

Native OpenSSH configuration remains available to ordinary `ssh` commands in a local terminal and as an explicit profile import source. Saved profiles retain their isolated, typed configuration. This change does not add jump hosts, proxies or forwarding to profiles.

## Implementation

- Remove Manual Connect, picker presentation, `ssh.open_new_pane_modal` and `ssh.new_pane`.
- Allow `ssh.connect_profile` through local control using the existing asynchronous profile lookup and action dispatch. Preserve explicit workspace/tab targeting, freshness validation, immutable launch snapshots and persistence observation.
- Remove the obsolete profile CWD setup guide and its action. Saved profiles use the session bootstrap without server AcceptEnv or shell startup-file edits.
- Remove `SSHHostIntent`, manual launch/destination variants, legacy host-intent decoding, native-config graph capture/evaluation, source-drift checks and snapshot leases.
- Preserve profile identity encoding, generation ownership, single-use spawn authorization, owned SSH connections, bootstrap, authenticated CWD, remote filesystem/tools, startup progress and failure recovery.
- Convert shared tests to saved-profile fixtures. Remove only manual-exclusive coverage.

An unexpected old manual payload follows the existing invalid-SSH-context restore path. No automatic profile is created and no native config values are silently discarded into a new profile.

## Verification

Required checks are focused SwiftPM SSH/core/pane/command tests, Xcode component checks for local-control dispatch and affected runtime/session behavior, Debug app build, full repository file-length lint, and a live IbudoDebug profile connection.

Live verification performed against IbudoDebug:

- Manual Connect is absent from the SSH panel.
- The saved-profile menu contains Edit, Duplicate and Delete; the old setup guide is absent.
- A local-control `ssh.connect_profile` request with `profile_id` and workspace/tab address successfully opened mega-dev.
- The new pane reached Ready and `app.identify` reported `cwd_source=ssh_remote`, `has_remote_cwd=true`, and SSH provider status available.
- Both retired action IDs returned `unknown_action`.

Automated checks:

- Terminal runtime SwiftPM: 407 tests in 40 suites passed in a serial run. An earlier run stalled in a Foundation process wait; the isolated rerun completed successfully.
- Focused core, pane-runtime and command checks passed, including profile identity, generation ownership, action registration and review/confirmation behavior.
- Affected component connection, local-control, persistence and capability suites passed. The final restore/publication rerun passed all 38 tests, including corrupt profile payload rejection and immutable profile restore.
- Xcode unit target compiled; 127 focused persistence, restore, projection and layout tests passed.
- Debug app build passed. Full repository file-length lint passed with no serious violations.
- The broader test runs are not fully green: command tests contain unchanged file-action schema/message expectations, and two unchanged component UI tests failed (PR-header layout and a source-comment button lookup). These were left outside this retirement change.
- Disposable OpenSSH acceptance: all 23 distinct checks passed across focused runs (13 CWD, 8 capability, 1 registry lifecycle, 1 remote files). This includes Bash/Zsh without AcceptEnv, nine simultaneous same-account sessions, automatic restored CWD, forged metadata rejection, private-state redaction, helper replacement, stale-report rejection, generation rotation and filesystem behavior. The final four-check run passed with no failures.
- Production implementation and entry points passed independent spec and quality reviews; the migrated registry acceptance harness also passed review.

The acceptance harness now starts real retained profile PTYs before waiting for helper readiness. It discovers ingress through fixture-owned publications and tests the current authenticated protocol boundaries. It does not install CWD startup hooks or require AcceptEnv.

Abrupt SSH shutdown can leave unreachable ingress directories. The existing bounded cleanup on subsequent helper startup removes them; nine-session and registry acceptance verify both unreachability and reclamation. Improving immediate graceful teardown is a separate follow-up, not part of manual-mode retirement.

Test fixtures, their processes, and known ingress paths were cleaned up. Regular Ibudo was not used for live validation.

## Trace coverage follow-up (2026-09-16)

The post-retirement audit found gaps around authentication, shell integration, startup progress and Reconnect. The follow-up adds:

- `terminal.ssh.remote_capability_operation` operations `wait_for_authentication`, `resolve_profile_contract` and `install_shell_integration`. Authentication and installation record outcomes and bounded durations. Verified warm integration emits `reused`; best-effort installation failure remains visible without preventing helper startup.
- `terminal.ssh.startup_transition` with allowlisted phase/reason and elapsed milliseconds capped at 300,000. It records new attempts, stage changes, activation timeout, authenticated directory recovery, directory loss and stopped connections. Initial generation attachment and repeated unchanged phases do not create duplicate transitions.
- Reconnect uses the production recorder for `action.dispatch` with `action.source=ssh_startup_progress`, including failed dispatches.

The new startup events retain only local pane/tab correlation, typed outcomes and bounded timing. They do not expose remote destinations, paths, credentials, shell output, environment or generation identities, and do not produce Activity entries. Ended or replaced generations cannot publish late diagnostics; teardown is represented by the existing session-ended record.

The obsolete `evaluate_configuration` operation, `evaluation` process role/deadline and configuration-evaluation fallback name are removed from executable sources. The capability state machine still uses its evaluation phase to resolve the saved-profile contract. Superseded design documents and previously written trace files remain historical evidence.

Follow-up verification passed: 92 focused SwiftPM tests, four app-level trace/privacy/Reconnect tests, and the disposable OpenSSH cold/warm capability test. The final Debug build and repository file-length lint passed (zero errors); independent specification and quality reviews approved the change.

A fresh mega-dev pane in IbudoDebug reached Ready with authenticated remote CWD. Its traces recorded authentication in 2,690 ms, verified integration reuse, startup transitions and Ready at 6,600 ms. The current attempt emitted no retired evaluation diagnostic or role. The test pane was closed and the original local pane restored. Regular Ibudo was untouched.

## Supersession: saved profile configuration (2026-09-29)

Manual Connect remains retired, but the statement above that saved profiles retain
isolated typed configuration is outdated. The initial profile master and
interactive session now read normal OpenSSH configuration. Explicit typed fields
override inherited values, including the newly supported `ProxyCommand`.
Background helpers, master checks, and close commands stay isolated with
`-F /dev/null` and the pane's private socket. This change does not add a
Coder-specific launch path or change workspace autostart. See the
[completion evidence](../specs/2026-09-29-openssh-profile-compatibility-completion.md).
