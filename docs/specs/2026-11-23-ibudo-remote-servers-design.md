# Ibudo remote servers, Mac to Mac

Date: 2026-11-23.
Status: agreed direction from the IBD-5 brainstorm. Implementation has not started.
Tracking: Kaneo IBD-5 and its subtasks.
Newer: the [forwarded transport design](2026-12-29-ibudo-forwarded-transport-design.md) adds a network listener and an HTTP route beside SSH. Where this document says there is neither, that one holds.

This document fixes the goal, the rules and the decisions. It does not design each slice. Each subtask is self-contained, and its detailed design or plan is written when it is picked up.

It narrows the [2026-10-27 server architecture](2026-10-27-ibudo-server-architecture-design.md) to two Macs and replaces that document's transport section. Linux and other non-Mac hosts are out of scope (IBD-6).

## Goal

From the Ibudo app on one Mac, work in the workspaces of the Ibudo server on another Mac: see its real workspaces, use its running shells, and have every panel show that Mac's data.

## The rule

A workspace belongs to one server. Selecting a workspace selects its server, and everything in the app then reads from and writes to that server:

- terminals, file preview, Changes and SSH panes
- the Files, Git, Ports, Snippets, Activity and SSH Profiles panels
- the workspace list and its layout (tabs, splits, pane arrangement, names)

An unreachable server never causes anything to run or be saved locally in its place.

These stay on the viewing Mac: settings, keymaps, theme, the list of servers, browser panes, the clipboard, the Keychain, and which workspace and tab are selected.

## Shape

```text
App on book ── Unix socket ──▶ book's server ── owns ──▶ ssh -N -L (one per remote)
     │
     └── forwarded Unix socket ═════ SSH ═════▶ mini's server
```

- The app holds one connection per server: the local socket, plus one forwarded socket per remote Mac. Servers never talk to each other.
- The local server starts and supervises the background `ssh` forward, built from an existing SSH profile.
- "This Mac" is the server on the local socket. It is not a special case in the app.
- The wire protocol is unchanged: NDJSON on the server's Unix socket. There is no network listener, no HTTP or HTTPS, and no Tailscale- or NetBird-specific code. A mesh, where present, is only the route SSH travels over.

## Decisions

| Topic | Decision |
| --- | --- |
| Transport | OpenSSH Unix-socket forward to the remote server's existing socket. |
| Sign-in | Key or agent login only for the background connection. A host that asks for a password fails with a message to set up key login. Revisit after use. |
| Workspace and server | One server per workspace. No mixed panes. A single shell on another host inside a workspace is an SSH pane. |
| Where servers appear | Sections in the existing title-bar workspace switcher. No new title-bar control. |
| Numbering | Workspace numbers restart at 1 under each server. |
| Keymaps and addressing | Always act on the current workspace's server: `workspace:#N`, next workspace and previous workspace. Cross-server keymaps wait until usage calls for them. |
| Create Workspace | The footer and shortcut create on the current workspace's server. The "+" on a server header picks that server. |
| Panels | All six follow the workspace's server. Panel headers do not name the server; the title bar does. |
| Snippets and SSH profiles | Per server, as a trial. In a workspace on mini you see mini's. |
| SSH panes in remote workspaces | Offered. They run from the remote Mac with its profiles, keys, agent and known hosts. Prompts are typed in the pane. |
| Hidden in remote workspaces | Insert saved secret, Reveal in Finder, Restart Server. |
| Layout | Read and written through the server, with a revision check so one app cannot silently overwrite another's change. The Mac app on each machine still creates and upgrades the database file. |
| Two apps on one pane | The last resize sets the terminal size, as today. Revisit after use. |
| Offline server in the switcher | The header shows "Offline · Retry" with no workspace rows. |
| Offline panes | The pane shows that the server is offline, with Reconnect. The app retries in the background. |
| Remote lifecycle | Never restart a remote server implicitly. Protocol versions must match. Features are gated on the methods the server advertises. A Mac used as a remote starts its server at login. |

## UI

Closed switcher button:

```text
local     [1] base ⌄                 unchanged
remote    [1] api   ● mini ⌄
offline   [1] api   ○ mini ⌄
```

