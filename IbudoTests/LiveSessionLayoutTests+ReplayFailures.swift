import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

extension LiveSessionLayoutTests {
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
