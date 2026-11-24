import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

extension LiveSessionLayoutTests {
  func testRefusedSplitDoesNotReplayQueuedDragIntoPeerSlot() async throws {
    let peer = try await Fixture(forwarded: true)
    let peerGraph = try XCTUnwrap(peer.remote?.graph(for: peer.transport.identity.serverID))
    _ = try XCTUnwrap(peerGraph.selectedSurface())
    await peer.transport.enqueueReply(.mutation("peer"))
    let target: [String: ActionPayload] = ["workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-a")]
    peer.dispatch(ActionRequest(id: "pane.split_down", payload: target))
    let peerTab = try XCTUnwrap(peer.store.selectedTabStore.selectedTab)
    let peerPane = try XCTUnwrap(peerTab.focusState.selectedPaneContentID)
    let peerSlot = try XCTUnwrap(peerTab.layoutState.slotRecords.first { $0.contentIDs.contains(peerPane) }?.id)
    try await peer.stop()
    let peerWrites = await peer.transport.submissions
    let peerSnapshot = try XCTUnwrap(peerWrites.last?.snapshot)

    let fixture = try await Fixture(forwarded: true)
    let graph = try XCTUnwrap(fixture.remote?.graph(for: fixture.transport.identity.serverID))
    _ = try XCTUnwrap(graph.selectedSurface())
    var refusals: [String] = []
    fixture.coordinator.onLayoutRetryRefused = { refusals.append($0) }
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout("peer", peerSnapshot, resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("unexpected-drag"))
    await fixture.transport.pauseNextReadPage()

    fixture.dispatch(ActionRequest(id: "pane.split_right", payload: target))
    let localTab = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab)
    let localPane = try XCTUnwrap(localTab.focusState.selectedPaneContentID)
    let localSlot = try XCTUnwrap(localTab.layoutState.slotRecords.first { $0.contentIDs.contains(localPane) }?.id)
    XCTAssertNotEqual(localPane, peerPane)
    XCTAssertEqual(localSlot, peerSlot)
    try await eventually { await fixture.transport.readPagePaused }
    fixture.dispatch(ActionRequest(id: "pane.move_to_slot", payload: [
      "workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-b"),
      "target_slot_id": .string(localSlot.rawValue),
    ]))
    await fixture.transport.resumeReadPage()
    try await eventually { !refusals.isEmpty }
    try await fixture.stop()

    XCTAssertEqual(refusals, Array(repeating: "The layout changed. Try creating the pane again.", count: 2))
    let slots = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab).layoutState.slotRecords
    XCTAssertEqual(slots.first { $0.id == peerSlot }?.contentIDs, [peerPane])
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.compactMap(\.revision), ["initial"])
  }

  func testReplayedTabCreationKeepsSelectionWhenAnotherPaneWasOpenedInIt() async throws {
    let fixture = try await Fixture(forwarded: true)
    let graph = try XCTUnwrap(fixture.remote?.graph(for: fixture.transport.identity.serverID))
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout(
      "peer", try renamedLayout(fixture.rows, "Peer rename"), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("saved"))
    await fixture.transport.pauseNextReadPage()

    fixture.dispatch(ActionRequest(id: "workspace_tab.create"))
    let tab = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab)
    try await eventually { await fixture.transport.readPagePaused }
    fixture.dispatch(ActionRequest(id: "terminal.new_pane"))
    let pane = try XCTUnwrap(graph.actionContext().keyboardOwnerPane?.id)
    XCTAssertNotEqual(pane, tab.focusState.selectedPaneContentID)
    await fixture.transport.resumeReadPage()
    try await eventually { fixture.writer.revision == "saved" }

    XCTAssertEqual(fixture.store.selectedTabStore.selectedTabID, tab.id)
    XCTAssertEqual(graph.actionContext().keyboardOwnerPane?.id, pane)
    try await fixture.stop()
  }

  func testFailedReplayAfterMutationRollsBackTheSettle() async throws {
    let fixture = try await Fixture(forwarded: true)
    let graph = try XCTUnwrap(fixture.remote?.graph(for: fixture.transport.identity.serverID))
    var refusals: [String] = []
    fixture.coordinator.onLayoutRetryRefused = { refusals.append($0) }
    var terminated: [String] = []
    fixture.writer.terminateUncommittedTerminal = { terminated.append($0) }
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout(
      "peer", try renamedLayout(fixture.rows, "Peer rename"), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("unexpected-save"))
    await fixture.transport.pauseNextReadPage()

    let request = ActionRequest(id: "terminal.new_pane")
    let dispatcher = ActionDispatcher(registry: graph.actionRegistry)
    let result = fixture.coordinator.dispatchLayoutAction(request, context: graph.actionContext()) {
      request, context in
      let result = dispatcher.dispatch(request, context: context)
      if case .succeeded = result, SessionPersistenceCoordinator.replayID("new_pane_id") != nil {
        return .unavailable(.init(reason: "Focus refused.", diagnosticCode: "test_focus_refused"))
      }
      return result
    }
    XCTAssertEqual(result, .succeeded(.init(actionID: request.id)))
    let pane = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab?.focusState.selectedPaneContentID)
    try await eventually { await fixture.transport.readPagePaused }
    fixture.dispatchRename("Queued rename")
    await fixture.transport.resumeReadPage()
    try await eventually { !refusals.isEmpty }
    try await fixture.stop()

    XCTAssertEqual(refusals, ["Focus refused.", "Focus refused."])
    XCTAssertNil(fixture.store.workspace(containingPaneContentID: pane))
    XCTAssertEqual(terminated, [pane.rawValue])
    XCTAssertEqual(fixture.store.workspaces.last?.name, "Peer rename")
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.compactMap(\.revision), ["initial"])
  }
}
