# Forwarded workspaces: a better SSH path, then HTTP

Date: 2026-12-29.
Status: both parts are agreed. Part 1 is built. Part 2 is being built.
Tracking: Kaneo IBD-976 (Part 1) and IBD-977 (Part 2) and their subtasks.

This extends the [remote servers design](2026-11-23-ibudo-remote-servers-design.md). Part 2 replaces its rule of "no HTTP and no network listener". Everything else there still holds: a workspace belongs to one server, and an unreachable server never causes work to run locally.

## Goal

Forwarded workspaces should feel close to local when you are away from home. SSH keeps working for people who prefer it.

At home nothing here is noticeable. The other Mac is 1 to 3 ms away, so even the slowest path feels instant.

## Rules

- No Tailscale, NetBird or Tailcat integration. A mesh is just another address the other Mac has.
- The app and the terminal protocol stay the same. The app keeps dialling a local Unix socket and does not know which route is behind it.
- Earlier decisions stand: no custom TCP connector for SSH (IBD-841). Channels opened ahead were declined for home use, where they save about 7 ms (IBD-687). Part 1 brings them back for use away from home.

## What is slow today

The viewing Mac's server runs one `ssh -N -L`. The app dials the forwarded socket, and every call opens a new SSH channel.

| Action | Round trips today | Best possible |
| --- | --- | --- |
| Typing a key | 1 | 1 |
| One service call (Git, Files, Activity…) | 2 | 1 |
| Opening a pane or a browser connection | 3 | 1 |

There are two more problems on poor links:

1. **Typing shares one connection with everything else.** When a page or a large file loads, key presses wait behind it.
2. **Ibudo drops a link that still works.** The health check runs every 15 seconds and closes the link after one check that takes over 5 seconds. A busy link fails it. Seen live: `connection_lost` after 19 seconds of page loading, then a reconnect 2 seconds later.

## Measurements

Real app, second server in a container, 80 ms added there and back:

| | SSH today | Better SSH (prototype) |
| --- | --- | --- |
| One call | 169 ms | 86 ms |
| Opening a pane | 252 ms | 86 ms |
| Typing | 88 ms | 86 ms |

Same setup with about 1% loss and 20 Mbit, while three pages load through a browser pane:

| | SSH today | Better SSH (prototype) |
| --- | --- | --- |
| Keys shown within 2 s | 2 of 28, then 9 of 28 | 28 of 28, both runs |
| Typical delay | not meaningful | 86 ms |
| Link | dropped once | stayed up |

Transports compared without the app, typing while other panes load (median ms):

| Round trip and loss | SSH today | SSH, two connections | One shared WebSocket | One WebSocket per stream | QUIC |
| --- | --- | --- | --- | --- | --- |
| 40 ms | 146 | 138 | 205 | 45 | 82 |
| 80 ms, 1% | 1335 | 83 | 1401 | 91 | 111 |
| 160 ms, 0.5% | 2229 | 162 | 6702 | 162 | 175 |

Connecting at 40, 80 and 160 ms takes about 0.5, 1.0 and 1.9 s with ssh, and 0.17, 0.34 and 0.66 s with a WebSocket.

These links are simulated. A run over a phone hotspot is under Results in Part 1.

---

# Part 1: a better SSH path

## Design

The viewing Mac's server puts a small **front** between the app and ssh. It lives behind `Connect` and `Link` in `TerminalServer/internal/remoteservers`. `Link.SocketPath` becomes a socket that the front listens on, so the app, the protocol and the other Mac do not change.

```text
App ── Unix socket ──▶ front ──▶ channels opened ahead ──▶ ssh 1: typing, sessions, health check
                         └─────▶ channels opened ahead ──▶ ssh 2: other calls, browser panes
```

**Channels opened ahead.** The front keeps idle channels and hands one to each new stream, then opens a replacement.

- Two kinds are needed. *Fresh* channels are for `service`. *Greeted* channels have already sent `hello` and are for `attach`, `relay`, `list` and `terminate`. The server refuses `service` after a `hello`.
- Keep 8 of each kind. A first load opens about 10 calls and 3 panes within 170 ms, and a workspace switch opens 3 to 6 calls.
- The app's `hello` is answered with the reply that this exact channel received, so the app's identity check stays honest.
- Before handing a channel out, check that the server has not closed it. A restarted server closes them all, which is how old ones are thrown away.

**Two connections.**

| Connection | Carries |
| --- | --- |
| Typing | `attach`, `session`, `changes.wait`, `server.info`, health check |
| Bulk | every other `service` call, `relay` |

