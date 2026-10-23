# SSH Pane Launch Identity And Remote Capability Channels

Status: agreed. Updated 2026-09-16 to reflect the saved-session bootstrap and recovery
work merged in `3823af0`. This revision replaces the original manual/profile split,
independent background authentication and no-multiplexing design. ADR 34 owns
OpenSSH protocol interaction; ADRs 35 and 36 own credentials and explicit insertion.

## Decision

- Saved profiles are the sole entrypoint for Ibudo-managed SSH panes.
- A plain `ssh` command inside a local terminal is not automatically upgraded.
- Each terminal process generation owns one private OpenSSH master connection.
  Its interactive session and helper processes share that authenticated connection.
- OpenSSH handles host trust and authentication through the visible terminal PTY.
  Ibudo neither parses prompts nor captures credentials to authenticate helpers.
- Helper failure degrades remote features without taking ownership of terminal input
  or terminating an otherwise usable terminal.

## Pane launch identity

```text
SSHPaneLaunchIdentity
  profile(profileID, profileRevision, immutableLaunchSnapshot)
```

The identity retains profile UUID provenance and a complete non-secret snapshot.
The connection uses `-F /dev/null` and supported typed options from that snapshot.
Running panes never silently adopt later profile edits. Native OpenSSH configuration
remains an explicit import source and is available to ordinary shell `ssh` commands.

Persisted identity contains no passwords, passphrases, credential UUIDs, control
socket paths, process IDs, helper handles or live authentication state. Manual
identities, the manual picker and legacy host-intent decoding are removed.

## Connection ownership and authentication

A local wrapper owns a non-detached `ssh -M -N` master and an interactive slave.
The master uses a fresh owner-only local directory and private control socket for
that terminal process generation, with `ControlPersist=no`. There is no host-wide,
cross-pane or cross-app connection reuse.

The wrapper and helper coordinator wait for successful `ssh -O check` readiness.
Each check is bounded and cancellable; socket existence alone is insufficient.
Waiting for the user to complete terminal authentication does not consume helper
setup deadlines. A successful check permits use of the owned connection; it does
not identify the authentication method, prompt, trust decision or shell state.

Interactive and helper slave invocations select that exact socket with
`ControlMaster=no` and `ControlPersist=no`. `ProxyCommand=/usr/bin/false` prevents
fallback to a new network connection when the master is unavailable. Slaves also
use `ProxyJump=none` and disable local commands. The master alone performs the
profile-authorized connection setup. Jump hosts, proxies and forwarding are not
added to the saved-profile contract.

Normal shell logout preserves the session's exit status and ends the owned master
and helper channels. Cancellation, replacement, pane destruction and app teardown
release owned processes and local socket state. Reconnect creates a fresh connection
rather than attaching to the old pane's master.

## Session bootstrap and warm reuse

After authentication, the interactive session runs a bounded session launcher while
background setup probes the remote platform and installed artifacts. Bootstrap
installs the selected bundled helper and shell integration when required. Local
artifact validation and remote ownership, permission, content and symlink checks
remain mandatory.

The session launcher passes generation-bound integration data through the remote
command and session-owned files. It does not require server `AcceptEnv` changes,
`SendEnv` channel propagation, or edits to user shell startup files. Supported Bash
and Zsh integration preserves native startup/login behavior. If integration cannot
activate within its deadline, the launcher falls back to a usable shell.

Warm startup skips the standalone shell-integration installer only after the probe
verifies compatible helper and integration artifacts. Missing, stale, damaged or
unsafe artifacts take the repair or usable-shell fallback path. Reusing installed
files never restores a live helper session, control socket or directory report.
Shell-integration installation is best-effort; its failure does not by itself stop
helper transports from starting.

Probe, upload, installation, primary stdio, filesystem stdio and cleanup remain
separate process roles over the owned connection. Background processes allocate no
interactive TTY, receive no stored password or passphrase and never open hidden
prompts. They preserve the immutable launch snapshot and generation authorization.

## Remote capability session

The capability session binds pane, launch identity, connection generation, helper
session, negotiated capabilities and trusted remote context. Its states are:

```text
not_started
evaluating
probing
bootstrapping
starting_helper
ready
unavailable
degraded
ended
```

`evaluating` resolves the saved-profile contract; it no longer evaluates native
manual SSH configuration or launches an evaluation process. Capability `ready`
means the helper handshake passed. It does not mean directory tracking is active.

Reconnect, helper replacement and pane closure invalidate old session results,
remote tool registrations and directory reports. Separate same-account panes retain
independent ownership. A helper-only retry rotates the capability generation while
reusing its still-live terminal process and owned connection. ADR 33 defines the
remote tool bridge over helper stdio.

## Trusted remote context and startup presentation

Trusted remote cwd comes from authenticated integration bound to the pane, process
and capability generations, helper session and channel. Arbitrary remote OSC 7 never
becomes trusted cwd or a local filesystem path. Remote tmux/Neovim context layers
above this shell fallback through ADR 33.

