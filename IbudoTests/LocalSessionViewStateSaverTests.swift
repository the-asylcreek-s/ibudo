import Foundation
import IbudoAppShell
import IbudoCore
import IbudoDiagnostics
import IbudoDiffRuntime
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@MainActor
final class LocalSessionViewStateSaverTests: XCTestCase {
  func testOwnerAndViewerSaveIndependentHintsWithoutReplace() async throws {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let transport = SessionPersistenceTransport(replies: [
      .layout("initial", ServerSessionSnapshot(rows: rows))
    ])
    let ownerRoot = root()
    let viewerRoot = root()
    let ownerScheduler = TestSessionPersistenceScheduler()
    let viewerScheduler = TestSessionPersistenceScheduler()
    let owner = try makeOwner(
      rows, transport: transport, root: ownerRoot, scheduler: ownerScheduler)
    let viewer = try await makeViewer(transport, root: viewerRoot, scheduler: viewerScheduler)
    defer { viewer.retire() }

    let focus = ActionRequest(
      id: "pane.focus",
      payload: [
        "workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-b"),
      ])
    let focused = owner.actionDispatcher.dispatch(focus, context: owner.currentActionContext())
    guard case .succeeded = focused else { return XCTFail("Owner focus failed") }
    owner.postDispatchObserver?(focus, focused)
    let select = ActionRequest(
      id: "workspace_tab.select", payload: ["workspace_tab_id": .string("tab-b")])
    guard case .succeeded = viewer.dispatch(select) else {
      return XCTFail("Viewer selection failed")
    }

