# Ibudo SSH 12 Design

Date: 2026-07-21
Task: `ssh.12: Remote Capability Transport And Pane Launch Identity`

## Brainstorm Result

No user-facing clarification is needed before writing this specification.

The catalog, completed prerequisites, ADRs 7 and 32 through 34, current SSH runtime,
current persistence seams, current OpenSSH behavior, and focused reference exploration
settle the task boundary.

The product goal is to give every first-class Ibudo SSH pane a truthful, isolated
remote-capability session without weakening its interactive terminal. Ibudo should be
able to probe, install, and run `ibudo-remote` for structured downstream features,
while system OpenSSH continues to own the user's visible trust, authentication, and
terminal interaction.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `ssh.12` and its downstream
  `ssh.03`, `ssh.04`, and `terminal-context.06` tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for prerequisite status.
- ADR 7 for the two-layer SSH architecture and `ibudo-remote` helper boundary.
- ADR 24 for bundled helper manifests and integrity checks.
- ADR 29 for typed profile configuration and immutable profile launch provenance.
- ADR 32 for pane launch identity, background-process isolation, and capability
  generation ownership.
- ADR 33 for the versioned remote-tool ingress carried over helper stdio.
- ADR 34 for OpenSSH protocol ownership, destination-process safety options, proxy
  limits, and the pre-helper truth boundary.
- The accepted `ssh.02`, `ssh.06`, `ssh.09`, and `storage-restore.03` designs and
  completion evidence.
- Current `SSHPaneLaunchIdentity`, `SSHProfileLaunchSnapshot`, `SSHArgvBuilder`,
  `SSHTerminalPaneContext`, SSH process lifecycle, session payload, restore, terminal
  bootstrap, and runtime tests.
- Current OpenSSH `ssh(1)` and `ssh_config(5)` behavior for `-G`, `BatchMode`, TTY
  allocation, multiplexing, proxy commands, command execution, agent forwarding,
  local commands, and exit status.
- Focused comparison with Zed, Warp, Macterm, Muxy, cmux, t3code, and Ghostty.

## Decision

Add an app-owned remote-capability runtime beside the existing interactive SSH PTY:

```text
first-class SSH pane
  -> immutable manual/profile launch identity
  -> fresh capability connection generation
  -> explicit capability availability evaluation
  -> isolated OpenSSH probe process
  -> isolated upload/bootstrap processes when required
  -> isolated long-lived primary ibudo-remote stdio process
  -> isolated long-lived ibudo-remote filesystem transport process
  -> versioned control, filesystem, and remote-tool channels
```

Every destination process is independent of the interactive OpenSSH process. No
background process reuses its PTY, child process, authentication state, control
socket, or stored credential.

Both `.manual(...)` and `.profile(...)` panes enter the same capability runtime.
Their configuration semantics remain different:

- Manual panes retain native OpenSSH configuration for destination, trust,
  authentication, identities, aliases, and client-environment expansion.
- A manual configuration graph containing `Match exec` remains valid for the
  interactive pane but is unavailable for background capabilities because its
  externally mutable result cannot be frozen without changing native semantics.
- Profile panes retain UUID and revision provenance and use their saved immutable
  non-secret launch snapshot with `-F /dev/null`.
- Capability-only safety overrides take precedence for both identities. They prevent
  Ibudo/OpenSSH-owned hidden destination interaction, multiplexing, forwarding,
  configured `LocalCommand`, and app-injected unrelated destination commands without
  rewriting the destination identity.

The authenticated, versioned `ibudo-remote` handshake is the first point at which
Ibudo may trust helper protocol output. Before it completes, an OpenSSH process exit,
timeout, or stderr is only generic capability unavailability. After it completes,
Ibudo may classify helper, framing, protocol, and requested-operation failures from
its own typed protocol.

## Completed-Task Routing

All explicit prerequisites are complete. `ssh.12` routes through them instead of
replacing them:

| Completed task | Reused ownership |
| --- | --- |
| `ssh.06` | SQLite profile records and validated typed non-secret configuration. |
| `ssh.09` | `.manual(...)` / `.profile(...)` identity, immutable profile snapshot, local OpenSSH process lifecycle, and privacy-safe SSH runtime seams. |
| `ssh.02` | First-class SSH pane, real PTY, pane focus/close/exit, and system OpenSSH terminal transport. |
| `storage-restore.03` | Persisted pane structure and fresh terminal-like launch on restore. |
| `activity-diagnostics.02` | Runtime trace envelopes, correlation, redaction, and bounded persistence. |

Current persistence already saves the static typed identity, defaults legacy saved
SSH panes to `.manual(...)`, strips live process and capability fields, and launches
restored SSH panes fresh. `ssh.12` consumes and verifies those seams; it does not add a
second SSH persistence model.

## Scope

Included:

- Start explicit remote-capability availability evaluation for every first-class
  manual-picker and profile-backed SSH pane.
- Bind all capability work to pane content, immutable launch identity, and a fresh
  capability connection generation.
- Resolve effective manual configuration enough to report `ProxyJump` and
  `ProxyCommand` as unsupported, then authoritatively disable both on every actual
  destination child without replacing native OpenSSH config.
- Build isolated, non-interactive OpenSSH invocations for platform/helper probe,
  helper upload, atomic bootstrap, long-lived primary helper stdio, dedicated
  filesystem transport, and best-effort cleanup.
- Build and bundle the first `ibudo-remote` helper artifacts through the agreed helper
  manifest and integrity boundary.
- Probe remote platform and current helper compatibility before upload.
- Leave the previous working helper untouched when upload, verification, or
  installation fails.
- Establish an authenticated, versioned, bounded helper handshake and framed stdio
  transport.
