import IbudoCommands
import IbudoCore
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoPaneRuntime
@testable import IbudoServices

/// A viewer's Diff opens go through the real opener and a stand-in for the owner's server, with no
/// override seam: one `diff.open`, and the pane the server's row brings is selected by the viewer.
@MainActor
final class ForwardedGitDiffOpenWiringTests: ForwardedGitWorkspaceTestCase {
  @MainActor
  private struct DiffViewer {
    let fixture: LocalGitFixture
    let graph: ForwardedWorkspaceGraph
    let server: PaneCreateServer
    let tabID: WorkspaceTabID

    var diffPanes: [PaneContentRecord] {
      graph.workspaceStore.selectedTabStore.selectedTab?.paneContents.filter { $0.kind == .diff } ?? []
    }

    var diffIsSelected: Bool {
      guard let diff = diffPanes.first else { return false }
      return graph.actionContext().selectedPane?.id == diff.id
    }
  }

  private func makeDiffViewer() async throws -> DiffViewer {
    let fixture = try await makeLocalGitFixture()
    let graph = try fixture.activateRemote()
    graph.diffPaneOpenerOverride = nil
    let server = graph.standInPaneCreateServer()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    try await waitUntil { graph.actionContext().repo?.root == "/repo" }
    return DiffViewer(
      fixture: fixture, graph: graph, server: server,
      tabID: graph.workspaceStore.selectedTabStore.selectedTabID)
  }

  func testADiffFirstShownOfflineStillFollowsItsComments() async throws {
    let viewer = try await makeDiffViewer()
    assertSucceeded(
      try await viewer.graph.dispatchAsync(ActionRequest(id: "git.open_diff_pane")))
    let pane = try XCTUnwrap(viewer.diffPanes.first)
    let tabs = viewer.graph.workspaceStore.selectedTabStore
    let observers = tabs.composerCommentObservers.count

    viewer.graph.suspend()
    _ = viewer.graph.git?.renderDiff(PaneContentRenderRequest(
      workspaceTabID: viewer.tabID, paneContentID: pane.id, displayIndex: pane.displayIndex,
      title: pane.effectiveTitle, kind: .diff, paneContent: pane, isKeyboardFocused: true))

    XCTAssertEqual(tabs.composerCommentObservers.count, observers + 1)
  }

  func testViewerReplacesTheDiffModelWhenItsSourceRowChanges() async throws {
    let viewer = try await makeDiffViewer()
    let graph = viewer.graph
    let git = try XCTUnwrap(graph.git)
    let opened = try await graph.dispatchAsync(ActionRequest(id: "git.open_diff_pane"))
    assertSucceeded(opened)
    let tabID = viewer.tabID
    let tabs = graph.workspaceStore.selectedTabStore
    var pane = try XCTUnwrap(viewer.diffPanes.first)
    pane.diffContext = try XCTUnwrap(pane.diffContext)
      .replacingSelectedFile("a.txt")
      .replacingRendererRestoreState(.init(values: ["focused_file": "a.txt"]))
    tabs.replacePaneContent(pane.id, with: pane, in: tabID)
    _ = git.renderDiff(PaneContentRenderRequest(
      workspaceTabID: tabID, paneContentID: pane.id, displayIndex: pane.displayIndex,
      title: pane.effectiveTitle, kind: .diff, paneContent: pane, isKeyboardFocused: true))
    let commands = try XCTUnwrap(graph.sessionWriter.sessionCommands)
    let channel = RecordingCommandChannel.attach(to: commands)
    let oldRows = try StreamFixtures.rows(of: graph.workspaceStore, now: Date())
    let peer = try StreamFixtures.peerStore(from: oldRows)
    let nextSource = CapturedDiffSource.commit(objectID: try GitObjectID(String(repeating: "a", count: 40)))
    pane.diffContext = try XCTUnwrap(pane.diffContext).replacingCapturedSource(nextSource)
    peer.selectedTabStore.replacePaneContent(pane.id, with: pane, in: tabID)
    let nextRows = try StreamFixtures.rows(of: peer, now: oldRows.updatedAt)

    let snapshot = ServerSessionSnapshot(rows: oldRows)
    let reply = SessionPersistenceTransport.Reply.layout("before", snapshot)
    let loaded = ServerServiceResult(
      value: try JSONDecoder().decode(ServerSessionService.ReadResult.self, from: reply.encoded()),
      cursor: graph.handshake.cursor)
    let sources = StreamSources()
    graph.observeLayout(
      loaded: loaded, isCurrent: { true }, reload: { XCTFail("\($0)") },
      streamSource: { sources.make() })
    let binding = try XCTUnwrap(graph.sessionWriter.streamBinding)
    binding.applier.mirror = SessionRowMirror(snapshot: oldRows, sequence: 1, sessionRevision: "before")
    let batch = StreamFixtures.batch(2, "source", from: oldRows, to: nextRows)
    guard case .applied = binding.apply(SessionRowBatch(batch)) else {
      return XCTFail("Diff source batch did not apply")
    }

    try await eventually { git.diff.diffContext(for: pane.id)?.capturedSource == nextSource }
    let stored = try XCTUnwrap(viewer.diffPanes.first?.diffContext)
    XCTAssertNil(stored.selectedFile)
    XCTAssertEqual(stored.rendererRestoreState, DiffPaneRendererRestoreState())
    XCTAssertTrue(channel.sent.isEmpty)
  }

