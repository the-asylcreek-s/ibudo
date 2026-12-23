# Ibudo socket protocol reference

Use `scripts/ibudo.py` for normal tasks. Refer to this file when debugging failures, calling raw methods via `service` or `lc`, or updating the skill after Ibudo protocol changes.

## Daemon socket (`server.sock`)

- Path: `~/Library/Application Support/<namespace>/server/server.sock` (`<namespace>` defaults to `Ibudo`; debug uses `IbudoDebug`).
- Framing: newline-delimited UTF-8 JSON (`\n`). Base64 for binary `data` fields.
- Mode selection: the first frame on a connection selects either Terminal protocol v3 (`hello`, `list`, `attach`, `terminate`) or Host services v1 (`{"op":"service","service":{...}}`). A connection cannot switch modes.

### Terminal protocol v3

- `hello`: returns `protocolVersion` (3), `serverPID`, `serverID` (epoch), `build`, `serverVersion`, `serverOwnedStorage`, `replaced`.
- `list`: returns `terminals[]` with `terminalID`, `backend`, `pid`, `serverPID`, `sequence`, `cols`, `rows`, `busy`, `exited`, `exitCode?`.
- `attach`: `{"op":"attach","backend":"ghostty","terminalID":"...","cols":120,"rows":40}`
  - Ordinary creation flags: `hostDefaults: true` (rejects `environment`, `command`, `managed`), `cwd` (absolute path), `recreate: true` (respawn a `lost` ID), `scrollbackLimit`, `scrollbackLimitLines`.
  - Managed SSH terminals (`terminalID` prefixed `ssh-`): MUST include `"managed":{"connectionID":"<uuid>","generation":"<uuid>"}` and MUST omit `recreate`, `command`, `environment`, `cwd`, and `hostDefaults`. Omitting `managed` returns `managed_attachment_required`. Obtain `connectionID` and `generation` from `c.sock` `layout.get` (`connection_id`, `generation` on `sshTerminal` panes), `ssh.connections.list`, or `ssh.connect`'s reply.
  - Attaching to a terminal with 0 active viewers grants `sizeOwner: true` and resizes the PTY to `cols`x`rows` (defaults to 100x30). Always query `list` first and pass existing dimensions when observing an existing terminal.
  - Replies with `snapshot` followed by `status`.
- `context` (unattached, read-only): `{"op":"context","terminalID":"..."}` (plus `managed` for `ssh-` terminals) returns the same `context` event without attaching. It never creates a terminal, resizes the PTY, claims size ownership, or sends a snapshot; unknown, lost, and exited IDs return `missing`, `lost`, and `exited` (an unknown `ssh-` ID returns an error). Prefer this for observation.
- `context` (attached): returns `context` object with `text` (active screen only, plain UTF-8), `title`, `pwd` (OSC 7 URI), `screen` (`primary` or `alternate`), `cursorX`, `cursorY`, `atPrompt` (OSC 133; false until a new shell draws its first prompt, so poll after `spawn`).
- `input` (attached): `{"op":"input","data":"<base64>"}`.
- `resize` (attached): `{"op":"resize","cols":120,"rows":40,"claim":true}`.
- `snapshot` / `status` / `detach` / `terminate` (attached, or unattached `terminate` with `terminalID`; managed SSH terminals reject `terminate` with `managed_disconnect_required`, use `ssh.close` instead).

### Host services v1

Request (single request per connection; server replies once and closes):

```json
{"op":"service","service":{"version":1,"id":"req-1","identity":{"serverID":"...","epoch":"..."},"method":"...","payload":{}}}
```

- Call `server.info` first without `identity` to obtain `identity` (`serverID` = persistent installation ID, `epoch` = process-local `serverID`) and `methods`.
- Limits: 64 KiB request, 2 MiB response, 30s execution deadline.
- Error `stale_identity` (phase `before_execution`): re-run `server.info` to refresh `epoch`.

#### Exact schemas for commonly used `ssh.*` and exchange methods

