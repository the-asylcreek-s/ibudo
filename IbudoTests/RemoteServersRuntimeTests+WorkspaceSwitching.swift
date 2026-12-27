import Foundation
@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import XCTest

extension RemoteServersRuntimeTests {
  func testRemotePanelsKeepSnapshotsOnSwitchAndSuspensionAndClearOnRetire() async throws {
    let transport = SessionPersistenceTransport(replies: [
      .layout("remote", ServerSessionSnapshot(rows: try twoWorkspaceRows()))
    ], snippetTitle: "Owner snippet")
    let profile = try SSHProfile(
      id: UUID(), displayName: "Owner profile", address: "fixture.invalid",
      createdAt: .distantPast, updatedAt: .distantPast)
    await transport.setPanelProfile(profile)
    let methods = ForwardedWorkspacePanels.snippetsMethods
      .union(ForwardedWorkspacePanels.profileListMethods)
      .union(ForwardedWorkspacePanels.portsMethods)
      .union(ForwardedWorkspacePanels.activityMethods)
    let (local, remote, _) = try await localControlFixture(remoteTransport: transport, methods: methods)
    let panels = remote.panels
    defer { remote.retire() }
    let history = Task { await panels.activity.watchEvents() }
    defer { history.cancel() }
    await panels.ports.refresh()
    await panels.activity.refreshOwnerHealth()
    await panels.profiles.waitForPendingLoadForTesting()
    try await waitUntil { panels.snippets.loadState == .idle && !panels.activity.events.isEmpty }
    XCTAssertEqual(panels.snippets.snippets.map(\.title), ["Owner snippet"])
    XCTAssertEqual(panels.profiles.validProfiles, [profile])
    XCTAssertEqual(panels.activity.events.map(\.id), ["owner-event"])
    XCTAssertEqual(panels.ports.snapshot.listeners.map(\.port), [43210])
    guard case .available = panels.activity.ownerHealth else { return XCTFail("Missing owner health") }
    panels.activity.setEventExpanded(true, id: "owner-event")

    local.remoteServers.activateLocal()
    history.cancel()
    let updatedProfile = try SSHProfile(
      id: profile.id, displayName: "Updated profile", address: profile.address,
      createdAt: profile.createdAt, updatedAt: profile.updatedAt)
    await transport.setPanelProfile(updatedProfile)
    let selection = local.remoteServers.dispatchSwitcherAction(
      .select(.init(serverID: remote.serverID, resourceID: "project")), confirmation: .none)
    guard case .succeeded = selection else { return XCTFail("Could not return to the owner") }
    XCTAssertEqual(panels.snippets.loadState, .idle)
    XCTAssertEqual(panels.snippets.snippets.map(\.title), ["Owner snippet"])
    XCTAssertEqual(panels.profiles.validProfiles, [profile])
    XCTAssertEqual(panels.activity.events.map(\.id), ["owner-event"])
    XCTAssertEqual(panels.activity.expandedEventIDs, ["owner-event"])
    if case .available = panels.activity.ownerHealth {} else { XCTFail("Owner health was cleared") }
    XCTAssertEqual(panels.ports.snapshot.listeners.map(\.port), [43210])
    await panels.profiles.waitForPendingLoadForTesting()
    XCTAssertEqual(panels.profiles.validProfiles, [updatedProfile])

    local.remoteServers.activateLocal()
    remote.suspend()
    XCTAssertEqual(panels.snippets.snippets.map(\.title), ["Owner snippet"])
    XCTAssertEqual(panels.profiles.validProfiles, [updatedProfile])
    XCTAssertEqual(panels.activity.events.map(\.id), ["owner-event"])
    XCTAssertEqual(panels.ports.snapshot.listeners.map(\.port), [43210])

    remote.retire()
    XCTAssertTrue(panels.snippets.snippets.isEmpty)
    XCTAssertNil(panels.profiles.panelProjection)
    XCTAssertTrue(panels.activity.events.isEmpty)
    XCTAssertEqual(panels.activity.ownerHealth, .unknown)
    XCTAssertEqual(panels.ports.snapshot.status, .unavailable)
  }

