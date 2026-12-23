# Ibudo server architecture recommendation

Date: 2026-10-27.
Status: proposed architecture. Server-owned managed sessions are the user-confirmed product requirement; implementation has not started.
Update 2026-12-23: [ADR 32](../architecture-decisions/32-ssh-pane-launch-identity-and-remote-capability-channels.md) stands. Each SSH pane keeps its own connection; there is no shared SSH connection manager.

## Product contract

The native app uses an Ibudo server running on the selected machine. That server owns the managed session, its database records and its execution. No remote GUI installation or desktop session is required on the execution host.

Creating a session on mini creates it in mini's database. Creating a terminal, opening a file or running Git within that session acts on mini. Other clients can discover and attach to that same session. Disconnecting a viewer does not terminate it. An unavailable server never causes implicit local execution or local ownership of its records.

The supplied Rex screenshot establishes the meaning of server-scoped sessions and creation. It is not a UI specification.

## Recommended shape

Build one per-user Go server for macOS and Linux, with SQLite persistence and a versioned client API. Keep the native Swift/AppKit frontend and Ghostty rendering. Local execution uses the same server boundary as remote execution.

```mermaid
flowchart TB
    A[Native Ibudo client on Mac A]
    B[Native Ibudo client on Mac B]
    A --> C[Per-server connection and session projections]
    C --> L[Local Ibudo server]
    C --> R[Remote Ibudo server]
    B --> R
    R --> D[SQLite: sessions, tabs, panes, layouts, operations]
    R --> T[Terminal manager: PTYs and headless Ghostty]
    R --> F[Filesystem, search, Git and host jobs]
    R --> X[Shell, tmux and Nvim context]
```

Start with one server executable containing these modules. There is no need for a cluster, cloud service, distributed database or a process for every service. A server runs under the execution account, independently of clients, through launchd or systemd. One process owns its state directory and database.

The existing Go helper supplies portable implementations worth reusing. Its connection lifetime and protocol state machine are not the new server domain. Extract those services behind the persistent server entrypoint. Moving the Swift runtime wholesale would also move AppKit dependencies and GUI ownership into the service.

## Session model and ownership

Use the existing named workspace aggregate as the managed session. Do not add an extra Session → Workspace hierarchy without another product need.

```text
Server
  Managed session, corresponding to today's named workspace
    Workspace tab
      Split layout and pane slots
      Pane content records
        Terminal, file, repository or browser reference
```

Current `SessionStore` means the entire GUI's restore snapshot. Rename or retire that role as part of migration so it cannot be confused with the new session repository. The public term can be Session while the current internal Workspace names migrate incrementally.

| Owner | Responsibilities |
| --- | --- |
| Server database | Session names, tab/pane membership and order, split structure and ratios, titles, resource references, execution settings, terminal launch records, operation results |
| Server runtime | Processes, PTYs, terminal state/history, jobs, filesystem watchers, Git, shell/editor context, live tool generations |
| Native client | Windows, rendering, input, menus, keymaps, appearance, selection, focus, viewport, sidebar visibility, local connection credentials and caches |
| Attachment | Which client views a server session/terminal, input/size ownership and current connection epoch |

Native window geometry is never a parent of server sessions. A client can show a server session in a window of its own choosing. Closing that view detaches it; deleting a server pane/session and terminating its execution are explicit domain operations with defined consequences.

Resources use server identity plus resource identity. Terminal process instances and tool registrations additionally carry generations. A stable terminal record is not proof that the same process is still alive. Server identity belongs to an installation/state directory, not an IP address or SSH profile.

## Commands, persistence and synchronization

Structural UI actions become server commands. A request carries its target session, operation ID and an expected revision when it depends on a previously read structure. The owning connection fixes the server identity.

Split action dispatch accordingly: focus and other native view actions remain local; domain mutations await server acceptance and expose pending/failure state. Native stores must not manufacture a local base workspace when a server is loading, empty or unavailable. Those are distinct states, and only an explicit server command creates a session.

For example, creating a terminal in a tab:

1. The client submits a create-pane command to the session's server.
2. The server validates the target and current layout, allocates the pane/terminal identities and commits the records plus operation receipt in one SQLite transaction.
3. It publishes the committed session revision and starts the terminal on that host.
4. The terminal record transitions from starting to running or failed, and clients receive that result. Acceptance is distinct from successful process creation.
5. Every client renders the committed layout and attaches to the terminal by ID. Repeating the operation ID returns the existing result rather than creating a second pane.

Keep structural mutation handling serialized initially. Reject conflicting stale layout commands and refresh the client. Never accept a stale client's complete GUI tree as an unconditional replacement for server state.

Use ordinary transactional tables, revisioned snapshots and a bounded change stream. A reconnect can fetch a fresh authoritative snapshot; incremental replay is useful when its cursor is still valid. An epoch change or an expired cursor requires a fresh snapshot. Full event sourcing and arbitrary offline mutation queues are unnecessary.

