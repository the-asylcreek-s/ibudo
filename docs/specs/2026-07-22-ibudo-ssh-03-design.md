# Ibudo SSH 03 Design

Date: 2026-07-22
Task: `ssh.03: Remote Cwd Tracking`

## Brainstorm Result

The repository settles the task boundary except for remote-shell activation. The user
selected a conservative integration contract:

- Bash and Zsh source an Ibudo-provided remote hook.
- OpenSSH forwards one fresh, live-only channel value to the remote shell.
- The hook reports cwd through the owning authenticated `ibudo-remote` session.
- Hosts without the required shell setup or SSH environment forwarding show remote cwd
  as unavailable.
- Ibudo does not wrap the login shell or trust terminal escape sequences as remote cwd.

This keeps system OpenSSH and the user's configured login shell authoritative while
giving downstream remote features a typed, generation-bound shell cwd.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `ssh.03` and its downstream
  `ssh.04`, `file-preview.06`, and `terminal-context.06` tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for prerequisite status.
- The accepted `ssh.01`, `ssh.02`, `ssh.09`, `ssh.12`, and
  `storage-restore.03` designs and completion evidence.
- ADR 7 for the app-owned helper boundary, ADR 14 for focused-context placement,
  ADR 18 for cwd/title separation, ADR 32 for trusted remote context, and ADR 34 for
  system OpenSSH ownership.
- Current `SSHTerminalPaneContext`, `RemoteLocation`, capability state/reducer,
  `SSHRemoteCapabilityStore`, helper framing, remote-tool ingress,
  `WorkspaceTabStore`, `TerminalContextResolver`, metadata, and restore code and tests.
- OpenSSH `SendEnv` and `AcceptEnv` behavior.
- VS Code and Kitty remote shell-integration behavior.
- Focused comparison with Zed, cmux, Ghostty, Muxy, Macterm, Warp, and t3code.

## Decision

Add one narrow remote-shell cwd reporter above the completed SSH capability transport:

```text
accepted first-class SSH pane launch
  -> fresh live-only remote-cwd secret and discovery locator
  -> system OpenSSH sends IBUDO_REMOTE_CWD_CHANNEL when the server accepts it
  -> remote Bash/Zsh sources the Ibudo hook
  -> hook reports absolute PWD through the matching ibudo-remote ingress
  -> primary helper transport forwards shell.cwd.report
  -> current pane + connection generation + helper session validate the report
  -> typed trusted remote context projects to the owning pane
```

The report is trusted because it arrives through the current authenticated helper
session and carries the current reporter authority. OSC 7, titles, terminal text,
local process state, and requested startup cwd never satisfy this contract.

`ssh.03` trusts the latest accepted cwd of the instrumented top-level remote shell. It
does not claim to identify the cwd of every foreground program or an uninstrumented
nested environment.

## Approaches Considered

| Approach | Decision | Reason |
| --- | --- | --- |
| User-enabled Bash/Zsh hook plus authenticated helper report | Selected | Preserves native OpenSSH and login-shell semantics while providing typed provenance. |
| Kitty-style remote bootstrap that wraps and launches the login shell | Rejected | It changes interactive startup and can override user `RemoteCommand` or shell behavior. |
| Trust OSC 7 or another terminal escape | Rejected | Any remote program can write the terminal stream; the catalog explicitly requires arbitrary OSC 7 to remain untrusted. |
| Poll processes or infer cwd from titles, prompts, or local OpenSSH state | Rejected | It is incomplete, platform-specific, and cannot prove the owning remote shell context. |

## Completed-Task Routing

| Completed task | Reused ownership |
| --- | --- |
| `ssh.02` | First-class SSH pane, interactive PTY, terminal host, focus, close, exit, and no-local-cwd policy. |
| `ssh.09` | Manual/profile launch identity, immutable profile launch snapshot, local process generation, and OpenSSH-owned interactive semantics. |
| `ssh.12` | Capability connection generation, authenticated helper session, remote-tool ingress, framing, bounds, cancellation, and stale-generation rejection. |
| `storage-restore.03` | Fresh SSH pane launch from saved static intent without process or helper restoration. |
| `terminal-context.05` | Existing resolved terminal-context and unavailable-state projection. |
| `activity-diagnostics.02` | Bounded trace envelopes, correlation, redaction, and persistence policy. |