- Keep control and remote-tool ingress multiplexed over the primary helper stdio
  process, while canonical `ibudo-remote` filesystem RPC uses one separate
  generation-bound destination OpenSSH process rather than one process per request.
- Provide the session-private, owner-only remote-tool ingress transport required by
  ADR 33, without implementing tmux or nvim behavior.
- Rotate generations and cancel or discard stale work on reconnect, restore, identity
  replacement, terminal end, helper replacement, and pane close.
- Project truthful capability state into the owning SSH pane context.
- Preserve terminal usability through every capability failure.
- Add privacy-bounded diagnostics and automated evidence for the catalog criteria.

Excluded:

- Replacing system OpenSSH or interpreting terminal output.
- Native host-trust UI or trust, authentication, network, or remote-shell lifecycle
  projection.
- Stored password or passphrase delivery, Ibudo/OpenSSH-owned destination askpass or
  hidden trust/authentication prompts, keyboard-interactive authentication, or MFA.
- Sharing or reusing the interactive destination transport or any ControlMaster.
- Manual `ProxyJump` or `ProxyCommand` capability support.
- Manual `Match exec` capability support.
- Manual capability support for Include paths whose expansion depends on resolved
  remote config values rather than original intent or local client facts.
- Agent forwarding.
- Automatic upgrade of plain `ssh` inside a local terminal.
- Live SSH process, helper process, socket, registration, request, or transport
  restore.
- Trusted remote cwd projection, owned by `ssh.03`.
- `fs.list`, `fs.stat`, `fs.read`, remote Files UI, or per-operation filesystem
  policy, owned by `ssh.04` and `file-preview.06`.
- tmux/nvim registration, context, navigation, or method semantics, owned by
  `terminal-context.06`.
- Remote nvim-to-Ibudo file routing, remote Git, remote ports, browser proxying,
  arbitrary command execution, or local app socket exposure.
- Universal remote-platform support, public distribution packaging, notarization,
  or update infrastructure.

## Launch Identity And Resolved Capability Launch

Keep the existing persisted identity unchanged:

```text
SSHPaneLaunchIdentity
  manual(SSHHostIntent)
  profile(profileID, profileRevision, SSHProfileLaunchSnapshot)
```

Create one immutable runtime value for each capability connection generation:

```text
ResolvedSSHCapabilityLaunch
  paneContentID
  connectionGeneration
  launchIdentity
  destinationSemantics
  agentAuthenticationPolicy
  safetyPolicyVersion
```

The resolved launch contains no password, passphrase, credential ID, Keychain result,
process ID, pipe, helper handle, socket path, helper payload, or live authentication
state.

The capability runtime derives every process invocation from this value. It never
looks up a current profile to replace the snapshot from a running or restored pane.
A deleted or revised profile does not retarget that pane. A new pane created from the
revised profile receives a new immutable identity.

For manual identities, `destinationSemantics` is also a generation-stable resolved
destination/config contract. Every probe, upload, bootstrap, primary-helper,
filesystem-transport, and cleanup process in the generation must preserve the same
effective destination identity and native-config semantics. No later child may
independently retarget host, user, port, identity, proxy dependency, or other
destination-affecting behavior because native config changed.

## Connection Generation And Session Ownership

Use a capability connection generation distinct from the existing local OpenSSH
process generation:

```text
SSHCapabilityConnectionGeneration
  opaque runtime identifier

RemoteCapabilitySession
  sessionID
  paneContentID
  connectionGeneration
  launchIdentityDigest
  helperVersion
  protocolVersion
  capabilitySet
  state
```

The launch identity digest is an in-memory correlation value. It is not a persisted or
logged hash of sensitive profile data.

A new generation begins when:

- a new SSH pane launch is accepted;
- a pane reconnect is accepted;
- a saved SSH pane is restored as a fresh launch; or
- the owning launch identity is replaced through creation of a new pane generation.

Generation replacement synchronously marks the old generation stale before starting
new work. Every task, child process, process group, pipe, deadline, cached probe fact,
frame, request, response, remote socket, and later registration carries the owning
pane and generation. Late output cannot update a newer generation.

Terminal end, launch failure, user cancellation, or pane close cancels the current
capability generation. Capability failure never cancels, closes, or relabels a live
interactive terminal.

## Manual Effective-Configuration Evaluation

Manual identities can acquire proxy behavior from native OpenSSH configuration even
when `SSHHostIntent` contains no proxy option. Before starting a destination process,
the capability runtime captures a bounded, generation-private immutable copy of the
manual user and system configuration graph, preserving every non-Include source byte,
Include evaluation order, and the current client environment inputs. Only Include
targets are remapped to their captured copies. It rejects the generation before
`ssh -G` when that graph contains `Match exec`. It then runs the same system OpenSSH
binary with `-G`, the immutable graph, and the manual identity arguments, and inspects
only the effective `proxyjump` and `proxycommand` fields.

Rules:

- A non-`none` effective `proxyjump` or `proxycommand` makes remote capabilities
  unavailable for that generation.
- Any `Match exec` in the captured manual configuration graph makes remote
  capabilities unavailable with `unsupported_match_exec`. Ibudo does not execute
  that command for capability evaluation or destination children. The interactive
  pane continues to use the original native configuration unchanged.
- Include paths may use literals, globs, environment variables, `~`, `%%`, `%d`,
  `%i`, `%L`, `%l`, `%n`, and `%u`, all resolved from the captured local environment
  and original host intent. Include paths using `%C`, `%h`, `%j`, `%k`, `%p`, or `%r`
  are unavailable with `unsupported_dynamic_include` because discovering their source
  graph would require partially interpreting effective remote config before the
  graph can be checked for `Match exec`. The interactive pane remains unchanged.
