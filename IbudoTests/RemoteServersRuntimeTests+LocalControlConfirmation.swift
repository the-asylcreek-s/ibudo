import Foundation
@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

extension RemoteServersRuntimeTests {
  func testLocalControlDeleteConfirmationIsBoundToServerOwner() async throws {
    let (local, remote, endpoint) = try await localControlFixture()
    let identity = local.localControlRuntimeIdentity
    let challenge = try await runProjectDeletion(endpoint: endpoint, identity: identity)
    XCTAssertTrue(challenge.ok)
    XCTAssertEqual(challenge.data?["status"], .string("confirmation_required"))
    guard case .string(let token) = challenge.data?["confirmation_token"] else {
      return XCTFail("Missing confirmation token")
    }

    local.remoteServers.activateLocal()
    let response = try await runProjectDeletion(
      endpoint: endpoint, identity: identity, token: token)
    XCTAssertEqual(response.error?.code, .invalidConfirmation)
    XCTAssertEqual(response.error?.diagnosticCode, "confirmation_token_mismatch")
    XCTAssertEqual(local.workspaceStore.workspaces.map(\.id), ["base", "project"])
    XCTAssertEqual(remote.workspaceStore.workspaces.map(\.id), ["base", "project"])
  }

  func testLocalControlDeleteConfirmationIsRefusedAfterRemoteGraphReload() async throws {
    let rows = ServerSessionSnapshot(rows: try twoWorkspaceRows())
    let transport = SessionPersistenceTransport(replies: [
      .layout("initial", rows), .layout("reloaded", rows), .mutation("deleted"),
    ])
    let (local, originalGraph, endpoint) = try await localControlFixture(remoteTransport: transport)
    let identity = local.localControlRuntimeIdentity
    let generation = identity.contextGeneration
    let challenge = try await runProjectDeletion(endpoint: endpoint, identity: identity)
    XCTAssertEqual(challenge.data?["status"], .string("confirmation_required"))
    guard case .string(let token) = challenge.data?["confirmation_token"] else {
      return XCTFail("Missing confirmation token")
    }

    let servers = local.remoteServers
    let savedID = try XCTUnwrap(servers.snapshot?.servers.first?.id)
    let viewer = ServerIdentity(serverID: "local", epoch: "local-process")
    servers.apply(
      try listing(savedID, owner: transport.identity, connected: false), identity: viewer)
    servers.apply(try listing(savedID, owner: transport.identity), identity: viewer)
    try await waitUntil { servers.connectedGraph(for: originalGraph.serverID) != nil }
    let reloadedGraph = try XCTUnwrap(servers.connectedGraph(for: originalGraph.serverID))
    XCTAssertNotEqual(reloadedGraph.id, originalGraph.id)
    XCTAssertEqual(identity.contextGeneration, generation)

    let response = try await runProjectDeletion(
      endpoint: endpoint, identity: identity, token: token)
    XCTAssertEqual(response.error?.code, .invalidConfirmation)
    XCTAssertEqual(response.error?.diagnosticCode, "confirmation_token_mismatch")
    XCTAssertEqual(reloadedGraph.workspaceStore.workspaces.map(\.id), ["base", "project"])
  }

  func testLocalControlDeleteConfirmationSucceedsOnTheSameRemoteGraph() async throws {
    let rows = ServerSessionSnapshot(rows: try twoWorkspaceRows())
    let transport = SessionPersistenceTransport(replies: [
      .layout("initial", rows), .mutation("deleted"),
    ])
    let (local, graph, endpoint) = try await localControlFixture(remoteTransport: transport)
    let identity = local.localControlRuntimeIdentity
    let challenge = try await runProjectDeletion(endpoint: endpoint, identity: identity)
    XCTAssertEqual(challenge.data?["status"], .string("confirmation_required"))
    guard case .string(let token) = challenge.data?["confirmation_token"] else {
      return XCTFail("Missing confirmation token")
    }

    let response = try await runProjectDeletion(
      endpoint: endpoint, identity: identity, token: token)
    XCTAssertTrue(response.ok, String(describing: response.error))
    try await waitUntil { graph.workspaceStore.workspaces.count == 1 }
    XCTAssertEqual(graph.workspaceStore.workspaces.map(\.id), ["base"])
    XCTAssertEqual(local.workspaceStore.workspaces.map(\.id), ["base", "project"])
    try await graph.sessionWriter.finishSaving()
  }

  private func runProjectDeletion(
    endpoint: LocalControlEndpoint, identity: LocalControlRuntimeIdentity, token: String? = nil
  ) async throws -> LocalControlResponse {
    let address: [String: Any] = [
      "workspace": "workspace:project", "workspace_tab": "tab:tab-b",
      "app_boot_id": identity.appBootID, "context_generation": identity.contextGeneration,
    ]
    var intent = ["kind": "action.run", "action_id": "workspace.delete"]
    intent["confirmation_token"] = token
    let request = LocalControlEndpointTests.request(address: address, intent: intent)
    let data = try JSONSerialization.data(withJSONObject: request)
    return try await JSONDecoder.localControl.decode(
      LocalControlResponse.self, from: endpoint.handleAsync(data))
  }
}
