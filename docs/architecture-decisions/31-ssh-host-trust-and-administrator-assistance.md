# SSH Host Trust And Administrator Assistance

> **Superseded:** ADR 34 replaces the host-trust and lifecycle-observation boundary,
> and ADR 36 replaces administrator-prompt recognition with an explicit
> profile-scoped insertion action. This document is retained to show the original
> trust and administrator-assistance design.

Status: superseded by ADRs 34 and 36.

## Decision

- System OpenSSH `known_hosts` remains the initial canonical host-trust store.
- Ibudo owns visible trust and connection lifecycle for structured profile launches.
- Unknown keys require an explicit decision showing destination and SHA-256 fingerprint.
- Changed or revoked keys hard-stop assisted connection.
- Host-key confirmation is separate from credential askpass.
- Ibudo may recognize likely remote administrator-password prompts and offer an action.
- Recognition is advisory and never proves the remote process is `sudo`.
- Delivery requires explicit user choice and macOS user presence.
- Ibudo never automatically submits an administrator credential.

## Connection Lifecycle

```text
idle
resolving
connecting
awaiting_host_trust
authenticating
awaiting_interactive_challenge
connected
failed
cancelled
disconnected
```

Invalid profile, network failure, trust failure, Keychain failure, credential
rejection, broker failure, interactive challenge, cancellation, local exit, and
remote disconnect remain distinct. The pane owns the connection; the panel projects
status without becoming another runtime.

## Unknown Host Keys

Ibudo shows profile name, destination, port, key algorithm, SHA-256 fingerprint, and:

- **Connect Once**
- **Trust and Connect**
- **Cancel**

Connect Once does not mutate trust storage. Trust and Connect delegates persistence
to system OpenSSH `known_hosts` behavior. The credential broker remains disarmed until
trust succeeds.

Separate remote capability processes verify the same destination through canonical
system trust storage. Interactive approval does not donate transport or authentication
state, and background channels never surface an invisible second trust prompt. An
unknown or changed key leaves capabilities unavailable until trust is resolved through
an explicit visible connection flow.

## Changed And Revoked Keys

- Stop before credential release.
- Show bounded destination and fingerprint information.
- Offer no one-click bypass.
- Route remediation to explicit known-host inspection or external OpenSSH workflow.
- Never silently delete or replace a known-host entry.

A known-host management surface requires a later task.

## Administrator Prompt Recognition

Ibudo may inspect a bounded live SSH-pane output stream to recognize a likely remote
administrator-password prompt.

- Detection belongs to one live pane and one short-lived candidate.
- Fragmented writes and terminal control sequences are handled without recording output.
- Standard and configured patterns may be recognized; localization is best effort.
- Detection emits a typed possible-prompt signal, not raw terminal output.
- Prompt text and surrounding bytes are never persisted or logged.
- A candidate expires on timeout, disconnect, pane exit, relevant focus/context
  change, or terminal progress beyond its validity window.

Any remote program can print a sudo-like prompt. UI language states that Ibudo found a
possible administrator-password prompt, not that it verified `sudo`.

## Administrator Credential Offer

**Supply Administrator Password** requires:

1. Explicit action selection.
2. Visible destination, profile, and account summary.
3. macOS user-presence authorization.
4. Revalidation of the same pane, connection, and prompt candidate.
5. Direct delivery without general pasteboard use.

The action never fires automatically, selects a credential from prompt text, reuses a
login secret without an explicit link, or sends to a replacement pane. It fails closed
on cancellation, timeout, disconnect, pane exit, focus mismatch, Keychain denial, or
delivery failure.

Automatic newline submission is excluded until separate evidence proves it safe. The
initial design may insert the secret and leave submission to the user.

## Runtime Observation Boundary

Administrator assistance requires a bounded observation seam, not transcript access.
It must:

- Observe only minimum live bytes needed for recognition
- Avoid retaining scrollback or creating another transcript
- Belong to SSH pane and connection lifecycle
- Expose typed candidate events rather than raw output to UI/actions
- Stop immediately when pane or connection ends
- Be independently disableable if correctness or privacy regresses

The administrator task begins as a spike because this seam and false-positive behavior
need runtime proof before implementation is accepted.

## Diagnostics And Verification

Diagnostics allowlist outcome, algorithm category, duration, and code. They exclude
host, address, username, profile and credential IDs, fingerprints, known-host lines,
prompt text, terminal bytes, and secrets.

Verification includes:

- Unknown-key connect-once, trust, and cancel
- Changed and revoked key hard stops
- No credential release before trust
- Known-host persistence and non-mutation failures
- Standard, custom, localized, fragmented, ANSI-decorated, false-positive, and
  malicious lookalike prompt cases
- No automatic administrator delivery
- User-presence cancellation and denial
- Focus, pane, process, output-progress, disconnect, and timeout invalidation
- Direct delivery to exactly one pane with no pasteboard mutation
- No prompt, terminal, destination, identity, or secret in persistent diagnostics
- User-owned verification of wording, timing, affordance, and perceived safety

## Explicit Deferrals

- Automatic administrator credential submission
- Cryptographic prompt-authenticity claims
- Remote shell wrapping, command interception, or remote `sudo -A` helper
- Known-host management UI and automated rotation
- Trust sync across devices
- Administrator delivery to plain local terminals

References:

- <https://man.openbsd.org/ssh>
- <https://man.openbsd.org/ssh_config>
- <https://github.com/openssh/openssh-portable/blob/master/readpass.c>
