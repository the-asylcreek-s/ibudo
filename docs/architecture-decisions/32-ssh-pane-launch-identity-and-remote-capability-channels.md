# SSH Pane Launch Identity And Remote Capability Channels

> **Manual identity retired:** [Manual SSH retirement](../plans/2026-09-15-manual-ssh-retirement.md) removes the manual variant and legacy host-intent decoding. Saved profile identity encoding is unchanged. Saved profiles now use pane-owned authentication shared by their terminal and helper connections.

> **Partially superseded:** ADR 34 supersedes this ADR's stored-secret broker, typed
> pre-handshake failure classification, observable trust-change triggers, and
> unconditional cross-hop ControlMaster isolation. Pane launch identity, destination
> process isolation, helper sessions, and generation ownership remain current. The
> current boundary leaves pre-helper OpenSSH failures unclassified and treats manual
> proxy chains as unsupported. This document is retained to show the original
> background-authentication design.

Status: agreed, with background authentication and observation decisions superseded
by ADR 34.

## Decision

- Every Ibudo-created SSH pane is eligible for remote capabilities, whether created
  from a saved profile or the existing manual SSH picker.
- A plain `ssh` command inside a local terminal remains a local terminal and is not
  upgraded automatically.
- SSH panes persist a typed launch identity distinguishing manual and profile-backed
  connection semantics.
- Remote probe, upload, helper, and file-read channels are separate OpenSSH processes.
  They never reuse the interactive PTY transport or assume its authentication state.
- Every background channel preserves the pane destination semantics, verifies trust,
  authenticates, and binds results to the current pane and connection generation.
- Helper failure degrades remote capabilities without invalidating the terminal.

## Pane Launch Identity

```text
SSHPaneLaunchIdentity
  manual(SSHHostIntent)
  profile(profileID, profileRevision, immutableLaunchSnapshot)
```

Manual identity:

- Preserves host, user, port, and options entered through Ibudo's picker.
- Uses native OpenSSH config semantics for aliases and user-authored config.
- Remains eligible for remote capabilities when a background channel can authenticate
  without an invisible prompt.

Profile identity:

- Retains immutable profile UUID provenance.
- Captures a complete non-secret launch snapshot when the pane is created.
- Uses `-F /dev/null` and the exact typed options in that snapshot.
- Does not silently adopt later profile edits while the pane is running.

The persisted launch identity never contains passwords, passphrases, credential UUIDs,
broker capabilities, process IDs, helper handles, or live trust/authentication state.

## Restore

- Restore recreates an SSH pane as a fresh connection candidate.
- Manual panes restore from saved intent using native OpenSSH semantics.
- Profile panes retain profile UUID provenance and their non-secret launch snapshot.
- A missing or revised profile produces a recoverable state instead of silently
  replacing the saved snapshot.
- Credentials are resolved afresh through profile and Keychain boundaries.
- Trust is evaluated again through system OpenSSH and the current trust store.
- Broker capabilities and helper sessions are never restored.

## Background Channel Isolation

Distinct background processes include:

- Platform and helper probes
- Helper upload, install, and update
- Long-lived helper stdio
- Cleanup
- Any explicitly retained SFTP fallback

Each channel:

- Uses one immutable resolved launch snapshot.
- Preserves manual native-config or profile isolated-config semantics.
- Allocates no hidden interactive TTY.
- Never opens an invisible password, passphrase, MFA, or host-key prompt.
- Does not reuse `ControlMaster`, `ControlPersist`, or `ControlPath` authentication.
- Independently verifies trust before a credential can be released.
- Uses a new process-bound, purpose-bound, one-use credential capability when stored
  password or passphrase assistance is supported.
- Cannot reuse or transfer the terminal's broker capability.
- Is cancelled when its pane, connection generation, launch identity, or trust state
  is replaced.

Agent/default authentication may use an explicitly allowed local agent. Agent
forwarding and accidental inherited agent policy remain excluded.

Keyboard-interactive and MFA cannot run through invisible background channels. When a
channel cannot authenticate, remote capabilities show an explicit unsupported or
unavailable state while the terminal remains usable.

## Remote Capability Session

```text
RemoteCapabilitySession
  sessionID
  paneContentID
  connectionGeneration
  launchIdentity
  helperVersion
  capabilitySet
  trustedRemoteContext
  state
```

The session belongs to one pane connection generation. Reconnect creates a new
generation and invalidates previous helper, cwd, and file-read results.

Manual and profile panes expose the same states:

```text
not_started
probing
bootstrapping
ready
degraded
unsupported_authentication
failed
ended
```

The capability layer never rewrites a manual pane into a profile or a profile pane
into native-config semantics.

## Trusted Remote Context

- Trusted remote cwd comes from authenticated remote integration, never arbitrary
  OSC 7 from a remote shell.
- Remote cwd projection consumes typed capability output and remains separate from
  helper transport ownership.
- Panels and captured remote file panes bind to helper session and connection
  generation, not only host text or focus.

## Remote File Reads

- Remote filesystem operations use authenticated `ibudo-remote` RPC from ADR 7.
- SFTP may describe a future fallback, but it is not canonical while helper RPC owns
  `fs.list`, `fs.stat`, and `fs.read`.
- Requests bind pane, connection generation, helper session, and remote root.
- Reconnect, profile mutation, trust change, helper replacement, and pane closure
  invalidate pending results.
- Remote paths never enter local filesystem services.

## Diagnostics And Privacy

- Failures distinguish unsupported authentication, trust, credential, transport,
  helper bootstrap, protocol, and remote read categories.
- Diagnostics exclude host, user, address, alias, profile and credential IDs, launch
  options, paths, helper output, config values, prompts, and terminal bytes.
- Allowlisted metadata is limited to operation, result, state transition, bounded
  counts, duration, and diagnostic code.
- Bounded stderr retained for failure analysis passes existing redaction before
  persistence and never contains credential material.

## Compatibility

- Existing manual picker and `ssh.new_pane` remain valid creation paths.
- Existing SSH pane focus, close, exit, rendering, and no-local-cwd behavior remain.
- Existing saved SSH payloads decode as manual launch identities by default.
- Profile actions route through the same workspace, pane, runtime, and restore seams.

## Explicit Deferrals

- Automatic upgrade of plain `ssh` in local terminals
- Shared interactive/background OpenSSH transport
- ControlMaster reuse
- Invisible keyboard-interactive or MFA
- Agent forwarding
- Remote Git, ports, and browser proxying
- Live helper or remote process restore

References:

- <https://man.openbsd.org/ssh>
- <https://man.openbsd.org/ssh_config>
