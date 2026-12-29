# Forwarded workspaces: a better SSH path, then HTTP

Date: 2026-12-29.
Status: both parts are agreed. Part 1 is being built. Part 2 has not started.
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

These links are simulated. Nothing has been measured from a real network away from home.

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
- Keep about 8 fresh and 4 greeted. A first load opens about 10 calls and 3 panes within 170 ms, and a workspace switch opens 3 to 6 calls.
- The app's `hello` is answered with the reply that this exact channel received, so the app's identity check stays honest.
- Before handing a channel out, check that the server has not closed it. A restarted server closes them all, which is how old ones are thrown away.

**Two connections.**

| Connection | Carries |
| --- | --- |
| Typing | `attach`, `session`, `changes.wait`, `server.info`, health check |
| Bulk | every other `service` call, `relay` |

For a stream that starts with `hello`, answer it, read the next line, then choose the connection. If the stream moves to the bulk connection, both channels must report the same server ID.

**Health check.** Run it on the typing connection. Treat recently received data as proof that the link is alive, and do not drop the link on one failed check.

## Details to get right

- `probe` clears ssh's error output before it checks, then reads that output to explain a failure. Channels opened in the background also write there, so they must not disturb the explanation.
- If the second ssh cannot connect, run everything over the first. Do not report the server as offline.
- Key agents that ask for approval each time may ask twice.
- A pane's own history shares its stream with its typing. The median is 6 KB and the largest seen was 1.6 MB, so leave it.
- Opening 150 channels in the same instant overflows ssh's local queue. Filling the pool one after another avoids it.
- Idle channels cost the other Mac about 35 KB of memory and one open file each. The server sets no time limit on the first line, so they can wait forever. `MaxSessions` in sshd does not limit them.

## Limits

- On a clean link that is simply full, the second connection barely helps: 138 against 146 ms.
- SSH cannot survive changing networks. macOS drops the connection after about 19 seconds of outage and Ibudo reconnects.

## Slices

1. The front, with channels opened ahead, over one ssh connection.
2. The second connection and the new health check.
3. Optional: Git, Activity, Snippets and GitHub refreshes ask for `server.info` each time. Using the saved handshake (`verifiedHandshake` in `ServerServiceClient.swift`) saves one call per refresh.

## How to prove it

Rerun the three live tests with the kit below and compare with the tables above: call and pane times at 80 ms, typing during page loads at 1% loss, and restarting the other server. Go tests cover routing by first line, throwing away closed channels, the server ID check, and falling back to one connection.

---

# Part 2: HTTP

## Decisions

| Topic | Decision |
| --- | --- |
| Who it is for | Macs first. A web browser, iPhone or iPad should be possible later. |
| Sign-in | A one-time code shown on the other Mac. |
| Route | Ibudo picks. HTTP when it works, otherwise SSH. The row says which one is in use. |
| SSH fallback | Only when that Mac also has an SSH profile. Without one there is no choice to show. |
| Networks | Private networks only: home and mesh addresses, never public ones. |
| Default | Off until "Allow connections over the network" is turned on for that Mac. |
| A Mac already added over SSH | Gets HTTP by itself once that Mac allows network connections. No code. SSH access already gives full use of the account, so a code would add no protection. |
| A Mac added with a code | *Add SSH Route…* gives it an SSH profile later. |
| Where routes show | Under each server in Settings. |

## Why HTTP and not QUIC

With one WebSocket per stream, typing is as fast as QUIC or faster under load. QUIC is better at surviving drops and connects about twice as fast. HTTP also opens the door to browsers and phones, and it is simpler to run and debug.

One shared WebSocket is the trap. It stalls as badly as SSH does today.

## Connection

- The same front from Part 1. HTTP is another way to open a channel, so Part 1 is not throwaway work.
- One WebSocket carries exactly what one Unix socket connection carries today. A few are opened ahead.
- A WebSocket cannot close one direction only, and browser panes rely on that (`relay.go`, `LoopbackRelay.swift`). It needs its own "end of input" message.
- Network streams must never count as the owning app. The server recognises its owner by code signature on the local socket. A stream from the network goes to the handler marked as a guest and must not be passed on through the local socket. This keeps settings, credentials and the server list closed to it, as they are over SSH.

## Pairing

1. On mini, *Pair a Device…* shows an address and a 12-character code. It works once, expires after 10 minutes and allows few attempts.
2. On book, *Add Server… → Code* takes the address and the code. *Copy Link* fills in both. A QR code can come later for phones.
3. Both sides prove that they know the code, tied to that exact encrypted connection. Someone in the middle cannot take the pairing over.
4. book saves mini's key and its own secret. From then on it only talks to a server that has that key, whatever the address.
5. mini lists book under *Paired devices*. Removing it there closes its connections at once.

