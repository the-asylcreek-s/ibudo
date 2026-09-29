# SSH profiles and OpenSSH configuration: completion evidence

Status: the corrected implementation passes focused checks, builds, and final
live acceptance with newly created Coder and ordinary Mac SSH profiles. Both
inherit configuration with blank username and port. Earlier snapshot-loading
UI checks and traces are superseded by the acceptance evidence below.

## Current behavior

Ordinary saved profiles connect through system OpenSSH and its normal
configuration. The initial master no longer uses `-F /dev/null`. Explicit profile
fields supply command-line options; unset username and port inherit OpenSSH
settings. A blank editor port stays unset through storage and the launch snapshot.
Older snapshots with an explicit port of `22` still decode and retain that value.

The existing editor, static importer, commands, storage, and launch path retain
five added typed options: `ProxyCommand`, `ConnectTimeout`,
`StrictHostKeyChecking`, one `UserKnownHostsFile`, and `LogLevel`. Static import
remains a previewed, nonexecuting flow for supported literal blocks. There is no
configuration-loading action, runtime `ssh -G` resolver, new configuration parser,
or Coder-specific handler.

The interactive terminal session reads normal OpenSSH configuration, including
`SetEnv`, while reusing the pane's private master socket. It omits identity-file
arguments, disables proxy and local-command execution, and clears configured
forwardings. Helpers retain `-F /dev/null` isolation and the same private socket
and guards. Both fail closed if the master is unavailable. Check and close commands
also use `-F /dev/null` with that private socket. The existing keepalive values of
15 seconds and 5 missed replies, plus the `LC_CTYPE` transport policy, remain.
User SSH configuration and workspace autostart policy are unchanged.

## Current automated checks

- Actual OpenSSH configuration fixtures passed 3/3. Test-only `ssh -G` calls
  confirmed alias inheritance, explicit profile overrides, and legacy port-22
  snapshot decoding.
- Focused SwiftPM checks passed 101 tests covering owned connections, storage,
  static import, launch identity, search, and action confirmation. Additional
  regression checks passed 97 tests. A separate known-hosts path parser check
  passed 1/1.
- Xcode editor checks passed 16/16, and component import checks passed 25/25.
- Two focused terminal-session regressions passed. A real `ssh -G` fixture confirms
  inherited `SetEnv`, private-socket guards, and cleared forwardings.
- Three focused SSH launch-environment tests passed for missing, empty, and
  nonempty TERM. The empty case failed before the correction.
- Final `just build-debug-app`, repository-wide SwiftLint `file_length` (68
  warnings, 0 errors), and `git diff --check` passed. Independent specification
  and quality reviews found no issue.

Initial acceptance logs use the `standard-*` prefix in the ignored local
`.build/coder-ssh-evidence` directory. The broader earlier baseline run failed in
`authenticationWaitDoesNotPublishProbeOrFailure`. The same failure was reproduced
on pristine commit `009253b`, and the broader terminal-session test run still
fails there, so this record does not claim a full-suite pass. Follow-up logs use
the `term-*` prefix in the same directory.

## Initial live acceptance, before terminal-session correction

The UI started with no saved profiles. Two profiles were created through the
ordinary editor, one for a Coder alias and one for an ordinary Mac alias. Only
display name and address were entered. Username, port, password, identity files,
and proxy settings stayed blank. Read-only database checks confirmed null username,
port, and all five added options, with zero identity-file references and zero
credential links for both profiles.

Both connected without password prompts, completed shell integration, and
published trusted remote cwd. Reconnect and app-restart restoration also reached
Ready without password prompts. Both terminals showed the remote zsh startup
warning `terminfo[kcbt]: parameter not set`. It did not block commands, cwd
tracking, or Files during this run.

The ordinary Mac profile's warning came from the interactive slave suppressing
OpenSSH configuration: its configured `SetEnv TERM` reached a direct SSH session
but not the private slave. Adding that value to the saved profile removed the
warning; removing it brought the warning back. A private-master reproduction
confirmed that letting only the interactive slave read normal configuration
restored the configured TERM and its `kcbt` capability.

The Coder profile exposed a separate cause. At the diagnostic snapshot, it had no
effective `SetEnv`, and the normally launched app had an empty `TERM`. Read-only
inspection of its interactive remote shells confirmed `TERM=`. Plain SSH with an
empty or unset local TERM reproduced the same warning. The SSH launch factory's
existing `xterm-256color` fallback applied only when TERM was absent; it now also
applies when TERM is empty. A nonempty TERM remains unchanged. Three focused
environment tests, including a red-before-green empty case, passed. Plain SSH
with the fallback value had the `kcbt` capability and no startup warning. Live
app verification of this final correction is recorded below.

| Profile | First Ready | Reconnect | Restore after app restart |
| --- | ---: | ---: | ---: |
| Coder alias | 3,724 ms | 994 ms | 1,344 ms |
| Ordinary Mac alias | 1,311 ms | 995 ms | 1,236 ms |