Keep terminal bytes outside database transactions and structural broadcasts. Give streams sequence/generation boundaries and bounded per-viewer queues. A slow viewer resynchronizes without blocking execution or other viewers. Never replay buffered keystrokes after reconnection.

Reads can be cancelled with their caller. Accepted jobs that mutate files or Git need server-owned status and explicit cancellation, so a disconnected client can query what happened. Operation IDs prevent duplicate acceptance; they do not guarantee exactly-once arbitrary external effects. Interrupted starts/jobs need reconciliation and an explicit failed/unknown result when completion cannot be established.

## Transport, authentication and lifecycle

Recommend JSON commands/queries over HTTP, revisioned events over WebSocket and binary terminal streams. Use the same authenticated loopback API locally and through an SSH port forward remotely for the initial implementation. This fits ordinary Go HTTP and native client networking without inventing a custom multiplexing protocol. A Unix-socket listener can be added if useful; it does not alter domain ownership.

SSH authenticates and carries access to the server. The SSH process does not own the managed session or its PTYs. Existing profile import, OpenSSH configuration, host trust and installation logic are reusable connection/bootstrap features.

Loopback is not authorization. Protect server discovery/bootstrap material with account permissions, authenticate clients, and validate their grants for operations and streams. Keep native connection secrets in the client's credential store. A directly exposed network endpoint later needs TLS and pairing/revocation rather than simply changing the listen address.

One client connection manager owns each server's connectivity, independently of pane count. Disconnection, forgetting a saved connection, terminating a terminal, stopping the server and updating it are different operations.

Negotiate protocol compatibility and optional capabilities. A newer app must not replace a shared server merely because its bundled build digest differs. Verify artifact digests during installation, but make server replacement a separate service operation.

Client loss preserves live execution. Server restart preserves database records but does not inherently preserve PTYs or running jobs. Initially show interrupted runtime state accurately; do not pretend restored launch specifications are the original live processes. Process survival across server upgrades is a later reason to consider a separate terminal process owner if the product requires it.

## Terminal recommendation

Target direct server-owned PTYs plus a headless `libghostty-vt` instance per terminal. The Mac retains its native Ghostty surfaces, using the existing external I/O boundary. The server owns canonical terminal state and produces a snapshot followed by ordered output for attachments.

This is a recommended direction, not a claim that the integration is complete. Upstream headless Ghostty already provides emulation, history and substantial VT export. The focused prototype must settle both primary/alternate screens, partial parser state, graphics coverage, resize ordering and terminal query replies. The server should be the authoritative reply producer, and native viewers must suppress replay/generated replies without suppressing user input. The current embedding callback may need a narrow extension for that distinction.

Use private tmux ordinary attachment as a working continuity/redraw baseline during this prototype. Do not make tmux a permanent product dependency before comparing native interaction and scrollback. If it meets the acceptance contract sooner, it can be an interim execution backend without becoming the session database or domain model.

Use one controlling attachment per terminal for input and effective PTY size; other attachments observe. The first attachment can claim an unowned terminal, and subsequent takeover is explicit. Release ownership on connection loss and never replay the previous owner's input. Control ownership is separate from permission to access a server or mutate its session metadata.

## Remote context, host operations and nested SSH

Keep shell cwd, tmux and Nvim context. Register them against the server terminal/tool, not a GUI pane boot or SSH connection generation. Project the same context into each attached client and keep each client's view selection separate.

CLI and plugins should talk to the server on their execution host. Durable shell environment variables identify the server, session and terminal. Session mutations work without an open GUI. UI-only actions such as focusing a native window explicitly target a client attachment and can be unavailable when no client exists.

Replace the current local-versus-SSH filesystem/Git dispatch with server-scoped services. The owning server canonicalizes paths, runs tools and owns repository handles. Existing remote path/stale-result protections remain useful, but pane identity no longer selects the host.

Make registered remote machines server connections. Retire managed SSH panes as the parallel mechanism for this feature. Ordinary `ssh` remains an ordinary command that can run inside a terminal. It does not move session ownership, change its database or silently redirect its file/Git services to the nested host. Context from such a command must retain its provenance and must not be interpreted as a path on the owning server. First-class nested execution targets would be a separate feature.

Split configuration by owner. Fonts, themes, keybindings and native presentation belong to the client. Shell, environment, execution defaults, integrations and job limits belong to the server; session overrides live in its database. Resolve the host's shell/login environment deliberately, because a launchd/systemd service does not inherit an interactive terminal's environment. Do not copy the viewing Mac's environment wholesale to another host.

Remote file previews can render host-fetched bytes locally. Browser execution needs a separate host-owned implementation if the pane is to behave like a browser on that machine, including localhost, cookies and browser processes. Keep this capability explicit; disable unsupported remote browser behavior until implemented rather than silently running it on the Mac. Clipboard, uploads and downloads are explicit transfers between client and server.

## Concrete code changes