For a stream that starts with `hello`, answer it, read the next line, then choose the connection. If the stream moves to the bulk connection, both channels must have received the same `hello` reply.

The second ssh starts in the background, so connecting takes no longer. When it ends, it starts again after 5 seconds. If it cannot connect, it stays off until the next link, because some key agents ask the user for every login.

**Health check.** It runs every 15 seconds on the typing connection. When its answer takes over 5 seconds, data that arrived meanwhile proves the link is alive. A silent link is still dropped after one check.

The bulk connection has no such check. A large upload gets no answer until it ends, so the check would close a working connection. ssh's own keepalive, now 5 seconds on both connections, ends it about 20 seconds after the other side goes silent.

## Details to get right

- `probe` clears ssh's error output before it checks, then reads that output to explain a failure. The second ssh has its own output, and so cannot disturb the explanation.
- If the second ssh cannot connect, run everything over the first. Do not report the server as offline.
- Key agents that ask for approval each time may ask twice.
- A pane's own history shares its stream with its typing. The median is 6 KB and the largest seen was 1.6 MB, so leave it.
- Opening 150 channels in the same instant overflows ssh's local queue. The front opens at most 16 at once on each connection.
- Idle channels cost the other Mac about 35 KB of memory and one open file each. The server sets no time limit on the first line, so they can wait forever. `MaxSessions` in sshd does not limit them.

## Limits

- On a clean link that is simply full, the second connection barely helps: 138 against 146 ms.
- When a mesh sends traffic through its relay, both ssh connections share that relay. Typing during page loads then stays slow.
- SSH cannot survive changing networks. macOS drops the connection after about 19 seconds of outage and Ibudo reconnects.
- A Unix-socket forward in the user's own ssh config, with `StreamLocalBindUnlink yes`, moves to the second ssh and breaks if only that one ends. Any second ssh to the same host does the same.

## Slices

1. The front, with channels opened ahead, over one ssh connection (IBD-978).
2. The second connection and the new health check (IBD-979).
3. Opening a file or folder uses the saved handshake (`verifiedHandshake` in `ServerServiceClient.swift`) instead of asking for `server.info` first (IBD-980). Git and Activity do not wait for that call, so they gain nothing from this.

## Results

Real app, second server behind a simulated network, 29 December. Middle of 4 or 5 runs. "Before" is the old server. Only the file row also used the old app, so the folder gained a little more than shown.

| 80 ms there and back | Before | After |
| --- | --- | --- |
| Open a file | 498 ms | 172 ms |
| Open the Files panel | 507 ms | 265 ms |
| Open a folder | 338 ms | 183 ms |
| Refresh Git (5 calls, one after another) | 1087 ms | 649 ms |
| Open the Git panel | 1419 ms | 745 ms |
| Typing | 85 ms | 84 ms |

Typing while three pages load at 80 ms, 1% loss, 20 Mbit down and 5 up: before, no letter arrived within 2 seconds and the link dropped. After, 27 of 28 arrived, typically in 85 ms, and the link stayed up.

| Two Macs at home over a mesh | Before | After |
| --- | --- | --- |
| Open a pane | 9 ms | 4 ms |
| Typing while three pages load | 11 ms | 3 ms |
| Page speed | 242 Mbit/s | 245 Mbit/s |

| Phone hotspot, 412 ms through the mesh's relay | Before | After |
| --- | --- | --- |
| One call | 826 and 856 ms | 421 and 423 ms |
| Open a pane | 1414 and 1553 ms | 417 and 437 ms |
| Typing | 418 and 871 ms | 413 and 424 ms |
| Letters shown within 2 s while three pages load | 0 of 40, twice | 9 and 16 of 40 |
| Link while three pages load | dropped, twice | kept, twice |

That relay passed only 0.12 Mbit/s, measured with plain ssh, while the phone's own internet reached 23 Mbit/s.

Connecting takes the same time, and so does recovering after the other server restarts (10.6 s). When only the second connection goes silent, it ends after 18 seconds and a new one takes over 5 seconds later. An upload through a forwarded port finishes at 5 and at 2 Mbit/s.

The Git panel still waits for its calls one after another. That is now most of its time.

---

# Part 2: HTTP

## Decisions

| Topic | Decision |
| --- | --- |
| Who it is for | Macs first. A web browser, iPhone or iPad should be possible later. |
| Sign-in | A one-time code shown on the other Mac. |
| HTTP or SSH | One per Mac: the way it was added. To change it, remove the Mac and add it again. Over HTTP, Ibudo picks between the local network and VPN, and the row says which one is in use. |
| Networks | Private networks only: home and mesh addresses, never public ones. |
| Default | Off until "Allow connections over the network" is turned on for that Mac. |
| A Mac already added over SSH | Stays on SSH until it is removed and added with a code. |
| Where addresses show | Under each server added with a code, in Settings. |

