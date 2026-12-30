# Local terminal server protocol

Private Unix socket, newline-delimited JSON. Byte payloads (`data`) use base64.
Linked Macs use the same protocol over the network (see Network connections).
Each viewer connection attaches to one terminal. A dropped connection only
detaches the viewer; it does not terminate the shell.

- `attach`: `backend: "ghostty"`, required nonempty stable `terminalID`, `cols`, `rows` (missing sizes
  default to 100×30; larger ones are clamped to 4096×2048), optional `cellWidth` and
  `cellHeight` (the viewer's cell size in pixels, for the PTY's pixel size and pixel
  size reports; both are zero without them), optional
  `cwd` and `environment` string dictionary, and optional `appearance` (the
  viewer's resolved theme, see Colour queries; an invalid one fails the attach
  before anything is created), and optional `catchUp` (a snapshot may replace
  old output, described below). A new ID creates a
  PTY. An existing ID reattaches the same PTY. When a terminal has no attached
  viewers, the next attach takes ownership and applies its requested grid.
  Further attachments use the current grid. A successful attach sends a
  `snapshot` followed by a `status`, both carrying the grid and the attaching
  viewer's `sizeOwner`. Startup cwd/environment and scrollback limits apply
  only on creation. Attach requests without `hostDefaults` can supply
  `scrollbackLimit` (bytes) and `scrollbackLimitLines` (lines) for the headless
  emulator. The terminal policy supplies the limits when both fields are
  omitted, and for all `hostDefaults` launches even if an older viewer sends
  these fields. The owner app publishes its effective Ghostty limits, so
  forwarded panes normally match the owner's own (Ghostty's default is
  50,000,000 bytes). When no policy is published, or the policy omits a limit,
  the server falls back to 10,000,000 bytes and unlimited lines.
  Whichever limit is reached first trims history. Supplying environment launches its `SHELL`
  as a login shell with that complete environment, preserving shell-integration variables,
  except that a supplied `IBUDO_APP_BOOT_ID` is replaced with the server ID.
  With `hostDefaults: true`, an existing terminal keeps its process. Creation
  uses the serving process's environment, without its `IBUDO_` variables, and
  its `SHELL` as a login shell (default `/bin/zsh`). The server sets `HOME` from `os.UserHomeDir`,
  `TERM=xterm-256color`, `COLORTERM=truecolor`, and `TERM_PROGRAM=ghostty`.
  If `LANG`, `LC_ALL`, and `LC_CTYPE` are all empty or unset, the server sets
  `LANG` to the serving Mac's `AppleLocale` as an installed UTF-8 locale, with
  `en_US.UTF-8` as the fallback. The server resolves this default once per process.
  The shell starts in that home unless `cwd` is an absolute path to an
  existing directory the server can read and search. This flag can be combined with `recreate`.
  Both app views use this flag for ordinary workspace terminals. They supply
  `paneIdentity` with `workspaceID`, `workspaceTabID`, `paneID` equal to
  `terminalID`, and a nonnegative `paneIndex`. The server sets the corresponding
  `IBUDO_*` variables and sets `IBUDO_APP_BOOT_ID` to the server instance identifier
  reported by `hello.serverID`. Ordinary launches also carry `IBUDO_NAMESPACE`
  from the server's `--storage-namespace` argument, which defaults to `Ibudo`
  for standalone starts. When the owner-published control socket exists,
  the server also sets `IBUDO_SOCKET_PATH`. Otherwise, clients can discover the
  endpoint in the same namespace when they need it. It provisions the owner tool helper independently.
  For initial workspace launches, `environmentOverrides` merges into the
  inherited environment before policy and server identity are applied. These
  overrides are transient and are never written to the ledger or layout.
  Client `environment`, `command`, and managed attachments are rejected with
  `hostDefaults`. Omitting the flag preserves standalone attach behavior.
  The server records created IDs in `terminals.json` in its state directory
  until they are terminated, adding `exitCode` once a shell exits. A
  replacement server treats every recorded ID without an exit code as lost:
  attaching one returns `lost` (with `terminalID`) and spawns nothing, unless
  the request sets `recreate: true`, which starts a fresh shell under that ID.
  Ibudo viewers automatically retry a lost ordinary pane with `recreate`
  and `hostDefaults`. The last accepted owner cwd takes precedence over an
  attach request's cwd. Concurrent retries share one new process for the pane ID.
  Attaching a recorded exited ID returns `exited` with its `exitCode` and spawns
  nothing. The server applies the exit policy itself (see Terminal exit policy
  under `session.command`). Its pane ID
  identifies the exit until committed layout removal. An invalid managed SSH record is reduced to a lost ID that cannot be
  recreated. Terminating a lost or exited ID forgets it.
- `input`: base64 `data`, delivered to the attached PTY. Input leaves size ownership unchanged.
  `server.info` and the attach snapshot advertise `inputAcknowledgements: true`.
  On a supporting server, an input frame can carry a nonempty `inputID` of at most 64 bytes. The
  server replies on the submitting connection with `{"type":"inputAck","inputID":"..."}`
  after writing that frame's entire payload to the PTY. Earlier input frames on
  the same connection are handled first. A write error carries the same ID
  in an `error` event and may follow a partial write. IDs are correlations
  for the current connection and are never persisted or replayed.
- `resize`: `cols`, `rows`, optional `cellWidth`, `cellHeight`, and boolean `claim`.
  The server accepts resizes from the size owner or a viewer sending
  `claim: true`. While a claim is pending, its viewer can send further resizes
  in place of the current owner. After 50 ms without another accepted resize,
  the server applies the latest size and its ownership together and sends
  `status`. Rejected requests get the current `status` immediately.
  A resize can add `outputSequence`, the `sequence` of the last `output` or
  `snapshot` the viewer had parsed when its own parser took the new grid. It
  is for a grid the viewer applied before sending the request. A claim may
  carry it only for such a grid; other claims reflow after the server and
  carry none.
  If the server's `sequence` is past it when a changed grid applies, output
  crossed the resize and the two parsers can differ ("raced"). A resize without
  `outputSequence` is always raced. When a burst of requests merges, the
  earliest `outputSequence` counts, and any request without one makes the
  burst count as raced. A burst from one viewer that asks for another grid and
  then returns to the final one is raced even when the server's grid never
  changed, because the viewer's parser went through the other grid.
- `appearance`: attached terminal. `appearance` carries the viewer's new theme
  after it reloaded its configuration. It has no reply; a missing or invalid one
  returns an `error`. See Colour queries.
- `snapshot`: canonical screen, scrollback, modes, cwd, title and current cursor shape/blink reconstruction.
- `status`: current identity, dimensions, process state, `busy` (foreground
  process group differs from shell group), and `sizeOwner` for the attached viewer.
  This is an observation, not a lock against a job starting after the response.
  A size owner can add `resizeSnapshotID`, `cols` and `rows` after a
  resize. If the viewer still owns that grid, the server sends a best-effort
  `snapshot` carrying the same ID to every attached viewer, after the owner's
  normal status reply. The owner gets it only if a grid change since the last
  repair was raced (see `resize`): a snapshot resets the owner's viewport, so
  an owner whose screen cannot have diverged keeps its scroll position.
  Followers always get it. Each snapshot carries the recipient's `sizeOwner` value.
  Owners accept the snapshot for their current request and grid. Followers
  accept it when it matches their current presentation grid. If the snapshot
  exceeds the frame budget, the server skips the repair and leaves the viewers
  connected.
- `context`: attached Ghostty terminal. Returns a `context` event with the
  usual identity/sequence and a `context` object containing `text` (active screen
  only, without scrollback), `title`, `pwd` (the shell-reported OSC 7 URI),
  `screen` (`primary` or `alternate`), zero-based `cursorX`/`cursorY`, and
  `atPrompt` (OSC 133 prompt/input marker, false if unavailable; a new
  terminal reports false until its shell draws the first prompt, which can
  take a second or two with heavy startup files, so poll rather than test once). These are
  program-reported values, not verified OS process or filesystem state. It is a
  read-only observation of one output sequence and emits no keystrokes.
  An unattached connection can send `context` with an existing `terminalID`
  (`{"op":"context","terminalID":"pane-one"}`) to observe a terminal without
  attaching. It never creates a terminal, resizes the PTY, claims `sizeOwner`,
  or sends a snapshot; `cols`/`rows` are ignored and the connection stays
  unattached. Lookup matches attach: an unknown ID returns `missing` (an
  unknown `ssh-` ID, or any request with `managed`, returns an error instead), a
  lost ID `lost`, an exited ID `exited` with its
  `exitCode`, a closed ID an error. A
  managed SSH terminal requires the same exact `managed` reference as attach,
  and rejects `recreate`, `command`, `environment`, and `cwd`. Other terminals
  ignore launch options, including `recreate`, since context never launches
  anything.
- `terminate`: attached terminal, or an unattached control connection with an
  existing `terminalID`. The latter never creates a terminal and returns
  `terminated` when termination was requested, or `missing`. Either way the ID
  is closed: it leaves `list` and the ledger, and a later attach returns an
  error instead of creating a closed pane. The app sends `terminate` both when
  it closes a pane and to acknowledge `exited`.
  The control client
  closes after receiving its acknowledgement. `terminated` does not assert that
  wait/reaping has completed: the shell's and the foreground job's process groups
  get SIGHUP, as when a terminal window closes, then SIGKILL two seconds later.
- `detach`: close the viewer connection.
- `list`: no attachment required; returns `terminals`, an array of status objects.
- `hello`: no attachment required; returns `protocolVersion` (3), the optional
  `minimumProtocolVersion` (3, the oldest version the server still speaks), `serverPID`,
  `serverID`, random per server process, and `build`, the fingerprint of the sources
  the server was built from (absent in development builds and servers older than it),
  `serverVersion`, the server's release version (absent in servers older than it),
  and `replaced: true` once the executable it started from has been replaced on disk.

- `relay`: stream op on a fresh connection, after `hello`; advertised as
  `relay.open` in `server.info` methods on an owning server. Requests:
  `{"op":"relay","target":{"kind":"loopback","host":"localhost","port":3000}}`
  or
  `{"op":"relay","target":{"kind":"ssh","paneID":"<id>","host":"localhost","port":3000}}`.
  For `loopback`, the server dials the target on its own machine (`localhost`
  tries `127.0.0.1`, then `::1`). For `ssh`, the server resolves `paneID` to
  the pane's live `sshConnected` connection, opens `ssh -W host:port` over its
  ControlMaster (at most 64 concurrent relays per connection). It does not wait
  to learn whether the SSH host opened the port: `ssh -W` is silent on success
  and exits on refusal. If `ssh -W` ends by itself without sending a byte, the
  server waits up to 1 second for the client's first byte. A client that has sent
  some gets an HTTP `502 Bad Gateway` reply in the raw stream, which then ends; a
  client that sent nothing just sees the stream close. Once `ssh -W` has ended and
  its output is delivered, the server closes the stream if the client is still
  there 5 seconds later. `AllowTcpForwarding no` and a closed port are not
  distinguishable.
  On success the server replies `{"type":"relay"}`; from then on both
  directions carry raw bytes with no framing, and the client sends nothing
  until it has read that line. Failure replies
  `{"type":"error","code":...,"message":...}` and closes. Codes:
  `relay_invalid` (unknown `kind`, missing target, empty `paneID` for `ssh`,
  port outside 1-65535), `relay_refused` (host is not `localhost` or a loopback
  IP literal; names are never resolved), `relay_unreachable` (loopback dial
  failed or timed out after 5 seconds), `relay_no_connection` (no live
  `sshConnected` connection or socket directory for `paneID`),
  `relay_forward_failed` (`ssh -W` failed to start; carries no stderr text),
  `relay_busy` (64 live relays on that SSH connection). When one side ends cleanly the other side's write end is
  half-closed and the stream finishes once both directions have; any other error
  closes both. No authorization beyond socket access.

Protocol 3 requires the host services used by panels. Protocol 2 supported terminals only.

### Terminal protocol range

Each side speaks an inclusive range of terminal protocol versions, from its minimum to
its current version. Today the range is 3 to 3. Two sides work together when their ranges
overlap. A peer that sends no `minimumProtocolVersion` is treated as having
`minimum = current`; every server built before ranges did this. A `minimumProtocolVersion`
of 0 means the same as absent. A range whose minimum is
below 1 or above its current version is malformed and incompatible.

When the ranges do not overlap, the viewer's highest version below the remote's lowest is
`viewer_version_lower`, and the remote's highest below the viewer's lowest is
`remote_version_lower`. Only the server advertises its range; each caller knows its own.
The host service envelope version (1) is not a range and must match exactly.
Build fingerprints still drive the optional "outdated, restart the server" prompt.

Clients built before ranges require equality. They refuse a server whose current version is
higher than theirs, even when the ranges overlap.

#### How to make a breaking change

1. Keep `hello` readable by old peers: do not rename or retype its fields.
2. Raise `protocolVersion`.
3. Keep `minimumProtocolVersion` unchanged while the old dialect is still implemented and tested.
4. If wire behaviour differs between versions, both sides use the highest version they share.
5. Raise the minimum only when support for the old version is dropped.

A serving process holds an exclusive lock on `owner.lock` in its state directory
until it exits. A second serving process targeting that directory logs the
conflict and exits with status 4 before loading the ledger or binding a socket.

The helper starts and updates the server:

- `--ensure` prints the ID of the server it found or started. A second line,
  `outdated`, follows when that server reports another `build` than the helper's or
  reports `replaced`; macOS may refuse such a server protected folders such as Documents. A
  server that speaks another protocol is left alone and the helper exits with status 3.
- `--ensure-at-login --storage-namespace <name>` starts the Mac namespace
  before the GUI. A live helper without `serverOwnedStorage` stays running.
  Login exits with status 3 and reports `storage_upgrade_required`.
- `--restart` uses the same output. Before stopping an outdated or incompatible
  server, the helper runs the bundled executable directly with
  `--self-check --state-dir <dir>`, after confirming it runs from its application
  bundle. The check loads Ghostty and reads the state directory, ledger and
  installation identity. Host storage is not checked, because startup tolerates
  unavailable storage. It runs without
  taking the owner lock or opening a socket. A failure or timeout is reported on
  stderr and leaves the current owner running.
- Once the check passes, stopping the old owner ends every shell it owns. The
  replacement reports their IDs as `lost` from the ledger. Graceful shutdown
  disconnects clients before ending shells, so panes do not receive ordinary
  `exited` events that would close them.

A helper with a build ID that is signed with a Team ID does not run the server from
the app. Replacing the app would replace the running server's files. Other helpers
(ad hoc, unsigned, development) run the embedded bundle as described above.

- Install location: `<state dir>-versions/<hash>/<name>.app`. `<hash>` is the code
  directory hash of the helper's own signature. For the usual state directory this is
  `~/Library/Application Support/<namespace>/server-versions`. The folder is mode 0700.
  A Team ID without a readable hash is an error.
- Install: under the startup lock, the helper copies its own bundle with `ditto` to a
  `.staging-` folder, verifies the copy, and renames it into place. Verification checks
  the strict signature of the whole bundle for all architectures and nested code, and
  that its hash is `<hash>`. It refuses symbolic links in the path.
- Reuse: an install that verifies is used as it is. Nothing is copied.
- A copy that fails verification is renamed to `.rejected-<random>`, is never run, and is
  replaced by a fresh install.
- When the installed server starts, it checks its own installed files again with the same
  verification and refuses to start if they were changed. The files are not checked again
  while the server runs, so a process of the same user can still change them afterwards.
- Cold start launches the installed bundle. `--ensure` does no install work when a
  healthy, current server answers.
- `--restart` installs, verifies, and runs `--self-check` with the installed executable.
  Only then does it stop the old owner. A failure at any step leaves the owner running.
- Outdated rule: a server whose socket peer PID is its `serverPID`, and whose executable
  is not the installed executable, is outdated. `--ensure` prints `outdated` and
  `--restart` replaces it. If the executable cannot be read, the rule does not apply.
  The server-from-another-app-bundle rule still applies to the other helpers.
- Cleanup: once a server launched from the install has answered, the helper removes
  every other entry in the versions folder whose name is all hex digits or starts with
  `.staging-` or `.rejected-`. Other entries stay. Failures are logged and never fail
  startup.
- The installed server finds `remote-helpers`, `shell-integration`, and
  `tool-integrations` in its own `Contents/Resources`.

Events `snapshot`, `output`, `status`, and `exited` include `terminalID`, `backend`,
`pid`, `serverPID`, `sequence`, `cols`, `rows`, `busy`, and `exited`. An `exited`
event includes `exitCode` (negative signal number for signal exit, e.g. -9 for SIGKILL). An exited ID remains a
tombstone, in memory and in the ledger, until it is terminated, so restoration
cannot accidentally launch a replacement.

The server may combine consecutive queued `output` events for the same
terminal into one frame with up to 64 KiB of raw data. The frame carries the
sequence of the last included chunk, so output sequence numbers can skip values.
Apply output frames in arrival order.

