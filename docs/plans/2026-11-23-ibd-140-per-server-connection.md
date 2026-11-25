# IBD-140 per-server connection implementation plan

> Execute one step at a time. Verify it before starting the next.

**Goal.** Give each server one app-owned connection and preserve the single-Mac experience.

**Architecture.** The connection owns a Unix socket endpoint and its lifecycle policy. The app associates a workspace with the connection that supplied its layout. A forwarded endpoint can verify its owner without any local lifecycle capability.

**Source spec.** [Ibudo remote servers, Mac to Mac](../specs/2026-11-23-ibudo-remote-servers-design.md) and [terminal protocol](../../TerminalServer/PROTOCOL.md). The source locations below describe the tree before IBD-139.

## Director amendments (2026-11-23)

These override anything below that disagrees.

1. Starts after IBD-139 is merged into `feat/ibd-5-remote-servers`; the worktree is created from that commit, so step 1 is a baseline check, not a rebase.
2. Follow the IBD-139 plan's amendments where the two plans meet: no per-app view state split (IBD-146), no new owner-only gates on session methods.
3. Commit after each numbered step on the worktree branch, conventional format, no attribution.
4. Add types only where a call site needs them now. If a row in the inventory needs no change to keep one Mac working and to let a second connection exist, leave it for IBD-142/143 and say so in the report.

## 1. Decisions

| Decision | Alternative considered and reason |
| --- | --- |
| Use one `ServerConnection` per installation, with local and forwarded cases. Reuse the service exchange and viewer stream. | A shared socket or a new transport framework adds multiplexing and changes how one-request service calls and long-lived terminal streams work. |
| Put the sole local helper and startup coordinator under app ownership. Fix the helper's path at construction. | Leaving global helpers that accept a socket path lets a caller send a forwarded path to process-management code. |
| Derive workspace ownership from the layout read. Inherit it for new tabs and panes. Capture it before starting work. | Resolving by current focus after an await can send a restored, hidden or formerly focused pane's operation to the wrong server. |
| Require an explicit installation pin for a forwarded endpoint. Compare the pinned `server.info` result's epoch with `hello.serverID` on the actual viewer stream. | Trusting a path, hostname or first response can accept a different Mac. Probing on one stream and attaching on a fresh unchecked stream leaves a socket-replacement race. The existing epoch links the two replies without a wire change. |
| Keep remote lifecycle probes read-only. Give terminal operations their own verified stream and keep local bind and process execution behind the local type. | A Boolean at each call site leaves missed paths such as detached close and retry. A generic remote RPC client would make `storage.bind` expressible. |
| Use server-qualified references for anything shared across connections. Keep raw IDs within a server and path keys within that server's stores. | Renumbering wire IDs would lose existing terminal attachments. Adding owner columns to local-only tables creates migrations before there is a remote reader or writer. |

## 2. Types and ownership

Preferred Swift signatures. Reuse existing startup and service types.

```swift
public enum ServerConnection: Sendable {
  case local(LocalServerService)
  case forwarded(Forwarded)
}

extension ServerConnection {
  public struct Forwarded: Sendable {
    public init(socketPath: String, pinnedServerID: String)
    public func probe() async throws -> ServerHandshake
  }
}

public actor LocalServerService {
  public init(socketPath: String)
  public func ensureRunning() async throws -> Bool
  public func restart() async throws
}
```

