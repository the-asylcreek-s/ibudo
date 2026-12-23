# SSH Architecture

Status: historical overview. The original design below is retained as decision
history and is not the current launch, authentication, lifecycle or relay contract.

## Current architecture

Managed SSH panes launch only from saved profiles. One private OpenSSH master belongs
to each terminal process generation and authenticates through its visible PTY. The
interactive session and background helpers reuse that connection. Bootstrap activates
remote shell integration without server `AcceptEnv` changes or user startup-file edits.
Verified installed artifacts may be reused; live sessions are always generation-bound.

The terminal remains distinct from remote capabilities. Helper readiness and accepted
authenticated cwd drive progress; process liveness alone does not establish Ready.
Failed sessions retain output and provide recovery controls. Plain `ssh` inside a
local terminal retains ordinary OpenSSH behavior and is not automatically upgraded.

Updated 2026-12-23: the server runs these connections and the remote helper. Saved
profiles are rows in the server's database, not the app-owned records that the original
design below describes.

Current contracts are owned by:

- [ADR 29](29-ssh-profile-storage-and-import.md): saved-profile storage and explicit import.
- [ADR 32](32-ssh-pane-launch-identity-and-remote-capability-channels.md): launch identity,
  owned transport, bootstrap, warm reuse, remote cwd, restore and diagnostics.
- [ADR 33](33-remote-tmux-and-nvim-tool-bridge.md): remote tool bridge and typed context.
- [ADR 34](34-openssh-owns-interactive-ssh-protocol-behavior.md): OpenSSH trust,
  authentication interaction, process evidence and failure recovery.
- ADRs 35 and 36: Keychain ownership and explicit profile-scoped secret insertion.

## Original design (historical)

The following describes the earlier proposal, including retired manual entrypoints
and superseded authentication, lifecycle and relay assumptions. It must not be used
to reintroduce those behaviors.

- SSH is a dedicated pane content type.
- SSH panes are not merely generic terminal panes running an arbitrary command.
- `ibudo ssh <host>` and the GUI SSH picker create Ibudo-owned SSH panes.
- Plain `ssh <host>` inside a terminal remains a normal SSH session and is not automatically upgraded.
- The interactive SSH terminal must remain usable even when enhanced remote features fail.
- Ibudo uses two SSH layers:
  - SSH terminal layer: system `ssh` running inside a Ghostty terminal surface.
  - Remote capability layer: `ibudo-remote`, a Go helper daemon started over SSH.
- `ibudo ssh` means the user explicitly wants Ibudo remote features, so helper bootstrap is attempted immediately.
- Remote file tree is day-one and uses `ibudo-remote`; it is not implemented through ad hoc per-operation SSH commands.
- Remote capability failure must not break the terminal.
- Remote-aware panels and actions must show explicit unavailable/degraded state when the capability layer is absent.

Layer model:

| Layer | Role | Required for usable SSH terminal |
| --- | --- | --- |
| SSH terminal layer | Interactive `ssh` process hosted in Ghostty | yes |
| Remote capability layer | cwd reporting, shell state, remote file tree, command relay, future browser proxying | no |

SSH entrypoints:

| Entry | Behavior |
| --- | --- |
| GUI SSH picker | Creates an Ibudo-owned SSH pane with helper bootstrap enabled |
| `ibudo ssh <host>` | Same as GUI, from CLI |
| Plain `ssh <host>` | Normal terminal SSH; no Ibudo helper, no remote file tree |

SSH pane model:

```text
SSHPaneContent
  paneContentId
  hostIntent
  resolvedSSHConfig
  terminalRuntimeHandle
  remoteCapabilitySession
  connectionState
  integrationHealth
```

Connection states:

| State | Meaning |
| --- | --- |
| `idle` | Pane intent exists, process not started yet |
| `connecting` | SSH process is starting/authenticating |
| `connected` | Interactive SSH terminal is usable |
| `disconnecting` | User/app is closing connection |
| `disconnected` | SSH process exited |
| `reconnecting` | User/app is reconnecting from saved intent |
| `failed` | SSH process failed before usable connection |

Remote capability states:

| State | Meaning |
| --- | --- |
| `plain_ssh` | Normal `ssh`; no Ibudo helper expected |
| `connecting` | Ibudo-owned SSH pane created; interactive SSH starting |
| `bootstrapping` | Probing, installing, or starting helper |
| `ready` | Helper `hello` passed required capabilities |
| `degraded` | SSH pane alive, helper unavailable |
| `reconnecting` | Restarting helper context |
| `ended` | SSH pane ended |

SSH config behavior:

- Manual SSH input continues to rely on OpenSSH semantics and may use native SSH config.
- Structured Ibudo profiles are app-owned SQLite records and launch with isolated,
  typed OpenSSH options.
- `~/.ssh/config` and included files are explicit import sources, not the live profile store.
- Import is all-or-nothing per supported `Host` block and never mutates source files.
- Manual host entry remains available when import cannot represent a block.
- `ibudo ssh <host>` accepts anything OpenSSH accepts; structured import is not a
  gatekeeper for manual SSH.
- Password, passphrase, and host-key prompts surface through the interactive SSH terminal.
- Background helper channels use non-interactive SSH options so prompts do not hang invisibly.

ADR 29 defines profile storage and import. ADR 30 defines credential-assisted
authentication. ADR 31 defines host trust and administrator-prompt assistance.

Helper implementation:

| Area | Decision |
| --- | --- |
| Binary | `ibudo-remote` |
| Language | Go |
| Production distribution | Embedded helper binaries in the app bundle |
| Dev fallback | Optional local Go build behind explicit env/config |
| Install path | `~/.ibudo/bin/ibudo-remote/<app-version>/<os>-<arch>/ibudo-remote` |
| Transport | Newline-delimited JSON-RPC over `serve --stdio` |
| Day-one capabilities | `fs.home`, `fs.list`, `fs.stat`, `fs.read` |

