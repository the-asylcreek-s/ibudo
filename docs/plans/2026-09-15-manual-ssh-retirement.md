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
