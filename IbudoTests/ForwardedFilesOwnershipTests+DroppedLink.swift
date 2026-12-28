import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell
@testable import IbudoServices

/// An action still running on another Mac when its link drops, or when the user goes back to this Mac.
extension ForwardedFilesOwnershipTests {
  private enum Leaving: CaseIterable { case linkDrops, userSwitches }

  private func leave(
    _ leaving: Leaving, _ viewer: IbudoRuntime, _ owner: FilesOwnerFixture
  ) throws {
    guard leaving == .linkDrops else { return viewer.remoteServers.activateLocal() }
    let row = try XCTUnwrap(viewer.remoteServers.snapshot?.servers.first)
    viewer.remoteServers.apply(
      try makeListing(owner, id: row.id, status: "offline"),
      identity: .init(serverID: "viewer", epoch: "viewer-run"))
  }

  func testAPaletteActionIsSettledWhenItsServerIsLeftWhileItRuns() async throws {
    for leaving in Leaving.allCases {
      for refusal in ["storage_unavailable", nil] {
        let label = "\(leaving), \(refusal ?? "succeeds")"
        let owner = FilesOwnerFixture(replies: [
          .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))
        ])
        let (viewer, graph) = try await makeRuntime(owner: owner)
        _ = try XCTUnwrap(graph.selectedSurface())
        let server = try XCTUnwrap(paneServer)
        server.refusal = refusal
        server.holdsReplies = true
        let palette = await openForwardedPalette(viewer, query: "Split Right")
        let refusals = PaletteRefusals(palette)
        XCTAssertEqual(palette.selectedRow?.actionID, "pane.split_right")

        palette.runSelected()
        try await waitForFiles { !server.received.isEmpty }
        try leave(leaving, viewer, owner)
        server.releaseReplies()
        await palette.waitForPendingDispatchForTesting()

        XCTAssertEqual(refusals.messages.count, refusal == nil ? 0 : 1, label)
        XCTAssertFalse(palette.isOpen, label)
        if refusal == nil {
          try await waitForFiles {
            (try? viewer.commandUsageStore.usageEntry(actionID: "pane.split_right"))?.useCount == 1
          }
        }
      }
    }
  }

  func testACloseThatFailsIsToldWhenTheLinkDropsButNotAfterASwitch() async throws {
    for leaving in Leaving.allCases {
      let owner = FilesOwnerFixture(replies: [
        .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows(secondPane: true)))
      ])
      let finished = expectation(description: "\(leaving)")
      let (viewer, graph) = try await makeRuntime(
        owner: owner, postDispatchObserver: { _, _ in finished.fulfill() })
      let channel = RecordingCommandChannel.install(on: graph.sessionWriter)
      channel.refusal = "storage_unavailable"
      var told: [String] = []
      XCTAssertNotNil(dispatchCloseActionIfAsync(
        ActionRequest(id: "pane.close"), context: graph.actionContext(), runtime: viewer,
        source: "pane_surface", tracing: ActionDispatchTraceContext(), refresh: {},
        showFailure: { told.append($0) }))
      try leave(leaving, viewer, owner)
      await fulfillment(of: [finished], timeout: 2)
      XCTAssertEqual(told.count, leaving == .linkDrops ? 1 : 0, "\(leaving)")
    }
  }

  func testAnNvimOpenThatFailsIsToldWhenTheLinkDropsButNotAfterASwitch() async throws {
    for leaving in Leaving.allCases {
      let owner = FilesOwnerFixture(replies: [
        .layout("remote", ServerSessionSnapshot(rows: try Self.workspaceRows()))
      ])
      let (viewer, graph) = try await makeRuntime(owner: owner)
      var told: [String] = []
      XCTAssertNotNil(dispatchFilesPanelNvimOpenIfAsync(
        ActionRequest(id: RemoteToolActions.openNvim), context: graph.actionContext(),
        runtime: viewer, tracing: ActionDispatchTraceContext(), showFailure: { told.append($0) }))
      try leave(leaving, viewer, owner)
      if leaving == .linkDrops { try await waitForFiles { !told.isEmpty } }
      try await Task.sleep(for: .milliseconds(50))
      XCTAssertEqual(told.count, leaving == .linkDrops ? 1 : 0, "\(leaving)")
    }
  }
}
