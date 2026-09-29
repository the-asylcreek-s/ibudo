# SSH Profile Storage And Import

> **Launch entrypoints updated:** [Manual SSH retirement](../plans/2026-09-15-manual-ssh-retirement.md) makes saved profiles the sole managed-SSH launch path. Native configuration remains an import source and can be used by ordinary shell SSH commands.

> **Partially superseded:** ADR 34 supersedes this ADR's connection-state projection,
> and ADR 35 supersedes its credential-link shape. Profile links now assign a purpose
> to a credential UUID, and UI state cannot claim remote connection or authentication
> milestones from process liveness. The remaining profile, import, and launch-snapshot
> decisions stay current. This document is retained to show the original intended
> architecture.

Status: agreed, with connection-state and credential-link ownership superseded by
ADRs 34 and 35.

## Decision

- SQLite is canonical for complete Ibudo-owned SSH profiles.
- Every profile has an immutable UUID. Names, addresses, usernames, and imported
  aliases are not identity and may repeat.
- Authentication secrets never live in SQLite. Profiles hold typed references to
  credentials owned by the Keychain boundary.
- `~/.ssh/config` and included files remain user-owned import sources.
- Import is explicit, previewed, transactional, and never mutates source files.
- Export and continuous OpenSSH-config synchronization are separate future decisions.
- Structured profiles launch system OpenSSH with isolated typed configuration. They
  are not overlays on `~/.ssh/config`.

This replaces the earlier assumption that `.ssh/config` should be the live store for
the SSH sidebar. Native OpenSSH configuration remains available independently.

## Profile Model

```text
SSHProfile
  id
  profileRevision
  displayName
  address
  username
  port
  authenticationMode
  identityFileReferences
  supportedOptions
  credentialLinks
  tags
  isFavorite
  sourceProvenance
  createdAt
  updatedAt
  lastSuccessfulConnectionAt
```

Rules:

- `id` is an app-generated UUID.
- `profileRevision` starts at `1` and increments atomically on every successful
  user-authored profile edit. Recency updates do not change it. Import only inserts
  revision `1`; editing belongs to `ssh.07`.
- Display names and destination fields may repeat.
- Source provenance records an external import; it does not control connection identity.
- Tags are flat. Nested groups and inherited settings are deferred.
- Recency records only successful connections.
- Identity files are retained as ordered path references; import never copies key
  contents. No reference maps to agent/default authentication, one maps to
  identity-file authentication, and multiple map to interactive authentication.
- Profile credential links contain only typed credential UUIDs. Credential metadata
  remains in ADR 30's credential record and secret values remain in Keychain.
- Profiles work locally without an Ibudo account or hosted service.

## Typed SSH Options

Profiles do not persist arbitrary raw OpenSSH directives. The initial allowlist is:

- `HostName`
- `User`
- `Port`
- `IdentityFile`
- `IdentitiesOnly`
- `AddKeysToAgent`
- `SetEnv`
- `PermitLocalCommand`
- `LocalCommand`

`PermitLocalCommand` and `LocalCommand` are an explicit high-risk pair because they
execute a local process. The editor exposes that behavior and never enables it
implicitly.

`ProxyJump`, `ProxyCommand`, forwarding, agent forwarding, certificates, security
keys, and startup commands require later typed capabilities. They are not retained as
opaque strings to make import appear broader than the runtime contract.

## OpenSSH Config Import

`ssh.06` owns the app-global **Import from SSH Config** action and its chooser and
preview presentation. The future SSH panel in `ssh.07` invokes that same action; it
does not own or duplicate the import flow.

Import:

1. Validates the root config and included sources are regular files, then reads
   them incrementally off the UI thread with cancellation checks and hard byte
   bounds before parsing.
2. Parses without executing config-provided commands.
3. Classifies candidates as accepted, warned, or rejected.
4. Presents a preview before persistence.
5. Applies selected accepted and warned profiles in one SQLite transaction.
6. Leaves source files byte-for-byte unchanged.

One complete `Host` block is the import unit. A block is accepted only when:

- Its selector contains exactly one positive literal host token.
- It contains no wildcard, negated, conditional, or multiple-host selector.
- Every directive is in the current typed allowlist.
- Every value passes Ibudo validation.
- Its source provenance is unambiguous.
- It does not depend on an unsupported `Match` or conditional `Include` context.

One unsupported or conflicting directive rejects the entire block. Ibudo never
partially imports a block or silently strips directives.

`Include` may locate candidate files using bounded recursion, cycle detection,
deterministic glob ordering, and explicit missing, unreadable, or non-regular-file
states. Root and included sources may live outside `~/.ssh`, but directories,
FIFOs, sockets, and device nodes are rejected before reading. Reads are incremental,
cancellation-aware, and byte-bounded before parsing. Global defaults are not
converted into profiles. OpenSSH first-value, additive, canonicalization, and
conditional semantics are not flattened into a claim of equivalent Ibudo behavior.

