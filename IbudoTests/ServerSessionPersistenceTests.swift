import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@MainActor
final class ServerSessionPersistenceTests: XCTestCase {
  func testWindowResizeDoesNotReplaceUnchangedLayout() async throws {
    let transport = SessionPersistenceTransport(replies: [.mutation("second")])
    let database = try StorageTestFixture.migratedDatabase()
    let root = makeViewStateRoot()
    let viewState = SessionViewStateStore(root: root, serverID: transport.identity.serverID)
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
      from: viewState.load(rows))
    let writer = try makeWriter(transport, database: database, viewState: viewState)
    let scheduler = TestSessionPersistenceScheduler()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/nonexistent/session-resize-ibudo-test.sock"),
      filesServices: .localFixture, configuration: nil, database: database,
      restorePlan: plan, serverSessionPersistence: writer,
      sessionPersistenceScheduler: scheduler,
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingSessionRestoreTerminalAdapter() })
    var geometryCallbacks = 0
    let coordinator = try XCTUnwrap(runtime.sessionPersistenceCoordinator)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceStore.selectedTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      onSessionLayoutChanged: {
        geometryCallbacks += 1
        runtime.recordObservedSessionLayoutMutation(reason: "pane.layout.geometry")
      })
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    surface.controller.setContainerFrame(.init(x: 0, y: 0, width: 960, height: 640))
    surface.splitTabBar(surface.controller, didChangeGeometry: surface.controller.layoutSnapshot())
    XCTAssertEqual(geometryCallbacks, 0)
    coordinator.recordObservedLayoutMutation(reason: "pane.layout.geometry")
    XCTAssertFalse(coordinator.hasPendingDebouncedWrite)
    scheduler.runScheduled()
    try await writer.finishSaving()
    let submissions = await transport.submissions
    XCTAssertTrue(submissions.isEmpty)
  }

  func testRestoredWorkspacesUseTheExplicitLocalConnection() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let source = try makeWriter(SessionPersistenceTransport(replies: []), database: database)
    let localServer = LocalServerService(socketPath: "/nonexistent/other-ibudo-test.sock")
    let plan = try RuntimeLaunchBootstrapSessionRestoreTests.plannedRestore(
      restoreOnStartup: .lastSession)
    let adapter = RecordingSessionRestoreTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: localServer, filesServices: .localFixture, configuration: nil, database: database,
      restorePlan: plan, serverSessionPersistence: source,
      terminalRuntimeAdapterFactory: { _, _, _ in adapter })

    XCTAssertTrue(runtime.localServer === localServer)
    XCTAssertEqual(adapter.prepareRequests.map(\.workspaceTabID), ["tab-a", "tab-a", "tab-b"])
  }

  func testCoalescesPendingCapturesUsingTheLastAcknowledgedRevision() async throws {
    let transport = SessionPersistenceTransport(
      replies: [.mutation("second"), .mutation("third")], pauseFirstSubmit: true)
    let writer = try makeWriter(transport)
    XCTAssertTrue(writer.enqueue(rows("first")) { _ in })
    await transport.waitForFirstSubmit()
    XCTAssertTrue(writer.enqueue(rows("superseded")) { _ in })
    XCTAssertTrue(writer.enqueue(rows("latest")) { _ in })
    await transport.resumeFirstSubmit()
    try await writer.finishSaving()
    let submissions = await transport.submissions
    XCTAssertEqual(submissions.map(\.revision), ["first", "second"])
    XCTAssertEqual(submissions.map(\.windowPayload), ["first", "latest"])
    XCTAssertFalse(writer.failed)
  }

  func testConflictFreezesQueuedWritesWithoutReadingANewRevision() async throws {
    let transport = SessionPersistenceTransport(replies: [.conflict], pauseFirstSubmit: true)
    let writer = try makeWriter(transport)
    XCTAssertTrue(writer.enqueue(rows("first")) { _ in })
    await transport.waitForFirstSubmit()
    var failures = 0
    XCTAssertTrue(writer.enqueue(rows("pending")) { result in
      if case .failure = result { failures += 1 }
    })
    await transport.resumeFirstSubmit()
    try await writer.finishSaving()
    XCTAssertTrue(writer.failed)
    XCTAssertFalse(writer.enqueue(rows("later")) { result in
      if case .failure = result { failures += 1 }
    })
    XCTAssertEqual(failures, 2)
    let methods = await transport.submissions.map(\.method)
    XCTAssertEqual(methods, ["replace"])
  }

  func testPendingCompletionsFollowTheNewerSaveOrFailWhenDroppedByReset() async throws {
    for reset in [false, true] {
      let replies: [SessionPersistenceTransport.Reply] = reset
        ? [.mutation("second"), .read("second", terminal: "pane"), .mutation("reset")]
        : [.mutation("second"), .mutation("third")]
      let transport = SessionPersistenceTransport(replies: replies, pauseFirstSubmit: true)
      let writer = try makeWriter(transport)
      XCTAssertTrue(writer.enqueue(rows("first")) { _ in })
      await transport.waitForFirstSubmit()

      var successes: [Bool] = []
      let completed = expectation(description: "Both pending completions are delivered")
      completed.expectedFulfillmentCount = 2
      completed.assertForOverFulfill = true
      for payload in ["superseded", "latest"] {
        XCTAssertTrue(writer.enqueue(rows(payload)) { result in
          successes.append((try? result.get()) != nil)
          completed.fulfill()
        })
      }

      if reset {
        let resetTask = Task { try await writer.reset() }
        await fulfillment(of: [completed], timeout: 2)
        await transport.resumeFirstSubmit()
        try await resetTask.value
      } else {
        XCTAssertTrue(successes.isEmpty)
        await transport.resumeFirstSubmit()
        try await writer.finishSaving()
        await fulfillment(of: [completed], timeout: 2)
      }

      XCTAssertEqual(successes, [!reset, !reset])
      let submissions = await transport.submissions
      XCTAssertEqual(submissions.map(\.method), reset ? ["replace", "read", "reset"] : ["replace", "replace"])
      XCTAssertEqual(submissions.compactMap(\.windowPayload), reset ? ["first"] : ["first", "latest"])
    }
  }

  func testResetReadsAndDerivesKeysAgainAfterOneConflict() async throws {
    for rejected in [false, true] {
      let transport = SessionPersistenceTransport(
        replies: [
          .read("old", terminal: "older-pane"), .conflict,
          .read("new", terminal: "newer-pane"), rejected ? .conflict : .mutation("reset"),
        ])
      let root = makeViewStateRoot()
      let serverID = transport.identity.serverID
      let viewState = SessionViewStateStore(root: root, serverID: serverID)
      let legacy = try SessionRestoreFixture.validTwoTabRows()
      XCTAssertEqual(viewState.load(legacy), legacy)
      let writer = try makeWriter(transport, viewState: viewState)
      do {
        try await writer.reset()
        XCTAssertFalse(rejected)
      } catch ServerServiceError.remote("session_conflict", _) {
        XCTAssertTrue(rejected)
      }

      let submissions = await transport.submissions
      XCTAssertEqual(submissions.map(\.method), ["read", "reset", "read", "reset"])
      XCTAssertEqual(submissions.compactMap(\.revision), ["old", "new"])
      XCTAssertEqual(submissions.compactMap(\.resetTerminals), [["older-pane"], ["newer-pane"]])
      let reopened = SessionViewStateStore(root: root, serverID: serverID).load(legacy)
      let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
        from: reopened)
      XCTAssertEqual(plan.window?.isFullscreen, rejected)
      XCTAssertEqual(
        plan.workspaces.first?.tabs.first?.sidebarState.modeWidths[.git],
        rejected ? 320 : nil)
    }
  }

  func testConfirmedResetDispatchUsesTheServer() async throws {
    let transport = SessionPersistenceTransport(
      replies: [.read("current", terminal: "terminal"), .mutation("reset"), .mutation("new")])
    let database = try StorageTestFixture.migratedDatabase()
    let root = makeViewStateRoot()
    let serverID = transport.identity.serverID
    let viewState = SessionViewStateStore(root: root, serverID: serverID)
    let otherServer = SessionViewStateStore(root: root, serverID: "other")
    let legacy = try SessionRestoreFixture.validTwoTabRows()
    XCTAssertEqual(viewState.load(legacy), legacy)
    XCTAssertEqual(otherServer.load(legacy), legacy)

    let planner = SessionRestorePlanner(defaultTerminalCWD: "/repo")
    let restorePlan = try planner.plan(from: legacy)
    let writer = try makeWriter(transport, database: database, viewState: viewState)
    let adapter = RecordingSessionRestoreTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/nonexistent/session-source-ibudo-test.sock"),
      filesServices: .localFixture, configuration: nil, database: database,
      restorePlan: restorePlan, serverSessionPersistence: writer,
      terminalRuntimeAdapterFactory: { _, _, _ in adapter })
    let request = ActionRequest(id: "diagnostics.reset_session_restore")
    let dispatcher = runtime.commandRoutingRuntime.dispatcher
    let context = runtime.currentActionContext(focusedWindowID: "window")
    XCTAssertTrue(dispatcher.requiresAsyncDispatch(request))
    guard case .requiresConfirmation = try await dispatcher.dispatchAsync(
      request, context: context)
    else {
      return XCTFail("Reset requires confirmation")
    }
    let before = await transport.submissions
    XCTAssertTrue(before.isEmpty)
    let result = try await dispatcher.dispatchAsync(
      request, context: context, confirmation: .confirmed("reset-session-restore"))
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: request.id)))
    let after = await transport.submissions
    XCTAssertEqual(after.map(\.method), ["read", "reset"])
    XCTAssertEqual(after.last?.resetTerminals, ["terminal"])

    assertDispatch(ActionRequest(id: "workspace_tab.select", payload: [
      "workspace_tab_id": .string("tab-b"),
    ]), to: runtime)

    let resetPlan = try planner.plan(
      from: SessionViewStateStore(root: root, serverID: serverID).load(legacy))
    let otherPlan = try planner.plan(
      from: SessionViewStateStore(root: root, serverID: "other").load(legacy))
    XCTAssertNil(resetPlan.window?.frame)
    XCTAssertEqual(
      resetPlan.workspaces.first?.tabs.first?.sidebarState, RightSidebarTabState())
    XCTAssertEqual(resetPlan.workspaces.first?.selectedTabID, "tab-a")
    XCTAssertEqual(otherPlan, restorePlan)
    let afterSelection = await transport.submissions
    XCTAssertEqual(afterSelection.map(\.method), ["read", "reset"])

    XCTAssertTrue(writer.enqueue(try SessionRestoreFixture.settingPaneTitle("New", paneID: "pane-b", in: legacy)) { _ in })
    try await writer.finishSaving()
    let afterRename = await transport.submissions
    XCTAssertEqual(afterRename.map(\.method), ["read", "reset", "replace"])
    XCTAssertEqual(afterRename.last?.revision, "reset")
  }

  func testAppRootsKeepSeparateWorkspaceAndTabSelectionOnTheSameLayout() async throws {
    let root = makeViewStateRoot()
    let firstRoot = root.appendingPathComponent("first")
    let secondRoot = root.appendingPathComponent("second")
    let transport = SessionPersistenceTransport(replies: [])
    let serverID = transport.identity.serverID
    let first = SessionViewStateStore(root: firstRoot, serverID: serverID)
    let second = SessionViewStateStore(root: secondRoot, serverID: serverID)
    let store = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"), defaultTerminalCWD: "/repo")
    let baseTab = store.selectedTabStore.selectedTabID
    _ = store.selectedTabStore.createTab()
    let alternateTab = store.selectedTabStore.selectedTabID
    _ = store.selectedTabStore.selectTab(baseTab)
    _ = store.createWorkspace(name: "Feature")
    let feature = store.selectedWorkspaceID
    _ = store.selectWorkspace(.init("base"))

    let projection = SessionSnapshotProjection()
    let legacy = try projection.snapshot(from: store, selectedWindowID: "window", now: Date())
    XCTAssertEqual(first.load(legacy), legacy)
    XCTAssertEqual(second.load(legacy), legacy)

    _ = store.selectedTabStore.selectTab(alternateTab)
    _ = store.selectWorkspace(feature)
    let writer = try makeWriter(transport, viewState: first)
    writer.seedSharedBaseline(legacy)
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: nil, serverSessionPersistence: writer,
      writeSnapshotProvider: { .init(workspaceStore: store) },
      actionRegistry: try ActionRegistry(descriptors: []), windowMetadataProvider: { .init(windowID: "window") })
    coordinator.markViewStateDirty()
    first.flush()
    try await writer.finishSaving()
    XCTAssertFalse(writer.failed)
    let submissions = await transport.submissions
    XCTAssertTrue(submissions.isEmpty)

    let planner = SessionRestorePlanner(defaultTerminalCWD: "/repo")
    let reopenedFirst = try planner.plan(
      from: SessionViewStateStore(root: firstRoot, serverID: serverID).load(legacy))
    let reopenedSecond = try planner.plan(
      from: SessionViewStateStore(root: secondRoot, serverID: serverID).load(legacy))
    XCTAssertEqual(reopenedFirst.selectedWorkspaceID, feature)
    XCTAssertEqual(reopenedFirst.workspaces.first?.selectedTabID, alternateTab)
    XCTAssertEqual(reopenedSecond.selectedWorkspaceID, .init("base"))
    XCTAssertEqual(reopenedSecond.workspaces.first?.selectedTabID, baseTab)
  }

  func testViewCapturesStayLocalAndASharedEditSendsOneStrippedReplacement() async throws {
    let transport = SessionPersistenceTransport(replies: [.mutation("second")])
    let root = makeViewStateRoot()
    let serverID = transport.identity.serverID
    let viewState = SessionViewStateStore(root: root, serverID: serverID)
    let database = try StorageTestFixture.migratedDatabase()
    let writer = try makeWriter(transport, database: database, viewState: viewState)
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/repo")
    var legacy = try SessionRestoreFixture.validTwoTabRows()
    let feature = try SessionRestoreFixture.rows(
      workspaceRows: [SessionRestoreFixture.workspaceRow(
        id: "feature", position: 2, name: "Feature", selectedTabID: "tab-feature")],
      tabs: [SessionRestoreFixture.tabPayload(id: "tab-feature")],
      tabWorkspaceIDs: ["feature"],
      panes: [SessionRestoreFixture.panePayload(id: "pane-feature", tabID: "tab-feature")],
      layouts: [SessionRestoreFixture.layoutPayload(
        tabID: "tab-feature", paneIDs: ["pane-feature"], slotIDs: ["slot-feature"])])
    legacy.workspaces += feature.workspaces
    legacy.workspaceTabs += feature.workspaceTabs
    legacy.paneTabs += feature.paneTabs
    legacy.layoutSnapshots += feature.layoutSnapshots
    let restorePlan = try planner.plan(from: viewState.load(legacy))
    var metadata = SessionWindowMetadata()
    let scheduler = TestSessionPersistenceScheduler()
    let adapter = RecordingSessionRestoreTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/nonexistent/session-source-ibudo-test.sock"),
      filesServices: .localFixture, configuration: nil, database: database,
      restorePlan: restorePlan, serverSessionPersistence: writer,
      windowMetadataProvider: {
        SessionPersistenceWindowSnapshotContext(windowID: SessionRestoreFixture.windowID,
          metadata: metadata)
      },
      sessionPersistenceScheduler: scheduler,
      terminalRuntimeAdapterFactory: { _, _, _ in adapter })
    let coordinator = try XCTUnwrap(runtime.sessionPersistenceCoordinator)

    let actions: [(ActionID, [String: ActionPayload])] = [
      ("workspace.select", ["workspace_id": .string("feature")]),
      ("workspace.select", ["workspace_id": .string("base")]),
      ("workspace_tab.select", ["workspace_tab_id": .string("tab-b")]),
      ("workspace_tab.select", ["workspace_tab_id": .string("tab-a")]),
      ("pane.focus", ["workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-b")]),
    ]
    for (id, payload) in actions {
      assertDispatch(ActionRequest(id: id, payload: payload), to: runtime)
      scheduler.runScheduled()
      let submissions = await transport.submissions
      XCTAssertTrue(submissions.isEmpty, "Unexpected shared replacement for \(id)")
    }

    let frame = SessionWindowFramePayloadV1(x: 50, y: 60, width: 1000, height: 800)
    metadata.frame = frame
    coordinator.recordLocalViewMutation(reason: "window.metadata")
    scheduler.runScheduled()
    let beforeRename = await transport.submissions
    XCTAssertTrue(beforeRename.isEmpty)

    let reopened = try planner.plan(
      from: SessionViewStateStore(root: root, serverID: serverID).load(legacy))
    XCTAssertEqual(reopened.window?.frame, CGRect(x: 50, y: 60, width: 1000, height: 800))
    XCTAssertEqual(
      reopened.workspaces.first?.tabs.first?.focusState.selectedPaneContentID, "pane-b")

    _ = runtime.workspaceStore.renameWorkspace("feature", name: "Renamed")
    runtime.sessionPersistenceCoordinator?.scheduleWrite(reason: "test_shared_edit")
    try await writer.finishSaving()
    let afterRename = await transport.submissions
    XCTAssertEqual(afterRename.map(\.method), ["replace"])
    let shared = try XCTUnwrap(afterRename.first?.snapshot).storageRows
    let sharedPlan = try planner.plan(from: shared)
    XCTAssertEqual(shared.workspaceTabs.count, legacy.workspaceTabs.count)
    XCTAssertNil(sharedPlan.window?.frame)
    let sharedTab = try XCTUnwrap(shared.workspaceTabs.first)
    XCTAssertFalse(sharedTab.payload.contains("selectedPaneContentID"))
    XCTAssertFalse(try XCTUnwrap(shared.layoutSnapshots.first).payload.contains("selectedSlotID"))
  }

  func testQuitFlushSendsRevertAfterInflightSharedChange() async throws {
    let transport = SessionPersistenceTransport(
      replies: [.mutation("second"), .mutation("third")], pauseFirstSubmit: true)
    let root = makeViewStateRoot()
    let viewState = SessionViewStateStore(root: root, serverID: transport.identity.serverID)
    let store = WorkspaceStore(defaultTerminalCWD: "/repo")
    _ = store.createWorkspace(name: "Original")
    let feature = store.selectedWorkspaceID
    let original = try SessionSnapshotProjection().snapshot(
      from: store, selectedWindowID: "main-window", now: Date())
    XCTAssertEqual(viewState.load(original), original)
    let writer = try makeWriter(transport, viewState: viewState)
    writer.seedSharedBaseline(original)
    let coordinator = SessionPersistenceCoordinator(
      sessionStore: nil, serverSessionPersistence: writer,
      writeSnapshotProvider: { SessionPersistenceWriteSnapshot(workspaceStore: store) },
      actionRegistry: try ActionRegistry(descriptors: []))

    _ = store.renameWorkspace(feature, name: "Changed")
    XCTAssertTrue(coordinator.writeNow(reason: "rename"))
    await transport.waitForFirstSubmit()
    _ = store.renameWorkspace(feature, name: "Original")
    coordinator.flushForAppTermination()
    await transport.resumeFirstSubmit()
    try await writer.finishSaving()

    let submissions = await transport.submissions
    XCTAssertEqual(submissions.map(\.revision), ["first", "second"])
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/repo")
    let names = try submissions.map {
      try planner.plan(
        from: XCTUnwrap($0.snapshot).storageRows
      ).workspaces.last?.name
    }
    XCTAssertEqual(names, ["Changed", "Original"])
  }

  func testFailedImportKeepsLegacyRowsInSharedReplacements() async throws {
    let transport = SessionPersistenceTransport(replies: [.mutation("second")])
    let root = makeViewStateRoot()
    try Data("not a directory".utf8).write(to: root)
    let viewState = SessionViewStateStore(root: root, serverID: transport.identity.serverID)
    let legacy = try SessionRestoreFixture.validTwoTabRows()
    XCTAssertEqual(viewState.load(legacy), legacy)

    let writer = try makeWriter(transport, viewState: viewState)
    XCTAssertTrue(writer.enqueue(legacy) { _ in })
    try await writer.finishSaving()

    let submissions = await transport.submissions
    XCTAssertEqual(submissions.map(\.method), ["replace"])
    XCTAssertEqual(submissions.first?.windowPayload, legacy.windows.first?.payload)
    XCTAssertFalse(writer.failed)
  }

  private func assertDispatch(
    _ request: ActionRequest, to runtime: IbudoRuntime,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let context = runtime.currentActionContext()
    let result = runtime.commandRoutingRuntime.dispatchSuppressingActionMediatedObservations(
      request
    ) {
      runtime.actionDispatcher.dispatch(request, context: context)
    }
    runtime.postDispatchObserver?(request, result)
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: request.id)),
      file: file, line: line)
  }

  private func makeViewStateRoot() -> URL {
    let root = URL.temporaryDirectory
      .appendingPathComponent("session-view-state-tests-\(UUID().uuidString)", isDirectory: true)
    addTeardownBlock {
      if FileManager.default.fileExists(atPath: root.path) {
        try FileManager.default.removeItem(at: root)
      }
    }
    return root
  }

  private func makeWriter(
    _ transport: SessionPersistenceTransport, database: AppDatabase? = nil,
    viewState: SessionViewStateStore? = nil
  ) throws
    -> ServerSessionPersistence
  {
    let database = try database ?? StorageTestFixture.migratedDatabase()
    return ServerSessionPersistence(
      service: ServerSessionService(
        client: ServerServiceClient(transport: transport), identity: transport.identity),
      revision: "first", owner: .local(clientDatabase: database),
      viewState: viewState)
  }

  private func rows(_ payload: String) -> SessionRowSnapshot {
    let now = Date()
    return SessionRowSnapshot(
      windows: [.init(id: "window", selectedWorkspaceID: "base", payload: payload, updatedAt: now)],
      workspaces: [.init(id: "base", windowID: "window", position: 0, payload: "{}", updatedAt: now)],
      workspaceTabs: [], paneTabs: [], layoutSnapshots: [], updatedAt: now)
  }
}