Open switcher, once a server has been added:

```text
 This Mac                          +
  1  base                          ✓
  2  scratch                  ✎  ⌫
 mini                           ●  +
  1  api                      ✎  ⌫
 book                  Offline · Retry
 ────────────────────────────────────
  + Create Workspace
    Add Server…
```

With no servers added, the switcher is as it is today plus "Add Server…".

- **Add Server…** is reachable from the switcher, Settings and the command palette. The user picks an SSH profile, the sheet shows the steps (connect, find the server, check the version), and the server is saved with its installation ID pinned.
- **Settings → Servers** lists This Mac first, then each remote with its SSH profile, state, version, Retry and Remove. Remove forgets the server on this Mac and changes nothing on the remote.
- **Connection errors** open a sheet with the target, the reason and its fix, and Retry. The app keeps retrying in the background.

Rex's session switcher, Remote Hosts settings and connection error sheet were the inspiration. They are not a pixel specification.

## Evidence

Verified by read-only probes from mini against book's production server, through `ssh -N -L` to its socket:

- `hello` (protocol 3), `server.info` (66 methods) and `list` answered with no server change.
- The forwarded peer is reported as `directOwnerGUI: false`, so owner-only actions stay local.
- `ssh.profiles.list` and `activity.health` answered for the forwarded peer.
- A request took about 2 ms, including opening a new SSH channel, on a LAN with 1 to 2 ms ping.

Read from source, not run:

- SSH connect, attach, input, helper upload, tools, uploads and Git have no owner-only check. The only owner-only paths are `storage.bind` and the protected socket used to insert saved secrets.
- The app looks up only its own terminal IDs in the server's `list`. No code was found that ends terminals it does not know.

Not yet tested: sleep and wake, WAN latency, large snapshots through the forward, dead-tunnel detection, Snippets through the forward, and an SSH pane opened by a forwarded peer.

## Slices

Build in this order. Each is a Kaneo subtask of IBD-5.

1. **IBD-139: Read and write workspace layout through the local server.** One Mac, no visible change.
2. **IBD-140: Give the app one connection per server.** One Mac, no visible change.
3. **IBD-141: Add a remote Mac and keep a connection to it.** Settings → Servers shows it connected.
4. **IBD-142: Show and open a remote Mac's workspaces from the switcher.** Terminals work in a remote workspace.
5. **IBD-143: Make panes and panels follow the workspace's server.**
6. **IBD-144: Apply another app's layout changes while running.**
7. **IBD-145: Make a Mac dependable as a remote server.** Start at login and version messages.

Found while planning:

- **IBD-146: Keep per-app view state out of the shared workspace layout.** Selected workspace and tab, and the window frame, stay with each app. Needed before IBD-142.
- **IBD-147: Refuse to open a database newer than the app supports.** Related to IBD-83, not required for this goal.

Slice plans live in `docs/plans/2026-11-23-ibd-*.md`. Their "Director amendments" sections override the plan body.

## Out of scope

- Linux and other non-Mac hosts, and a database created by the server (IBD-6).
- HTTP, HTTPS, Tailscale or NetBird as a transport, and any network listener.
- Password sign-in for the background connection.
- Cross-server keymaps.
- Port forwarding. Browser panes run on the viewing Mac, so `localhost` means the viewing Mac.
- Inserting saved secrets in remote workspaces.
- Updating a remote server from another Mac.

## References

- Brainstorm notes and explorer reports: `~/.cache/ibudo-research/2026-11-22-ibd-5/` on mini (`brainstorm-notes.md`, `ibudo-server.md`, `ibudo-client.md`, `transport-options.md`, `ssh-connect-non-owner.md`, `zed-remote.md`, `t3code-remote.md`, `rex-and-terminal-tools.md`).
- Protocol: [TerminalServer/PROTOCOL.md](../../TerminalServer/PROTOCOL.md).
- Earlier architecture: [2026-10-27 server architecture](2026-10-27-ibudo-server-architecture-design.md), [2026-11-21 server and client research](../research/2026-11-21-ibd-89-server-client-architecture.md).