- Ibudo does not attempt a direct-connect fallback and does not rewrite the manual
  pane's interactive launch.
- OpenSSH does not initiate a destination connection, trust check, authentication
  probe, or config-provided command during this inspection.
- Output is bounded in memory, used only for this decision, and never persisted.
- Parse failure produces generic local evaluation unavailability, not a guessed SSH
  cause.
- Capability eligibility and the generation-stable destination/config contract are
  resolved once at generation start. Ibudo does not continuously watch arbitrary
  OpenSSH configuration. Reconnect or explicit retry creates a new generation and
  resolves current config again.
- Before each destination child, a bounded source-graph check compares the current
  native config graph with the generation snapshot. Detected source, include-set, or
  environment drift refuses the child. The actual child reads only the immutable
  snapshot, so a mutation after the check cannot retarget it. Reconnect or explicit
  retry is the route to adopt changed native configuration.

This evaluation reports configuration known to be unsupported; it is not the complete
safety boundary. Every actual destination child disables `ProxyJump` and
`ProxyCommand` with authoritative OpenSSH options, but those overrides must not turn a
later proxy-dependent config result into a direct connection attempt. If current
config would make a child proxy-dependent or otherwise diverge from the generation's
resolved destination/config contract, the child must not connect and the capability
generation becomes unavailable or degraded as appropriate. Ibudo never detects or
suppresses a proxy and then silently retries the destination directly.

Profile identities do not run `ssh -G` for proxy detection. The typed profile schema
cannot contain `ProxyJump` or `ProxyCommand`, and every profile destination process
continues to use `-F /dev/null`.

## Capability Safety Overrides

Every destination OpenSSH invocation places the following overrides before any
identity-provided option so OpenSSH's first-value precedence makes them authoritative:

```text
BatchMode=yes
RequestTTY=no
ControlMaster=no
ControlPath=none
ControlPersist=no
ProxyJump=none
ProxyCommand=none
ForwardAgent=no
ForwardX11=no
ClearAllForwardings=yes
Tunnel=no
PermitLocalCommand=no
RemoteCommand=none
AddKeysToAgent=no
```

`ControlPath=none` is mandatory because `ControlMaster=no` alone can still reuse a
configured live master. No capability process may allocate a hidden TTY or share an
interactive destination transport.

`ProxyJump=none` and `ProxyCommand=none` are mandatory on every actual destination
child because options on the destination process do not constrain separately launched
proxy processes. The earlier effective-config evaluation still rejects a proxy known
at evaluation time. The generation-stable destination/config contract must also reject
later proxy dependency before connection, so these overrides cannot become a
direct-connect fallback.

`PermitLocalCommand=no` prevents native manual config or a profile's acknowledged
interactive `LocalCommand` from executing once per background process.
`RemoteCommand=none` ensures the fixed Ibudo probe/bootstrap/helper command owns the
remote command slot. These are capability safety rules, not changes to the interactive
pane's native or typed destination semantics.

Environment handling follows the launch identity:

- Manual config evaluation and every manual destination child preserve the same
  current client environment inputs required by native OpenSSH configuration
  semantics, including user-authored environment expansion. The runtime does not
  replace those inputs with a minimal environment between evaluation and launch;
  prompt and agent control inputs remain subject to their explicit safety policies.
- Profile capability processes use the minimal explicit environment policy because
  their typed destination semantics begin with `-F /dev/null`.

Local agent authentication remains an explicit policy:

- A manual identity with `SSHAgentPolicy.openSSHDefault` may receive the current
  `SSH_AUTH_SOCK` explicitly.
- A profile with `authenticationMode == .agentOrDefault` may receive it explicitly.
- Other profile modes do not acquire an agent socket accidentally.
- `ForwardAgent=no` always applies; local-agent authentication never grants the remote
  account access to the local agent.

No capability process receives a Keychain secret, credential link, password, or
passphrase. The process policy prevents Ibudo/OpenSSH-owned destination trust and
authentication behavior from invoking askpass or presenting a hidden prompt.
Preserving the manual client environment does not permit agent forwarding or app
injection of stored secrets; the no-prompt safety options and explicit manual agent
policy remain authoritative. The capability runtime rejects `Match exec` before any
background OpenSSH evaluation or destination process starts.

## Pre-Implementation Feasibility Result

The focused planning spike ran against system `OpenSSH_10.2p1`. It proved that an
immutable, generation-private config graph can preserve native `Host`, non-exec
`Match`, Include, environment expansion, identity, trust, and authentication settings
across separate process roles while the authoritative capability safety overrides
remain effective.

The spike also proved the previous `Match exec` boundary impossible: the same
unchanged config bytes resolved port `65001` and one identity before mutable external
state changed, then port `65002` and an additional identity afterward. Command-line
host and port overrides prevented destination retargeting but could not suppress the
additive identity change without partially reinterpreting native configuration.

The accepted mechanism is therefore:

1. Capture the bounded manual user/system config graph and generation environment,
   rejecting remote-config-dependent Include tokens before OpenSSH evaluation.
2. Reject `Match exec` before executing any background config evaluation.
3. Resolve the generation contract through system `ssh -G` against the immutable
   graph.
4. Compare the live source graph before every destination child and refuse detected
   drift.
5. Launch accepted children against only the immutable graph, preventing a later
   config race from retargeting host, user, port, identity, or proxy behavior.

If implementation cannot preserve Include ordering, config bytes, environment inputs,
or the source-graph drift check without interpreting other native directives, it must
pause for a new architecture decision.

## Process Roles

Each role owns a separate local OpenSSH child and process group:

| Role | Input/output | Required behavior |
| --- | --- | --- |
| Manual config evaluation | Bounded config-graph snapshot plus local `ssh -G` stdout | Reject `Match exec`; no OpenSSH destination connection; proxy fields only; detected graph drift refuses later children. |
| Platform/helper probe | Fixed POSIX `sh` command; bounded stdout/stderr | Discover normalized OS/architecture/HOME and compatible installed helper without a TTY. |
| Upload | Raw bundled helper bytes on stdin | Write only to a generation-unique temporary path; never replace the installed helper. |
| Bootstrap | Fixed POSIX `sh` command; bounded status output | Verify candidate digest/version, set mode, and atomically move into the versioned install path. |
| Primary helper stdio | Framed stdin/stdout; bounded stderr | Run the fixed installed `ibudo-remote` helper, complete the authenticated handshake, and carry control plus remote-tool ingress. |
| Filesystem transport | Framed stdin/stdout; bounded stderr | Run canonical authenticated `ibudo-remote` filesystem RPC on one distinct generation-bound destination process. |
| Cleanup | Fixed POSIX `sh` command | Best effort after a successful install; cleanup failure cannot fail a ready session. |

Probe, upload, bootstrap, cleanup, primary helper stdio, and filesystem transport never
reuse one another's OpenSSH process. Each independently authenticates through the
destination's permitted non-interactive OpenSSH methods while preserving the same
generation-stable resolved destination/config contract.

The filesystem transport is one long-lived process per connection generation that
reaches readiness, not one process per request. It uses canonical `ibudo-remote` RPC
rather than an SFTP fallback. ADR 33 remote-tool ingress remains a distinct logical
channel multiplexed over the primary helper stdio process.

All process roles have app-owned deadlines, cancellation, concurrent stdout/stderr
draining, bounded buffers, explicit stdin closure, and process-group cleanup. An SSH
connect timeout does not replace the app deadline because it does not bound
authentication or the remote command.

## Helper Platform And Bundle Contract

`ibudo-remote` remains a Go helper distributed as app resources. `ssh.12` supplies the
first development and app-bundle artifacts for:

```text
linux-amd64
linux-arm64
darwin-arm64
```

The manifest, rather than Swift branching, maps normalized remote OS/architecture to
helper path, semantic version, protocol version, SHA-256 digest, size, and advertised
transport capabilities. An absent platform entry produces explicit
`unsupported_platform` capability unavailability while leaving the terminal usable.
Additional platforms require a manifest/build addition, not a transport redesign.

The remote bootstrap baseline is POSIX `sh` plus `uname`, `cat`, `mkdir`, `chmod`,
`mv`, and `rm`. Interactive shell startup files are not sourced. Missing required
bootstrap behavior produces generic pre-handshake unavailability.

The app-version install path remains:

```text
~/.ibudo/bin/ibudo-remote/<app-version>/<os>-<arch>/ibudo-remote
```

The app version owns the install namespace. Helper semantic version, protocol version,
and build digest remain manifest, probe, and handshake metadata; they do not replace
the app-version directory identity.

Generated app-version, platform, temporary-name, and install-path components use a
strict internal character allowlist. User, host, profile, config, and remote output
values are never interpolated as shell syntax. Remote command construction uses fixed
scripts, positional parameters, and one reviewed shell-quoting implementation because
OpenSSH joins remote command arguments into shell text.

## Probe, Upload, Bootstrap, And Cleanup

The generation follows this sequence:

1. Evaluate manual proxy support when applicable.
2. Probe normalized OS, architecture, HOME, and the expected installed helper.
3. Select and locally verify the matching bundled manifest entry.
4. Reuse the helper in the expected app-version install namespace only when its fixed
   probe reports the expected helper identity, semantic version, protocol
   compatibility, build digest, and required transport capabilities.
5. Otherwise upload the locally verified bundled bytes to a generation-unique
   temporary file.
6. Run a separate bootstrap process that verifies the candidate through its fixed
   self-check, sets executable mode, and atomically moves it to the versioned install
   path.
7. Start separate primary-helper and filesystem-transport destination processes and
   complete an authenticated handshake on each stdio transport.
8. After both required transports are ready, run best-effort cleanup of abandoned
   temporary files and stale app-version installations according to the bounded
   retention policy.

Upload or bootstrap failure leaves any existing installed helper untouched. A failed
candidate is removed best effort. The task keeps the active app-version installation
and one previous successfully installed app-version directory. Cleanup never runs
before the new helper is ready and never turns a ready session into failure.

The manifest digest is the local trust root for bundled bytes. The self-check and
handshake bind the running helper to that expected build. They protect against
corruption, stale selection, and accidental replacement; they do not claim to defend
against a hostile process with the same remote user authority.

## Authenticated Helper Handshake

Each helper stdio transport starts in a handshake-only state:

```text
client hello
  protocol version range
  requested transport capabilities
  random per-session challenge
  random per-session secret sent only over stdin

server hello
  helper name and semantic version
  protocol version
  normalized platform
  build digest
  supported transport capabilities
  HMAC-SHA-256 challenge response over the negotiated transcript
```

Readiness requires:

- system OpenSSH established the destination session and started the fixed helper;
- helper name, protocol version, build digest, and required capabilities match the
  selected manifest contract; and
- the challenge response proves possession of the ephemeral session secret on this
  stdio channel.

Those required capabilities establish primary-helper and filesystem-transport
readiness. Live remote-tool ingress availability is projected separately from its
secure socket result and does not block those transports.

The secret is generated per transport start, sent only through the owned stdin pipe,
held only in the owning in-memory handshake state, and released when handshake
finishes or fails. It is not a user credential and never enters argv, environment,
SQLite, diagnostics, Activity Events, or restore state.