`ssh.03` adds only the remote shell cwd reporter, its authenticated projection, and
the smallest visible available/unavailable state. It does not replace any prerequisite
runtime or persistence model.

## Scope

Included:

- Generate one fresh remote-cwd channel secret and discovery locator for each accepted
  interactive SSH process generation.
- Forward that pair to both manual-picker and profile-backed remote shells through one
  explicit OpenSSH environment variable.
- Supply guarded Bash and Zsh integration scripts from the verified `ibudo-remote`
  installation without editing shell or server configuration automatically.
- Add a narrowly allowlisted shell-cwd reporter handshake and `shell.cwd.report`
  method over the existing owner-only remote-tool ingress and primary helper transport.
- Validate and bind accepted reports to pane, interactive process generation,
  capability connection generation, helper session, reporter instance, and monotonic
  report sequence.
- Project only absolute, bounded UTF-8 remote paths as structured remote context.
- Make requested startup cwd distinct from trusted live reported cwd.
- Clear live cwd on reconnect, helper/session replacement, launch-identity replacement,
  terminal end, pane close, or restore.
- Add one focused-SSH remote-cwd segment to the existing bottom `StatusBarView`,
  separate from title and local path, showing the current remote path or a clear
  unavailable state.
- Add focused contract, helper, runtime, restore, controlled OpenSSH, privacy, and UI
  evidence.

Excluded:

- Automatic edits to `.bashrc`, `.zshrc`, `sshd_config`, or any remote configuration.
- Automatic server restart or reload, privilege escalation, or administrator-password
  insertion.
- Wrapping or replacing the remote login shell or configured `RemoteCommand`.
- Fish, PowerShell, Nushell, other shells, or generic shell-plugin architecture.
- Trusted cwd inside uninstrumented nested shells, `sudo` shells, containers, tmux,
  or nvim. `terminal-context.06` owns tmux/nvim context above this shell fallback.
- Trusting OSC 7, OSC title, prompt text, terminal output, or local process inspection.
- Remote directory reads, stat, preview, or Files UI, owned by `ssh.04` and
  `file-preview.06`.
- Remote Git, ports, browser proxying, command execution, or arbitrary helper methods.
- Background retry loops, polling, connection pooling, or performance work without
  runtime evidence.

## Shell Activation Contract

The remote host requires both:

1. `sshd` accepts the single `IBUDO_REMOTE_CWD_CHANNEL` variable.
2. The remote Bash or Zsh startup file sources the Ibudo integration script.

OpenSSH behavior remains canonical:

- Ibudo places the live channel value only in the local OpenSSH child environment.
- The interactive argv adds `SendEnv=IBUDO_REMOTE_CWD_CHANNEL` for both manual and
  profile identities.
- The server decides whether to copy it into the remote session through `AcceptEnv`.
- Failure or refusal to forward it does not affect terminal launch and is not
  classified as an SSH, server, or authentication failure.
- Ibudo does not use `SetEnv`, place the secret in argv, or override a configured
  remote command.

The verified helper bootstrap supplies stable guarded source files:

```text
~/.ibudo/shell-integration/ibudo.bash
~/.ibudo/shell-integration/ibudo.zsh
```

Bootstrap installs or replaces these files atomically from the locally verified
helper bundle. It does not source them or edit user files. Setup documentation uses
guarded source lines so a temporarily absent helper installation does not break shell
startup. Each generated script captures the verified versioned reporter executable
selected by that bootstrap; later helper updates do not retarget an already active
shell reporter.

On activation, the hook:

- reads the channel secret and discovery locator into shell-private state;
- immediately unsets the exported environment variable so ordinary child processes
  do not inherit it;