Until 30 December a Mac could have both, with SSH as the fallback. The owner dropped that: both lead to the same address, so SSH only helped when port 2704 was blocked, or when HTTP failed on its own. It also had to be guarded against a paired Mac that claims to be one saved over SSH.

## Why HTTP and not QUIC

With one WebSocket per stream, typing is as fast as QUIC or faster under load. QUIC is better at surviving drops and connects about twice as fast. HTTP also opens the door to browsers and phones, and it is simpler to run and debug.

One shared WebSocket is the trap. It stalls as badly as SSH does today.

## Connection

- The same front from Part 1. HTTP is another way to open a channel, so Part 1 is not throwaway work.
- One WebSocket carries exactly what one Unix socket connection carries today. A few are opened ahead.
- A WebSocket cannot close one direction only, and browser panes rely on that (`relay.go`, `LoopbackRelay.swift`). It needs its own "end of input" message.
- Network streams must never count as the owning app. The server recognises its owner by code signature on the local socket. A stream from the network goes to the handler marked as a guest and must not be passed on through the local socket. This keeps settings, credentials and the server list closed to it, as they are over SSH.

## Pairing

1. On mini, *Link a Device…* shows an address and a 12-character code. It works once, expires after 5 minutes and allows few attempts. The address is the one in use, and a menu offers the others.
2. On book, *Link a Server… → Code* takes the address and the code. *Copy Link* fills in both. A QR code can come later for phones.
3. Both sides prove that they know the code, tied to that exact encrypted connection. Someone in the middle cannot take the pairing over.
4. book saves mini's key and its own secret. From then on it only talks to a server that has that key, whatever the address.
5. mini lists book under *Linked devices*. Removing it there closes its connections at once.

A paired device can use the terminals as you, exactly as over SSH. The switch says so.

Pairing works in one direction, as adding a server does today. For mini to open book, pair the other way too.

## Choices already made for the builder

- **TLS:** each Mac makes its own key once and signs its own certificate. The other side checks the key, not the name or the date. TLS 1.3 only.
- **Port:** 2704, chosen by the owner. IANA lists it for an old Microsoft remote-control tool for Windows, so a clash on a Mac is unlikely. If it is taken, Settings says so.
- **WebSocket library:** `github.com/coder/websocket`. The test bench used it.
- **Secrets:** in a private file next to `remote-servers.json`, as SSH keys are. The Keychain can ask for permission again whenever the server binary changes.
- **Browsers:** a request with an `Origin` header is refused until there is a browser client.

## Finding routes

T3 Code does this well, and it needs no mesh-specific code. That is how it finds a NetBird address.

