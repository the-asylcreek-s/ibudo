# Ibudo SSH 02 Design

Date: 2026-06-30
Task: `ssh.02: SSH Terminal Pane`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The catalog, completion tracker, `ssh.01`, completed pane/terminal/restore work,
current code, and local references answer the remaining questions. `ssh.02`
should add first-class SSH terminal panes that launch system `ssh` through the
same pane-owned lifecycle as local terminals. It should not build helper/SFTP,
trusted remote cwd tracking, remote Git, paste/composer targeting, SSH profile
management, automatic local-terminal `ssh` detection, or mux ownership.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `ssh.02`, `ssh.03`,
  `ssh.04`, `storage-restore.03`, and `hardening.05`.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed `ssh.01`,
  terminal, pane, command, workspace, and restore prerequisites.
- `docs/specs/2026-06-30-ibudo-ssh-01-design.md` and completion evidence.
- `docs/architecture-decisions/07-ssh-architecture.md`,
  `04-pane-content-lifecycle.md`, `06-terminal-shell-integration.md`,
  `13-activity-log-and-diagnostics-architecture.md`,
  `18-pane-identity-titles-indexes-and-terminal-metadata.md`,
  `23-testing-strategy.md`, and `26-user-managed-workspaces.md`.
- Completed specs for `terminal.02`, `terminal.05`, `storage-restore.03`,
  `command-system.03`, `terminal.04`, `settings-keymaps.05`, and workspace
  persistence.
- Current code around `PaneKind.sshTerminal`, terminal-like focus, action
  contexts, `TerminalRuntimeRegistry`, `TerminalRuntimeBootstrap`,
  `PaneContentRenderer`, session payloads, restore planning, and Activity Events.
- Local references under `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`.

## Decision

Implement `ssh.02` as a first-class SSH terminal layer:

```text
New SSH pane action / picker
  -> SSHHostIntent
  -> PaneKind.sshTerminal + SSHTerminalPaneContext
  -> SSHTerminalLaunchRequest
  -> TerminalRuntimeRegistry.prepareSSHTerminal(...)
  -> Ghostty-backed terminal host running system ssh
  -> existing focus, close, exit, trace, and restore policy
```

The SSH process is interactive and owned by system `ssh`. Ibudo owns pane
identity, launch intent, app focus, lifecycle, restore context, diagnostics, and
the distinction between SSH panes and local terminals that happen to run `ssh`.

`ssh.02` should extend the existing terminal runtime instead of adding a separate
remote-runtime stack. SSH panes use the same AppKit host, registry identity,
focus bridge, close confirmation policy, process-exit routing, and host repair
behavior as local terminals, with SSH-specific launch input and SSH-specific
context.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| First-class SSH pane with SSH-specific context and launch seam | Selected | Matches `ssh.01`, keeps pane/context ownership typed, and reuses the proven terminal lifecycle without pretending SSH cwd is local cwd. |
| Local terminal pane that starts `ssh <host>` | Rejected | It cannot satisfy first-class pane context, restore, action-context, or remote/local distinction. It also risks misclassifying terminal metadata. |
| Build helper, SFTP, remote cwd, and profile management now | Rejected | Those are downstream tasks and would blur the `ssh.02` exit criteria. |
| Use Ghostty `+ssh` wrapper as the primary model | Deferred | It may be useful later for shell integration, but `ssh.02` should depend only on system `ssh` behavior that OpenSSH owns. |

## Scope

Included:

- Add durable SSH pane contracts in core: host intent, display label, optional
  startup remote context, connection state, title metadata, and restore intent.
- Store SSH context separately from `TerminalPaneContext`.
- Add an SSH launch request and registry method instead of overloading
  `LocalTerminalLaunchRequest`.
- Launch `/usr/bin/ssh` or the resolved system `ssh` executable as argv, not a
  shell string.
- Add the minimum user-facing creation path: a payload-free action that opens a
  manual-entry picker, plus a direct create action that requires an SSH host
  payload.
- Render SSH panes with the same terminal host used by local terminal panes.
- Route SSH focus through existing terminal-like focus and command contexts.
- Route close and process exit through existing terminal close/exit policy.
- Persist valid SSH pane context and restore SSH panes as fresh connection
  candidates.