- creates a fresh reporter instance ID;
- attempts to report the initial cwd immediately and reports the cwd before each
  subsequent prompt;
- suppresses an unchanged path only after a helper-local receipt confirms the current
  resolved helper publication and session authenticated the reporter and accepted the
  report into the primary helper's bounded outbound queue;
- passes the secret, discovery locator, and path to the reporter through stdin, never
  argv or environment; and
- silently leaves cwd unavailable when setup, discovery, authentication, or reporting
  is unavailable.

Bash and Zsh integrations must compose with existing prompt hooks rather than replace
them. Hook failure must not block login, change prompt output, write terminal text, or
make the interactive shell unusable.

Activation does not wait or retry in the background for reporter ingress. If ingress
is not ready for the immediate activation attempt, cwd remains unavailable until a
later prompt-time attempt succeeds. The first shell prompt is therefore not
unconditionally required to produce a report; the first prompt occurring after
ingress readiness must attempt one.

## Reporter Discovery And Authentication

`IBUDO_REMOTE_CWD_CHANNEL` contains a bounded, versioned live-only value carrying both
a 32-byte random secret and a fresh unpredictable discovery locator. Neither value is
a pane ID, profile ID, host, username, or durable session identifier. Both are scoped
to the interactive SSH process generation and generated before its OpenSSH child
starts.

The discovery locator resolves only the current owning helper's fresh SSH.12 ingress.
It is non-authorizing: the ingress retains the SSH.12 owner and permission checks, and
challenge-response with the secret and current runtime binding remains mandatory.
Other valid or stale sessions and runtime-directory ordering cannot affect owner
resolution.

The reporter and helper perform a small versioned challenge-response using the channel
secret. Only the helper configured by the owning local runtime accepts the reporter.
The raw secret is never sent to an unverified socket. Multiple Ibudo SSH panes for the
same remote account therefore resolve to distinct helper sessions.

Helper replacement retains the interactive process generation's discovery locator and
atomically retargets its owner-only publication to the replacement's fresh ingress. It
may receive the process generation's channel secret through the authenticated primary
transport. The old ingress and helper session remain stale, and a report accepted by
the older helper cannot update the replacement generation.

Retargeting or helper identity replacement invalidates any helper-local receipt used
for unchanged-path suppression. The next prompt reports even when `$PWD` is unchanged,
and a receipt from the stale publication or session cannot suppress it.

This prevents arbitrary terminal bytes from becoming trusted cwd. It does not claim
to defend against a hostile process with the same remote user authority that can read
another process's memory or otherwise defeat owner-only isolation. That is the same
low-impact same-user boundary already accepted for remote-tool ingress.

## Report Protocol

After reporter authentication, the only added semantic method is:

```text
shell.cwd.report
  reporterInstanceID
  reportSequence
  shell
  path
```

Rules:

- The reporter request uses the existing versioned remote-tool ingress framing and is
  forwarded over the primary helper stdio transport.
- `reporterInstanceID` is fresh per hook activation, bounded, and opaque.
- `reportSequence` begins at zero and increases monotonically for that reporter.
- `shell` is exactly `bash` or `zsh`.
- `path` must be non-empty, absolute, valid UTF-8, free of NUL, and at most 4,096 UTF-8
  bytes.
- The hook reports its logical absolute `$PWD`; Ibudo does not resolve symlinks or
  require the path to remain present.
- Authority, host, user, and port are derived from the pane launch identity. The hook
  cannot supply or replace them.
- Unknown methods, extra fields, invalid paths, replayed or out-of-order sequences,
  oversized payloads, and stale sessions fail closed.
- A newer-sequence report from the current authenticated active reporter whose path
  fails validation is rejected and synchronously clears the prior live cwd because it
  proves that cwd is no longer current.
- Unauthenticated input, stale-session input, and replayed or out-of-order reports do
  not erase a newer valid report. They record only a bounded safe diagnostic fact.