Each terminal has at most one size owner. Viewer `status` and `snapshot` events
include a boolean `sizeOwner` that is true only for the recipient that owns the
size. The status entries returned by `list` omit this viewer-specific field.
Older servers omit `sizeOwner`; clients should use plain resizes as before.
When the columns or rows change, the server queues a `status` for the requester
and each other attached viewer before queuing any subsequent output events.
The previous owner also receives a `status` when a claim keeps the same grid.
Status events describe the current grid and owner when queued. They are not
acknowledgments tied to specific requests, and a slow viewer may receive only
the latest coalesced status. Grid observations can share an output sequence
number. Apply them in arrival order, including a snapshot's grid before its
bytes. If the owner detaches or disconnects and several viewers remain, the
terminal keeps its grid and has no owner until a viewer claims it. Whenever a
terminal without an owner is down to one viewer, that viewer becomes owner and
gets a `status` at the current grid.

Errors use `type: "error"` and `message`. A failed attach leaves the connection
unattached. Attach can return
`code: "attach_retry"` for a snapshot failure that may clear with later output.

Attach, explicit `snapshot` requests and viewer resync reject snapshots whose
encoded NDJSON frame would exceed 60 MiB, including base64, metadata and the
newline. They return `code: "snapshot_too_large"`. The client should stop
automatic reattachment and tell the user to lower `scrollback-limit` for new
terminals. The server closes a stale viewer after sending this error during
resync. Attach and explicit snapshot errors leave the connection open.

A viewer that falls behind skips output and receives a fresh snapshot once its
queue drains. While waiting, the server keeps only the latest deferred status
and preserves the order of other deferred events. If the deferred queue would
exceed 128 events, the server closes that viewer's connection so the client can
reattach and receive a snapshot.

A viewer that attached with `catchUp: true` catches up sooner: once queued
output is more than a second old, and a snapshot is less to send than all of it,
the snapshot replaces the output. The app sends the flag for terminals on another
Mac. A client that needs all the output, such as a script, leaves it out. Other
queued events come before the snapshot, in order. After a terminal has exited
its queued output is sent as it is, so `exited` still comes last.

In `server.log`, successful snapshot writes log their cause and payload size in
bytes before JSON encoding. The process-wide `resync_count` counts snapshots
sent to lagging viewers and in response to explicit or owner resize snapshot
requests. Resync lines are logged at most once per second, with the running count.
`overflow_close_count` counts connections closed for queue overflow.

ANSI snapshots retain up to 1 MiB of unfinished VT/UTF-8 input and append it
after reconstructed state. If that limit is exceeded while a sequence is still
unfinished, a snapshot returns an error rather than silently losing parser state;
it can succeed again once output reaches a replayable boundary. Binary snapshots
are not part of this protocol; their upstream format is not stable across releases.

Ghostty is the only backend. Attachments with another backend or without an
explicit terminal ID are rejected before creating a terminal.

Image replay uploads canonical stored RGB/RGBA pixels, including decoded PNGs,
then restores pinned and Unicode-placeholder placements. Placements are emitted
with their text rows so scrollback carries images with the corresponding content.
Replay commands use `q=2` and do not advance the cursor. Pending direct image
chunks are restored before parser continuation. Animation playback and relative
placements are not covered by this replay path; this is not a binary graphics
state snapshot. The existing direct-only image transport policy remains in place.

Session reset keeps open terminals running. The session service records local,
managed SSH and pending SSH cleanup keys in `session_reset_terminals` as it
clears saved layouts. At startup, the app filters out keys re-adopted by the
saved layout and invokes the packaged helper with `--close-terminals --socket
PATH`, supplying the remaining keys as a JSON array. Local terminals use
`hello` and `terminate`; SSH resources use their existing close operations.
The app acknowledges cleanup after the helper reports success.

### Colour queries

Programs ask the terminal for its colours: OSC 10/11/12 (foreground, background,
cursor), OSC 4 (palette) and `CSI ? 996 n` (colour scheme). The viewing Mac
decides the answers. Each viewer sends its `appearance` on attach and again
with the `appearance` op after a reload: `colors` (`foreground` and
`background` required, `cursor-color` optional, RGB hex), `palette` (string
indices to RGB hex), `cursorStyle` (`bar`, `block` or `underline`) and
`cursorBlink`.

The size owner's appearance wins. The server applies it to the emulator when
the viewer attaches as the first viewer, becomes the size owner (a `resize`
claim, or the owner leaving with one viewer remaining) and when the size owner
sends an update. A non-owner's appearance is stored and applied only when that
viewer becomes the owner. With several viewers and no owner, or with no viewer,
the last applied appearance stays. A fresh terminal answers with the defaults
(foreground `e6e9ef`, background `141820`) until an attach applies one.

`CSI ? 996 n` is answered with the scheme derived from the background's
luminance. After every applied change, a program that set mode 2031 receives
`CSI ? 997 ; 1 n` (dark) or `CSI ? 997 ; 2 n` (light), also when only the
palette changed within a scheme. The new colours are in place first, so the
program's re-query answers with them. An identical update changes nothing.

## Network connections

A server can also let paired devices connect over a private network. This is
off until the owner turns it on. The setting belongs to the server, because the
server also runs without the app.

While it is on, the server listens on TCP port 2704 on all interfaces: TLS 1.3
only and HTTP/1.1 only, with a self-signed certificate made from the ECDSA P-256
key in `network-key.pem`. The other side checks that key, not the certificate's
name or dates. A connection from a public address is closed before TLS. Accepted
are IPv4 private ranges, `100.64.0.0/10`, `fc00::/7`, `fe80::/10` and loopback.
A client that is not signed in has 10 seconds for TLS, 10 seconds for its request
and 8 KB of headers. At most 32 such connections are open at once; the next one
waits. Any request with an `Origin` header gets 403.

`GET /v1/stream` upgrades to a WebSocket. It signs in with
`Authorization: Bearer <device id>.<secret>`. A missing or wrong one gets 401
with `{"code":"not_paired"}`, before the upgrade. A server that is just turning
off answers 503 with `{"code":"network_off"}` instead, as 401 means removed.

One WebSocket is one connection, carrying exactly what a Unix socket connection
carries, in binary messages whose boundaries mean nothing. The exception is an
empty binary message, which means "no more input from me": the receiver reads
end of file and can still write. A normal close (status 1000 or 1001) ends input
too. There is no other framing. Both sides offer `permessage-deflate` with its
window kept between messages, and talk uncompressed to a peer that does not. The
connecting side may send pings, which the other has to answer (see Saved remote
servers). A network peer is never the owner, so owner-only methods answer
`local_owner_required`.

`network-access.json` in the state directory holds `{"version":1,"enabled",
"devices":[...]}`. A device has `id` (its installation ID, 32 lowercase hex),
`name`, `deviceKind`, `secretHash` (lowercase hex SHA-256 of the secret exactly
as sent), `addedAt` and `lastSeenAt`. Both files are private to the owner. With a
broken or unreadable access file the feature starts off, with no devices, and the
next change is saved over the file. A broken key is never replaced, and listening fails.

`server.info.methods` advertises these to every peer. They need the direct signed
owner GUI.

| Method | Payload | Result |
| --- | --- | --- |
| `network.read` | `{}` | `{"enabled","listening","port","error","key","addresses","pairing","devices"}` |
| `network.setEnabled` | `{"enabled":true}` | `{}`. Turning it off closes every network connection at once. |
| `network.removeDevice` | `{"id"}` | `{}`. Forgets the device and closes its connections. An unknown ID succeeds. |
| `network.startPairing` | `{}` | `{"code","address","expiresAt"}`. `code` has no dashes. `address` is the one to type on the other device. |
| `network.cancelPairing` | `{}` | `{}`. Succeeds when there is no code. Turning the setting off cancels it too. |

`error` is `port_in_use` or `listen_failed`, left out when listening did not
fail. The setting stays on, and turning it on again or restarting the server
tries again. `key` is the SHA-256 of the certificate's public key
(SubjectPublicKeyInfo) in unpadded base64url, left out until a key exists.
`addresses` lists where the server can be reached while it listens, and is `[]`
otherwise. Each entry is `{"address","kind"}`, with `kind` `lan` or `vpn`, `lan`
first. Listed are the private IPv4 addresses, without loopback, of the `en*`,
`utun*`, `tun*` and `wg*` interfaces that are up. `vpn` means a `utun*`, `tun*`
or `wg*` interface or an address in `100.64.0.0/10`. `pairing` is `{"expiresAt"}`
while a code is active and left out otherwise.

The `address` of a new code is the listed one on the interface with the default
route, else the first listed one. A server with none to list gives macOS's local
host name with `.local`, which also covers a network with only IPv6.

A device is `{"id","name","deviceKind","addedAt","lastSeenAt","connected",
"route"}`. `lastSeenAt` is left out until the device first connects. It is set
when a device connects, at most once a minute, and when its last connection
ends. `route` is the kind of the local address the device's connections came in
on, `lan` if any of them is. It is left out while the device is not connected,
and when that address is loopback or no longer on any interface. Times are RFC
3339 in UTC.

`network.startPairing` fails with `network_off` while the setting is off, with
the `error` above while the server is not listening, and with
`network_unavailable` when it has no address to give. A change that cannot be saved
fails with `network_unavailable` too.

The `network` change domain fires when anything in the `network.read` reply
changes, with three exceptions: `addresses`, a `route` whose interface went away,
and a code that ran out while the Mac slept. Those show when read.

While the server is listening, `server.info` also carries
`"network":{"port","key","addresses":[{"address","kind"}]}`, with the same
values as `network.read`, except that `addresses` ends with macOS's local host
name, as `{"address":"<name>.local","kind":"lan"}`, when the Mac has one. That
name still leads there after the IP addresses change. Every peer may read
`network`, over either kind of connection. It is left out otherwise.

### Pairing

A device gets its secret with a code that the server's owner shows.
A code is 12 characters from `23456789ABCDEFGHJKLMNPQRSTUVWXYZ`, shown in groups
of four. Typed lower case, spaces and dashes are accepted. It works once, expires
after 5 minutes by the wall clock, is cancelled by the fifth wrong try and is
kept in memory only. There is one at a time, and starting again replaces it.

The device does not know the server's key yet, so it connects with TLS 1.3
without checking the certificate. Both sides then take `exported`, 32 bytes of
`ExportKeyingMaterial("EXPORTER-ibudo-pair-v1", nil, 32)` from that connection.
The device sends `POST /v1/pair`, at most 4 KB:

```json
{"id":"<32 hex>","name":"book","deviceKind":"laptop","proof":"<base64>"}
```

`name` is trimmed and then 1 to 255 bytes, `deviceKind` at most 32 bytes and may
be empty, and neither has control characters. The reply:

```json
{"installationID":"<32 hex>","name":"mini","secret":"<base64url>","proof":"<base64>"}
```

`name` follows the same rules, and one that breaks them is ignored. `secret` is
32 random bytes in unpadded base64url. Both proofs are HMAC-SHA256 with the key
being the code's 12 characters in upper case without dashes, over the joined
bytes:

| Proof | Over |
| --- | --- |
| device | `"client"`, `exported`, `id` |
| server | `"server"`, `exported`, `installationID`, `secret` |

The device checks the server's proof before it saves anything, and only then
trusts the key that this connection showed. It refuses a `secret` of another
form. Someone in the middle has two TLS connections with different `exported`
bytes, so neither proof matches. Both sides ignore unknown JSON fields.

A refusal is `{"code":...}`, checked in this order:

| Status | Code | When |
| --- | --- | --- |
| 400 | `invalid_request` | The body is not a valid request. Not a try. |
| 403 | `code_expired` | No code is active. |
| 403 | `wrong_code` | The proof does not match. Counts as a try. |
| 403 | `duplicate_server` | `id` is the server's own. The code stays usable. |
| 500 | `network_unavailable` | The device cannot be saved. The code stays usable. |

A device that pairs again with the same `id` replaces its entry: the old secret
stops working and its connections are closed at once.

## Host services v1

Host services use the same socket but an independent protocol. The first frame
on a fresh connection selects service mode:

```json
{"op":"service","service":{"version":1,"id":"opaque-request-id","method":"server.info","payload":{}}}
```

The server sends one newline-delimited reply, then closes the connection:

```json
{"type":"service","service":{"version":1,"id":"opaque-request-id","identity":{"serverID":"persistent-installation-id","epoch":"process-id"},"revision":0,"result":{"deviceKind":"mini","hostname":"host","home":"/Users/owner","os":"darwin","methods":["server.info","changes.wait"],"hostDefaults":true}}}
```

`deviceKind` is optional: `laptop`, `desktop`, `mini`, `studio`, `pro`, or
`server`, read once at startup from the macOS IORegistry `product-name`
(`server` elsewhere or when unknown).

`server.info` advertises `hostDefaults: true` when the server supports
host-owned launches. Forwarded terminal clients require this capability before
attaching. The terminal protocol version remains 3. `server.info` does not carry the
terminal range; use `hello`.

Host `files.read` chunks for base64 reads and raw `files.upload.append` chunks
are up to 1 MiB. Upload append request envelopes may be up to 2 MiB, excluding
the newline. Other host requests retain their 64 KiB limit. The response
envelope limit remains 2 MiB plus 4 KiB.

The installation ID is a random 128-bit lowercase hex value stored in
`installation-id` in the state directory. It survives process replacement.
Missing identity is created at startup; malformed identity fails startup.
The epoch is the existing terminal `serverID`, which retains its process-local
meaning. Host service connections do not attach as terminal viewers.

After the handshake, requests include the complete expected `identity`.
Clients validate version, echoed request ID, installation and epoch before using
results. Resource references carry the installation ID as their owner.
Errors replace `result` with `error: {"code":"...", "message":"..."}`.
Unknown methods return `unsupported_method`; mismatched identity returns
`stale_identity`. No automatic retry or local host fallback is permitted.
Clients branch on `code`, never on `message`. For `invalid_request` from the
SSH profile, connection, snippet, host tools, SSH tools and staged exchange
services, the message names the offending field (unknown, missing, wrong type,
malformed or over its limit) but never echoes its value. An exchange `begin` with an inner `method`
the exchange does not allow names that method. Exchange receipts store only the
`error` code, never this detail.

Some advertised names only run as operations staged through an exchange:
`ssh.close` and the other `ssh.exchange` operations through
`ssh.exchange.begin` with that `method`. Calling one directly returns
`unsupported_method` with a message naming its exchange. Clients also use these
names as capability markers.

`snippets.list`, `snippets.read`, `snippets.create`, `snippets.update`, and
`snippets.delete` run directly or through `snippets.exchange.begin` with
`method` `list`, `read`, `create`, `update`, or `delete`, under the same gating.
The direct payload is `{"id","title","body"}` with only the fields the
operation uses. `snippets.list` returns `{"snippets":[snippet]}`; the others
return `{"snippet":snippet|null,"deleted":bool}`. The response revision is the
one the operation read or committed at. A direct call carries no operation ID,
so a retried `snippets.create` after a lost reply can fail with `duplicate_id`
or, with a new `id`, create a duplicate, as with `ssh.profiles.create`. A direct
reply must fit the response limit; a mutation whose reply would not fit fails
with `too_large` and is not committed, and a large `read` or `list` fails with
`too_large`. Use the exchange for large records, or when a lost reply must be
resolved through `status`.

`ssh.profiles.update` also updates the linked SSH panes' display labels and
remote file previews' source names when the profile's display name changes.
The server publishes the pane updates in one session batch after the profile
commit. Pane titles and stored launch identities are preserved. An update
with the same name creates no session batch.

`ssh.import.preview` and `ssh.import.commit` run only as exchange operations and
import the owner's own `~/.ssh/config` (plus the files it `Include`s) as
alias-backed profiles. A profile's address is the `Host` alias and nothing else
is stored, so OpenSSH applies `~/.ssh/config` itself when the profile connects.
`ssh.import.preview` takes `{}`; any field, including a path, is
`invalid_request`. It returns
`{"aliases":[{"alias","sourceFile","line","alreadyImported"}],"rootFailure"}`.
`aliases` follow the order OpenSSH reads the files. Relative `Include` paths
resolve against `~/.ssh`. Patterns containing `*`, `?` or `!`, repeated aliases
(case-insensitive), `Include` lines inside a `Match` block or a `Host` block
other than `Host *` (ssh reads those only for matching hosts), includes containing `%` or `$`, and aliases that cannot be a valid profile address are
left out. A missing `~/.ssh/config` is an empty list. `rootFailure` is omitted on
success; otherwise it is `unreadable_root`, `invalid_root` or
`resource_limit_exceeded` (also returned for more than 1024 aliases) and
`aliases` is empty. `alreadyImported` is true when a saved profile has the alias
as its address or host selector, compared case-insensitively. Optional
`hostName`, `user`, `port`, `identityFile` and `proxyJump` hold the first value
from the alias's own `Host` blocks, for display only; `Host *` and `Match`
blocks are not applied. The completed
preview exchange's `id` is the `previewID`.
`ssh.import.commit` takes `{"previewID","aliases":["web1","db"]}`. Every alias
must come from that retained preview, not be `alreadyImported`, and appear once
(case-insensitive); an empty list is `invalid_request`. It returns
`{"profiles":[profile],"confirmationOperationID"}`. `profiles` holds only the
rows inserted; an alias that gained a profile after the preview is omitted. A
preview can be confirmed once: later confirmations return the original
operation ID in `confirmationOperationID` and import nothing.