- The server lists its own network addresses and sends them to paired devices while connected. The viewer saves them, so it can still find that Mac after moving to another network.
- Keep real interfaces (`en*`) and VPN tunnels (`utun*`). Drop bridges and virtual machine networks. On our two Macs this kept the home and NetBird addresses and dropped nine OrbStack ones.
- Accept private ranges, `100.64.0.0/10` (used by meshes; Go's `IsPrivate` does not include it) and private IPv6. Refuse public addresses in both directions.
- Prefer the home network, then VPN.
- When connecting, try the home network at once and VPN 300 ms later. The last route that worked is not remembered: at home it changes nothing, and away it would save 300 ms.
- An address counts as VPN when this Mac reaches it through a tunnel, even a home address: a NetBird network can carry those too.
- Open few channels ahead and more with use, and give a VPN address 10 seconds. Opening 32 at once choked a NetBird relay, and it never connected.
- While connected over a VPN, look for the home network about every minute, and at once when this Mac wakes or its network changes. Connect it beside the current one, then move new streams over. Leave an address alone for a few minutes if it keeps failing.
- Check the other server's key before sending the secret. A private address on another network can belong to someone else's machine.

Changing route does not reload the app, because the socket path and the server ID stay the same. Open panes keep their stream until it ends or its route drops, and then reattach as they do today.

## One Mac, one row

- A Mac is identified by its installation ID. Adding one that is already saved the other way is refused. Adding by code a Mac that was added by code before keeps its row, name and colour.
- `remote-servers.json` requires an SSH profile on every row, and one bad row makes the whole file invalid. It needs version 2, where a row has either a profile or the paired key and addresses. Existing files are carried forward.

## Screens

The owner approved these on a mockup. They follow the look of the Settings restyle.

| Place | Change |
| --- | --- |
| Settings → Servers → This Mac | Switch "Allow connections over the network", with the addresses under it |
| Settings → Servers → Linked devices | New list, *Link a Device…*, and *Remove…* on each device. While the switch is off, the list stays if it has devices, so one can be removed without letting it back in |
| Link a Server | Choice of *Code* or *SSH profile* |
| Server row | "Connected · Local network", "· VPN" or "· SSH". Opening a row added with a code lists its addresses |
| Offline messages | Say why: not reachable, no longer paired, or network connections turned off |

## Code layout

| Where | What it holds |
| --- | --- |
| `TerminalServer/internal/network` | Both ends of a network connection: the private-address rule, the key and certificate, the access file, the listener, `Conn` (a WebSocket as a `net.Conn` that can half-close), the pairing exchange, and dialling with a saved key |
| `TerminalServer/internal/server/host_network.go` | The `network.*` methods. It gives each accepted stream to `server.handle` |
| `TerminalServer/internal/remoteservers` | The viewing side: saved servers, routes and the front. It dials through `internal/network` |
| `IbudoServices/Server/NetworkAccessService.swift` | The app's calls to `network.*` |
| `Ibudo/RuntimeComposition/NetworkAccessRuntime.swift` | Their state for Settings |

`network.read` is the contract between the server and Settings:

```json
{"enabled":true,"listening":true,"port":2704,"error":"port_in_use","key":"<base64url sha-256>",
 "addresses":[{"address":"10.0.10.10","kind":"lan"}],
 "pairing":{"expiresAt":"2026-12-30T01:10:00Z"},
 "devices":[{"id":"<32 hex>","name":"book","deviceKind":"laptop","addedAt":"2026-12-30T01:02:03Z",
             "lastSeenAt":"2026-12-30T01:02:03Z","connected":true,"route":"lan"}]}
```

- `error`, `key`, `pairing`, `lastSeenAt` and `route` are left out when there is nothing to say. `addresses` and `devices` are always lists. `kind` and `route` are `lan` or `vpn`. Times are RFC 3339 in UTC.
- `error` is `port_in_use`, or `listen_failed` for anything else.
- The `network` change domain fires when any of it changes, except `addresses`, which are read when asked for. `PROTOCOL.md` lists the other exceptions.
- `server.info` carries `"network":{"port","key","addresses"}` only while the server is listening. Every peer may read it.
- `network.startPairing` returns `{"code":"K7QF3MXD9HTR","address":"10.0.10.10","expiresAt":"…"}`. The address is the listed one on the interface of the default route, else the first listed. With none, it is macOS's local host name (`scutil --get LocalHostName`) with `.local`: the Unix host name can differ and may not resolve on the other Mac.

Closing a stream must not lose the reply just written. A normal close therefore lets the other side read what was sent. Only removing a device or turning the setting off cuts streams at once.

## Slices

1. The listener, its key, pairing and paired devices, with their screens.
2. The HTTP route in the front, the new file version and linking a server by code.
3. Finding routes, choosing between them and moving to a better one.

Later, not now: phone app, browser client (it cannot check a saved key, so it needs another way to trust the Mac), QR code, and a list of nearby Macs.

## Checked on two Macs

- With macOS's firewall on, a signed build listens and accepts connections without a firewall prompt.
- macOS can ask for Local Network access when the viewing Mac's server connects to a local address. If that is refused, only VPN addresses work, which the guide says.
- Over a phone hotspot, the link moves to the VPN, and back to the local network after coming home.

---

# Test kits

The comparison kits were lost on 29 December, when a cleaner emptied `~/Library/Caches`. The live kit was rebuilt in `~/.ibudo-research/transports/` on mini.

| File | What it does |
| --- | --- |
| `setup.sh`, `launch.sh`, `quit.sh` | A separate copy of the debug app with its own settings |
| `other.sh`, `two.py` | A second server that plays the other Mac, and the connection to it |
| `net.sh` | Sets the delay, loss and speed between them |
| `swap.sh`, `pack.sh` | Runs the copy with today's server or the new one |
| `panels.py`, `cond.py`, `postup.py`, `freeze.py`, `outage.py`, `restart.py` | Timings and failure checks |
| `book/` | Runs a server on another Mac without the app and times it against mini |
| `README.md` | How to set it all up again |

T3 Code reference, commit `7cc9bb6eb`: `apps/server/src/environment/DirectEndpoints.ts`, and `routes.ts`, `driver.ts` and `supervisor.ts` in `packages/client-runtime/src/connection/`.
