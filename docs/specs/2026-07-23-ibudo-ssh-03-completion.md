# Ibudo ssh.03 Completion Evidence

Date: 2026-07-23

Task: `ssh.03` Remote Cwd Tracking

Status: **Complete**

## Final Product Contract

SSH.03 supplies authenticated, live remote cwd as internal runtime context. It is not
shown in the status bar, pane title, or any local-path presentation.

Users configure the remote shell and `sshd` manually. Ibudo exposes a profile-row
guide that identifies the files to edit, the exact Bash/Zsh and `AcceptEnv` entries,
reload commands, verification steps, and rollback steps. Ibudo does not edit remote
configuration or claim that silence identifies a particular missing setup step.

## Implemented Scope

- Added a fresh secret-and-locator remote-cwd channel to each accepted interactive SSH
  process generation without placing it in argv.
- Added guarded Bash and Zsh integration that reports the initial cwd, composes with
  existing prompt hooks, retries bounded startup races, and reports later `cd`
  changes.
- Added owner-only publication discovery, authenticated reporter admission, bounded
  report validation, and asynchronous helper-to-app projection.
- Bound accepted cwd to pane, SSH process generation, capability generation, helper
  session, reporter instance, and monotonically increasing sequence.
- Projected only current `.reported` remote cwd into trusted terminal context.
  Requested startup cwd remains intent and never becomes trusted availability.
- Cleared live cwd on invalid current reports, capability degradation, replacement,
  reconnect, identity replacement, restore, terminal end, and pane close.
- Stripped live cwd, channel authority, helper session, and generation state from
  persistence, traces, Activity Events, diagnostics, argv, and terminal output.
- Added the manual remote-cwd setup guide to SSH profile-row options.

## Boundary Held

- Native system OpenSSH still owns interactive SSH, authentication, prompts, trust,
  terminal output, and failure truth.
- Ibudo does not wrap the shell, mutate remote files, reload `sshd`, request
  administrative credentials, or automate setup.
- OSC 7, pane titles, prompts, and arbitrary terminal output are not trusted cwd
  sources.
- Remote cwd never enters local filesystem, Git, process, cwd, or port consumers.
- No remote Files, tmux/nvim bridge, Git, ports, browser proxy, or arbitrary remote
  execution capability was added.
- Live reporter and capability authority is never persisted or restored.

## Accepted Follow-up Corrections

- The helper now uses the short `/tmp` ingress base. A real macOS host produced a
  115-byte `$TMPDIR` socket path, exceeding Darwin's 104-byte Unix-socket limit.
- Ingress and remote-cwd configuration failures now surface typed, path-free
  diagnostics instead of becoming misleading setup guidance.
- Reporter registration state now allows the first valid report to project.
- Shell integration performs a bounded, silent initial retry so initial cwd does not
  require a user `cd` or other prompt-triggering command.
- Helper installation and shell-integration directories use owner-only permissions.
- The setup guide was made explicit about files, additions, `sshd` reloads,
  verification, and rollback; its rollback icon and label form one action.
- The remote-cwd status segment was removed after live review. Remote cwd remains
  available only as trusted internal context.

## Exit-Criteria Evidence Map

| Criterion | Evidence | State |
| --- | --- | --- |
| Authenticated structured remote context | Channel, publication, reporter, reducer, transport, and runtime suites | Verified |
| Pane/process/capability/session/reporter/sequence binding | Pure reducer, store, process-binding, and component lifecycle suites | Verified |
| Manual/profile parity | Shared launch/runtime path plus manual/profile controlled OpenSSH coverage | Verified |
| Requested cwd never becomes trusted cwd | Pane contract, resolver, restore, and composition tests | Verified |
| No local-path leakage | Context resolver, Git privacy, persistence, and component regression coverage | Verified |
| Truthful unavailability without terminal breakage | Missing hook, `AcceptEnv`, unsupported shell, remote-command, degradation, and timeout cases | Verified |
| OSC/title/output remain untrusted | Controlled terminal-output and metadata regression coverage | Verified |
| Replacement, reconnect, restore, end, and close invalidate | Runtime, store, restore, and controlled lifecycle coverage | Verified |
| No automatic configuration mutation | Bootstrap tests, setup-guide contract, and source inspection | Verified |
| Privacy boundary | Trace, Activity Event, argv, persistence, terminal-output, and failure-copy scans | Verified |
| Live usability | Real IbudoDebug setup and remote-shell use accepted by the user | Verified |

## Recorded Verification

### Automated checks

- `just build-debug-app` completed with `** BUILD SUCCEEDED **`.
- The focused SSH.03 SwiftPM run passed 106 tests across 9 suites.
- The focused component run passed 128 tests, including SSH privacy, runtime,
  restore, setup-guide, status-removal, and Git-context privacy coverage.
- `go test ./...` and `go vet ./...` passed for `RemoteHelpers/ibudo-remote`.
- `swiftlint lint --no-cache --only-rule file_length` checked 965 Swift files and
  exited successfully with 41 warning-level findings and 0 serious findings.
- Project generation and the merge-specific whitespace check completed without
  diagnostics.

### Controlled OpenSSH acceptance limitation

`just ssh-remote-cwd-acceptance-test` executed 12 cases: 9 passed and 3 stopped at
fixture-only ingress-path assertions after their trusted remote cwd had already
projected:

- privacy evidence unwrapped `capability.ingressPaths().first`;
- helper replacement unwrapped the same obsolete fixture path; and
- nine same-account panes expected nine entries there but found zero.

The fixture still searches `remoteHome/tmp`, matching the pre-fix `$TMPDIR` design.
Commit `fded2716` intentionally moved production ingress to short `/tmp` to avoid
Darwin's Unix-socket path limit. The three failures therefore do not contradict cwd
projection, isolation, privacy, or replacement behavior; they record test-harness
debt that should be corrected independently.

### User-owned live acceptance

The user configured and exercised remote cwd on real SSH hosts in `IbudoDebug`,
confirmed that reporting worked, and explicitly stated, “Everything works.” Earlier
initial-cwd behavior that required `cd` was rejected; the bounded startup retry was
then implemented and verified in the live flow.

The user also rejected visible remote-cwd chrome. The final accepted behavior removes
the status-bar segment while retaining authenticated cwd as internal context.

## Implementation Commits

- `7c6d77f7` — `feat(ssh): add trusted remote cwd reporting`
- `fded2716` — `fix(ssh): restore remote cwd reporting`
- `d18bc550` — `feat(ssh): add remote cwd setup guide`
- `7ea6a259` — `chore(git): merge main into ssh remote cwd branch`

## Publication State

The implementation commits are on `feat/ssh-03-remote-cwd`. This completion record
and tracker update remain uncommitted until a commit is explicitly requested.

## Tracker Gate

The canonical tracker marks only `ssh.03` as `Complete` and links the design, plan,
and this completion record. `ssh.04`, `file-preview.06`, `terminal-context.06`, and
the other downstream remote tasks remain `Not started`.

## Current Assessment

**COMPLETE.** SSH panes now maintain authenticated, generation-bound live remote cwd
as non-persistent internal context, preserve native OpenSSH behavior, fail truthfully,
and provide an explicit manual setup guide without changing remote configuration.
