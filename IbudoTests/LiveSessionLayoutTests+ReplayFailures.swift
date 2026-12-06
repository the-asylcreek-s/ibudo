import AppKit
import IbudoCore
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
    try await eventually { fixture.sources.count == 1 }

    reportA(.offline)
    XCTAssertEqual(runtime.workspaceSections.first?.status, .connected)
    XCTAssertTrue(graph.servicesAvailable)
    reportB(.offline)
    XCTAssertEqual(runtime.workspaceSections.first?.status, .connected)
    XCTAssertTrue(graph.servicesAvailable)

    let edited = try renamedLayout(fixture.rows, "Host edit")
    fixture.sendSnapshot(edited.storageRows, sequence: 1, revision: "peer")
    reportA(nil)
    reportB(nil)
    try await eventually {
      runtime.connectedGraph(for: serverID)?.workspaceStore.workspaces.last?.name == "Host edit"
    }
    XCTAssertTrue(runtime.connectedGraph(for: serverID) === graph)
    XCTAssertEqual(graph.sessionWriter.revision, "peer")
    let replaces = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertTrue(replaces.isEmpty)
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

  func testForwardedObserverReloadRetriesAfterTransportFailure() async throws {
    let fixture = try await Fixture(forwarded: true)
    defer { try? fixture.retireRemoteGraph() }
    let runtime = try XCTUnwrap(fixture.remote)
    let serverID = fixture.transport.identity.serverID
    try await eventually { fixture.sources.count == 1 }

    // The forward is still down when the observer's reload runs; the endpoint never changes.
    await fixture.transport.failNextSessionBegin(for: "read", with: .timeout)
    let afterDrop = try renamedLayout(fixture.rows, "While disconnected")
    await fixture.transport.enqueueReply(.layout("reconnected", afterDrop, resetCounter: 0))
    fixture.sources.continuations[0].finish(throwing: ServerServiceError.disconnected)

    try await eventually {
      runtime.connectedGraph(for: serverID)?.workspaceStore.workspaces.last?.name == "While disconnected"
    }
  }
}
