import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

/// The viewer's own stream binding, driven by peer batches through a real `ForwardedWorkspaceGraph`.
@MainActor
final class ViewerStream {
  let graph: ForwardedWorkspaceGraph
  let adapter: RecordingClosePolicyTerminalRuntimeAdapter
  let peer: WorkspaceStore
  let owner: OwnerPaneService
  private let sources: StreamSources
  private let identity: ServerIdentity
  private(set) var rows: SessionRowSnapshot
  private var sequence: UInt64 = 1

  init(
    graph: ForwardedWorkspaceGraph, adapter: RecordingClosePolicyTerminalRuntimeAdapter,
    owner: OwnerPaneService, sources: StreamSources, identity: ServerIdentity,
    rows: SessionRowSnapshot
  ) throws {
    self.graph = graph
    self.owner = owner
    self.adapter = adapter
    self.sources = sources
    self.identity = identity
    self.rows = rows
    peer = try StreamFixtures.peerStore(from: rows)
  }

  var mirrorSequence: UInt64? { graph.sessionWriter.streamBinding?.applier.mirror.sequence }

  func tab(_ id: WorkspaceTabID) -> WorkspaceTabRecord? {
    graph.workspaceStore.workspaces.flatMap(\.tabStore.tabs).first { $0.id == id }
  }

  func holdsFocus(_ pane: PaneContentID, in tab: WorkspaceTabID = "tab-a") -> Bool {
    graph.paneHasKeyboardFocus(pane, in: tab)
  }

  /// Waits for the graph to open its stream, then delivers the snapshot the graph holds.
  func start() async throws {
    try await eventually { self.sources.count == 1 }
    sources.continuations[0].yield(
      StreamFixtures.snapshot(identity: identity, rows: rows, sequence: 1, revision: "initial"))
    try await eventually { self.mirrorSequence == 1 }
  }

  func send(_ event: ServerSessionEvent) {
    sources.continuations[0].yield(event)
  }

  /// Sends what the peer changed since the last send and waits until the graph applied it.
  func sendPeerChange(
    reveal: ServerSessionEvent.Reveal? = nil,
    editRows: (SessionRowSnapshot) throws -> SessionRowSnapshot = { $0 }
  ) async throws {
    sequence += 1
    let next = try editRows(StreamFixtures.rows(of: peer, now: rows.updatedAt))
    sources.continuations[0].yield(
      .batch(
        StreamFixtures.batch(sequence, "peer\(sequence)", from: rows, to: next, reveal: reveal)))
    rows = next
    try await eventually { self.mirrorSequence == self.sequence }
  }
}

@MainActor
extension ForwardedPaneOwnershipTests {
  func startViewerStream(
    viewStateRoot: URL? = nil, listsProfiles: Bool = false, rows customRows: SessionRowSnapshot? = nil,
    readyHelper: Bool = false, programs: [TerminalProgram]? = nil
  ) async throws -> ViewerStream {
    let rows = try customRows ?? liveLayoutRows()
    let owner = OwnerPaneService(
      rows: rows, liveLayout: true, listsProfiles: listsProfiles, readyHelper: readyHelper,
      advertisesSessionStream: true, programs: programs)
    let loaded = try await load(owner)
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let graph = try makeGraph(loaded, adapter: adapter, viewStateRoot: viewStateRoot)
    let sources = StreamSources()
    graph.isDisplayed = true
    _ = graph.selectedSurface()
    graph.observeLayout(
      loaded: loaded.layout, isCurrent: { true }, reload: { XCTFail("\($0)") },
      streamSource: { sources.make() })
    let stream = try ViewerStream(
      graph: graph, adapter: adapter, owner: owner, sources: sources, identity: owner.identity,
      rows: rows)
    try await stream.start()
    return stream
  }

  func testViewerAppliesStreamedSSHProfileLabel() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let profile = try SSHProfile(
      displayName: "Saved label", address: "192.0.2.10", createdAt: .distantPast,
      updatedAt: .distantPast)
    let tabID: WorkspaceTabID = "tab-a"
    let peerTabs = stream.peer.selectedTabStore
    guard case .created(let paneID) = peerTabs.createSSHTerminalPane(
      launchIdentity: try SSHPaneLaunchIdentity(profile: profile), in: tabID)
    else { return XCTFail("Could not add a peer SSH pane") }
    try await stream.sendPeerChange()
    XCTAssertEqual(
      stream.tab(tabID)?.paneContents.first { $0.id == paneID }?.sshTerminalContext?
        .resolvedDisplayLabel, "Saved label")