- Put `ServerConnection` beside the terminal session in `IbudoTerminalRuntime`. Let that target import `IbudoServices` for the existing Unix exchange and service client. Both currently depend on Core, and Services has no dependency on TerminalRuntime (`Package.swift:76`, `Package.swift:94`, `project.yml:320`, `project.yml:360`).
- Compose once in `IbudoApp`. The local case carries the fixed, namespace-resolved socket, the local service client and the helper. The app retains this connection and its local startup/binding state. Keep the last successfully bound `ServerIdentity` there for protected insertion. Preserve the startup coordinator's ordering and same-process ensure coalescing. The app owns the local boot-ID callback. A forwarded connection carries an immutable socket and pin, with the live epoch coming from a successful probe. Tests inject a second instance. IBD-141 supplies the stored pin and path later.
- At IBD-139 layout ingress, associate the materialized workspace store with its source connection. Keep one owner per materialized graph in IBD-140. `WorkspaceStore.workspace(containingTabID:)` and `workspace(containingPaneContentID:)` already find the workspace (`IbudoPaneRuntime/Workspaces/WorkspaceStore.swift:320`, `:335`). Resolve through that owner when preparing a terminal and give the session an immutable connection. Close, status, resize and reconnect use the captured instance. Keep ownership in app/runtime composition, outside the encoded layout. When IBD-142 combines stores for presentation, resolve by the owning graph or a server-qualified reference. An unknown owner is an unavailable route.
- IBD-139 plans an injected session adapter over `session.exchange.*`, with bind → reset cleanup → authoritative read → runtime creation. Give that adapter the local connection, associate the graph at read completion, and carry the same owner and `sessionRevision` into its existing write queue. Preserve storage bootstrap, viewer-local selection and the failure gate. IBD-139 moves reset cleanup into the session service. If it removes the Swift close-reset helper, use the session adapter and skip that helper edit.

## 3. Site-by-site inventory