- Prevent local terminal metadata logic from writing local cwd for SSH panes.
- Record bounded SSH traces and Activity Events for launch, exit, invalid
  context, and launch failure.
- Add focused tests at the cheapest reliable layer.

Excluded:

- `ssh.03` trusted remote cwd tracking.
- `ssh.04` helper bootstrap, helper install/update, SFTP, and filesystem RPC.
- `file-preview.06` remote file tree and remote preview UI.
- Remote Git, remote ports, and browser proxying.
- `command-system.04` or `command-system.05` CLI entrypoints.
- Composer and snippet paste retargeting. Those stay with `composer.02` and
  `composer.03`.
- Automatic upgrade of plain `ssh` commands in local terminal panes.
- SSH profile manager, rich SSH sidebar, credential storage, keychain flows, or
  persistent secrets.
- ControlMaster, tmux, hidden terminal backends, live process restore, scrollback
  restore, command replay, or mux ownership.

## Data Contracts

Add SSH contracts near the existing pane/terminal context contracts:

```text
SSHHostIntent
  rawHost
  configAlias
  requestedUser
  requestedHost
  requestedPort
  requestedOptions
  hostKeyPolicy
  agentPolicy

SSHTerminalPaneContext
  hostIntent
  resolvedDisplayLabel
  requestedRemoteCWD
  reportedRemoteCWD = nil in ssh.02
  remoteCapabilitySessionID = nil in ssh.02
  remoteCapabilityState = notStarted in ssh.02
  connectionState
  titleMetadata
  startupIntent = ssh_session
```

Rules:

- `PaneContentRecord` should carry `sshTerminalContext` separately from
  `terminalContext`.
- `PaneKind.sshTerminal` remains terminal-like.
- SSH panes have no `TerminalPaneContext` and project no local cwd.
- `requestedRemoteCWD` may exist only as structured remote startup intent. It is
  not a trusted live cwd report.
- `reportedRemoteCWD` stays nil until `ssh.03`.
- `remoteCapabilityState` records that no helper session has started yet.
  `ssh.02` does not start a helper.
- Title metadata follows the same precedence as local terminal panes:
  user override, then accepted program title, then fallback title.

Remote location values should be typed, even if most fields stay nil in
`ssh.02`:

```text
RemoteLocation
  scheme = ssh
  authority
  path
  trust
```

The path is remote data and must never be passed to local cwd consumers.

## Creation Path

`ssh.02` needs one usable creation path, not a full profile manager.

Add a stable action such as:

```text
ssh.open_new_pane_modal
payload: none

ssh.new_pane
payload:
  host: string
  user: string?
  port: number?
```

Behavior:

- `ssh.open_new_pane_modal` opens the manual-entry picker and is the
  payload-free command palette/keymap action.
- `ssh.new_pane` with a valid host payload creates the SSH pane directly.
- `ssh.new_pane` without a host payload fails action validation before creating
  a pane. The picker submits `ssh.new_pane` only after the user enters a host
  such as `host`, `user@host`, or a config alias.
- The picker may offer best-effort `~/.ssh/config` host suggestions if that is
  cheap, but suggestions are not required for `ssh.02` completion.
- Manual entry remains available even if config parsing fails.
- Creation uses existing workspace tab and pane-operation paths. It must not
  bypass `WorkspaceTabStore`, Bonsplit adapter mappings, action dispatch,
  session mutation policy, or focus projection.
- The new SSH pane becomes focused and updates
  `lastFocusedTerminalLikePaneContentID`.

Fallback title:

```text
ssh <resolvedDisplayLabel>
```

If a host is invalid, the action fails before creating a pane and records a
bounded diagnostic. Do not rewrite or silently sanitize the host into a
different host.

## SSH Argv And Validation

SSH launch must build argv directly:

```text
ssh executable
  structured options
  host
```

Rules:

- Do not execute SSH through `/bin/sh -c`.
- Do not persist passwords, passphrases, private key contents, agent tokens, or
  full resolved OpenSSH config.