In each terminal, a shell command created a disposable file and changed directory.
Files followed the remote cwd and displayed the exact contents: 25 bytes for the
Coder fixture and 24 bytes for the Mac fixture. The `fs.read` spans succeeded in
12 ms and 10 ms respectively. Both fixtures were removed through the UI, and an
external absence check exited successfully for each. The app was left with both
saved profiles, one healthy SSH pane per profile, and a local shell.

The telemetry capture includes the rotated runtime log so the initial connections
are covered. It contains no failed SSH spans. A targeted scan found zero matches
for the private host, path, and command sentinels. The Activity UI still shows
"Diagnostics store pending", an existing limitation. During this test window,
persisted Activity rows contained two existing SSH close-confirmation-blocked
events and their system confirmations. There were no removed-resolver events;
this record does not claim new profile-create or connect Activity events.

Initial live evidence is in these ignored local files under
`.build/coder-ssh-evidence`:

- `standard-live-acceptance.json`
- `standard-live-runtime-traces.json`
- `standard-live-activity-events.json`
- `standard-profile-persistence.json`

## First live retest after interactive-session correction

The ordinary Mac profile connected Ready in 1,521 ms with no profile `SetEnv`.
Its shell reported `xterm-256color` with `kcbt`, showed no startup warning, and
Files followed the remote cwd. The Coder profile connected Ready in 3,636 ms and
Files also worked, but its terminal still showed the warning. This run preceded
the empty-TERM correction above. Its trace had 55 successful SSH spans and no
failed spans. A targeted privacy scan found no private host, home-path, or command
sentinels. Activity still showed "Diagnostics store pending" and no new persisted
rows during the bounded check. The evidence is saved in the ignored local files
`term-live-acceptance.json` and `term-live-runtime-traces.json`.

## Final live acceptance

After a fresh debug build and app restart, both restored SSH panes reached Ready:
1,862 ms for the ordinary Mac profile and 1,879 ms for Coder. Both shells printed
`TERM=xterm-256color` and `kcbt=ESC[Z`, with no startup warning. Files listed
the correct remote home in each pane. Read-only storage checks confirmed that
both saved profiles still have no `SetEnv` rows and have null username and port.
The user's SSH configuration was not edited.

The final trace contains 57 successful SSH spans and no failed spans. A targeted
privacy scan found no private host, home-path, or command sentinels. Activity
still showed "Diagnostics store pending" and no persisted rows during the bounded
check. Final evidence is in the ignored local files `term-final-acceptance.json`,
`term-final-runtime-traces.json`, and `term-final-activity-events.json`.

## Retained helper regression evidence

Earlier live testing exposed two helper issues. These fixes remain in the corrected
implementation, but the earlier UI flow used copied configuration snapshots.

Explicit identity-file arguments for absent default keys caused slave processes
to emit warnings before helper probing. Private master reuse now removes those
identity arguments from slaves while retaining them on the initial master. The
current focused tests cover identity removal, option values containing `-i`, and
remote-command arguments that must be preserved.

A simultaneous helper installation failed while another succeeded. A local
actual-script test reproduced a cleanup race: one attempt removed another
attempt's open upload and temporary success marker. Removing the shared cleanup
sweep made that regression test pass. The exact cause of the earlier live upload
failure was not captured in remote stderr. Simultaneous fresh installation was
not replayed on the remote workspace; its installed helper was preserved.

The earlier snapshot-based flow reached Ready, exercised remote cwd and Files,
and completed reconnect and restoration. Those observations support the retained
helper work only. Its UI timing, persistence comparison, and trace/privacy checks
are superseded as acceptance evidence for the corrected profile connection flow.

## SSH startup Activity warning follow-up (2026-09-29)

The existing startup trace recorder now appends an SSH Activity warning for three
final, actionable outcomes: activation timeout with inactive directory tracking,
remote services unavailable, and remote services degraded. Each row records the
allowlisted reason and phase, bounded elapsed time when valid, pane and tab
identifiers, and the trace and span identifiers from the emitted trace. Routine
progress, cancellation, normal connection end, and launch failure keep their
existing recording behavior. Startup diagnostics do not persist host, profile,
proxy, command arguments, environment, output, or paths.
This supersedes the earlier trace-only policy for those three startup outcomes.

Focused `IbudoComponentTests/SSHStartupTraceRecordingTests` passed 5/5. The tests
confirmed all three warning reasons, exclusions for routine and mismatched
phase/reason data, omission of malformed elapsed time, exact trace correlation,
private-data filtering, and persistence after closing and reopening the database.
`just build-debug-app` passed. Repository-wide SwiftLint `file_length` exited 0
with 68 warnings and no errors. Evidence is in ignored local files with the
`activity-*` prefix under `.build/coder-ssh-evidence`.

The earlier final live run's 57 successful SSH spans and zero persisted Activity
rows are consistent with this policy: no actionable startup failure occurred.
The Activity panel's "Diagnostics store pending" placeholder is a separate UI
limitation; these rows are verified through the actual Activity store and database
reopen. This follow-up did not add a panel view or change trace capture policy.
Focused test output is `activity-focused-final.log`; debug-build output is
`activity-build-debug-app.log`; the full-repository file-length result is
`activity-file-length.log` in the same ignored evidence directory.