| File and line | Current assumption | Change now or later |
| --- | --- | --- |
| `Ibudo/LocalTerminalServer.swift:10,23,37` | Resolves one fixed socket, calls the close-reset helper, constructs the Ghostty/headless adapter. | Now. Resolve the local path at app composition, bind reset cleanup to the local capability and construct the adapter with an explicit connection. Preserve XCTest isolation. |
| `Ibudo/IbudoApp.swift:85,117,174,243,797`; `Ibudo/LocalServerStartupView.swift:8,23,58,84` | Static bind configuration, shared startup and ready callback, local cleanup, fixed adapter and implicit gate. | Now. Inject one coordinator and connection. Keep the existing startup screen, compatibility choices, restart invalidation, reset acknowledgement and profile refresh. |
| `IbudoTerminalRuntime/LocalServer/LocalServerService.swift:4,30,39,45,78`; `Ibudo/RuntimeComposition/TerminalRuntimeComposition.swift:43` | Global helper, arbitrary socket arguments and a static ready hook that republishes viewer-local control. | Now. Only the local case owns the helper. Make all three operations pathless and scope the ready hook to that instance. |
| `Ibudo/ManagedSSHServerBootstrap.swift:12,26,34`; `TerminalServer/host_services.go:120` | Static readiness config and owner; native bind to fixed socket; Go requires direct owner. | Now. Inject a local-only binder/client and read its exact bound installation and epoch. Keep Go authorization. |
| `Ibudo/RuntimeComposition/SSHSecretInsertionPreparedDelivery.swift:17,24`; `Ibudo/RuntimeComposition/SSHSecretInsertionRuntimeComposition.swift:368,407` | Compares with static local owner and dials the fixed protected socket. | Now. Inject local owner and protected-socket capability, retaining the exact identity check at preparation and delivery. IBD-143 hides the action for remote panes. |
| `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift:46,58,76,129`; `Ibudo/RuntimeLaunchBootstrap.swift:225`; `Ibudo/TerminalRuntimeBootstrap.swift:562` | The runtime builds one adapter against one socket. | Now. Give adapter and session the connection for the materialized layout. Keep headless and injected adapters. IBD-142 selects the graph for a remote workspace. |
| `IbudoTerminalRuntime/LocalServer/LocalServerTerminalSession.swift:87,165,206,235,271`; `IbudoTerminalRuntime/LocalServer/LocalServerConnection.swift:13` | Status list and detached close dial raw paths. Every viewer ensures before attaching. | Now. Route all three through the session's connection. Keep the low-level Unix stream path-based and internal. Gate every forwarded terminal stream before its first terminal operation. |
| `IbudoServices/Server/ServerServiceClient.swift:4,22,37,70`; `IbudoServices/Server/UnixServerServiceTransport.swift:5,31` | Each composition site constructs the same-path client. The client and transport already accept injection and open fresh exchanges. | Now. Construct them from the connection and reuse existing wire checks. Keep the forwarded client's generic send private. |
| `Ibudo/IbudoApp.swift:87,91,115`; `Ibudo/RuntimeLaunchBootstrap.swift:308,314,318`; `Ibudo/RuntimeComposition/TerminalRuntimeComposition.swift:81` | SSH profile/connect clients, their defaults and managed SSH extensions use one server. App also creates a Snippets client here. | Now. Replace endpoint construction and preserve existing injected-vs-default behavior. IBD-143 changes profile, connect, import, nested SSH Files/Git/tools/transfers and their store selection. |
| `Ibudo/RuntimeComposition/FilesRuntimeComposition.swift:25,136,146`; `Ibudo/RuntimeLaunchBootstrap.swift:390`; `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+FilePreviewActions.swift:38` | Static Files service supplies tree, watch, search, preview and file actions. Search indexes use the app database. | Now. Construct the Files service with the graph's connection; remove the static. IBD-143 handles remote context, preview actions, search and watches. |
| `Ibudo/RuntimeComposition/GitRuntimeComposition.swift:37,40,45,51,60,114` | Single Git client, restart hook, repository store and operation queue, including Changes/GitHub routing. | Now. Compose the service, caches and queue with the same graph owner and put restart invalidation on local startup. IBD-143 changes repository/operation routing and any shared projections. |
| `Ibudo/RuntimeComposition/RuntimeLaunchFoundationComposition.swift:67`; `Ibudo/RuntimeComposition/ServerSnippetsRuntime.swift:34` | Fallback Snippets client and its refresh loop are tied to one endpoint. | Now. Inject a connection behind both default construction paths. IBD-143 selects the appropriate panel, palette and mutation state. |
| `Ibudo/RuntimeLaunchBootstrap.swift:353`; `IbudoServices/Ports/ServerPortScanner.swift:10`; `IbudoAppShell/Ports/PortsPanelController.swift:59` | Ports scanner is constructed with `isLocal: true`, which drives local URL actions. | Now. Inject endpoint and derive locality. IBD-143 switches the scanner and clears stale displayed results. |
| `Ibudo/IbudoApp.swift:266`; `Ibudo/Diagnostics/IbudoRuntime+DiagnosticsPanel.swift:13` | Activity history comes from one server alongside viewer diagnostics. | Now. Inject endpoint for host history. IBD-143 switches the history source by workspace. Viewer diagnostics stay in the app. |
| `Ibudo/IbudoApp.swift:175`; `Ibudo/RuntimeComposition/RuntimePersistenceComposition.swift:49,79`; `IbudoPaneRuntime/Workspaces/WorkspaceStore.swift:6,320,335` | Before IBD-139, app-local layout I/O feeds one workspace graph; IDs such as `base` are unqualified. | Now. Recheck the IBD-139 seams and tag the graph at ingress. IBD-142 qualifies references where it combines graphs, and implements selection/numbering. |
| `Ibudo/TerminalRuntimeBootstrap.swift:580,598,613`; `IbudoTerminalRuntime/LocalServer/LocalServerTerminalSession.swift:285,297`; `Ibudo/LocalControl/LocalControlReads.swift:13` | Launch derives CWD, environment and CLI socket on the viewer. CLI has its own local Git reader. | Preserve local launch and local-control behavior now. IBD-142 must settle ordinary remote attach/launch defaults before exposing panes. IBD-143 audits remaining host-dependent actions and CLI reads. |
| `TerminalServer/service.go:177,203,217`; `TerminalServer/main.go:625,645,649,672` | Ensure can remove a refused socket then launch; restart may stop the PID from hello. Go uses separate service mode and terminal stream. | Now. Leave Go and the wire alone. Remove client paths from a forwarded endpoint to the helper. |

