import Foundation
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

extension LiveSessionLayoutTests {
  func testOrdinaryExitRecordsOnlyOnOwnerForEitherCommitOrder() async throws {
    for forwardedWins in [true, false] {
      let rows = try SessionRestoreFixture.validTwoTabRows()
      let transport = SessionPersistenceTransport(replies: [], sharedLayout: .layout(
        "initial", ServerSessionSnapshot(rows: rows), resetCounter: 0))
      let ownerAdapter = RecordingClosePolicyTerminalRuntimeAdapter()
      let forwardedAdapter = RecordingClosePolicyTerminalRuntimeAdapter()
      let owner = try await Fixture(
        forwarded: false, adapter: ownerAdapter, initialRows: rows, sharedTransport: transport)
      let viewer = try await Fixture(
        forwarded: true, adapter: forwardedAdapter, initialRows: rows, sharedTransport: transport)
      let loser = forwardedWins ? ownerAdapter : forwardedAdapter
      let winner = forwardedWins ? forwardedAdapter : ownerAdapter
      await transport.pauseNextSubmit(for: "replace")
      loser.emitProcessExit("pane-c", status: .exited(code: 0))
      await transport.waitForFirstSubmit()
      winner.emitProcessExit("pane-c", status: .exited(code: 0))
      do {
        try await eventually { await transport.sharedCommitCount == 1 }
      } catch {
        await transport.resumeFirstSubmit()
        throw error
      }
      await transport.resumeFirstSubmit()
      try await eventually { owner.writer.revision == viewer.writer.revision && owner.writer.revision != "initial" }
      try await owner.stop()
      try await viewer.stop()
      func outcomes(_ fixture: Fixture) throws -> [String] {
        try fixture.viewer.activityEventStore.recent(limit: 30).map(\.draft.eventType)
          .filter { $0.hasPrefix("terminal.process_exit.") }
      }
      XCTAssertEqual(try outcomes(owner), ["terminal.process_exit.replaced_pane"], "Forwarded wins: \(forwardedWins)")
      XCTAssertTrue(try outcomes(viewer).isEmpty)
    }
  }