  func testServerReplacementOfALocalPaneKeepsRemoteFocusUntilReturningToThisMac() async throws {
    let harness = try await StreamHarness()
    try await harness.start()
    let local = harness.viewer
    local.focusSelectedLocalWorkspacePane()
    XCTAssertEqual(local.paneKeyboardOwner(in: "tab-a"), "pane-a")

    let owner = ServerIdentity(serverID: "remote-mini", epoch: "remote-epoch")
    let remoteTransport = SessionPersistenceTransport(
      replies: [.layout("remote", ServerSessionSnapshot(rows: try twoWorkspaceRows()))],
      identity: owner)
    let servers = RemoteServersRuntime(client: .init(transport: LocalRequestSpy())) { _, epoch in
      try await Self.load(remoteTransport, epoch: epoch)
    }
    local.remoteServers = servers
    configure(servers) { _ in RecordingClosePolicyTerminalRuntimeAdapter() }
    servers.apply(
      try listing(UUID(), owner: owner),
      identity: ServerIdentity(serverID: "local", epoch: "local-process"))
    try await waitUntil { servers.workspaceSections.first?.status == .connected }
    let remote = try XCTUnwrap(servers.graph(for: owner.serverID))
    defer { remote.retire() }
    guard case .succeeded = servers.dispatchSwitcherAction(
      .select(.init(serverID: owner.serverID, resourceID: "project")), confirmation: .none)
    else { return XCTFail("Could not show the remote workspace") }
    local.focusActiveWorkspace(in: nil)
    XCTAssertEqual(remote.actionContext().keyboardOwnerPane?.id, "project-pane")

    let peer = try harness.peerStore()
    // The server replaces a pane only when it is its tab's last one.
    let twoPanes = try SessionViewStateRows.stripped(try harness.rows(of: peer))
    _ = peer.selectedTabStore.closePaneContent("pane-b", in: "tab-a")
    let base = try SessionViewStateRows.stripped(try harness.rows(of: peer))
    harness.send(harness.batch(2, "peer1", from: twoPanes, to: base))
    try await harness.waitForSequence(2)
    let prepared = harness.adapter.prepareRequests.count
    let focusedBefore = harness.adapter.focusedPaneContentIDs
    XCTAssertEqual(local.paneKeyboardOwner(in: "tab-a"), "pane-a")

    let replacement: PaneContentID = "pane-fresh"
    let old = try XCTUnwrap(peer.selectedTabStore.selectedTab?.paneContents.first { $0.id == "pane-a" })
    let fresh = PaneContentRecord(
      id: replacement, displayIndex: old.displayIndex, kind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: "/repo"), fallbackTitle: old.fallbackTitle)
    guard case .replaced = peer.selectedTabStore.replacePaneContent("pane-a", with: fresh, in: "tab-a")
    else { return XCTFail("The peer could not replace the pane") }
    let replaced = try SessionViewStateRows.stripped(try harness.rows(of: peer))
    harness.send(harness.batch(3, "peer2", from: base, to: replaced))
    try await harness.waitForSequence(3)

    XCTAssertEqual(try XCTUnwrap(harness.tab("tab-a")).paneContents.map(\.id), [replacement])
    XCTAssertEqual(
      harness.adapter.prepareRequests.dropFirst(prepared).map(\.paneContentID), [replacement])
    XCTAssertEqual(harness.adapter.focusedPaneContentIDs, focusedBefore)
    XCTAssertNotEqual(local.paneKeyboardOwner(in: "tab-a"), replacement)
    XCTAssertEqual(remote.actionContext().keyboardOwnerPane?.id, "project-pane")
    XCTAssertEqual(remote.terminalRuntimeRegistry.focusedPaneID, "project-pane")

    servers.activateLocal()
    local.focusActiveWorkspace(in: nil)

