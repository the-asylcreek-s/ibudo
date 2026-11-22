# IBD-141 Add and connect to a remote Mac

**Goal** — Add a Mac from a local SSH profile, show its connection in Settings, and recover automatically after an outage.

**Architecture** — The local Go server owns the saved list, SSH children and readiness checks. The Swift app manages them through the local host service and gives IBD-140 a private Unix socket for each verified remote installation.

**Stack** — Go, OpenSSH stream-local forwarding, NDJSON, SwiftUI and AppKit.

**Spec** — [Mac-to-Mac remote servers](../specs/2026-11-23-ibudo-remote-servers-design.md). Source baseline is `8c6d897b`. The design commit adds documentation only. Commands below are implementation and acceptance checks.

## Director amendments (2026-11-23)

These override anything below that disagrees. The aim is the simplest thing that adds a Mac, shows its state and reconnects.

1. **Use the owner's normal SSH configuration.** Do not pass `-F /dev/null`. SSH panes already run without it (`TerminalServer/ssh_argv.go:12`), so a profile that opens a pane with key login must also work as a server connection, including host aliases, `IdentityAgent` and `ProxyJump` from `~/.ssh/config`. Force only what a background connection needs on the command line: `-nNT`, `BatchMode=yes`, `ControlMaster=no`, `ControlPath=none`, `PermitLocalCommand=no`, `ForwardAgent=no`, `ForwardX11=no`, `ExitOnForwardFailure=yes`, `ServerAliveInterval=15`, `ServerAliveCountMax=3`, `StreamLocalBindMask=0177`, `ConnectTimeout`, and the `-L`. Leave host-key policy to the profile and the user's config; `BatchMode=yes` already fails closed on an unknown key. Do not use `ClearAllForwardings` (it would clear the `-L`).
2. **Two tasks, split differently.** 141a is everything in Go plus `PROTOCOL.md`. 141b is Swift (service client, Settings, sheets, palette) and starts after 141a merges. Handing a verified endpoint to the app's per-server connection is IBD-140/142 work; 141b only shows state.
3. **`servers.add` is synchronous.** Payload `{profileID}`. It runs connect → find server → check version under a 25 s limit and returns the saved row, or a service error whose code names the failed step. Closing the request connection cancels the attempt. Drop transient rows, `pendingAdds`, `servers.cancelAdd`, the ten-minute expiry, client-chosen add IDs and `expectedProfileRevision`. The Add sheet shows the three steps and marks the failed one from the error code.
4. **No child-runner mode.** The daemon starts `ssh` in its own process group, kills the group on Retry, Remove, failure and graceful shutdown, and removes the attempt directory. Orphans after a daemon SIGKILL are accepted for now; do not add the parent-lifetime pipe, attempt locks or directory reclaim.
5. **Small reason set.** `profile_missing`, `host_key`, `key_login_required`, `ssh_failed`, `server_not_running`, `version_mismatch`, `identity_mismatch`, `duplicate_server`, `connection_lost`, `registry_unavailable`. Map anything unclear to `ssh_failed`. Drop the Applications-folder evidence and wrong-user diagnosis. Never return raw `ssh` output.
6. **Keep the `directOwnerGUI` gate** on `servers.add`, `servers.retry` and `servers.remove`. `servers.list` is readable by any peer.
7. **Palette.** Add only **Add Server…**. No **Reconnect Server…**.
8. **Tests.** Cover argv, discovery output parsing, registry file round trip, add/retry/remove and reconnect with a fake transport, and the wire probe against a fake listener. Skip the fake-clock matrix, SIGKILL fixtures and anything that only restates the code.
9. **Commits.** Commit after each numbered step on the worktree branch, conventional format, no attribution.
10. **The remote socket path mirrors the local one.** Discovery looks for the local server's own socket path, relative to home, under the remote home. A debug build (`IbudoDebug`) therefore finds the other Mac's debug server and never its production server. If the local socket is not under the local home, use `Library/Application Support/Ibudo/server/server.sock`. This replaces the fixed path in the body and the IBD-145 note about namespaces.

## 1. Decisions