`changes.wait` accepts `{"after": revision}` and an optional `domains` array,
for example `{"after": revision, "domains": ["session"]}`. With `domains` omitted
or empty, any newer host revision satisfies the wait. With a nonempty array,
the wait checks `session`, `snippets`, `sshProfiles`, `sshConnections`, `servers`,
`activity`, `github`, `storage`, `terminalPolicy`, `network`, and `tools` as requested. Unknown
names are ignored. `server.info.changeDomains` lists the optional domains a server
supports (`tools` for an owner, `terminalPolicy` always); clients poll for any it omits.
The `tools` domain needs `toolsAfter`, the `toolsRevision` from the caller's last
`tools.read`; it wakes when the owner's tools revision passes it without moving the
host revision. A wait that carries `toolsAfter` returns `{"toolsRevision": N}`, the
current tools revision, so a caller can tell a tools change from a timeout: on a
timeout it equals `toolsAfter`.
An optional `toolsTerminalID` (a valid terminal ID, else `invalid_request`) narrows the
`tools` wake to changes in that terminal; other terminals' changes do not wake the wait.
The reply's `toolsRevision` equals `toolsAfter` until that terminal changes, then it is the
current server-wide tools revision. Without `toolsTerminalID`, any terminal's change wakes.
`toolsTerminals` (`[{"terminalID", "after"}]`, with `tools` in `domains`, 1 to 256 entries, each with a valid terminal ID and
an `after`) waits on several terminals at once, each from its own `toolsRevision`. It replaces
`toolsAfter` and `toolsTerminalID`; combining them is `invalid_request`. The wait ends when any
listed terminal's tools revision passes its `after`, and the reply is
`{"toolsTerminalIDs": [...]}`: the listed IDs that changed, `[]` on a timeout or a wake from
another requested domain. The host revision of the reply follows the usual rules.
`storage` always counts so a viewer can refresh when storage becomes ready.
`activity` advances only for `activity.append` and `activity.reclassify`.
Events the server records itself, such as SSH connection lifecycle events, do
not advance it.

If a matching domain changed after `after` before or during the wait, the
response carries the current host revision. If the 25-second wait times out
without a matching change, the response carries `after` unchanged. A successful
response has an empty result object. The cursor remains valid across connections
in the same epoch. A future cursor returns `stale_cursor` and cancellation
returns `cancelled`. A changed epoch requires fresh reads. Revisions are
invalidation cursors for refreshing authoritative reads.

Requests are limited to 64 KiB; response envelopes to 2 MiB plus 4 KiB.
The existing terminal scanner's 4 MiB ceiling also bounds initial parsing.
Service execution has a 30-second deadline; disconnect or additional input
cancels the request. Clients use a total deadline covering connect, write and
read, close on cancellation, and accept fragmented newline framing. Services
must be the first request; an attached viewer cannot switch modes.

A terminal-only v2 server responds `{"type":"error","message":"attach first",...}`
to the service request. Clients classify this immediately as unsupported and
close the connection. They do not restart that server or disturb its terminals.

### Terminal policy

The direct owning GUI publishes the entire policy with `terminal.policy.set`.
The payload is the policy object and the result is `{}`. The request requires
the pinned identity. Forwarded peers receive `local_owner_required`.
`server.info.methods` includes `terminal.policy.set` and
`server.info.whenLastPaneExits` reports the exit policy, defaulting to
`close_workspace_tab`. Launch settings are private to the owner. A published policy
advances the host revision and wakes `changes.wait` on `terminalPolicy`, so
viewers re-read `server.info` to follow the owner's exit policy.

The server atomically replaces the private `terminal-policy.json` in
`--state-dir`. Standalone owners can install the same file by atomically
renaming it into place. Only `version: 1` is required.

`newPanePosition` and `newTabPosition` are `end` (the default) or
`after_current`; any other value makes the policy invalid. They decide where
`pane.create` with `sameSlot`, `diff.open` and `tab.create` put the new item, and
where `pane.move_to_tab` with `sameSlot` puts the moved pane.

`programs` is an array of
`{id,name,command,folder?,openIn,closeOnQuit}`; absent means none. `openIn` is
`pane`, `split_right`, `split_down`, `tab` or `floating`. A blank `id` or
`command`, a control character in a string or another `openIn` makes the policy
invalid.
`server.info.programs` repeats the array in the same order, empty when there are
none. See "Programs".

```json
{
  "version": 1,
  "shell": "/bin/zsh",
  "arguments": ["-i"],
  "environment": {"EDITOR": "vim"},
  "locale": "en_US.UTF-8",
  "shellIntegration": true,
  "scrollbackLimit": 10000000,
  "scrollbackLimitLines": 2000,
  "whenLastPaneExits": "close_workspace_tab",
  "newPanePosition": "after_current",
  "newTabPosition": "after_current"
}
```

New `hostDefaults` terminals use the configured shell and arguments as a login
shell. An optional `command` with the attach command schema takes precedence.
An explicit locale clears inherited `LC_*` settings and sets `LANG`.
Configured environment variables are then applied. Setting `shellIntegration`
to `false` disables server shell integration. When omitted, the server injects
it for its default login launch if the integration assets are available.
A default fish login launch gets a `-C` init command for prompt marks and prompt redraw on resize.
The app publishes the account shell as a `shell` command when none is configured, so for fish a
command equal to `shell` counts as the default.
Otherwise the server integrates the shell it launches: a `bash` command gets the
Bash integration whatever `SHELL` is, and otherwise a zsh command or `SHELL` gets the
zsh one. Bash needs version 4.4 or newer, a login launch and no options besides
`-i`, `-l`, `-il`, `-li` and `--login`. macOS's own `/bin/bash` (3.2) runs without
it. The Bash hook lives in `PROMPT_COMMAND`: replacing that variable in a running
shell, for example by sourcing a profile that sets it, stops the reports until a
new pane is opened.
The optional `scrollbackLimit` and `scrollbackLimitLines` use the same units
and defaults as their attach counterparts.
The supported exit values are `new_terminal` and `close_workspace_tab`.

The optional `nvimDiscovery` and `tmuxDiscovery` are booleans. `false` stops
the server finding that unconfigured tool from a pane's foreground job, for
local terminals and managed SSH sessions that start afterwards. Omitted means
`true`. For SSH the server sends `"nvimDiscovery": false` or
`"tmuxDiscovery": false` in `control.configure_remote_tools` only when that
field is `false`, and the helper then never adds that tool's discoverer.

The policy carries no colours. A stale `appearance` key in an existing
`terminal-policy.json` is ignored.

The owning app may also publish `controlSocketPath`, its local automation
socket. The server omits the route when the socket is absent.

Changes apply to new processes. Removing the file restores the original
host defaults. An invalid file prevents new host-default launches until
replaced and leaves existing processes running.

### Workspace layout

The server opens and migrates host storage under `owner.lock` before
accepting connections. Standalone servers use `<state-dir>/server.sqlite`.
Mac GUI and login launchers use `server.sqlite` beside the namespace's server
directory. On upgrade, the server moves the legacy `ibudo.sqlite` and its
companion files to the new names. It refuses storage if both databases exist.
A v12 database is backed up beside the original before the server commits v13.
Server schema v15 drops the app-era tables from `server.sqlite`: `command_usage`,
`github_cache`, `file_tree_index`, `search_records`, `notification_records`,
`recent_locations` and `git_repo_cache`. The GUI opens its own `client.sqlite`
after the server reports storage is ready and stores command usage, GitHub cache
and file search data there.

`server.info` advertises `serverOwnedStorage: true` and the session methods.
The local GUI requires this capability and `directOwnerGUI: true`.
Forwarded peers negotiate the methods they use. Each staged operation stays
with the peer's initial authority and server epoch. A `stale_identity`
response with phase `before_execution` permits one local retry after a
direct-owner handshake verifies the same installation and a new epoch.
An unconfirmed operation keeps its original receipt and epoch.

| Method | Payload | Result |
| --- | --- | --- |
| `session.exchange.begin` | `{method,size,digest}` | Receipt |
| `session.exchange.append` | `{id,offset,data}` | Receipt |
| `session.exchange.submit` | `{id}` | Receipt |
| `session.exchange.status` | `{id}` | Receipt |
| `session.exchange.page` | `{id,offset}` | `{id,offset,data,size}` |
| `session.exchange.release` | `{id}` | Receipt |

`size` and `offset` count raw bytes, `digest` is hex SHA-256, and chunks
are base64-encoded with a 32 KiB raw limit. The receipt carries
`{id,state,received,size,revision,error?}`. Recover from a lost submit reply
with status on the same ID. Release completed operations after reading them.
The staged methods are `read`, `reset` and `acknowledgeReset`. An unknown
method returns `invalid_request` on begin, before the server allocates a receipt.

The staged `read` command accepts `{}` and returns
`{sessionRevision,sequence,snapshot,resetTerminals}` plus optional `lineage`,
`terminalMetadata` and `programStatus`. The snapshot contains ordered
`windows`, `workspaces`, `workspaceTabs`, `paneTabs` and `layoutSnapshots`
arrays. `resetTerminals` contains stored cleanup keys ordered by ID.
Each row carries its existing IDs, structural fields, payload text and
SQLite timestamp string. The session revision is opaque and specific to
the database generation and server process. The receipt's revision
is the host cursor for `changes.wait`.

`server.info` advertises `sessionLayoutCleanup: true` when the server supports
live layout editing. Live editing requires this capability on the server and
the new build on both apps.

With this capability, a staged `read` can send `{"includeLineage":true}` to
add `lineage: {databaseGeneration,resetCounter}` to its result.
`databaseGeneration` is the string persisted in the database. `resetCounter`
is an unsigned 64-bit integer that starts at zero each server epoch and
advances only on a committed layout reset. Compare the generation and reset
counter with the server identity to detect a reset even if `session.bootstrap`
repopulates the layout before the next read. A read with `{}` omits lineage.

Session reads may include a `terminalMetadata` object keyed by pane ID. For ordinary
terminals it contains optional `cwd`, `title` and `commandsFinished` fields.
`commandsFinished` is an unsigned counter of the commands (OSC `133;D`, wherever
a shell integration prints it) that tmux panes shown in the terminal finished,
counted once each for the lifetime of the terminal; a viewer treats a higher
value than it last saw as "a command finished". It is omitted until the first
one. Local terminals only. `title` is absent while the terminal has none: after
a command that set it ends (OSC `133;D`) in a terminal whose shells never set
titles themselves, or once the shell reports only its directory. An entry
without `title` replaces the last one. For managed SSH terminals the entry
contains only `title`, and is empty after the title ends. The last SSH title
survives reconnects until a new one arrives or ends, and is cleared when the
pane is removed. Accepted PTY reports live in the terminal ledger and are
independent of the layout snapshot and revision. A changed report wakes
`changes.wait` for the session domain. Session reads may also include a
`programStatus` object keyed by pane ID (omitted when no pane has records); see
"Program status" below. Clients apply these reports locally. Requested cwd and
explicit title overrides remain layout fields.

The staged `reset` command accepts `{expectedSessionRevision,resetTerminals}`
and returns `{sessionRevision,removedTabs:[{workspaceID,tabID}]}`. It clears
the layout and queues the supplied keys in one revision-checked transaction.
A stale revision returns `session_conflict` and changes nothing. Duplicate
keys are ignored. On commit, the server advances the reset counter and
publishes one session change.

`acknowledgeReset` accepts `{resetTerminals}` and returns `{}`. It deletes the
supplied keys idempotently without advancing the layout revision or host cursor.

The app derives keys and excludes re-adopted local terminals and managed or
pending SSH resources. It closes resources through the existing helper before
acknowledging successfully cleaned or obsolete keys. The server treats keys
as opaque text and retires live SSH bindings for the removed panes.

### Session stream

`session.subscribe` opens a long-lived view of the session on a fresh Unix
socket connection. It is advertised in `server.info` `methods` as a capability
marker and is not callable through the one-shot `service` op. Frames are NDJSON,
as for attach. A client may send `hello` first; the connection must have no
terminal attached. Once the stream starts, its writer is the only one on the
connection, and replies to earlier requests that the client has not read yet
are dropped. The client sends its frames in the host service envelope
inside `{"op":"session","service":<hostRequest>}`. Replies use
`{"type":"service","service":<hostResponse>}` and match a request by
`service.id`. Everything else the server sends is a flat `type`-tagged line.

Subscribe with `{"version":1,"id","identity","method":"session.subscribe",
"payload":{"afterSequence"?}}`. `payload` must be an object with an optional
unsigned `afterSequence`; unknown fields are rejected. The first server frame
is always the reply: `result:{"mode":"snapshot"|"resume"}`, or an error and the
server closes the connection. Errors: `stale_identity` (nil or different
identity; phase `before_execution`; the reply carries the current identity),
`incompatible` (version other than 1), `invalid_request` (bad payload, or the
first frame is not `session.subscribe`), storage failure codes or
`storage_unavailable` (storage is not ready, in both modes), `unavailable`
(no host services) and `snapshot_too_large`.

`mode` is `resume` when `afterSequence` was given and the server still keeps
every batch after it; the missed batches follow. Otherwise it is `snapshot` and
a `session.snapshot` frame follows. Sequences are the session counter and
restart with the server process, so a cursor is only meaningful with the
identity epoch it came from. A staged `read`'s `sequence` is a valid
`afterSequence` for the identity epoch of that read.

| Frame | Fields |
| --- | --- |
| `session.snapshot` | `cause` (`subscribe`, `behind`, `reset`), `sequence`, `sessionRevision`, `lineage`, `snapshot`, `resetTerminals` (`[]` when empty), `terminalMetadata` (omitted when empty), `programStatus` (omitted when empty) |
| `session.batch` | `sequence`, `sessionRevision`, `upserts` (the five row arrays, never null), `deletes` (`[{table,id}]`, never null), `reveal` (`{paneID,sourcePaneID}`, omitted when absent) |
| `session.metadata` | `terminalMetadata`, `programStatus` (both always present, `{}` when empty) |

- `session.snapshot` replaces the client's whole mirror and can arrive at any
  time. Its rows, revision, sequence, lineage and reset keys come from one
  consistent read, as in a staged `read`.
- `session.batch` lists the rows one session write changed. Batches arrive in
  sequence order. A write that changes nothing records no batch and takes no
  sequence; a batch without rows is sent only when it carries a `reveal`.
- `reveal` asks every Mac that follows the stream to bring `paneID` forward: a
  Mac whose keyboard focus is on `sourcePaneID` selects and focuses `paneID`,
  and a Mac whose keyboard is anywhere else does nothing. Only a write the
  server starts for a tool sets it (`tools.open`); `link.open`, `diff.open`,
  `pane.create` and the terminal exit policy never do. A reveal can ride a batch with no
  rows, as when `tools.open` reuses a preview, so the sequence stays
  consecutive and the mirror and revision move as for any batch. The server
  omits `reveal` from batches it replays on a resume, so a reconnecting client
  never refocuses for an old open. A batch that follows a `session.snapshot`
  is live.
- A batch recorded by `reset` is never sent as a batch. The server sends a
  `session.snapshot` with `cause:"reset"` instead, also on resume, so batches
  never cross a reset and the last snapshot's lineage stays true.
- A subscriber the server kept no batches for (it fell too far behind) gets a
  `session.snapshot` with `cause:"behind"`. So does one whose batch would
  exceed the frame budget.
- `session.metadata` carries the whole pane-keyed map (local terminals by
  terminal ID, managed SSH panes by pane ID) as a replacement, unfiltered by
  rows, together with the whole `programStatus` map. It is sent only when
  either map differs from the last one sent on the connection, and never on a server without an owner. A resume has no last
  map, so it is always followed by one `session.metadata`, empty or not. A
  managed SSH connection closing also sends it. It has no `sequence`:
  metadata is independent of the layout revision. A snapshot's
  `terminalMetadata` and `programStatus` are the same maps.
- Server frames stay under the snapshot frame budget. A snapshot over it is
  answered with a `service` error `snapshot_too_large` (empty `id` once
  streaming) and the server closes the connection.
- Client frames are capped by the per-method request size limit. An
  undecodable or oversize line closes the connection.
- A write that stalls for 5 seconds closes the connection. Reconnect with the
  last `sequence` as `afterSequence`.

After subscribing the client may send more frames on the same connection.
Handlers run in order, except `link.open`, `diff.open` and a `pane.create` with
`cwd`: their checks can be slow, so later commands may finish first.
`session.subscribe` again returns `invalid_request`
(`Already subscribed.`), and an unknown method returns `unsupported_method`
with the `id` echoed; neither closes the connection. Every frame's envelope is
checked as for one-shot calls, so a wrong identity returns `stale_identity`.

Ordering: before the server writes any reply it first writes every
`session.batch` that is due, so a client that receives a reply has already
received every batch up to that reply's `result.sequence`.

#### `session.command`

Commands share the connection. The client sends an intent and the server
decides under the session lock, writes only the rows the operation names, and
records one batch.

