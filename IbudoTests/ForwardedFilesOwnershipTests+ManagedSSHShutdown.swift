import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

/// IBD-499: a turned-off server must not keep being polled by its managed SSH observation.
extension ForwardedFilesOwnershipTests {
  func testTurningOffAnUnreachableServerStopsManagedSSHObservationStartedWhileHidden() async throws {
    try await assertTurnOffStopsManagedSSHObservation(displayedWhenObserving: false)
  }

  func testTurningOffAnUnreachableServerStopsManagedSSHObservationOfADisplayedGraph() async throws {
    try await assertTurnOffStopsManagedSSHObservation(displayedWhenObserving: true)
  }

  func testSSHPanePublishedWhileHiddenIsObservedOnceTheGraphIsDisplayed() async throws {
    ManagedSSHConnectionRuntime.retryDelayForTesting = .milliseconds(5)
    defer { ManagedSSHConnectionRuntime.retryDelayForTesting = nil }
    let (owner, _, _) = try nestedToolOwner()
    let (_, graph) = try await makeRuntime(
      owner: owner, methods: CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods)
    let tabStore = graph.workspaceStore.selectedTabStore
    let pane = try XCTUnwrap(tabStore.tabs.flatMap(\.paneContents).first { $0.kind == .sshTerminal })
    func listings() async -> Int { await owner.requests.filter { $0 == "ssh.connections.list" }.count }

    graph.isDisplayed = false
    graph.terminalBootstrap.prepareSyncedPane(pane, in: tabStore.selectedTabID)
    try await Task.sleep(for: .milliseconds(50))
    let hidden = await listings()
    try await Task.sleep(for: .milliseconds(50))
    let stillHidden = await listings()
    XCTAssertEqual(stillHidden, hidden, "a hidden graph observed its SSH panes")

    graph.isDisplayed = true
    for _ in 0..<200 {
      if await listings() > hidden { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    let shown = await listings()
    XCTAssertGreaterThan(shown, hidden, "the SSH pane refused while hidden was never observed")
  }

  private func assertTurnOffStopsManagedSSHObservation(displayedWhenObserving: Bool) async throws {
    ManagedSSHConnectionRuntime.retryDelayForTesting = .milliseconds(5)
    defer { ManagedSSHConnectionRuntime.retryDelayForTesting = nil }
    let (owner, _, _) = try nestedToolOwner()
    let (local, graph) = try await makeRuntime(
      owner: owner, methods: CommandRoutingLaunchBootstrap.forwardedManagedSSHMethods)
    let servers = try XCTUnwrap(local.remoteServers)
    let row = try XCTUnwrap(servers.snapshot?.servers.first)
    let tabStore = graph.workspaceStore.selectedTabStore
    let tabID = tabStore.selectedTabID
    let pane = try XCTUnwrap(tabStore.tabs.flatMap(\.paneContents).first { $0.kind == .sshTerminal })

    // The viewer switches to another machine; the server then publishes an SSH pane while it is
    // hidden, which the session stream hands to `prepareSyncedPane`.
    graph.isDisplayed = displayedWhenObserving
    graph.terminalBootstrap.prepareSyncedPane(pane, in: tabID)
    await owner.setUnreachable()
    func infoCalls() async -> Int { await owner.requests.filter { $0 == "server.info" }.count }
    if displayedWhenObserving {
      let afterUnreachable = await infoCalls()
      for _ in 0..<200 {
        if await infoCalls() >= afterUnreachable + 3 { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      let polling = await infoCalls()
      XCTAssertGreaterThanOrEqual(polling, afterUnreachable + 3, "the observation never retried")
    }

    servers.apply(try Self.disabledListing(row, owner: owner), identity: .init(serverID: "viewer", epoch: "viewer-run"))
    XCTAssertNil(servers.graph(for: owner.identity.serverID))
    try await Task.sleep(for: .milliseconds(50))  // lets an in-flight attempt finish
    let settled = await infoCalls()
    try await Task.sleep(for: .milliseconds(100))
    let later = await infoCalls()
    XCTAssertEqual(later, settled, "server.info kept going after the server was turned off")
  }

  private static func disabledListing(
    _ row: RemoteServerRow, owner: FilesOwnerFixture
  ) throws -> RemoteServersSnapshot {
    try JSONDecoder().decode(
      RemoteServersSnapshot.self,
      from: JSONSerialization.data(withJSONObject: [
        "local": ["hostname": "viewer", "protocolVersion": 3],
        "servers": [
          [
            "id": row.id.uuidString, "profileID": UUID().uuidString, "displayName": "Owner",
            "installationID": owner.identity.serverID, "disabled": true, "status": "off",
          ]
        ],
      ]))
  }
}