### Identifiers and path keys

| Resource | IBD-140 rule and consequence of waiting |
| --- | --- |
| Terminal ID | Keep the server's raw ID on the wire and in reset records. Pair it with the installation wherever it escapes its session or graph. Reuse `ServerResourceReference` (`IbudoCore/Server/ServerIdentity.swift:15`, declaration only). Without that pairing, matching IDs could make detached close target a different installation. |
| Workspace, tab and pane content IDs | Keep raw IDs inside one owner graph and its registry. Use a server-qualified reference at any cross-graph lookup. IBD-142 must qualify switcher selection, retained pane keys and control targets before mixing graphs; `base` is already reused and pane registry storage is by raw ID (`IbudoPaneRuntime/Workspaces/WorkspaceStore.swift:6`, `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift:25,48`). Rewriting IDs would break layout links and the existing terminal-ID mapping. |
| Git repository ID and caches | Scope the Git store, bindings, operation queue and related path caches to the owning graph now. A shared lookup must key by installation plus `GitRepositoryID`. Keep the existing inner root plus `.local` or `.ssh` key while only local Git is composed. Before sharing any Git state in IBD-143, include installation in the shared key, including nested SSH. Equal roots or profile UUIDs otherwise alias snapshots, jobs and captured mutations (`IbudoCore/Git/GitRepositoryIdentity.swift:3,52`, `IbudoServices/Server/ServerGitService.swift:11`, `Ibudo/Git/GitFocusedRepoRuntimeStore.swift:23`). |
| Files search, watch and preview | Keep service/watch state under the owning graph. If a result crosses graphs, compare the server before comparing path, tab or generation. Keep the SQLite search index local-only in IBD-140. IBD-143 must namespace scopes and all SQL reads/writes/cleanup before sharing it, or give each server its own index. Equal workspace/tab/pane IDs and roots can otherwise reuse or prune another host's search results (`IbudoCore/FileSearch/FileSearchContracts.swift:141,220`, `IbudoStorage/FileSearch/FileSearchIndexMigration.swift:31,63`). |
| `git_repo_cache`, `recent_locations`, `github_cache` | Keep existing schema. Schema and diagnostics reference `git_repo_cache` and `recent_locations`; the source scan found no live Swift readers/writers for either. `git_repo_cache` keys by root, `recent_locations` by ID. If used for multiple hosts, qualify paths and IDs first or reads could return another host's entries. The active GitHub cache uses the bare root for `.local`. Namespace it before IBD-143 accepts another host's results or the wrong repository binding can be reused (`IbudoStorage/InitialSchemaMigration.swift:81,90,97`, `IbudoStorage/GitHub/GitHubCacheStore.swift:35,43`). |

## 4. Ordered implementation steps

1. **Rebase onto IBD-139 and capture the baseline.** Verify layout read/write and revision handling use the IBD-139 transport and its local bind gate. Identify the snapshot-to-store seam and any remaining local reset cleanup. Run the focused startup suite, `just focused-test IbudoIntegrationTests IbudoIntegrationTests/LocalServerStartupTests`, plus `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests` and `just focused-test IbudoComponentTests IbudoComponentTests/SessionPersistenceCoordinatorTests`. Record any pre-existing failure.
2. **Inject local lifecycle and endpoints.** Add `ServerConnection` with its local case. Replace static startup, bind, callback and Files state at the composition sites above. Route the viewer, detached probes, close-reset helper and protected delivery using the explicit local endpoint. Keep the application boot order and test defaults. Verify with `just build`, the focused startup command, `swift test --no-parallel --filter LocalServerTerminalSessionTests` and `swift test --no-parallel --filter SessionResetCleanupSwiftPMTests`. This is the first reviewable commit boundary.
3. **Carry the layout owner into the graph.** Associate the IBD-139 layout source with the workspace store and derive terminal preparation from it, including nonselected restore, tab creation and retry. Compose per-owner services and keep graph-local stores. Avoid a second layout provenance field in SQLite. Verify with `just component-test` and IBD-139's focused revision/restore checks. Verify the nonselected and selected workspaces both use their source, including a missing-owner fixture if the resolver can receive one. This is the second commit boundary.
4. **Add the forwarded case and prove refusal.** Implement the probe and verified terminal stream below. The fake endpoint must observe `hello` and `server.info` (in their respective modes) without a local helper or bind. Verify with `swift test --no-parallel --filter PerServerConnectionTests` (proposed suite), `just build` and the manual check below. This is the third commit boundary. Create commits only when explicitly requested.

