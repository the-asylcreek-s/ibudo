# SSH Credentials And Assisted Authentication

> **Superseded:** ADR 34 replaces the OpenSSH authentication-observation boundary,
> ADR 35 replaces credential storage and retrieval policy, and ADR 36 replaces the
> askpass broker with explicit profile-scoped insertion actions. This document is
> retained to show the intended assisted-authentication architecture before its
> assumptions were tested against system OpenSSH.

Status: superseded by ADRs 34, 35, and 36.

## Decision

- macOS Keychain owns SSH passwords, key passphrases, and administrator secrets.
- Credentials are reusable entities identified by immutable UUIDs.
- SQLite stores credential metadata and references, never secret values.
- Password assistance uses system OpenSSH with an Ibudo-owned askpass broker.
- Only the main app reads Keychain secrets.
- A minimal signed askpass helper has no Keychain access and receives one secret
  through authenticated, one-use, expiring IPC bound to one SSH process.
- The selected launch mode determines credential purpose. Prompt text never decides
  which secret to release.
- Keyboard-interactive and MFA remain interactive initially.
- Structured profiles use `-F /dev/null` plus complete typed options.

## Credential Model

```text
SSHCredentialReference
  id: SSHCredentialID
  purpose
  displayLabel
  protectionPolicy
  createdAt
  updatedAt
```

`SSHCredentialID` is a typed UUID-backed value. Profiles store only
`SSHProfileCredentialLink(credentialID: SSHCredentialID)` values; they do not embed
this credential metadata record.

Credential purposes are login password, private-key passphrase, and remote
administrator password. One item may be shared by profiles. Reusing a login secret
for administrator assistance requires an explicit link.

Keychain identity uses:

- Generic-password class
- Versioned service namespace separated by purpose
- Credential UUID as account identity
- App-private access group
- Data-protection Keychain
- Synchronization disabled
- Local-device-only accessibility while the Mac is unlocked

Host, alias, user, path, and display label never form credential identity.

## Retrieval Policy

- **Connect** authorizes one login-password or key-passphrase retrieval.
- A profile may optionally require user presence for every connection.
- Administrator credentials require user presence every time.
- Cancellation is not credential corruption.
- Locked, denied, missing, unavailable, and entitlement errors remain distinct.
- Rejected secrets are not deleted or overwritten automatically.
- Manual retry starts a fresh interactive SSH process without forced assistance.

## Authentication Modes

| Mode | Behavior |
| --- | --- |
| Password | Password-only launch and one stored-password response |
| Identity file | Public-key-only launch and optional passphrase for one exact key |
| Agent/default | Ibudo supplies no stored secret |
| Interactive | OpenSSH owns every terminal prompt |

Password mode disables public-key and keyboard-interactive authentication and permits
one password prompt. Identity-file mode disables password and keyboard-interactive
authentication, constrains key selection, and permits one passphrase response. Agent
participation is an explicit profile policy rather than inherited accident.

Interactive mode owns keyboard-interactive, MFA, unmodeled key selection, and any flow
whose purpose cannot be proven from launch state.

## Isolated OpenSSH Launch

- Use `-F /dev/null` so user config cannot silently change a DB profile.
- Supply supported options through structured argv without shell interpolation.
- Disable `ControlMaster`, `ControlPersist`, and inherited control paths for assisted launches.
- Do not use `BatchMode=yes` for interactive assisted connections.
- Sanitize inherited askpass, broker, and connection-specific environment variables.
- Never put secrets in argv, environment values, filenames, or process titles.
- Capability-check system SSH and forced askpass before enabling assistance.

Manual SSH input continues to use the existing SSH-pane boundary. Isolation applies to
structured Ibudo profiles.

## Background Capability Authentication

Remote capability probes, uploads, helpers, and file-read channels are separate SSH
processes. They never inherit an authenticated terminal transport or transfer its
one-use credential capability.

- Each process receives a new capability bound to process, channel purpose, pane,
  connection generation, credential purpose, and expiry.