Each handshake binds the helper protocol to the authenticated OpenSSH destination and
its current process/generation. It does not create a stronger identity than the remote
account authenticated by OpenSSH.

## Framing And Multiplexing

After handshake, both helper stdio transports carry versioned newline-delimited JSON
frames:

```text
RemoteCapabilityFrame
  protocolVersion
  channel
  requestID
  sequence
  messageKind
  payload
```

Initial channel topology is:

- `control`: primary-helper hello completion, capability negotiation, health,
  shutdown, and bounded protocol errors over primary helper stdio;
- `filesystem`: canonical RPC reserved for the `ssh.04` filesystem method contract,
  carried only by the separate filesystem transport process; and
- `remote_tool`: distinct ingress transport required by ADR 33, multiplexed over
  primary helper stdio.

`ssh.12` owns framing, channel separation, request correlation, bounded scheduling,
backpressure, deadlines, cancellation, stale-generation rejection, and protocol
errors. It does not implement filesystem operations or remote tmux/nvim method
semantics.

Frames, fields, payloads, outstanding requests, per-channel queues, concurrent work,
stderr retention, and response deadlines have explicit hard bounds. Unknown versions,
channels, message kinds, duplicate request IDs, invalid sequence transitions,
oversized frames, malformed JSON, and post-cancellation responses fail closed. Tool
traffic cannot starve control traffic; later filesystem and tool policies may apply
tighter bounds.

Binary file content is not introduced in this task. A later method requiring binary
data must define bounded encoding or a distinct reviewed transport.

## Remote-Tool Ingress Boundary

For every eligible primary-helper generation on a supported host, the primary
`ibudo-remote` process must create one fresh unpredictable owner-only directory and
Unix socket for remote-tool ingress. When owner-only directory and socket checks
succeed, ingress is available for that generation. When creation or those checks fail,
remote-tool ingress is truthfully absent for that generation. The socket:

- belongs only to the current primary helper process and connection generation;
- loses all ingress, registration, and generation authority immediately on helper,
  pane, connection, or generation end, regardless of destination reachability;
- is physically unlinked on graceful shutdown and whenever the destination is
  reachable;
- is unavailable when ownership or permission checks fail; and
- accepts only the versioned remote-tool transport handshake and bounded frames.

After helper `SIGKILL` or an unreachable disconnect, physical unlink is best effort.
Any remaining directory or socket is retried for cleanup on the next reachable
generation under the bounded stale-artifact policy. Every generation uses a fresh
unpredictable path and never reuses a stale pathname, so a leftover artifact cannot
recover authority after logical invalidation.

Remote-tool ingress availability is a capability-level result, not a precondition for
the primary helper, filesystem transport, or terminal to remain usable. Failure to
create a secure ingress socket removes only that advertised capability and records a
bounded diagnostic result.

`ssh.12` multiplexes accepted transport frames onto the `remote_tool` stdio channel
and exposes them to a local channel consumer. Until `terminal-context.06` installs
that consumer, semantic tool registration and action methods are rejected as
unsupported. There is no generic local action passthrough and no exposure of Ibudo's
local app socket.

Socket-path unpredictability and permissions isolate accidental cross-session use.
They do not prove that a caller is genuine tmux or nvim against another hostile
process running as the same remote user. Downstream methods must therefore remain
narrowly allowlisted and low impact.

## Capability State

Project a state snapshot owned by one pane and generation:

```text
SSHRemoteCapabilityState
  notStarted
  evaluating
  probing
  bootstrapping
  startingHelper
  ready
  unavailable
  degraded
  ended
```

State meanings:

| State | Meaning |
| --- | --- |
| `notStarted` | Pane identity exists; this generation has not begun evaluation. |
| `evaluating` | Local launch/config eligibility is being evaluated. |
| `probing` | An isolated destination probe is active. |
| `bootstrapping` | Upload, verification, or atomic installation is active. |
| `startingHelper` | The primary helper and filesystem transport processes are starting or handshaking. |
| `ready` | Both generation-bound transports completed their authenticated handshakes and negotiated the required capabilities. |
| `unavailable` | This generation never became ready. The terminal may remain usable. |
| `degraded` | A previously ready helper transport or protocol session failed. The terminal remains usable. |
| `ended` | The owning terminal generation or pane ended and all capability work is invalid. |

An optional diagnostic code may identify facts Ibudo owns, including unsupported
proxy configuration, unsupported bundled platform, invalid local manifest,
local-process launch failure, protocol mismatch, malformed helper frame, deadline,
cancellation, or stale generation.

An OpenSSH process exit, stderr text, or status `255` before helper handshake maps only
to a generic `pre_handshake_unavailable` code. Ibudo does not label it DNS, transport,
host trust, password, passphrase, agent, keyboard-interactive, MFA, or remote-shell
failure. A remote command can itself return `255`, so exit status is not a reliable
classifier.

## Restore And Reconnect

Persistence continues to save only static SSH pane launch intent:

- manual intent or profile UUID, revision, and non-secret immutable snapshot;
- resolved display label;
- permitted requested remote context and title metadata.

It continues to exclude:

- capability session ID and state;
- capability or process generation;
- helper version, paths, handles, processes, pipes, sockets, registrations, or
  capability set;
- probe output, stderr, requests, responses, or cached readiness; and
- credentials or authentication results.

Existing saved SSH panes without a typed identity continue to decode as
`.manual(...)`. A restored pane starts a fresh interactive process generation and a
fresh capability connection generation. It never reconnects to or adopts a previous
helper session.

Reconnect follows the same rule. The old generation is invalidated before the new
one starts; its helper, ingress authority, registrations, channel consumers, pending
requests, and cached facts cannot survive rotation. A physically unreachable stale
socket may remain only under the bounded cleanup policy and has no authority in the
new generation.