Helper install/update rules:

- Probe remote OS, arch, and HOME before install.
- Reuse helper only after `hello` confirms version and required capabilities.
- Upload bundled helper to a temp path, `chmod 755`, then atomically move into place.
- Failed upload must leave the previous helper untouched.
- Newer helper may be reused only if required capabilities are present.
- After successful install/reuse, delete stale helper versions under `~/.ibudo/bin/ibudo-remote`.
- Keep the current version, active helper paths, and one previous successful version.
- Cleanup failure is non-fatal and recorded in diagnostics.

Helper `hello` response:

```json
{
  "id": 1,
  "ok": true,
  "result": {
    "name": "ibudo-remote",
    "version": "0.1.0",
    "protocol_version": 1,
    "os": "linux",
    "arch": "arm64",
    "home": "/home/asyl",
    "cwd": null,
    "capabilities": ["fs.home", "fs.list", "fs.stat", "fs.read"]
  }
}
```

Filesystem RPC:

| Method | Purpose |
| --- | --- |
| `fs.home` | Return remote home directory |
| `fs.list` | List a directory for the file tree |
| `fs.stat` | Fetch metadata for one path |
| `fs.read` | Read file content for preview |

Filesystem protocol rules:

- Paths are absolute remote paths. The UI may display `~`, but the protocol does not send `~`.
- `fs.list` returns directories first, then files, sorted case-insensitively by name.
- `fs.read` accepts `offset` and `max_bytes`.
- `fs.read` returns UTF-8 text when valid and metadata-only binary responses otherwise.
- `fs.stat` returns `file`, `directory`, `symlink`, or `other`.
- Errors use stable codes: `not_found`, `permission_denied`, `not_directory`, `is_directory`, `too_large`, `invalid_path`, `unsupported_encoding`, `internal_error`.

Remote context behavior:

- Remote cwd and shell activity come from Ibudo-installed remote integration.
- If the helper is unavailable, remote cwd/activity are unavailable, not guessed.
- File tree can show remote content only when the helper is ready.
- Helper `hello.home` is the initial remote file tree root when no trusted cwd is known.
- When trusted remote cwd arrives, the right sidebar file tree follows the focused SSH pane unless the user manually changed the tree root.
- File tree panes capture their helper/session/root at creation and do not follow focus.
- Git sidebar remains local unless backed by remote capability APIs.
- Remote Git support requires explicit remote operations through the capability layer.
- Browser proxying is deferred, but the architecture must leave room for a future cmux-style proxy.
- Plain OSC 7 from arbitrary remote shell must not retarget file tree.

Helper lifecycle:

- Start the interactive SSH terminal immediately.
- Probe/bootstrap `ibudo-remote` in parallel over a separate SSH exec channel.
- One helper connection is owned by one Ibudo SSH pane/session initially.
- Right sidebar panels use the focused SSH pane's helper connection.
- Open-as-pane surfaces capture the helper/session they were created for.
- If helper dies, the SSH pane stays alive and remote context becomes unavailable.
- Reconnect restarts helper/bootstrap for the owning SSH pane.
- Terminal exit stops the helper connection and relay.

Background SSH channel rules:

| Channel | Purpose | Behavior |
| --- | --- | --- |
| Interactive pane | User shell | User config/options, TTY allocated normally |
| Probe/bootstrap exec | OS/arch/HOME/install/hello | `BatchMode=yes`, `RequestTTY=no`, short timeout |
| Helper stdio | Long-lived JSON-RPC | `RequestTTY=no`, no invisible prompts |
| Upload | Copy helper binary | `scp`/`sftp` with same host/port/identity/options |
| Cleanup | Remove stale helper versions | Non-fatal, batch SSH |

CLI relay:

- Remote CLI relay is day-one.
- Bootstrap installs `~/.ibudo/bin/ibudo` on the remote host.
- Relay is session-scoped and targets the owning workspace tab and SSH pane.
- Day-one remote commands: `ibudo notify`, `ibudo context`, `ibudo ping`, `ibudo version`.
- Relay uses a reverse-forwarded local loopback endpoint with per-session auth.
- Remote host never receives direct access to the local app socket.
- Token metadata lives under `~/.ibudo/relay/<session-id>.json` with `0600` permissions.
- Relay commands are allowlisted and recorded in diagnostics.

Restore behavior:

- Persist SSH pane intent, not live connection.
- On app restore, recreate the SSH pane and reconnect only according to configured restore behavior.
- Restore should keep host, resolved display label, startup directory if known, and remote capability status history.
- Do not promise live remote process restore.

Failure behavior:

- SSH terminal failure is pane-level failure.
- Remote capability failure is feature-level degradation.
- A connected SSH terminal with failed capability layer remains a valid pane.
- Panels/actions that require remote context must show an explicit unavailable reason.
- Activity log should record SSH connection failures, remote capability failures, reconnect attempts, and capability recovery.

Reference lessons:

- Zed treats SSH as a managed transport, using `ssh -G`, ControlMaster reuse, askpass prompts, platform/shell probing, and remote binary upload.
- Warp separates interactive SSH usability from enhanced remote-server features.
- Warp models remote server setup with explicit states: checking, installing, updating, initializing, ready, failed, unsupported.
- Warp disables or loads remote-aware UI based on whether a remote server is active.
- cmux's remote daemon is outside the terminal keystroke hot path and handles proxy/RPC/session coordination separately.
- cmux shows that robust remote browser/proxy support belongs in a separate capability layer, not in ad hoc SSH terminal parsing.