- `ssh.profiles.list`: `{}`
- `ssh.profiles.read`: `{"id":"<profile-uuid>"}` (field is `id`, not `profileID`)
- The server owns each SSH pane's session: one session per `paneID`, shared by every app viewing the pane. Prefer the app action `ssh.connect_profile` to open a pane; use these methods to inspect or recover one.
- `ssh.reconnect` (direct): `{"paneID":"<pane-uuid>","profileID":"<profile-uuid>","expectedGeneration":"<current generation uuid>"|null}`. It starts a new session only when the pane's session is down (`failed`, `lost`, or `disconnected` with a non-zero exit) and `expectedGeneration` matches its current `resource.generation` from `ssh.connections.list`. Otherwise it returns the current snapshot unchanged, so a duplicate request from another app is harmless. Pass `null` only for a pane with no session.
- `ssh.retry_remote_helper` (direct): `{"connectionID":"<uuid>","generation":"<uuid>"}`. Restarts the remote helper without reconnecting SSH.
- `ssh.connections.list`: `{}` -> `{"connections":[snapshot]}` for every managed SSH connection that is not closed. Snapshot: `{paneID, closed, resource:{owner, connectionID, generation, terminalID, profileID, profileRevision}, state, error, exitCode, startupMilestones, helper, startedAt, endedAt}`. `state` is `accepted`, `starting`, `authenticating`, `connected`, `failed`, `lost` (`error: "server_restarted"`), `disconnecting`, or `disconnected`. `startupMilestones` lists reached stages in order: `connecting`, `authenticating`, `helperStarting`, `helperReady`, `connected`.
- `ssh.connections.read`: `{"connectionID":"<uuid>","generation":"<uuid>"}`
- `ssh.connections.operation`: `{"operationID":"<uuid>"}`
- `ssh.close` / `ssh.disconnect` (exchange only: stage it through `ssh.exchange.begin`, or use `ibudo.py` / `ts_exchange`; a direct call returns `unsupported_method` naming `ssh.exchange.begin`): `{"connectionID":"<uuid>","generation":"<uuid>"}`. A session bound to a pane returns `session_removal_required`; close the pane instead (`action pane.close`).
- `ssh.tools.read`: `{"connectionID":"<uuid>","generation":"<uuid>","sessionID":"<id>"}`
- `snippets.{list,read,create,update,delete}` directly: `{}` for list (-> `{"snippets":[...]}`), `{"id":"<id>"}` for read/delete, `{"id":"<id>","title":"...","body":"..."}` for create/update (-> `{"snippet":...,"deleted":bool}`). A retried direct create with the same `id` returns `duplicate_id` even if the first attempt succeeded.
- `session.exchange.*` and `snippets.exchange.*` (staged binary/JSON transfer, handled by `scripts/ibudo.py session`):
  1. `begin`: `{"method":"read","size":2,"digest":"<sha256-hex>"}` (`size` must be >= 2, e.g. `b"{}"` for empty payload)
  2. `append`: `{"id":"<ex-id>","offset":0,"data":"<base64-chunk-max-32KiB>"}`
  3. `submit`: `{"id":"<ex-id>"}`
  4. `status`: `{"id":"<ex-id>"}` (poll while `state == "running"`)
  5. `page`: `{"id":"<ex-id>","offset":<byte-offset>}` (returns base64 `data` and total `size`)
  6. `release`: `{"id":"<ex-id>"}` (always release after reading)

#### Other agent-accessible methods

- Discovery & sync: `server.info`, `changes.wait` (`{"after":<rev>}`), `servers.list`
- Files & uploads: `files.{list,stat,read,search,page,watch}`, `files.upload.{destination,begin,append,commit,status,cancel,release}`, `files.paste.{begin,finish}`
- Ports & activity: `ports.scan`, `ssh.ports.scan` (`{connectionID,generation,sessionID}`), `activity.{history,get,health}`
- Terminal notifications: the server records OSC 9/777 notifications as `terminal.notification` events with `attentionState` `unread` or `cleared`, shared by every app viewing the pane. Filter with `activity.history` `{"limit":5,"filter":{"eventType":"terminal.notification"}}`. Mark them read with `activity.acknowledge_terminal_notifications` `{"paneID":"<pane-uuid>","throughID":"<notification event id>"}` (clears that event and older unread ones on the pane). An app that shows the pane focused clears new notifications on arrival.
- Program status (OSC 7501): the server answers `OSC 7501 ; ?` and keeps each pane's records in memory. They appear as `programStatus` `{"<paneID>":[{"id","state","kind","progress","app","title","message","updatedAt"}]}` in session reads, `session.snapshot` and `session.metadata`. A new shell prompt or the program's exit drops `idle`, `working` and `blocked`; `done` and `error` stay until `terminal.acknowledge_program_status` `{"panes":[{"paneID":"<pane-uuid>","throughUpdatedAt":<ms>}]}` removes them.
- Ordinary terminal tools: `tools.read` (`{"terminalID":"..."}`), `tools.action`. Both apps read nvim/tmux registrations for ordinary terminals from here, whichever Mac created the shell.
- Git & GitHub: `git.command.{start,status,input,page,cancel,ack}`, `git.lease.{acquire,renew,release}`, `git.watch`, `github.pr.{repository,list,current,detail,checks,head,createMetadata,mergeAuthority}`, `github.mutation.{begin,progress,complete,listUnfinished,recover}`
- SSH profile mutations & helpers: `ssh.profiles.{create,update,favorite,duplicate,delete,recovery,invalidDeletionToken,recover,deleteInvalid}`, `ssh.exchange.*`, `ssh.upload.*`, `ssh.git.*`

