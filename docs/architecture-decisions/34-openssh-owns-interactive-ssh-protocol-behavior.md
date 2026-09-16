# OpenSSH Owns Interactive SSH Protocol Behavior

> **Manual panes retired:** [Manual SSH retirement](../plans/2026-09-15-manual-ssh-retirement.md) removes this document's manual-pane path. OpenSSH still owns interactive protocol behavior for saved-profile sessions.

Status: agreed.

## Decision

- System OpenSSH remains the interactive SSH client inside Ibudo's real PTY.
- OpenSSH owns host-key verification, authentication negotiation, interactive
  challenges, remote shell startup, and the terminal text that explains failures.
- Ibudo does not inspect terminal output to infer prompts, authentication methods,
  trust decisions, or successful remote login.
- Ibudo projects only lifecycle facts available from its own process and pane
  boundaries.
- Profile-backed SwiftUI actions may support the user's interaction with the terminal,
  but they do not change which protocol state OpenSSH owns.

This replaces the plan to reconstruct a typed SSH protocol lifecycle around an
external `/usr/bin/ssh` process. Clean protocol callbacks would require owning an SSH
protocol implementation, which Ibudo has not chosen to do.

## Host Trust

- System OpenSSH and its `known_hosts` behavior remain canonical.
- Unknown, changed, and revoked host-key messages remain in the terminal interaction
  owned by OpenSSH.
- Ibudo does not parse those messages, claim that a trust prompt is active, or present
  a parallel SwiftUI trust decision.
- Ibudo never silently edits, deletes, or replaces `known_hosts` entries.
- A future native trust surface requires a separate decision with a reliable protocol
  or preflight boundary. It is not inferred from terminal text.

## Authentication

- OpenSSH chooses among password, public key, agent, keyboard-interactive, MFA, and
  other configured authentication mechanisms.
- Ibudo does not infer the requested credential from prompt wording.
- Ibudo does not use an askpass helper or credential broker for the interactive PTY.
- Profiles may constrain OpenSSH through supported typed configuration, but Ibudo does
  not claim to observe the resulting authentication state.
- User-initiated credential insertion is defined separately by ADR 36.

## Evidence-Backed Lifecycle

Ibudo may represent only states it can prove without interpreting OpenSSH output:

```text
not_started
launching
running
exited
cancelled
launch_failed
```

`running` means that the local OpenSSH process is alive. It does not mean DNS resolved,
the network connected, host trust passed, authentication succeeded, or a remote shell
started.

OpenSSH commonly reports distinct connection failures through the same process exit
status. Ibudo therefore preserves terminal output for the user instead of converting
it into unsupported network, trust, Keychain, credential, or authentication claims.
Locally provable failures, such as process launch failure or user cancellation, remain
distinct.

## Profile And Manual Panes

- Both pane types continue to run system OpenSSH.
- Profile-backed panes retain their typed `.profile(...)` launch identity and isolated
  supported configuration.
- Manual-picker panes retain `.manual(...)` identity and native OpenSSH configuration
  semantics.
- Only profile-backed panes are eligible for the credential actions in ADR 36.
- A plain `ssh` command entered in a local terminal is not an Ibudo-managed SSH pane.

## Background Capabilities

Remote capability processes remain separate from the interactive terminal as defined
by ADR 32. The destination process uses `BatchMode=yes`, `RequestTTY=no`,
`ControlMaster=no`, and `ControlPath=none`. It receives no stored password or
passphrase and opens no hidden prompt.

Destination options do not necessarily control a `ProxyJump` or `ProxyCommand`
process. A manual configuration whose effective OpenSSH config uses either is
unsupported for remote capabilities. Supporting isolated proxy chains requires a
separate design.

If a background process cannot reach the authenticated helper handshake, the remote
capability becomes unavailable without attributing the cause to trust, transport,
password, passphrase, keyboard-interactive, or MFA. OpenSSH exposes no structured
pre-handshake cause through its process exit status. After helper handshake, Ibudo may
classify helper, protocol, and operation failures from its own typed protocol. The
interactive terminal remains usable throughout.

## Consequences

- Ibudo preserves native OpenSSH compatibility and security-update ownership.
- Terminal interaction remains truthful even when Ibudo cannot classify its stage.
- Custom host-trust UI and precise authentication lifecycle projection are excluded.
- SwiftUI can provide useful profile-aware actions without pretending to own SSH.
- Background capabilities degrade generically before helper handshake and precisely
  only after Ibudo's typed helper protocol begins.
- Reconsidering this boundary requires a new decision to own or integrate a protocol
  API with reliable trust, authentication, and channel events.

## Supersedes

- ADR 30's askpass helper, broker, and authentication-mode observation decisions
- ADR 31's native trust UI, prompt recognition, and detailed connection lifecycle
- ADR 32's stored-secret broker capabilities for background channels

## References

- <https://man.openbsd.org/ssh>
- <https://man.openbsd.org/ssh_config>
- <https://man.openbsd.org/sshd_config>
