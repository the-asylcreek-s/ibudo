import Foundation
@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

extension RemoteServersRuntimeTests {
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
    try await waitUntil { !palette.flatRows.contains { $0.title == "Switch to Project" && $0.subtitle == "Workspace on Mini" } }
    XCTAssertTrue(palette.flatRows.contains { $0.title == "Switch to Project" && $0.subtitle == "Workspace on This Mac" })

    await transport.enqueueReply(.layout("reconnected", rows))
    servers.apply(try listing(savedID, owner: transport.identity), identity: viewer)
    try await waitUntil { palette.flatRows.contains { $0.title == "Switch to Project" && $0.subtitle == "Workspace on Mini" } }
    XCTAssertFalse(servers.connectedGraph(for: mini.serverID) === mini)

    await transport.enqueueReply(.mutation("renamed"))
    palette.updateQuery("Renamed")
    let renamed = servers.dispatchSwitcherAction(
      .rename(ServerResourceReference(serverID: mini.serverID, resourceID: "project"),
        name: "Renamed", graphID: servers.connectedGraph(for: mini.serverID)?.id), confirmation: .none)
    guard case .succeeded = renamed else { return XCTFail("Remote rename failed: \(renamed)") }
    try await waitUntil { palette.flatRows.contains { $0.title == "Switch to Renamed" && $0.subtitle == "Workspace on Mini" } }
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