actor SessionPersistenceTransport: ServerServiceTransport {
  enum Reply: Sendable {
    case mutation(String, removedTabs: [String] = [])
    case read(String, terminal: String)
    case layout(
      String, ServerSessionSnapshot, resetTerminals: [String] = [], resetCounter: UInt64? = nil,
      terminalMetadata: [String: [String: String]]? = nil)
    case unavailable(String)
    case bootstrap
    case bootstrapTimeout
    case conflict

    var object: [String: Any] {
      switch self {
      case .mutation(let revision, let removedTabs):
        ["sessionRevision": revision, "removedTabs": removedTabs.map {
          ["workspaceID": "base", "tabID": $0]
        }]
      case .read(let revision, let terminal):
        ["sessionRevision": revision, "resetTerminals": [], "snapshot": [
          "windows": [], "workspaces": [], "workspaceTabs": [], "layoutSnapshots": [],
          "paneTabs": [["id": terminal, "workspaceTabID": "tab", "position": 0,
                        "kind": "terminal", "payload": "{}", "updatedAt": ""]],
        ]]
      case .layout, .unavailable, .conflict, .bootstrap, .bootstrapTimeout: [:]
      }
    }

    func encoded() throws -> Data {
      if case .layout(let revision, let snapshot, let resetTerminals, let resetCounter, let terminalMetadata) = self {
        return try JSONEncoder().encode(LayoutReply(
          sessionRevision: revision, snapshot: snapshot, resetTerminals: resetTerminals,
          lineage: resetCounter.map { LayoutReply.Lineage(resetCounter: $0) },
          terminalMetadata: terminalMetadata))
      }
      return try JSONSerialization.data(withJSONObject: object)
    }

    var error: String? {
      switch self {
      case .conflict: "session_conflict"
      case .unavailable(let code): code
      default: nil
      }
    }

    private struct LayoutReply: Encodable {
      struct Lineage: Encodable {
        let databaseGeneration = "fixture-db"
        let resetCounter: UInt64
      }
      let sessionRevision: String
      let snapshot: ServerSessionSnapshot
      let resetTerminals: [String]
      let lineage: Lineage?
      let terminalMetadata: [String: [String: String]]?
    }
  }

  struct Submission: Sendable {
    let method: String
    let revision: String?
    let resetTerminals: [String]?
    let snapshot: ServerSessionSnapshot?
    let includeLineage: Bool?
    let removedTerminalIDs: [String]?
    var windowPayload: String? { snapshot?.windows.first?.payload }
  }

  private struct Exchange {
    let method: String
    var state = "staging"
    var input = Data()
    var output = Data()
    var failure: String?
    var revision: UInt64
  }

  let identity: ServerIdentity
  private let pauseFirstSubmit: Bool
  private let pauseSnippetRead: Bool
  private var replies: [Reply]
  private var sharedLayout: Reply?
  private(set) var submissions: [Submission] = []
  private var waitingForSubmit: CheckedContinuation<Void, Never>?
  private var firstSubmit: CheckedContinuation<Void, Never>?
  private var snippetTitle: String?
  private var panelProfile: SSHProfile?
  private(set) var snippetWrites: [String] = []
  private(set) var profileCreates: [String] = []
  private var snippetObservationStarted = false
  private var waitingForSnippetObservation: CheckedContinuation<Void, Never>?
  private var snippetListReleased = false
  private var exchanges: [String: Exchange] = [:]
  private var revision: UInt64 = 1
  private var replacementEpoch: String?
  private var terminalExitPolicy: TerminalLastPaneExitPolicy?
  private(set) var serverInfoFailures: [Error] = []
  private(set) var waits: [UInt64] = []
  private(set) var waitDomains: [[String]?] = []
  private var waiters: [String: CheckedContinuation<UInt64, Error>] = [:]
  private var nextPausedPageMethod: String?
  private var nextPausedSubmitMethod: String?
  private var sessionBeginFailures: [String: ServerServiceError] = [:]
  private var pausedPage: CheckedContinuation<Void, Never>?
  private var publishOwnWrite = false
  private(set) var sharedCommitCount = 0
  private var holdsSharedReplaces = false

  func holdSharedReplaces() { holdsSharedReplaces = true }
  func releaseSharedReplaces() { holdsSharedReplaces = false }

  func shareLayout(_ snapshot: ServerSessionSnapshot, revision: String) {
    replies.removeAll()
    sharedLayout = .layout(revision, snapshot, resetCounter: 0)
  }
  private var loseReplaceReply = false
  private(set) var committedTerminalRemovals: [String] = []
  private(set) var recoveredReplaces = 0
  private(set) var pausedPageMethod: String?
  private(set) var didCancelWait = false
  var readPagePaused: Bool { pausedPageMethod == "read" }

  func pauseNextReadPage() { pauseNextPage(for: "read") }
  func resumeReadPage() { resumePage() }

  func pauseNextPage(for method: String) { nextPausedPageMethod = method }
  func pauseNextSubmit(for method: String) { nextPausedSubmitMethod = method }
  func resumePage() {
    pausedPage?.resume()
    pausedPage = nil
  }

  func wakeAfterNextWrite() { publishOwnWrite = true }

  func enqueueReply(_ reply: Reply) { replies.append(reply) }

  func closeResetTerminals(_ keys: [String]) {
    submissions.append(Submission(
      method: "close", revision: nil, resetTerminals: keys, snapshot: nil,
      includeLineage: nil, removedTerminalIDs: nil))
  }

  func failNextSessionBegin(for method: String, with error: ServerServiceError) {
    sessionBeginFailures[method] = error
  }

  func setTerminalExitPolicy(_ policy: TerminalLastPaneExitPolicy) {
    terminalExitPolicy = policy
  }

  func failNextServerInfo(with error: Error) { serverInfoFailures.append(error) }

  func setReplies(_ replies: [Reply]) { self.replies = replies }

  func loseNextReplaceReply() { loseReplaceReply = true }

  func replaceEpoch() { replacementEpoch = "replacement-epoch" }

  /// What the server writes on an SSH pane row. An app replace keeps it, as the server does.
  private var serverKeys: [String: (resource: ServerSSHConnectionResource, state: SSHConnectionRowState)] = [:]

  func writeServerKeys(
    paneID: String, resource: ServerSSHConnectionResource, state: SSHConnectionRowState
  ) {
    serverKeys[paneID] = (resource, state)
    if case .layout(let revision, let snapshot, let reset, let counter, let metadata)? = sharedLayout {
      sharedLayout = .layout(
        revision, keyed(snapshot), resetTerminals: reset, resetCounter: counter,
        terminalMetadata: metadata)
    }
  }

  private func keyed(_ snapshot: ServerSessionSnapshot) -> ServerSessionSnapshot {
    var rows = snapshot.storageRows
    for (paneID, keys) in serverKeys {
      guard rows.paneTabs.contains(where: { $0.id == paneID }) else { continue }
      rows = (try? SessionRestoreFixture.settingConnection(
        rows, paneID: paneID, resource: keys.resource, state: keys.state)) ?? rows
    }
    return ServerSessionSnapshot(rows: rows)
  }

  func publishLayout(_ reply: Reply) {
    if sharedLayout == nil { replies.append(reply) } else { sharedLayout = reply }
    revision += 1
    finishWait()
  }

  func finishWait() {
    for waiter in waiters.values { waiter.resume(returning: revision) }
    waiters.removeAll()
  }

  func dropConnection(with reply: Reply? = nil) {
    for waiter in waiters.values { waiter.resume(throwing: ServerServiceError.disconnected) }
    waiters.removeAll()
    if let reply { publishLayout(reply) }
  }

  func setPanelProfile(_ profile: SSHProfile) { panelProfile = profile }

  private func cancelWait(_ requestID: String) {
    guard let waiter = waiters.removeValue(forKey: requestID) else { return }
    didCancelWait = true
    waiter.resume(throwing: CancellationError())
  }

  init(
    replies: [Reply], pauseFirstSubmit: Bool = false,
    identity: ServerIdentity = ServerIdentity(serverID: "owner", epoch: "epoch"),
    snippetTitle: String? = nil, pauseSnippetRead: Bool = false, sharedLayout: Reply? = nil
  ) {
    self.identity = identity
    self.replies = replies
    self.sharedLayout = sharedLayout
    self.pauseFirstSubmit = pauseFirstSubmit
    self.pauseSnippetRead = pauseSnippetRead
    self.snippetTitle = snippetTitle
  }

  func waitForFirstSubmit() async {
    if firstSubmit != nil { return }
    await withCheckedContinuation { waitingForSubmit = $0 }
  }

  func resumeFirstSubmit() {
    firstSubmit?.resume()
    firstSubmit = nil
  }

  func waitForSnippetObservation() async {
    if snippetObservationStarted { return }
    await withCheckedContinuation { waitingForSnippetObservation = $0 }
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let request = try XCTUnwrap(envelope["service"] as? [String: Any])
    let payload = try XCTUnwrap(request["payload"] as? [String: Any])
    let requestID = try XCTUnwrap(request["id"] as? String)
    let operation = try XCTUnwrap(request["method"] as? String)
    if operation != "server.info" || request["identity"] != nil {
      let owner = try XCTUnwrap(request["identity"] as? [String: String])
      XCTAssertEqual(owner, ["serverID": identity.serverID, "epoch": identity.epoch])
    }
    switch operation {
    case "session.command":
      XCTAssertEqual(payload["operation"] as? String, "session.bootstrap")
      XCTAssertEqual((payload["arguments"] as? [String: String]), [:])
      let id = try XCTUnwrap(payload["commandId"] as? String)
      XCTAssertNotNil(UUID(uuidString: id))
      submissions.append(Submission(
        method: "bootstrap", revision: nil, resetTerminals: nil, snapshot: nil,
        includeLineage: nil, removedTerminalIDs: nil))
      guard !replies.isEmpty else { throw ServerServiceError.invalidResponse }
      switch replies.removeFirst() {
      case .bootstrap:
        return try envelopeReply(requestID, result: ["commandId": id, "sequence": 1])
      case .bootstrapTimeout:
        throw ServerServiceError.timeout
      case .unavailable(let code):
        throw ServerServiceError.remote(code: code, message: "")
      default:
        throw ServerServiceError.invalidResponse
      }
    case "activity.health":
      return try envelopeReply(requestID, result: [
        "failures": 0, "pending": 0, "dropped": 0, "traceFailures": 0,
      ])
    case "activity.history":
      return try envelopeReply(requestID, result: [
        "events": [[
          "id": "owner-event", "occurredAt": "2026-12-01T12:00:00Z",
          "category": "system", "eventType": "test", "severity": "info", "status": "succeeded",
          "summary": "Owner event", "attentionState": "unread", "metadata": [:],
          "context": ["paneKind": "unknown", "scopeType": "unknown"],
        ]],
        "nextOffset": 1, "hasMore": false,
      ])
    case "ports.scan":
      let listeners = LocalPortProcessResult.success(
        stdout: Data("p123\ncnode\ntIPv4\nn127.0.0.1:43210\n".utf8))
      let processes = LocalPortProcessResult.success(
        stdout: Data("123 /usr/bin/node node server.js\n".utf8))
      return try envelopeReply(requestID, result: [
        "listeners": JSONSerialization.jsonObject(with: JSONEncoder().encode(listeners)),
        "processes": JSONSerialization.jsonObject(with: JSONEncoder().encode(processes)),
      ])
    case "server.info":
      if !serverInfoFailures.isEmpty { throw serverInfoFailures.removeFirst() }
      var info: [String: Any] = [
        "hostname": "mini", "home": "/remote-home", "os": "darwin",
        "methods": ServerSessionService.methods.sorted(), "hostDefaults": true,
      ]
      if let terminalExitPolicy {
        info["methods"] = ServerSessionService.methods.sorted() + ["terminal.policy.set"]
        info["whenLastPaneExits"] = terminalExitPolicy.rawValue
      }
      return try envelopeReply(requestID, result: info)
    case "changes.wait":
      if snippetListReleased {
        snippetObservationStarted = true
        waitingForSnippetObservation?.resume()
        waitingForSnippetObservation = nil
      }
      let after = try XCTUnwrap(payload["after"] as? UInt64)
      waits.append(after)
      waitDomains.append(payload["domains"] as? [String])
      let next = if revision > after { revision } else {
        try await withTaskCancellationHandler {
          try await withCheckedThrowingContinuation { waiters[requestID] = $0 }
        } onCancel: {
          Task { await self.cancelWait(requestID) }
        }
      }
      return try envelopeReply(requestID, result: [:], revision: next)
    default: break
    }
    let id: String
    var exchange: Exchange
    if operation.hasSuffix(".exchange.begin") {
      let method = try XCTUnwrap(payload["method"] as? String)
      if operation == "session.exchange.begin",
        let error = sessionBeginFailures.removeValue(forKey: method)
      {
        throw error
      }
      id = UUID().uuidString
      exchange = Exchange(method: method, revision: revision)
    } else {
      id = try XCTUnwrap(payload["id"] as? String)
      exchange = try XCTUnwrap(exchanges[id])
    }
    switch operation {
    case "session.exchange.begin", "snippets.exchange.begin", "ssh.exchange.begin": break
    case "session.exchange.append", "snippets.exchange.append", "ssh.exchange.append":
      let data = try XCTUnwrap(payload["data"] as? String)
      exchange.input.append(try XCTUnwrap(Data(base64Encoded: data)))
    case "ssh.exchange.submit":
      switch exchange.method {
      case "ssh.profiles.list":
        if let panelProfile {
          exchange.output = try JSONEncoder().encode(SSHProfileReadResult.valid(panelProfile))
          exchange.output.append(10)
        }
      case "ssh.profiles.create":
        struct Reply: Encodable {
          let outcome = "succeeded"
          let profile: SSHProfile
        }
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: exchange.input) as? [String: Any])
        let draft = try XCTUnwrap(body["draft"] as? [String: Any])
        let name = try XCTUnwrap(draft["displayName"] as? String)
        let address = try XCTUnwrap(draft["address"] as? String)
        let profile = try SSHProfile(
          id: UUID(), displayName: name, address: address,
          createdAt: .distantPast, updatedAt: .distantPast)
        profileCreates.append(name)
        exchange.output = try JSONEncoder().encode(Reply(profile: profile))
      default: throw ServerServiceError.unsupported
      }
      exchange.state = "completed"
      exchange.revision = revision
    case "snippets.exchange.submit":
      let body = try XCTUnwrap(JSONSerialization.jsonObject(with: exchange.input) as? [String: Any])
      if (pauseFirstSubmit && !snippetObservationStarted) || (pauseSnippetRead && exchange.method == "read") {
        await withCheckedContinuation {
          firstSubmit = $0
          waitingForSubmit?.resume()
          waitingForSubmit = nil
        }
      }
      if exchange.method == "update" {
        XCTAssertEqual(body["id"] as? String, "same-snippet")
        let title = try XCTUnwrap(body["title"] as? String)
        snippetTitle = title
        snippetWrites.append(title)
      }
      if exchange.method == "list", snippetTitle == nil {
        exchange.output = Data()
      } else {
        let title = try XCTUnwrap(snippetTitle)
        let snippet = ["id": "same-snippet", "title": title, "body": "body",
                       "createdAt": "2026-11-23T00:00:00Z", "updatedAt": "2026-11-23T00:00:00Z"]
        if exchange.method == "list" {
          exchange.output = try JSONSerialization.data(withJSONObject: snippet) + Data([10])
        } else {
          exchange.output = try JSONSerialization.data(withJSONObject: ["snippet": snippet, "deleted": false])
        }
      }
      exchange.state = "completed"
      exchange.revision = revision
    case "session.exchange.submit":
      let body = try XCTUnwrap(JSONSerialization.jsonObject(with: exchange.input) as? [String: Any])
      let snapshot = try body["snapshot"].map {
        try JSONDecoder().decode(
          ServerSessionSnapshot.self, from: JSONSerialization.data(withJSONObject: $0))
      }
      submissions.append(Submission(
        method: exchange.method, revision: body["expectedSessionRevision"] as? String,
        resetTerminals: body["resetTerminals"] as? [String],
        snapshot: snapshot, includeLineage: body["includeLineage"] as? Bool,
        removedTerminalIDs: body["removedTerminalIDs"] as? [String]))
      while holdsSharedReplaces, exchange.method == "replace" {
        try await Task.sleep(for: .milliseconds(10))
      }
      if (pauseFirstSubmit && submissions.count == 1) || nextPausedSubmitMethod == exchange.method {
        nextPausedSubmitMethod = nil
        await withCheckedContinuation {
          firstSubmit = $0
          waitingForSubmit?.resume()
          waitingForSubmit = nil
        }
      }
      let reply: Reply
      if !replies.isEmpty {
        reply = replies.removeFirst()
      } else if let sharedLayout {
        if exchange.method == "read" {
          reply = sharedLayout
        } else if exchange.method == "replace", let snapshot,
          case .layout(let current, _, _, let counter, let metadata) = sharedLayout,
          body["expectedSessionRevision"] as? String == current
        {
          let committed = "shared-\(revision + 1)"
          reply = .mutation(committed)
          sharedCommitCount += 1
          publishLayout(
            .layout(committed, keyed(snapshot), resetCounter: counter, terminalMetadata: metadata))
        } else {
          reply = .conflict
        }
      } else {
        reply = try XCTUnwrap(replies.first)
      }
      if publishOwnWrite, case .mutation(let committed, _) = reply, let snapshot {
        publishOwnWrite = false
        publishLayout(.layout(committed, snapshot, resetCounter: 0))
      }
      exchange.output = try reply.encoded()
      exchange.failure = reply.error
      exchange.state = "completed"
      exchange.revision = revision
      if exchange.method == "replace", case .mutation = reply {
        committedTerminalRemovals += body["removedTerminalIDs"] as? [String] ?? []
        if loseReplaceReply {
          loseReplaceReply = false
          exchanges[id] = exchange
          throw ServerServiceError.disconnected
        }
      }
    case "session.exchange.page", "snippets.exchange.page", "ssh.exchange.page":
      if operation == "session.exchange.page", exchange.method == nextPausedPageMethod {
        nextPausedPageMethod = nil
        pausedPageMethod = exchange.method
        await withCheckedContinuation { pausedPage = $0 }
        pausedPageMethod = nil
      }
      return try envelopeReply(
        requestID, result: ["id": id, "offset": 0, "size": exchange.output.count,
                            "data": exchange.output.base64EncodedString()], revision: revision)
    case "session.exchange.release", "snippets.exchange.release", "ssh.exchange.release":
      exchanges[id] = nil
      if operation == "snippets.exchange.release", exchange.method == "list" {
        snippetListReleased = true
      }
    case "session.exchange.status", "snippets.exchange.status", "ssh.exchange.status":
      if exchange.method == "replace" { recoveredReplaces += 1 }
    default: throw ServerServiceError.unsupported
    }
    if !operation.hasSuffix(".exchange.release") { exchanges[id] = exchange }
    var receipt: [String: Any] = [
      "id": id, "state": exchange.state, "received": exchange.input.count,
      "size": exchange.output.count, "revision": exchange.revision,
    ]
    receipt["error"] = exchange.failure
    return try envelopeReply(requestID, result: receipt)
  }

  private func envelopeReply(_ id: String, result: [String: Any], revision: UInt64 = 1) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": ["id": id, "version": 1, "revision": revision, "result": result,
                  "identity": ["serverID": identity.serverID,
                               "epoch": replacementEpoch ?? identity.epoch]],
    ])
  }
}