- Profile channels preserve `-F /dev/null` and the owning pane's immutable snapshot.
- Manual-picker channels preserve native OpenSSH config semantics.
- Every channel verifies trust independently before credential release.
- Hidden prompts and TTY allocation are forbidden.
- Keyboard-interactive and MFA produce an unsupported capability state.
- Failure degrades remote features without invalidating the terminal.

## Askpass Broker

1. The user connects an assisted profile.
2. Ibudo creates a capability bound to profile, purpose, pane, SSH process, and expiry.
3. OpenSSH invokes the signed helper using controlled askpass environment.
4. The helper authenticates its app/broker peer and presents the capability.
5. The app retrieves the exact Keychain item.
6. The helper writes the secret only to stdout consumed by OpenSSH.
7. The capability expires on use, cancellation, timeout, or process exit.

The helper has no Keychain entitlement, authenticates the exact peer signing
requirement, and rejects replay, wrong process, wrong purpose, wrong session,
concurrent reuse, malformed messages, and expiry. It does not trust path, PID, UID,
parent PID, bundle location, or a bearer token alone.

`SSH_ASKPASS_PROMPT=confirm` belongs to host trust and never receives a credential.

## Keychain Lifecycle

- Create does not overwrite duplicate identity.
- Update targets one exact credential and preserves sharing.
- Rotation never deletes the old item before the new reference commits.
- Profile deletion offers secret deletion only when no profile still references it.
- Orphan cleanup is explicit and reveals no secret values.
- Restored profiles may reference missing local-device-only items and then request re-entry.
- Database loss never causes heuristic reassociation of surviving Keychain items.
- Secret export or sync requires a separate encrypted design.

## Memory, UI, And Diagnostics

- Secure fields are transient controls, not storage.
- Plaintext scope and lifetime are minimized without claiming guaranteed Swift zeroization.
- Secrets never enter pasteboard, SQLite, exports, logs, traces, Activity Events,
  crash annotations, restoration, previews, accessibility labels, or debug output.
- Diagnostic construction uses metadata allowlists; existing redaction is a second layer.

## Verification

- Real signed-host Keychain integration, item-attribute, and non-sync evidence
- Locked, denied, cancelled, missing, duplicate, rotation, sharing, and orphan tests
- Helper signing, hardened-runtime, sandbox, and minimal-entitlement verification
- Peer-authentication, replay, expiry, concurrency, crash, cancellation, and binding tests
- Password, passphrase, agent/default, and interactive-mode tests
- Proof that keyboard-interactive and MFA receive no stored secret
- Sentinel scans across SQLite, argv, environment, process listings, logs, traces,
  crash artifacts, temporary files, and pasteboard
- Runtime proof against installed system OpenSSH

## Explicit Deferrals

- Keyboard-interactive or MFA autofill
- Credential sync/export and private-key content storage
- Agent management, 1Password, PKCS#11, FIDO2, certificates, and hardware keys
- ControlMaster reuse for assisted connections
- Administrator delivery, which has a separate boundary

ADR 32 owns background channel lifecycle, launch identity, and capability-session
binding. This ADR owns credential retrieval and broker security reused by those
channels.

References:

- <https://github.com/openssh/openssh-portable/blob/master/readpass.c>
- <https://github.com/openssh/openssh-portable/blob/master/sshconnect2.c>
- <https://man.openbsd.org/ssh>
- <https://developer.apple.com/documentation/security/keychain-services>
- <https://developer.apple.com/documentation/xpc>

## Supersession: profile configuration (2026-09-29)

This ADR already records the later authentication and credential decisions above.
Its further claim that structured profiles use `-F /dev/null` is also superseded.
The initial authenticated master now reads normal OpenSSH configuration, with
explicit typed profile fields passed as command-line overrides. Unset fields inherit
OpenSSH values. Background helpers still use `-F /dev/null` and the pane's private
master socket; they cannot start a separate authentication. See [ADR 29](29-ssh-profile-storage-and-import.md#supersession-normal-openssh-configuration-on-connect-2026-09-29)
and the [completion evidence](../specs/2026-09-29-openssh-profile-compatibility-completion.md).