  func testALayoutBatchForAHiddenViewerSendsNoGitRequest() async throws {
    let viewer = try await makeDiffViewer()
    let graph = viewer.graph
    let git = try XCTUnwrap(graph.git)
    assertSucceeded(try await graph.dispatchAsync(ActionRequest(id: "git.open_diff_pane")))
    let tabID = viewer.tabID
    var pane = try XCTUnwrap(viewer.diffPanes.first)
    let render = PaneContentRenderRequest(
      workspaceTabID: tabID, paneContentID: pane.id, displayIndex: pane.displayIndex,
      title: pane.effectiveTitle, kind: .diff, paneContent: pane, isKeyboardFocused: true)
    _ = git.renderDiff(render)
    let oldRows = try StreamFixtures.rows(of: graph.workspaceStore, now: Date())
    let peer = try StreamFixtures.peerStore(from: oldRows)
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let nextSource = CapturedDiffSource.commit(objectID: objectID)
    pane.diffContext = try XCTUnwrap(pane.diffContext).replacingCapturedSource(nextSource)
    peer.selectedTabStore.replacePaneContent(pane.id, with: pane, in: tabID)
    let nextRows = try StreamFixtures.rows(of: peer, now: oldRows.updatedAt)
    let snapshot = ServerSessionSnapshot(rows: oldRows)
    let reply = SessionPersistenceTransport.Reply.layout("before", snapshot)
    let loaded = ServerServiceResult(
      value: try JSONDecoder().decode(ServerSessionService.ReadResult.self, from: reply.encoded()),
      cursor: graph.handshake.cursor)
    let sources = StreamSources()
    graph.observeLayout(
      loaded: loaded, isCurrent: { true }, reload: { XCTFail("\($0)") },
      streamSource: { sources.make() })
    let binding = try XCTUnwrap(graph.sessionWriter.streamBinding)
    binding.applier.mirror = SessionRowMirror(
      snapshot: oldRows, sequence: 1, sessionRevision: "before")

    viewer.fixture.servers.activateLocal()
    try await Task.sleep(for: .milliseconds(200))
    let requests = await viewer.fixture.remote.gitRequests
    let batch = StreamFixtures.batch(2, "source", from: oldRows, to: nextRows)
    guard case .applied = binding.apply(SessionRowBatch(batch)) else {
      return XCTFail("Diff source batch did not apply")
    }
    try await Task.sleep(for: .milliseconds(100))
    // Nothing hosts the pane here, so it still counts as visible; a removed neighbour asks this.
    git.diff.reconcileSharedDiffDemands()
    try await Task.sleep(for: .milliseconds(100))
    let hiddenRequests = await viewer.fixture.remote.gitRequests
    XCTAssertEqual(hiddenRequests, requests)
    let shown = git.diff.diffContext(for: pane.id)?.capturedSource
    XCTAssertEqual(shown, .uncommitted, "A hidden pane is not reloaded.")

    _ = try viewer.fixture.activateRemote()
    try await eventually { git.diff.diffContext(for: pane.id)?.capturedSource == nextSource }
  }

  func testACommitDiffIsReadAgainWhenItsMacIsShownAgain() async throws {
    let viewer = try await makeDiffViewer()
    let git = try XCTUnwrap(viewer.graph.git)
    assertSucceeded(try await viewer.graph.dispatchAsync(ActionRequest(id: "git.open_diff_pane")))
    var pane = try XCTUnwrap(viewer.diffPanes.first)
    let objectID = String(repeating: "b", count: 40)
    pane.diffContext = try XCTUnwrap(pane.diffContext)
      .replacingCapturedSource(.commit(objectID: try GitObjectID(objectID)))
    viewer.graph.workspaceStore.selectedTabStore.replacePaneContent(
      pane.id, with: pane, in: viewer.tabID)
    _ = git.renderDiff(PaneContentRenderRequest(
      workspaceTabID: viewer.tabID, paneContentID: pane.id, displayIndex: pane.displayIndex,
      title: pane.effectiveTitle, kind: .diff, paneContent: pane, isKeyboardFocused: true))
    let remote = viewer.fixture.remote
    let reads = { await remote.gitCommands.filter { $0.joined().contains(objectID) }.count }
    try await eventually { git.diff.diffPanePresentationState(for: pane.id) != .loading }

    viewer.fixture.servers.activateLocal()
    try await Task.sleep(for: .milliseconds(100))
    let hidden = await reads()
    _ = try viewer.fixture.activateRemote()

    try await eventually { await reads() > hidden }
  }