## Failure And Recovery

| Failure boundary | Result |
| --- | --- |
| Manual proxy configuration | Capability `unavailable` with an app-proven unsupported-config code; interactive pane unchanged. |
| Missing platform artifact or local digest mismatch | Capability `unavailable`; refuse upload; interactive pane unchanged. |
| OpenSSH exit/timeout before helper handshake | Generic `pre_handshake_unavailable`; preserve terminal output only in the interactive pane. |
| Upload/bootstrap failure | Leave previous helper untouched; remove candidate best effort; capability unavailable. |
| Handshake identity/version/digest mismatch | Refuse readiness; close helper; capability unavailable. |
| Malformed/oversized frame after readiness | Close the capability session; state becomes degraded. |
| Primary helper or filesystem transport crash after readiness | Immediately invalidate ingress and generation authority; state becomes degraded; physical socket cleanup follows reachability policy; terminal remains usable. |
| Remote-tool ingress creation or owner-only check failure | Remote-tool ingress is absent for this generation; other ready capabilities and terminal remain usable. |
| Cleanup failure | Record bounded non-fatal diagnostics; preserve ready session. |
| Stale generation output | Discard without state mutation. |
| Pane close, connection end, or terminal end | Immediately invalidate ingress, registrations, and generation authority; cancel children/process groups, close local pipes, apply reachable/best-effort physical socket cleanup, and mark ended. |

Retry is explicit generation replacement. The runtime does not add background retry,
connection pooling, or exponential backoff in this task. Those policies require
runtime evidence and user-visible recovery design.

## Diagnostics And Privacy

Capability traces may include only:

- operation and process role;
- state transition and bounded result code;
- protocol/helper version category, not raw path or digest;
- bounded counts and durations; and
- existing opaque trace correlation owned by the diagnostics layer.

They exclude:

- host, address, alias, username, port, profile or credential IDs;
- identity paths, launch options, config text, environment, agent socket, HOME, install
  path, remote path, socket path, or manifest digest;
- argv, remote command text, prompt text, terminal bytes, helper payloads, request or
  response bodies, stdout, and raw stderr; and
- handshake challenge, session secret, tokens, registrations, and tool identities.

Child stdout is protocol input, not diagnostic text. Stderr is drained into a strict
bounded in-memory tail for process hygiene, passed through existing redaction when
needed for local debugging, and not persisted as raw content. User-facing capability
state uses stable copy derived from state and safe diagnostic code, never stderr
phrases.

## Component Boundaries

| Component | Responsibility |
| --- | --- |
| Launch resolver | Derive the immutable capability launch from `SSHPaneLaunchIdentity` under the manual/profile environment and agent requirements. |
| Effective-config evaluator | Run bounded `ssh -G` and decide manual proxy eligibility. |
| Capability argv builder | Add authoritative safety overrides while preserving manual/profile destination semantics. |
| OpenSSH process adapter | Start isolated children/process groups, pipe stdin/stdout/stderr, enforce deadlines, and cancel. |
| Helper manifest/locator | Decode, validate, select, and locally verify bundled helper artifacts. |
| Bootstrap coordinator | Probe, upload, verify, atomically install, start helper, and clean up. |
| Helper protocol | Handshake, framing, channel topology, bounds, and errors shared by Swift and Go. |
| Capability session store | Own pane/generation state, cancellation, channel consumers, and stale-result rejection. |
| `ibudo-remote` | Probe/self-check, primary stdio multiplexing, dedicated filesystem transport, and private remote-tool ingress. |
| Pane projection | Publish only the owning pane's current capability state/session summary. |
| Runtime bootstrap | Start and end capability generations beside existing interactive SSH launch ownership. |

Pure contracts, reducers, framing, manifest handling, and deterministic argv building
belong in SwiftPM modules. App/runtime hosting remains in the component/integration
test layers. The Go helper has its own unit and protocol-fixture tests.

## Required Safeguards And Optimization Boundary

Required safeguards with established correctness or resource reasons:

- No destination child TTY.
- No Ibudo/OpenSSH-owned hidden destination trust/authentication prompt or background
  `Match exec` execution.
- No ControlMaster or ControlPath reuse.
- No forwarding, configured `LocalCommand`, app-injected unrelated destination
  commands, or environment-based relaxation of the no-prompt and no-secret rules;
  supported manual native-config inputs remain preserved in the immutable graph.
- Explicit process deadlines, cancellation, process-group cleanup, and pipe draining.
- Atomic helper replacement with previous app-version installation preservation.
- Authenticated versioned handshake before trusted output.
- Bounded frames, queues, buffers, requests, concurrency, and deadlines.
- Pane/generation binding and stale-result rejection.
- Immediate logical ingress invalidation on every owning lifecycle end, fresh
  generation paths, and reachability-aware bounded physical cleanup.
- Fair control-channel scheduling so health and cancellation cannot be starved.

Evidence-backed efficiencies allowed in this task:

- One `ssh -G` evaluation per manual connection generation.
- Skip upload when the installed helper proves compatible.
- Cache immutable probe facts only inside the owning generation.
- Stream helper bytes on stdin instead of encoding them into argv.
- Drain stdout and stderr concurrently.

Out of scope without later evidence:

- Any ControlMaster, background connection pool, or shared authenticated transport.
- Combining probe, upload, bootstrap, primary helper, and filesystem transport into
  one destination process.
- Cross-generation readiness or helper-session caching.
- Automatic retry or speculative prewarming.
- Synthesized per-hop proxy configuration.
- OpenSSH verbose-log or stderr parsing for failure classification.