- The remote helper returns a bounded helper-local receipt only after the current
  publication and helper session authenticate the reporter and the report is accepted
  into the primary helper's bounded outbound queue. The receipt grants no filesystem,
  command, app action, or local socket authority and does not claim local app projection
  or end-to-end delivery.
- The local app returns no latency-sensitive end-to-end response for this one-way
  method. App projection proceeds asynchronously over the existing primary helper stdio
  and remains subject to the current pane, process generation, capability generation,
  helper session, reporter instance, and report sequence checks.

The hook retries only on a later prompt. It adds no polling or background reconnect
loop. Each report has a 50-millisecond hard deadline covering only remote-local
discovery, challenge-response, helper-owned validation, and acceptance into the current
primary helper's bounded outbound queue. Queue refusal or failure to receive the
helper-local receipt before that deadline leaves the path unacknowledged for unchanged-
path suppression, so a later prompt retries it. A frame already accepted into the queue
may still reach and be accepted by the app after the reporter deadline. Protocol errors
remain bounded, and reporting prints no terminal output.

## Runtime Context And Binding

Use one live snapshot for accepted cwd:

```text
SSHRemoteCWDSnapshot
  paneContentID
  sshProcessGeneration
  capabilityConnectionGeneration
  remoteCapabilitySessionID
  reporterInstanceID
  reportSequence
  location
```

`location` remains the existing structured `RemoteLocation` with `scheme = ssh` and
reported trust. The runtime binding is not folded into a path string.

Acceptance requires all of the following to match the current runtime:

- owning pane content ID;
- interactive SSH process generation;
- capability connection generation;
- authenticated helper session ID;
- active reporter instance; and
- a newer report sequence.

The capability registry owns the live snapshot and stale-result rejection. Pane
projection may expose the current location and session summary for rendering, but
downstream remote operations must capture the complete runtime-bound context rather
than reconstructing authority from the displayed path.

Manual and profile panes use this exact contract. Their interactive OpenSSH config
semantics remain distinct, but neither has a different cwd trust path.

## Requested And Reported Cwd

`requestedRemoteCWD` remains static startup intent. It may describe where the user
wanted a fresh SSH pane to begin, but it is not evidence of the live remote shell cwd.

`reportedRemoteCWD` is live projection derived only from the current accepted
`SSHRemoteCWDSnapshot`.

Consequences:

- The trusted live SSH cwd provider uses only current reported cwd and never falls back
  to requested cwd when a report is absent.
- Requested cwd may remain visible as startup intent where explicitly labelled, but it
  cannot make the SSH cwd provider available.
- Separately, `terminal-context.06` may use typed, untrusted requested intent as its
  final fallback in the `nvim` -> `tmux` -> trusted remote shell -> requested cwd
  precedence without treating it as SSH.03 output or authenticated state.
- Remote cwd is never passed to local path, file, Git, process, or cwd services.

The current reported-over-requested convenience property must not remain the trust
decision used by remote consumers. Introduce an explicit trusted live projection so
callers cannot accidentally treat requested intent as authenticated state.

## Availability And Invalidation

The SSH cwd provider is available only while a current accepted report exists.

It is unavailable when:

- the capability generation has not authenticated a helper session;
- the server did not accept the environment variable;
- the integration hook is absent or unsupported;
- no valid report has arrived for the current session;
- a newer report from the current authenticated active reporter has an invalid path;
- the helper session is unavailable, degraded, replaced, or ended; or
- the pane or interactive process generation ended.

Unavailable state does not classify which remote setup step is missing because the
absence of a report cannot prove that cause.

Reconnect, accepted relaunch, launch-identity replacement, restore, helper/session
replacement, terminal end, and pane close synchronously clear the old reported cwd
before any new work begins. Late frames and callbacks are discarded.

A helper that later becomes ready does not invent HOME as shell cwd. The next valid
hook report makes cwd available. Capability failure or cwd unavailability never closes
or relabels the interactive terminal.