A paired device can use the terminals as you, exactly as over SSH. The switch says so.

A Mac that is already connected over SSH skips the code. It asks for a secret over the SSH connection and saves it with the other Mac's key and addresses. Only a connection to the Unix socket may ask, never one from the network, so a paired device cannot pair others. If the owner removes a device, it has to use a code to come back.

Pairing works in one direction, as adding a server does today. For mini to open book, pair the other way too.

## Choices already made for the builder

- **TLS:** each Mac makes its own key once and signs its own certificate. The other side checks the key, not the name or the date. TLS 1.3 only.
- **Port:** 4283, which IANA has not assigned. If it is taken, Settings says so.
- **WebSocket library:** `github.com/coder/websocket`. The test bench used it.
- **Secrets:** in a private file next to `remote-servers.json`, as SSH keys are. The Keychain can ask for permission again whenever the server binary changes.
- **Browsers:** a request with an `Origin` header is refused until there is a browser client.

## Finding routes

T3 Code does this well, and it needs no mesh-specific code. That is how it finds a NetBird address.

- The server lists its own network addresses and sends them to paired devices while connected. The viewer saves them, so it can still find that Mac after moving to another network.
- Keep real interfaces (`en*`) and VPN tunnels (`utun*`). Drop bridges and virtual machine networks. On our two Macs this kept the home and NetBird addresses and dropped nine OrbStack ones.
- Accept private ranges, `100.64.0.0/10` (used by meshes; Go's `IsPrivate` does not include it) and private IPv6. Refuse public addresses in both directions.
- Prefer the home network, then VPN, then SSH.
- When connecting, try the last route that worked first. Give the direct routes a short head start over SSH.
- While connected, look for a better route about every minute and after a network change. Connect the better one beside the current one, then move new streams over. Leave a route alone for a few minutes if it keeps failing.
- Check the other server's key before sending the secret. A private address on another network can belong to someone else's machine.

Changing route does not reload the app, because the socket path and the server ID stay the same. Open panes keep their stream until it ends or its route drops, and then reattach as they do today.

## One Mac, one row

- A Mac is identified by its installation ID. Adding by code a Mac that is already saved over SSH adds a route to the same row. Today that fails with `duplicate_server`.
- `remote-servers.json` requires an SSH profile on every row, and one bad row makes the whole file invalid. It needs version 2, with the profile optional and the paired key and addresses added. Existing files are carried forward.
- *Add SSH Route…* connects with the chosen profile first and refuses it if a different Mac answers.
- Removing the SSH route from a paired Mac leaves the HTTP route working.

## Screens

Mockup: `~/Library/Caches/ibudo-research/transports/mock-http.html`, in the look of the Settings restyle.

| Place | Change |
| --- | --- |
| Settings → Servers → This Mac | Switch "Allow connections over the network", with the addresses under it |
| Settings → Servers → Paired devices | New list, *Pair a Device…*, and *Remove…* on each device |
| Add Server | Choice of *Code* or *SSH profile* |
| Server row | "Connected · Local network", "· VPN" or "· SSH". Opening the row lists the routes, with *Add SSH Route…* when there is no SSH one |
| Offline messages | Say why: not reachable, no longer paired, or network connections turned off |

## Slices

1. The listener, its key, pairing and paired devices, with their screens.
2. The HTTP route in the front, the new file version and Add Server by code.
3. Finding routes, choosing between them and moving to a better one.

Later, not now: phone app, browser client (it cannot check a saved key, so it needs another way to trust the Mac), QR code, and a list of nearby Macs.

## To check when planning

- Whether macOS shows a firewall prompt for the listener, or a Local Network prompt when the viewing Mac's server connects directly.
- A test from a real network away from home.

---

# Test kits

All in `~/Library/Caches/ibudo-research/transports/` on mini.

| Folder | What it does |
| --- | --- |
| `front/` | Prototype of the front: `front ssh SOCK [SOCK2]` for Part 1, and a QUIC version |
| `delay/` | ssh `ProxyCommand` that adds a set delay |
| `live/` | Two connected servers with the real app: `two.sh`, `cond.py`, `load.py`, `measure.py`, `watch.py`, `burst.py` |
| `bench/` | Transports compared in Docker: `ws.sh`, `outage3.sh` |
| `addrs/` | Lists the addresses a Mac would offer |

T3 Code reference, commit `7cc9bb6eb`, cloned at `~/Library/Caches/ibudo-research/t3code`: `apps/server/src/environment/DirectEndpoints.ts`, and `routes.ts`, `driver.ts` and `supervisor.ts` in `packages/client-runtime/src/connection/`.
