# OpenSSH Owns Interactive SSH Protocol Behavior

Status: agreed. Updated 2026-09-16 for profile-only panes and pane-owned
authenticated connections. [ADR 32](32-ssh-pane-launch-identity-and-remote-capability-channels.md)
defines the current transport, bootstrap and generation-ownership contract.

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
- Profiles constrain OpenSSH through supported typed configuration. Successful
  `ssh -O check` readiness permits slave processes to use the pane-owned master; it
  does not expose the authentication method, prompt or trust decision.
- The master authenticates once through the visible PTY. Helpers wait for that
  connection instead of independently authenticating or replaying stored credentials.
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

`running` means that the local terminal session process is running. With pane-owned
connections, that process is the wrapper supervising the OpenSSH master and slave.
It does not mean DNS resolved, the network connected, host trust passed,
authentication succeeded or a remote shell started.

OpenSSH commonly reports distinct connection failures through the same process exit
status. Ibudo therefore preserves terminal output for the user instead of converting
it into unsupported network, trust, Keychain, credential, or authentication claims.
Locally provable failures, such as process launch failure or user cancellation, remain
distinct.

## Saved-profile panes

- All managed SSH panes retain `.profile(...)` identity and isolated typed configuration.
- Manual-picker panes and their launch identities are removed.
- A plain `ssh` command entered in a local terminal is not an Ibudo-managed SSH pane
  and remains ineligible for the credential actions in ADR 36.

## Background capabilities

Remote capability processes remain separate from the interactive slave, but share
its pane-owned authenticated master as defined in ADR 32. They retain `BatchMode=yes`,
`RequestTTY=no`, `ControlMaster=no` and `ControlPersist=no`. Their `ControlPath` selects
the exact private socket for the current terminal process generation, rather than
`none`. `ProxyCommand=/usr/bin/false` prevents new network authentication if that
master is unavailable. No other pane's or application's master can be reused.

Each readiness check is bounded and cancellable. Time spent waiting for terminal
trust or authentication interaction does not consume helper setup deadlines.
Background channels receive no stored password or passphrase and open no hidden
prompt. Proxy chains and forwarding are outside the saved-profile contract.

If setup cannot reach the authenticated helper handshake, remote capabilities become
unavailable without attributing the OpenSSH failure to trust, transport, password,
passphrase, keyboard-interactive or MFA. After the handshake, typed helper, protocol
and operation failures may be classified. A helper failure does not itself terminate
the interactive shell; loss of the shared master affects both terminal and helpers.

## Progress and failure recovery

Process lifecycle remains distinct from capability and directory-tracking progress.
The status row's Ready state requires an accepted authenticated cwd report. Master
readiness alone does not establish remote shell or directory readiness. ADR 32 owns
the observed stages, directory-activation timeout and recovery behavior.

Saved SSH sessions that fail to launch or exit with status 255 retain terminal output
and recovery controls. Exit 255 is not decoded into an authentication or network
cause; a remote command can also return that status. The Ghostty integration keeps
failure output visible without adding an automatic Enter-to-close prompt. Reconnect
opens a fresh profile connection while the failed terminal stays available. Ordinary
logout and other exits follow the terminal close policy.

## Consequences

- Ibudo preserves native OpenSSH compatibility and security-update ownership.
- Terminal interaction remains truthful even when Ibudo cannot classify its stage.
- Custom host-trust UI, prompt detection and authentication-method projection are excluded.
- Master readiness and authenticated helper/cwd evidence can drive progress without
  claiming protocol events that OpenSSH does not expose.
- SwiftUI can provide useful profile-aware actions without pretending to own SSH.
- Background capabilities degrade generically before helper handshake and precisely
  only after Ibudo's typed helper protocol begins.
- Reconsidering this boundary requires a new decision to own or integrate a protocol
  API with reliable trust, authentication, and channel events.

## Supersedes

- ADR 30's askpass helper, broker, and authentication-mode observation decisions
- ADR 31's native trust UI, prompt recognition, and detailed connection lifecycle
- ADR 32's stored-secret broker capabilities for background channels

## Follow-up evidence

- [Pane-owned authentication](../plans/2026-09-15-ssh-first-authentication.md)
- [Failure retention and recovery](../plans/2026-09-15-ssh-connection-loss.md)
- [Profile-only managed SSH](../plans/2026-09-15-manual-ssh-retirement.md)

## References

- <https://man.openbsd.org/ssh>
- <https://man.openbsd.org/ssh_config>
- <https://man.openbsd.org/sshd_config>

## Supersession: profile configuration (2026-09-29)

The phrase "isolated typed configuration" and the statement that proxies are
outside the saved-profile contract are outdated. Saved profile identity and
OpenSSH ownership of trust and authentication remain. The initial master now
reads normal OpenSSH configuration with explicit profile fields as command-line
overrides. Typed `ProxyCommand` is supported. The interactive slave reads normal
configuration through the private master socket; background helpers remain
isolated with `-F /dev/null` and fail closed if that master disappears. See
[ADR 29](29-ssh-profile-storage-and-import.md#supersession-normal-openssh-configuration-on-connect-2026-09-29)
and the [completion evidence](../specs/2026-09-29-openssh-profile-compatibility-completion.md).