## Persistence And Restore

Persist only the existing static SSH launch identity, display label, permitted
requested startup context, and title metadata.

Do not persist or restore:

- reported remote cwd;
- cwd channel secret, discovery locator, or derived identifier;
- reporter instance or sequence;
- SSH process or capability generation;
- helper session ID, ingress path, socket, handshake, or report payload; or
- cwd availability or validation result.

Encoding a pane/session payload must strip live reported cwd even if an in-memory pane
currently has one. Legacy payloads containing `reportedRemoteCWD` decode compatibly but
discard it before runtime application.

A restored SSH pane keeps its manual/profile launch identity and requested startup
intent, starts fresh interactive and capability generations, and begins with remote cwd
unavailable. Only a fresh report from the restored pane's new helper session can make
it available.

## User-Visible Behavior

For the focused SSH pane, `ssh.03` adds one minimal remote-cwd segment to the existing
bottom `StatusBarView`. It shows:

- the current remote path when a trusted report is available; or
- `Remote cwd unavailable` when it is not.

Remote cwd stays separate from the pane title and local-path presentation and is never
formatted as a local path. The segment uses the existing help/accessibility treatment.
The unavailable state's help/accessibility text is:

```text
Configure Ibudo shell integration on the remote host to enable trusted cwd tracking.
```

Task documentation supplies the guarded Bash/Zsh source lines and the required
`AcceptEnv IBUDO_REMOTE_CWD_CHANNEL` server setting. Ibudo does not claim the server
setting was rejected, the hook is missing, or a particular shell is unsupported from
silence alone.

There is no automatic setup button, remote configuration mutation, trust dialog, or
new SSH profile field in this task. This task does not add a general breadcrumb,
header, or unrelated chrome system.

## Diagnostics And Privacy

Runtime traces may contain only:

- operation and transition;
- available or unavailable result;
- safe diagnostic code;
- shell category `bash`, `zsh`, or `unknown` after a valid report;
- bounded counts and duration; and
- existing opaque trace correlation.

They must exclude:

- remote path or path fragments;
- host, address, alias, username, port, profile ID, or launch options;
- channel secret, discovery locator, derived identifier, reporter ID, report sequence,
  session ID, or generation identity;
- ingress or helper paths;
- argv, environment, shell startup files, prompt text, terminal input/output, raw
  frames, payloads, stdout, or stderr.

Do not emit Activity Events for normal cwd changes. A visible user action that cannot
use remote cwd may reuse the existing bounded unavailable-event policy without adding
path data.

## Component Boundaries

| Component | Responsibility |
| --- | --- |
| Core contracts | Report validation, live snapshot identity, structured remote context, and non-persistence rules. |
| Interactive SSH launch | Generate the live channel secret and discovery locator and add the single `SendEnv` name without changing destination or remote-command semantics. |
| `ibudo-remote` bootstrap | Atomically supply guarded Bash/Zsh integration scripts from verified bundled content. |
| Remote reporter | Resolve the owning helper through the live discovery locator, authenticate it, send one bounded cwd report, and suppress an unchanged path only after a current helper-local queue-acceptance receipt. |
| Helper ingress | Allow only the reporter handshake and `shell.cwd.report`; validate and accept reports into the bounded outbound queue, then forward them asynchronously over primary helper stdio. |
| Capability registry | Bind reports to current pane/process/generation/session and reject stale work. |
| Pane projection | Publish or clear the current reported location for the owning SSH pane. |
| Terminal context resolver | Expose only current reported cwd as trusted SSH context and project clear unavailability otherwise. |
| Bottom status bar | Render the focused SSH pane's remote-cwd or unavailable segment with existing help/accessibility treatment. |
| Session persistence | Preserve requested intent and strip every live cwd/reporting field. |

Pure contracts and reducers belong in SwiftPM. Helper protocol/reporting behavior has
Go tests. App composition, projection, restore, and real terminal rendering remain in
the Xcode component/integration lanes.

## Required Safeguards And Optimization Boundary