  func testExitReplacementActivityIsDiscardedWhenPeerClosesTab() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let fixture = try await Fixture(
      forwarded: false, adapter: adapter, initialRows: SessionRestoreFixture.validTwoTabRows())
    let peer = try fixture.peerStore()
    XCTAssertEqual(peer.selectedTabStore.closeTab("tab-b"), .closed(selectedTabID: "tab-a"))
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout("peer", try fixture.peerSnapshot(peer), resetCounter: 0))

    adapter.emitProcessExit("pane-c", status: .exited(code: 0))
    let replacement = try XCTUnwrap(
      fixture.store.selectedTabStore.tabs.first { $0.id == "tab-b" }?.paneContents.first?.id)
    XCTAssertNotEqual(replacement, "pane-c")
    try await eventually { fixture.writer.revision == "peer" }
    try await fixture.stop()

    XCTAssertNil(fixture.store.workspace(containingTabID: "tab-b"))
    XCTAssertNil(fixture.store.workspace(containingPaneContentID: replacement))
    let events = try fixture.viewer.activityEventStore.recent(limit: 30)
    XCTAssertFalse(events.contains { $0.draft.eventType == "terminal.process_exit.replaced_pane" })
  }

  func testQueuedReplacementExitReplaysAfterEarlierExit() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let fixture = try await Fixture(
      forwarded: false, adapter: adapter, initialRows: SessionRestoreFixture.validTwoTabRows())
    var cleaned: [String] = []
    fixture.writer.terminateUncommittedTerminal = { cleaned.append($0) }
    let peer = try fixture.peerStore()
    _ = peer.selectedTabStore.renameTab("tab-a", title: "Peer rename")
    await fixture.transport.pauseNextSubmit(for: "replace")
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout("peer", try fixture.peerSnapshot(peer), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("committed"))

    func replacement() throws -> PaneContentID {
      try XCTUnwrap(fixture.store.selectedTabStore.tabs.first { $0.id == "tab-b" }?.paneContents.first?.id)
    }
    adapter.emitProcessExit("pane-c", status: .exited(code: 0))
    await fixture.transport.waitForFirstSubmit()
    let first = try replacement()
    adapter.emitProcessExit(first, status: .exited(code: 0))
    let final = try replacement()
    XCTAssertNotEqual(first, final)
    await fixture.transport.resumeFirstSubmit()
    try await eventually { fixture.writer.revision == "committed" }
    try await fixture.stop()

    XCTAssertEqual(try replacement(), final)
    XCTAssertTrue(fixture.viewer.terminalRuntimeRegistry.isLive(final))
    XCTAssertEqual(cleaned, [first.rawValue])
    let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
    XCTAssertEqual(writes.compactMap(\.revision), ["initial", "peer"])
    XCTAssertEqual(writes.last?.snapshot?.paneTabs.filter { $0.workspaceTabID == "tab-b" }.map(\.id), [final.rawValue])
  }

  func testExitActivityRecordsOnlyTheCommittedOutcome() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let fixture = try await Fixture(
      forwarded: false, adapter: adapter, initialRows: SessionRestoreFixture.validTwoTabRows())
    let peer = try fixture.peerStore()
    let context = BrowserPaneContext(currentURL: URL(string: "about:blank"), profileID: .default)
    guard case .created = peer.selectedTabStore.createBrowserPane(context: context, in: "tab-b") else {
      return XCTFail("Could not create the peer browser pane")
    }
    await fixture.transport.pauseNextSubmit(for: "replace")
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout("peer", try fixture.peerSnapshot(peer), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("committed"))

    func outcomes() throws -> [String] {
      try fixture.viewer.activityEventStore.recent(limit: 30).map(\.draft.eventType)
        .filter { $0.hasPrefix("terminal.process_exit.") }
    }
    adapter.emitProcessExit("pane-c", status: .exited(code: 0))
    await fixture.transport.waitForFirstSubmit()
    XCTAssertEqual(try outcomes(), [])
    await fixture.transport.pauseNextSubmit(for: "replace")
    await fixture.transport.resumeFirstSubmit()
    await fixture.transport.waitForFirstSubmit()
    XCTAssertEqual(try outcomes(), [])
    await fixture.transport.resumeFirstSubmit()
    try await eventually { fixture.writer.revision == "committed" }
    try await fixture.stop()
    XCTAssertEqual(try outcomes(), ["terminal.process_exit.closed_pane"])
  }

  func testLastWorkspaceTabPreservationIsRecordedOnlyAfterReplayCommits() async throws {
    let model = WorkspaceStore(defaultTerminalCWD: "/repo")
    let tab = try XCTUnwrap(model.selectedTabStore.selectedTab)
    let paneID = try XCTUnwrap(tab.paneContents.first?.id)
    let rows = try SessionSnapshotProjection().snapshot(
      from: model, selectedWindowID: SessionRestoreFixture.windowID, now: .now)
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let fixture = try await Fixture(forwarded: false, adapter: adapter, initialRows: rows)
    let peer = try fixture.peerStore()
    _ = peer.selectedTabStore.renameTab(tab.id, title: "Peer rename")
    await fixture.transport.pauseNextSubmit(for: "replace")
    await fixture.transport.enqueueReply(.conflict)
    await fixture.transport.enqueueReply(.layout("peer", try fixture.peerSnapshot(peer), resetCounter: 0))
    await fixture.transport.enqueueReply(.mutation("committed"))

    func preservationCount() throws -> Int {
      try fixture.viewer.activityEventStore.recent(limit: 30).filter {
        $0.draft.eventType == "terminal.process_exit.preserved_last_workspace_tab"
      }.count
    }
    adapter.emitProcessExit(paneID, report: .init(
      status: .exited(code: 0), source: .runtimeStatusOnly,
      ownerContext: .init(cwd: nil, policy: .closeWorkspaceTab)))
    await fixture.transport.waitForFirstSubmit()
    XCTAssertEqual(try preservationCount(), 0)
    await fixture.transport.pauseNextSubmit(for: "replace")
    await fixture.transport.resumeFirstSubmit()
    await fixture.transport.waitForFirstSubmit()
    XCTAssertEqual(try preservationCount(), 0)
    await fixture.transport.resumeFirstSubmit()
    try await eventually { fixture.writer.revision == "committed" }
    try await fixture.stop()
    XCTAssertEqual(try preservationCount(), 1)
  }

  func testOrdinaryExitReplaysOverPeerLayoutEdit() async throws {
    for forwarded in [false, true] {
      let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
      let fixture = try await Fixture(
        forwarded: forwarded, adapter: adapter, initialRows: SessionRestoreFixture.validTwoTabRows())
      let peer = try fixture.peerStore()
      _ = peer.selectedTabStore.renameTab("tab-a", title: "Peer rename")
      await fixture.transport.enqueueReply(.conflict)
      await fixture.transport.enqueueReply(.layout("peer", try fixture.peerSnapshot(peer), resetCounter: 0))
      _ = peer.selectedTabStore.renameTab("tab-a", title: "Latest rename")
      await fixture.transport.enqueueReply(.conflict)
      await fixture.transport.enqueueReply(.layout("latest", try fixture.peerSnapshot(peer), resetCounter: 0))
      await fixture.transport.enqueueReply(.mutation("committed"))

      adapter.emitProcessExit("pane-c", status: .exited(code: 0))
      try await eventually { fixture.writer.revision == "committed" }
      try await fixture.writer.finishSaving()

      let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
      XCTAssertEqual(writes.compactMap(\.revision), ["initial", "peer", "latest"])
      XCTAssertEqual(fixture.store.selectedTabStore.tabs.first?.effectiveTitle, "Latest rename")
      XCTAssertFalse(fixture.store.selectedTabStore.tabs.flatMap(\.paneContents).contains { $0.id == "pane-c" })
      try await fixture.stop()
    }
  }

  func testInstallingObservedLayoutNeverWritesPreservedViewerChanges() async throws {
    for forwarded in [false, true] {
      let fixture = try await Fixture(forwarded: forwarded)
      let tab = try XCTUnwrap(fixture.store.selectedTabStore.selectedTab)
      try fixture.coordinator.installSessionLayout(fixture.rows) { _ in
        _ = fixture.store.selectedTabStore.renameTab(tab.id, title: "Viewer title")
      }
      await fixture.transport.enqueueReply(.mutation("unexpected"))
      try await Task.sleep(for: .milliseconds(150))
      try await fixture.stop()
      let writes = await fixture.transport.submissions.filter { $0.method == "replace" }
      XCTAssertTrue(writes.isEmpty)
    }
  }

  func testObservedRemovalReleasesBrowserRuntimeInBothGraphs() async throws {
    let model = WorkspaceStore(defaultTerminalCWD: "/repo")
    let tabStore = model.selectedTabStore
    let tabID = tabStore.selectedTabID
    let context = BrowserPaneContext(currentURL: URL(string: "about:blank"), profileID: .default)
    guard case .created(let paneID) = tabStore.createBrowserPane(context: context) else {
      return XCTFail("Could not create browser pane")
    }
    let projection = SessionSnapshotProjection()
    let window = SessionRestoreFixture.windowID
    let initial = try projection.snapshot(from: model, selectedWindowID: window, now: .now)
    let transport = SessionPersistenceTransport(replies: [], sharedLayout: .layout(
      "initial", ServerSessionSnapshot(rows: initial), resetCounter: 0))
    let owner = try await Fixture(forwarded: false, initialRows: initial, sharedTransport: transport)
    let viewer = try await Fixture(forwarded: true, initialRows: initial, sharedTransport: transport)
    let remote = try XCTUnwrap(viewer.remote?.graph(for: transport.identity.serverID))
    let runtimeStores = [owner.viewer.browserRuntimeStore, remote.browser.runtimeStore]
    for store in runtimeStores {
      XCTAssertNotNil(store.prepareHandle(.init(paneContentID: paneID, context: context)).handle)
    }

    guard case .closed = tabStore.closePaneContent(paneID, in: tabID) else {
      return XCTFail("Could not close browser pane")
    }
    let committed = try projection.snapshot(from: model, selectedWindowID: window, now: .now)
    await transport.publishLayout(.layout("removed", ServerSessionSnapshot(rows: committed), resetCounter: 0))
    try await eventually { owner.writer.revision == "removed" && viewer.writer.revision == "removed" }
    for store in runtimeStores { XCTAssertNil(store.handle(for: paneID)) }
    try await owner.stop()
    try await viewer.stop()
  }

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

  func testSharedExitCommitsOneReplacementWithEitherOrBothApps() async throws {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    for connectedApps in [[false, true], [false], [true]] {
      let transport = SessionPersistenceTransport(replies: [], sharedLayout: .layout(
        "initial", ServerSessionSnapshot(rows: rows), resetCounter: 0))
      var apps: [(Fixture, RecordingClosePolicyTerminalRuntimeAdapter)] = []
      for forwarded in connectedApps {
        let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
        let app = try await Fixture(
          forwarded: forwarded, adapter: adapter, initialRows: rows, sharedTransport: transport)
        apps.append((app, adapter))
      }

      let exit = TerminalProcessExitReport(
        status: .exited(code: 0), source: .runtimeStatusOnly,
        ownerContext: .init(cwd: "/owner-at-exit", policy: .newTerminal))
      for (app, adapter) in apps {
        _ = app.store.selectedTabStore.recordTerminalReportedCWD("/viewer-cached", for: "pane-c")
        adapter.emitProcessExit("pane-c", report: exit)
      }
      try await eventually {
        apps.allSatisfy { $0.0.writer.revision == "shared-2" }
      }

      let replacements = try apps.map { app, _ in
        try XCTUnwrap(app.store.selectedTabStore.tabs.first { $0.id == "tab-b" }?.paneContents.first?.id)
      }
      XCTAssertEqual(Set(replacements).count, 1)
      XCTAssertFalse(replacements.contains("pane-c"))
      for (app, _) in apps {
        let pane = app.store.selectedTabStore.tabs.first { $0.id == "tab-b" }?.paneContents.first
        XCTAssertEqual(pane?.terminalContext?.requestedCWD, "/owner-at-exit")
      }
      let removals = await transport.committedTerminalRemovals
      XCTAssertEqual(removals, ["pane-c"])
      for (app, _) in apps { try await app.stop() }
    }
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