  func testViewerPaletteOpenDiffPaneSendsOneDiffOpenAndFinishesOnlyOnceThePaneIsSelected() async throws {
    let viewer = try await makeDiffViewer()
    let runtime = viewer.fixture.runtime
    let source = try XCTUnwrap(viewer.graph.actionContext().selectedPane?.id)
    let palette = runtime.commandPaletteController
    defer { if palette.isOpen { palette.close() } }
    assertSuccess(runtime.actionDispatcher.dispatch(
      ActionRequest(id: "command_palette.open"),
      context: runtime.activeActionContext(focusedWindowID: "main-window")))
    let index = try XCTUnwrap(palette.flatRows.firstIndex { $0.actionID == "git.open_diff_pane" })
    viewer.server.holdsReplies = true

    palette.runRow(at: index, renderedRowID: palette.flatRows[index].id)
    try await waitUntil { viewer.server.diffReceived.count == 1 }
    XCTAssertTrue(viewer.diffPanes.isEmpty)
    viewer.server.releaseReplies()
    await palette.waitForPendingDispatchForTesting()

    XCTAssertTrue(viewer.diffIsSelected)
    XCTAssertEqual(viewer.server.diffReceived.count, 1)
    let command = try XCTUnwrap(viewer.server.diffReceived.first)
    XCTAssertEqual(command.tabID, viewer.tabID.rawValue)
    XCTAssertEqual(command.sourcePaneID, source.rawValue)
    XCTAssertEqual(command.context.repoRoot, "/repo")
    XCTAssertEqual(command.context.capturedSource, .uncommitted)
  }

  func testAGitPanelDiffThatFailsIsToldWhenTheLinkDropsButNotAfterASwitch() async throws {
    for linkDrops in [true, false] {
      let viewer = try await makeDiffViewer()
      viewer.server.holdsReplies = true
      viewer.server.refusal = "disconnected"
      let finished = expectation(description: "link drops: \(linkDrops)")
      let tracing = ActionDispatchTraceContext(appendActivity: { _, _, _, _ in
        finished.fulfill()
        return nil
      })
      var told: [String] = []
      let presenter = GestureFailurePresenter { _, message in told.append(message) }
      GestureFailurePresenter.$override.withValue(presenter) {
        XCTAssertNotNil(dispatchGitPanelActionIfAsync(
          ActionRequest(id: "git.open_diff_pane"), context: viewer.graph.actionContext(),
          runtime: viewer.fixture.runtime, tracing: tracing))
      }
      try await waitUntil { viewer.server.diffReceived.count == 1 }

      if linkDrops {
        try viewer.fixture.applyListing(connected: false)
      } else {
        viewer.fixture.servers.activateLocal()
      }
      viewer.server.releaseReplies()
      await fulfillment(of: [finished], timeout: 2)

      XCTAssertEqual(told.count, linkDrops ? 1 : 0, "link drops: \(linkDrops)")
    }
  }

  func testViewerDiffCommentOpenReturnsOnlyOnceThePaneIsInTheStoreAndSelected() async throws {
    let viewer = try await makeDiffViewer()
    let git = try XCTUnwrap(viewer.graph.git)
    let context = try XCTUnwrap(git.store.model(for: viewer.tabID)?.state.resolvedContext)
    let comment = try gitDiffComment(context: context)
    let store = viewer.graph.workspaceStore.selectedTabStore
    _ = store.addComposerSourceComment(comment, for: viewer.tabID)
    viewer.server.holdsReplies = true

    let opening = Task { @MainActor in
      await viewer.graph.openComposerSourceCommentAsync(comment.id, tabID: viewer.tabID)
    }
    try await waitUntil { viewer.server.diffReceived.count == 1 }
    XCTAssertTrue(viewer.diffPanes.isEmpty)
    viewer.server.releaseReplies()
    let result = await opening.value

    XCTAssertEqual(result, .updated)
    XCTAssertTrue(viewer.diffIsSelected)
    XCTAssertEqual(viewer.server.diffReceived.count, 1)
    XCTAssertEqual(viewer.server.diffReceived.first?.context.selectedFile, "a.txt")
  }

  func testViewerRefusedDiffCommentOpenIsReportedWithTheServersCode() async throws {
    let viewer = try await makeDiffViewer()
    let git = try XCTUnwrap(viewer.graph.git)
    let context = try XCTUnwrap(git.store.model(for: viewer.tabID)?.state.resolvedContext)
    let comment = try gitDiffComment(context: context)
    _ = viewer.graph.workspaceStore.selectedTabStore.addComposerSourceComment(
      comment, for: viewer.tabID)
    viewer.server.refusal = "invalid_diff"

    let result = await viewer.graph.openComposerSourceCommentAsync(comment.id, tabID: viewer.tabID)

    guard case .unavailable(let unavailable) = result else {
      return XCTFail("Expected unavailable, got \(result)")
    }
    XCTAssertEqual(unavailable.diagnosticCode, "invalid_diff")
    XCTAssertTrue(viewer.diffPanes.isEmpty)
  }
}
