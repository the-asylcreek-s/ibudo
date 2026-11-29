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
    XCTAssertEqual(fixture.store.workspaces.last?.name, "Queued rename")
    reportStatus(.offline)

    try await fixture.writer.finishSaving()
    XCTAssertEqual(fixture.writer.revision, "saved")
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.map(\.revision), ["initial"])
    let committed = try XCTUnwrap(writes.first?.snapshot)
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
      from: committed.storageRows, restoreOnStartup: .lastSession)
    XCTAssertEqual(plan.workspaces.last?.name, "Queued rename")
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
      XCTAssertEqual(fixture.store.workspaces.last?.name, "Unsaved viewer edit")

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

  func testReplayedTabCreationKeepsQueuedTitle() async throws {
    let fixture = try await Fixture(forwarded: true)
    try await pauseTitleConflict(in: fixture)

    fixture.dispatch(ActionRequest(id: "workspace_tab.create"))
    let tabID = fixture.store.selectedTabStore.selectedTabID
    try await eventually { await fixture.transport.readPagePaused }
    fixture.dispatch(ActionRequest(id: "workspace_tab.rename", payload: [
      "workspace_tab_id": .string(tabID.rawValue), "title": .string("Manual tab title"),
    ]))

    let committed = try await commitTitleConflict(in: fixture)
    XCTAssertEqual(SessionViewStateRows.workspaceTabTitles(in: committed.storageRows)[tabID], "Manual tab title")
  }

  func testReplayedPaneCreationKeepsQueuedTitle() async throws {
    let fixture = try await Fixture(forwarded: true)
    try await pauseTitleConflict(in: fixture)

    fixture.dispatch(ActionRequest(id: "terminal.new_pane"))
    let paneID = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertNotEqual(paneID, "pane-a")
    try await eventually { await fixture.transport.readPagePaused }
    fixture.dispatch(ActionRequest(id: "pane.rename", payload: ["title": .string("Manual pane title")]))

    let committed = try await commitTitleConflict(in: fixture)
    XCTAssertEqual(SessionViewStateRows.paneTitles(in: committed.storageRows)[paneID], "Manual pane title")
  }

  private func pauseTitleConflict(in fixture: Fixture) async throws {
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout(
      "peer", try renamedLayout(fixture.rows, "Peer rename"), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("saved"))
    await fixture.transport.pauseNextReadPage()
  }

  private func commitTitleConflict(in fixture: Fixture) async throws -> ServerSessionSnapshot {
    await fixture.transport.resumeReadPage()
    try await eventually { fixture.writer.revision == "saved" }
    try await fixture.writer.finishSaving()
    try fixture.retireRemoteGraph()
    XCTAssertEqual(fixture.writer.revision, "saved")
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    return try XCTUnwrap(writes.first { $0.revision == "peer" }?.snapshot)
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

  func testWorkspaceTabTitleClearRetriesAgainstPeerLayout() async throws {
    for forwarded in [false, true] {
      let fixture = try await Fixture(forwarded: forwarded)
      let tabID = WorkspaceTabID("tab-a")
      let target: [String: ActionPayload] = ["workspace_tab_id": .string(tabID.rawValue)]
      var rename = target
      rename["title"] = .string("Saved title")
      await fixture.transport.enqueueReply(.mutation("named"))
      fixture.dispatch(ActionRequest(id: "workspace_tab.rename", payload: rename))
      try await eventually { fixture.writer.revision == "named" }
      XCTAssertEqual(fixture.coordinator.savedWorkspaceTabTitles[tabID], "Saved title")

      let peer = try fixture.peerStore()
      _ = peer.selectedTabStore.renameTab(tabID, title: "Peer title")
      await fixture.transport.enqueueReply(.conflict)
      await fixture.transport.enqueueReply(.layout("peer", try fixture.peerSnapshot(peer), resetCounter: 0))
      await fixture.transport.enqueueReply(.mutation("cleared"))
      fixture.dispatch(ActionRequest(id: "workspace_tab.clear_title", payload: target))
      try await eventually { fixture.writer.revision == "cleared" }

      let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
      XCTAssertEqual(writes.compactMap(\.revision), ["initial", "named", "peer"])
      let committed = try XCTUnwrap(writes.last?.snapshot)
      XCTAssertNil(SessionViewStateRows.workspaceTabTitles(in: committed.storageRows)[tabID])
      try await fixture.stop()
    }
  }

  func testRefusedTerminalCreationAndDragStillSaveQueuedRename() async throws {
    let fixture = try await Fixture(forwarded: true)
    let graph = try XCTUnwrap(fixture.remote?.graph(for: fixture.transport.identity.serverID))
    _ = try XCTUnwrap(graph.selectedSurface())
    let peer = try fixture.peerStore()
    XCTAssertEqual(peer.selectedTabStore.closeTab("tab-a"), .closed(selectedTabID: "tab-b"))

    var refusals: [String] = []
    fixture.coordinator.onLayoutRetryRefused = { refusals.append($0) }
    var terminated: [String] = []
    fixture.writer.terminateUncommittedTerminal = { terminated.append($0) }
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout("peer", try fixture.peerSnapshot(peer), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("saved"))
    await fixture.transport.pauseNextReadPage()

    fixture.dispatch(ActionRequest(id: "terminal.new_pane"))
    let tab = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab)
    let pane = try XCTUnwrap(tab.focusState.selectedPaneContentID)
    XCTAssertFalse(["pane-a", "pane-b"].contains(pane))
    let target = try XCTUnwrap(tab.layoutState.slotRecords.first { !$0.contentIDs.contains(pane) })
    try await eventually { await fixture.transport.readPagePaused }
    fixture.dispatch(ActionRequest(id: "pane.move_to_slot", payload: [
      "workspace_tab_id": .string(tab.id.rawValue), "pane_id": .string(pane.rawValue),
      "target_slot_id": .string(target.id.rawValue),
    ]))
    fixture.dispatchRename("Queued rename")
    await fixture.transport.resumeReadPage()
    try await eventually { !refusals.isEmpty }
    try await fixture.stop()

    XCTAssertEqual(refusals, [
      "The layout changed. Try creating the pane again.",
      "The layout changed. Try moving the pane again.",
    ])
    XCTAssertNil(fixture.store.workspace(containingTabID: tab.id))
    XCTAssertEqual(terminated, [pane.rawValue])
    XCTAssertEqual(fixture.store.workspaces.last?.name, "Queued rename")
    XCTAssertEqual(fixture.writer.revision, "saved")
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.compactMap(\.revision), ["initial", "peer"])
  }

  func testReplayedDragRequiresItsDestinationSlot() async throws {
    for slotWasRemoved in [false, true] {
      let fixture = try await Fixture(forwarded: true)
      let graph = try XCTUnwrap(fixture.remote?.graph(for: fixture.transport.identity.serverID))
      _ = try XCTUnwrap(graph.selectedSurface())
      let peer = try fixture.peerStore()
      _ = peer.renameWorkspace("feature", name: "Peer rename")
      if slotWasRemoved {
        _ = peer.selectedTabStore.closePaneContent("pane-b", in: "tab-a")
      }
      var refusals: [String] = []
      fixture.coordinator.onLayoutRetryRefused = { refusals.append($0) }
      await fixture.transport.enqueueReply(.conflict)
      await fixture.transport.enqueueReply(.layout("peer", try fixture.peerSnapshot(peer), resetCounter: 0))
      await fixture.transport.enqueueReply(.mutation("saved"))
      await fixture.transport.pauseNextReadPage()

      fixture.dispatch(ActionRequest(id: "pane.move_to_slot", payload: [
        "workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-a"),
        "target_slot_id": .string("stable-slot-b"),
      ]))
      try await eventually { await fixture.transport.readPagePaused }
      fixture.dispatchRename("Queued rename")
      await fixture.transport.resumeReadPage()
      try await eventually { !refusals.isEmpty || fixture.writer.revision == "saved" }
      try await fixture.stop()

      XCTAssertEqual(fixture.writer.revision, "saved")
      XCTAssertEqual(fixture.store.workspaces.last?.name, "Queued rename")
      let tab = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab)
      XCTAssertEqual(tab.id, "tab-a")
      let destination = tab.layoutState.slotRecords.first { $0.id == "stable-slot-b" }
      if slotWasRemoved {
        XCTAssertNil(destination)
        XCTAssertEqual(refusals, ["The layout changed. Try moving the pane again."])
      } else {
        XCTAssertEqual(Set(destination?.contentIDs ?? []), ["pane-a", "pane-b"])
        XCTAssertTrue(refusals.isEmpty)
      }
    }
  }

  func testReplayedDragRefusesWhenItsDestinationPaneWasReplaced() async throws {
    let fixture = try await Fixture(forwarded: true)
    let graph = try XCTUnwrap(fixture.remote?.graph(for: fixture.transport.identity.serverID))
    _ = try XCTUnwrap(graph.selectedSurface())
    let peer = try fixture.peerStore()
    let peerTabs = peer.selectedTabStore
    _ = peerTabs.selectPaneContent("pane-b", in: "tab-a")
    XCTAssertEqual(peerTabs.createLocalTerminalPane(in: "tab-a", paneID: "replacement"), .created("replacement"))
    _ = peerTabs.closePaneContent("pane-b", in: "tab-a")
    let peerTab = try XCTUnwrap(peerTabs.selectedTab)
    XCTAssertEqual(peerTab.layoutState.slotRecords.first { $0.id == "stable-slot-b" }?.contentIDs, ["replacement"])

    var refusals: [String] = []
    fixture.coordinator.onLayoutRetryRefused = { refusals.append($0) }
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout("peer", try fixture.peerSnapshot(peer), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("saved"))
    await fixture.transport.pauseNextReadPage()

    fixture.dispatch(ActionRequest(id: "pane.move_to_slot", payload: [
      "workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-a"),
      "target_slot_id": .string("stable-slot-b"),
    ]))
    try await eventually { await fixture.transport.readPagePaused }
    fixture.dispatchRename("Queued rename")
    await fixture.transport.resumeReadPage()
    try await eventually { fixture.writer.revision == "saved" || !refusals.isEmpty }
    try await fixture.stop()

    XCTAssertEqual(refusals, ["The layout changed. Try moving the pane again."])
    let tab = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab)
    XCTAssertEqual(tab.layoutState.slotRecords.first { $0.id == "stable-slot-a" }?.contentIDs, ["pane-a"])
    XCTAssertEqual(tab.layoutState.slotRecords.first { $0.id == "stable-slot-b" }?.contentIDs, ["replacement"])
    XCTAssertEqual(fixture.store.workspaces.last?.name, "Queued rename")
    XCTAssertEqual(fixture.writer.revision, "saved")
  }

  func testReplayedDragRefusesWhenItsSourcePaneWasClosedAndStillSavesQueuedRename() async throws {
    let fixture = try await Fixture(forwarded: true)
    let graph = try XCTUnwrap(fixture.remote?.graph(for: fixture.transport.identity.serverID))
    _ = try XCTUnwrap(graph.selectedSurface())
    let peer = try fixture.peerStore()
    _ = peer.selectedTabStore.closePaneContent("pane-a", in: "tab-a")

    var refusals: [String] = []
    fixture.coordinator.onLayoutRetryRefused = { refusals.append($0) }
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout("peer", try fixture.peerSnapshot(peer), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("saved"))
    await fixture.transport.pauseNextReadPage()

    fixture.dispatch(ActionRequest(id: "pane.move_to_slot", payload: [
      "workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-a"),
      "target_slot_id": .string("stable-slot-b"),
    ]))
    try await eventually { await fixture.transport.readPagePaused }
    fixture.dispatchRename("Queued rename")
    await fixture.transport.resumeReadPage()
    try await eventually { fixture.writer.revision == "saved" || !refusals.isEmpty }
    try await fixture.stop()

    XCTAssertEqual(refusals, ["The layout changed. Try moving the pane again."])
    XCTAssertEqual(fixture.store.workspaces.last?.name, "Queued rename")
    XCTAssertEqual(fixture.writer.revision, "saved")
  }

  func testReplayedDragFollowsItsDestinationPanesAndRefusesWhenTheySplitUp() async throws {
    let fixture = try await Fixture(forwarded: true)
    let store = try fixture.peerStore()
    let tabs = store.selectedTabStore
    _ = tabs.selectPaneContent("pane-b", in: "tab-a")
    XCTAssertEqual(tabs.createLocalTerminalPane(in: "tab-a", paneID: "pane-c"), .created("pane-c"))
    _ = tabs.selectPaneContent("pane-b", in: "tab-a")
    let request = ActionRequest(id: "pane.move_to_slot", payload: [
      "workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-a"),
      "target_slot_id": .string("stable-slot-b"),
    ])
    let panes = SessionLayoutActionReplay.destinationPanes(in: request, store: store)
    XCTAssertEqual(panes, ["pane-b", "pane-c"])
    let unchanged = try SessionLayoutActionReplay.resolvingDestination(
      in: request, through: panes, store: store)
    XCTAssertEqual(unchanged.payload["target_slot_id"], .string("stable-slot-b"))

    // A peer moves one destination pane out, so either slot could be the one the user meant.
    XCTAssertEqual(
      tabs.movePaneContent("pane-b", to: "stable-slot-a", in: "tab-a"),
      .moved(paneContentID: "pane-b", targetSlotID: "stable-slot-a"))
    XCTAssertThrowsError(
      try SessionLayoutActionReplay.resolvingDestination(in: request, through: panes, store: store))
    try await fixture.stop()
  }

  func testRenameRefusesDeletedWorkspaceAndStillSavesQueuedRename() async throws {
    var initial = try liveLayoutRows()
    let surviving = try SessionRestoreFixture.rows(
      workspaceRows: [SessionRestoreFixture.workspaceRow(
        id: "surviving", position: 3, name: "Surviving", selectedTabID: "tab-surviving")],
      tabs: [SessionRestoreFixture.tabPayload(id: "tab-surviving")],
      tabWorkspaceIDs: ["surviving"],
      panes: [SessionRestoreFixture.panePayload(id: "pane-surviving", tabID: "tab-surviving")],
      layouts: [SessionRestoreFixture.layoutPayload(
        tabID: "tab-surviving", paneIDs: ["pane-surviving"], slotIDs: ["slot-surviving"])])
    initial.workspaces += surviving.workspaces
    initial.workspaceTabs += surviving.workspaceTabs
    initial.paneTabs += surviving.paneTabs
    initial.layoutSnapshots += surviving.layoutSnapshots
    var peer = initial
    peer.workspaces.removeAll { $0.id == "feature" }
    peer.workspaceTabs.removeAll { $0.workspaceID == "feature" }
    peer.paneTabs.removeAll { $0.workspaceTabID == "tab-feature" }
    peer.layoutSnapshots.removeAll { $0.workspaceTabID == "tab-feature" }

    let fixture = try await Fixture(forwarded: true, initialRows: initial)
    var refusals: [String] = []
    fixture.coordinator.onLayoutRetryRefused = { refusals.append($0) }
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout("peer", .init(rows: peer), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("saved"))
    await fixture.transport.pauseNextReadPage()

    fixture.dispatchRename("Rename deleted workspace")
    try await eventually { await fixture.transport.readPagePaused }
    fixture.dispatch(ActionRequest(id: "workspace.rename", payload: [
      "workspace_id": .string("surviving"), "name": .string("Queued rename"),
    ]))
    await fixture.transport.resumeReadPage()
    try await eventually { !refusals.isEmpty }
    try await fixture.stop()

    XCTAssertEqual(refusals, ["The workspace is no longer available."])
    XCTAssertFalse(fixture.store.workspaces.contains { $0.id == "feature" })
    XCTAssertEqual(fixture.store.workspaces.first { $0.id == "surviving" }?.name, "Queued rename")
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.compactMap(\.revision), ["initial", "peer"])
  }

  func testConcurrentSplitsCommitWithDistinctSlots() async throws {
    try await assertConcurrentSplits()
  }

  func testQueuedDragFollowsThePaneInTheRemintedSlot() async throws {
    try await assertConcurrentSplits(queuedAction: "pane.move_to_slot")
  }

  func testQueuedSplitDropFollowsThePaneInTheRemintedSlot() async throws {
    try await assertConcurrentSplits(queuedAction: "pane.split_with_pane")
  }

  private func assertConcurrentSplits(queuedAction: ActionID? = nil) async throws {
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
    await fixture.transport.enqueueReply(.mutation("saved"))
    await fixture.transport.pauseNextReadPage()

    fixture.dispatch(ActionRequest(id: "pane.split_right", payload: target))
    let localTab = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab)
    let localPane = try XCTUnwrap(localTab.focusState.selectedPaneContentID)
    let localSlot = try XCTUnwrap(localTab.layoutState.slotRecords.first { $0.contentIDs.contains(localPane) }?.id)
    XCTAssertNotEqual(localPane, peerPane)
    XCTAssertEqual(localSlot, peerSlot)
    try await eventually { await fixture.transport.readPagePaused }
    if let queuedAction {
      var payload: [String: ActionPayload] = [
        "workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-b"),
        "target_slot_id": .string(localSlot.rawValue),
      ]
      if queuedAction == "pane.split_with_pane" { payload["edge"] = .string("right") }
      fixture.dispatch(ActionRequest(id: queuedAction, payload: payload))
    }
    await fixture.transport.resumeReadPage()
    try await eventually { fixture.writer.revision == "saved" || !refusals.isEmpty }
    try await fixture.stop()

    XCTAssertTrue(refusals.isEmpty, "\(refusals)")
    XCTAssertEqual(fixture.writer.revision, "saved")
    let layout = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab).layoutState
    let slots = layout.slotRecords
    XCTAssertEqual(slots.first { $0.id == peerSlot }?.contentIDs, [peerPane])
    let remintedSlot = try XCTUnwrap(slots.first { $0.contentIDs.contains(localPane) })
    XCTAssertNotEqual(remintedSlot.id, peerSlot)
    XCTAssertEqual(Set(remintedSlot.contentIDs), queuedAction == "pane.move_to_slot" ? [localPane, "pane-b"] : [localPane])
    if queuedAction == "pane.split_with_pane" {
      let movedSlot = try XCTUnwrap(slots.first { $0.contentIDs.contains("pane-b") })
      XCTAssertTrue(hasSplit(layout.root, first: remintedSlot.id, second: movedSlot.id))
    }
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.compactMap(\.revision), ["initial", "peer"])
  }

  private func hasSplit(_ node: SerializedSplitLayoutNode, first: PaneSlotID, second: PaneSlotID) -> Bool {
    guard case .split(let branch) = node else { return false }
    return (branch.first.leafSlotID == first && branch.second.leafSlotID == second)
      || hasSplit(branch.first, first: first, second: second)
      || hasSplit(branch.second, first: first, second: second)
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

  func testReplayedSplitDropWithoutSurfaceRefusesOnlyTheDrop() async throws {
    let fixture = try await Fixture(forwarded: true)
    let graph = try XCTUnwrap(fixture.remote?.graph(for: fixture.transport.identity.serverID))
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout(
      "peer", try renamedLayout(fixture.rows, "Peer rename"), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("saved"))
    await fixture.transport.pauseNextReadPage()

    var refusals: [String] = []
    fixture.coordinator.onLayoutRetryRefused = { refusals.append($0) }
    fixture.dispatch(ActionRequest(id: "workspace_tab.create"))
    let created = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab)
    _ = try XCTUnwrap(graph.selectedSurface())
    try await eventually { await fixture.transport.readPagePaused }

    fixture.dispatch(ActionRequest(id: "terminal.new_pane"))
    let newPane = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab?.focusState.selectedPaneContentID)
    let slot = try XCTUnwrap(created.layoutState.slotRecords.first?.id)
    fixture.dispatch(ActionRequest(id: "pane.split_with_pane", payload: [
      "workspace_tab_id": .string(created.id.rawValue), "pane_id": .string(newPane.rawValue),
      "target_slot_id": .string(slot.rawValue), "edge": .string("right"),
    ]))
    fixture.dispatchRename("Queued rename")
    await fixture.transport.resumeReadPage()
    try await eventually { fixture.writer.revision == "saved" || !refusals.isEmpty }
    try await fixture.writer.finishSaving()
    try fixture.retireRemoteGraph()

    XCTAssertEqual(refusals.count, 1, "\(refusals)")
    XCTAssertEqual(fixture.writer.revision, "saved")
    XCTAssertEqual(fixture.store.workspaces.last?.name, "Queued rename")
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    let committed = try XCTUnwrap(writes.first { $0.revision == "peer" }?.snapshot)
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
      from: committed.storageRows, restoreOnStartup: .lastSession)
    let tab = try XCTUnwrap(plan.workspaces.flatMap(\.tabs).first { $0.id == created.id })
    XCTAssertEqual(Set(tab.layoutState.slotRecords.first?.contentIDs ?? []), [
      try XCTUnwrap(created.paneContents.first?.id), newPane,
    ])
    XCTAssertEqual(tab.layoutState.slotRecords.count, 1)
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