| Current code | Change |
| --- | --- |
| `RemoteHelpers/ibudo-remote/internal/{remotefs,remotegit,remotegithub,remotecwd,remotetool}` | Reuse host implementations behind persistent server modules; remove connection lifetime from durable resources/jobs |
| `RemoteHelpers/ibudo-remote/internal/server/server.go` | Replace stdio-owned service lifetime with persistent service entrypoint and independent authenticated clients |
| `IbudoPaneRuntime/Workspaces/WorkspaceStore.swift` and `WorkspaceTabs/WorkspaceTabStore*` | Move authoritative mutation rules to server; retain/refactor native projections and selection state |
| `WorkspaceTabModels.swift` and `WorkspaceTabLayoutModels.swift` | Separate portable session/layout records from focus, sidebar, composer and other client state |
| `IbudoStorage/Session/SessionStore.swift` | Replace whole-GUI snapshot authority with server session repository; retain legacy reader for import |
| `Ibudo/SessionPersistenceCoordinator.swift`, `SessionSnapshotProjection.swift`, restore planners | Retire snapshot replacement/launch-on-restore for migrated sessions; keep import and local presentation persistence |
| `Ibudo/TerminalRuntimeBootstrap.swift`, terminal registry and adapters | Attach native views to server terminal IDs; detach on view destruction; create/terminate only through server operations |
| `SSHOwnedConnection`, helper bootstrap/capability transports | Move connection ownership to server connection manager; remove per-pane primary/filesystem/Git helper processes after cutover |
| `IbudoCore/Git/GitRepositoryIdentity.swift` and related file/context identities | Replace `.local`/`.ssh(profile)` authority with server/resource identity and runtime generations |
| `Ibudo/LocalControl/*` and shell/tool integration | Route domain actions and context to server; keep only explicit GUI-targeted operations client-side |
| Native AppKit/Bonsplit components and Ghostty rendering | Keep; feed authoritative structural projections and local presentation state |

## Delivery and migration

1. Prove native terminal attach/reconnect using the target headless Ghostty approach and tmux baseline. This answers the terminal integration question without postponing the session contract.
2. Build the smallest complete server-owned session path: SQLite session/tab/pane/layout records, create/open commands, one real terminal, native client attachment and a second client observing the same state. Include local-server operation from this stage.
3. Move files/Git/context/CLI operations behind that same server, then connect to a second machine. Verify that creating a session on A writes A's database and executes on A, while B remains untouched.
4. Import existing workspaces as managed sessions on the local server. Preserve IDs/order/layout where possible. Native window state goes into client presentation storage. Existing SSH panes require explicit conversion/mapping to server sessions; never reinterpret their remote paths as local. Preserve unresolved legacy records until migration is resolved.
5. Disable the old GUI snapshot writer for each migrated installation before permitting server-owned writes. Retain a recoverable legacy database copy and a transactional migration marker. Do not operate two authoritative writers. Existing live processes need an explicit adoption strategy or a planned restart; database import alone cannot adopt them.
6. Remove obsolete per-pane remote machinery and duplicate local execution paths after parity. Finish remaining host-owned capabilities, including browser execution where required, and then add direct pairing/discovery convenience.

## Acceptance evidence

- Create a managed session on server A and inspect A's SQLite records. Open it from another client with the same tab/pane structure.
- Create a terminal and verify host/account/cwd/environment and live process identity. File and Git operations use that same server.
- Quit every viewer, reconnect and verify the same live process while the server remains running.
- Concurrent structural changes cannot overwrite each other through stale snapshots. Duplicate creation returns one resource.
- One unavailable server does not block another and never triggers local execution or persistence fallback.
- Two clients viewing one Nvim session retain context and deliberate input/size ownership.
- Server restart preserves metadata while honestly representing lost runtime state. Client version mismatch cannot silently replace the running service.
- Local sessions use the same commands and persistence rules as remote sessions.

## Evidence

Source inspection: `WorkspaceStore.swift:145–188` owns current named aggregate creation; `SessionStore.swift:11–20,94–100` replaces/deletes the whole restore snapshot; `SessionSnapshotProjection.swift:63–104` roots it in native windows; `WorkspaceTabModels.swift:4–16` mixes domain and view state; `WorkspaceTabLayoutModels.swift:4–118` provides portable layout data.

Runtime boundaries: `TerminalRuntimeContracts.swift:709` exposes an AppKit view; `internal/server/server.go:92–192` ties the helper to stdio; `TerminalRuntimeBootstrap.swift:607–613` exports GUI identity; `GitRepositoryIdentity.swift:3–31` routes by local/SSH endpoint; `SSHRemoteCapabilityProtocolContracts.swift:230–255` validates exact helper builds.

See [the t3code/Rex/tmux research](../spikes/2026-10-27-multi-machine-server-architecture.md) for pinned upstream sources, headless Ghostty capabilities and the isolated tmux runtime experiment. No new application implementation or runtime validation was performed for this recommendation.