    ownerScheduler.runScheduled()
    viewerScheduler.runScheduled()
    let ownerState = try savedState(ownerRoot, id: transport.identity.serverID)
    let viewerState = try savedState(viewerRoot, id: transport.identity.serverID)
    XCTAssertEqual(ownerState.tabs["tab-a"]?.selectedPaneID, "pane-b")
    XCTAssertEqual(viewerState.tabs["tab-a"]?.selectedPaneID, "pane-a")
    XCTAssertEqual(ownerState.workspaces["base"]?.selectedTabID, "tab-a")
    XCTAssertEqual(viewerState.workspaces["base"]?.selectedTabID, "tab-b")
    let replacements = await transport.submissions.filter { $0.method == "replace" }
    XCTAssertTrue(replacements.isEmpty)
  }

  func testRapidChangesWriteLatestHintsOnce() throws {
    let transport = SessionPersistenceTransport(replies: [])
    let scheduler = TestSessionPersistenceScheduler()
    let root = root()
    let viewState = SessionViewStateStore(root: root, serverID: transport.identity.serverID)
    let rows = try SessionRestoreFixture.validTwoTabRows()
    _ = viewState.load(rows)
    var projected = SessionViewStateRows.extract(rows)
    var reads = 0
    viewState.bind(scheduler: scheduler) {
      reads += 1
      return projected
    }

    viewState.markDirty()
    projected.windows[SessionRestoreFixture.windowID]?.isMiniaturized = true
    viewState.markDirty()
    projected.windows[SessionRestoreFixture.windowID]?.isMiniaturized = false
    projected.windows[SessionRestoreFixture.windowID]?.isFullscreen = false
    viewState.markDirty()
    projected.windows[SessionRestoreFixture.windowID]?.isFullscreen = true
    XCTAssertEqual(reads, 0)

    scheduler.runScheduled()
    viewState.flush()
    XCTAssertEqual(reads, 1)
    let window = try savedState(root, id: transport.identity.serverID).windows[
      SessionRestoreFixture.windowID]
    XCTAssertEqual(window?.isMiniaturized, false)
    XCTAssertEqual(window?.isFullscreen, true)
  }

  func testSuspendFlushesBeforeReload() async throws {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let transport = SessionPersistenceTransport(replies: [
      .layout("initial", ServerSessionSnapshot(rows: rows)),
      .layout("reloaded", ServerSessionSnapshot(rows: rows)),
    ])
    let root = root()
    let scheduler = TestSessionPersistenceScheduler()
    let viewer = try await makeViewer(transport, root: root, scheduler: scheduler)
    defer { viewer.retire() }
    let tab = ActionRequest(
      id: "workspace_tab.select", payload: ["workspace_tab_id": .string("tab-b")])
    guard case .succeeded = viewer.dispatch(tab) else { return XCTFail("Viewer selection failed") }

    viewer.suspend()

    let state = try savedState(root, id: transport.identity.serverID)
    XCTAssertEqual(state.workspaces["base"]?.selectedTabID, "tab-b")
    let reloaded = try await makeViewer(
      transport, root: root, scheduler: TestSessionPersistenceScheduler())
    defer { reloaded.retire() }
    XCTAssertEqual(reloaded.workspaceStore.selectedTabStore.selectedTabID, "tab-b")
    scheduler.runScheduled()
  }

  func testQuitFlushesCommittedDiffHintsOnBothGraphs() async throws {
    let request = RuntimeLaunchBootstrapDiffRendererTests.renderRequest(paneID: "pane-a")
    let rows = try SessionRestoreFixture.rows(
      tabs: [SessionRestoreFixture.tabPayload(id: "tab-a", focusedPaneID: "pane-a")],
      panes: [SessionPanePayloadV1(tabID: "tab-a", pane: request.paneContent)],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-a", paneIDs: ["pane-a"], slotIDs: ["slot-a"])
      ])
    let transport = SessionPersistenceTransport(replies: [
      .layout("initial", ServerSessionSnapshot(rows: rows))
    ])
    let ownerRoot = root()
    let viewerRoot = root()
    let provider = DiffRendererFixtureProvider(
      document: RuntimeLaunchBootstrapDiffRendererTests.documentWithAnchors())
    let ownerSessions = DiffRendererFixtureSessionFactory()
    let owner = try makeOwner(
      rows, transport: transport, root: ownerRoot, scheduler: TestSessionPersistenceScheduler(),
      diffSessionFactory: ownerSessions, diffProvider: provider)
    let viewer = try await makeViewer(
      transport, root: viewerRoot, scheduler: TestSessionPersistenceScheduler(),
      methods: Array(ForwardedGitRuntime.requiredMethods))
    defer { viewer.retire() }
    viewer.isDisplayed = true
    let git = try XCTUnwrap(viewer.git)
    _ = git.diff
    let viewerSessions = DiffRendererFixtureSessionFactory()
    git.diff = DiffRuntimeCoordinator(
      workspaceStore: viewer.workspaceStore,
      runtimeStore: DiffRendererRuntimeStore { paneID in
        DiffRendererRuntimeHandle(
          paneID: paneID, sessionFactory: viewerSessions, documentProvider: provider)
      },
      documentProviderFactory: { _ in provider },
      sessionPersistenceCoordinator: viewer.sessionPersistenceCoordinator)

    for (diff, sessions) in [
      (owner.diffRuntimeCoordinator, ownerSessions), (git.diff, viewerSessions),
    ] {
      _ = diff.paneContentRenderer(claimPaneFocus: { _ in true })(request)
      try await eventually { diff.state(for: "pane-a") == .ready }
      sessions.session.latestRestoreHints = DiffRestoreHints(
        focusedTarget: DiffFocusedTargetAnchor(
          fileID: "file-1", hunkID: "hunk-1", lineID: "line-1"),
        selection: nil)
    }

    await owner.sessionLifecycleRuntimeCoordinator.applicationWillTerminate().value
    await viewer.finishSavingForAppTermination()
    for root in [ownerRoot, viewerRoot] {
      let state = try savedState(root, id: transport.identity.serverID)
      XCTAssertEqual(state.diffPanes["pane-a"]?.renderer.values["focused_file"], "file-1")
    }
  }

  func testResetCancelsPendingViewSave() async throws {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let scheduler = TestSessionPersistenceScheduler()
    let transport = SessionPersistenceTransport(replies: [
      .read("initial", terminal: "pane"), .mutation("reset"),
    ])
    let root = root()
    let owner = try makeOwner(rows, transport: transport, root: root, scheduler: scheduler)
    let coordinator = try XCTUnwrap(owner.sessionPersistenceCoordinator)
    _ = owner.workspaceStore.selectedTabStore.selectTab("tab-b")
    coordinator.markViewStateDirty()
    await transport.pauseNextSubmit(for: "reset")
    let reset = Task { try await coordinator.resetServerSessionRestore() }
    await transport.waitForFirstSubmit()
    scheduler.runScheduled()
    let duringReset = Result { try savedState(root, id: transport.identity.serverID) }
    await transport.resumeFirstSubmit()
    try await reset.value
    scheduler.runScheduled()

    XCTAssertEqual(try duringReset.get().workspaces["base"]?.selectedTabID, "tab-a")

    let cleared = try savedState(root, id: transport.identity.serverID)
    XCTAssertTrue(cleared.windows.isEmpty)
    XCTAssertTrue(cleared.tabs.isEmpty)
  }

  func testChangeDuringResetIsSavedWhenItEnds() throws {
    let scheduler = TestSessionPersistenceScheduler()
    let root = root()
    let viewState = SessionViewStateStore(root: root, serverID: "server")
    let fresh = SessionViewStateRows.extract(try SessionRestoreFixture.validTwoTabRows())
    viewState.bind(scheduler: scheduler) { fresh }

    viewState.pauseForReset()
    viewState.clearAfterReset()
    // The fresh session is installed before the reset ends.
    viewState.markDirty()
    viewState.resumeAfterReset()
    scheduler.runScheduled()

    XCTAssertEqual(try savedState(root, id: "server").workspaces["base"]?.selectedTabID, "tab-a")
  }

  private func root() -> URL {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    return root
  }

  private func savedState(_ root: URL, id: String) throws -> SessionViewState {
    let key = id.utf8.map { String(format: "%02x", $0) }.joined()
    let file = root.appendingPathComponent("session-view-state/\(key).json")
    return try JSONDecoder().decode(SessionViewState.self, from: Data(contentsOf: file))
  }

  private func makeOwner(
    _ rows: SessionRowSnapshot, transport: SessionPersistenceTransport, root: URL,
    scheduler: TestSessionPersistenceScheduler,
    diffSessionFactory: DiffRendererFixtureSessionFactory? = nil,
    diffProvider: DiffRendererFixtureProvider? = nil
  ) throws -> IbudoRuntime {
    let database = try StorageTestFixture.migratedDatabase()
    let viewState = SessionViewStateStore(root: root, serverID: transport.identity.serverID)
    let writer = ServerSessionPersistence(
      service: ServerSessionService(
        client: ServerServiceClient(transport: transport), identity: transport.identity),
      revision: "initial", owner: .local(clientDatabase: database), viewState: viewState,
      committedRows: rows)
    return try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/nonexistent/ibudo-view-state.sock"),
      filesServices: .localFixture, configuration: nil, database: database,
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
        from: viewState.load(rows)),
      serverSessionPersistence: writer,
      windowMetadataProvider: { .init(windowID: SessionRestoreFixture.windowID) },
      sessionPersistenceScheduler: scheduler,
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingSessionRestoreTerminalAdapter() },
      diffSessionFactory: diffSessionFactory, diffDocumentProvider: diffProvider)
  }

  private func makeViewer(
    _ transport: SessionPersistenceTransport, root: URL, scheduler: TestSessionPersistenceScheduler,
    methods: [String] = []
  ) async throws -> ForwardedWorkspaceGraph {
    let loaded = try await RemoteServersRuntimeTests.load(
      transport, epoch: transport.identity.epoch, methods: methods)
    return try ForwardedWorkspaceGraph(
      handshake: loaded.handshake, service: loaded.service, layout: loaded.layout.value,
      viewStateRoot: root, configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: RecordingClosePolicyTerminalRuntimeAdapter(),
      onWriteFailure: { _ in XCTFail("Unexpected replace failure") },
      onReconnect: {}, sessionPersistenceScheduler: scheduler)
  }
}