The bottom status row projects observed progress: connecting, environment checks,
installation when needed, remote services, then directory activation. It provides
elapsed time and details. Visible Ready requires an accepted authenticated cwd
report, not merely a running process or ready helper.

A 30-second directory-activation deadline after helper readiness produces an explicit
inactive state. A later valid report can recover to Ready. Clearing accepted cwd
removes Ready. Stopped/failure states provide recovery where applicable. Reconnect
opens a fresh profile connection and leaves the original terminal available.

## Restore and remote reads

Restore starts fresh processes from the persisted profile identity and non-secret
launch snapshot. It does not restore a master, helper session, process, scrollback
or trusted live cwd. Persisted remote cwd may supply the new shell's starting
directory; only a fresh authenticated report establishes current cwd. Invalid SSH
payloads, including obsolete manual payloads, use invalid-context recovery instead
of being converted into new profiles.

Restore does not replace the saved snapshot with a current profile lookup, so a later
profile edit or deletion does not itself reject restoration. Fresh Connect/Reconnect
reads the current profile and takes a new snapshot; missing or invalid current
profiles make that action unavailable.

Remote filesystem operations use authenticated `ibudo-remote` RPC, with persistent
filesystem transport rather than ad hoc SSH authentication per read. Requests bind
pane, connection generation, helper session and remote root; tool-originated requests
also bind tool identity/generation. Stale results are rejected. Remote paths never
enter local filesystem services. SFTP is only a possible future fallback.

## Diagnostics and privacy

Pre-helper OpenSSH failures remain unclassified by trust, network or authentication
cause. Locally proven launch/cancellation failures and typed helper/protocol failures
remain distinguishable. Terminal output stays in the terminal rather than being
parsed into diagnostic claims.

Allowlisted traces record authentication wait, profile-contract resolution, probe,
installation/reuse, transport startup, cleanup and session outcomes. Startup traces
record actual phase changes, activation timeout/recovery and stopped outcomes.
Durations are bounded; initial capability attachment and unchanged phases do not
produce duplicate startup transitions. Ended or replaced generations cannot publish
late diagnostics. Teardown is represented by the session-ended event.

These diagnostics exclude remote destinations, profile/credential identities,
control socket paths, generation identities, environment, commands, raw output and
terminal bytes. Startup and capability traces retain local pane/tab correlation.
Routine startup transitions do not create Activity entries. Reconnect uses the
production action-dispatch recorder.

## Compatibility and deferrals

- Saved-profile identity encoding and ordinary shell SSH behavior are preserved.
- Manual pane migration is not provided; there were no existing manual panes to retain.
- Live remote process restore, host-wide multiplexing, invisible authentication,
  automatic prompt submission, remote Git, ports and browser proxying remain outside
  this change.
- Abrupt remote termination can leave unreachable ingress directories. Existing
  bounded cleanup on later helper startup reclaims them; immediate remote removal
  is not guaranteed.

## Implementation and verification

- [Owned connection implementation](../../IbudoTerminalRuntime/SSH/SSHOwnedConnection.swift)
- [Session launcher](../../IbudoTerminalRuntime/SSH/SSHSessionLauncher.swift)
- [First-authentication decision and checks](../plans/2026-09-15-ssh-first-authentication.md)
- [Verified warm startup](../plans/2026-09-15-ssh-startup-latency.md)
- [Bash login compatibility](../plans/2026-09-15-ssh-bash-login.md)
- [Startup presentation](../plans/2026-09-14-ssh-startup-progress.md)
- [Failed-session recovery](../plans/2026-09-15-ssh-connection-loss.md)
- [Manual retirement and trace verification](../plans/2026-09-15-manual-ssh-retirement.md)

## Supersession: profile launch and startup events (2026-09-29)

The profile connection no longer starts with `-F /dev/null`. Its initial master
reads normal OpenSSH configuration, while explicit saved fields remain fixed in the
pane's launch snapshot and override configuration on the command line. The
interactive slave also reads normal configuration, including `SetEnv`; it reuses
the private socket, omits identity-file arguments, disables proxy and local-command
execution, and clears forwardings. Helper slaves, master checks, and close commands
keep `-F /dev/null`, the same owner-only socket, and fail-closed guards. Typed
`ProxyCommand` is now supported for the initial connection, while `ProxyJump` and
forwarding remain outside the typed editor. No Coder-specific path was added.

The 2026-09-29 observability follow-up adds Activity records for the actionable
startup reasons `activation_timeout`, `remote_services_unavailable`, and
`remote_services_degraded`. Ordinary phase transitions, authentication waiting,
and routine Files operations remain trace-only. This narrows the earlier blanket
trace-only startup statement without changing the visible readiness contract or
claiming that process liveness proves authentication. See the [completion evidence](../specs/2026-09-29-openssh-profile-compatibility-completion.md).

## Session display names (2026-10-23)

The launch snapshot also captures the profile display name for SSH panes and their
remote previews and Changes panes. Display names are presentation metadata and do
not participate in connection matching. The address remains the transport target.
Older snapshots without a name still decode; profile refresh repairs their pane
labels. Current profile names refresh visible labels without changing the captured
connection settings.
