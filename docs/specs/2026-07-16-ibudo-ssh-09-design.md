# Ibudo SSH 09 Design

Date: 2026-07-16
Task: `ssh.09: OpenSSH-Owned Trust And Evidence-Backed Lifecycle`

## Brainstorm Result

No user-facing clarification is needed before writing this specification.

The catalog, completion tracker, ADR 34, current SSH runtime, and current OpenSSH
behavior settle the boundary. `ssh.09` should not recreate the former native trust
dialog or protocol-level connection taxonomy. It should keep OpenSSH's interaction
visible in the terminal and expose only local process facts that Ibudo can prove.

The product goal is truthful SSH status. Users keep native OpenSSH compatibility and
trust behavior; Ibudo and downstream features stop treating a live local `ssh`
process as proof of a connected or authenticated remote session.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `ssh.05` through `ssh.12`.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed prerequisites.
- ADR 7, ADR 29, ADR 32, ADR 34, ADR 35, and ADR 36.
- The accepted `ssh.02` and `ssh.06` designs and completion evidence.
- `SSHTerminalPaneContext`, `SSHArgvBuilder`, `SSHProfile`, session projection, and
  direct consumers of the current `SSHConnectionState` contract.
- `SSHTerminalSessionFactory`, `GhosttyTerminalRuntimeAdapter`,
  `TerminalRuntimeRegistry`, `TerminalExitRouter`, traces, and existing SSH tests.
- Current OpenSSH manuals for host verification, known-host sources, configuration,
  and exit status.
- Current OpenSSH behavior on the development Mac and focused comparison with Zed,
  Macterm, Muxy, cmux, and t3code.

## Decision

Keep system OpenSSH as the interactive client and add a dedicated local-process
lifecycle:

```text
not_started
  -> launching
       -> running -> exited
                  -> cancelled
       -> launch_failed
       -> cancelled
```

The lifecycle is attached to one Ibudo-owned launch generation. It is derived from
launch intent, successful process execution, user-owned app cancellation, and
child-process exit. It is never derived from terminal text.

`running` means only that the local OpenSSH process successfully executed and no exit
has been observed. It does not mean DNS resolution, transport connection, host trust,
authentication, remote-shell startup, or remote readiness succeeded.

OpenSSH's effective known-host sources remain authoritative. The catalog phrase
"system `known_hosts` remains canonical" means the trust sources selected by OpenSSH,
including configured `UserKnownHostsFile`, `GlobalKnownHostsFile`,
`KnownHostsCommand`, or revocation files. Ibudo does not read, write, interpret, or
silently replace any of them.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Dedicated SSH process lifecycle over the existing PTY runtime | Selected | Matches ADR 34, preserves OpenSSH behavior, and gives downstream code truthful, testable facts. |
| Reuse generic `TerminalRuntimeState` directly | Rejected | It describes host-view and surface readiness as well as process state, lacks the required terminal outcomes, and is not a stable SSH product contract. |
| Retain `SSHConnectionState` and reinterpret `connected`/`failed` | Rejected | The names make protocol claims that the process boundary cannot prove and would preserve misleading downstream behavior. |
| Add askpass interception, output parsing, or an owned SSH protocol stack | Out of scope | These change protocol/trust ownership and require a separate architecture decision rather than an `ssh.09` implementation choice. |

## Scope

Included:

- Preserve native OpenSSH host-key, authentication, challenge, and failure interaction
  in the terminal.
- Add an SSH-specific process generation and six-state lifecycle contract.
- Distinguish successful `execve`, launch failure, user-owned app cancellation, and
  observed child exit using local evidence.
- Remove connection-success meaning from SSH pane, action-context, ports-context, and
  diagnostics contracts directly coupled to `SSHConnectionState`.
- Preserve a typed manual/profile launch identity at the SSH runtime boundary.
- Keep manual launches on native OpenSSH config and profile launches on isolated typed
  configuration.
- Surface saved SSH profiles directly in command-palette Root Search and launch the
  selected result as a profile-backed SSH pane.
- Reset every restored pane to a fresh, not-started generation.
- Record bounded, privacy-safe lifecycle evidence.
- Add automated and live acceptance evidence for the catalog criteria.

Excluded:

- A SwiftUI host-trust prompt or trust-status badge.
- `Connect Once`, `Trust and Connect`, or `Cancel` as Ibudo-owned trust decisions.
- Reading, parsing, editing, migrating, or reconciling known-host files or commands.
- Prompt detection, terminal-output classification, askpass, or automatic secret
  delivery.
- Connected, authenticating, interactive, remote-shell-ready, or detailed network and
  authentication failure states.
- The profile panel, profile editor, Keychain retrieval, or credential insertion owned
  by `ssh.07`, `ssh.08`, and `ssh.10`.
- Background remote capabilities owned by `ssh.12`.
- Automatic retry, reconnect, multiplexing, or live-process restoration.

## Completed-Task Routing

`ssh.09` routes through completed work instead of replacing it:

- `ssh.02` owns the first-class SSH pane, real PTY, process factory, terminal host,
  focus, close, exit, and fresh-restore paths.
- `ssh.06` owns stored profiles and the validated non-secret fields from which an
  immutable profile launch snapshot can be formed.
- `terminal.04` owns direct terminal input. OpenSSH prompts remain usable through that
  existing path.
- `activity-diagnostics.02` owns runtime trace envelopes, redaction, correlation, and
  persistence outside SQLite.
- ADR 34 owns OpenSSH protocol and trust interaction.
- ADR 32 owns the continuing manual/profile launch-identity distinction.

`ssh.09` owns the minimal user-facing path needed to invoke a stored profile and prove
the profile launch boundary. It unblocks `ssh.07`, `ssh.10`, and `ssh.12` with launch
identity and local process facts, without implementing their richer profile,
credential, or background-capability behavior.

## Trust And Terminal Ownership

OpenSSH owns:

- Effective SSH configuration.
- Host-key lookup, matching, confirmation, persistence, change detection, and
  configured revocation checks.
- Authentication-method selection and interactive challenges.
- Remote-shell startup and terminal text that explains errors.

Ibudo owns:

- The pane and launch generation.
- Direct argv construction and process creation.
- Terminal byte transport without semantic interpretation.
- User-owned cancellation routing and child-process observation.
- Local lifecycle projection and redacted diagnostics.

Consequences:

- Unknown, changed, and revoked key interaction stays visible in the terminal when the
  user's effective OpenSSH configuration produces it.
- Manual panes may use user configuration that changes OpenSSH prompt or enforcement
  behavior. Ibudo must not claim a stronger trust policy than that effective config.
- Revocation is enforceable only when OpenSSH has configured revocation evidence.
- OpenSSH exit code `255` remains an unclassified OpenSSH exit, not a network, trust,
  credential, or authentication diagnosis.
- Production code must not inspect terminal output even though acceptance tests may
  observe rendered terminal content to prove that OpenSSH interaction remains visible.

## Pane Launch Identity

Add a durable launch identity:

```text
SSHPaneLaunchIdentity
  manual(SSHHostIntent)
  profile(profileID, profileRevision, SSHProfileLaunchSnapshot)

SSHProfileLaunchSnapshot
  address
  username
  port
  authenticationMode
  identityFileReferences
  supportedOptions
```

The profile snapshot contains only fields that affect this pane's OpenSSH invocation.
It excludes credential links, secrets, tags, favorite state, source provenance,
timestamps, and later profile edits.

Manual launch rules:

- Existing saved SSH panes decode as `.manual(...)`.
- The invocation preserves native OpenSSH config behavior and does not add `-F`.
- Aliases and user-authored config continue to resolve inside OpenSSH.

Profile launch rules:

- The invocation begins with `-F /dev/null` and expresses only the validated typed
  snapshot as direct argv options.
- It does not consult native user SSH config for additional profile behavior.
- It does not retrieve or deliver a credential.
- The snapshot remains fixed for the pane generation even if the stored profile is
  edited or deleted.

`ssh.09` owns this identity, invocation contract, and the first non-credential
user-facing profile launch because its exit criteria require a real way to exercise
the profile configuration boundary. `ssh.10` adds credential insertion to that path.

## Command-Palette Profile Invocation

Saved SSH profiles appear directly in the existing command-palette Root Search, using
the same one-search-surface pattern as file results. There is no top-level `Connect to
SSH Profile` command and no second picker.

Each result row uses this copy contract:

```text
Title:    Connect to #{profile_display_name}
Subtitle: {username}@{host}:{port}
Type:     SSH
```