## Verification

### Pure contract and reducer evidence

- Manual/profile capability argv preserves destination semantics and applies every
  safety override with authoritative ordering.
- Profile processes begin with `-F /dev/null`; manual processes do not.
- Manual evaluation and destination children receive the same native-config client
  environment inputs; profile processes retain their minimal explicit environment.
- Every process role in a manual generation preserves one resolved destination/config
  contract and rejects destination-affecting drift.
- Agent environment policy is explicit and forwarding remains disabled.
- Manual config graphs containing `Match exec` are rejected before background
  evaluation or destination launch, while the interactive pane remains unchanged.
- Manual Include capture preserves literal, glob, environment, home, and local/original
  intent expansions and rejects remote-config-dependent tokens before OpenSSH runs.
- `ssh -G` proxy detection accepts `none`, rejects effective `ProxyJump` and
  `ProxyCommand`, bounds output, and handles malformed output generically.
- Every destination argv authoritatively disables `ProxyJump` and `ProxyCommand`, and
  later proxy dependency is rejected before connection rather than converted into a
  direct attempt.
- Capability states accept only valid same-generation transitions.
- Generation replacement rejects every late callback and response.
- Manifest decoding, platform selection, size/digest checks, and unsupported-platform
  behavior are deterministic.
- Install path, reuse, and retention use app-version namespace identity independently
  of helper semantic-version and digest metadata.
- Handshake, challenge response, version negotiation, framing, ordering, bounds,
  cancellation, and per-channel fairness are covered.
- Persistence keeps the complete non-secret launch identity but strips all live
  capability state; legacy payloads remain manual identities.

### Helper evidence

- Go tests cover platform normalization, self-check, hello, challenge response,
  frame limits, control behavior, private socket permissions, cleanup, and graceful
  shutdown.
- Swift/Go golden fixtures prove protocol compatibility in both directions.
- Packaging/resource tests prove every manifest artifact exists, is executable where
  required, has the declared digest/size, and is selectable for its target.

### Runtime and controlled OpenSSH evidence

Use a controlled local SSH server and fixture accounts to prove:

- manual and profile panes both enter evaluation;
- manual native config and profile `-F /dev/null` semantics remain distinct;
- manual `ssh -G` evaluation and all manual destination children preserve the same
  current client environment inputs used by native OpenSSH configuration;
- the pre-implementation spike proves one stable manual destination/config contract
  across every separate process role while preserving native config semantics;
- mutations to destination-affecting config between roles cannot retarget host, user,
  port, identity, or other destination behavior;
- no destination child has a TTY or uses a configured control socket;
- a configured live ControlMaster is not reused;
- Ibudo/OpenSSH-owned destination trust and authentication behavior never opens a
  hidden password, passphrase, host-key, or MFA prompt and never invokes askpass;
- a manual `Match exec` fixture is refused before its command executes in any
  capability process, while the same original config remains available to the
  interactive pane;
- supported Include expansions preserve native evaluation order, while a
  remote-config-dependent Include fixture is refused before `ssh -G` or a destination
  process without changing the interactive pane;
- effective manual proxy config is refused without direct-connect fallback;
- config mutation between roles is detected before launch, and a mutation after the
  check cannot retarget the immutable child or start a `ProxyJump` or `ProxyCommand`;
- probe, upload, bootstrap, primary helper, filesystem transport, and cleanup use
  distinct destination processes;
- filesystem requests use the dedicated generation-bound transport without creating
  one OpenSSH process per request, while remote-tool ingress remains on primary helper
  stdio;
- the normal supported-host path securely creates and advertises owner-only
  remote-tool ingress for every eligible primary-helper generation;
- remote-tool ingress creation or permission failure advertises that capability as
  absent without degrading other ready capabilities or the terminal;
- every helper, pane, connection, and generation end immediately invalidates ingress,
  registrations, and generation authority;
- graceful or reachable endings physically unlink remote ingress, while abnormal or
  unreachable endings retain no authority, use best-effort unlink, and receive bounded
  cleanup on the next reachable generation without pathname reuse;
- compatible helper reuse skips upload;
- failed upload/bootstrap leaves the previous helper usable;
- handshake/version/digest failure never reaches ready;
- primary-helper or filesystem-transport failure degrades capability state while the
  interactive terminal continues;
- pre-handshake SSH failures stay unclassified;
- reconnect and restore rotate generation, session, both transports, remote socket,
  and pending work;
- pane close and terminal end clean up owned children and sockets; and
- diagnostics contain only the allowlisted fields.

Swift/Xcode verification follows the repository's shared DerivedData,
`-enableCodeCoverage NO`, serial Xcode test, and repository-wide `file_length` rules.

## UI Verification Ownership

This task adds no new SSH picker, profile editor, trust dialog, credential action,
panel, or terminal prompt UI. Existing remote-aware consumers may render the new
truthful capability states, but downstream Files and tool behavior remains unavailable
until their owning tasks.

Automated and controlled OpenSSH evidence owns transport correctness, no-hidden-prompt
behavior, state projection, degradation, and terminal independence. If implementation
changes visible state copy or presentation, the user owns final visual and interaction
signoff. Automated evidence must not claim subjective UI acceptance.

## Exit Criteria

`ssh.12` is complete only when:

- manual-picker and profile-backed panes retain distinct typed identities and both
  enter explicit capability evaluation;
- profile UUID/revision provenance and immutable non-secret launch snapshots survive
  save/restore without adopting later profile edits;
- manual background processes preserve native destination semantics and profile
  processes preserve `-F /dev/null` typed semantics;
- supported manual Include graphs are captured immutably, while `Match exec` and
  remote-config-dependent Include paths are capability-unavailable before background
  OpenSSH evaluation and leave the interactive pane unchanged;