## Provenance And Re-Import

Accepted imports record bounded informational provenance:

- Declaring `Host` block identity: canonical source file identity, literal `Host`
  selector, and its source line range. This is the candidate's canonical source
  identity and preview location even when supported directives come from includes.
- Bounded ordered contributing source spans for the declaring file and any included
  files that supply the candidate's directives. These spans are informational and
  preserve evaluation order; they do not create additional candidate identities.
- Source kind and importer version

Re-import behavior:

- Every selected candidate creates a new profile with a fresh UUID.
- Re-import never updates, confirms, deletes, deduplicates, or reconciles an existing profile.
- Repeated imports intentionally preserve duplicate profiles, including profiles with the same
  destination fields or provenance.
- Provenance explains where a profile came from; it is not identity or a uniqueness key.
- A removed or edited source block never changes an existing Ibudo profile automatically.
- Cancellation or failure leaves SQLite unchanged.

## Sidebar Ownership

The app-global SSH sidebar renders the SQLite-backed profile projection. It supports:

- Search by display name, address, username, imported alias, and tag
- Favorites, tags, credential-state, and connection-state filters
- Favorites and recent successful connections
- Create, edit, duplicate, delete, import and connect actions
- Loading, empty, no-results, invalid-profile, missing-credential,
  Keychain-unavailable, connecting, connected, failed, and stale-import states

The panel routes through existing SSH actions, pane creation, and terminal runtime. It
does not create an alternate connection path. Opening SSH management as a pane may
reuse the same app-global model without capturing cwd or remote capability state.

Profile connections publish immutable UUID provenance and a complete non-secret
launch snapshot to the SSH pane boundary. Later remote capability tasks consume that
snapshot without silently adopting profile edits. Saved profiles are the sole managed
SSH launch path; manual picker panes and manual launch identities are removed.

## Persistence And Privacy

- SQLite may contain complete non-secret profiles and credential UUID references.
- Passwords, passphrases, key contents, and administrator secrets never enter SQLite.
- Profile metadata remains sensitive infrastructure data.
- Names, aliases, addresses, usernames, paths, tags, source locations, and credential
  references are excluded from logs, traces, and Activity Events.
- Diagnostics allowlist only operation type, result, bounded counts, duration, and code.
- Backups and exports exclude secrets by default.

## Failure And Recovery

- Missing SSH config is an empty import source, not an app failure.
- Unreadable includes and rejected blocks produce partial preview without mutation.
- Database failure rolls back the complete import.
- Invalid profiles remain visible with bounded recovery guidance and cannot connect.
- Profile deletion never silently deletes a credential.
- Imported profiles remain usable when the source disappears because SQLite is canonical.

## Explicit Deferrals

- Nested groups and inherited settings
- Continuous `.ssh/config` reconciliation and export
- Cloud or team sync
- Jump hosts, proxies, forwarding, and agent management
- Startup snippets and remote commands
- Known-host management UI
- SFTP and remote Files behavior
- Connection history beyond last successful connection

[ADR 32](32-ssh-pane-launch-identity-and-remote-capability-channels.md) defines how
immutable profile launch identity feeds pane-owned authentication and remote capability
channels without changing profile-storage ownership.

References:

- <https://support.termius.com/hc/en-us/articles/4402480134169-Termius-Security-Overview>
- <https://termius.com/vault>
- <https://man.openbsd.org/ssh_config>

## Supersession: normal OpenSSH configuration on Connect (2026-09-29)

The isolated profile launch, fixed import-only configuration, and deferred
`ProxyCommand` statements above describe the earlier design. The current saved
profile still stores explicit fields in SQLite, but OpenSSH reads normal user and
system configuration when the initial master connects. Explicit profile fields
become command-line options; unset username and port inherit configuration. A blank
port stays unset through the editor, storage, and launch snapshot. An older snapshot
with an explicit port of `22` keeps that override.

The typed editor and static importer now also support `ProxyCommand`,
`ConnectTimeout`, `StrictHostKeyChecking`, one `UserKnownHostsFile`, and `LogLevel`.
Executable local commands require the existing acknowledgement. Import remains a
nonexecuting preview of supported literal blocks and never changes source files.
There is no Load from SSH config action, runtime `ssh -G` resolver, new parser, or
Coder-specific launch path. OpenSSH evaluates matching aliases, `Include`, and
`Match` rules at connection time, including commands those rules may execute.
An imported profile retains its stored fields when the source disappears, but an
inherited setting may then disappear from a future connection.

The interactive session also reads normal OpenSSH configuration, including
`SetEnv`, through the pane's private master socket. It omits identity-file
arguments, disables proxy and local-command execution, and clears configured
forwardings. Helpers, master checks, and close commands still use `-F /dev/null`,
the owner-only socket, and fail-closed guards. The existing keepalive and `LC_CTYPE`
transport policy remains. See the [completion evidence](../specs/2026-09-29-openssh-profile-compatibility-completion.md).