    XCTAssertEqual(harness.adapter.focusedPaneContentIDs.last, replacement)
    XCTAssertEqual(local.paneKeyboardOwner(in: "tab-a"), replacement)
    try await harness.stop()
  }

  func testSnippetListStaysVisibleDuringTransportRetry() async throws {
    let transport = SessionPersistenceTransport(replies: [], snippetTitle: "Owner snippet")
    let runtime = ServerSnippetsRuntime(
      service: ServerSnippetsService(client: .init(transport: transport)))
    defer { runtime.stopObserving() }
    XCTAssertEqual(runtime.loadState, .loading)
    runtime.refresh()
    await transport.waitForSnippetObservation()
    XCTAssertEqual(runtime.snippets.map(\.title), ["Owner snippet"])
    await transport.failNextServerInfo(with: ServerServiceError.disconnected)
    await transport.dropConnection()
    for _ in 0..<200 {
      if await transport.serverInfoFailures.isEmpty { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let pendingFailures = await transport.serverInfoFailures.count
    XCTAssertEqual(pendingFailures, 0, "The observer should have started retrying")
    XCTAssertEqual(runtime.loadState, .idle)
    XCTAssertEqual(runtime.snippets.map(\.title), ["Owner snippet"])
  }

  func testSnippetListClearsWhenObservationDetectsNewEpoch() async throws {
    let transport = SessionPersistenceTransport(replies: [], snippetTitle: "Old epoch snippet")
    let runtime = ServerSnippetsRuntime(
      service: ServerSnippetsService(client: .init(transport: transport)))
    defer { runtime.stopObserving() }
    runtime.refresh()
    await transport.waitForSnippetObservation()
    XCTAssertEqual(runtime.snippets.map(\.title), ["Old epoch snippet"])
    await transport.replaceEpoch()
    await transport.finishWait()
    try await waitUntil { runtime.snippets.isEmpty }
  }

  func testPaletteFindsWorkspacesAcrossMachinesAndSelectsTheRemoteWorkspace() async throws {
    let (local, mini, _) = try await localControlFixture()
    local.remoteServers.activateLocal()
    let palette = local.commandPaletteController
    palette.open(context: local.currentActionContext())
    palette.updateQuery("base")
    let row = try XCTUnwrap(palette.flatRows.firstIndex {
      $0.title == "Switch to base" && $0.subtitle == "Workspace on Mini"
    })
    XCTAssertEqual(palette.flatRows[row].category, "Workspace")
    XCTAssertEqual(palette.flatRows[row].typeLabel, "Workspace")
    XCTAssertTrue(palette.flatRows.contains {
      $0.title == "Switch to base" && $0.subtitle == "Workspace on This Mac"
    })
    palette.moveSelection(row)
    palette.runSelected()
    XCTAssertEqual(local.remoteServers.activeServerID, mini.serverID)
    XCTAssertEqual(mini.workspaceStore.selectedWorkspaceID, "base")
    XCTAssertEqual(local.workspaceStore.selectedWorkspaceID, "base")

    palette.open(context: ActionContextSnapshot(focusedWindowID: "main-window"))
    palette.updateQuery("Project")
    let localRow = try XCTUnwrap(palette.flatRows.firstIndex {
      $0.title == "Switch to Project" && $0.subtitle == "Workspace on This Mac"
    })
    palette.moveSelection(localRow)
    palette.runSelected()
    XCTAssertNil(local.remoteServers.activeServerID)
    XCTAssertEqual(local.workspaceStore.selectedWorkspaceID, "project")
    XCTAssertEqual(mini.workspaceStore.selectedWorkspaceID, "base")
  }

  func testLocalControlSelectsWorkspacesAcrossMachines() async throws {
    let transport = LocalRequestSpy()
    let (local, mini, endpoint) = try await localControlFixture(localTransport: transport)
    let servers = local.remoteServers
    servers.activateLocal()
    let identity = local.localControlRuntimeIdentity

    func run(
      _ server: String, workspace: String, generation: Int? = nil
    ) async throws -> LocalControlResponse {
      let request = LocalControlEndpointTests.request(
        address: [
          "origin_workspace": "workspace:base",
          "origin_workspace_tab": "tab:tab-a", "app_boot_id": identity.appBootID,
          "context_generation": generation ?? identity.contextGeneration,
        ],
        intent: [
          "kind": "action.run", "action_id": "workspace.select",
          "payload": ["server": server, "workspace_id": workspace],
        ])
      let data = try JSONSerialization.data(withJSONObject: request)
      return try await JSONDecoder.localControl.decode(
        LocalControlResponse.self, from: endpoint.handleAsync(data))
    }

    let stale = try await run("mInI", workspace: "project", generation: identity.contextGeneration + 1)
    XCTAssertEqual(stale.error?.diagnosticCode, "context_generation_mismatch")
    XCTAssertNil(servers.activeServerID)
    let selectRemote = try await run("mInI", workspace: "base")
    XCTAssertTrue(selectRemote.ok, String(describing: selectRemote.error))
    XCTAssertEqual(servers.activeServerID, mini.serverID)
    XCTAssertEqual(mini.workspaceStore.selectedWorkspaceID, "base")

    let selectLocal = try await run("local", workspace: "project")
    XCTAssertTrue(selectLocal.ok, String(describing: selectLocal.error))
    XCTAssertNil(servers.activeServerID)
    XCTAssertEqual(local.workspaceStore.selectedWorkspaceID, "project")
    let byID = try await run(mini.serverID, workspace: "project")
    XCTAssertTrue(byID.ok, String(describing: byID.error))
    XCTAssertEqual(servers.activeServerID, mini.serverID)
    XCTAssertEqual(mini.workspaceStore.selectedWorkspaceID, "project")

    let savedID = try XCTUnwrap(servers.snapshot?.servers.first?.id)
    let offlineID = UUID()
    let rows = [
      machineRow(savedID, mini.serverID, "Mini", epoch: mini.handshake.cursor.identity.epoch),
      machineRow(offlineID, "offline-installation", "MINI"),
    ]
    let snapshot = try JSONDecoder().decode(
      RemoteServersSnapshot.self,
      from: JSONSerialization.data(withJSONObject: [
        "local": ["hostname": "viewer", "protocolVersion": 3], "servers": rows,
      ]))
    servers.apply(snapshot, identity: ServerIdentity(serverID: "local", epoch: "local-process"))

    for (server, diagnostic) in [
      ("missing", "unknown_server"),
      ("mini", "ambiguous_server"),
      ("offline-installation", "remote_workspace_offline"),
    ] {
      let refused = try await run(server, workspace: "base")
      XCTAssertEqual(refused.error?.code, .actionUnavailable)
      XCTAssertEqual(refused.error?.diagnosticCode, diagnostic)
      XCTAssertEqual(servers.activeServerID, mini.serverID)
      XCTAssertEqual(mini.workspaceStore.selectedWorkspaceID, "project")
      XCTAssertEqual(local.workspaceStore.selectedWorkspaceID, "project")
    }
    let localRequests = await transport.requests
    XCTAssertEqual(localRequests, 0)
  }

  func testLocalControlLayoutListsWorkspacesWithTheirMachines() async throws {
    let (local, mini, endpoint) = try await localControlFixture()
    let request = LocalControlEndpointTests.request(intent: ["kind": "layout.get"])
    let data = try JSONSerialization.data(withJSONObject: request)
    for _ in 0..<2 {
      let response = try JSONDecoder.localControl.decode(
        LocalControlResponse.self, from: endpoint.handle(data))
      let rows = try XCTUnwrap(response.data?["workspaces"]?.arrayValue).compactMap(\.objectValue)
      XCTAssertEqual(rows.count, 4)
      XCTAssertTrue(rows.contains { row in
        row["workspace_id"] == .string("project") && row["name"] == .string("Project")
          && row["machine_id"] == .string(mini.serverID) && row["machine_name"] == .string("Mini")
      })
      XCTAssertTrue(rows.contains { row in
        row["workspace_id"] == .string("base")
          && row["machine_id"] == .string("local") && row["machine_name"] == .string("This Mac")
      })
      local.remoteServers.activateLocal()
    }
    try local.remoteServers.apply(
      listing(UUID(), owner: mini.handshake.cursor.identity, connected: false),
      identity: ServerIdentity(serverID: "local", epoch: "local-process"))
    let response = try JSONDecoder.localControl.decode(
      LocalControlResponse.self, from: endpoint.handle(data))
    XCTAssertEqual(response.data?["workspaces"]?.arrayValue?.count, 2)
  }

  func testLocalControlResponsesNameTheServerThatAnswered() async throws {
    let (local, mini, endpoint) = try await localControlFixture()
    let data = try JSONSerialization.data(
      withJSONObject: LocalControlEndpointTests.request(intent: ["kind": "layout.get"]))
    func answeringServer() throws -> String? {
      try JSONDecoder.localControl.decode(LocalControlResponse.self, from: endpoint.handle(data))
        .serverID
    }

    XCTAssertEqual(try answeringServer(), mini.serverID)
    local.remoteServers.activateLocal()
    XCTAssertEqual(try answeringServer(), "local")
  }

  func testPaletteRefreshesWorkspaceRowsWhileOpen() async throws {
    let rows = ServerSessionSnapshot(rows: try twoWorkspaceRows())
    let transport = SessionPersistenceTransport(replies: [.layout("mini", rows)])
    let (local, mini, _) = try await localControlFixture(remoteTransport: transport)
    let servers = local.remoteServers
    let savedID = try XCTUnwrap(servers.snapshot?.servers.first?.id)
    let viewer = ServerIdentity(serverID: "local", epoch: "local-process")
    servers.activateLocal()
    let palette = local.commandPaletteController
    palette.open(context: local.currentActionContext())
    defer { palette.close() }
    palette.updateQuery("Project")
    try await waitUntil { palette.flatRows.contains { $0.title == "Switch to Project" && $0.subtitle == "Workspace on Mini" } }

    servers.apply(try listing(savedID, owner: transport.identity, connected: false), identity: viewer)
    try await waitUntil { palette.flatRows.contains { $0.title == "Switch to Project" && $0.subtitle == "Workspace on Mini, offline" } }
    XCTAssertFalse(palette.flatRows.contains { $0.subtitle == "Workspace on Mini" })
    XCTAssertTrue(palette.flatRows.contains { $0.title == "Switch to Project" && $0.subtitle == "Workspace on This Mac" })

    await transport.enqueueReply(.layout("reconnected", rows))
    servers.apply(try listing(savedID, owner: transport.identity), identity: viewer)
    try await waitUntil { palette.flatRows.contains { $0.title == "Switch to Project" && $0.subtitle == "Workspace on Mini" } }
    XCTAssertTrue(servers.connectedGraph(for: mini.serverID) === mini)

    let channel = RecordingCommandChannel.install(
      on: try XCTUnwrap(servers.connectedGraph(for: mini.serverID)).sessionWriter)
    palette.updateQuery("Renamed")
    let renamed = servers.dispatchSwitcherAction(
      .rename(ServerResourceReference(serverID: mini.serverID, resourceID: "project"),
        name: "Renamed", graphID: servers.connectedGraph(for: mini.serverID)?.connectionID),
      confirmation: .none)
    guard case .succeeded = renamed else { return XCTFail("Remote rename failed: \(renamed)") }
    try await waitUntil { channel.sent.count == 1 }
    // The server's row comes back on the session stream: it renames the workspace in the store and
    // invalidates the projection.
    let graph = try XCTUnwrap(servers.connectedGraph(for: mini.serverID))
    _ = graph.workspaceStore.renameWorkspace("project", name: "Renamed")
    graph.refreshProjection()
    try await waitUntil { palette.flatRows.contains { $0.title == "Switch to Renamed" && $0.subtitle == "Workspace on Mini" } }
  }

  /// The palette dispatches its rows through the app's dispatcher, which asks for availability first.
  func testAPaletteRowSwitchesToAnOfflineMacsWorkspaceButCannotRenameIt() async throws {
    let transport = SessionPersistenceTransport(
      replies: [.layout("mini", ServerSessionSnapshot(rows: try twoWorkspaceRows()))])
    let (local, mini, _) = try await localControlFixture(remoteTransport: transport)
    let servers = local.remoteServers
    let savedID = try XCTUnwrap(servers.snapshot?.servers.first?.id)
    servers.activateLocal()
    servers.apply(
      try listing(savedID, owner: transport.identity, connected: false),
      identity: ServerIdentity(serverID: "local", epoch: "local-process"))
    let row: [String: ActionPayload] = [
      "workspace_id": .string("project"), "server": .string(mini.serverID),
    ]

    let renamed = local.actionDispatcher.dispatch(
      ActionRequest(id: "workspace.open_rename_modal", payload: row),
      context: local.currentActionContext())
    let selected = local.actionDispatcher.dispatch(
      ActionRequest(id: "workspace.select", payload: row), context: local.currentActionContext())

    guard case .unavailable = renamed else { return XCTFail("Offline rename returned \(renamed)") }
    assertSuccess(selected)
    XCTAssertTrue(servers.activeGraph === mini)
  }

  private func machineRow(
    _ id: UUID, _ installationID: String, _ name: String, epoch: String? = nil
  ) -> [String: Any] {
    var row: [String: Any] = [
      "id": id.uuidString, "profileID": id.uuidString, "installationID": installationID,
      "displayName": name, "status": epoch == nil ? "offline" : "connected",
    ]
    if let epoch { row["endpoint"] = ["socketPath": "/fixture/first.sock", "epoch": epoch] }
    return row
  }
}