| Use | Alternative and cost |
| --- | --- |
| A versioned `remote-servers.json` beside the local server socket. Store profile UUID, display name, remote installation ID and stable row UUID. | SQLite would require a Swift migration and an updated Go schema expectation. Profiles still come from the existing database. The server already writes private state atomically in `TerminalServer/host_storage.go:61` and checks the schema in `TerminalServer/host_storage.go:18`. |
| A dedicated foreground OpenSSH child per remote. Reuse the profile argv builder's connection fields and owner environment. | A managed pane owns its SSH master and kills it when the pane closes (`TerminalServer/ssh_connection_command.go:93` and `:102`). |
| Use the saved profile as the complete destination configuration and require a verified host key before adding. | Implicit OpenSSH config can introduce extra forwards, local commands or prompts. Automatic host-key acceptance would weaken first contact. The importer already maps explicit `HostName` and connection options into saved profiles (`IbudoServices/SSH/OpenSSHConfigImporter.swift:350`). |
| Discover the remote account's home and socket with a short read-only SSH exec per attempt, then open the tunnel. | Assuming `/Users/<name>` breaks custom homes. The remote `server.info.home` field is available only once the absolute socket is reachable (`TerminalServer/host_services.go:116`). |
| Go probes and pins. Swift consumes verified endpoints and validates the pin again when creating its IBD-140 connection. | Swift-only probing would tie readiness to the GUI. `ServerServiceClient.handshake(expectedServerID:)` already checks the installation (`IbudoServices/Server/ServerServiceClient.swift:22` and `:55`). |
| Show the wire protocol version and optional build fingerprint. Compatibility means equal terminal protocol and a valid host-service handshake. | Matching build fingerprints would reject different builds speaking the same protocol. Current `hello` carries a fingerprint and protocol number, with no app release version (`TerminalServer/main.go:645`, `TerminalServer/service.go:18`). Release-version metadata belongs with IBD-145. |
| Two ordered implementation tasks, Go and protocol first, then Swift and Settings. | A single task would couple transport failures to UI debugging. The first task can prove add, pin, retry, remove and long-poll updates on the wire before the GUI exists. Commit only if explicitly requested. |

### OpenSSH arguments

Extract the common destination options from `sshProfileArguments` without changing its pane output (`TerminalServer/ssh_argv.go:12`). The following lines show argument tokens. Pass them directly to `exec.Cmd`, with the entire `-L` value as one argument.

