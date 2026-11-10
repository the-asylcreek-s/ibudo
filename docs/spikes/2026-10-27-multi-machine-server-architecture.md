# Multi-machine Ibudo: t3code, Rex and tmux research

Date: 2026-10-27. Status: research and recommendation, not an approved implementation specification.

The subsequent [Ibudo server architecture recommendation](../specs/2026-10-27-ibudo-server-architecture-design.md) applies the clarified server-owned session requirement to current code. It is the current recommendation for domain mapping, transport and migration; this document retains the supporting upstream research and experiments.

## Recommendation

Give Ibudo a persistent per-user server on each execution machine. Keep Swift/AppKit and Ghostty as the client. Evolve the existing Go helper into that server, reusing its filesystem, Git, shell integration and editor-context services. SSH is a possible initial transport to the server; the product is a server-owned Ibudo session. Make the local machine another server connection after the remote path works.

### Required product outcome, clarified by the user

Selecting a remote server selects the authority for the whole managed session. Creating a managed session on that server creates its records in that machine's Ibudo database. Its persisted workspace/tab/pane structure, terminal processes, working directories, files, Git operations and tool context belong to that server. Commands execute there under the server's account and execution environment. Another Ibudo client can discover and open that same managed session from the server.

The viewing Mac provides native presentation and input. It may cache server state and retain device-specific focus, viewport and window geometry, but its database is not the authority for the remote session. New panes inherit their session's server. An unavailable server must never cause execution or resource access to fall back silently to the viewing Mac. Switching the viewed server does not migrate or terminate existing sessions.

A remote shell attached to a locally owned Ibudo session does not meet this requirement. A persistent-terminal experiment is an engineering milestone, not a reduced product definition. The supplied Rex screenshot illustrates server-grouped session ownership and creation; it is not a request to copy Rex's UI.

For the first terminal increment, compare private tmux with ordinary attachment against a direct PTY plus headless `libghostty-vt`. tmux is the quickest proven execution-and-redraw baseline. Headless Ghostty already provides a portable emulator and substantial VT state export, making it a credible candidate for better native terminal fidelity. Keep Ibudo's pane layout native and use the same reconnect acceptance cases for both. Choose the default from the experiment rather than making tmux a permanent dependency at the research stage.

Keep remote context. Change its ownership from a particular GUI SSH pane to a durable server terminal and its tools. Track each viewer's selection separately. The information remains necessary even when execution moves behind a daemon.

The architecture is feasible with existing boundaries. The substantive changes are lifetime, identity, reattachment and shared-state authority. Transport selection is a smaller part of the work.

## Evidence and scope

Six explorer agents investigated t3code transport, client state, server execution, tmux/Rex, Ibudo remote services and Ibudo terminal/runtime ownership. The parent cross-checked the synchronization, terminal, browser and architecture paths.

| System | Inspected version | Evidence |
| --- | --- | --- |
| t3code | `e109dc8d89419ae8120110ab28a4c94c5a4f600b` | Public source and tests, checked out locally; tests not run |
| Ibudo | `5147fbe676b85f0a8cd33cfbad2f642f554fe1b5` | Current source, bundled Ghostty header, focused Go tests |
| tmux source | `8e2fdcf723dfe0040f79ad0e2e0222aa3c0b0654` | Public source and manual |
| Installed tmux | 3.8 | Isolated two-client runtime experiment; distinct from source pin |
| Running Rex | `0.0.1792813851-gc6927e`, API revision 7 | Read-only process/socket inspection and server-advertised API schemas |

This covers the end-to-end architecture relevant to multi-machine execution, including adjacent browser behavior. It is not a claim to have audited every file, feature or security property of t3code. No real provider agents were launched, and no existing Rex, tmux or Ibudo sessions were changed. No Swift/application source changed.

Source checkouts and captured Rex API descriptions are under `/Users/asyl/.cache/ibudo-research/2026-10-27/`. Public t3code links below are pinned to the inspected commit.

## What t3code actually does

### Each machine is an independent execution environment

A t3code server owns its projects, files, Git operations, provider processes, terminals and persisted orchestration state. Desktop, web and mobile clients talk to those servers. The desktop renderer follows the same remote boundary even for its bundled local server. More precisely, an environment identifies a server state directory, not physical hardware: two state directories on one machine can be separate environments.

The client combines environments in one UI. Matching repositories can appear in one project group, but their machine-specific checkouts and thread identities remain separate. Adding a project to another machine is an explicit clone/copy workflow. Selecting a machine for a new thread does not move existing processes there.

```mermaid
flowchart LR
    UI[Desktop / web / mobile client]
    A[Environment A connection]
    B[Environment B connection]
    SA[Server on machine A]
    SB[Server on machine B]
    UI --> A --> SA
    UI --> B --> SB
    SA --> PA[Projects, Git, agents, PTYs, database A]
    SB --> PB[Projects, Git, agents, PTYs, database B]
```

The implementation separates `apps/server`, `apps/web`, `apps/desktop`, `apps/mobile`, `packages/client-runtime`, `packages/contracts`, provider adapters, SSH/Tailscale packages and `infra/relay`. This is useful ownership separation to borrow; Ibudo does not need to adopt Electron, React or Effect.