```json
{"op":"session","service":{"version":1,"id":"c-18","identity":{…},"method":"session.command","payload":{"commandId":"uuid","operation":"pane.rename","arguments":{"paneID":"…","title":"…"}}}}
{"type":"service","service":{"version":1,"id":"c-18","identity":{…},"revision":58,"result":{"commandId":"uuid","sequence":14}}}
```

- The reply matches its request by `service.id`; `revision` is the host
  cursor. `result.sequence` is the sequence of the batch the command recorded
  (the current sequence if it changed nothing), and that batch is on the wire
  before the reply. `result.created` (string map) appears only when an
  operation creates something, or when `link.open` names a folder.
- The payload and `arguments` reject unknown fields. `commandId` is 1 to 128
  bytes. Any peer on the stream may send commands.
- Receipts: the server keeps the reply of the last 1024 successful commands by
  `commandId`, in memory only. The same `commandId` with the same operation
  and arguments returns the stored reply (original `sequence`) and writes
  nothing. With other arguments it fails with `command_id_reused`. A command
  that changes nothing is a success and gets a receipt. A failed command has
  none and may be retried under the same id. After a server restart the
  identity epoch changes, so a retry gets `stale_identity`.
- A failed command returns `error:{code,message}` with the same `id`; the
  connection stays open.

A client that issues a command while the stream is detached waits up to five
seconds for an attachment before sending. If the stream drops after a send,
the client can resend once before the original deadline, using the same
`commandId` and requiring the same server identity.

| Operation | Arguments | Effect |
| --- | --- | --- |
| `session.bootstrap` | `{}` | Creates the first session when all session row tables are empty. |
| `pane.rename` | `{paneID,title}` | Sets the pane's `titleOverride` to the trimmed title. |
| `pane.clear_title` | `{paneID}` | Removes the pane's `titleOverride`. |
| `pane.create` | `{workspaceTabID,sourcePaneID,placement,kind,location?,browser?,cwd?,program?}` | Adds a `terminal`, `filePreview` or `browser` pane next to the source pane. See below. |
| `browser.set_url` | `{paneID,url}` | Sets the browser pane's shared `currentURL`. See below. |
| `browser.unbind_ssh` | `{paneID}` | Removes a browser pane's `sshPaneID` and page once that pane is gone. See below. |
| `link.open` | `{workspaceTabID,sourcePaneID,text}` | Opens a clicked path as a file preview in the source pane's slot, or names a clicked folder. See below. |
| `diff.open` | `{workspaceTabID,sourcePaneID?,diff}` | Opens a Diff pane for a repository state in the sender's slot, or reuses the pane that shows it. See below. |
| `ssh.connect_profile` | `{workspaceTabID,sourcePaneID,placement,profileID,expectedRevision?,cwd?}` | Adds an SSH pane for a saved profile and starts its connection. See below. |
| `ssh.reconnect` | `{paneID,expectedGeneration}` | Replaces a pane's down connection with a new attempt. See below. |
| `tab.rename` | `{workspaceTabID,title}` | Sets the tab's `titleOverride` to the trimmed title. |
| `tab.clear_title` | `{workspaceTabID}` | Removes the tab's `titleOverride`. |
| `tab.reorder` | `{workspaceTabID,beforeWorkspaceTabID?}` | Moves the tab before the named tab of the same workspace, or to the end when omitted. |
| `workspace.rename` | `{workspaceID,name}` | Sets the workspace's `name` to the trimmed name. |
| `pane.close` | `{paneID,acknowledged?}` | Closes the pane. See below. |
| `tab.close` | `{workspaceTabID,acknowledged?}` | Closes the tab and its panes. See below. |
| `pane.move_to_slot` | `{paneID,targetSlotID,targetIndex?}` | Moves the pane into a slot of its tab. See "Layout commands". |
| `pane.reorder_in_slot` | `{paneID,targetIndex}` | Moves the pane within its slot. See "Layout commands". |
| `pane.split_with_pane` | `{paneID,targetSlotID,edge}` | Moves the pane into a new slot on one edge of a slot. See "Layout commands". |
| `pane.move_to_tab` | `{paneID,targetPaneID,placement}` | Moves the pane next to a pane in another tab of the same workspace. See below. |
| `layout.set_ratio` | `{workspaceTabID,branchID,ratio}` | Sets a divider's ratio. See "Layout commands". |
| `tab.create` | `{sourcePaneID,program?,tabID?}` | Adds a tab with one terminal at the end of the source pane's workspace, or after the source tab per the terminal policy. See below. |
| `workspace.create` | `{name?}` | Adds a workspace with one tab and one terminal. See below. |
| `workspace.delete` | `{workspaceID,acknowledged?}` | Deletes the workspace with its tabs and panes. See below. |
| `file_preview.set_metadata` | `{paneID,metadata}` | Sets the preview metadata. |
| `file_preview.set_location` | `{paneID,expectedSSHPaneID,location:{path,rootPath,sshPaneID,sourceName?}}` | Recovers a preview through a reconnected SSH pane. |
| `diff.set_source` | `{paneID,source:{kind,objectID?,ref?,base?,against?}}` | Sets the captured diff source. |

`session.bootstrap` is also available through a one-shot `session.command`
service request from either Mac, with the same identity check and receipt
table as the stream. The one-shot method accepts only this operation. It
creates the window, base workspace, tab, terminal pane and layout in one batch.
On creation the receipt's `created` contains `windowID`, `workspaceID`, `tabID`,
`paneID` and `slotID`. Existing rows return the current sequence without a
write. Refusals are `invalid_request`, `owner_reset_pending` and
`cwd_unavailable`. One-shot callers read the committed snapshot after the
receipt.

Codes: `invalid_request` (malformed payload or arguments, empty or over-long
`commandId`), `unsupported_operation`, `pane_not_found`, `invalid_pane_title`
(blank after trimming), `command_id_reused`, `internal_error` (the stored pane,
tab or workspace payload is not a JSON object), and storage failure codes or
`storage_unavailable`. The tab and workspace operations add `tab_not_found`
(the tab is missing, or `beforeWorkspaceTabID` is missing or in another
workspace), `invalid_tab_title` (blank after trimming), `workspace_not_found`,
`invalid_workspace_name` (blank after trimming) and
`protected_default_workspace` (the workspace's payload has `isDefault: true`).

The preview and diff field commands also use `invalid_pane_kind` for an
incompatible pane or missing context, `invalid_preview_metadata` for invalid
metadata, `invalid_diff_source` for an invalid captured source, and
`invalid_location` for invalid recovery locations. Metadata needs non-empty
`displayName` and `detectedType`, with optional `byteCount` and
`contentTypeIdentifier`. Diff sources follow the `diff.open` shape rules.

Equal JSON values produce a receipt without a row write or batch, regardless
of key order, spacing or escaping. Recovery requires the same path and a
remote location. The server reads the launch identity from the new SSH pane
and returns `stale_context` if `expectedSSHPaneID` differs from the stored
preview source pane.

The rename and clear operations write only the one row's `payload` and
`updated_at`; every other payload key keeps its bytes. `tab.reorder` renumbers
the workspace's tab positions 0..n-1 and writes only the tab rows whose
position changes, no pane or layout row. A command that would change nothing
(same title, no title to clear, a tab already in the target slot) succeeds,
writes nothing and records no batch. None of them moves selection.

##### `pane.create`

`placement` is `sameSlot` (append to the source pane's slot, or insert right
after the source pane when the terminal policy `newPanePosition` is
`after_current`), `splitRight` or
`splitBelow` (a new slot after the source slot, split horizontally or
vertically). `kind` is `terminal`, `filePreview` or `browser`. `location` is required for
`filePreview` and refused for the other kinds:
`{path,rootPath?,sshPaneID?,sourceName?}`. Without `sshPaneID` the file is
local: `path` is absolute and clean, and `rootPath`, if given, is a clean
parent of it. With `sshPaneID` the file is on that SSH pane's host: `rootPath`
is required, both paths follow the remote file rules (absolute, at most 4096
bytes, no control characters, no empty, `.` or `..` component) and `path` lies
under `rootPath`. The pane must exist and be an `sshTerminal` pane.
`sourceName` is allowed only with `sshPaneID`.

`browser` is `{url?,profileID?,sshPaneID?}` and is allowed only for `kind:"browser"`
(`invalid_request` otherwise). Without `url` the pane is empty. `url` is an
absolute `http` or `https` URL with a host, at most 2048 bytes, with no
whitespace or control characters and a port of 1 to 65535 when given (no empty
port), else `invalid_url`. `profileID` defaults to `default`; trimmed it must be 1 to 128
characters, else `invalid_profile`. `sshPaneID`, when non-empty, must name an
`sshTerminal` pane in the same workspace as `workspaceTabID`, else `invalid_request`.
A browser pane is never reused: `outcome`
is always `created`, and the title is `Browser N`. The row's `browserContext` is
`{currentURL?,profileID,sshPaneID?}`. The page's title, history and last committed URL are
not shared: every Mac keeps its own.

The server mints the pane, slot and branch ids. The reply's `result.created` is
`{paneID,slotID,outcome}`; `outcome` is `created`, or `reused` when the tab
already shows the same file: the same local `path` (root ignored), or the same
remote `sshPaneID` and `path`. A reuse returns the existing pane and its slot,
writes nothing, records no batch and leaves the sequence unchanged.

A creation writes the new pane row, every pane row of the tab whose `position`
changed (positions follow the layout's leaf order, then each slot's order), and
the tab's layout row, as one batch. It does not write selection. The server
writes rows only: the terminal process starts when an app first attaches to the
pane, and the terminal id is the pane id. `cwd` is allowed only for
`kind:"terminal"` (`invalid_request` otherwise). It is an absolute, clean path
(`invalid_location` otherwise) that must name a directory on the server's Mac
(`folder_missing` otherwise, `cwd_unavailable` when its disk does not answer), and the terminal starts there. Without it a
terminal starts in the first non-empty of: the source pane's reported cwd, its requested cwd, the same two
for the tab's first terminal pane (an SSH source pane has none), then the
home directory.

Codes: `invalid_request`, `unsupported_kind` (`sshTerminal`, `diff`,
`capturedPanel` or any other kind), `invalid_url`, `invalid_profile`, `tab_not_found`, `source_pane_not_found`,
`source_pane_not_in_tab` (the pane exists in another tab), `invalid_layout`
(the tab has no layout row, it does not decode or validate, or it does not
hold the source pane), `invalid_location`, `cwd_unavailable`, `folder_missing`.
Each refusal writes nothing.

##### `browser.set_url`

Arguments `{paneID,url}`. Records the page a browser pane was last pointed at,
so a Mac that opens the pane later starts there. A Mac that already shows the
pane keeps its own page; the row never moves it. Writes only that pane row's
`browserContext.currentURL` and removes `droppedCurrentURL`; every other key
keeps its bytes. Nothing is written, and no batch recorded, when the stored URL
already decodes to `url` (Swift escapes `/`; Go does not) and `droppedCurrentURL`
is not true. Codes:
`invalid_request`, `pane_not_found`, `not_a_browser_pane`, `invalid_url` (the
`pane.create` rule; an empty `url` is refused). Each refusal writes nothing.

##### `browser.unbind_ssh`

Arguments `{paneID}`. A browser pane with an `sshPaneID` reads its loopback URLs
as ports on that pane's host, and keeps the binding after that pane closes. A Mac
sends this when such a pane is given a new address. The server removes
`browserContext.sshPaneID` and `browserContext.currentURL`, whose loopback URL
would otherwise name a port on the server; every other key keeps its bytes. The
new page follows in `browser.set_url`. Nothing is written when the pane has no
`sshPaneID` or a pane with that id still exists. Codes:
`invalid_request`, `pane_not_found`, `not_a_browser_pane`.

##### `link.open`

Opens the text a user clicked in a terminal pane as a file preview, or answers
with the folder it names, so the owner app and a viewer take the same path.
Arguments: `{workspaceTabID,sourcePaneID,text}`.

- `text` is the clicked text, 1 to 4096 bytes. The server reads it as a path
  with an optional `:line[:column]` suffix, a `file:` URL, or something else.
  The column is parsed and dropped.
- The server picks the folder. For a `terminal` source it is the folder of the
  pane's current Neovim, else of its tmux active pane, else the directory its
  shell reported, else the one it was started in. For an `sshTerminal` source it
  is the kernel directory of a shell in front that reports nothing, else the
  folder of the current Neovim, else of the tmux active pane, on the pane's
  host, else the directory the helper reports. With none, a relative path is
  `link_unresolved`; no other pane's directory and no home directory stands in.
- The path is resolved as the Swift app did: `~` and `~/…` expand to the
  server's home directory, `~user` and `$VAR…` are unresolved, a relative path
  joins the directory. The preview's root is the directory when it contains the
  file, otherwise the file's folder.
- A folder opens nothing. The pane's folder itself, or a folder inside it, is
  answered with `result.created` `{outcome:"folder",path}`, with no `paneID`,
  `slotID` or `line`. It writes nothing and records no batch. "Inside" is judged
  on the path as clicked, once cleaned, so a link inside the pane's folder that
  points at a folder elsewhere is inside, and `path` is the link's own path. A
  folder outside it, or any folder for a pane with no known directory, is
  `link_folder_outside_root`.
- A file must be a regular file once links are followed. A link inside the
  root keeps the clicked name. A link leaving the root opens its target, rooted
  at the target's folder.
- For an `sshTerminal` source the file is on the pane's host, checked through
  the connection's filesystem helper. `~` is unresolved. The helper's reads
  refuse links, so a link
  inside the root is rewritten to its target (in the same root) and a link
  leaving the root opens its target rooted at the target's folder. The check is
  a `fs.stat` plus two `fs.resolve` requests (the path and the root) when the
  root is the pane's directory, otherwise two `fs.resolve` requests. A pane with
  no known directory is checked against root `/`. The preview is an SSH
  preview of the source pane: a reuse also compares the launch identity.
- The preview goes in the source pane's slot (`sameSlot`). An existing preview
  of the same file is reused, by the `pane.create` rule.
- For a file, the reply's `result.created` is `{paneID,slotID,outcome,line?}` as
  for `pane.create`. `line` is a decimal string, present when the text carried one.

Prepare phase: `link.open` checks the path before it takes the session lock. A
retried `commandId` is looked up first and returns its receipt without checking
again. The check runs with no lock and no transaction, so other commands on any
connection proceed. It has a 10 second budget (`link_timeout`). The command then
runs under the lock like any other and re-validates the source pane (still
present, still in the tab, same kind; for an SSH pane also the same connection,
connected, with a ready helper of the same session as the check used); a change
since the check is `stale_context`. The receipt fingerprint is of the client's
arguments.

Because the check can take time, the server runs a command with a prepare phase
on its own goroutine: its reply may arrive after the replies of commands sent
later on the same connection. Match replies by `service.id`. As for every
command, every batch up to `result.sequence` is on the wire before the reply.

Codes: `invalid_request`, `tab_not_found`, `source_pane_not_found`,
`source_pane_not_in_tab`, `link_not_a_file` (an external scheme, a `file:` URL without an absolute path,
or text that is not a path), `link_unresolved` (`~user`, `$VAR`, or a relative
path with no directory, or an SSH path the helper cannot be asked about),
`link_not_found` (nothing there, a dangling link or a path through a file),
`link_folder_outside_root`, `link_not_regular` (a FIFO, socket or device),
`link_loop`, `link_unresolvable` (the system could not look it up, for example
permission denied, or the helper could not resolve a link, as an old helper cannot),
`link_timeout`, `helper_unavailable` (an SSH source whose connection has no
ready helper, or the helper went away while it resolved a link),
`stale_context`, and the `pane.create` codes for the preview. Each refusal writes nothing. A source pane
that is neither a terminal nor an SSH terminal is `invalid_request`.

##### `diff.open`

Opens a Diff pane for one repository state, so the owner app and a viewer take
the same path. Arguments: `{workspaceTabID,sourcePaneID?,diff}`.

- `diff` is the app's `DiffPaneContext` as it encodes it: `repoRoot`,
  `repositoryID{root,endpoint}`, `sourceWorkspaceID`, `sourceWorkspaceTabID`,
  `sourcePaneContentID`, `openedFromPanelMode`, `selectedFile?`, `displayMode`,
  `fileRailState`, `rendererRestoreState` and `capturedSource`
  (`{kind: uncommitted|commit|stash|branch, objectID?, ref?, base?, against?}`).
  The server stores the object as given in the pane's `diffContext`, with
  unknown keys, and reads only the fields below.
- It must be a JSON object with `sourceWorkspaceTabID` equal to
  `workspaceTabID`, `sourceWorkspaceID` equal to the tab's workspace, a
  `repositoryID` object, an absolute `repoRoot` and a `capturedSource` of one of
  the four kinds. A commit or stash needs a lower case `objectID` of 40 or 64
  hex digits, and a stash a `ref` of the form `stash@{n}` with no leading zero.
  A stash in a repository with an `ssh` endpoint needs `sourcePaneContentID` to
  name an `sshTerminal` pane of the tab, whose connection resolves the stash.
  Anything else is `invalid_diff`.
- `sourcePaneID` is the pane the sender has selected; a new pane goes in its
  slot, as `pane.create` places `sameSlot` (including `newPanePosition`). When absent the server uses
  `diff.sourcePaneContentID`.
- Reuse: the first Diff pane of the tab that a slot holds and that has the same
  `repositoryID` (by value, not spelling), `sourceWorkspaceID`,
  `sourceWorkspaceTabID` and captured source is reused, as the app's
  `hasSameStableIdentity` defines it: a commit or stash by `objectID` (a stash
  whose `ref` moved is the same stash), a branch by `base` and `against`. The
  server updates only the row's `selectedFile` (the incoming one, else its
  own) and `capturedSource`. When neither changes it writes nothing and records
  no batch. A reuse never moves selection; the sender does that.