The port is always shown, including the default SSH port, so the destination is
unambiguous. The selected row's primary action is `Connect`.

Root Search matches the profile display name, username, host, port, imported alias,
and tags. Those additional fields improve discovery but do not add metadata to the
row in `ssh.09`.

Selecting a result launches a first-class SSH pane whose launch identity is
`.profile(...)`. The action resolves the current valid profile, captures its immutable
launch snapshot, and uses the isolated profile invocation described above. A deleted
or newly invalid profile does not launch from a stale result.

Profile data is refreshed independently of keystrokes and searched from a current
in-memory snapshot; Root Search must not query SQLite once per typed character.

The existing manual SSH pane picker and `.manual(...)` launch path remain unchanged.
The full profile panel, profile editing, richer filters, secondary actions, and
credential state remain owned by later tasks.

## Process Lifecycle Contract

Use an SSH-specific contract rather than `TerminalRuntimeState`:

```text
SSHProcessLifecycleSnapshot
  generation
  state
  launchFailureCode?
  exitDisposition?

SSHProcessState
  notStarted
  launching
  running
  exited
  cancelled
  launchFailed
```

The generation is an opaque runtime identity. A new accepted launch or restored launch
receives a new generation. Callbacks for an older generation cannot mutate a newer
one. The generation is not a process ID and is not persisted as live state.

State meanings:

| State | Required evidence |
| --- | --- |
| `notStarted` | A valid SSH pane/identity exists, but this generation has not begun process launch. |
| `launching` | Ibudo accepted the generation and began runtime preparation, but successful OpenSSH execution is not yet proven. Waiting for terminal-surface readiness may occur here. |
| `running` | The child crossed the close-on-exec evidence boundary successfully and no child exit has been observed. |
| `launchFailed` | Local preparation, process creation, or `execve` failed before `running`. The failure code describes only the local boundary. |
| `exited` | `waitpid` observed child termination and Ibudo had not already committed an explicit cancellation. Exit code, signal, or unknown disposition may be retained without interpreting the OpenSSH cause. |
| `cancelled` | A user-owned Ibudo cancellation, such as a confirmed pane close, was accepted before the child-exit outcome won the race. |

Transition rules:

- Only the transitions shown in the decision diagram are valid.
- A dismissed close confirmation leaves the state unchanged.
- A confirmed user close commits `cancelled`; the later `waitpid` result is supporting
  process cleanup evidence and does not replace it with `exited`.
- If child exit is observed before cancellation commits, the terminal state is
  `exited`.
- `Ctrl-C`, OpenSSH's `~.` escape, remote logout, EOF, and an OpenSSH error exit are
  `exited` because Ibudo does not interpret terminal input or output to classify them.
- App teardown, restore cleanup, and low-level pane destruction do not become
  user-cancelled merely because Ibudo terminates a child during cleanup.
- A low-level signal alone never proves cancellation.
- `launchFailed`, `exited`, and `cancelled` are terminal for one generation.
- No state claims that a connection succeeded.

## Runtime And Projection Boundaries

The process factory owns the precise spawn/exec and `waitpid` evidence. The terminal
adapter forwards lifecycle facts independently of surface state. The registry owns the
generation reducer, race ordering, trace emission, and read-only projection for
downstream consumers.

`TerminalRuntimeState` remains an internal host/surface lifecycle. In particular,
generic `.running` cannot be used as the SSH process-state source because a terminal
surface and the OpenSSH child have distinct readiness boundaries.

The current `SSHConnectionState` contract is retired. Direct consumers must move to
`SSHProcessState` and use process terminology. This includes the SSH pane context and
the remote-context placeholder currently carried by Ports. The change does not add
remote Ports behavior; it removes an unsupported shared connection claim.

The pane store may project the current process snapshot for UI/action-context use, but
live state is not durable truth. Session serialization persists launch identity and
static pane context only. Save and restore rules are:

- Do not persist a running, exited, cancelled, or failed generation as current state.
- Decode legacy `idle`, `connecting`, `connected`, `disconnected`, and `failed` values
  as fresh `notStarted`; never translate legacy `connected` to `running`.
- Restore allocates a new generation and follows `notStarted -> launching`.
- Do not restore process IDs, exit reports, terminal prompts, or trust/auth state.