- manual capability evaluation and destination children preserve the current client
  environment inputs required by native OpenSSH configuration, while profile
  capability processes retain a minimal explicit environment;
- one proven generation-stable resolved destination/config contract governs every
  supported manual process role through an immutable config graph and pre-child drift
  check;
- helper install, reuse, and retention use the app-version directory namespace while
  helper semantic version and digest remain manifest, probe, and handshake metadata;
- probe, upload, bootstrap, primary helper, filesystem transport, and cleanup use
  isolated non-interactive destination processes and never reuse the interactive
  transport;
- filesystem RPC uses one distinct generation-bound OpenSSH process rather than the
  primary helper process or one process per request;
- effective manual proxy chains are explicitly unavailable;
- every destination child authoritatively disables `ProxyJump` and `ProxyCommand`
  while later proxy dependency or destination drift is rejected before connection,
  with no intentional or silent direct-connect fallback;
- no background process receives stored secrets, and Ibudo/OpenSSH-owned destination
  trust/authentication opens no hidden prompt or askpass path;
- manual config graphs containing `Match exec` are capability-unavailable before any
  background command executes, while the interactive pane remains unchanged;
- failures before authenticated helper handshake remain generically unavailable;
- reconnect and restore create fresh generations with no helper transport or
  registration reuse;
- primary-helper or filesystem-transport failure degrades capabilities without
  affecting terminal usability;
- legacy saved SSH panes continue to decode as manual identities;
- every eligible supported-host primary-helper generation securely creates and
  advertises distinct versioned remote-tool ingress when owner-only checks succeed,
  truthfully omits only that capability when they fail, and grants no generic app
  authority; and
- every helper, pane, connection, or generation end immediately invalidates remote
  ingress, registrations, channel consumers, pending work, and generation authority;
  graceful or reachable cleanup physically unlinks the socket, while abnormal or
  unreachable cleanup is best effort, retried under the bounded stale-artifact policy,
  and never reuses the stale pathname.

Completion does not mark `ssh.03`, `ssh.04`, `terminal-context.06`, or any downstream
remote UI task complete.

## Superseding Amendment: Stable Manual Match Boundary

**Date:** 2026-07-21

This amendment supersedes earlier design and implementation-plan claims wherever they
imply that every non-`exec` `Match` or hostname-canonicalization behavior is supported,
or that captured configuration bytes plus environment alone freeze those behaviors.
The earlier text remains historical context. This amendment governs every conflicting
clause in this design and in the implementation plan.

Interactive manual OpenSSH remains completely unchanged and native. The background
capability snapshot still preserves every non-Include byte, and OpenSSH continues to
interpret directives that are eligible under the boundary below.

Before `ssh -G` or any other background execution, the capability scanner must reject:

- `Match exec` with the existing safe diagnostic `unsupported_match_exec`; and
- externally or role-mutable `Match` criteria `localnetwork`, `canonical`, and
  `command` with the new safe diagnostic `unsupported_dynamic_match`.

Criteria may be combined, negated, or case-insensitive. The scanner must recognize
OpenSSH's optional `=` directive spellings, including their whitespace variants, for
both `Match` and Include. Rejection occurs before any matched command or other
background side effect can run.

After an otherwise accepted `ssh -G`, effective hostname canonicalization must be
disabled and report `no`. Any effective `CanonicalizeHostname` behavior that could
reparse configuration against resolver state is refused with
`unsupported_dynamic_match`; Ibudo does not infer a more specific cause.

Stable non-`exec` criteria remain supported with canonicalization disabled:
`all`, `final`, `host`, `originalhost`, `user`, `localuser`, and `tagged`, as
applicable. OpenSSH retains native evaluation of those accepted criteria.

This deliberately narrows background capability eligibility to preserve the
generation-stable destination/config invariant. Once a generation is refused for
source or environment drift, dynamic `Match` eligibility, or effective
canonicalization, the refusal is latched on that resolved generation. Creating another
prepared child from the same resolution cannot bypass it. Reconnect or another new
generation is the route to reevaluate eligibility. There is no direct-connect
fallback, and the interactive pane remains unchanged.

Verification must prove:

- optional `=` and whitespace spellings for Include and `Match` preserve native
  parsing, while every `Match exec` spelling is refused without executing its command;
- `localnetwork`, `canonical`, and `command` are each refused across combined,
  negated, and case-insensitive criteria before `ssh -G`;
- effective hostname canonicalization other than `no` is refused with
  `unsupported_dynamic_match`;
- stable `Match` criteria retain native `ssh -G` parity with canonicalization disabled;
  and
- a refusal is generation-latched across repeated preparation and spawn attempts,
  while reconnect or a new generation performs a fresh eligibility evaluation.

## References

- <https://man.openbsd.org/ssh>
- <https://man.openbsd.org/ssh_config>

## Supersession: owned profile connection (2026-09-29)

The separate manual/profile destination processes, manual `ssh -G` evaluation,
profile-only `-F /dev/null` destination semantics, and claim that profiles cannot
use `ProxyCommand` above are historical. Manual Connect is retired. The current
saved profile starts one authenticated private master using normal OpenSSH
configuration and explicit typed overrides. Its interactive slave reads normal
configuration while reusing the private socket. Helpers use `-F /dev/null`, that
socket, and guards against fallback authentication or proxy execution. The static
importer remains nonexecuting. See [ADR 32](../architecture-decisions/32-ssh-pane-launch-identity-and-remote-capability-channels.md#supersession-profile-launch-and-startup-events-2026-09-29)
and the [completion evidence](2026-09-29-openssh-profile-compatibility-completion.md).