~~~text
/usr/bin/ssh -nNT -S none -F /dev/null
  -o ControlMaster=no -o ControlPersist=no -o ForkAfterAuthentication=no
  -o BatchMode=yes -o PreferredAuthentications=publickey
  -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no
  -o StrictHostKeyChecking=yes -o UpdateHostKeys=no
  -o ForwardAgent=no -o ForwardX11=no -o PermitLocalCommand=no
  -o AddKeysToAgent=no -o LogLevel=ERROR
  -o ConnectionAttempts=1 -o ConnectTimeout=<profile seconds clamped to 1–10, default 10>
  -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3
  -o StreamLocalBindMask=0177 -o StreamLocalBindUnlink=no
  -L <absolute-local.sock>:<absolute-remote.sock>
  [-l <user>] [-p <port>] [-i <file> ...]
  [-o IdentitiesOnly=<value>] [-o ProxyCommand=<value>]
  [-o UserKnownHostsFile=<existing builder's quoted value>]
  -- <profile.Address>
~~~

- Discovery uses the same options and target, replacing `-nNT` with `-nT`, dropping `-L` and the listener-specific options, and appending one fixed read-only remote command argument. Set an outer 15-second discovery limit and a separate 15-second tunnel readiness limit. The SSH connect timeout alone does not bound proxy or command execution.
- Preserve the saved username, port, identity file order, `IdentitiesOnly`, `ProxyCommand` and known-hosts path. Standard OpenSSH identity and known-hosts file defaults apply when those fields are absent. An alias that only resolves through `~/.ssh/config` needs an imported or fully specified profile. Skip pane environment options, `LocalCommand` and profile log-level settings. An explicit interactive profile can still succeed with a usable key. Never follow stored password or passphrase links.
- Reuse `sshOwnerEnvironment` (`TerminalServer/ssh_connection_command.go:15`) and the owner's home as the working directory. Retain `SSH_AUTH_SOCK` when available, set `LC_ALL=C` for diagnostics, set `SSH_ASKPASS_REQUIRE=never`, give the child null stdin and no controlling TTY. An explicit `ProxyCommand` runs as configured by the owner. The attempt deadline and process-group cleanup apply if it blocks.
- Unknown and changed host keys fail closed. The error sends the user to verify the fingerprint through a trusted source, then update the known-hosts file used by the profile and Retry. Ibudo makes no trust-file changes.
- The verified 10.5p1 forward is recorded in the transport research (`~/.cache/ibudo-research/2026-11-22-ibd-5/transport-options.md`). Its successful listener bind is not proof the destination works. OpenSSH opens a remote Unix connection for each forwarded channel. `MaxSessions` governs shell/exec sessions, so it does not cap those channels.

## 2. Wire, state and storage shapes

### Saved file and remote lookup

- `{"version":1,"servers":[{"id":"<uuid>","profileID":"<uuid>","displayName":"mini","installationID":"<32 lowercase hex>"}]}`. Display name starts with the verified hostname and remains available offline. Derive the profile label and target from the current local profile when available. Keep passwords, profile options, remote home, socket paths, build metadata, SSH stderr and live state out of the file.
- Hold the server's owner lock. Serialize writes, use a same-directory 0600 temp file, sync, close and rename, then publish the new registry. Validate file version, size and IDs on load. Missing means empty. An unreadable or malformed file disables the registry with a safe error and preserves the original bytes. A write failure leaves the last saved list in use. Refuse duplicate installations and the local installation. A repeat Add for an already saved profile returns its row. Coalesce concurrent Adds for the same profile.
- Read a valid profile from `hostStorage.withDatabase` using the same read transaction as `ssh.profiles.read` (`TerminalServer/host_ssh_profiles.go:56`). Close it before launching SSH. Add supplies the displayed profile revision to prevent starting against a changed selection. Return `profile_changed` and reload the picker if the revision differs. Retries read the latest valid profile. An active child keeps its attempt's settings until an explicit reconnect or disconnect.
- Run a constant POSIX script via `/bin/sh -c` on the remote account. Use `uname -s`, `id -un`, an absolute `$HOME` and tests of the state directory and socket. Emit bounded tagged output, starting with a marker that confirms remote command execution, followed by the account, home and a status enum. Advance to Find Server on the marker and Check Version before the first NDJSON probe. The UI can mark earlier steps complete if invalidations coalesce. Use fixed paths only. Reject malformed output, control characters, colon delimiters and paths outside the Darwin Unix-socket byte limit. Preserve spaces and Unicode. The default path is `$HOME/Library/Application Support/Ibudo/server/server.sock`, consistent with how the production app builds its socket location (`Ibudo/LocalTerminalServer.swift:10`).
- Use a searchable/traversable parent chain and `test -S` as discovery evidence. A socket inode may be stale. Check the socket through the tunnel to establish readiness. A visible Ibudo bundle in the standard system or user Applications folder or accessible server state is evidence of installation or prior use. If neither is visible, report that Ibudo was not found **for the SSH account**. That case also covers a wrong account or an app installed in a custom location. Diagnose wrong user separately when the returned login conflicts with an explicit profile user. Use the reported account in the fix for either case.

### State and supervision

- New adds begin as transient rows with `connecting` and phases `connect → findServer → checkVersion`. Accept the request before network work. On success, pin and save before publishing `connected`. Failed adds stay transient, show their last failure and retry while the Add sheet is open. Closing it cancels any pending add. Expire unclaimed transient adds after ten minutes, even if the GUI crashes. A successful commit that wins a race with cancellation remains saved.
- Saved rows begin as `connecting` at daemon startup. A failed phase, child exit or failed health probe drops the endpoint and publishes `offline` with a reason. Keep the last reason visible through background attempts. Manual Retry starts immediately and coalesces with an active attempt. Explicit Reconnect on a connected row replaces its tunnel.
- Back off 1, 2, 4, 8, 16, then 30 seconds, with small jitter for multiple hosts. Reset after 30 seconds of healthy connection. A known-host or identity mismatch always fails closed on later attempts too. Retry never replaces a pin.
- Use a unique `os.MkdirTemp("/tmp", "ibudo-forward-")` directory per attempt, owned by the current UID and mode 0700. Use its short `s` socket and check its mode is 0600 before publication. Check both path lengths in bytes. A path is valid only for the attempt that published it. Reap the owned child before deleting its directory. Never unlink a shared or profile-provided path.
- Own process and attempts with the local daemon's lifetime. Reap discovery and tunnel children on timeout, Retry, Remove and graceful daemon shutdown. Use separate process groups to terminate the child and its proxy. For abrupt daemon exit, use a small internal child-runner mode that watches an inherited parent-lifetime pipe, owns and reaps the SSH process group, and cleans up its attempt directory on EOF. Ensure SSH and its descendants cannot inherit the write end. Cover the actual daemon SIGKILL case with a fixture. On restart use fresh paths, reload saved rows and reconnect. If both daemon and runner were killed, reclaim only owner-private marked directories for this installation whose attempt lock can be acquired. A stale path never blocks a new attempt.
- Keepalives run at 15 seconds, three missed replies. Independently run a read-only `hello` and `server.info` pair every 15 seconds with a single 5-second total deadline. Treat failed application probes as Offline even if SSH is still alive. Exit, deadline, Retry and Remove must have one owner per row. Ignore completions from cancelled generations. After local system wake, the next due probe or observed process exit must re-evaluate the row.
- Use a fresh Unix connection for each probe, with bounded newline framing. Require `type:hello`, a valid epoch and an exact terminal protocol match, then a v1 `server.info` reply with matching request ID, valid installation ID, the same epoch as `hello.serverID`, and `os:darwin`. During the first handshake require the advertised `server.info` method and reject forwarded `directOwnerGUI:true`. If the epoch changes between the two requests, re-probe within the attempt budget. A new epoch with the same pin is valid after a fresh handshake. Drop the published endpoint before renegotiating it.
- IBD-140 gets a verified descriptor only while connected. Swift keys its connection by installation ID and constructs `ServerConnection.forwarded` with the socket and pin, as specified in [IBD-140](2026-11-23-ibd-140-per-server-connection.md). Replace or drop the connection on endpoint or epoch changes. The IBD-140 client independently verifies the pin and live epoch. A probe racing a stale descriptor refreshes the list. The app dials the forwarded socket itself. Keep all registry methods on the local connection. Never fall back to that connection for a remote operation.

### Offline reasons

Return a stable code plus allowlisted fields such as account, expected and reported protocol numbers, or retry time. Swift renders the message and fix. Classify SSH stderr with bounded case-specific matches in C locale. Use a generic reason when OpenSSH does not identify the cause.

| Code | Message | Fix |
| --- | --- | --- |
| `profile_missing`, `profile_invalid`, `profiles_unavailable` | The SSH profile is missing, needs repair, or cannot be loaded. | Restore or repair it in SSH Profiles. If local storage is unavailable, open Ibudo on this Mac and check Settings → Files & Diagnostics. |
| `host_key_unknown`, `host_key_changed`, `host_key_unverified` | This Mac could not verify the SSH host key. Distinguish unknown from changed when SSH reports it. | Verify the fingerprint on the target and update the profile's known-hosts file. |
| `key_login_required` | SSH key login failed. This connection uses an SSH key or agent. | Add the public key on the target or load the matching private key into the local agent. |
| `ssh_unreachable`, `ssh_timeout`, `ssh_failed` | SSH could not reach the target, timed out, or ended before connecting. | Check the address, network, Remote Login and any profile proxy. |
| `wrong_user`, `ibudo_not_found` | SSH reached a different account, or Ibudo could not be found for the selected account. | Use the account that runs Ibudo. Install and open Ibudo on that Mac if needed. |
| `server_not_running` | Ibudo's server is not responding for this account. | Open Ibudo on the remote Mac and Retry. |
| `socket_permission`, `forward_denied` | SSH could not access the Ibudo socket or the remote refused Unix forwarding. | Use the socket owner's account. Check directory access, SSH forwarding policy and key restrictions. |
| `discovery_failed`, `socket_path_unsupported`, `local_forward_failed` | Could not locate the socket or open the private forward. | Check that SSH can run commands on the Mac and that the home path fits. Check local storage and retry for a local bind failure. |
| `unsupported_host`, `version_mismatch`, `bad_server_response` | The target is unsupported, reports a different protocol, or failed the Ibudo handshake. | Select a Mac, or open a compatible Ibudo version on that Mac. Show expected and reported protocol numbers when known. |
| `identity_mismatch`, `duplicate_server` | A different installation answered, or this installation is already listed. | Verify the target account and Mac. To trust an intentional replacement, Remove and Add it again. For a duplicate, use the existing row. |
| `connection_lost` | The connection to the Mac stopped responding. | Check that the Mac is awake and reachable. Ibudo will keep retrying. |
| `registry_unavailable` | This Mac could not read or save its servers list. | Check local state-directory access and available space. Retry after correcting the error. |

A missing socket in a known account, stale socket refusal or confirmed remote daemon exit maps to `server_not_running`. A live tunnel with a stalled application maps to `connection_lost` if the phase cannot be diagnosed safely. SSH or remote shell failures that lack enough evidence keep the generic reason. Do not display raw OpenSSH output.

### Host service methods

All four row methods plus cancel use the local host-service v1 envelope, expected local identity, strict payload decoding and `directOwnerGUI(ctx)`. Advertise them in the owner GUI's local `server.info.methods`. Same UID alone is insufficient for a forwarded peer (`TerminalServer/host_connection.go:27`, `TerminalServer/host_peer.go:11`). Use service error codes for malformed, unsupported and denied requests. Represent asynchronous connect errors in row state.

| Method | Payload | Result |
| --- | --- | --- |
| `servers.list` | `{}` | `{local:{hostname,protocolVersion,build?},servers:[row],pendingAdds:[row]}`. Local identity is also present in the envelope. |
| `servers.add` | `{id,profileID,expectedProfileRevision}` | `{id}` for the accepted transient or existing row. App chooses an opaque UUID for a new add. A repeat with the same UUID and input finds the current row. Reject conflicting reuse. |
| `servers.retry` | `{id}` | `{}` once the owner has queued or coalesced the attempt. |
| `servers.remove` | `{id}` | `{}`. Atomically forget a saved row, withdraw its endpoint and stop its owned local child. Removing an already absent row succeeds. |
| `servers.cancelAdd` | `{id}` | `{}`. Cancel transient work only. This can be called after a lost Add reply. |

- Row wire shape is `{id,profileID,displayName,profileLabel?,target?,installationID?,status,phase?,reason?,hostname?,protocolVersion?,build?,endpoint?:{socketPath,epoch}}`. Keep the last verified hostname and version in memory while offline. Limit the number of rows, including pending adds, so a complete list fits the host response cap.
- Publish before calling `h.invalidate()` on visible changes. Sample the envelope cursor before reading the registry snapshot so a racing update is seen now or wakes the next poll. `changes.wait` is already a 25-second invalidation wait (`TerminalServer/host_services.go:78`, `:209`). Swift reads List, waits from its returned cursor, rereads on revision change and re-handshakes on a changed local epoch. Closing Settings must leave the Go connection supervisors running.
- If a mutation reply is lost, read the current snapshot and recover by ID. No automatic mutation replay. A disconnect cancels host request contexts (`TerminalServer/host_connection.go:15`), so an accepted attempt must run under the registry's own context.

## 3. Files to change

### Go server

- **Modify** `TerminalServer/ssh_argv.go` to share profile destination fields with two new background argv forms. Preserve the managed-pane argv and tests.
- **Create** `TerminalServer/remote_servers.go` for registry, persistence and transitions. Use separate transport/probe code in `TerminalServer/remote_server_ssh.go` and the child-runner lifecycle in `TerminalServer/remote_server_process.go`.
- **Create** `TerminalServer/host_remote_servers.go` for payload validation, owner gating and snapshots. **Modify** `TerminalServer/host_services.go` for dispatch, capability advertisement and invalidation. **Modify** `TerminalServer/main.go` for the internal runner entry, registry startup after the local owner lock, and shutdown before process exit (`main.go:877` and `:918`).
- **Modify** `TerminalServer/PROTOCOL.md` for the local methods, states and endpoint lifetime. **Test** in focused `remote_server*_test.go` files and `host_remote_servers_test.go`. Use the existing host-service fixtures and extend `ssh_argv_test.go`.

### Swift app

- **Create** `IbudoCore/Server/RemoteServerContracts.swift` and `IbudoServices/Server/RemoteServersService.swift` for typed rows and local service calls. Reuse `ServerServiceClient` and the List → `changes.wait` pattern in `Ibudo/RuntimeComposition/ServerSnippetsRuntime.swift:34`.
- **Create** `Ibudo/RuntimeComposition/RemoteServersRuntime.swift` for the observable settings state, add/retry/remove and IBD-140 registry integration. Wire it in local runtime composition. Use the local profile reader and its valid results. Never source the Add picker from the workspace's SSH Profiles panel.
- **Create** `Ibudo/Settings/ServersSettingsView.swift` and `Ibudo/Settings/RemoteServerSheets.swift`. Add Servers to `SettingsNavigationModel.swift:6` and a detail branch in `SettingsRootView.swift:71`. Pass the shared model through `SettingsWindowController.swift:70` and `IbudoRuntime+Settings.swift:4`. Use the existing AppKit Settings window and SwiftUI form.
- The progress layout and Retry interaction in `IbudoAppShell/SSH/SSHStartupProgressView.swift:5` are reusable. Extract only the small presentation part when needed. Its current stages and completion wording are specific to managed-pane setup and cwd tracking (`SSHStartupProgressView.swift:103` and `:144`).
- **Modify** the shell action surface in `IbudoCommands/BuiltInShellActionDescriptors.swift:5` and app handlers in `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+CommandPalette.swift:99`. Add **Add Server…** and **Reconnect Server…**. The first opens the same Settings sheet. The second chooses a saved remote, or uses the selected remote when IBD-140 supplies one. Keep both local-UI actions.
- **Test** service encoding and endpoint/cursor behavior in `SwiftPMTests/IbudoServicesSwiftPMTests/`. Add `IbudoTests/RemoteServersRuntimeTests.swift` to the component target for Settings and app composition behavior. Put coverage that requires the real AppKit host in `IbudoIntegrationTests` only if needed. Update `project.yml` for explicit membership lists and `Package.swift` if adding a SwiftPM target.

## 4. Ordered implementation and verification

1. **Go task, persistence and service.** Implement the registry file, owner guard, short acknowledgements and invalidation. Use a fake transport to drive each stage. Run `just terminal-server-test`. A fresh owner can add and list a transient row, observe state by long-poll, remove a saved row, and reject a forwarded peer even with a valid identity envelope.
2. **Go task, real transport and lifetime.** Add discovery argv, supervised forwarding, the bounded wire probe and pinning. Run `just terminal-server-lint` and `just terminal-server-test`. Fake SSH records argv and child lifetime. Fake Unix endpoints answer the actual wire requests. Simulate startup failures, a live SSH process with a dead app socket, retries, daemon restart and identity replacement. Read-only protocol probes on the disposable target can then verify the connection independently of the GUI.
3. **Swift task, client and Settings.** Wire the IBD-140 connection descriptor and typed local service. This Mac comes first with status and protocol version. Each remote shows hostname, profile, state and version with Retry and Remove. Add shows Connect, Find Server and Check Version. Use one target/reason/fix sheet for Add failure and saved-server details. Present it on failed Add or explicit inspection of an offline row. Update that sheet as retries proceed without opening duplicates. Run `just swiftpm-test`, `just generate` and `just focused-test IbudoComponentTests IbudoComponentTests/RemoteServersRuntimeTests`. Use the generated target's selector if the test class is renamed during implementation.
4. **Swift task, command palette and acceptance.** Wire both palette entries to the same Settings actions. Run the focused component tests and `swiftlint lint --no-cache --only-rule file_length` across the repo. Use `just build-for-testing IbudoComponentTests` followed by `just test-without-building IbudoComponentTests` for repeated runs without source changes. Use the shared DerivedData path, outside filesystem sandboxing. Xcode recipes keep coverage and parallel testing disabled. Complete the two-Mac check below with isolated state.

## 5. Test plan and manual two-Mac check

- **Go argv and discovery** — Assert exact ordered tokens for port, user, multiple identities, ProxyCommand, spaced known-hosts file and socket paths. Cover ignored interactive settings, hostile delimiters, unknown/changed keys, password-only auth, malformed remote output, wrong account, missing socket, permission errors and forward denial. Keep existing managed SSH tests passing.
- **Go state and process** — Use a fake clock, fake SSH child and fake Unix listener. Cover bounded discovery and probes, duplicate adds, detach after acceptance, persist failure, stale epoch, pin mismatch, new epoch with the same pin, bounded backoff, manual Retry, concurrent Remove, child/ProxyCommand reaping, orphan cleanup after parent death, and no endpoint before pinning. Prove distinct invalidation revisions wake `changes.wait` and that idle probes do not churn the cursor.
- **Swift** — Decode all states and absent version data. Check that List/Wait recover after a local epoch change and reject a stale remote descriptor. Verify progress stage order, cancellation, Offline details, unavailable controls when the local service is down, This Mac first, and both palette actions. Use the component seam for runtime/Settings wiring and an isolated manual app run for presentation.
- **Two Macs** — Use disposable macOS accounts with short homes and separate Ibudo state. Prepare a known host entry, a usable key or agent and an already-running target Ibudo. In Settings add the local profile and record hostname, version and Connected. Independently send `{"op":"hello"}` and a `{"op":"service","service":{"version":1,"id":"check","method":"server.info","payload":{}}}` request in separate connections through the published Unix socket. Confirm the returned install ID equals the saved pin, the epochs agree and `directOwnerGUI:false`. Send no terminal or mutation operations to the target.
- Stop only the disposable remote daemon from that Mac, and separately test sleep/wake. Time from the event to Offline and check the reason. Restore the target from that Mac and check automatic recovery without pressing Retry. Close the viewing app and verify the forward stays live. Restart only the disposable local daemon and check that it reconnects from its saved file.
- Test a password-only account and an untrusted host key. The sheet must give the respective fix without a prompt. Point the saved profile at a second disposable server installation with verified SSH trust and Retry. Confirm Offline with identity mismatch, no published endpoint and an unchanged pin. Restore the original target and confirm automatic recovery.
- Use `stat -f '%Sp %Su %N' <directory> <socket>` and a second non-owner account's socket dial to verify 0700/0600 and access denial. Check local TCP listeners before and after the add. Inspect the disposable registry and captured logs for SSH output, credentials and profile command strings. Remove the local row and re-run read-only `hello` directly on the remote Mac. Its epoch and PID must match the pre-removal values.

## 6. Risks and mitigations

- **A live SSH transport can hide a dead daemon.** Probe both protocols. A 15-second interval plus a 5-second deadline is a planning estimate for detecting a stalled daemon on an awake viewer, with a separate SSH keepalive backstop. Measure both daemon stop and sleep.
- **The SSH trust boundary includes the authenticated user's shell.** Publish one private Unix endpoint only. Disable implicit configs and forwarding options, preserve verified host keys, and gate registry methods on the signed direct GUI. Never forward the protected socket. No new network listener.
- **Remote output can be ambiguous or sensitive.** Consume only bounded tagged fields and safe diagnostic categories. Capture child output in bounded buffers and discard it after classification. Keep argv, environment, raw stderr and credentials out of logs and state. If a proxy makes the failure ambiguous, use a generic reason and keep the attempt bounded.
- **Remove and restart can race startup.** Keep one owner and attempt generation per row, commit durable list changes before publication, and reap owned children. Remote commands are read-only. Recovery always rediscovers the socket and revalidates the original pin.
- **Agent access depends on the daemon launch environment.** The packaged server starts through Launch Services (`TerminalServer/service.go:236`), while the SSH owner helper copies `SSH_AUTH_SOCK` only if available (`TerminalServer/ssh_connection_command.go:20`). Verify stock macOS agent and explicit identity-file login under the packaged server during acceptance. If the agent is absent there, record the observed environment gap before adding any agent discovery.

## 7. Open questions for the director

- Do profiles that depend solely on an alias or `IdentityAgent` in `~/.ssh/config` need to work in IBD-141? The proposed default requires a complete saved profile and supports the daemon's existing agent environment. Supporting more config would need an explicit policy for permitted directives and a fixture proving no extra forwards.

## 8. Out-of-slice findings

- **IBD-142 / IBD-143:** The current local terminal session can invoke `LocalServerService.shared.ensureRunning(socketPath:)` before a dial (`IbudoTerminalRuntime/LocalServer/LocalServerTerminalSession.swift:223`). Keep that local-only when remote panes begin dialing. This slice adds Settings and palette entry points. Compose the switcher's Add entry and remote workspace rows in IBD-142.
- **IBD-145:** The current socket path is namespace-dependent (`Ibudo/LocalTerminalServer.swift:13`). This slice targets the standard Ibudo namespace on the second Mac. Custom/debug namespace discovery, dependable start at login and product release version reporting need their own design. The protocol version can match even when a remote panel database needs a local bootstrap or migration (`TerminalServer/host_storage.go:89` and `:130`). Keep that distinct from tunnel health.
