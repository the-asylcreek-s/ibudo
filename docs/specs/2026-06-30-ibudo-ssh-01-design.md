# Ibudo SSH 01 Design

Date: 2026-06-30
Task: `ssh.01: SSH Architecture Boundary`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The catalog, completion tracker, architecture contracts, SSH ADR, completed
terminal/restore work, and local references answer the open questions. `ssh.01`
is a boundary task: it defines first-class SSH pane context, structured remote
cwd, system `ssh` ownership, helper ownership, remote Git limitation, and
downstream routing. It does not implement SSH panes, helper bootstrap, remote cwd
tracking, SFTP reads, remote file tree, remote Git, or terminal mux behavior.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `ssh.01`, `ssh.02`,
  `ssh.03`, `ssh.04`, `storage-restore.03`, and `hardening.05`.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed contracts,
  terminal lifecycle, terminal metadata, workspace restore, and pane restore.
- `docs/specs/2026-06-02-ibudo-product-boundary-contract-design.md`,
  `docs/specs/2026-06-02-ibudo-native-architecture-contract-design.md`, and
  `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md`.
- `docs/architecture-decisions/07-ssh-architecture.md` for the two-layer SSH
  model, helper states, config behavior, remote context, restore, and failure
  behavior.
- `docs/architecture-decisions/06-terminal-shell-integration.md`,
  `09-file-tree-and-file-preview-architecture.md`,
  `13-activity-log-and-diagnostics-architecture.md`,
  `20-data-model-and-storage-architecture.md`, and `23-testing-strategy.md`.
- `docs/specs/2026-06-13-ibudo-terminal-02-design.md`,
  `docs/specs/2026-06-18-ibudo-terminal-05-design.md`, and
  `docs/specs/2026-06-22-ibudo-storage-restore-03-design.md`.
- Current code around `PaneKind.sshTerminal`, terminal-like focus, action
  context projection, terminal runtime launch, session restore pruning, and
  shortcut contexts.
- Local references under `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`.

## Decision

Ibudo SSH has two separate layers:

```text
Ibudo SSH pane
  -> interactive terminal layer: system ssh in a Ghostty-backed terminal
  -> remote capability layer: app-owned helper/RPC channels
```

The interactive terminal layer is required for an SSH pane to be usable. It is
owned by system `ssh`, hosted through the same pane lifecycle model as local
terminals, and implemented by `ssh.02`.

The remote capability layer is optional for terminal usability. It provides
trusted remote cwd, file tree, file preview, command relay, and future remote
capabilities. Its implementation is split across later SSH/file tasks. Helper
failure must degrade remote-aware features, not break the terminal.

Ibudo must treat first-class SSH panes differently from local terminal panes
that happen to run `ssh`. GUI SSH creation and future `ibudo ssh <host>` create
Ibudo-owned SSH panes. Plain `ssh <host>` inside a local terminal remains a local
terminal pane.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| First-class SSH pane plus separate remote capability layer | Selected | Matches the catalog and ADR. It keeps terminal compatibility with OpenSSH while giving Ibudo structured context for remote panels. |
| Generic local terminal command detection | Rejected | It guesses from shell text, misclassifies ordinary terminal use, and cannot provide durable host/context ownership. |
| Implement helper, SFTP, remote cwd, and file tree now | Rejected | Those are downstream tasks. Doing them in `ssh.01` would hide the architecture boundary inside implementation. |

## Scope

Included:

- Define the first-class SSH pane context shape.
- Define structured remote cwd and remote path rules.
- Define system `ssh` as the interactive session owner.
- Define app-owned helper/SFTP boundaries separately from terminal PTY.
- Define SSH config discovery and final OpenSSH resolution boundaries.
- Define host-key, agent, and durable option boundaries.
- Define degraded state, diagnostics, restore intent, and remote Git limitation.
- Define how downstream tasks should route through completed terminal, pane,
  command, storage, diagnostics, and restore work.

Excluded:

- SSH terminal pane launch, host picker, command palette rows, menus, or runtime
  host view work. That is `ssh.02`.
- Remote cwd tracking. That is `ssh.03`.
- SFTP/file reads and helper-backed file tree data. That is `ssh.04` and
  `file-preview.06`.
- Remote Git operations.
- Browser proxying.
- Automatic upgrade of plain `ssh` commands in local terminals.
- Process restore, scrollback restore, command replay, or helper process restore.
- Terminal mux ownership or tmux-aware cooperation. That remains `hardening.05`
  or a future explicit task.

## SSH Pane Context

Do not overload `TerminalPaneContext` for SSH. Add a separate SSH context when
the implementation task needs storage/runtime types:

```text
SSHTerminalPaneContext
  hostIntent
  resolvedDisplayLabel
  resolvedSSHConfigSummary
  requestedRemoteCWD
  reportedRemoteCWD
  effectiveRemoteCWD
  remoteCapabilitySessionID
  remoteCapabilityState
  connectionState
  integrationHealth
  startupIntent
  titleMetadata
```

Rules:

- `PaneKind.sshTerminal` remains terminal-like for focus, command routing,
  sidebar follow behavior, and composer targeting.
- Local cwd fields are nil for SSH panes.
- Remote cwd fields use structured remote context, not local path strings.
- `titleMetadata` follows the same user-title override rule as local terminal
  panes, but SSH title updates must not be used as trusted remote cwd.
- The saved context identifies the intended SSH target and remote startup
  context. It never stores password, passphrase, private key contents, agent
  tokens, terminal output, or command text.

## Host Intent And SSH Config

`SSHHostIntent` should represent what the user asked for, not a reimplementation
of OpenSSH configuration:

```text
SSHHostIntent
  rawTarget
  configAlias
  userInputLabel
  requestedUser
  requestedHost
  requestedPort
  requestedIdentityFile
  requestedOptions
  hostKeyPolicy
  agentPolicy
```

Boundary rules:

- Ibudo may read `~/.ssh/config` and included files for host suggestions.
- The parser is best effort and never gates manual entry.
- OpenSSH performs final resolution and execution.
- A resolved summary may include display host, user, port, and alias, but Ibudo
  should not persist full resolved config or identity file contents.
- Password, passphrase, host-key, and MFA prompts belong in the interactive SSH
  terminal.
- Background helper channels must use noninteractive options so prompts do not
  hang invisibly.

Durable options are the user-visible connection intent. Ephemeral runtime
options are regenerated each launch.

| Option class | Examples | Persistence rule |
| --- | --- | --- |
| Durable identity | host, user, port, identity file path, explicit user-provided `-o` options | Persist if the user chose them or they came from a saved SSH pane intent. |
| Host-key policy | default OpenSSH behavior, explicit accept-new, strict, disabled only if the user requested it | Persist as policy; never silently force an opinionated default. |
| Agent policy | inherit, disabled, explicit forwarding allowed | Persist policy only. Resolve the current `SSH_AUTH_SOCK` at launch. |
| Ephemeral transport | `ControlPath`, helper socket paths, relay ports, temporary upload paths, resolved agent socket path | Do not persist. Recompute and tag ownership per launch/session. |

If a downstream task introduces ControlMaster or multiplexing for helper
channels, it must tag whether the socket is Ibudo-owned or user-owned. Ibudo may
clean up only Ibudo-owned sockets.

## Remote Cwd And Paths

Remote cwd is structured:

```text
RemoteLocation
  scheme = ssh
  authority
  path
  trust

RemoteAuthority
  hostIntentID
  displayLabel
  user
  host
  port

RemotePathTrust
  requested
  helperReported
  unavailable
```

Rules:

- Remote paths are absolute remote paths.
- UI may display `~`, but stored/protocol paths are absolute once known.
- `effectiveRemoteCWD` is `reportedRemoteCWD ?? requestedRemoteCWD` only when the
  source is trusted enough for the consuming surface.
- If no trusted cwd exists, remote-aware panels use helper home when available or
  show remote context unavailable.
- Plain OSC 7 or prompt titles from a remote shell must not retarget file tree or
  poison stored local cwd.
- Action context may expose a display string for commands, but internal services
  must receive typed remote context.

## Terminal Layer

`ssh.02` should launch the interactive session through system `ssh`:

```text
SSHTerminalLaunchRequest
  workspaceTabID
  paneContentID
  paneIndex
  hostIntent
  remoteStartupContext
  environment
  terminalProfileID
```

Terminal rules:

- The SSH pane uses the same pane-owned lifecycle as local terminals.
- SwiftUI/AppKit mounting must not own the SSH process.
- Close and process-exit behavior follows local terminal policy.
- The last-pane exit policy still applies.
- SSH panes restore as fresh connection candidates from saved context.
- A plain local terminal running `ssh` remains a local terminal for restore,
  metadata, Git, files, and actions.
- `ssh.02` may add an optional preflight/probe, but it must not make successful
  helper bootstrap a prerequisite for opening the interactive terminal.
- SSH failure classification should distinguish destination validation,
  transport failure, authentication/host-key prompt waiting in the terminal,
  timeout, remote nonzero helper exit, and local spawn failure.

## Remote Capability Layer

Remote capabilities are app-owned services, not terminal PTY parsing:

```text
RemoteCapabilitySession
  sessionID
  paneContentID
  hostIntent
  state
  helperVersion
  capabilities
  home
  lastTrustedRemoteCWD
```

Capability states:

```text
plainSSH
connecting
bootstrapping
ready
degraded
reconnecting
ended
```

Rules:

- A usable SSH terminal does not require a ready helper.
- The first task that implements remote capability startup should probe/bootstrap
  the helper in parallel with the interactive SSH session.
- Helper upload/install/update must leave any previous working helper untouched
  on failure.
- Helper stdio, probe, upload, cleanup, and later SFTP/RPC work use separate
  noninteractive SSH channels.
- Noninteractive failures should retain a bounded stderr tail for diagnostics
  after redaction.
- Right-sidebar follow panels use the focused SSH pane's capability session.
- Captured file tree/preview panes capture the capability session and root they
  were created with.
- If the helper dies, remote panels/actions become unavailable or degraded and
  the terminal remains alive.

`ssh.01` defines this boundary only. Filesystem RPC implementation belongs to
`ssh.04` and remote file UI belongs to `file-preview.06`.

## Remote Git Limitation

Day-one Git remains local.

When the focused terminal-like context is an SSH pane, Git surfaces must show a
clear remote Git unavailable state until a future remote Git service exists.
They must not:

- shell out through the interactive SSH terminal
- run ad hoc background `ssh git ...` commands
- treat remote cwd as a local repo path
- infer repo state from terminal output
- use helper filesystem RPC as a hidden Git transport

Preferred unavailable reason:

```text
Remote Git is not available for SSH panes yet.
```

## Restore Boundary

Persist SSH pane intent, not live connection state:

- host intent
- resolved display label
- remote startup context when trusted
- last known remote capability state summary
- title override and title metadata allowed by existing pane rules

Do not persist or restore:

- SSH process identity
- remote process state
- helper process identity
- scrollback
- command text
- passwords, passphrases, keys, agent tokens, or relay tokens

On app restore, a valid first-class SSH pane becomes a fresh connection
candidate. Missing or invalid SSH context keeps the pane as a failed/unavailable
SSH pane with diagnostics; it must not fall back to launching arbitrary `ssh`
inside a local terminal pane.

## Route Through Completed Work

- Use `PaneKind.sshTerminal` and terminal-like focus rules already in
  `IbudoCore`, `IbudoPaneRuntime`, and command contexts.
- Preserve `TerminalRuntimeRegistry` as the local terminal runtime owner. Add SSH
  launch support through a clearly named SSH terminal launch seam in `ssh.02`
  instead of overloading `LocalTerminalLaunchRequest`.
- Extend action context projection to carry typed remote context when SSH pane
  context exists. Until then, SSH panes must not project fake local cwd.
- Extend session payloads to carry `SSHTerminalPaneContext` separately from
  `TerminalPaneContext`.
- Update restore planning to accept `.sshTerminal` only after first-class SSH
  context exists. Unsupported SSH rows should remain pruned with diagnostics.
- Record Activity Events for user-visible SSH connect/disconnect/bootstrap
  failures and diagnostics traces for helper state transitions.

## Diagnostics

Activity events should use category `ssh` for:

- SSH connect started/succeeded/failed
- SSH disconnected
- helper bootstrap failed
- helper recovered
- `.ssh/config` parse warning
- remote capability unavailable after user-visible action

Runtime traces may include pane id, workspace tab id, host display label,
connection state, capability state, diagnostic code, and duration.

Diagnostics must not include terminal byte streams, command output, full SSH
argv when it may contain secrets, private key contents, passphrases, agent
tokens, relay tokens, or unbounded helper payloads.

## Testing Guidance

This spec is the `ssh.01` completion artifact once accepted and linked from the
completion tracker. Downstream implementation should add tests at the cheapest
reliable layer:

- Pure tests for `SSHHostIntent`, `RemoteLocation`, `SSHTerminalPaneContext`,
  state transitions, Codable payloads, and action-context projection.
- Parser tests for best-effort SSH config host discovery, including includes and
  unsupported directives.
- Runtime tests in `ssh.02` proving system `ssh` launch is pane-owned, closes
  through terminal policy, and does not affect local terminal metadata.
- Restore tests proving SSH panes restore as fresh connection candidates and
  never as generic local terminal commands.
- Capability tests in `ssh.03`/`ssh.04` proving helper failure degrades remote
  features while leaving the terminal usable.

Swift/Xcode verification for later implementation must follow the repo's shared
DerivedData and `-enableCodeCoverage NO` rules.

## Completion Evidence

`ssh.01` is complete when this design boundary is accepted and linked from the
task completion tracker:

- System `ssh` owns interactive terminal sessions.
- Remote cwd is defined as structured context.
- App-owned helper/SFTP responsibilities are separated from terminal PTY.
- Remote Git day-one limitation is explicit.
- Host-key, agent, and durable-vs-ephemeral SSH option policy is explicit.
- Downstream task ownership for `ssh.02`, `ssh.03`, `ssh.04`, `file-preview.06`,
  and `hardening.05` is explicit.
