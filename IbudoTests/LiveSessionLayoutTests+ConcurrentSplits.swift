import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import XCTest

extension LiveSessionLayoutTests {
  func testConcurrentSplitsReuseThePaneIDAndAllocateDifferentSlots() async throws {
    let peer = try await Fixture(forwarded: true)
    let peerGraph = try XCTUnwrap(peer.remote?.graph(for: peer.transport.identity.serverID))
    _ = try XCTUnwrap(peerGraph.selectedSurface())
    await peer.transport.enqueueReply(.mutation("peer"))
    let target: [String: ActionPayload] = ["workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-a")]
    peer.dispatch(ActionRequest(id: "pane.split_down", payload: target))
    let peerLayout = try XCTUnwrap(peer.store.selectedTabStore.selectedTab)
    let peerPane = try XCTUnwrap(peerLayout.focusState.selectedPaneContentID)
    let peerSlot = try XCTUnwrap(peerLayout.layoutState.slotRecords.first { $0.contentIDs.contains(peerPane) }?.id)
    try await peer.stop()
    let peerWrites = await peer.transport.submissions
    let peerSnapshot = try XCTUnwrap(peerWrites.last?.snapshot)

    let fixture = try await Fixture(forwarded: true)
    let graph = try XCTUnwrap(fixture.remote?.graph(for: fixture.transport.identity.serverID))
    _ = try XCTUnwrap(graph.selectedSurface())
    var refusal: String?
    fixture.coordinator.onLayoutRetryRefused = { refusal = $0 }
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout("peer", peerSnapshot, resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("saved"))
    fixture.dispatch(ActionRequest(id: "pane.split_right", payload: target))
    let optimistic = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab)
    let ownPane = try XCTUnwrap(optimistic.focusState.selectedPaneContentID)
    XCTAssertNotEqual(ownPane, peerPane)
    XCTAssertEqual(optimistic.layoutState.slotRecords.first { $0.contentIDs.contains(ownPane) }?.id, peerSlot)

    try await eventually { fixture.writer.revision == "saved" || refusal != nil }
    XCTAssertNil(refusal)
    let slots = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab).layoutState.slotRecords
    XCTAssertEqual(slots.first { $0.contentIDs.contains(peerPane) }?.id, peerSlot)
    let ownSlot = slots.first { $0.contentIDs.contains(ownPane) }?.id
    XCTAssertNotNil(ownSlot)
    XCTAssertNotEqual(ownSlot, peerSlot)
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.compactMap(\.revision), ["initial", "peer"])
    try await fixture.stop()
  }
}
