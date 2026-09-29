# Ibudo SSH Profile Liveness Design

Date: 2026-07-23

Status: Approved

## Decision

Every `.profile` SSH pane adds these OpenSSH client options:

```text
ServerAliveInterval=15
ServerAliveCountMax=5
```

OpenSSH sends an encrypted liveness request after fifteen seconds without
receiving server data. Five unanswered requests cause OpenSSH to terminate the
session after approximately seventy-five seconds.

This gives profile panes two related behaviors:

- healthy idle connections receive periodic protocol traffic that can keep an
  otherwise-idle path active; and
- an unresponsive connection terminates without waiting for terminal input.

Ibudo continues to observe the owned OpenSSH child through the existing
`waitpid` lifecycle. When OpenSSH terminates, the existing terminal-exit policy
closes or replaces the pane.

## Scope

Included:

- add both options to the isolated `.profile` invocation built by
  `SSHArgvBuilder`;
- preserve the existing `/usr/bin/ssh` process, PTY, lifecycle generation,
  process-exit routing, and pane-exit policy;
- verify the exact profile argv and prove `.manual` argv remains unchanged.

Excluded:

- `.manual` SSH panes;
- automatic reconnect or retry;
- persistent remote shells, ControlMaster, ControlPersist, tmux, or a remote
  daemon;
- Swift-side heartbeat timers, terminal output parsing, or network-state
  classification;
- profile settings or UI for changing the interval or count.

## Existing Boundaries

Profile panes continue to use `-F /dev/null` and their immutable typed launch
snapshot. The liveness options are Ibudo-owned profile defaults rather than
stored profile fields.

The SSH process state remains local evidence only. `running` means the OpenSSH
child has not exited; it does not claim that the network, authentication, or
remote shell is healthy.

An SSH-side failure remains an ordinary OpenSSH process exit. Ibudo does not
interpret status `255` or terminal text as a typed network-disconnect result.

## Alternatives Considered

| Approach | Result | Reason |
| --- | --- | --- |
| OpenSSH `ServerAliveInterval` and `ServerAliveCountMax` on profile panes | Selected | Uses the existing transport and process lifecycle with the smallest behavior change. |
| Swift heartbeat or network polling | Rejected | Duplicates OpenSSH transport behavior without a protocol peer or better evidence. |
| Automatic reconnect and remote session persistence | Deferred | Creates a new shell or requires a separate persistence architecture and should be justified only after liveness behavior is tested. |

## Verification

- Profile argv contains `ServerAliveInterval=15` and
  `ServerAliveCountMax=5`.
- The options appear before the destination and are processed as OpenSSH
  command-line configuration.
- Manual argv remains byte-for-byte unchanged.
- Existing profile invocation, lifecycle, and runtime integration tests remain
  green.
- A live acceptance check should confirm that an unresponsive profile session
  exits without keyboard input within the expected bounded window.

## Supersession: configuration boundary (2026-09-29)

The keepalive values above remain in use. The claim that profile panes continue
to start with `-F /dev/null` is historical: the initial master and interactive
session now read normal OpenSSH configuration. Helper, check, and close processes
retain `-F /dev/null` with the pane's private control socket. See the
[completion evidence](2026-09-29-openssh-profile-compatibility-completion.md).