#### Owner-GUI-only methods (return `local_owner_required` to non-`Ibudo.app` callers)

- `terminal.policy.set`, `storage.status`
- `activity.append`, `activity.reclassify`
- `ssh.credentials.*`
- `servers.{add,retry,remove,setColor,rename,setEnabled}`
- `server.sock.protected`

## App local control socket (`c.sock`)

- Discovery: `IBUDO_SOCKET_PATH` if set; otherwise `/tmp/ibudo-<uid>/<namespace>/endpoint.json` (`socket_path`).
- Framing: connect, write one JSON object (max 512 KiB), call `shutdown(SHUT_WR)`, read one JSON object until EOF (max 512 KiB). 2s read and dispatch deadlines.
- Auth: same UID (`getpeereid`). `source.kind` must be `"helper"`; `source.tool` allows ASCII letters, digits, `.`, `-`, `_`.

### Addressing rules

- Concrete handles: `window:main`, `workspace:<id>`, `tab:<id>`, `slot:<id>`, `pane:<id>`.
- Every handled response carries `server_id` (malformed requests do not), the installation ID of the server whose workspaces answered (the forwarded owner, else this Mac). Pane IDs are unique only within a server, so `ibudo.py` prints pane handles as `<server_id>/pane:<id>` and strips that prefix from addresses before sending.
- Selectors: `window:main`, `workspace:active`, `workspace:#<1-based>`, `tab:active`, `tab:#<1-based>`, `pane:focused`, `pane:last_terminal`, `pane:#<1-based>`.
- Mutating actions require `app_boot_id` and `context_generation` in `address`, plus concrete handles (or concrete `origin_workspace`, `origin_workspace_tab`, `origin_pane` when targeting by selector).
- `terminal.new_pane` rejects `address.pane` (`pane_not_terminal_creation_target`).
- `git.status` and `layout.get` reject `address.pane`.
- `tool.nvim.*` and `tool_context.*` require `source.tool` to be `"nvim"` or `"tmux"` with a registered `instance_id`.

### `layout.get` pane entries

Terminal IDs belong to the `server.sock` of the server that owns the workspace. A scoped pane handle (`<server_id>/pane:<id>`) names that server, and `ibudo.py read`/`send` route to it; raw `server.sock` calls need that server's socket (`--server <name>`).

- Every pane: `handle`, `index`, `kind`, `title` (effective display title; for terminals this is the program title when one was reported).
- `terminal` and `sshTerminal` panes add `title_override` (user title or `null`) and `fallback_title` (generated title).
- `terminal` panes add `terminal_id` (the `server.sock` terminal ID, equal to the pane UUID).
- `sshTerminal` panes add `ssh_label` (SSH profile display label) and the pane's managed connection reference: `terminal_id` (`ssh-<connectionID>`), `connection_id`, `generation`. These three are `null` until the app holds a managed connection reference. Use them directly as the `managed` attach reference on `server.sock`. A reference restored from a saved session can be stale; `server.sock` then rejects it (`managed_terminal_stale`), and `ssh.connections.list` shows the live ones.

### Key error codes

- `stale_request` (`context_generation_mismatch` or `app_boot_id_mismatch`): re-read `app.identify` and retry.
- `stale_target` / `target_not_found`: handle closed or invalid; re-read `layout.get`.
- `confirmation_required`: destructive action returned a single-use `confirmation_token` bound to action, target, boot ID, and generation.
- `action_unavailable` / `invalid_payload` / `unknown_action`: inspect `actions.list` for the current schema.