- A new pane is titled `Diff N` and added as for `pane.create`; its row's
  `diffContext` is `diff`. It does not write selection.
- The reply's `result.created` is `{paneID,slotID,outcome}` as for
  `pane.create`; `outcome` is `created` or `reused`.

Prepare phase: a stash is resolved before the session lock is taken. The server
runs `git rev-parse --verify <ref>^{commit}` in `repoRoot` (for an SSH
repository, through the connection of `sourcePaneContentID`) and refuses
`stash_not_found` when it does not give `objectID`: a stash that is gone and one
that moved to another object are the same refusal. The other kinds make no git
call. A retried `commandId` returns its receipt without resolving again; the
run phase does not resolve again, as an object id never changes. The prepare
phase has a 10 second budget and answers `git_timeout`. As with `link.open`, a
command with a prepare phase runs on its own goroutine: its reply may arrive
after the replies of commands sent later on the same connection, so match
replies by `service.id`.

Codes: `invalid_request`, `invalid_diff`, `tab_not_found`,
`source_pane_not_found`, `source_pane_not_in_tab`, `invalid_layout`,
`stash_not_found`, `git_timeout`, `git_unavailable` (the repository could not be
found or git could not run), `helper_unavailable` and `stale_context` (an SSH
stash whose connection has no ready helper, or whose pane is bound to another
connection generation). Each refusal writes nothing.

##### `ssh.connect_profile`

Adds an `sshTerminal` pane for a saved SSH profile and starts its connection on
the owner, so the owner app and a viewer take the same path. `placement` is as
for `pane.create`. `expectedRevision`, when present and not 0, is the profile
revision the user saw; omitted or 0 means the current revision. `cwd` is the
remote folder the session starts in. It follows the remote file rules of
`pane.create` (`invalid_location` otherwise). The server does not look for it:
when it is gone the session starts in home and the pane says so. A reconnect
starts in the folder the pane was last in.

- The profile is read in the creating transaction. Its row holds the
  `launchIdentity` (`kind`, `profileID`, `profileRevision` and a `snapshot` of
  the profile without credential links, tags or usage metadata),
  `resolvedDisplayLabel` (the display name, or `SSH`), `startupIntent`
  `ssh_session`, empty `titleMetadata`, and a pre-minted `serverResource`
  (`owner`, `connectionID`, `generation`, `terminalID` `ssh-<connectionID>`,
  `profileID`, `profileRevision`) and `connection` `{state: "accepted"}`. The
  title is `ssh <label>`. No secret is in the row, the receipt or the batch.
- The transaction also stamps the profile's `last_launch_attempt_at`. It does
  not change the profile revision.
- The reply's `result.created` is `{paneID,slotID,outcome}` with outcome
  `created`. The pane and layout rows are written as for `pane.create`.
- The connection is registered, and its process started, after the commit and
  before the batch is on the wire: no Mac sees the row without it. The
  connection starts at 80 columns by 24 rows and the first attach resizes it.
  Starting is not part of the reply. If the connection cannot be registered
  (`state_persistence_failed` in the server log), the reply is still a success
  and the row soon shows `failed` with `state_persistence_failed`; the app's
  reconnect applies. A retried `commandId` returns its receipt and starts
  nothing.
- Passwords are not sent: OpenSSH prompts in the pane, or the user inserts a
  saved password from the Mac that holds it.

Codes: the `pane.create` codes for the tab, source and placement
(`invalid_request`, `tab_not_found`, `source_pane_not_found`,
`source_pane_not_in_tab`, `invalid_layout`), `profile_not_found`,
`invalid_profile` (the profile does not decode, or its address is empty, has
boundary whitespace, starts with `-` or holds a NUL), `stale_revision`,
`invalid_location` (`cwd`), `ssh_unavailable` (the server has no owner). Each refusal writes nothing.

##### `ssh.reconnect`

Replaces a pane's down connection with a new attempt in the same pane.
Arguments are `{paneID,expectedGeneration}`: `expectedGeneration` is the
`serverResource.generation` the app saw down, or `null` for a pane whose row has
no `serverResource`. The profile is the saved profile named by the row's
`launchIdentity` at its current revision. The reply is the standard command
reply with no `created`. The new session starts in the `folder` of the pane's
old connection, or in home when there is none. A folder that is gone also leaves
it in home, with the same notice as for `ssh.connect_profile`.

- The decision is made from the row alone. It applies when the row's generation
  equals `expectedGeneration` and `connection.state` is `failed`, `lost`, or
  `disconnected` with an exit code other than 0 (or the row has no
  `connection`), or when the row has no `serverResource` and `expectedGeneration`
  is `null`. Anything else is a successful no-op that writes nothing: a live
  attempt, a clean exit, a newer generation, or a uuid for a pane with no
  resource.
- When it applies, one transaction writes the row with a new `serverResource`
  and `connection` `{state: "accepted"}` and stamps the profile's
  `last_launch_attempt_at`. After the commit and before the batch is on the
  wire the server registers the new connection, which closes the pane's old one,
  as `ssh.connect_profile` does. A retried `commandId` returns its receipt and
  registers nothing.

Codes: `invalid_request` (also a pane that is not an `sshTerminal`),
`pane_not_found`, `profile_not_found`, `invalid_profile` (as for
`ssh.connect_profile`), `ssh_unavailable`. Each refusal writes nothing.

##### `pane.close` and `tab.close`

The app asks; the server decides, edits the rows and layout, and ends the work.
The reply is `{commandId,sequence}` with no `created`. Selection and focus are
device state and are never written. These two never delete a workspace or leave
one without tabs.

- `pane.close` deletes the pane row, closes its slot in the tab's layout and
  renumbers the sibling positions. A tab's last pane closes the tab instead, but
  only when the terminal policy `whenLastPaneExits` is `close_workspace_tab`
  and the workspace has another tab. Otherwise it is `last_pane_rejected`.
- `tab.close` deletes the tab, its pane rows and its layout row and renumbers
  the workspace's tab positions. A workspace's only tab is `last_workspace_tab`.
- After the commit, the server fences the removed local terminal IDs against
  attach for the current epoch, clears their exit tombstones, and requests
  hangup. It also retires bindings and closes managed SSH connections for
  removed SSH panes. The reply may wait on `ssh.close`. The exit that follows
  does not apply the exit policy.
- Unless `acknowledged` is true, the server answers `requires_confirmation` when
  a target terminal pane has a foreground job (not exited), or a target SSH pane
  has a live managed connection (not disconnected, failed or lost). Other pane
  kinds never ask. A refused command has no receipt: the app asks the user and
  resends with a fresh `commandId` and `acknowledged: true`, which skips the
  check even if a job started meanwhile.

Codes: `invalid_request`, `pane_not_found`, `tab_not_found`,
`last_pane_rejected`, `last_workspace_tab`, `requires_confirmation`,
`invalid_layout`. Each refusal writes nothing. Structural refusals come before
`requires_confirmation`.

##### Layout commands

`pane.move_to_slot`, `pane.reorder_in_slot`, `pane.split_with_pane` and
`layout.set_ratio` edit one tab's layout. The reply is `{commandId,sequence}`
with no `created`. Each writes the tab's layout row and the pane rows whose
`position` changed (positions are renumbered in layout order), and nothing else.
Selection and focus are device state and are never written.

- These pane operations take the tab from the pane's row. A slot of another tab
  is `slot_not_found`. Only `pane.move_to_tab` moves a pane between tabs.
- `pane.move_to_slot` puts the pane in the slot at `targetIndex`, clamped to the
  slot's length; omitted appends. A source slot the move empties is removed and
  its sibling takes the parent split's place. Moving within the pane's own slot
  is a reorder.
- `pane.reorder_in_slot` needs `targetIndex`, the drop position (clamped): the
  pane ends up before the pane now at that index. `targetIndex` is the pane's own
  index or the one after it changes nothing.
- `pane.split_with_pane` splits `targetSlotID` and puts the pane alone in the
  new slot. `edge` is `left`, `right`, `up` or `down`; `left` and `up` put the new
  slot first; `left` and `right` split horizontally. A source slot the move
  empties is removed. A pane alone in its own target is `invalid_layout`.
- `layout.set_ratio` sets the divider `branchID` to `ratio` (strictly between 0
  and 1; values outside `(0, 1)` are refused as `invalid_layout`). A branch id
  survives every change except the one that removes its split (a move that
  empties a slot, a close); a command that names a removed branch is
  `branch_not_found`.
- A command that would change nothing (a pane onto its own position, the ratio
  already stored) succeeds, writes nothing, records no batch and gets a receipt.

Codes: `invalid_request` (a missing id, a missing `targetIndex` or `ratio`, an
unknown `edge`), `pane_not_found`, `tab_not_found`, `slot_not_found`,
`branch_not_found`, `invalid_layout` (including a layout that fails validation
after the edit). Each refusal writes nothing.

##### `pane.move_to_tab`

Moves `paneID` into the tab that holds `targetPaneID`. `placement` is as for
`pane.create`: `sameSlot` adds it to the target pane's slot (following
`newPanePosition`), `splitRight` and `splitBelow` put it in a new slot beside or
below that slot. Both panes must be in the same workspace and in different tabs.

The pane keeps its id, terminal, SSH connection and status. Its row and payload
take the new `workspaceTabID`; a running shell keeps its `IBUDO_WORKSPACE_TAB_ID`.
A tab the move empties is deleted with its layout, its composer comments go to
the target pane's tab as far as they fit there, and later tabs are renumbered;
otherwise its layout closes over the pane. It is all one batch. The reply is `{commandId,sequence}` with no `created`. Selection and
focus are never written.

Codes: `invalid_request` (a missing id, an unknown `placement`, the same tab,
another workspace, a `diff` pane), `pane_not_found`, `tab_not_found`,
`invalid_layout`. Each refusal writes nothing.

##### `tab.create`, `workspace.create` and `workspace.delete`

The server mints the ids, except a `tabID` sent with `tab.create`, and writes
rows only: a new terminal process starts when an app first attaches to its pane.
Selection and focus are device state and are never written: the app that asked
selects what was created, once the rows have arrived. No command deletes the
default workspace or leaves a workspace without tabs.

- `tab.create` adds a tab at the end of the source pane's workspace, or right
  after the source tab when the terminal policy `newTabPosition` is
  `after_current` (later tabs shift by one position), titled
  `Tab N` (N = tabs in the workspace + 1), with one terminal `Terminal 1` in a
  one-slot layout. The terminal starts in the source pane's reported directory,
  else its requested one, else the source tab's first terminal's, else the home
  directory. `result.created` is `{tabID,paneID,slotID}`.
  `tabID`, when sent, is the new tab's id: an upper-case UUID that no tab has.
  The sender can then recognise the tab in the batch, which arrives before the
  reply. A malformed or taken id is `invalid_request`.
- `workspace.create` adds a workspace after the last one in the window of the
  first workspace by position. A blank `name` (after trimming) becomes
  `Workspace N` (N = workspaces in that window + 1). It is never the default
  workspace. It gets one tab `Tab 1` with one terminal in the home directory.
  `result.created` is `{workspaceID,tabID,paneID,slotID}`. The window row is not
  written.
- `workspace.delete` deletes every pane, layout and tab row of the workspace and
  then its row, in one batch, and ends the removed panes' terminals and managed
  SSH connections as `pane.close` does. Remaining workspace positions are not
  renumbered. A window selection that names the deleted workspace is repaired
  in both the column and payload, with a window upsert in the same batch. It
  selects the surviving base workspace, or the first survivor by position and
  ID if base is absent. Each Mac keeps its own selection while it stays valid.
  The reply has no `created`. Unless `acknowledged` is true, the server
  answers `requires_confirmation` under the same rule as `pane.close`, over all
  the workspace's panes.

Codes: `invalid_request`; `source_pane_not_found`, `cwd_unavailable` (no home
directory) and `invalid_layout` for `tab.create`; `window_not_found` (no
workspace rows) and `cwd_unavailable` for `workspace.create`;
`workspace_not_found`, `protected_default_workspace` and `requires_confirmation`
for `workspace.delete`. Each refusal writes nothing.

##### Programs

`program` in `pane.create` (`kind:"terminal"` without `cwd`, else
`invalid_request`) and `tab.create` names a program in the server's own terminal
policy; a client never sends a command line. The terminal starts in the program's
`folder`, where `~` is the server user's home, else where it would without a
program. `openIn` is for clients: the server places the pane as the command says.
A program without a `folder` whose `sourcePaneID` is an `sshTerminal` pane gets an
`sshTerminal` pane on that host instead, started as `ssh.connect_profile` starts
one: the pane's profile as saved now, in the folder its session last reported.
It can also refuse with `ssh_unavailable`, `profile_not_found` or
`invalid_profile`.
Codes: `program_not_found`, and `program_folder_missing` when the folder is not
there. The folder is checked as `cwd` is: `cwd_unavailable` when its disk does not
answer in 10 s, and the reply may arrive after those of later commands.

The server remembers the program in memory until the pane's terminal first
starts, so a restarted server or a restored pane gives an ordinary shell. It
types `command` and Return at the shell's first OSC 133 `B` mark, 200 ms after
the last `A` mark without one, or after 10 s without either (1 s with shell
integration off). Client `input` before the command starts (`C`) drops the
program; a focus report alone does not. When that command ends (`D`) with exit
code 0 while the pane's shell is in the foreground and `closeOnQuit` is true,
the server hangs up the shell and treats it as an exit with code 0 (see
"Terminal exit policy"). Otherwise the shell stays. A prompt mark (`A` or `B`)
with the pane's shell in the foreground after `C` also ends the run: like a `D`
if the last one had exit code 0, else the shell stays. A prompt hook can hold the
foreground while these marks arrive, so the server looks again for 2 s after each.

In a managed SSH terminal only a mark types the command (`B`, or 200 ms after
`A`), never a timeout, and `input` sent before the connection is `connected` (it
answers sign-in questions) keeps the program. The server cannot see the host's
foreground, so any prompt mark after `C` ends the run. A host shell without marks
gets no command.

#### Terminal exit policy

The server applies the exit policy once, when a pane's shell exits on its own.
There is no command: the server starts the write itself, under the session lock,
with no `commandId` and no receipt, and records one batch that every stream
client receives. Apps only mark the process as exited and draw the rows that
arrive.

- It applies to a shell that exits without the app closing its pane. For a
  managed SSH terminal it applies only on exit code 0; any other code leaves the
  pane with its exited terminal.
- The pane's tab has more than one pane row (any kind, a file preview counts):
  the pane is removed from the layout, its row is deleted and the remaining
  positions are renumbered. The policy does not matter.
- Otherwise, under `close_workspace_tab`, when the tab's workspace has more than
  one tab, the tab, its pane rows and its layout row are deleted and the
  remaining tabs' positions are renumbered.
- Otherwise the pane becomes a fresh `terminal` pane with a new id in the same
  slot and at the same position, keeping the old pane's generated title and
  title override. It starts in the directory the shell reported at exit, else
  the pane's requested directory, else the home directory. A replaced SSH pane
  becomes a local terminal in home with the generated title `Terminal 1`.
- A workspace is never left without tabs, and no workspace row changes. A
  missing pane row is a no-op. Any other failure is logged and nothing is
  written; the pane keeps its exited terminal and the user can close it.
- After committing the removal, the server retires the binding of a removed
  `sshTerminal` pane and closes and forgets a removed local terminal, fencing
  its ID against attach for the current epoch.

### Managed SSH helper retry

`ssh.retry_remote_helper` accepts `{connectionID,generation}` and returns the
connection snapshot. It restarts an unavailable helper for a live bound
connection. The owner keeps the SSH connection generation and publishes helper
state on `changes.wait(sshConnections)`. A retry while the helper is starting
or ready returns the current snapshot.

### Terminal notification acknowledgement

`activity.acknowledge_terminal_notifications` takes `{paneID,throughID}`
and returns `{}`. An authenticated viewer uses the current owner identity and
the ID of a notification observed for that pane. The server clears unread
server-produced notifications for that pane through that row in insertion
order. A missing or mismatched row has no effect. Repeating a request is
safe. Each change advances the activity revision.

Server-produced terminal notifications start as `unread`. Filtered
`activity.history` with event type `terminal.notification` returns newest
insertions first. Clients use `attentionState` to project badges.

### Program status

The server keeps each terminal's program status, reported with OSC 7501 (the Program
Status Protocol), and answers the support probe `OSC 7501 ; ?` on the PTY. Programs
that wait for that answer, such as Claude Code, report only on a server that gives it.
Records live in server memory, never in the ledger, and are lost with the server
process. Session reads, `session.snapshot` and `session.metadata` carry them as
`programStatus`, keyed by pane ID (local terminals by terminal ID, managed SSH panes
by pane ID); a pane without records is absent:

```json
"programStatus": {
  "<paneID>": [
    {"id":"", "state":"working", "kind":"permission", "progress":42,
     "app":"claude-code", "title":"…", "message":"…", "updatedAt":1733772000123}
  ]
}
```

- `id` is the record's name; `""` is the program itself and `a/b` is a child of `a`.
  Each pane's array is sorted by `id`.
- `state` is `idle`, `working`, `done`, `blocked` or `error`. `kind` is `permission`,
  `question` or `auth` and appears only with `blocked`. `progress` is 0-100 and absent
  when the work is indeterminate. `app`, `title` and `message` are omitted when
  empty; an empty `app` is filled in from the nearest ancestor record, then the root
  record. Invisible formatting characters (Unicode `Cf`) are removed from all three.
- `updatedAt` is Unix milliseconds, strictly increasing per pane. A report identical
  to its record keeps the old `updatedAt` and does not wake observers.
- A report replaces its record completely. A `clear` removes the record and every
  record beneath it (`a` removes `a/b`, not `ab`); an empty `id`, and a full terminal
  reset, remove every record.
- A terminal keeps at most 64 records. A new record over the limit evicts the one
  reported longest ago; reporting an existing record again protects it.
- When the shell starts a new prompt (OSC 133 `A`) or the terminal's process exits,
  `working`, `blocked` and `idle` records are removed; `done` and `error` stay until
  acknowledged. A reconnecting SSH pane keeps only its `done` and `error` records.

`terminal.acknowledge_program_status` takes
`{"panes":[{"paneID":"…","throughUpdatedAt":1733772000123}]}` and returns `{}`. It
removes the pane's `done` and `error` records with `updatedAt <= throughUpdatedAt`, so
a record that arrived after the client looked stays. Unknown panes and repeats have no
effect. Like the notification acknowledgement, an authenticated viewer may call it,
not only the direct owning GUI; a server without an owner answers `unavailable`.
Only a change wakes `changes.wait` for the session domain.

### Activity and storage status

`server.info.methods` advertises `activity.append`, `activity.reclassify`,
and `storage.status`. All three require the current installation and process
identity and the direct signed owner GUI. Forwarded peers receive
`local_owner_required`. History and reveal continue to use `activity.history`
and `activity.get` with the expected owner identity.

| Method | Payload | Result |
| --- | --- | --- |
| `activity.append` | An activity record in the `activity.get` event shape, plus `producerInstance` | `{}` after commit |
| `activity.reclassify` | `{id,expectedCategory,eventType,severity,status,summary,diagnosticCode?,metadata,message?,recovery?,durationMS?}` | `{}` after commit |
| `storage.status` | `{includeRowCounts?}` | `{databaseGeneration,recovered,schemaVersion,appliedMigrationVersions,tableCount,rowCounts?}` |

The GUI redacts drafts before sending them and submits writes in order. Both
activity methods accept at most 48 KiB of JSON and validate fields and scalar
metadata. Append uses the supplied stable ID and a normalized RFC 3339
timestamp. The server sets the client producer attribution and prunes rows
older than 30 days and rows beyond the most recent 10,000 in the same
transaction. A duplicate ID returns `activity_conflict`.

Reclassification preserves the ID, timestamp, context, attention, action,
trace, and producer attribution. It replaces the classification and metadata.
Omitted message, recovery, and duration retain their previous values. A
missing row, category mismatch, or server-produced row returns
`activity_missing`, `activity_category_mismatch`, or
`activity_foreign_producer`, respectively. Oversized requests return
`activity_record_too_large`. A committed write advances the host cursor.

Storage status reads the host database ledger and reports a fixed set of
diagnostic tables. Optional counts include only tables present in the host
database and exclude client cache tables. The app reads client counts
locally. Startup storage failures return `storage_schema_too_old`,
`storage_schema_too_new`, `storage_invalid_ledger`, `storage_filename_conflict`,
`storage_busy`, or `storage_unavailable`. A filename conflict means an adoption
destination already exists. Both files are preserved for inspection.
Terminal-only operations remain available. A direct-owner status request retries
failed storage startup in the running helper, including activity interruption
repair. Terminal sessions keep running during that retry.

### Git watch