The existing `SSHProfile.lastSuccessfulConnectionAt` field cannot be updated by this
task because success is not observable. `ssh.09` leaves it unchanged. Before `ssh.07`
uses profile recency, that task must define a locally factual timestamp such as last
launch attempt; it must not relabel legacy success metadata silently.

## Failure And Recovery

Local launch failure categories may distinguish only Ibudo-owned boundaries, such as:

- Invalid or unavailable launch runtime after a valid pane exists.
- Terminal host preparation failure that prevents process launch.
- `forkpty`, process setup, or `execve` failure.
- Stale generation or target replacement.

After `running`, every OpenSSH termination is `exited` unless user-owned cancellation
already won the race. The terminal retains OpenSSH's explanation. Ibudo does not map
exit status, duration, or text into DNS, network, trust, Keychain, credential,
authentication, helper, or remote-shell failure categories.

There is no automatic retry. A new attempt requires a new generation and re-runs
OpenSSH trust and authentication behavior against current effective configuration.

## Diagnostics And Privacy

Emit one ordered lifecycle record per accepted state transition. Existing event names
may remain for compatibility, but every record must carry an allowlisted
`ssh_process_state` so `started`, generic `failed`, surface readiness, and process exit
cannot be confused.

Allowed SSH-specific fields:

- `ssh_process_state`
- Local launch diagnostic code for `launchFailed`
- Exit disposition: exited, signaled, or unknown
- Numeric exit code or signal already allowed by terminal-exit diagnostics
- Bounded duration
- Pane kind and the standard trace correlation envelope

Excluded fields:

- Host, address, alias, username, profile ID, revision, or display name
- Known-host paths, entries, fingerprints, or trust decisions
- Argv, environment values, supported option values, identity-file paths, or source
  config
- Credential IDs, secrets, prompts, terminal input, or terminal output
- Process IDs or durable launch-generation identifiers

Activity Events keep the existing terminal-exit routing and locally provable failure
records. `ssh.09` must not duplicate those records merely to create a second event
taxonomy.

## Tests And Verification Evidence

### SwiftPM contract tests

- The transition reducer accepts only the defined state graph.
- Generation replacement rejects stale running, exit, and cancellation callbacks.
- Exit-versus-cancel race ordering is deterministic.
- `running` has no connected/authenticated aliases or convenience projections.
- Legacy pane/session payloads decode to a fresh `notStarted` state.
- Manual launch identity preserves native config argv.
- Profile launch identity emits `-F /dev/null` plus only the immutable typed snapshot.
- Profile snapshots exclude credentials and non-launch metadata.
- SSH profile Root Search rows use the settled title, subtitle, type, and primary-action
  copy.
- Profile matching covers display name, username, host, port, imported alias, and tags.
- Search results carry profile identity rather than a mutable launch snapshot.

### SwiftPM runtime tests

- The close-on-exec pipe distinguishes successful execution from missing or invalid
  executable launch failure.
- Successful exec produces `launching -> running`.
- `waitpid` produces `exited` with exited, signaled, and unknown dispositions.
- Confirmed user close produces `cancelled`; later child exit does not overwrite it.
- Surface failure before exec produces `launchFailed`, not an OpenSSH exit.
- SSH lifecycle traces are ordered, distinguish process from surface state, and contain
  only allowlisted fields.

### Focused integration evidence

- Fresh SSH pane and restored SSH pane each create exactly one fresh generation.
- Process exit continues through `TerminalExitRouter` without changing existing pane
  close/replacement policy.
- Action-context and any status text expose process terms only.
- A non-empty Root Search query returns matching SSH profile rows alongside the other
  root-search sources without opening a second picker.
- Selecting an SSH profile row re-resolves the profile and creates a `.profile(...)`
  SSH pane; a stale deleted or invalid profile does not launch.
- Root Search filtering does not perform a profile-store read per keystroke.
- Profile launch snapshot remains fixed after the stored profile changes.
- Session save/restore preserves launch identity but no live lifecycle claim.

### Live OpenSSH acceptance

Use a controlled local SSH endpoint with isolated OpenSSH configuration and known-host
fixtures. The app remains unaware of fixture contents.

- Empty trust data shows OpenSSH's unknown-key interaction in the terminal.
- A mismatched key shows OpenSSH's changed-key interaction.
- A configured revoked key shows OpenSSH's revoked-key refusal.
- The terminal remains readable and accepts direct keyboard input where OpenSSH allows
  it.