- Let OpenSSH perform final config resolution.
- Support config aliases by passing the host value to system `ssh`.
- Optional user, port, and explicit options are argv fields, not string
  interpolation.
- Reject option-injection shapes, such as a host that would be interpreted as
  an SSH option, unless implementation verifies a safe OpenSSH argv separator.
- Keep host-key, password, passphrase, MFA, and agent prompts inside the
  interactive terminal.
- A missing SSH executable is a pane/action failure with an Activity Event.

`ssh.02` may read `~/.ssh/config` for suggestions and display labels. It must not
block manual launch when the parser cannot understand an entry.

## Runtime

Extend `IbudoTerminalRuntime` with an SSH launch seam:

```text
SSHTerminalLaunchRequest
  workspaceTabID
  paneContentID
  paneIndex
  hostIntent
  argv
  environment
  profileID
  effectiveConfiguration
```

Add a named registry method:

```text
TerminalRuntimeRegistry.prepareSSHTerminal(request)
```

The implementation may share most internal handle logic with local terminals,
but public contracts should keep local and SSH requests distinct.

Runtime rules:

- Registry identity remains `PaneContentID`.
- Preparing is idempotent for the same live SSH pane.
- Moving, splitting, tab switching, maximizing, hiding, and SwiftUI remounting
  do not recreate or destroy the SSH process.
- SSH panes use the same terminal host view and focus bridge as local terminals.
- Host repair must treat `.sshTerminal` as terminal-hosted content.
- User close asks the same runtime close policy used for local terminals.
- Process exit does not ask for confirmation and follows `TerminalExitRouter`.
- Last-pane exit follows `terminal.when_last_pane_exits`; `new_terminal`
  replacement creates the same fresh local terminal fallback that local terminal
  exit uses.
- Runtime traces must identify `paneKind = sshTerminal`.

Connection state should be small:

```text
idle
connecting
connected
disconnecting
disconnected
failed
```

`ssh.02` does not need to prove authenticated remote readiness. A terminal that
is running system `ssh` and showing OpenSSH prompts/errors is a launched SSH
session for this task.

## Metadata And Action Context

SSH pane metadata must not poison local cwd.

Rules:

- `ActionContextSnapshot.focusedPane.localCWD` is nil for SSH panes.
- `ActionContextSnapshot.lastTerminalLikePane.localCWD` is nil when the last
  terminal-like pane is SSH.
- `remoteCWD` remains nil unless the pane has typed requested remote startup
  context. It must not be a local path string.
- Local cwd reports from Ghostty/libghostty are ignored for SSH panes in
  `ssh.02`, or routed only to an SSH-specific policy that does not publish local
  cwd.
- Program title reports may update SSH title metadata through the same title
  policy and user-title override rule as local terminals.
- Git, file, and cwd-dependent panels must see remote/unavailable context rather
  than a fake local cwd.

This preserves the current `sshPane` and `terminalPane` command/key context
layering while preventing local path consumers from using remote state.

## Restore

Extend session payloads to persist SSH pane context:

```text
SessionPanePayloadV1
  terminalContext
  sshTerminalContext
```

Restore rules:

- Valid `.sshTerminal` rows with valid `sshTerminalContext` are restorable
  terminal-like panes.
- A restored SSH pane launches a fresh system `ssh` session from saved intent.
- Restore does not recover the old SSH process, helper process, scrollback,
  command text, remote process state, auth prompts, or remote cwd report.
- Invalid or missing SSH context keeps the pane as failed/unavailable and
  records diagnostics. It must not fall back to a generic local terminal running
  a reconstructed `ssh` command.
- Plain `ssh` commands inside local terminal panes remain local terminal panes.
- Session restore startup preservation should cover SSH restore launch side
  effects the same way it covers local terminal launch side effects.

`storage-restore.03` already defines the restore application path. `ssh.02`
should extend that path rather than creating a second restore bootstrap.

## Diagnostics

Runtime traces:

```text
ssh.lifecycle.prepare
ssh.lifecycle.started
ssh.lifecycle.failed
ssh.lifecycle.exit
ssh.lifecycle.close
ssh.restore.launch
ssh.restore.context_invalid
ssh.restore.launch_failed
```

Activity Events:

| Event | Category | Status |
| --- | --- | --- |
| SSH launch failed before process start | `ssh` | `failed` |
| SSH context invalid on restore | `ssh` | `failed` |
| Restored SSH launch failed | `ssh` | `failed` |
| SSH process exited outside user close | `ssh` or `terminal` | `succeeded` or `failed` |

Diagnostics may include pane ID, workspace tab ID, display label, host alias,
port, connection state, diagnostic code, and duration.

Diagnostics must not include terminal byte streams, full command output, raw SSH
argv when options may contain secrets, private key contents, passphrases,
passwords, agent tokens, relay tokens, or unbounded stderr.

## Route Through Completed Work

- Use `PaneKind.sshTerminal` and existing terminal-like focus rules.
- Use `ActionContextDeriver` layering where SSH panes activate both `sshPane`
  and `terminalPane`.
- Use `ActionDispatcher`, command palette metadata, and session-mutating action
  side effects for creation.
- Use `WorkspaceTabStore` and Bonsplit adapter paths for pane creation, focus,
  close, split, move, and layout reconciliation.
- Use `TerminalRuntimeRegistry` and the existing terminal host view for runtime
  ownership.
- Use `TerminalExitRouter` for process exit.
- Use existing terminal key/clipboard behavior only where it already applies to
  terminal-hosted panes. Paste/composer/snippet targeting remains later scope.
- Use session payloads, `SessionRestorePlanner`, `RuntimeLaunchBootstrap`, and
  startup preservation from completed restore work.
- Use existing Activity Event and runtime trace redaction.

## Testing And Evidence

SwiftPM/core tests:

- `SSHHostIntent` validation and Codable behavior.
- SSH argv builder uses argv fields and rejects option-injection targets.
- `SSHTerminalPaneContext` Codable and title precedence.
- `PaneContentRecord` keeps `terminalContext` nil and `sshTerminalContext`
  non-nil for SSH panes.
- Action context projection sets SSH `localCWD` nil and preserves terminal-like
  focus.

Pane/runtime tests:

- Creating an SSH pane updates focused pane and last terminal-like pane.
- `PaneContentRenderer` renders a terminal host for `.sshTerminal`.
- Host repair includes `.sshTerminal`.
- `TerminalRuntimeRegistry.prepareSSHTerminal` is idempotent by pane ID.
- SSH close uses the same confirmation path as local terminal close.
- SSH process exit routes through `TerminalExitRouter`.
- Last-pane SSH exit follows `terminal.when_last_pane_exits`.

Storage/restore tests:

- Session payloads persist `sshTerminalContext`.
- Restore planner accepts valid `.sshTerminal` rows and rejects invalid context
  with diagnostics.
- Restored SSH panes launch fresh through the SSH launch seam.
- Plain local terminal panes running `ssh` are not upgraded.
- Invalid restored SSH context never becomes a generic local terminal command.

Runtime acceptance:

- Automated tests should prove the adapter is asked to launch system `ssh` with
  structured argv.
- If a safe reachable SSH host is available, verify a real pane can connect or
  reach an interactive OpenSSH prompt.
- If no reachable host is available, verify a launch attempt to a controlled
  invalid host uses system `ssh`, remains pane-owned, records failure/exit
  correctly, and leaves no stale runtime handle.

Verification should use repo `just` recipes, shared DerivedData, serial Xcode
execution, and `-enableCodeCoverage NO`.

## Completion Evidence

`ssh.02` is complete when:

```text
SSH pane can launch a system ssh session.
SSH pane closes and restores as fresh context.
Local terminal metadata logic does not misclassify remote cwd as local cwd.
Exit and close behavior matches terminal policy.
```

Implementation notes must also confirm:

- SSH panes are first-class `.sshTerminal` panes, not local terminal command
  panes.
- No helper/SFTP, remote cwd tracking, remote Git, browser proxying,
  ControlMaster, tmux/mux, process restore, scrollback restore, command replay,
  SSH profile manager, credential storage, composer/snippet paste retargeting, or
  CLI control contract was added.
- Restore routes through the completed workspace-shaped restore path.
- Diagnostics are bounded and redacted.
