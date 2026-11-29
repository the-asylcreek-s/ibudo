import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

extension LiveSessionLayoutTests {
  func testReplayedSolePaneCloseRefusesOnlyTheCloseWhenPeerClosedOtherTab() async throws {
    var config = IbudoConfig.defaults
    config.terminal.whenLastPaneExits = .closeWorkspaceTab
    let configuration = ConfigurationBootstrapResult(
      config: config, keymap: .defaults,
      paths: ConfigurationPaths(
        configURL: URL(fileURLWithPath: "/nonexistent/config.toml"),
        keymapURL: URL(fileURLWithPath: "/nonexistent/keymap.toml")),
      createdFiles: [], configState: .loaded, keymapState: .loaded, diagnostics: [])
    let fixture = try await Fixture(
      forwarded: false, adapter: RecordingClosePolicyTerminalRuntimeAdapter(),
      localConfiguration: configuration)
    let peer = try fixture.peerStore()
    XCTAssertEqual(peer.selectedTabStore.closeTab("tab-a"), .closed(selectedTabID: "tab-b"))

    var refusals: [String] = []
    fixture.coordinator.onLayoutRetryRefused = { refusals.append($0) }
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout("peer", try fixture.peerSnapshot(peer), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("saved"))
    await fixture.transport.pauseNextReadPage()

    let close = ActionRequest(id: "pane.close", payload: [
      "workspace_tab_id": .string("tab-b"), "pane_id": .string("pane-c"),
    ])
    let result = fixture.viewer.actionDispatcher.dispatch(close, context: fixture.viewer.currentActionContext())
    fixture.viewer.postDispatchObserver?(close, result)
    XCTAssertEqual(result, .succeeded(.init(actionID: "workspace_tab.close")))
    XCTAssertEqual(fixture.store.selectedTabStore.tabs.map(\.id), ["tab-a"])
    try await eventually { await fixture.transport.readPagePaused }
    fixture.dispatchRename("Queued rename")
    await fixture.transport.resumeReadPage()
    try await eventually { !refusals.isEmpty }
    try await fixture.writer.finishSaving()

    XCTAssertEqual(refusals, ["Cannot close the last pane."])
    XCTAssertEqual(fixture.store.selectedTabStore.tabs.map(\.id), ["tab-b"])
    XCTAssertEqual(fixture.store.workspaces.last?.name, "Queued rename")
    XCTAssertEqual(fixture.writer.revision, "saved")
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.compactMap(\.revision), ["initial", "peer"])
  }

  func testTwoExitRoutersConvergeOnTheCommittedReplacement() async throws {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let winnerAdapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let loserAdapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let winner = try await Fixture(forwarded: true, adapter: winnerAdapter, initialRows: rows)
    let loser = try await Fixture(forwarded: true, adapter: loserAdapter, initialRows: rows)
    let winnerStore = winner.store.selectedTabStore
    let loserStore = loser.store.selectedTabStore
    winnerStore.recordTerminalReportedCWD("/winner", for: "pane-c")
    loserStore.recordTerminalReportedCWD("/loser", for: "pane-c")

    await winner.transport.enqueueReply(.mutation("committed"))
    await loser.transport.pauseNextSubmit(for: "replace")
    winnerAdapter.emitProcessExit("pane-c", status: .exited(code: 0))
    loserAdapter.emitProcessExit("pane-c", status: .exited(code: 0))
    func replacement(in store: WorkspaceTabStore) throws -> PaneContentRecord {
      try XCTUnwrap(store.tabs.first { $0.id == "tab-b" }?.paneContents.first)
    }
    let winningPane = try replacement(in: winnerStore)
    let losingPane = try replacement(in: loserStore)
    XCTAssertNotEqual(winningPane.id, "pane-c")
    XCTAssertEqual(winningPane.id, losingPane.id)
    XCTAssertEqual(winningPane.terminalContext?.requestedCWD, "/winner")
    XCTAssertEqual(losingPane.terminalContext?.requestedCWD, "/loser")

    try await winner.writer.finishSaving()
    try await eventually { await loser.transport.submissions.contains { $0.method == "replace" } }
    let submitted = await winner.transport.submissions.last?.snapshot
    let committed = try XCTUnwrap(submitted)
    await loser.transport.enqueueReply(.conflict)
    await loser.transport.enqueueReply(.layout("committed", committed, resetCounter: 0))
    await loser.transport.resumeFirstSubmit()
    try await eventually { loser.writer.revision == "committed" }

    let losingSubmission = await loser.transport.submissions.first { $0.method == "replace" }?.snapshot
    XCTAssertEqual(losingSubmission?.paneTabs.map(\.id), committed.paneTabs.map(\.id))
    XCTAssertEqual(losingSubmission?.workspaceTabs.map(\.id), committed.workspaceTabs.map(\.id))
    XCTAssertEqual(losingSubmission?.layoutSnapshots.map(\.workspaceTabID), committed.layoutSnapshots.map(\.workspaceTabID))
    for store in [winnerStore, loserStore] {
      let pane = try replacement(in: store)
      XCTAssertEqual(pane.id, winningPane.id)
      XCTAssertEqual(pane.terminalContext?.requestedCWD, "/winner")
    }
    try await winner.retireRemoteGraph()
    try await loser.stop()
  }

  func testForwardedLastPaneExitUsesTheServersPolicy() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let fixture = try await Fixture(
      forwarded: true, adapter: adapter,
      initialRows: SessionRestoreFixture.validTwoTabRows(),
      serverExitPolicy: .newTerminal)
    let store = fixture.store.selectedTabStore
    await fixture.transport.setTerminalExitPolicy(.closeWorkspaceTab)
    await fixture.transport.enqueueReply(.mutation("committed"))

    adapter.emitProcessExit("pane-c", status: .exited(code: 0))

    try await eventually { store.tabs.map(\.id) == ["tab-a"] }
    try await fixture.stop()
  }

  func testForwardedLastPaneExitUsesTheLastReadPolicyWhenTheReadFails() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let fixture = try await Fixture(
      forwarded: true, adapter: adapter,
      initialRows: SessionRestoreFixture.validTwoTabRows(),
      serverExitPolicy: .closeWorkspaceTab)
    let store = fixture.store.selectedTabStore
    await fixture.transport.failNextServerInfo(with: ServerServiceError.disconnected)
    await fixture.transport.enqueueReply(.mutation("committed"))

    adapter.emitProcessExit("pane-c", status: .exited(code: 0))

    try await eventually { store.tabs.map(\.id) == ["tab-a"] }
    try await fixture.stop()
  }

  func testForwardedLastPaneExitFromAStaleServerChangesNoLayout() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let fixture = try await Fixture(
      forwarded: true, adapter: adapter,
      initialRows: SessionRestoreFixture.validTwoTabRows(),
      serverExitPolicy: .closeWorkspaceTab)
    let store = fixture.store.selectedTabStore
    await fixture.transport.failNextServerInfo(with: ServerServiceError.staleIdentity)

    adapter.emitProcessExit("pane-c", status: .exited(code: 0))

    try await eventually { await fixture.transport.serverInfoFailures.isEmpty }
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertEqual(store.tabs.map(\.id), ["tab-a", "tab-b"])
    let replaces = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertTrue(replaces.isEmpty)
    try await fixture.stop()
  }
}