    var renamed = try XCTUnwrap(peerTabs.tabs.first { $0.id == tabID }?.paneContents.first {
      $0.id == paneID
    })
    renamed.sshTerminalContext?.resolvedDisplayLabel = "Renamed profile"
    _ = peerTabs.replacePaneContent(paneID, with: renamed, in: tabID)
    try await stream.sendPeerChange()

    let received = try XCTUnwrap(stream.tab(tabID)?.paneContents.first { $0.id == paneID })
    XCTAssertEqual(BonsplitWorkspaceTabSurface.tabBadge(for: received), "Renamed profile")
  }

  func testViewerMarksAPageWhenItsSSHPaneClosesInAnotherTab() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let peerTabs = stream.peer.selectedTabStore
    guard case .created(let pane) = peerTabs.createSSHTerminalPane(
      launchIdentity: .testProfile(), in: "tab-b")
    else { return XCTFail("Could not add a peer SSH pane") }
    let browser = try SSHLoopbackRelayTests.addPage(through: pane, to: peerTabs, in: "tab-a")
    try await stream.sendPeerChange()
    let surface = try XCTUnwrap(stream.graph.selectedSurface())
    XCTAssertEqual(surface.badge(of: browser)?.text, "prod")
    XCTAssertNil(surface.badge(of: browser)?.tone)

    _ = peerTabs.closePaneContent(pane, in: "tab-b")
    try await stream.sendPeerChange()
    XCTAssertEqual(surface.badge(of: browser)?.text, "prod")
    XCTAssertEqual(surface.badge(of: browser)?.tone, .error)
  }

  func testViewerNewTabLeavesTheComposerFocusedAfterTheUserMoves() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let graph = stream.graph
    let channel = RecordingCommandChannel.attach(
      to: try XCTUnwrap(graph.sessionWriter.sessionCommands))
    let peerTabs = stream.peer.selectedTabStore
    guard case .created(let createdTab) = peerTabs.createTab(select: false),
      let createdPane = peerTabs.tabs.last?.paneContents.first?.id
    else { return XCTFail("The peer made no tab") }
    channel.created = ["tabID": createdTab.rawValue, "paneID": createdPane.rawValue, "slotID": "slot"]
    let request = ActionRequest(id: "workspace_tab.create")

    let creating = Task { @MainActor in try await graph.dispatchAsync(request) }
    try await eventually { channel.sent.count == 1 }
    let otherTab: WorkspaceTabID = "tab-b"
    let selection = graph.dispatch(
      ActionRequest(
        id: "workspace_tab.select", payload: ["workspace_tab_id": .string(otherTab.rawValue)]))
    guard case .succeeded = selection else { return XCTFail("\(selection)") }
    graph.claimComposerFocus(in: otherTab)
    XCTAssertTrue(graph.actionContext().composerFocused)
    let focusRevision = graph.focusRevision

    try await stream.sendPeerChange()
    let result = try await creating.value

    XCTAssertEqual(
      result,
      SessionCreateWiringTests.receipt(request.id, tab: createdTab.rawValue, pane: createdPane.rawValue))
    XCTAssertEqual(graph.workspaceStore.selectedTabStore.selectedTabID, otherTab)
    XCTAssertEqual(graph.focusRevision, focusRevision)
    XCTAssertTrue(graph.actionContext().composerFocused)
  }

  func testPeerPaneIsPreparedOnceAndDoesNotMoveFocus() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let otherTab = stream.tab("tab-b")
    let focusEvents = stream.adapter.focusedPaneContentIDs.count
    XCTAssertTrue(stream.holdsFocus("pane-a"))

    let pane = try StreamFixtures.split(stream.peer, tab: "tab-a")
    try await stream.sendPeerChange()

    XCTAssertEqual(stream.tab("tab-a")?.paneContents.map(\.id).contains(pane), true)
    XCTAssertEqual(stream.adapter.prepareRequests.filter { $0.paneContentID == pane }.count, 1)
    XCTAssertEqual(stream.tab("tab-b"), otherTab)
    XCTAssertTrue(stream.holdsFocus("pane-a"))
    XCTAssertEqual(stream.adapter.focusedPaneContentIDs.count, focusEvents)
  }

  func testRevealBringsAToolPreviewForwardWhenTheKeyboardIsOnItsSourcePane() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    XCTAssertTrue(stream.holdsFocus("pane-a"))

    let preview = try StreamFixtures.preview(stream.peer)
    try await stream.sendPeerChange(reveal: .init(paneID: preview.rawValue, sourcePaneID: "pane-a"))

    XCTAssertTrue(stream.holdsFocus(preview))
    XCTAssertEqual(stream.tab("tab-a")?.focusState.selectedPaneContentID, preview)
  }

  func testRevealOfAReusedPreviewCarriesNoRowsAndStillBringsItForward() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let preview = try StreamFixtures.preview(stream.peer)
    try await stream.sendPeerChange()
    XCTAssertTrue(stream.holdsFocus("pane-a"))

    try await stream.sendPeerChange(reveal: .init(paneID: preview.rawValue, sourcePaneID: "pane-a"))

    XCTAssertTrue(stream.holdsFocus(preview))
  }

  func testRevealLeavesTheKeyboardAloneWhenItIsOnAnotherTerminal() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    _ = stream.graph.claimFocus("pane-b", in: "tab-a")
    XCTAssertTrue(stream.holdsFocus("pane-b"))

    let preview = try StreamFixtures.preview(stream.peer)
    try await stream.sendPeerChange(reveal: .init(paneID: preview.rawValue, sourcePaneID: "pane-a"))

    XCTAssertEqual(stream.tab("tab-a")?.paneContents.map(\.id).contains(preview), true)
    XCTAssertTrue(stream.holdsFocus("pane-b"))
  }

  func testRevealLeavesTheKeyboardAloneWhenItIsOnANonTerminalPane() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let first = try StreamFixtures.preview(stream.peer, path: "/repo/a.txt")
    try await stream.sendPeerChange()
    _ = stream.graph.claimFocus(first, in: "tab-a")
    XCTAssertTrue(stream.holdsFocus(first))

    let second = try StreamFixtures.preview(stream.peer, path: "/repo/b.txt")
    try await stream.sendPeerChange(reveal: .init(paneID: second.rawValue, sourcePaneID: "pane-a"))

    XCTAssertEqual(stream.tab("tab-a")?.paneContents.map(\.id).contains(second), true)
    XCTAssertTrue(stream.holdsFocus(first))
  }

  func testPeerClosingTheFocusedPaneRealizesFocusOnTheFallbackPane() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    XCTAssertTrue(stream.holdsFocus("pane-a"))

    _ = stream.peer.selectedTabStore.closePaneContent("pane-a", in: "tab-a")
    try await stream.sendPeerChange()

    XCTAssertEqual(stream.tab("tab-a")?.paneContents.map(\.id), ["pane-b"])
    XCTAssertTrue(stream.holdsFocus("pane-b"))
    XCTAssertEqual(stream.adapter.focusedPaneContentIDs.last, "pane-b")
  }

  func testPeerClosingTheFocusedPaneUnderAnOpenPaletteLeavesItTheKeyboard() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let surface = try XCTUnwrap(stream.graph.selectedSurface())
    let focusEvents = stream.adapter.focusedPaneContentIDs.count
    AppShellRouteContextProvider.isCommandPaletteOpen = { true }
    defer { AppShellRouteContextProvider.isCommandPaletteOpen = { false } }

    _ = stream.peer.selectedTabStore.closePaneContent("pane-a", in: "tab-a")
    try await stream.sendPeerChange()

    XCTAssertEqual(stream.adapter.focusedPaneContentIDs.count, focusEvents)
    XCTAssertFalse(surface.isKeyboardFocusedPaneContentID("pane-b"))

    AppShellRouteContextProvider.isCommandPaletteOpen = { false }
    stream.graph.focusSelectedPane()
    XCTAssertEqual(stream.adapter.focusedPaneContentIDs.last, "pane-b")
    XCTAssertTrue(surface.isKeyboardFocusedPaneContentID("pane-b"))
  }

  func testOnlyAnActionThatFocusesAPaneMovesFocusWhileThePaletteIsUsed() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }

    stream.graph.yieldKeyboardToPalette()
    XCTAssertTrue(stream.graph.keepsFocusFromBeforePalette)

    _ = stream.graph.claimFocus("pane-b", in: "tab-a")
    XCTAssertFalse(stream.graph.keepsFocusFromBeforePalette)
  }

  func testATabFirstShownUnderAnOpenPaletteLeavesItTheKeyboard() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    AppShellRouteContextProvider.isCommandPaletteOpen = { true }
    defer { AppShellRouteContextProvider.isCommandPaletteOpen = { false } }

    _ = stream.peer.selectedTabStore.closeTab("tab-a")
    try await stream.sendPeerChange()
    let tab = try XCTUnwrap(stream.graph.workspaceStore.selectedTabStore.selectedTab)
    let pane = try XCTUnwrap(tab.focusState.selectedPaneContentID)
    let surface = try XCTUnwrap(stream.graph.selectedSurface())

    XCTAssertTrue(stream.holdsFocus(pane, in: tab.id))
    XCTAssertFalse(surface.isKeyboardFocusedPaneContentID(pane))
  }

  func testPeerClosingTheFocusedPaneOnAnUndisplayedGraphDoesNotRealizeFocus() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    XCTAssertTrue(stream.holdsFocus("pane-a"))
    stream.graph.isDisplayed = false
    let focusEvents = stream.adapter.focusedPaneContentIDs.count

    _ = stream.peer.selectedTabStore.closePaneContent("pane-a", in: "tab-a")
    try await stream.sendPeerChange()

    XCTAssertEqual(stream.tab("tab-a")?.paneContents.map(\.id), ["pane-b"])
    XCTAssertTrue(stream.holdsFocus("pane-b"))
    XCTAssertEqual(stream.adapter.focusedPaneContentIDs.count, focusEvents)
  }

  func testPeerClosingAnUnfocusedPaneKeepsFocus() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    XCTAssertTrue(stream.holdsFocus("pane-a"))
    let focusEvents = stream.adapter.focusedPaneContentIDs.count

    _ = stream.peer.selectedTabStore.closePaneContent("pane-b", in: "tab-a")
    try await stream.sendPeerChange()

    XCTAssertEqual(stream.tab("tab-a")?.paneContents.map(\.id), ["pane-a"])
    XCTAssertTrue(stream.holdsFocus("pane-a"))
    XCTAssertEqual(stream.adapter.focusedPaneContentIDs.count, focusEvents)
  }

  func testLinkFocusGuardSurvivesAnArrivingPaneAndFailsAfterAFocusClaim() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let mayFocus = stream.graph.terminalLinkFocusGuard(in: "tab-a")

    try StreamFixtures.split(stream.peer, tab: "tab-a")
    try await stream.sendPeerChange()
    XCTAssertTrue(mayFocus())

    _ = stream.graph.claimFocus("pane-b", in: "tab-a")
    XCTAssertFalse(mayFocus())
  }

  func testPeerRemovingABrowserPaneReleasesItsRuntime() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    guard
      case .created(let pane) = stream.peer.selectedTabStore.createBrowserPane(
        context: BrowserPaneContext(currentURL: URL(string: "https://example.com")), in: "tab-a")
    else { return XCTFail("Could not add a peer browser pane") }
    try await stream.sendPeerChange()
    let record = try XCTUnwrap(stream.tab("tab-a")?.paneContents.first { $0.id == pane })
    _ = stream.graph.browserCoordinator.paneContentRenderer(
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      canDispatch: { _, _ in false }, attemptPendingFocus: { _ in nil })(
        PaneContentRenderRequest(
          workspaceTabID: "tab-a", paneContentID: pane, displayIndex: record.displayIndex,
          title: record.effectiveTitle, kind: record.kind, paneContent: record,
          isKeyboardFocused: false))
    let store = stream.graph.browser.runtimeStore
    XCTAssertTrue(store.activePaneContentIDs.contains(pane))

    _ = stream.peer.selectedTabStore.closePaneContent(pane, in: "tab-a")
    try await stream.sendPeerChange()

    XCTAssertFalse(store.activePaneContentIDs.contains(pane))
  }

  // MARK: Closing through the server

  private func paneShape(_ stream: ViewerStream) -> [String] {
    stream.graph.workspaceStore.workspaces.flatMap(\.tabStore.tabs).map {
      "\($0.id.rawValue):\($0.paneContents.map(\.id.rawValue))"
    }
  }

  func testViewerPaneCloseSendsTheCommandAndChangesNothingUntilTheRowsArrive() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let channel = RecordingCommandChannel.attach(
      to: try XCTUnwrap(stream.graph.sessionWriter.sessionCommands))
    let before = paneShape(stream)

    let request = ActionRequest(
      id: "pane.close",
      payload: ["workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-b")])
    _ = stream.graph.dispatchSurfaceAction(request, confirmation: .none)
    try await eventually { channel.sent.count == 1 }

    XCTAssertEqual(
      channel.sent,
      [.init(operation: "pane.close", arguments: ["paneID": "pane-b", "acknowledged": "false"])])
    XCTAssertEqual(paneShape(stream), before)

    _ = stream.peer.selectedTabStore.closePaneContent("pane-b", in: "tab-a")
    try await stream.sendPeerChange()
    XCTAssertEqual(stream.tab("tab-a")?.paneContents.map(\.id), ["pane-a"])
  }

  /// Dispatches the tab close, waits for its command, and returns once the rows removed the tab.
  private func closeTab(
    _ id: WorkspaceTabID, namingIt: Bool = true, on stream: ViewerStream
  ) async throws -> RecordingCommandChannel {
    let channel = RecordingCommandChannel.attach(
      to: try XCTUnwrap(stream.graph.sessionWriter.sessionCommands))
    let before = paneShape(stream)
    let request = ActionRequest(
      id: "workspace_tab.close",
      payload: namingIt ? ["workspace_tab_id": .string(id.rawValue)] : [:])
    let closing = Task { @MainActor in try await stream.graph.dispatchAsync(request) }
    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(
      channel.sent,
      [.init(operation: "tab.close", arguments: ["workspaceTabID": id.rawValue, "acknowledged": "false"])])
    XCTAssertEqual(paneShape(stream), before)

    _ = stream.peer.selectedTabStore.closeTab(id)
    try await stream.sendPeerChange()
    let result = try await closing.value
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))
    XCTAssertNil(stream.tab(id))
    return channel
  }

  func testViewerTabCloseSendsTheCommandAndLeavesAKeyboardElsewhereAlone() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    stream.graph.composerFocus = ("tab-a", "pane-a")
    let focusEvents = stream.adapter.focusedPaneContentIDs.count

    _ = try await closeTab("tab-b", on: stream)

    XCTAssertNotNil(stream.graph.composerFocus)
    XCTAssertEqual(stream.adapter.focusedPaneContentIDs.count, focusEvents)
  }

  func testViewerTabCloseMovesTheKeyboardWhenItWasOnAPaneOfTheClosedTab() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    XCTAssertTrue(stream.holdsFocus("pane-a"))

    _ = try await closeTab("tab-a", namingIt: false, on: stream)

    let survivor = try XCTUnwrap(stream.tab("tab-b")?.paneContents.first?.id)
    XCTAssertEqual(stream.graph.workspaceStore.selectedTabStore.selectedTabID, "tab-b")
    XCTAssertTrue(stream.holdsFocus(survivor, in: "tab-b"))
  }

  func testViewerMixedSessionSendsCommandsWithoutReplace() async throws {
    let viewStateRoot = URL.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: viewStateRoot) }
    let stream = try await startViewerStream(viewStateRoot: viewStateRoot, listsProfiles: true)
    defer { stream.graph.retire() }
    let channel = RecordingCommandChannel.attach(
      to: try XCTUnwrap(stream.graph.sessionWriter.sessionCommands))

    // 1. Split
    let splitPane = try StreamFixtures.split(stream.peer, tab: "tab-a")
    channel.createdPaneID = splitPane.rawValue
    let splitReq = ActionRequest(
      id: "pane.split_right",
      payload: ["workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-a")])
    let splitting = Task { @MainActor in try await stream.graph.dispatchAsync(splitReq) }
    try await eventually { channel.sent.count == 1 }
    try await stream.sendPeerChange()
    let splitRes = try await splitting.value
    XCTAssertEqual(
      splitRes,
      .succeeded(ActionDispatchReceipt(actionID: "pane.split_right", details: ["pane_id": .string(splitPane.rawValue)])))
    XCTAssertTrue(stream.tab("tab-a")?.paneContents.contains { $0.id == splitPane } == true)

    // 2. Rename
    let renameReq = ActionRequest(
      id: "pane.rename",
      payload: [
        "workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-a"),
        "title": .string("Renamed"),
      ])
    let renameRes = try await stream.graph.dispatchAsync(renameReq)
    XCTAssertEqual(renameRes, .succeeded(ActionDispatchReceipt(actionID: "pane.rename")))
    var renamed = try XCTUnwrap(
      stream.peer.selectedTabStore.tabs.first { $0.id == "tab-a" }?.paneContents.first {
        $0.id == "pane-a"
      })
    renamed.titleOverride = "Renamed"
    _ = stream.peer.selectedTabStore.replacePaneContent("pane-a", with: renamed, in: "tab-a")
    try await stream.sendPeerChange()
    XCTAssertEqual(
      stream.tab("tab-a")?.paneContents.first { $0.id == "pane-a" }?.titleOverride, "Renamed")

    // 3. Move
    let targetSlot = try XCTUnwrap(
      stream.tab("tab-a")?.layoutState.slotRecords.first { $0.contentIDs.contains("pane-a") }?.id)
    let moveReq = ActionRequest(
      id: "pane.move_to_slot",
      payload: [
        "workspace_tab_id": .string("tab-a"), "pane_id": .string(splitPane.rawValue),
        "target_slot_id": .string(targetSlot.rawValue),
      ])
    let moveRes = try await stream.graph.dispatchAsync(moveReq)
    XCTAssertEqual(moveRes, .succeeded(ActionDispatchReceipt(actionID: "pane.move_to_slot")))
    _ = stream.peer.selectedTabStore.movePaneContent(splitPane, to: targetSlot, in: "tab-a")
    try await stream.sendPeerChange()
    XCTAssertTrue(
      stream.tab("tab-a")?.layoutState.slotRecords.first { $0.id == targetSlot }?.contentIDs
        .contains(splitPane) == true)

    // 4. Close
    let closeReq = ActionRequest(
      id: "pane.close",
      payload: ["workspace_tab_id": .string("tab-a"), "pane_id": .string(splitPane.rawValue)])
    let closing = Task { @MainActor in try await stream.graph.dispatchAsync(closeReq) }
    try await eventually { channel.sent.count == 4 }
    _ = stream.peer.selectedTabStore.closePaneContent(splitPane, in: "tab-a")
    try await stream.sendPeerChange()
    let closeRes = try await closing.value
    XCTAssertEqual(closeRes, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    XCTAssertFalse(stream.tab("tab-a")?.paneContents.contains { $0.id == splitPane } == true)

    // 5. Focus
    let focusReq = ActionRequest(
      id: "pane.focus",
      payload: ["workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-b")])
    XCTAssertEqual(
      stream.graph.dispatch(focusReq), .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))

    // 6. Sidebar
    let sidebarReq = ActionRequest(id: "workspace_tab.toggle_ssh_sidebar")
    XCTAssertEqual(
      stream.graph.dispatch(sidebarReq),
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_ssh_sidebar")))

    // 7. Quit
    await stream.graph.finishSavingForAppTermination()

    let key = stream.owner.identity.serverID.utf8.map { String(format: "%02x", $0) }.joined()
    let saved = try JSONDecoder().decode(
      SessionViewState.self,
      from: Data(contentsOf: viewStateRoot.appendingPathComponent("session-view-state/\(key).json")))
    XCTAssertEqual(saved.tabs["tab-a"]?.selectedPaneID, "pane-b")
    XCTAssertEqual(saved.tabs["tab-a"]?.sidebar.isVisible, true)
    XCTAssertEqual(saved.tabs["tab-a"]?.sidebar.activeMode, PanelModeID.ssh.rawValue)

    XCTAssertEqual(
      channel.sent.map(\.operation), ["pane.create", "pane.rename", "pane.move_to_slot", "pane.close"])
    let allowed: Set<String> = ["read", "subscribe", "command", "reset"]
    let methods = await stream.owner.layout.submissions.map(\.method)
    XCTAssertTrue(methods.allSatisfy(allowed.contains), "Unexpected transport methods: \(methods)")
  }
}