- OpenSSH, not Ibudo, performs any accepted trust-store write.
- The captured lifecycle proves only launching, process running, cancellation, launch
  failure, or exit; it never claims trust or authentication success.
- A manual pane with effective config that suppresses a prompt is reported truthfully
  as OpenSSH-configured behavior rather than an Ibudo trust failure.

No real credential or production known-host file is required for automated evidence.

## UI Verification Ownership

Automated verification owns lifecycle correctness, generation races, argv isolation,
restore behavior, and diagnostic privacy.

The user owns final live verification that a profile can be found and launched
directly from Root Search, unknown, changed, and revoked OpenSSH interaction remains
visible and usable in the real terminal, and no Ibudo UI says "connected",
"authenticated", or equivalent based only on process liveness.

No new trust dialog or status chrome is required for `ssh.09`.

## Exit Criteria

| Catalog criterion | Required evidence |
| --- | --- |
| Unknown, changed, and revoked interaction remains visible | Controlled live OpenSSH acceptance through the real terminal host. |
| Effective known-host sources remain authoritative and uninterpreted | No product read/write/parser path; fixture writes attributable to OpenSSH only. |
| Terminal output is not parsed for SSH state | Code review and tests show lifecycle inputs only from launch, cancel, and child-process seams. |
| Six local lifecycle states are proven | Contract, runtime, race, restore, and trace tests. |
| Running never means connected | Type/API review, downstream projection tests, and live status wording review. |
| Launch failure, cancellation, and exit remain distinct | Spawn/exec failure, confirmed-close, ordinary exit, and exit-255 evidence. |
| Manual and profile config boundaries remain distinct | Launch-identity and argv tests; direct Root Search launch proves `.profile(...)`; existing manual picker remains unchanged. |

## Risks Resolved By This Spec

- Removes the impossible promise of precise protocol lifecycle from an external
  OpenSSH process.
- Prevents generic terminal-surface readiness from masquerading as SSH connection
  state.
- Makes cancellation falsifiable without interpreting terminal control sequences.
- Gives `ssh.09` a minimal, testable profile invocation path while leaving credential
  insertion to `ssh.10` and the full profile-management UI to `ssh.07`.
- Prevents restore and downstream panels from reviving stale `connected` claims.
- Clarifies that canonical trust ownership means OpenSSH's effective sources, not one
  hard-coded file.

## Remaining Risks

- User OpenSSH config can suppress prompts or weaken changed-key enforcement in manual
  panes. Preserving that config is intentional.
- Proxy commands and jump hosts can perform separate authentication before the final
  destination's host-key interaction. `ssh.09` does not claim end-to-end credential
  ordering across arbitrary proxy configuration.
- Live trust acceptance depends on controlled SSH fixtures and remains partly
  user-observed.
- Rich trust, authentication, or remote-readiness UI still requires a separately
  approved protocol or preflight observation boundary.

## References

- <https://man.openbsd.org/ssh#VERIFYING_HOST_KEYS>
- <https://man.openbsd.org/ssh#EXIT_STATUS>
- <https://man.openbsd.org/ssh_config#StrictHostKeyChecking>
- <https://man.openbsd.org/ssh_config#UserKnownHostsFile>
- <https://man.openbsd.org/ssh_config#KnownHostsCommand>
- <https://man.openbsd.org/ssh_config#RevokedHostKeys>
- <https://man.openbsd.org/sshd#SSH_KNOWN_HOSTS_FILE_FORMAT>
- <https://www.rfc-editor.org/rfc/rfc4253#section-1>
- <https://www.rfc-editor.org/rfc/rfc4252#section-11>

## Supersession: saved profile invocation (2026-09-29)

The manual/profile split, profile `-F /dev/null` argv, and synthesized port `22`
above describe the earlier implementation. Manual Connect has since been retired.
A saved profile now uses normal OpenSSH configuration for its initial master and
interactive session. Explicit typed fields override configuration; unset username
and port inherit it, and blank port remains unset in the snapshot. An older
explicit port `22` still decodes as an override. Helpers, checks, and close commands
retain private-socket isolation and `-F /dev/null`. See the [completion evidence](2026-09-29-openssh-profile-compatibility-completion.md).