Required safeguards:

- cryptographically random per-process channel secrets and unpredictable discovery
  locators;
- immediate removal of the exported variable after hook activation;
- owner and permission checks before reporter ingress use;
- challenge-response before accepting a reporter;
- strict payload, field, path, sequence, queue, and deadline bounds;
- current pane/process/generation/session checks at final projection;
- synchronous invalidation before replacement work starts;
- duplicate cwd suppression only after a current helper-local queue-acceptance receipt,
  plus a short fixed deadline scoped to remote-local work to protect prompt
  responsiveness; and
- redacted, path-free diagnostics.

These prevent defined spoofing, stale-state, resource, privacy, and interaction
problems. Background polling, broad shell support, caching, batching, and speculative
performance work remain out of scope until evidence requires them.

## Verification

### Pure contract evidence

- Absolute bounded UTF-8 paths are accepted; relative, empty, NUL-containing,
  oversized, malformed, replayed, and out-of-order reports are rejected.
- A current authenticated active reporter's newer invalid-path report clears the prior
  live cwd; unauthenticated, stale-session, replayed, and out-of-order input cannot
  clear a newer valid report.
- Authority always derives from launch identity, never reporter input.
- Manual and profile panes produce the same trusted context shape.
- Requested cwd never makes the trusted SSH provider available.
- Current pane, process generation, capability generation, session, reporter, and
  sequence must all match before projection.
- Replacement and end transitions clear the live snapshot and reject late reports.
- Codable/session projection strips reported cwd, channel authority, session, and
  generation while retaining permitted requested startup intent.

### Helper and shell evidence

- Go tests cover Bash/Zsh script generation, guarded activation, variable unsetting,
  replacement-aware unchanged-path suppression, stale-receipt rejection, exact owner
  discovery, owner/permission checks, reporter challenge-response, method allowlisting,
  field/path limits, sequence rules, remote-local deadlines, queue refusal, and
  unavailable behavior. They prove a receipt confirms bounded queue acceptance rather
  than app projection or end-to-end delivery.
- Hook fixtures prove existing Bash `PROMPT_COMMAND` and Zsh hook arrays remain
  composed rather than replaced.
- The reporter passes secret/path data through stdin and never argv, exported child
  environment, terminal output, or diagnostics.
- More than eight concurrent valid same-account sessions select only their owning
  helpers without a fixed concurrent-session cap.

### Runtime and controlled OpenSSH evidence

Use the existing controlled SSH fixture to prove:

- Bash and Zsh update cwd after `cd` for manual and profile panes and, when ingress is
  already ready, report initial cwd;
- activation with ready ingress accepts the initial attempt, while activation before
  ingress readiness stays unavailable without polling and accepts on the first prompt
  occurring after ingress becomes ready;
- the local OpenSSH child receives the channel value before launch and its argv excludes
  that value, while the remote session or shell receives it only when the server
  accepts it;
- missing `AcceptEnv`, missing hook, unsupported shell, a configured `RemoteCommand`
  that does not activate an instrumented supported shell, or unavailable capability
  leaves cwd unavailable while the terminal remains usable;
- arbitrary OSC 7 and title output never update trusted cwd;
- a second pane for the same host/account cannot update the first pane;
- helper/session replacement atomically retargets the retained discovery locator,
  clears cwd before a fresh report, selects only the replacement helper, and rejects
  the old ingress, session, frames, and helper-local receipts; the next prompt reports even
  when its path is unchanged;
- a newer invalid-path report from the current authenticated active reporter clears cwd,
  while unauthenticated, stale-session, replayed, and out-of-order input cannot erase a
  newer valid report;
- reconnect, launch-identity replacement, restore, terminal end, and pane close clear
  cwd and rotate live authority;
- requested startup cwd survives restore but never appears as trusted live cwd;
- helper degradation and reporter protocol failure do not affect interactive OpenSSH;
- controlled high-latency transport proves a supported destination whose round-trip
  time exceeds 50 milliseconds can enqueue within the remote-local deadline and project
  cwd asynchronously; if the reporter times out after enqueue, the app may still accept
  that frame while the hook leaves the path unsuppressed for a later prompt retry;
