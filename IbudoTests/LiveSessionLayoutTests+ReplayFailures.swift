import AppKit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoTerminalRuntime

extension LiveSessionLayoutTests {
  func testForwardedLayoutStaysConnectedThroughPaneOutage() async throws {
    let (fixture, adapter) = try await forwardedTerminalFixture()
    defer { try? fixture.retireRemoteGraph() }
    let runtime = try XCTUnwrap(fixture.remote)
    let serverID = fixture.transport.identity.serverID
    let graph = try XCTUnwrap(runtime.connectedGraph(for: serverID))
    let reportA = try XCTUnwrap(adapter.handles["pane-a"]?.localServerSession?.onForwardedStatus)
    let reportB = try XCTUnwrap(adapter.handles["pane-b"]?.localServerSession?.onForwardedStatus)
    try await fixture.waitForWaits([1])

    reportA(.offline)
    XCTAssertEqual(runtime.workspaceSections.first?.status, .connected)
    XCTAssertTrue(graph.servicesAvailable)
    reportB(.offline)
    XCTAssertEqual(runtime.workspaceSections.first?.status, .connected)
    XCTAssertTrue(graph.servicesAvailable)

    try await fixture.publish("Host edit", revision: "peer")
    reportA(nil)
    reportB(nil)
    try await eventually {
      runtime.connectedGraph(for: serverID)?.workspaceStore.workspaces.last?.name == "Host edit"
    }
    XCTAssertTrue(runtime.connectedGraph(for: serverID) === graph)
    try await fixture.waitForWaits([1, 2])

    await fixture.transport.enqueueReply(.mutation("saved"))
    fixture.dispatchRename("Edit after pane outage")
    try await eventually { fixture.writer.revision == "saved" }
    let submissions = await fixture.transport.submissions
    XCTAssertEqual(submissions.filter { $0.method == "replace" }.map(\.revision), ["peer"])
  }

  func testForwardedLayoutSavesQueuedEditWhenPaneGoesOffline() async throws {
    let (fixture, adapter) = try await forwardedTerminalFixture()
    defer { try? fixture.retireRemoteGraph() }
    let reportStatus = try XCTUnwrap(adapter.handles["pane-a"]?.localServerSession?.onForwardedStatus)
    try await fixture.waitForWaits([1])
    await fixture.transport.enqueueReply(.mutation("saved"))

    // Deliver the status on the same actor turn, before the queued write can drain.
    fixture.dispatchRename("Queued rename")
    XCTAssertEqual(fixture.queuedTitle, "Queued rename")
    reportStatus(.offline)

    try await fixture.writer.finishSaving()
    XCTAssertEqual(fixture.writer.revision, "saved")
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.map(\.revision), ["initial"])
    let committed = try XCTUnwrap(writes.first?.snapshot)
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
      from: committed.storageRows, restoreOnStartup: .lastSession)
    XCTAssertEqual(SessionViewStateRows.paneTitles(in: committed.storageRows)["pane-c"], "Queued rename")
  }

  private func forwardedTerminalFixture() async throws -> (Fixture, GhosttyTerminalRuntimeAdapter) {
    var adapter: GhosttyTerminalRuntimeAdapter?
    let fixture = try await Fixture(forwarded: true, forwardedAdapter: { connection in
      let next = GhosttyTerminalRuntimeAdapter(
        serverConnection: connection, makeServerStatusView: { _, _, _ in NSView() })
      adapter = next
      return next
    })
    return (fixture, try XCTUnwrap(adapter))
  }

  func testForwardedWriteFailureReloadsLayoutOnSameEndpoint() async throws {
    for error: ServerServiceError in [.timeout, .disconnected] {
      let fixture = try await Fixture(forwarded: true)
      defer { try? fixture.retireRemoteGraph() }
      let runtime = try XCTUnwrap(fixture.remote)
      let serverID = fixture.transport.identity.serverID
      try await fixture.waitForWaits([1])

      await fixture.transport.failNextSessionBegin(for: "replace", with: error)
      await fixture.transport.failNextSessionBegin(for: "read", with: .timeout)
      let peer = try renamedLayout(fixture.rows, "Host edit")
      // The host has newer rows, but the forwarded endpoint never changes or wakes the observer.
      await fixture.transport.enqueueReply(.layout("peer", peer, resetCounter: 0))
      fixture.dispatchRename("Unsaved viewer edit")
      XCTAssertEqual(fixture.queuedTitle, "Unsaved viewer edit")

      try await eventually {
        runtime.connectedGraph(for: serverID)?.workspaceStore.workspaces.last?.name == "Host edit"
      }
      let graph = try XCTUnwrap(runtime.connectedGraph(for: serverID))
      XCTAssertFalse(graph.sessionWriter === fixture.writer)
      try await fixture.waitForWaits([1, 1])

      await fixture.transport.enqueueReply(.mutation("saved"))
      fixture.dispatchRename("Edit after recovery")
      try await eventually { graph.sessionWriter.revision == "saved" }
      let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
      XCTAssertEqual(writes.map(\.revision), ["peer"])
    }
  }

  func testForwardedObserverReloadRetriesAfterTransportFailure() async throws {
    let fixture = try await Fixture(forwarded: true)
    defer { try? fixture.retireRemoteGraph() }
    let runtime = try XCTUnwrap(fixture.remote)
    let serverID = fixture.transport.identity.serverID
    try await fixture.waitForWaits([1])

    // The forward is still down when the observer's reload runs; the endpoint never changes.
    await fixture.transport.failNextSessionBegin(for: "read", with: .timeout)
    let afterDrop = try renamedLayout(fixture.rows, "While disconnected")
    await fixture.transport.dropConnection(with: .layout("reconnected", afterDrop, resetCounter: 0))

    try await eventually {
      runtime.connectedGraph(for: serverID)?.workspaceStore.workspaces.last?.name == "While disconnected"
    }
  }

  func testPaneTitleClearRetriesAgainstPeerLayout() async throws {
    for forwarded in [false, true] {
      let fixture = try await Fixture(forwarded: forwarded)
      let paneID = PaneContentID("pane-a")
      let target: [String: ActionPayload] = [
        "workspace_tab_id": .string("tab-a"), "pane_id": .string(paneID.rawValue),
      ]
      var rename = target
      rename["title"] = .string("Saved title")
      await fixture.transport.enqueueReply(.mutation("named"))
      fixture.dispatch(ActionRequest(id: "pane.rename", payload: rename))
      try await eventually { fixture.writer.revision == "named" }

      let peer = try fixture.peerStore()
      _ = peer.selectedTabStore.renamePaneContent(paneID, in: "tab-a", title: "Peer title")
      await fixture.transport.enqueueReply(.conflict)
      await fixture.transport.enqueueReply(.layout("peer", try fixture.peerSnapshot(peer), resetCounter: 0))
      await fixture.transport.enqueueReply(.mutation("cleared"))
      fixture.dispatch(ActionRequest(id: "pane.clear_title", payload: target))
      try await eventually { fixture.writer.revision == "cleared" }

      let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
      XCTAssertEqual(writes.compactMap(\.revision), ["initial", "named", "peer"])
      let committed = try XCTUnwrap(writes.last?.snapshot)
      XCTAssertNil(SessionViewStateRows.paneTitles(in: committed.storageRows)[paneID])
      try await fixture.stop()
    }
  }
}
