# Headless panel service boundaries

Research date: 2026-11-12. Research only; implementation remains paused.

## Latest scope clarification

Implement and verify the six-panel server migration on macOS now. Linux guides architecture but is not a current deliverable or acceptance gate. Defer Linux adapters, packaging and parity tests. Reject the server-driven Swift service companion as the core architecture. Native Swift client UI and local Keychain assistance remain valid. Avoid speculative portability frameworks.

The Swift companion recommendation below is retained as historical research, not the implementation direction.

## Subsequent product clarification

The user confirmed Linux servers should eventually provide the same six panels and operations as Mac servers. The Mac-first Swift companion recommendation below is therefore provisional, not an accepted architecture. Reassess it against portable service ownership before implementation. The user is open to making protected Keychain assistance available only when viewer and session owner are the same installation. Remote viewers would retain managed SSH access without remote Keychain retrieval/insertion/management. This credential boundary is proposed, not implemented.

## Recommendation

Use a small, independently supervised Swift host component on Mac A to compose existing storage and host services. Keep the Go terminal server responsible for persistent PTYs and libghostty-vt. Connect them through local IPC. Prefer explicit operations over making Go invoke Swift separately for each request. The Swift component must stay available without A's GUI and must not call back into the app to execute ordinary operations.

This is a recommendation from source inspection, not a verified headless executable. The current package structure supports reuse, but managed SSH ownership, credential authorization, process supervision and database coordination still need work. Do not migrate the existing SQLite database, copy A's stores onto B, or rewrite all services in Go to prepare transport.

The confirmed contract is installation-local authority. B views and operates A's information. Opening A's managed SSH profile on B requests an SSH connection originating on A, possibly onward to host C. Remote server connections and non-Mac installation remain future tasks.

## Primary-source findings

External source snapshots were resolved from GitHub's default-branch API during this research:

- Zed: `f99c53f4f645efa12194da2e8e5a37bda9fa4e77`.
- T3 Code: `98fd5f2fe2967fb54286ad402fdb3182394dfb20`.

These are inspected source snapshots, not claims about an installed or released version.

### Zed reuses application services in a headless process