- traces, Activity Events, persistence, and failure output contain none of the excluded
  private fields; and
- controlled argv capture may contain the accepted launch identity and options, but
  proves that the channel secret, discovery locator, remote cwd or report payload, and
  reporter, session, or generation authority are absent from argv.

Swift/Xcode verification follows the repository's shared DerivedData,
`-enableCodeCoverage NO`, serial Xcode test, and repository-wide `file_length` rules.

## UI Verification Ownership

Automated evidence owns report provenance, stale rejection, context projection,
restore, unavailable-state selection, accessibility text, and privacy.

The user owns final live verification that:

- available remote cwd is readable and clearly remote;
- `Remote cwd unavailable` is understandable when setup is absent;
- cwd changes do not alter pane titles or appear as local paths;
- manual and profile panes behave consistently; and
- the Bash/Zsh hook does not noticeably delay or disturb the prompt.

Automated checks must not claim subjective UI or prompt-quality acceptance.

## Exit Criteria

`ssh.03` is complete only when:

- remote cwd is a structured remote context derived from an authenticated helper
  report;
- every accepted cwd binds pane, SSH process generation, capability generation,
  helper session, reporter, and sequence;
- manual-picker and profile-backed SSH panes use the same trust and projection path;
- requested startup cwd never masquerades as trusted live cwd;
- remote cwd never enters local filesystem or cwd consumers;
- missing setup, missing report, or capability failure produces clear unavailability
  without affecting terminal usability;
- arbitrary OSC 7, titles, prompts, and terminal output cannot update trusted cwd;
- reconnect, restore, helper/session replacement, launch-identity replacement,
  terminal end, and pane close invalidate stale cwd before new work begins;
- restore preserves static SSH intent while discarding live cwd and reporting
  authority;
- Bash/Zsh setup is documented and no remote shell or server file is edited
  automatically; and
- automated, controlled OpenSSH, privacy, and user-owned UI evidence pass.

Completion does not mark `ssh.04`, `file-preview.06`, `terminal-context.06`, or any
remote Files/tool task complete.

## Remaining Risks

- Some users cannot change `sshd` `AcceptEnv`; truthful unavailability is the chosen
  result rather than shell wrapping.
- Unsupported or uninstrumented nested environments may have a different cwd. SSH.03
  exposes the latest accepted cwd of the instrumented top-level shell only.
- A hostile process with the same remote user authority may defeat owner-only process
  isolation. This task does not claim a stronger remote-user boundary.
- Remote paths that are valid UTF-8 but no longer exist remain valid last-reported
  context; later filesystem operations own existence and permission errors.

## References

- `docs/specs/2026-06-02-ibudo-task-catalog.md`
- `docs/specs/2026-06-30-ibudo-ssh-01-design.md`
- `docs/specs/2026-06-30-ibudo-ssh-02-design.md`
- `docs/specs/2026-07-16-ibudo-ssh-09-design.md`
- `docs/specs/2026-07-21-ibudo-ssh-12-design.md`
- `docs/specs/2026-06-22-ibudo-storage-restore-03-design.md`
- `docs/architecture-decisions/14-app-shell-and-navigation-architecture.md`
- `docs/architecture-decisions/18-pane-identity-titles-indexes-and-terminal-metadata.md`
- `docs/architecture-decisions/32-ssh-pane-launch-identity-and-remote-capability-channels.md`
- `docs/architecture-decisions/34-openssh-owns-interactive-ssh-protocol-behavior.md`
- <https://man.openbsd.org/ssh_config#SendEnv>
- <https://man.openbsd.org/sshd_config#AcceptEnv>
- <https://code.visualstudio.com/docs/terminal/shell-integration>
- <https://sw.kovidgoyal.net/kitty/kittens/ssh/>