Sources: [architecture overview](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/docs/internals/overview.md), [project grouping](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/packages/client-runtime/src/state/projectGrouping.ts#L288-L366), [explicit project cloning](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/web/src/components/AddProjectToMachineDialog.tsx#L153-L201).

### Identity is separate from the route

An environment has a stable ID. LAN, VPN, SSH and T3 Connect can be routes to the same environment. The client stores targets, connection profiles and credentials separately. Re-pairing through another address adds a route rather than another machine.

Onboarding fetches a public descriptor, checks the expected environment ID and protocol compatibility, redeems a one-time pairing credential, then persists the connection. Route probes check identity before sending credentials. Client entity references combine environment ID with entity ID, preventing collisions between independent servers. A path alone is never enough to identify a remote resource.

The frontend has one shared runtime with one independently scoped connection supervisor per environment. A failed host does not block other hosts. Registration is serialized per environment, and multiple UI consumers share the same connection owner.

Sources: [onboarding](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/packages/client-runtime/src/connection/onboarding.ts#L90-L157), [catalog](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/packages/client-runtime/src/connection/catalog.ts#L13-L101), [registry](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/packages/client-runtime/src/connection/registry.ts#L353-L479), [entity keys](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/packages/client-runtime/src/state/entities.ts#L48-L91).

### SSH installs or reaches an ordinary server

Desktop SSH setup uses the SSH package to start or reuse a server on the host, provision a matching release when needed, mint a pairing credential and open a local port forward. Application traffic then uses the ordinary authenticated HTTP/WebSocket protocol through that forward. Files, provider credentials and execution stay on the host.

Transport recovery and process ownership are separate. Replacing a stale SSH forward preserves the remote process. Explicit removal and normal app-manager teardown stop launcher-owned SSH servers, while an already-running external server is left alone. The local desktop-launched server also exits on launcher loss. A separately installed background service has its own lifetime. Therefore desktop-managed SSH is not by itself a promise that the remote server runs indefinitely after all desktop lifecycle actions.

A CLI/background deployment uses launchd or a systemd user service rather than depending on a terminal window remaining open. This is the deployment mode to borrow for Ibudo's persistent personal server.

Sources: [remote access](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/docs/user/remote-access.md), [SSH implementation](https://github.com/pingdotgg/t3code/tree/e109dc8d89419ae8120110ab28a4c94c5a4f600b/packages/ssh), [background service](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/docs/user/background-service.md).

### Direct pairing and T3 Connect are different access paths

Direct pairing exchanges a short-lived, one-use credential for a continuing environment session. The server authorizes methods by scope; authenticating a socket does not authorize every action.

T3 Connect adds cloud identity, discovery and managed reachability. Clerk authenticates the cloud user. The relay verifies the user's environment link and asks the environment to mint a bootstrap credential bound to the client's proof key. The client exchanges it with the environment for an environment session. The relay does not receive that final session token.

The host runs a Cloudflare tunnel connector. Normal application HTTP/WebSocket traffic goes through the tunnel hostname, not through the relay Worker. The relay is still a trusted credential broker; proof binding does not eliminate trust in its signing authority. The broker, provisioning and tunnel lifecycle implementation are public in `infra/relay`. Production configuration and deployed behavior were not verified.

Healthy WebSocket sessions are not replaced merely to renew credentials for HTTP requests. Direct pairing and cloud routes can have separate grants. Disconnecting a cloud account need not discard a directly paired route.

Ibudo can deliver the core experience using SSH and local Unix sockets before adding any cloud account or relay service.

Sources: [environment authentication](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/docs/internals/environment-auth.md), [T3 Connect implementation map](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/docs/internals/t3-connect.md), [relay source](https://github.com/pingdotgg/t3code/tree/e109dc8d89419ae8120110ab28a4c94c5a4f600b/infra/relay).

### Reconnection restores authoritative state

One supervisor owns retries. The underlying RPC session has reconnect disabled, avoiding competing retry loops. Transient failures use jittered exponential backoff. Offline or authentication-blocked states wait for an appropriate wakeup. Route probing and session health checks deal with sleeping devices and sockets that remain apparently open.

Connection readiness and data freshness are different. A socket plus initial server configuration establishes the RPC session. Sidebar and thread streams synchronize separately. Cached data can remain readable while clearly offline or stale.

On a new RPC session, the shell/sidebar fetches an authoritative HTTP snapshot and subscribes after its sequence. On the same session, it can resume from its current cursor. Thread details can retain a projection and replay cursor, loading a snapshot when needed. The projection and its cursor must advance together. A history pagination cursor is a separate concept from the event sequence.

Subscriptions follow a replacement session. Mutating commands do not get blindly resent by the transport. They route to a specific environment and fail unavailable when it has no usable session. A server restoring an older database can legitimately have a lower sequence; a fresh authoritative snapshot must replace a newer-looking client cache.

Sources: [connection runtime](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/docs/internals/connection-runtime.md), [RPC session](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/packages/client-runtime/src/rpc/session.ts#L216-L259), [shell synchronization](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/packages/client-runtime/src/state/shell.ts#L360-L458), [thread synchronization](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/packages/client-runtime/src/state/threads.ts#L880-L988).

### Commands commit on the server

The v2 orchestrator serializes commands per thread and decides events. Different threads can proceed concurrently. EventSink commits the events, persisted projections, command receipt and effect-outbox records transactionally. It publishes events after commit, with publication ordered so clients do not discard earlier sequence numbers. An effect worker then performs provider or filesystem work and records the result.

Command IDs allow duplicate orchestration submissions to return their existing receipt. This is distinct from repeating terminal keystrokes or an arbitrary external side effect. A command acknowledgement means the intent committed; it does not mean a provider turn, Git operation or every downstream effect has finished. The server is authoritative; clients are not CRDT peers.

One server owns each state directory through an exclusive lock in a separate SQLite database. This is host-local state, not several active servers sharing one database. Terminal writes go directly to the PTY without receipt-based deduplication; resize applies to the one shared PTY. The inspected file-write operation has path protections but no expected-version check or collaborative merge. Two authorized clients can overwrite the same file. These limits matter when choosing which t3code guarantees to transfer.

Sources for these boundaries: [state-directory ownership](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/server/src/serverOwnership.ts#L178-L235), [terminal write/resize](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/server/src/terminal/Manager.ts#L3127-L3166), [file write](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/server/src/workspace/WorkspaceFileSystem.ts#L528-L569).

This is a useful reliability model, but Ibudo does not need a general event-sourced agent orchestrator to list and attach terminals. Start with transactional metadata, stable operation IDs for creation/destruction, serialized mutations and a bounded revision stream. Add durable job machinery when an operation actually needs it.

Sources: [Orchestrator](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/server/src/orchestration-v2/Orchestrator.ts), [EventSink ordering](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/server/src/orchestration-v2/EventSink.ts#L245-L284), [command receipts](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/server/src/orchestration-v2/EventSink.ts#L621-L708), [EffectWorker](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/server/src/orchestration-v2/EffectWorker.ts).

### Terminal persistence has a precise limit

The server's TerminalManager owns PTYs. Unsubscribing a client removes its listener without closing the terminal. Explicit close and server teardown have different semantics. Multiple viewers can target the same terminal.

Live output is streamed incrementally. Retained server history is bounded to 5,000 lines and 8 MiB, and persisted with coalesced writes. Client buffers have their own 512 KiB bound. Attach registers a listener under the terminal's thread lock, obtains a snapshot and suppresses output already included at the snapshot sequence. Slow-client overflow triggers resynchronization rather than unbounded buffering.

The terminal snapshot contains retained output and process/status metadata. It is not a serialized emulator grid with every cursor, mode and parser state. After server restart, opening that terminal starts a new shell and restores bounded historical output with mode neutralization. The old process has not been resurrected. Historical terminal queries are filtered and renderer replies are disabled during replay to avoid sending responses to old queries into the current shell.

Provider execution similarly remains on the server during client disconnection. Server startup recovery retires process-bound old work and reconstructs durable state; optional update continuation starts new work. Continuation requires eligible saved provider-native history and a usable native reference, so it cannot resume every interrupted turn. This should not be described as an uninterrupted process surviving server death.

This is adequate evidence for client-independent execution, but not a faithful terminal checkpoint solution to copy blindly into a terminal-first app.

Sources: [terminal runtime](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/docs/internals/terminal-runtime.md), [TerminalManager](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/server/src/terminal/Manager.ts#L2928-L3005), [output protocol](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/server/src/terminal/OutputProtocol.ts), [client terminal session](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/packages/client-runtime/src/state/terminalSession.ts#L86-L158).

### Browser execution also has a host

Remote browser tabs run on the environment and stream to viewers. Host-side Chrome and CDP provide frames and receive input. The stream authenticates viewers, distinguishes read from operate access, bounds pending data and keeps only the latest waiting frame. Explicit control ownership coordinates human and agent actions. Consequently a remote tab's `localhost` means the execution host.

Ibudo's local WKWebView does not acquire this behavior merely by connecting its terminal to a server. A browser pane in a remote managed session must respect that server's resource boundary; it must not silently interpret remote localhost or file paths on the viewing Mac. Host-side browser execution or an explicitly defined forwarding arrangement needs its own design. Unsupported remote capabilities should be represented explicitly rather than falling back to local execution.

Sources: [browser viewer transport](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/server/src/preview/ServerBrowserStream.ts#L55-L156), [browser/CDP implementation](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/server/src/preview/ServerBrowser.ts#L2247-L2428), [control ownership](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/server/src/preview/SessionControl.ts#L102-L155).

### Independent upgrades are a protocol problem

t3code checks its orchestration protocol version independently of optional capability flags. Unsupported core versions are blocked; capabilities control optional behavior. A server update also has process-lifetime consequences, even when persisted data migrates successfully.

Its background-service supervisor has another protocol, separate from application RPC. It stages an exact runtime, preflights compatibility and backup capacity, stops the old child, backs up database state and starts a trial. The trial reports prepared before accepting commands; the supervisor commits activation or restores the previous runtime/database. This is controlled restart with rollback, not uninterrupted PTY migration. Linux user-service lingering and macOS login-session activation also affect availability independently of client connectivity. Source: [service launcher](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/server/src/serviceLauncher.ts#L554-L787).

Ibudo currently requires an exact bundled helper version/build digest. A daemon shared by two Macs cannot keep that assumption unchanged: one client must not replace a running server merely because its app bundle differs. Negotiate protocol compatibility, retain feature capabilities and make service replacement an explicit lifecycle operation.

Sources: [compatibility check](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/packages/client-runtime/src/connection/compatibility.ts#L9-L40), [server updates](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/docs/internals/server-updates.md), Ibudo `IbudoCore/SSH/SSHRemoteCapabilityProtocolContracts.swift:230–269`.

## What the running Rex server establishes

The inspected server was a separate process with parent PID 1. The GUI's other `rex` child was a log follower. The server listened on a Unix socket; no Internet sockets were observed for it. Its status reported `exit-empty: false`. This supports a separate server process; we did not quit the GUI to test its shutdown policy.

Rex documents its API from the running server. Safe method-description calls exposed these contracts without creating or attaching any user session:

| Live API | Architectural implication |
| --- | --- |
| `session.bootstrap` / `session.attach` | Snapshot plus sequence boundary; apply later events only; repeat attach returns a fresh view |
| Event backlog limit | Clients more than 8 MiB behind are disconnected and must bootstrap again |
| `data.connect` | Separate terminal data WebSocket, with an expiring one-use user-bound ticket |
| `session.own_block` | Explicit arbitration of conflicting viewer preferences, including size |
| `com.superlogical.terminal.resize` | The owner's size takes effect; other viewers retain preferences |
| `com.superlogical.terminal.format` | Screen/history export supports VT, cursor, modes, keyboard state, palette, tab stops and hyperlinks |

The view describes host IDs, client ownership, window/split structure and revisions. Rex therefore provides a closer product precedent for shared native terminal sessions than t3code's conversation-oriented UI.

The inference that Rex has a long-lived server was correct. There is no evidence here that Rex uses tmux internally. Its parser, terminal wire encoding and crash recovery were not inspected. API schemas advertise behavior; they do not constitute a runtime reconnect test.

Sources: [Rex server API](https://www.superlogical.com/rex/docs/automate/server-api), [server modes](https://www.superlogical.com/rex/docs/linux/server-modes), [remote access](https://www.superlogical.com/rex/docs/linux/remote-access), [upgrades](https://www.superlogical.com/rex/docs/linux/upgrading). Exact captured schemas: research directory files `rex-api-session.bootstrap.json`, `rex-api-session.attach.json`, `rex-api-data.connect.json`, `rex-api-session.own_block.json`, `rex-api-com.superlogical.terminal.resize.json`, `rex-api-com.superlogical.terminal.format.json`.

## What tmux supplies

tmux owns the shell PTY, parses its output and retains a virtual screen, cursor, modes and history in the server. Losing a client removes the viewer. The server session and PTY remain until their own lifecycle ends. A newly attached terminal gets a redraw from that server-owned screen.

Normal tmux IPC is Unix-socket communication with file-descriptor passing. A TCP proxy cannot simply transport that IPC unchanged. Across machines, SSH runs a tmux client on the host, which talks to the host's tmux server. Control mode exposes a separate command/notification stream useful for native frontends, including pane output.

Control mode does not remove the initial-state problem. `capture-pane` can return content and attributes, but it is not a complete Ghostty parser checkpoint. Combining capture, cursor/mode restoration and future output requires careful ordering. Ordinary attach is the simpler tmux experiment because tmux performs the redraw itself.

One PTY has one effective size. tmux provides size policies; read-only clients can be excluded from sizing. A unique test server with two clients demonstrated:

- Both clients could send input to one pane.
- Declared sizes of 100×40 and 60×20 produced 60×20 with `smallest`, and 100×40 with `largest`.
- Removing every client left server PID, pane PID and pane ID unchanged.
- Reattachment reached the same processes, and output produced while detached was retained.
- Explicit server termination removed the session.

The test server was cleaned up. These checks do not establish SSH recovery, native Ghostty rendering parity or host-reboot survival.

Sources: [PTY creation](https://github.com/tmux/tmux/blob/8e2fdcf723dfe0040f79ad0e2e0222aa3c0b0654/spawn.c#L483-L511), [server screen ownership](https://github.com/tmux/tmux/blob/8e2fdcf723dfe0040f79ad0e2e0222aa3c0b0654/window.c#L1699-L1724), [size policy](https://github.com/tmux/tmux/blob/8e2fdcf723dfe0040f79ad0e2e0222aa3c0b0654/resize.c#L132-L193), [control-mode guide](https://github.com/tmux/tmux/wiki/Control-Mode).

## Ibudo's current position

### Already reusable

| Existing component | What it gives us | Owning source |
| --- | --- | --- |
| Ghostty host-managed backend | External terminal bytes, input and resize callbacks | `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift:203–232`; `vendor/libghostty-spm/Sources/GhosttyTerminal/InMemory/InMemoryTerminalSession.swift:122–215` |
| Go helper | Cross-platform filesystem, Git, cwd and tool services | `RemoteHelpers/ibudo-remote/internal/` |
| Helper bootstrap | Platform selection, verified installation, shell/tool integration | `IbudoTerminalRuntime/SSH/SSHRemoteHelperBootstrapCoordinator.swift:340–389` |
| OpenSSH integration | Real authentication and transport behavior | `IbudoTerminalRuntime/SSH/SSHOwnedConnection.swift:119–172` |
| Typed context | Shell cwd, tmux target and Nvim file/buffer state | `IbudoCore/TerminalContext/RemoteToolBridgeContracts.swift:8–136` |
| Remote resource boundaries | Remote filesystem/Git never silently use local paths | `IbudoTerminalRuntime/SSH/SSHRemoteFilesRuntime.swift:104–147`; `IbudoCore/Git/GitRepositoryIdentity.swift` |
| Native workspace models | Existing pane and layout representation | `IbudoPaneRuntime/Workspaces/`; `Ibudo/SessionSnapshotProjection.swift:63–161` |

The terminal renderer is not a blocker. Local terminals use Ghostty's `.exec` backend. Managed SSH already uses `.inMemory` and feeds received data through `ghostty_surface_write_buffer`. The bundled header exposes output injection and text reads, but no complete terminal-state export/import API.

### What is currently connection-owned

The existing remote helper is a stdio service tied to the SSH connection. The primary and filesystem transports launch separate helper processes; Git launches lazily. Each SSH pane process generation owns a private OpenSSH master with `ControlPersist=no`. Its wrapper cleans up the master when the terminal connection ends. The Go helper exits on stdin EOF.

Capability and resource addresses include the GUI pane, connection generation and helper session. Loss/replacement clears trusted context. Git repository tokens live in that helper process. Session persistence saves launch intent, not a live remote session or scrollback. Restore launches new runtimes.

Local workspace authority also lives in the app. SQLite stores a replacement snapshot of that app's session. The local control socket dispatches into the live GUI and stops when the app shuts down. Shell/plugin environment variables include GUI boot and pane identity, which would become stale if the shell outlived the app unchanged.

Sources: `SSHOwnedConnection.swift:83–86,125–172`; `RemoteHelpers/ibudo-remote/internal/server/server.go:92,189–192`; `IbudoTerminalRuntime/SSH/SSHRemoteCapabilityStore.swift:203–247,388–416`; `IbudoStorage/Session/SessionStore.swift:11–19,90–95`; `Ibudo/TerminalRuntimeBootstrap.swift:355–421,607–613`; `Ibudo/Runtime/SessionLifecycleRuntimeCoordinator.swift:36–65`.

### Remote context should change ownership

Current precedence is remote Nvim cwd, remote tmux cwd, reported SSH cwd, then requested cwd. That remains useful when a daemon owns execution. A connection tells us which machine we can reach; it does not tell us which directory, repository or editor buffer a terminal is using.

There is a concrete multi-client assumption to replace. Nested Nvim currently resolves its owning channel only when exactly one normal tmux client views its pane. Two viewers cause `ambiguous_tool_owner`; an integration test verifies this rejection. Simply deleting that check would lose an ownership guarantee.

The replacement model should make shell/editor state belong to the server terminal/tool, while each attachment owns its view selection and authority to act. An editor can publish one state to several viewers. An action still identifies the exact terminal, tool generation and intended target. Disconnected or replaced attachments must not retarget actions to a different pane.

This affects the first tmux experiment, not just a later multi-client release. `remotetool.ChannelFromEnvironment` checks `TMUX` before the inherited tool-channel variable, so an internal tmux backend immediately enters the current unique-viewer routing path. Supplying a daemon channel alone cannot fix this. See `RemoteHelpers/ibudo-remote/internal/remotetool/channel_file.go:13–24`.

Sources: `IbudoPaneRuntime/TerminalContext/TerminalContextResolver.swift:147–219`; `RemoteHelpers/ibudo-remote/internal/remotetool/tty_route.go:158–184`; `RemoteHelpers/ibudo-remote/internal/remotetool/tmux_monitor_integration_test.go:194–231`; `IbudoTerminalRuntime/SSH/RemoteToolBridge.swift:16–104`.

## Proposed Ibudo boundaries

These are recommendations, not existing behavior.

```mermaid
flowchart LR
    UI[Native Ibudo client]
    C[Connection registry and per-server supervisor]
    UI --> C
    C -->|Unix socket| L[Local per-user Ibudo server]
    C -->|SSH| R[Remote per-user Ibudo server]
    L --> LS[Session catalog, context, filesystem, Git]
    R --> RS[Session catalog, context, filesystem, Git]
    L --> LT[Terminal backend: private tmux or PTY and headless Ghostty]
    R --> RT[Terminal backend: private tmux or PTY and headless Ghostty]
    UI <-->|Attach stream through existing Ghostty backend| RT
```

The Go server is a natural evolution of the helper. Do not extract the entire Swift terminal runtime into Linux: its public interfaces currently include AppKit views. Reuse portable domain contracts and operations while leaving UI hosting in the Mac client.

| Owner | State |
| --- | --- |
| Server | Stable installation/account identity, authoritative Ibudo database, managed sessions and workspace/resource catalog, terminal records, process status, cwd/tool state, filesystem/Git operations |
| Terminal backend | PTY, running programs, live screen and history |
| Server-owned session metadata | Session names, persisted workspace/tab/pane structure and layout, with explicit revisions |
| Client | Native windows and rendering, focus, selected tab, viewport, themes, keymaps and non-authoritative caches |
| Attachment | Which client observes/controls a terminal, negotiated capabilities, current epoch and sizing preference |

The product must expose managed Ibudo sessions stored on the selected server, including their persisted structure. Clients render those sessions and submit mutations to their owning server. Focus and window geometry remain client-local. A terminal list with client-owned session records is insufficient; server-owned managed-session persistence is part of the required outcome.

Use identities with separate meanings:

- `serverID`: persistent installation/account identity, independent of hostname or SSH profile.
- `serverEpoch`: changes when runtime authority restarts; stale handles cannot name a new process accidentally.
- `sessionID` and `terminalID`: stable resources on that server.
- `clientID` and `attachmentID`: viewer identity and one current connection/attachment.
- `revision`: metadata synchronization position, scoped to the relevant epoch or durable log.
- `operationID`: retry identity for creation and destructive operations, not terminal input replay.

The first control protocol needs only hello/capabilities, list/create/terminate session or terminal, attach/detach, context snapshot/subscription and existing resource operations. Exact method names should follow implementation design. A snapshot must state the event boundary it represents; an expired cursor or changed epoch gets a new snapshot. One slow client must not stall terminal execution or other clients.

### The private tmux experiment

Use one private tmux server, with a separate single-window/single-pane tmux session for each persistent Ibudo terminal. An Ibudo product session groups these terminal records independently. Ordinary clients attached to one tmux session share its selected window, so putting several independent native terminals in the same tmux session would couple their selection. Keep Ibudo's split layout native. Use a private socket and controlled configuration rather than the user's existing tmux server. Manage the dependency explicitly. Ordinary attach streams flow through a transport PTY into the existing Ghostty host-managed backend.

The metadata server owns terminal records and launch/termination operations; tmux owns the actual long-lived PTYs. Disconnecting the SSH transport or closing a client attachment must not stop tmux. Restarting the metadata server may rediscover an existing private tmux server, but only after verifying session identity. Reboot or tmux death still loses live processes. This recovery must be implemented and tested; it does not follow automatically from naming tmux sessions.

Start with one controlling attachment for input and size; other viewers observe. Enforce this on the server/backend, not only by hiding UI controls. Taking control is an explicit operation. On owner loss, define transfer behavior and avoid replaying buffered keystrokes. tmux read-only/ignore-size flags can help implement observers, but server session authorization remains separate.

Ordinary attach restores the live screen; it does not automatically repopulate native Ghostty scrollback. tmux retains history, but seamless native history is a separate acceptance requirement. Test keyboard protocols, mouse, clipboard, hyperlinks, graphics, shell integration and nested user tmux before claiming parity. Compare this with the headless Ghostty experiment below before selecting the permanent backend.

### The direct PTY and headless Ghostty experiment

t3code vendors standalone `libghostty-vt` at Ghostty revision `9f62873bf195e4d8a762d768a1405a5f2f7b1697`. It uses the library in web and Android clients, not its PTY server. The same headless API is a plausible server component for Ibudo: create a terminal, feed PTY bytes, apply ordered resizes and format a VT snapshot for a new native viewer. Ibudo's existing byte-injection API can receive that snapshot while keeping AppKit and native rendering on the viewing Mac.

The formatter includes retained history for the active screen and can emit cursor position, styles, hyperlinks, character sets, palette, terminal modes, scroll regions, tab stops, cwd and keyboard modes. Upstream describes its full-state option as reconstructing terminal state as closely as possible and includes roundtrip tests. This is materially more than replaying a bounded tail of raw output. The absence of an export method in Ibudo's bundled surface header does not mean we must write a terminal emulator or formatter ourselves.

There are specific integration contracts to settle:

- The public C formatter exports the active screen. A full-screen editor and the underlying primary shell screen both need restoration; upstream has a lower-level Zig route for formatting multiple screens, but the C constructor does not expose it directly.
- The VT stream parser keeps partial escape sequences separately from the formatted terminal. Snapshot and future output need a boundary/tail strategy so a sequence split across reads remains valid.
- The formatter does not establish a graphics checkpoint. Image data and placements need separate investigation if graphics continuity is required.
- One component must own terminal query replies. A headless server and several native viewers must not all answer the same query into the process. Ibudo's current output callback does not distinguish user keystrokes from generated terminal replies, so this may require a narrow Ghostty embedding change.
- Snapshot replay must suppress replies, and snapshot dimensions, emulator resize, PTY resize and subsequent bytes must have one ordered boundary.

These are bounded engineering tasks suitable for a prototype. The direct approach adds native-library packaging, but can avoid tmux's intermediary terminal semantics. No headless-to-native roundtrip was run in this research.

Sources: [vendored formatter C API](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/native/libghostty-vt/include/ghostty/vt/formatter.h#L36-L118), [headless terminal API](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/native/libghostty-vt/include/ghostty/vt/terminal.h#L29-L84), [active-screen boundary](https://github.com/ghostty-org/ghostty/blob/9f62873bf195e4d8a762d768a1405a5f2f7b1697/src/terminal/formatter.zig#L127-L136), [full-state formatting](https://github.com/ghostty-org/ghostty/blob/9f62873bf195e4d8a762d768a1405a5f2f7b1697/src/terminal/formatter.zig#L220-L229), [separate parser state](https://github.com/ghostty-org/ghostty/blob/9f62873bf195e4d8a762d768a1405a5f2f7b1697/src/terminal/c/terminal.zig#L33-L40), [roundtrip test](https://github.com/ghostty-org/ghostty/blob/9f62873bf195e4d8a762d768a1405a5f2f7b1697/src/terminal/formatter.zig#L4230). Ibudo reply callback: `Patches/ghostty/0002-host-managed-io.patch:187–189`.

### Lifecycle and routing rules

Closing a view means detach. Terminating a terminal is an explicit server operation. Forgetting a connection removes it from that client; it should not silently stop shared work. App quit releases attachments. Server stop/update has its own visible consequences.

A machine server should start independently of an observing client through launchd/systemd or an explicit daemon launch. An SSH carrier can end without ending that server. Reuse OpenSSH authentication and helper installation, but replace per-pane master ownership with a connection owner that can serve multiple attachments.

Start with Unix sockets locally and an SSH-carried connection remotely. This needs no public listener or cloud account. Direct LAN/tailnet pairing and route preference can follow. Device grants, revocation and transport encryption become part of that direct-network increment rather than borrowing Rex's anonymous HTTP mode.

File and Git identifiers become server plus repository/root identity. Keep the existing revision and stale-result checks. Existing files/Changes panes should capture the server resource and rebind after a valid reconnect; they must not fall back to the viewing Mac's filesystem when offline. Long-running Git operations need an explicit cancellation or durable-job policy.

## Delivery sequence and acceptance evidence

1. **Prove one persistent native terminal and select its backend.** Use private tmux as the execution/redraw baseline and a direct PTY plus headless Ghostty as the fidelity candidate. Give each one native Ghostty pane and a stable terminal ID. Run a counter and a full-screen program. Detach, destroy the client surface, recreate it and verify identical shell/job PID, coherent screen/cursor, alternate-screen exit, input and resize. Repeat through an intentionally interrupted SSH carrier. Compare native scrollback, keyboard/mouse protocols, clipboard, graphics, query responses and context routing. Keep only the backend that meets the chosen product contract.
2. **Introduce the per-user server and managed-session persistence.** Add persistent identity, the authoritative server-side Ibudo database, managed-session/workspace/tab/pane records, list/create/attach/detach/terminate and service lifecycle. Creating a session while targeting server A writes it to A's database; a second client discovers the same session and structure. New terminals execute on A. Closing one viewer preserves the session; terminating a terminal is reflected in both. Duplicate create requests return one resource. Wrong epoch and wrong server are rejected.
3. **Move context and resource ownership.** Reuse filesystem/Git services, register shell/tmux/Nvim against server terminal identities, project context into each client. Test two viewers of one Nvim session, owner transfer, reconnect, stale actions and identical paths on two machines. This is where the current ambiguous-owner rule is replaced with explicit ownership.
4. **Integrate the multi-machine native UI.** One connection registry and supervisor per server; display cached/offline/live state; persist attachment references; make local execution use the same boundary. Session selection and creation target an explicit server, and all session operations retain that binding. Test one offline machine alongside a working one, with no fallback to local execution or storage authority.
5. **Add convenient reachability and fidelity.** Direct pairing, multiple routes, terminal-history improvements, remote browser handling and optional cloud discovery. Each is an additive capability. None is required to establish the basic server/client product.

The first milestone should be a working native reconnect experiment, not a wholesale rewrite of WorkspaceStore or an implementation of T3 Connect. The experiment answers the highest-impact uncertainty: whether the chosen terminal backend feels like Ibudo while surviving the client.

## Verified, unresolved and deferred

Verified by source: t3code's server/client boundary, environment identity, connection supervision, snapshot/event recovery, server-owned PTYs and process-lifetime limits; Ibudo's external Ghostty I/O seam and connection-owned helper/context model.

Verified at runtime: tmux PID/session continuity across detach/reattach, multiple client input and sizing policies; Rex's separate running process, observed socket setup and advertised API contracts. Rex session reattachment was not exercised.

Focused Ibudo verification passed: `go test ./internal/protocol ./internal/remotefs ./internal/remotecwd ./internal/server`, run in `RemoteHelpers/ibudo-remote`. This validates existing helper behavior, not the proposed daemon. t3code's dependencies were not installed and its tests were not executed. No Swift changes required a build or file-length lint.

Unresolved by this research: native Ghostty UX through private tmux, headless Ghostty snapshot roundtrips into Ibudo, full scrollback restoration, terminal protocol fidelity, real two-Mac reattachment and deployment behavior, and Rex's internal terminal implementation. These are concrete spike targets, not reasons to defer the architecture.

Intentionally deferred: cloud accounts/relay, automatic machine placement, cross-host process migration, host-reboot process survival, streamed remote browser sessions and a distributed workspace database.

## Independent source verification and additional findings

A follow-up pass used five read-only explorers to verify transport/authentication, execution/persistence, client synchronization, Ibudo integration boundaries and headless Ghostty snapshot options. The findings above remain a research recommendation, not an approved implementation contract.

GitHub main was `a452c2dfdc54c0ee9bae5191610725c88bd9f367` at this check, three commits ahead of the inspected checkout. The comparison changed mobile task selection/creation, a device-view focus ring and user documentation; it did not change the inspected server or connection runtime. The two relevant mobile fixes were inspected separately. [Source comparison](https://github.com/pingdotgg/t3code/compare/e109dc8d89419ae8120110ab28a4c94c5a4f600b...a452c2dfdc54c0ee9bae5191610725c88bd9f367).

### Attachment has effects beyond subscribing

t3code's terminal attachment can resize the shared PTY using the arriving viewer's dimensions. There is no controller/observer arbitration in that path. Its `open` operation can also stop a running process and clear its history if cwd, environment or worktree changes. The reconnect path deliberately uses attach/resume semantics instead. Ibudo should make these operations explicit: attaching should not silently change launch context or restart a program, and input/size ownership needs its own policy.

Sources: [attach and resume](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/server/src/terminal/Manager.ts#L2844-L2889), [changed launch context](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/server/src/terminal/Manager.ts#L2770-L2803).

### Shared execution does not imply shared presentation

t3code persists terminal groups, split direction, active terminal, drawer height and visibility in client-local storage. Composer drafts are also client-local. A second device reaches the same host processes and thread data without inheriting every layout or unsent draft. Ibudo's clarified product contract requires server-owned managed sessions and their persisted structure, so this particular t3code ownership choice is not the target for Ibudo. Device-specific focus and window geometry can still remain local.

Sources: [terminal UI state](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/web/src/terminalUiStateStore.ts#L13-L50), [persistence](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/web/src/terminalUiStateStore.ts#L763-L769).

### Offline retry is an operation-specific feature

The generic RPC transport does not resend mutations automatically. Mobile adds a deliberate durable outbox for thread messages, preserves command IDs and retries classified transport failures after environment and shell state become ready. This is compatible with server receipts; terminal keystrokes have no equivalent contract and must not be queued for replay after reconnect.

The latest mobile fixes expose practical edge cases: selecting a grouped project for a new task must choose an available environment, and loading a locally queued thread before creation reaches the server can incorrectly mark it deleted. Neither fix introduces process migration.

Sources: [outbox model](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/apps/mobile/src/state/thread-outbox-model.ts#L255-L289), [connected project selection](https://github.com/pingdotgg/t3code/commit/00c636e4b02a84c18fe7fcb1b709847e9cbb7541), [pending creation](https://github.com/pingdotgg/t3code/commit/a452c2dfdc54c0ee9bae5191610725c88bd9f367).

### Resource ownership and delegated operations differ

Projects and running threads stay on their environment. Some pull-request operations can use another environment's forge credentials through explicit routing. That path checks permission on both environments, validates provider/host/account identity, and limits write failover to failures known to happen before dispatch. Credentials stay on their owning machine. This is delegated API execution, not moving a checkout or terminal.

Source: [pull request routing](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/packages/client-runtime/src/state/pullRequestRouting.ts#L317-L456).

### Transport identity and upgrade authority

Public environment-ID checks prevent accidentally sending saved credentials to an ordinary wrong endpoint; the ID itself is not a cryptographic certificate. SSH/TLS supplies transport trust. WebSocket connection setup uses a ticket rather than placing the continuing bearer token in the socket URL. Each RPC still checks scopes.

The SSH launch script may replace a managed remote server when its launcher runner changes. A shared Ibudo server should not inherit this policy: one observing client's bundle version must not silently terminate work being used by another client. Protocol negotiation and explicit service replacement need separate ownership.

Sources: [WebSocket authorization](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/packages/client-runtime/src/authorization/remote.ts#L303-L356), [runner replacement](https://github.com/pingdotgg/t3code/blob/e109dc8d89419ae8120110ab28a4c94c5a4f600b/packages/ssh/src/tunnel.ts#L684-L692).

### Runtime recheck

A fresh isolated tmux 3.8 test reproduced the earlier result: two control clients wrote to one terminal, all clients detached, reattachment retained the same server PID, process PID and pane ID, and output produced while detached remained available. With 100×40 and 60×20 viewers, smallest/largest policies produced 60×20 and 100×40 respectively. The test server was removed afterward. This verifies tmux behavior only; it does not verify native Ghostty rendering or SSH reconnect.

No application source was changed, no commits were created, and t3code tests were not run during this verification pass.