[Official remote development documentation](https://zed.dev/docs/remote-development), [pinned documentation](https://github.com/zed-industries/zed/blob/f99c53f4f645efa12194da2e8e5a37bda9fa4e77/docs/src/remote-development.md#L13-L19), separates local UI from remote source files, language servers, tasks and terminals. The local side stores unsaved changes and recent projects. This is evidence that remote execution does not require moving all UI persistence onto the server.

The implementation uses `gpui_platform::headless()` and initializes `HeadlessProject`, rather than requiring a desktop window. [Server startup](https://github.com/zed-industries/zed/blob/f99c53f4f645efa12194da2e8e5a37bda9fa4e77/crates/remote_server/src/server.rs#L675-L676), [initialization](https://github.com/zed-industries/zed/blob/f99c53f4f645efa12194da2e8e5a37bda9fa4e77/crates/remote_server/src/server.rs#L760-L762). `HeadlessProject` composes existing `WorktreeStore`, `GitStore`, project environment and headless extension services. [Source](https://github.com/zed-industries/zed/blob/f99c53f4f645efa12194da2e8e5a37bda9fa4e77/crates/remote_server/src/headless_project.rs#L57-L86). Reusing application infrastructure does not imply running the desktop GUI.

SSH bootstrap uses the initiating machine's `ssh` and configuration. The remote binary starts through a proxy that can reconnect to an existing daemon. [Pinned docs](https://github.com/zed-industries/zed/blob/f99c53f4f645efa12194da2e8e5a37bda9fa4e77/docs/src/remote-development.md#L224-L258). Remote Git auto-fetch runs on the server; server network proxy configuration is separate from the viewer's. [Settings and proxy locality](https://github.com/zed-industries/zed/blob/f99c53f4f645efa12194da2e8e5a37bda9fa4e77/docs/src/remote-development.md#L175-L204).

Important limit: the daemon exits after ten minutes waiting for a new connection. [Actual timeout and shutdown](https://github.com/zed-industries/zed/blob/f99c53f4f645efa12194da2e8e5a37bda9fa4e77/crates/remote_server/src/server.rs#L517-L558). Zed proves a headless reuse boundary, not Ibudo's required persistent service lifetime. Its client-origin SSH bootstrap also does not establish Ibudo's A-origin managed-profile behavior; that must be designed explicitly.

### T3 Code makes the execution host authoritative

[Official architecture source](https://github.com/pingdotgg/t3code/blob/98fd5f2fe2967fb54286ad402fdb3182394dfb20/docs/internals/overview.md#L3-L19) explicitly assigns provider processes, terminals, Git and files to the server. Clients must not substitute their own filesystem, credentials or machine state. RPC separates independently versioned clients and servers. The [server composition](https://github.com/pingdotgg/t3code/blob/98fd5f2fe2967fb54286ad402fdb3182394dfb20/apps/server/src/server.ts) imports and assembles terminal, Git, workspace filesystem and persistence services. This supports a service-host boundary rather than a GUI command proxy.

[T3 remote-access documentation](https://github.com/pingdotgg/t3code/blob/98fd5f2fe2967fb54286ad402fdb3182394dfb20/docs/user/remote-access.md#L207-L232) says desktop-managed SSH starts or reuses a remote server, forwards its port, and leaves projects, credentials and execution on that host. Removing the connection stops a launcher-owned server but preserves a previously running server. [Remote architecture](https://github.com/pingdotgg/t3code/blob/98fd5f2fe2967fb54286ad402fdb3182394dfb20/docs/internals/remote.md#L168-L179) distinguishes desktop SSH lifecycle from connection runtime and protocol capabilities.

GUI independence depends on deployment. Closing the desktop's last window stops its local server. [Documented lifecycle](https://github.com/pingdotgg/t3code/blob/98fd5f2fe2967fb54286ad402fdb3182394dfb20/docs/user/remote-access.md#L24-L26). A separately installed [background service](https://github.com/pingdotgg/t3code/blob/98fd5f2fe2967fb54286ad402fdb3182394dfb20/docs/user/background-service.md) runs without the desktop. macOS service availability still requires the user to remain logged in and the Mac awake; Linux uses systemd user services and lingering. [Platform limits](https://github.com/pingdotgg/t3code/blob/98fd5f2fe2967fb54286ad402fdb3182394dfb20/docs/user/background-service.md#L84-L103). Closing an app, logging out and rebooting are different requirements.

Credentials are host-owned, not necessarily stored the same way as Ibudo's: T3's [ProviderCredentialStore](https://github.com/pingdotgg/t3code/blob/98fd5f2fe2967fb54286ad402fdb3182394dfb20/apps/server/src/provider/ProviderCredentialStore.ts) delegates to a [host filesystem secret store](https://github.com/pingdotgg/t3code/blob/98fd5f2fe2967fb54286ad402fdb3182394dfb20/apps/server/src/auth/ServerSecretStore.ts#L154-L174). This is no reason to migrate Ibudo's Keychain secrets.

Borrow execution locality, explicit service lifetime and versioned operation contracts. T3's orchestration event log, peer delegation, relay/cloud identity and shared thread projections solve other problems and are unnecessary for this panel bridge.

## Ibudo evidence and proposed ownership

Repository snapshot: branch `feat/server-panel-services`, HEAD `93f8965070a7856090196426e7e196d879185d6b`. No stash was applied. Paths below are absolute and refer to the inspected checkout.

| Panel or resource | Existing implementation | Recommended headless boundary and remaining cost |
| --- | --- | --- |
| Files | [LocalFileTreeService.swift](/Users/asyl/Documents/ibudo/IbudoServices/FileTree/LocalFileTreeService.swift), [LocalFileWatchService.swift](/Users/asyl/Documents/ibudo/IbudoServices/FileWatch/LocalFileWatchService.swift), [Go filesystem handler](/Users/asyl/Documents/ibudo/RemoteHelpers/ibudo-remote/internal/server/filesystem.go) | Swift host can reuse local services; Go already offers a second execution adapter for remote filesystem work. Translate panel context into host requests without requiring a live pane or window. Do not assume the helper covers every UI feature. |
| Git | [GitRepositoryServiceBundle.swift](/Users/asyl/Documents/ibudo/IbudoServices/Git/GitRepositoryServiceBundle.swift), [Go Git service](/Users/asyl/Documents/ibudo/RemoteHelpers/ibudo-remote/internal/remotegit/service.go) | Bundle already injects command runners/files and selects local or remote execution. Preserve operation queues and repository identity; keep credentials and Git processes on A. Reuse this composition before creating another Git business-logic implementation. |
| SSH profiles | [SSHProfileStore.swift](/Users/asyl/Documents/ibudo/IbudoStorage/SSH/SSHProfileStore.swift), [SSHCredentialCoordinator.swift](/Users/asyl/Documents/ibudo/IbudoServices/SSH/SSHCredentialCoordinator.swift) | Read/edit through A's existing stores. Profile metadata and credential references are distinct from secrets. Opening a profile must resolve it on A and start A's managed connection, not send a launch command or key to B. |
| Ports | [LocalPortDiscoveryStore.swift](/Users/asyl/Documents/ibudo/IbudoServices/Ports/LocalPortDiscoveryStore.swift), [LocalPortScanner.swift](/Users/asyl/Documents/ibudo/IbudoServices/Ports/LocalPortScanner.swift), [LocalPortURLPolicy.swift](/Users/asyl/Documents/ibudo/IbudoCore/Ports/LocalPortURLPolicy.swift) | Reuse actor/scanner on A. Port data is live host state, not a database to migrate. Opening a URL requires separate routing semantics: B's localhost does not refer to A. Forwarding and remote browser behavior remain future product work. |
| Snippets | [SnippetStore.swift](/Users/asyl/Documents/ibudo/IbudoStorage/Snippets/SnippetStore.swift) | Existing GRDB CRUD uses `AppDatabase`. Expose A's store; no new JSON store or replicated B copy. Listing/editing and executing a snippet are separate operations; execution targets A's selected terminal. |
| Activity | [ActivityEventStore.swift](/Users/asyl/Documents/ibudo/IbudoStorage/Activity/ActivityEventStore.swift) | Existing GRDB store already sanitizes events and prunes retention. Reuse it; host operation producers must continue appending when GUI is absent. Reading stored history alone does not relocate app-owned producers. |

[Package.swift](/Users/asyl/Documents/ibudo/Package.swift) already separates `IbudoStorage` and `IbudoServices` from the app. Storage depends on Core and GRDB; Services depends on Core/Diagnostics and macOS CoreServices/Security. A targeted import search found no AppKit/SwiftUI imports in Core, Storage or Services. This supports Mac headless reuse, not a claim that those modules compile unchanged on Linux. Local file code imports Darwin, and Services links macOS frameworks.

[AppDatabase.swift](/Users/asyl/Documents/ibudo/IbudoStorage/AppDatabase.swift) opens a GRDB `DatabaseQueue` at a supplied path. Reuse [DatabasePathResolver.swift](/Users/asyl/Documents/ibudo/IbudoStorage/DatabasePathResolver.swift) and the existing namespace, not a new server data root. [DatabaseBootstrapper.swift](/Users/asyl/Documents/ibudo/IbudoStorage/DatabaseBootstrapper.swift) owns open/migrate/recovery behavior. Two processes independently running migration/recovery is an unresolved risk, not an established safe configuration. Prefer one owner for panel mutations and coordinated bootstrap. If the GUI retains other database access, validate cross-process locking, schema compatibility and change notification. Avoid a blanket database ownership rewrite merely to add panels.

### Managed SSH is the consequential extraction

[TerminalRuntimeRegistry.swift:389](/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/TerminalRuntimeRegistry.swift:389) prepares SSH against pane entries and an adapter, owns generation bindings, and creates `SSHOwnedConnection` for managed profiles. [SSHOwnedConnection.swift:31](/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/SSH/SSHOwnedConnection.swift:31) closes its control connection on deinitialization. [SSHSessionLauncher.swift](/Users/asyl/Documents/ibudo/IbudoTerminalRuntime/SSH/SSHSessionLauncher.swift) handles remote session bootstrap. Some adjacent registry extensions import AppKit. Linking the whole runtime into a headless component does not remove its pane/surface lifecycle assumptions.

Extract only connection/process ownership and helper orchestration from the registry's GUI lifetime. Keep rendering and focus in the client. A's host resolves profile ID/revision and A's environment, keys, agent and known-host policy. A launches SSH to C; Go may own the resulting persistent terminal PTY. B attaches/views through the service. A helper running on C is a downstream capability endpoint, not a replacement owner for A's profile store.

Credential locality is necessary but insufficient for unattended execution. [SSHCredentialKeychainStore.swift:106](/Users/asyl/Documents/ibudo/IbudoServices/SSH/SSHCredentialKeychainStore.swift:106) sets non-synchronizable, device-local data-protection Keychain identity. [Access policy at line 126](/Users/asyl/Documents/ibudo/IbudoServices/SSH/SSHCredentialKeychainStore.swift:126) requires `WhenUnlockedThisDeviceOnly` and `.userPresence`. Existing saved secrets therefore cannot be assumed usable without interaction. The current credential composition also lives in [the app](/Users/asyl/Documents/ibudo/Ibudo/RuntimeComposition/SSHCredentialRuntimeComposition+Live.swift).

Do not weaken that policy silently or copy secrets to B. A host can remain operational and report a credential-approval requirement. Supporting every profile while A's GUI is closed still needs an explicit decision about host-side authentication UI, preauthorized agent/key use or another approved credential policy. Client authentication on B does not automatically satisfy A's Keychain user presence. Helper signing/access identity, unlocked/locked sessions and TCC file permissions need runtime verification.

## Viable implementation boundaries

| Boundary | Cost and fit |
| --- | --- |
| Independently supervised Swift host plus existing Go terminal server | Recommended for Mac-first work. Reuses stores, validation, credentials, Git and Ports behavior. Costs one additional process, local IPC, startup/version coordination and focused SSH extraction. A Swift service can be the panel entry point; Go does not have to become a universal front door. |
| Go entry point forwarding panel operations to a persistent Swift host | Viable if a single Go endpoint is a concrete requirement. Preserves reuse but adds an IPC hop, error translation and dependency supervision. Same SSH/credential extraction remains necessary. Start here only if endpoint ownership requires it. |
| Go implementations for all panels, reading existing SQLite | One primary service language, but duplicates GRDB/domain validation, migrations, Activity policy and macOS credential handling. Existing Go filesystem/Git code reduces only part of that cost. Future portability alone does not justify this rewrite now. |
| GUI-owned callbacks, or launching the desktop app hidden | Small initial change but fails the requirement that the server serve operations without the GUI. A separate executable sharing Swift code is different from keeping the application running invisibly. |

A narrower Swift executable that composes existing library services is the simplest grounded option. Avoid a generalized plugin host, Swift/Go FFI, or a third database. Cross-platform support can later implement host capabilities behind the same operation contracts, with explicit unsupported capabilities rather than accidental local fallback.

## Transport preparation does not require shared layout persistence

Prepare installation identity, capability/version negotiation, bounded request/result DTOs, stable resource and terminal IDs, cancellation/error outcomes, and authorization at the service boundary. Local Unix IPC is enough to exercise ownership first. Future network transports can carry those operations without changing where execution occurs.

Keep workspace/window/split layout and panel presentation in their current persistence unless a separate product decision requires shared layout. Existing service inputs carry workspace/tab/pane context, but that does not require a shared workspace database: translate validated resource identity and use client context only for correlation or presentation. Server execution identity must remain valid after the initiating window closes.

Retain the existing database and session formats. [LocalTerminalServer.swift](/Users/asyl/Documents/ibudo/Ibudo/LocalTerminalServer.swift) already locates Go's socket beside app state. [TerminalServer/main.go](/Users/asyl/Documents/ibudo/TerminalServer/main.go) already accepts explicit terminal IDs, command, cwd and environment. Those are useful integration points, not evidence that all panel/SSH lifecycles already persist. Do not make transport preparation depend on moving session layout into Go's ledger.

## Product decisions and verification limits

- Availability is confirmed for GUI closed. Login/logout, locked screen, sleep, reboot and first service installation are separate acceptance cases. Recommend a per-user service first; do not promise logged-out availability.
- Decide how user-presence SSH secrets can be authorized when A's GUI is closed. This is the main unresolved conflict with universal unattended profile opening.
- Define which operations each panel exposes, especially port URL opening/forwarding, file reveal/open, snippet execution and Activity producers. Client-only actions need explicit behavior for remote resources.
- Decide terminal close versus viewer detach and ownership when several clients operate the same SSH session. Begin with explicit operation outcomes and refresh; distributed collaboration machinery is not required.
- Before implementation, validate the headless composition, Keychain identity/access and database coordination in a small acceptance slice. Required scenario: quit A's GUI, use B to read every panel, mutate A's snippet, run Git on A, and open A's managed profile with observable A-origin SSH. Confirm persistent sessions survive viewer disconnect.

No GUI or runtime experiments were performed, no executable was built, and no tests were run. Evidence is official documentation and source inspection; headless credential success, concurrency and complete panel parity remain unverified. No code, branch, stash, Kaneo or memory state was changed.
