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

  func testFlushWritesPendingChangeWhenSavesRunInBackground() throws {
    let scheduler = BackgroundSessionPersistenceScheduler()
    let root = root()
    let viewState = SessionViewStateStore(root: root, serverID: "server")
    let rows = try SessionRestoreFixture.validTwoTabRows()
    _ = viewState.load(rows)
    var projected = SessionViewStateRows.extract(rows)
    viewState.bind(scheduler: scheduler) { projected }

    projected.workspaces["base"]?.selectedTabID = "tab-b"
    viewState.markDirty()
    // The quit path must not wait for the debounce, and must not leave the write behind.
    viewState.flush()

    XCTAssertEqual(try savedState(root, id: "server").workspaces["base"]?.selectedTabID, "tab-b")
    scheduler.runScheduled()
    projected.workspaces["base"]?.selectedTabID = "tab-a"
    viewState.markDirty()
    scheduler.runScheduled()
    viewState.flush()
    XCTAssertEqual(try savedState(root, id: "server").workspaces["base"]?.selectedTabID, "tab-a")
  }

  func testSchedulersSaveInTheBackgroundOnlyWhenTheyAskTo() {
    XCTAssertTrue(SessionPersistenceDispatchScheduler().savesInBackground)
    XCTAssertFalse(TestSessionPersistenceScheduler().savesInBackground)
    XCTAssertEqual(SessionViewStateStore.saveDelay, 0.35)
  }

  func testDirectProjectionMatchesTheRowRoundTripByteForByte() throws {
    let store = try Self.richWorkspaceStore()
    let projection = SessionSnapshotProjection()
    let metadata = SessionWindowMetadata(
      frame: SessionWindowFramePayloadV1(x: 10.5, y: 20, width: 800, height: 600.25),
      isMiniaturized: false, isFullscreen: true)
    let now = Date(timeIntervalSince1970: 99)

    var viaRows = SessionViewStateRows.extract(
      try projection.snapshot(
        from: store, selectedWindowID: "main-window", windowMetadata: metadata, now: now))
    viaRows.windows["main-window"]?.legacySelectedTabID =
      viaRows.workspaces[WorkspaceStore.defaultWorkspaceID.rawValue]?.selectedTabID
    let direct = projection.viewState(
      from: store, selectedWindowID: "main-window", windowMetadata: metadata)

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    XCTAssertEqual(try encoder.encode(direct), try encoder.encode(viaRows))
    // The fixture must exercise every table the projection fills in.
    XCTAssertFalse(direct.previews.isEmpty)
    XCTAssertFalse(direct.diffPanes.isEmpty)
    XCTAssertEqual(direct.browsers.keys.sorted(), ["pane-browser"])
    XCTAssertNotNil(direct.layouts["tab-r1"])
    XCTAssertNil(direct.layouts["tab-r2"])
    XCTAssertEqual(direct.tabs.count, 3)
    XCTAssertEqual(direct.windows["main-window"]?.selectedWorkspaceID, "workspace-r")
    XCTAssertEqual(direct.layouts["tab-r1"]?.geometry?.capturedAt, Date(timeIntervalSince1970: 123))
  }

  /// base (default tab), then "workspace-r" with a split tab holding a terminal, a file preview
  /// and a Diff pane, a tab whose browser pane has a URL, and a tab whose layout lost a pane.
  static func richWorkspaceStore() throws -> WorkspaceStore {
    let created = Date(timeIntervalSince1970: 5)
    func slot(_ id: PaneSlotID, _ contents: [PaneContentID]) -> PaneSlotRecord {
      PaneSlotRecord(
        id: id, contentIDs: contents, selectedContentID: contents.last, createdAt: created,
        updatedAt: created)
    }
    func tab(
      _ id: WorkspaceTabID, panes: [PaneContentRecord], layout: WorkspaceTabLayoutState,
      selected: PaneContentID
    ) -> WorkspaceTabRecord {
      WorkspaceTabRecord(
        id: id, displayIndex: 1, fallbackTitle: "Tab", layoutState: layout, paneContents: panes,
        composerState: ComposerTabState(),
        sidebarState: RightSidebarTabState(activeMode: .git, isVisible: true, modeWidths: [.git: 300]),
        focusState: WorkspaceTabFocusState(
          selectedPaneContentID: selected, lastFocusedTerminalLikePaneContentID: "pane-term",
          focusHistory: [selected, "pane-term"]),
        maximizedPaneContentID: nil, createdAt: created, updatedAt: created)
    }
    let terminal = PaneContentRecord(
      id: "pane-term", displayIndex: 1, kind: .terminal,
      terminalContext: TerminalPaneContext(
        requestedCWD: "/repo", reportedCWD: "/repo/a",
        titleMetadata: TerminalTitleMetadata(programTitle: "zsh", lastReportedTitle: "zsh"),
        shellIntegrationStatus: .requested, environmentOverrides: [:]),
      fallbackTitle: "Terminal 1")
    let preview = PaneContentRecord(
      id: "pane-preview", displayIndex: 2, kind: .filePreview,
      filePreviewContext: FilePreviewPaneContext(
        location: try LocalFileLocation(path: "/repo/README.md", rootPath: "/repo"), mode: .text,
        scroll: FilePreviewScrollPosition(line: 12, column: 4, verticalOffset: 32.5),
        selection: FilePreviewSelection(start: 3, end: 9)),
      fallbackTitle: "README.md")
    let diff = PaneContentRecord(
      id: "pane-diff", displayIndex: 3, kind: .diff,
      diffContext: DiffPaneContext(
        repoRoot: "/repo", sourceWorkspaceID: "workspace-r", sourceWorkspaceTabID: "tab-r1",
        sourcePaneContentID: "pane-term", selectedFile: "Sources/App.swift",
        rendererRestoreState: DiffPaneRendererRestoreState(values: ["scroll": "40"])),
      fallbackTitle: "Diff")
    let browser = PaneContentRecord(
      id: "pane-browser", displayIndex: 1, kind: .browser,
      browserContext: BrowserPaneContext(
        currentURL: try XCTUnwrap(URL(string: "https://example.com/docs")),
        profileID: try BrowserProfileID("work")),
      fallbackTitle: "Browser")
    let splitLayout = WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1", axis: .horizontal, ratio: 0.5, first: .leaf(slotID: "slot-a"),
          second: .split(
            SerializedSplitLayoutBranch(
              id: "split-2", axis: .vertical, ratio: 0.4, first: .leaf(slotID: "slot-b"),
              second: .leaf(slotID: "slot-c"))))),
      selectedSlotID: "slot-b",
      slotRecords: [
        slot("slot-a", ["pane-term"]), slot("slot-b", ["pane-preview"]), slot("slot-c", ["pane-diff"]),
      ],
      lastGeometrySnapshot: LayoutGeometrySnapshot(
        frames: [LayoutFrame(slotID: "slot-a", x: 0, y: 0, width: 400.5, height: 300)],
        capturedAt: Date(timeIntervalSince1970: 123.75)))
    // This layout names a pane the tab does not have, so it must not restore.
    let brokenLayout = WorkspaceTabLayoutState(
      root: .leaf(slotID: "slot-x"), selectedSlotID: "slot-x",
      slotRecords: [slot("slot-x", ["pane-browser", "pane-ghost"])])
    let store = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"), defaultTerminalCWD: "/repo",
      now: Date(timeIntervalSince1970: 10))
    let first = tab(
      "tab-r1", panes: [terminal, preview, diff], layout: splitLayout, selected: "pane-preview")
    let second = tab(
      "tab-r2", panes: [browser], layout: brokenLayout, selected: "pane-browser")
    XCTAssertTrue(
      store.addSessionWorkspace(
        RestoredWorkspaceRecord(
          id: "workspace-r", displayIndex: 2, name: "Rich", isDefault: false,
          selectedTabID: "tab-r2", tabs: [first, second], createdAt: created, updatedAt: created)))
    XCTAssertEqual(store.selectWorkspace("workspace-r"), .selected("workspace-r"))
    return store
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

@MainActor
private final class BackgroundSessionPersistenceScheduler: SessionPersistenceScheduling {
  private let inner = TestSessionPersistenceScheduler()
  var savesInBackground: Bool { true }

  func schedule(after delay: TimeInterval, _ operation: @escaping @MainActor () -> Void)
    -> SessionPersistenceScheduledWork
  {
    inner.schedule(after: delay, operation)
  }

  func runScheduled() { inner.runScheduled() }
}