`git.watch` is a long poll on one repository (`repository`, `root`). `noise` is used only for an
SSH repository (see [`ssh.git.watch`](#sshgitwatch)); a local watch ignores it. `after` is
one event cursor per watched directory; empty returns the baseline cursors at
once. A poll answers `{after, changed, droppedDetail, roles}` when a relevant
change arrives, or unchanged with the advanced cursors after 22 s. Noise (object
writes, lock files, `FETCH_HEAD`, reflogs, hooks, tags) never answers a poll.
A cursor count that does not match the watched directories is `stale_cursor`.

`scope` is `"all"` (the default when absent) or `"metadata"`; anything else is
`invalid_request`. `all` watches the working tree plus the git directory and the
common directory (a linked worktree keeps both outside its root). `metadata`
watches only the git directory and the common directory, so working-tree changes
never wake it, and it does not report `index`.

`roles` is a sorted, deduplicated array of what the events changed, never null:

- `head`: the worktree's `HEAD`.
- `refs`: `refs/heads/**` and `refs/remotes/**`.
- `packedRefs`: `packed-refs`.
- `config`: the common `config` and the worktree's `config.worktree`.
- `index`: the worktree's `index` (`all` only).
- `stash`: `refs/stash` and `logs/refs/stash`.
- `workingTree`: any path in the working tree outside the git directory, and `info/exclude`.

`droppedDetail` is true only when the roles cannot be trusted: the event history
was lost (overflow or an old cursor), an event is at a path the server cannot
classify, or the watched directories changed (then `after` is null). The client
refreshes everything. An older server always sets it and sends no roles.

`paths` accompanies `workingTree`: the repository-relative, slash-separated, sorted
paths that changed. It is absent when anything may have changed (a path outside
the working tree such as `info/exclude`, the root itself, more than 256 paths,
dropped detail), and never an empty list. A client re-reads only the named files.

### File index and watch

The Files tree and the file palette read a folder through these host methods. The file palette's
`files.search` is removed: the client searches its own mirror of the index.

`noise` is a JSON array of exact file and folder names that the client wants left out, at any depth
below the root. The server and the helper keep no list of their own: absent or empty means nothing is
noise. Only the methods shown with it take it.

#### `files.list`

`files.list {root, path, showHidden, noise}` lists one folder and replies
`{entries[], limited, token, pages}`; further pages are read with `files.page`. Names starting with a
dot are left out unless `showHidden`, and names in `noise` always are. `omitted[]`, present only when
not empty, names entries whose path no request could carry because it holds a control character or is
not UTF-8. The helper's `fs.list` reply has it too.

#### `files.index.open`, `files.page` and `files.index.changes`

`files.index.open {root, noise}` scans the folder, leaving out hidden, ignored and `noise` names, and replies
`{generation, cursor, token, pages, total, limited[], watching, skipped, depth, elapsed}`.
`token` and `pages` name the snapshot, read with `files.page {root, token, page}`
(records `{p, k, s, m}`: relative path, kind, size, mtime in seconds). `limited` lists the
coverage limits the scan hit. Clients that send the same names, in any order, share one index of a
folder; each other list has its own, named by its `generation`. `watching` is true when a watch keeps the index current; otherwise
the client opens again to refresh.

`files.index.changes {root, generation, cursor}` is a long poll. It answers
`{generation, cursor, reset, upserts[], removes[], limited[]}` when something changed after `cursor`,
or an empty delta at the end of its wait. `reset` means the client cannot continue (the index was
evicted, the server restarted, the cursor is too old, the delta is too large to send, or the root is
not watched): it opens the index again.

#### `ssh.files.index.*`

The same index of a folder on a remote host, served by that connection's helper. Every request
carries `connectionID`, `generation` (the connection's) and `sessionID` (the helper session), and
fails with `stale_generation` or `stale_session` when either is not current, or `helper_unavailable`
when there is no ready helper (or one that predates the method). `root` is the remote path.

| Method | Fields besides the three above | Reply |
| --- | --- | --- |
| `ssh.files.index.open` | `root`, `noise` | as `files.index.open` |
| `ssh.files.index.page` | `root`, `token`, `page` | the page's records |
| `ssh.files.index.refresh` | `root`, `indexGeneration`, `cursor` | as `files.index.changes`; scans the folder again unless a watch keeps it current |
| `ssh.files.index.changes` | `root`, `indexGeneration`, `cursor` | as `files.index.changes` |

Other fields are `invalid_request`. The helper holds at most 4 indexes (one per root and `noise`
list), least recently used out.
The home folder is never watched: its open reports `watching: false` and its changes poll answers
`reset`. Codes the helper can answer: `not_found`, `permission_denied`, `not_directory`,
`too_broad` (`/`), `too_large`, `busy`, `stale_cursor`, `cancelled`, `timeout`, `invalid_path`,
`unsupported_method`.

#### `files.watch` and `ssh.files.watch`

`files.watch {root, after}` is the Files tree's long poll of a local folder.
`ssh.files.watch {connectionID, generation, sessionID, root, after, view, noise}` is the same for a
remote folder, through the helper's tree watch (`view` defaults to `tree`; `paths` reports the
changed paths). Every poll carries `noise`: the watch does not follow what is inside a folder of one
of those names, except `.git`, which it always follows. Git's `objects` and `lfs` folders are never
followed. `after` 0 starts a watch and returns the baseline cursor at
once. The reply is
`{after, changed, watching, rescan?, directories[], invalidatedDirectories?}`:

- `watching: false` (with `after` 0): the folder cannot be watched (the platform has no watch, the
  watch limit is reached, every watcher is in use, or it is the home folder). The tree stays manual.
- `changed` with `directories`: those directories changed; the tree reloads them.
- `rescan: true` (with `after` 0): the cursor is not the live watcher's (it was evicted, failed, or
  the helper process was replaced, or `noise` changed) or too much changed. The tree reloads everything and asks for a
  baseline again.
- Unchanged, with the advanced `after`, when the wait ends with nothing to report.

The helper waits up to 20 s for a change; the client's deadline is at most 30 s, so the helper
always answers first. The helper keeps up to 8 watchers (one per root and `noise` list) and drops one after a minute without a
poll; a watcher with a poll waiting is never evicted. A cursor carries the watcher's random epoch
above 40 bits of log position. Codes: `invalid_path`, `not_found`, `permission_denied`,
`not_directory`, `too_broad` (`/`), `cancelled`, `timeout`, plus the connection codes above.

#### `ssh.git.watch`

`ssh.git.watch {connectionID, generation, sessionID, operation}` is `git.watch` of a repository on a
remote host: `operation` is `git.watch`'s request (`repository`, `root`, `after`, `scope`, `noise`) and the
reply is its reply (see [Git watch](#git-watch)), with `after` cursors that the server derives from
the helper's paths view of `fs.watch`, which gets `noise`. The reply adds `watching: false` when the repository cannot
be watched (the helper predates the watch, or the root is the home folder or over the limit); the
client then polls. One poll waits at most 22 s on the server, within the helper's 20 s per root
and the client's 30 s deadline.

### GitHub pull request reads

Both direct and forwarded peers can use the methods advertised in
`server.info.methods`. Each request requires the pinned host identity and a
payload with the canonical checkout `root` and the `repository` binding token
returned by `git.discover`. Add the fields listed for the method. The owner
derives the base repository and API host from Git config, then resolves
GitHub authentication in the checkout's shell environment.

| Method | Additional payload fields | Result in `data` |
| --- | --- | --- |
| `github.pr.repository` | None | `viewer.login` and `repository` metadata, including default branch and merge settings |
| `github.pr.list` | `filter` (`open`, `closed`, `merged`, or `all`) and `selection` (`repository` or `currentBranch`) | Up to 30 rows in `repository.pullRequests.nodes`. The current branch selection uses the owner's upstream head ref |
| `github.pr.current` | None | The open PR summary matching the checked-out branch's published upstream, base repository and live head OID, or `null` |
| `github.pr.detail` | Positive PR `number` | `repository.pullRequest` summary, including state, refs and mergeability |
| `github.pr.checks` | Positive PR `number` and optional `cursor` | Up to 100 status contexts with pagination and the head OID (`repository.pullRequest.headRefOid`) beside the rollup in `repository.pullRequest.statusCheckRollup`. Verify the OID across pages |
| `github.pr.head` | `fullRef` under `refs/heads/` and optional Git `remote` name | GitHub owner and ref target in `repository`. A missing ref is `null`. With no remote, the lookup uses the base repository |
| `github.pr.createMetadata` | `field` (`reviewer`, `assignee`, or `label`) and optional search `query` | The matching repository connection. Reviewer searches also include `viewer.login` |
| `github.pr.mergeAuthority` | Positive PR `number` | Queue and auto-merge facts in `repository.pullRequest`. The result also includes a top-level `rules` array with merge-related rule parameters for the PR's exact base branch |

Success includes `repository: {host, nameWithOwner}` for the owner-derived base
and a `data` field. When resolved, `headRef` identifies the branch used by
current, branch-scoped list, and head reads. `headRepository: {host, nameWithOwner}`
identifies a GitHub head on the base host. A branch-scoped list can use an
upstream ref from a mirror. The current PR lookup requires a GitHub head on
the base host. A detached or unpublished branch returns `null` for current
and an empty branch-scoped list. Checks use the opaque `endCursor` of the
preceding page.

Methods reject unknown request fields. The owner constructs API destinations,
verbs and GraphQL documents and caps each upstream response body at 512 KiB.
Failures return a fixed code and message. Missing owner authentication returns
`authenticationRequired`.

Forwarded `git.command.start` rejects raw `github.*` and requests carrying a
legacy GitHub workflow context with `local_owner_required` before dispatch.
The verified direct GUI still has its legacy raw route. Managed SSH Git uses
its existing helper transport.

Network git commands (`fetch`, `pull`, `push` and `ls-remote` other than
`--get-url`) run with the owner's captured repository shell environment, so
credentials that the repository's shell supplies (for example a direnv token)
reach git. If that capture fails, git runs with the server's own environment.

### GitHub mutation journal

Direct and forwarded peers use the same five methods advertised in
`server.info.methods`. Each call pins the installation and epoch and sends the
canonical checkout `root` and its `repository` binding token from `git.discover`.
All methods require ready host storage. Each method except `listUnfinished`
also sends the client's stable `operationID` (1–128 bytes, no whitespace).

| Method | Additional payload fields | Result |
| --- | --- | --- |
| `github.mutation.begin` | `kind` (`create`, `close`, or `merge`), `expectedHost`, `expectedRepository` (`owner/name`), and the fields below | Admitted status, or the existing status or receipt for the same operation ID and input. `operation_exists` denotes different input and `busy` denotes exclusion |
| `github.mutation.progress` | None | Current status for the original bound checkout |
| `github.mutation.complete` | None | Current status. An absent `result` means completion is pending |
| `github.mutation.listUnfinished` | Omit `operationID` | `{operations: [...]}` for the GitHub repository resolved from the bound checkout, including records from its other checkouts |
| `github.mutation.recover` | None | Current status for an operation in the resolved GitHub repository. Uses the requesting checkout for reconciliation reads or joins the active owner worker |

A ref object contains `fullRef` (under `refs/heads/`) and `objectID` (Git SHA).
Expected GitHub identities are checked against owner facts. The server selects
the actual targets and credentials.

- `create` sends `create` with `baseRef`, local
  `localRef`, a `head` ref object, the expected `headRepository` (`owner/name`),
  `title`, optional `body` and `draft`, and
  optional `metadata`. With an upstream, the owner uses its remote and ref.
  Without one, send the configured `headRemote` and use the local branch name
  for the head. To use an explicit form selection, send `sourceRef` and
  `headRemote`. The source must be `localRef` or the selected remote's
  tracking ref for `head.fullRef`. The owner checks the source OID,
  and a remote-tracking selection must already match the live GitHub head.
  Send `publish: {plan, expectedRemoteHead}` with the confirmed plan
  (`none`, `push`, or `publish`) and the observed remote SHA. Use an
  empty string for an explicitly absent remote head. The owner rejects
  a changed plan or live SHA before dispatching any effects.
  Metadata contains optional `assignees`, `labels`, and
  `reviewers` string arrays. Assignees accept `@me`. Reviewers accept logins
  and teams in `owner/team` form.
- `close` sends a positive PR `number`. The required `close` object pins
  `baseRef`, `headRepository` (`owner/name`, or absent for a deleted
  head repository), and the `head` ref.
- `merge` sends a positive PR `number` and `merge` with `baseRef`,
  `headRepository`, `head`, `mode` (`immediate` or `deferred`), and
  `method` (`merge`, `squash`, or `rebase`). Immediate merge may request
  cleanup through `switchTarget` and `deleteLocalHead` ref objects, plus
  `deleteRemoteHead: true`. Local deletion requires the exact PR head ref and
  SHA. For a switch the owner uses the target's
  upstream unless `switchRemote` and `switchRemoteRef` are supplied.

For a begin payload that exceeds the 64 KiB host request envelope, use
`ssh.exchange.begin` with `method: "github.mutation.begin"`. Stage the same JSON
payload with the existing append/submit/status/page/release sequence. The
exchange accepts up to 2 MiB of typed JSON and the encoded GitHub create body
has a 1 MiB limit. After submission the operation ID can be polled directly.

Status contains `operationID`, `kind`, `phase`, `revision`, `running`,
`published`, and `cleanupCompleted` (bit 1 switch, bit 2 local deletion, bit
4 remote deletion). Phases are `admitted`, `publish_dispatch`,
`publish_confirmed`, `dispatch`, `confirmed`, `metadata_dispatch`,
`cleanup_pending`, and `finished`. For a merge, `cleanup_pending` confirms
that GitHub applied the merge. Cleanup may still be running or awaiting
recovery, and its outcome is reported in the terminal receipt.
The terminal `result` has `outcome`
(`applied`, `queued`, or `not_applied`) and can include
`pullRequestNumber`, `failure`, `message`, `metadataIncomplete`, or
`cleanupIncomplete`. A merge receipt may include `cleanupIssues` with a
`step`, `status` (`failed` or `skipped`), `code`, and `message` for each
cleanup issue. Step values are `switch_branch`, `delete_local_head`, and
`delete_remote_head`. Remote head deletion uses the merged PR's head OID as
a condition on the write. Recovery checks the remote tip before a pending
deletion and marks an already absent branch complete without another write.
If recovery or a read after an unconfirmed deletion finds a moved tip, cleanup
records `delete_remote_head` as `skipped` with code
`github_cleanup_remote_head_changed`.
A create receipt with `published: true` and `outcome: "not_applied"`
reports a successful push without a created PR.

The worker survives connection loss once the intent commits. Startup and
explicit recovery use owner reads to confirm ambiguous writes. Until evidence
is conclusive the status remains unfinished and excludes competing operations
for the GitHub repository. Startup uses the original checkout. Explicit recovery
can establish the GitHub outcome from another bound checkout of the same
GitHub repository. Cleanup requires the original checkout. If that checkout is
gone, the applied receipt reports all remaining steps as incomplete through
`cleanupIncomplete: true`, with previously completed steps retained in
`cleanupCompleted`. Cleanup guard or effect failures leave the affected step
incomplete and allow independent steps to continue. The applied receipt
releases repository exclusion. A failed journal write or worker cancellation
leaves unfinished cleanup available for recovery. Clients can use
`changes.wait` to refresh status.
Rebind the checkout after an epoch change before checking the same operation ID.

For restart acceptance, set `IBUDO_DEBUG_PAUSE_AFTER_GITHUB_CLOSE` to a file
path in the debug server environment. After GitHub accepts a close, the worker
pauses before committing the receipt while the file exists. Remove the file to
let the worker finish, or restart the owner and poll after rebinding. The worker
deadline releases the pause and gives the confirmed receipt time to commit.

### SSH credential metadata

`server.info.methods` advertises the `ssh.credentials.*` methods below. Each
requires the current installation and process identity and the direct signed
owner GUI. A forwarded caller or a caller whose authorization has been
revoked receives `local_owner_required`. A mismatched identity receives
`stale_identity` before any database operation.

| Method suffix | Payload | Result |
| --- | --- | --- |
| `profile` | `{id}` | `{profile}`, including invalid profiles or null |
| `references` | `{id}` | `{references: [{purpose,reference:{id,createdAt,updatedAt}}]}` |
| `preflight` | `{id,expectedRevision}` | `{outcome,references?}`, with outcome `available`, `missing`, `stale`, or `unavailable` |
| `create` | `{draft,links}` | Profile mutation result |
| `update` | `{id,expectedRevision,draft,links}` | Profile mutation result |
| `unlink` | `{id,expectedRevision,purpose}` | Profile mutation result |
| `delete` | `{id,expectedRevision}` | Profile mutation result |
| `deleteInvalid` | `{id,token}` | Profile mutation result |
| `advanceUpdatedAt` | `{credentialID}` | `{}` after commit |
| `pending.record` | `{credentialID}` | `{}` |
| `pending.upperBound` | `{}` | `{cursor}`, null when empty |
| `pending.page` | `{after?,through}` | `{work,nextCursor}`, at most three IDs |
| `pending.prepare` | `{credentialID}` | `{disposition}`: `deleteItem`, `preserveReferencedItem`, or `missing` |
| `pending.complete`, `pending.discard` | `{credentialID}` | `{}` |

A credential ID uses `{rawValue: UUID}`, and a purpose link uses
`{purpose,credentialID}`. References encode dates as seconds since 2001-01-01,
like profile dates. Pending cursors use `{createdAt,credentialID}` with Unix
seconds and order by timestamp then ID. Pages exclude `after` and include
`through`. The mutation result uses `{outcome,profile?,cleanupWork?}`. Successful
mutations return `cleanupWork: {credentialIDs}`. Create, update, and unlink
also return the committed profile. Revision or recovery token conflicts
return `stale`. Profile mutations and timestamp writes advance the host
cursor after commit. Profile read, create, update, and unlink also support
the `ssh.exchange.*` staging protocol for large drafts or results. Every
request for a credential exchange, including status and release, requires
the direct owner.

Swift records pending work before adding a new Keychain item. The profile
transaction replaces links, adopts claimed metadata, and queues orphan
cleanup atomically. Cleanup checks current references before Swift deletes
the item. If Keychain reports the item missing on retry, Swift can still
complete the pending work. Replacement writes Keychain first and then
advances the metadata timestamp. Credential material stays in Keychain
and is absent from every payload.

### Managed SSH connections

These methods operate on the workspace's owning server. A connection reference
is `{connectionID,generation}`. Its generation identifies one SSH attempt.

| Method | Payload | Result |
| --- | --- | --- |
| `ssh.connections.list` | `{}` | `{connections: [snapshot]}` for every unclosed connection, ordered by `connectionID`. |
| `ssh.connections.read` | `{connectionID,generation}` | Current snapshot for the exact attempt. |
| `ssh.connections.operation` | `{operationID}` | Snapshot of the connection started under that operation. |

A snapshot is `{paneID,closed,resource:{operationID?,owner,connectionID,generation,terminalID,profileID,profileRevision},state,helper?,startupMilestones?,error?,exitCode?,startedAt?,endedAt?,folder?}`.
`folder` is where the session started, then the last folder it reported; it is
absent for home with nothing reported.
Read the list and use its response cursor with `changes.wait` on
`sshConnections`. Look a connection up by the `connectionID` and `generation`
of the pane row's `serverResource`, not by pane ID, and attach to
`resource.terminalID` with the exact managed connection reference.
`startupMilestones` records the ordered stages reached by the attempt:
`connecting`, `authenticating`, `helperStarting`, `helperReady`, and
`connected`. The SSH transport can be connected while the helper is starting
or degraded. Use the current `state` and `helper` for the live presentation.

The server writes the connection's resource and state on the pane row, in the
`sshTerminalContext` of every `sshTerminal` row bound to a connection:
`serverResource` (the connection resource) and `connection`
`{state,exitCode?,error?}`. Apps read both keys through the session stream.

- `state` is `accepted` (also while the process is starting), `authenticating`,
  `connected`, `disconnected`, `failed` or `lost`. A disconnect in progress is
  not written; the row keeps its state until the process ends.
- `error` is one of `authentication_timeout`, `launch_failed`,
  `process_exited`, `server_restarted`, `state_persistence_failed`; never free
  text. `exitCode` is the process's.
- A change of state, exit code, error or generation is one write to the row and
  one batch (a pass covers every connection that changed). Startup milestones,
  helper state and timestamps stay on the connection snapshot and write nothing.
- At startup, before the server listens, the rows of connections the restart
  lost show `lost` with `server_restarted`, and a bound row with no
  `serverResource` gets one. Any `sshTerminal` row whose `serverResource` names
  a connection the server does not know and whose `connection` is missing or not
  down is also marked `lost` with `server_restarted` in that first pass. A row
  bound to another connection than the one that changed, and a removed row, are
  left alone.

The owner records the binding before launching the process. Pane and tab
close, workspace deletion, the exit policy and staged reset retire bindings
for removed SSH panes.
Viewer detach and application termination leave those bindings running.
`ssh.close` and `ssh.disconnect` reject bound connections with
`session_removal_required`. Closed records are omitted from the list.
On startup, matching legacy pane references are migrated before unreferenced
down connections from earlier epochs are pruned.

### Saved remote servers

`server.info.methods` advertises `servers.list`, `servers.add`, `servers.retry`,
`servers.remove`, `servers.setColor`, `servers.rename`, `servers.setEnabled`, and `servers.kick`.
All eight require the
expected local host identity. Any peer can list. The seven mutations require the direct signed
owner GUI.
Send these requests to the viewing Mac's local server.

A server is added with an SSH profile or with a code, and is only ever reached that way. To
change it, remove the server and add it again.

| Method | Payload | Result |
| --- | --- | --- |
| `servers.list` | `{}` | `{"colorPalette":["#3B82F6",...],"local":{"hostname":"book","protocolVersion":3,"minimumProtocolVersion":3,"build":"...","serverVersion":"0.1.0","deviceKind":"mini"},"servers":[row]}`. Minimum protocol version, build, server version and device kind are optional. Only the direct signed owner GUI receives `colorPalette` and row colours; other peers get neither. An empty registry returns `"servers":[]`. |
| `servers.add` | `{"profileID":"<UUID>","displayName":"Studio Mac"}` or `{"address":"mini.local","code":"ABCD-EFGH-JKLM","displayName":"Studio Mac"}` | A saved row. The optional display name defaults to the probed hostname when omitted or blank. A new Add waits up to 25 seconds, then pins and saves the result. See Adding with an SSH profile and Adding with a code. |
| `servers.retry` | `{"id":"<row UUID>"}` | `{}`. Replaces a connected link or wakes an offline row. Retry during an active connection attempt, on an off row, or for an absent row succeeds without starting another attempt. |
| `servers.kick` | `{}` | `{}`. Called when this Mac wakes or its network changes. Every running row probes its link now, keeping it when the probe passes, and one connected over a VPN looks for the local network. A row waiting to reconnect retries at once, and one that is connecting over the network also tries anew, beside what it began. Off rows stay off, and a kick does not reset the reconnect budget. |
| `servers.remove` | `{"id":"<row UUID>"}` | `{}`. Saves the removal, withdraws the endpoint, and ends the link. An absent row succeeds. |
| `servers.setColor` | `{"id":"<row UUID>","color":"#RRGGBB"}` | `{}`. Saves the row's colour (stored upper case) and advances the cursor. An absent row fails with `registry_unavailable`. |
| `servers.rename` | `{"id":"<row UUID>","displayName":"Studio Mac"}` | `{}`. Saves the name and advances the cursor when the name changes. An absent row fails with `registry_unavailable`. |
| `servers.setEnabled` | `{"id":"<row UUID>","enabled":true}` | `{}`. Saves the enabled state and advances the cursor when it changes. Turning a row off ends the link, withdraws its endpoint, clears any offline reason, and stops reconnecting. Turning it on resumes connecting with the same row and installation pin. An absent row fails with `registry_unavailable`. |

#### Adding with an SSH profile

The Add runs SSH discovery, forwarding, and the wire probe. A repeated Add for a
saved profile returns its current row. In-flight Adds for the same profile share
the first request's attempt. Disconnect cancels that attempt unless the save
commits first. A profile that leads to a Mac that is already saved, either way,
fails with `duplicate_server`.

#### Adding with a code

The payload has `profileID`, or both `address` and `code`; anything else is
`invalid_request`. `address` is a host name or IP address with an optional
port, 2704 by default. An IPv6 address may be in brackets. Only private
addresses are dialled, whatever a name resolves to. The server connects, pairs
with the code (see Network connections), then opens a signed-in stream and checks
versions. It saves the address as typed, without the port, as `typed`. Adds by
code run one at a time.

A Mac has one row. If it was added with a code before, the row gets the new
network part and secret, keeps its name and colour (`displayName` is ignored),
is turned on and reconnects. That is also how a Mac that reports `not_paired` is
added again. This Mac itself is `duplicate_server`.

The Mac that pairs only claims its installation ID, so it must not take over the
row of another. The row stays as it is, with `identity_mismatch`, when the key is
not the saved one, and with `saved_over_ssh` when the row has an SSH profile.

The code is used up once pairing succeeds, so the Mac is saved even when the
check after it fails. The Add then returns a row that is `connecting`, which
goes on to show what is wrong and connects once it can. The exceptions, for a
new row only, are a cancelled Add and a check that another installation answers,
which is `identity_mismatch`. A new row is named `displayName`, or as the other
Mac calls itself, or by the address. After a lost reply, adding again with a new
code gives the same row.

Add and Rename trim surrounding whitespace from display names. Invalid UTF-8
fails with `invalid_request`, and a trimmed name over 255 bytes with
`name_too_long`. Rename also rejects an empty name.

Rows contain `id`, `displayName`, `installationID`, and `status`.
In `servers.list`, for the direct signed owner GUI only, a server added with a
code also has `routes`, the addresses it is reached at:
`[{"kind","address","status"}]`. `kind` is `lan` or `vpn`, `lan` first. Listed
are the IP addresses the other Mac reported, the one in use if it is not among
them, and, when there is nothing else, `typed`. Host names are dialled but not
listed, except one that is in use through an IPv6 address. `status` is
`in_use` for the one in use, `unreachable` when the last try failed and `ready`
otherwise, also when it was never tried. A new connection forgets the failures
of earlier attempts. It is left out while the row is off.
A route is not tested only to list it.
`profileID` is absent from a server that was added with a code.
A connected row has `route`, the way it is reached: `lan`, `vpn`, or `ssh`.
A network address is of the kind the other Mac reports for it. One it does not
report is `vpn` in `100.64.0.0/10` and `lan` otherwise.
Optional fields are `color` (`#RRGGBB`, owner GUI only), `disabled` (`true`
when turned off; omitted when enabled), `profileLabel` and
`target` from the most recently loaded SSH profile (absent once a reconnect
finds it deleted), and `hostname`,
`protocolVersion`, `minimumProtocolVersion`, `build`, `serverVersion`, and `deviceKind` from the last
verified probe in this process. `local` carries the same optional `minimumProtocolVersion`;
clients that do not know it ignore it. A row gets the least-used default colour on its first successful
connection and keeps it across reconnects. Status is `connecting`, `connected`,
`offline`, or `off`. Offline rows have `reason: {"code":"..."}`. Off rows have
`disabled: true`, no `reason`, and no `endpoint`. A connecting row can
retain its last offline reason. Only connected rows have
`endpoint: {"socketPath":"<absolute local path>","epoch":"<remote process ID>"}`.
The installation ID and epoch are 32 lowercase hex characters. A socket path
is valid only for its published attempt. Clients validate the installation ID
and epoch on the forwarded connection and refresh the list on a mismatch.
A successful probe with unchanged identity does not advance the cursor.

An Add error has the standard `code` and `message` fields, with `phase` when a
connection or save step failed. Phases are `connect`, `findServer`, `pair`, and
`checkVersion`. Use the phase to place the error in the Add sheet. The same
reason codes can appear in a saved row where applicable.

| Code | Meaning |
| --- | --- |
| `profile_missing` | The local profile is absent, invalid, or unreadable. |
| `host_key` | OpenSSH reported failure to verify the host key. |
| `key_login_required` | OpenSSH reported failed noninteractive authentication. |
| `ssh_failed` | Connection, discovery, forwarding, or the initial handshake failed without a more specific diagnosis. |
| `server_not_running` | Discovery found no socket, or OpenSSH reported a refused or missing remote Unix socket. |
| `viewer_version_lower` | The viewer has the lower version in the first failed comparison. |
| `remote_version_lower` | The remote has the lower version in the first failed comparison. |
| `version_mismatch` | Legacy viewer helpers report an undirected terminal protocol mismatch. |
| `network_unreachable` | No signed-in stream opened at the network address, or the check on it failed without a more specific diagnosis. That includes no route, a TCP timeout, and a connection reset or closed half way, which a server that is stopping also does. |
| `network_refused` | Nothing accepts connections at the network address (`ECONNREFUSED`), or the server answered 503 `network_off`. |
| `network_silent` | TCP connected, then no TLS or HTTP answer came in time. |
| `name_not_found` | The host name did not resolve, which for a `.local` name is a timeout. |
| `not_ibudo` | Another program answered: its bytes are not TLS or, when adding by code, its HTTP answer is not an ibùdó server's. A saved server sees `identity_mismatch` when that program speaks TLS. |
| `public_address` | Adding only: the address is not private. A saved row whose name now resolves to a public address reports `network_unreachable`. |
| `wrong_code` | The code is wrong or malformed. |
| `code_expired` | The code has expired, was already used, or had too many wrong tries. |
| `network_unavailable` | The other Mac could not save the pairing. |
| `name_too_long` | Adding or renaming: the display name is over 255 bytes. |
| `not_paired` | The other Mac refuses this one's secret, or none is saved. |
| `identity_mismatch` | A saved server's endpoint answered with a different installation ID, or a network address answered with a different key. Adding by code: a Mac claims to be one that is saved, but has a different key. Retry keeps the original pin. |
| `duplicate_server` | Adding reached this Mac's installation or, with a new profile, one already saved. |
| `saved_over_ssh` | Adding by code: the Mac is already saved with an SSH profile. |
| `connection_lost` | An established connection ended, its health probe failed without a specific diagnosis, or its remote epoch changed. |
| `registry_unavailable` | The registry is invalid or unreadable, could not be saved, is stopping, or has reached its 64-row limit. |

The probe accepts overlapping terminal ranges (see Terminal protocol range), checking
`hello` first, and requires the host envelope version to equal 1 in a framed `server.info`
reply with the matching request ID. A malformed advertised range fails as `ssh_failed`.
Over the network, a probe that would fail as `ssh_failed` fails as
`network_unreachable`. A successful probe carries the remote's normalised range. Retry and live monitoring use the same comparison. A
saved row retains a known mismatch while a new connection attempt is in progress.

Invalid payloads use `invalid_request`. Mutation requests from other peers
use `local_owner_required`. Standard envelope errors still apply. Errors and
saved state do not contain SSH output or credentials. List retains the entry
revision, so a racing publish either appears in the snapshot or wakes the
next `changes.wait`. After a lost reply to an Add by profile, refresh and look
up the row by `profileID` before attempting another Add.

Discovery uses the owner's normal SSH config, including host aliases, agent
settings, and proxies. It passes the local daemon socket's path relative to
the owner's home as a quoted argument to a read-only command. The command looks
for that same relative path under the remote account's home. This preserves
namespaces such as `IbudoDebug`. A local socket outside the home uses
`Library/Application Support/Ibudo/server/server.sock` as the relative path.
Use a disposable account when testing that fallback. Host-key policy comes
from the profile and SSH config. Batch mode prevents interactive prompts.
SSH runs in its own process group with `ForkAfterAuthentication=no`, so config
cannot detach the forward from its supervisor. `RemoteCommand=none` is
forced so config cannot block discovery. Discovery clears all forwards. The
forward forces `ClearAllForwardings=no` to keep its `-L`, so forwards from the
SSH config also open on it. A socket path containing `:`, `\` or `${` is refused.

The daemon writes version 2 `remote-servers.json` in its state directory and
also reads version 1. It persists only row ID, profile ID, display name,
installation ID, colour, disabled state (`disabled: true` when off), and, for a
server added with a code, a `network` part:

```json
{"key":"<base64url SHA-256, 43 characters>","port":2704,"typed":"10.0.10.10",
 "addresses":[{"address":"10.0.10.10","kind":"lan"}]}
```

A row has either a profile ID or a `network` part, and no two rows share a
profile ID. `network` has `typed`, up to 32 `addresses`, or both. Each is an IP
address or a host name of at most 253 characters, and an entry of `addresses`
has a `kind`, `lan` or `vpn`. It holds no secret.
`servers.list` leaves it out because any peer can list. A
malformed or unreadable file leaves this registry unavailable.

`addresses` are those the other Mac reports in `server.info`'s `network`. They
and `port` are saved whenever a check shows the saved `key` and something new. Only private IP addresses and names ending in `.local` are
kept, and an address that is no longer reported is dropped. A list with none to
keep leaves the saved ones, and another `key` changes nothing. `typed` is never
replaced by a report.

The secrets are in `remote-server-keys.json` beside it, mode 0600:

```json
{"version":1,"secrets":{"<installation ID>":"<secret>"}}
```

A secret is saved before the row that needs it and deleted after its row. An
unreadable keys file leaves SSH rows working; network rows are `not_paired`,
and only pairing writes over the file.

Connecting over the network tries the addresses in stages: first the `lan` ones,
names and `typed`; 300 ms later the `vpn` ones, or at once when nothing before
them is still running. The first try that passes the full check (key, versions
and installation ID) wins, and the others are cancelled. A `typed` address in
`100.64.0.0/10` counts as `vpn`, and so does any address this Mac reaches
through a VPN, which can also carry the addresses of a home network. Each `lan`
dial has 2.5 seconds, each `vpn` one 10, and the whole attempt 25. When nothing
passes, the reason is the first of these that applies: `not_paired`, a version
code, `identity_mismatch`, `network_silent`, `network_refused` and `not_ibudo`;
then `name_not_found` if every try failed that way; else `network_unreachable`.

A network connection keeps the same local socket and channels opened ahead, with
one signed-in stream for each and no second forward. It opens few ahead, and
more once they run out, because each costs a slow VPN relay about 4 KB and three
round trips. A name is resolved once, when connecting. One more connection is
opened before all of these, as part of the first check, and never again. It
carries nothing and stands for the others. The link is checked at once, instead
of at the next check, when that connection ends, when a stream cannot be opened,
and when something sent on an `attach` stream gets nothing at all back for 1
second. Nothing is sent again. A row that is `not_paired` stays offline without
retrying, and `servers.kick` does nothing for it: `servers.retry`, turning it
off and on, or adding it again tries once more.

Over the network a check also pings that connection, as new connections can work
while every open one has died. An ended or unanswered ping fails the check like
a lost connection. When a check has not answered after 1 second, or 2.5 over
`vpn`, or ends with `connection_lost`, the daemon also connects anew, to every
address, while the old connections stay. It gives this until 6 seconds after the
check began, or 12.5 over `vpn`. If what answers is another server run (epoch), the link ends. If the ping
has been answered by then, the open streams are fine: at the same address only
the new connection of the check was bad, and the link stays as it is; at another
address new streams go there and the open ones stay. Otherwise the link moves to
what answered, and new streams use the new way. The streams on the way it leaves
are closed: at once at the same address, where the ping left first and needs
fewer round trips, or once the ping has had its 1 or 2.5 seconds at another,
which can just be nearer. The local socket, and so the row's `endpoint`, stays,
and `route` may change. Each check also asks the earlier ways that still carry
streams: one that neither answers nor delivers anything in 1 second, or 2.5 over
`vpn`, is closed. A `servers.kick` during this tries every address anew, beside
what is under way and within the same time, and a new check follows, as the
network may have gone since the ping was answered. If nothing answers, a failed
check ends the link, and an unanswered one does so at its own limit unless the
app's streams still receive data.

While a row is connected over `vpn`, the daemon looks for the Mac on the local
network every 60 seconds and on `servers.kick`. It tries the `lan` addresses that
no VPN carries at once and takes one that passes the check and reaches the same
server run. The local socket, and so the row's `endpoint`, stays, and `route`
changes. New streams use the new way. Open ones stay on the old way until they
end, which is closed after the last. A link that fails ends as a whole: its
streams are cut and the next link has a new socket. A network address that fails
within a minute of being taken is left alone for 5 minutes, unless the server
has just been reached there again, and connecting tries it only when nothing
else works. `servers.retry`, turning the row on and a link to another server run
end that early.

A row with an SSH profile is turned off after about 10 minutes of failed
reconnects, and records `remote_server.reconnect_gave_up`. One with a network
part is never turned off by itself, as such a Mac comes and goes.

The daemon reloads saved rows at startup, leaves disabled rows off without
starting connection attempts, and retries enabled rows with increasing delays up
to 30 seconds. While connected, it uses fresh connections for `hello` and
`server.info` every 15 seconds with a single deadline of 5 seconds, or 10 over a
VPN. Retry, Remove, turning a server off, and graceful shutdown reap the owned
SSH children and remove their private socket directories. A daemon killed with
SIGKILL can leave an orphan.

### Host file uploads

The server advertises `files.upload.destination`, `files.upload.begin`,
`files.upload.beginHost`, `files.upload.append`, `files.upload.commit`,
`files.upload.status`, `files.upload.cancel`, and `files.upload.release` in `server.info.methods`.
These use the host service envelope and its installation/epoch validation.
`begin` requires a live ordinary terminal on this server. `beginHost` uploads
directly to the server filesystem. Managed SSH terminals use their own protocol.

- `destination {terminalID}` returns `{home,directory,source}`. A valid last
  OSC 7 report gives source `osc7`. With no report, the server uses the terminal's
  launch directory and source `launch`. An unusable directory returns an empty
  `directory` and source `unusable`, so the viewer can require folder selection.
- `begin {terminalID,directory,name,size,collision}` pins the approved absolute
  directory and opens a private sibling partial. `name` is one UTF-8 basename
  of at most 255 bytes without control characters. `collision` is `keepBoth`,
  `skip` or `replace`. Each file may be at most 1 GiB. Thirty-two uploads per server
  may be in flight. Optional `executable` saves the file as 0700 instead of
  0600.
- `beginHost {directory,name,size,collision,destinationIdentity?}` requires an
  explicit absolute directory and rejects `terminalID` and `stageID`. It uses
  the same partials, limits, collision policies and receipts as `begin`.
- A non-staged `begin` or `beginHost` receipt also includes `destinationIdentity {device,inode}`,
  two unsigned 64-bit integers identifying the pinned directory. A batch sends
  the first receipt's identity as `destinationIdentity` on later uploads.
  If the directory is missing or has a different identity, both methods return
  `stale_destination` before creating a partial. Omitting the identity allows
  each upload to open the current directory independently.
- `append {id,offset,data}` accepts up to 1 MiB of raw bytes encoded as base64 at the
  exact received offset, up to the declared size. After an interrupted response,
  use `status {id}` to recover that offset before deciding whether to resend.
- `commit {id,digest}` takes the streamed SHA-256 as 64 hexadecimal digits.
  The server checks the size, digest and pinned directory before publishing.
  For terminal-bound uploads it also checks the original terminal. Keep-both
  adds a numbered suffix on collision. Skip keeps the existing entry. Keep-both and skip publish with a hard link so they never
  overwrite; a volume without hard links, such as exFAT, claims the name with
  an empty file and renames over it. Replace atomically replaces a file or
  symlink entry and refuses a directory.
- Both begin methods fail with `server_stopping` once graceful shutdown starts.
  Shutdown removes the partials of active uploads.
- Receipts contain `id,state,size,received`, with `path` for `published` and
  `skipped` and an `error` code for `failed`. Other states are `staging` and
  `cancelled`. Repeat commit or query status on the original ID after an
  interrupted commit response. A changed server epoch leaves the result
  unconfirmed. Only the original authority class can use the ID.
- `cancel {id}` removes an unpublished partial and preserves a published
  receipt. `release {id}` discards the operation and any remaining partial.
  Idle operations and receipts expire after ten minutes. At most 128 terminal
  receipts are retained. A process crash may leave a partial in a picked folder.

### Folders and executable files

A server that advertises `files.mkdir` also accepts the optional upload fields
below. An older server rejects unknown fields, so send them only when true and
only to an owner that advertises the method.

- `files.mkdir {path}` creates one folder, never its parents, and replies as
  `files.stat` does. It follows symlinks on the way to the parent. A folder
  already there is `exists`; anything else there, a symlink to a folder
  included, or a parent that is a file is `not_directory`. A missing parent is
  `not_found`.
- The managed SSH helper does the same as `fs.mkdir {root,path}` through
  `ssh.files.request`.
- A base64 `files.read` reply carries `executable: true` when the file's
  owner-execute bit is set. `fs.read` does so only when the request sets
  `executable`, because v0.5.0 viewers reject unknown reply fields.
- `ssh.upload.begin` accepts `executable`. `ssh.copy.begin` takes it from the
  source.
- `ssh.upload.begin` and `ssh.copy.begin` accept `quiet`, which records no
  `ssh.transfer` Activity events for that upload.

### Forwarded clipboard staging

The same host service advertises `files.paste.begin` and `files.paste.finish`.
The viewer uses both plus the upload methods to stage a clipboard selection on
the same installation and epoch as its ordinary terminal.

- `files.paste.begin {terminalID,kind,count}` returns
  `{id,state:"staging",directory}`. Kind is `png` with count 1 or `files` with
  count 1–32. The server creates a private mode-0700 batch directory under
  `os.TempDir()/ibudo-paste`, itself mode 0700.
- A staged `files.upload.begin` sends `stageID`, omits `directory` and
  `destinationIdentity`, and uses `keepBoth` on the original terminal. The batch
  accepts up to 32 files and 256 MiB total. A PNG batch accepts one `image.png`
  up to 64 MiB. The 32 KiB chunks and 32 in-flight uploads are shared with
  picked-file transfers.
- `files.paste.finish {id,disposition:"keep"}` seals a complete batch and
  returns `{id,state:"sealed"}`. Only then may the viewer paste the committed
  paths. Repeating keep returns the same state and preserves its seal time.
  `disposition:"abort"` cancels outstanding uploads and removes the batch, even
  after sealing. Repeating abort is safe.
- The server sweeps its staging root at startup and before new batches. A
  sealed marker and the directory mtime determine retention. Sealed batches
  expire after 24 hours. Unsealed batches expire after 10 minutes idle.

### Owner terminal tools

An owner server advertises `tools.read` and `tools.action` together.

`tools.read` accepts `{"terminalID":"pane-id"}` and returns the terminal ID,
`state`, and an opaque `incarnation` when a bridge exists for that PTY.
`available` includes the existing tool snapshot with its original revision.
Every reply carries `toolsRevision`. A snapshot stays valid until a later read
replaces it: registrations do not expire, and the helper removes them when the
tool exits. Viewers re-read only after `changes.wait` on the `tools` domain, sent
with their terminal's ID as `toolsTerminalID`, reports a newer `toolsRevision`. `unavailable` omits the snapshot. Reattaching
preserves the incarnation. A
replacement PTY has a new one. Managed SSH continues to use its SSH exchange.

`ssh.tools.read` accepts `{connectionID,generation,sessionID}` and returns `{snapshot?,toolsRevision}`.
`toolsRevision` is read before the snapshot. A newer helper snapshot stamps the SSH terminal's
(`ssh-<connectionID>`) tools revision and wakes `changes.wait` on `tools` for that terminal in
`toolsTerminals`; it does not move the host revision or `sshConnections`.

`ports.scan` returns the TCP ports the server's machine listens on:
`{"listeners":[{"port":3000,"pid":123,"command":"node","addresses":[{"address":"127.0.0.1"},{"address":"::1","ipv6":true}]}]}`.
There is one row per port and process, sorted by port then PID; `pid` and `command` are omitted
when unknown, and `ipv6` when false. Addresses have no brackets, and `*` is macOS's wildcard.
Replies carry at most 256 rows and 16 addresses per row; the rest are dropped. Scans give up after
5 s, and callers that overlap share one scan. Errors are `timeout`, `cancelled`, `too_large` and
`internal_error`.

`ssh.ports.scan` accepts `{connectionID,generation,sessionID}`, all required, and returns the same
result for that SSH host, scanned by its remote helper. It only reads. A Linux host lists every
user's listeners and names only the SSH user's own processes. The server waits 10 s for the
helper. Errors add `invalid_request`, `unavailable`, `stale_generation`, `stale_session`,
`helper_unavailable` and, for a helper that cannot scan, `unsupported_method`.

`tools.action` accepts `{"terminalID":"pane-id","incarnation":"opaque","action":{...}}`.
The action uses the tool snapshot's address, registration ID, registration
generation and capability ID. Supported methods are `tool.tmux.select`
with `targetKind` and `targetID`, and `tool.nvim.open` with
`absoluteRemotePath` and optional `openMode` (`current_window`,
`vertical_split` or `horizontal_split`). Success returns an empty object.
Before dispatch, the server verifies the host identity, PTY incarnation,
registration lifetime, live foreground process or tmux client ownership,
and action target. Neovim paths must be clean, absolute, and free of
control characters. Helper paths, IPC sockets, and channel secrets stay
server-side.

#### `tools.open`

`tools.open` is `:IbudoOpen` from the Neovim plugin. It is not a host service
method: the plugin reaches the server through the host tools helper, locally or
over a managed SSH connection, and the server answers it directly. No app claims
it, so it needs no app to be showing the tab.

1. The server checks that the request still comes from the live terminal (or
   the managed SSH pane's ready helper) and reads the source pane's tab. The
   root is Neovim's working directory when it contains the file, else the
   file's folder.
2. With no lock held, it checks the path by the `link.open` rules for a file: a
   link that leaves the root opens its target, rooted at the target's folder,
   and a path that is not a regular file is refused. Unlike `link.open`, every
   folder is refused, and a path that does not exist still opens, so an unsaved
   buffer gets its missing preview.
3. One session write creates the preview in the source pane's slot, as
   `pane.create` does, or reuses a preview that already shows the file. The
   write first re-reads the source pane: one that moved to another tab, exited,
   or is no longer bound to the same connection is refused at once.
4. The batch carries `reveal:{paneID,sourcePaneID}` with the preview's pane ID.
   A reused preview records a batch with no rows and the same `reveal`.

The plugin gets the outcome immediately: success, or a refusal code
(`link_is_directory`, and `link.open`'s refusals for a file except
`link_not_found`: `link_loop`, `link_not_regular`, `link_unresolvable`,
`link_timeout`; `invalid_request`, `helper_unavailable`, `stale_tool_identity`,
`stale_tool_context`, `invalid_location`, `internal_error`, or a storage
code). The whole open has 4 seconds, less than the plugin waits for its helper:
an open that runs out of time, in the check or waiting for the write, answers
`link_timeout` and writes nothing.