Use the repo's shared DerivedData and serial Xcode recipes with coverage disabled. Run Swift/Xcode commands outside the sandbox. If Xcode membership changes, update `project.yml` as needed and run `just generate`.

### Forwarded wire policy

- The readiness probe sends just `server.info` and `hello`. Validate the existing service response envelope, the supplied installation pin, protocol version 3 and equality of terminal `hello.serverID` with `server.info.identity.epoch`. The first service frame is on a fresh exchange and Go closes it after replying (`TerminalServer/main.go:625`, `IbudoServices/Server/ServerServiceClient.swift:22,55,88`). Treat build, PID and replaced fields as observations. Failure returns an unavailable/incompatible/identity error through the caller's existing error path.
- Every forwarded terminal stream starts with a bounded `hello`, matched to a fresh pinned `server.info` result. Send `attach` on that very stream only after validation. Keep it pending outside the active session until verified. Apply the same gate to detached `list` and detached `terminate` before they are available to remote callers. Normal input, status, resize and explicit termination follow a verified stream. Re-verify after reconnect and recheck cancellation/generation before sending any operation. A mismatch or timeout closes the pending stream and fails the current operation.
- Forwarded constructors accept only the path and pin. They hold no helper, restart callback, binder or protected path capability. Their service client exposes only the typed handshake through this route. The app's bind and reset cleanup take the local owner and never take a generic connection or raw path. Preserve the Go owner gate. Later remote layout and panel work needs pinned, operation-specific service access that excludes `storage.bind`.

## 5. Test plan

- Pure policy and socket coverage in `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/PerServerConnectionTests.swift` (proposed). Reuse the Unix fake-listener approach from `SwiftPMTests/IbudoServicesSwiftPMTests/ServerServiceTransportTests.swift:16`. Create two independently identified socket fixtures. Verify distinct replies and exact operation logs. Test a matched pin and epoch, a wrong pin, a matching installation with a different process epoch on the attach stream, and a `hello` that never replies. On failure assert no `attach`, `terminate`, `storage.bind`, local fallback or ready callback. On success assert `attach` follows `hello` on the same stream. Use a fixture only; verify frames at the production send gate without needing to render AppKit. Reuse existing hosted startup, viewer, and layout tests for their respective behavior.
- Provide an opt-in SwiftPM case `PerServerConnectionTests/probesForwardedFixture` (proposed) that invokes the same forwarded connection code with an explicit socket path and pin. Assert protocol/epoch match and `directOwnerGUI == false`. In the fake test, assert the actual method log and use local lifecycle spies. On the real forward, verify the same helper/ready hooks are untouched and both the fixture server and the forward are still alive after the call.
- For manual acceptance, prepare a server on the other Mac with `just terminal-server-build` and run its `.build/terminal-server/IbudoTerminalServer.app/Contents/MacOS/terminal-server --socket "$fixture_socket" --state-dir "$fixture_state"` in the foreground. Use a private disposable state directory and short absolute socket path. Obtain the pin from that fixture's `installation-id` on its Mac. No production socket, state or storage bind is needed. On the viewing Mac, use an unused socket path in a private directory. In separate terminals run:

```sh
/usr/bin/ssh -N -o BatchMode=yes -o ExitOnForwardFailure=yes \
  -L "$forward_socket:$fixture_socket" "$fixture_host"
```

```sh
IBUDO_TEST_FORWARDED_SOCKET="$forward_socket" IBUDO_TEST_FORWARDED_PIN="$fixture_pin" \
  swift test --no-parallel --filter PerServerConnectionTests/probesForwardedFixture
```

Record the returned installation, epoch, protocol and non-owner peer status from the opt-in case. Stop the two fixture processes and remove only their disposable directories.

- Final checks on implementation: `just swiftpm-test`, `just unit-test`, `just component-test`, `just integration-test`, and `swiftlint lint --no-cache --only-rule file_length`. Run suites serially. Run the IBD-139 layout checks and the real-forward case above. Source-scan `Ibudo`, `IbudoTerminalRuntime` and `IbudoServices` for old fixed-path/global references and confirm any helper or bind calls are confined to local composition. Use isolated app/test state throughout. Repeat IBD-139's local relaunch smoke with a shell marker and terminal ID, and exercise startup Retry/Keep Running using fixtures. A skipped real-forward case leaves the manual criterion pending.

## 6. Risks and controls

| Risk | Control |
| --- | --- |
| A dead forward is mistaken for a stale local socket. Restart can signal a PID belonging to another process on the viewer. | Steps 2 and 4 confine process work to the local type and exercise the forwarded policy with two listeners. |
| A tunnel reconnects to the wrong process between discovery and attach. | Step 4 matches the epoch on the actual terminal stream and rejects mismatches before sending. Durable installation ownership survives a legitimate process restart. |
| A canceled attach races an explicit pane close or a size change. | Step 4 rechecks session state after the probe and before publishing the stream. Preserve local ordered terminate and existing generation guards. Close a pending stream on cancellation. |
| A graph becomes visible before its storage is ready, or a layout write uses another graph's revision. | Steps 1–3 preserve the local readiness gate and bind layout writes and revisions to their source connection. |
| Identical roots or IDs produce stale UI or a write on the wrong host. | Step 3 isolates the stores and keys cross-graph references by installation. IBD-142 and IBD-143 must qualify any state they make shared before enabling remote callers. |

## 7. Open questions for the director

None for IBD-140. Confirm the actual IBD-139 entry points when that change lands.

## 8. Out-of-slice findings

- IBD-139 plans forwarded shared-layout reads and owner-only writes. IBD-142 must resolve remote Create Workspace and layout edits before exposing them. Preserve the same server and revision in the eventual write path.
- Ordinary `attach` can create a terminal for a never-seen ID. Swift currently supplies viewer-derived environment, command and CWD, and Go's fallback uses prototype defaults (`IbudoTerminalRuntime/LocalServer/LocalServerTerminalSession.swift:285`, `TerminalServer/main.go:244,250,672`). IBD-142 must decide when remote restore may create a shell and how an intentional remote launch gets host-owned defaults. A matching pin only establishes where the operation would run.
- The viewer stream has a send timeout and no receive deadline (`IbudoTerminalRuntime/LocalServer/LocalServerConnection.swift:44,55`). Bound the new handshake in IBD-140. Detect half-open tunnels during established viewers in IBD-145. Hypothesis: a half-open channel can stall status and output until a transport or peer timeout.
- Local control republishing and shell environment still refer to a viewer-local socket. Audit remote CLI and tool semantics before routing them by workspace (`Ibudo/RuntimeComposition/TerminalRuntimeComposition.swift:43,48`, `Ibudo/TerminalRuntimeBootstrap.swift:613`).
- IBD-143 needs to test nested SSH from a forwarded workspace and guard import/reveal actions that currently carry viewer paths. Go permits normal managed SSH operations via the ordinary service socket, while stored-secret insertion requires the direct owner and its protected socket (`TerminalServer/host_services.go:120`, `TerminalServer/host_ssh_connections.go:82`, `TerminalServer/ssh_protected.go:40`).
