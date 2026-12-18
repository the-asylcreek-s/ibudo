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
    let transport = SessionPersistenceTransport(replies: [])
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
        runtime.recordObservedSessionLayoutMutation()
      })
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    surface.controller.setContainerFrame(.init(x: 0, y: 0, width: 960, height: 640))
    surface.splitTabBar(surface.controller, didChangeGeometry: surface.controller.layoutSnapshot())
    XCTAssertEqual(geometryCallbacks, 0)
    coordinator.markViewStateDirty()
    scheduler.runScheduled()
    try await writer.finishSaving()
    let submissions = await transport.submissions
    XCTAssertTrue(submissions.isEmpty)
  }

  func testRestoredWorkspacesUseTheExplicitLocalConnection() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let source = try makeWriter(SessionPersistenceTransport(replies: []), database: database)
    let localServer = LocalServerService(socketPath: "/nonexistent/other-ibudo-test.sock")
    let plan = try RuntimeLaunchBootstrapSessionRestoreTests.plannedRestore()
    let adapter = RecordingSessionRestoreTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: localServer, filesServices: .localFixture, configuration: nil, database: database,
      restorePlan: plan, serverSessionPersistence: source,
      terminalRuntimeAdapterFactory: { _, _, _ in adapter })

    XCTAssertTrue(runtime.localServer === localServer)
    XCTAssertEqual(adapter.prepareRequests.map(\.workspaceTabID), ["tab-a", "tab-a", "tab-b"])
  }

  func testOwnerBootstrapRequiresLiveLayoutAndSessionStream() async throws {
    for (liveLayout, hasStream) in [(false, true), (true, false), (true, true)] {
      let transport = SessionPersistenceTransport(
        replies: [], advertisesLiveLayout: liveLayout, advertisesSessionStream: hasStream)
      let server = LocalServerService(
        socketPath: "/nonexistent/ibudo-capabilities.sock",
        client: ServerServiceClient(transport: transport))
      let bootstrap = ManagedSSHServerBootstrap(localServer: server)
      do {
        try await bootstrap.checkCapabilities()
        XCTAssertTrue(liveLayout && hasStream)
      } catch is ManagedSSHServerBootstrap.SessionMethodsMissing {
        XCTAssertFalse(liveLayout && hasStream)
      }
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
      replies: [.read("current", terminal: "terminal"), .mutation("reset")])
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
    XCTAssertEqual(writer.revision, "reset")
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
    let coordinator = SessionPersistenceCoordinator(
      serverSessionPersistence: writer,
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

  private func assertDispatch(
    _ request: ActionRequest, to runtime: IbudoRuntime,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let context = runtime.currentActionContext()
    let result = runtime.actionDispatcher.dispatch(request, context: context)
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
      revision: "first", owner: .local,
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
      terminalMetadata: [String: [String: String]]? = nil, sequence: UInt64 = 1)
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
        [
          "sessionRevision": revision, "sequence": 1, "resetTerminals": [],
          "lineage": ["databaseGeneration": "gen", "resetCounter": 0],
          "snapshot": [
            "windows": [], "workspaces": [], "workspaceTabs": [], "layoutSnapshots": [],
            "paneTabs": [["id": terminal, "workspaceTabID": "tab", "position": 0,
                          "kind": "terminal", "payload": "{}", "updatedAt": ""]],
          ],
        ]
      case .layout, .unavailable, .conflict, .bootstrap, .bootstrapTimeout: [:]
      }
    }

    func encoded(includeLineage: Bool = false) throws -> Data {
      if case .layout(
        let revision, let snapshot, let resetTerminals, let resetCounter, let terminalMetadata,
        let sequence) = self
      {
        let counter = resetCounter ?? (includeLineage ? 0 : nil)
        return try JSONEncoder().encode(LayoutReply(
          sessionRevision: revision, sequence: sequence, snapshot: snapshot,
          resetTerminals: resetTerminals,
          lineage: counter.map { LayoutReply.Lineage(resetCounter: $0) },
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
      let sequence: UInt64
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
  private var panelInvalidProfileID: UUID?
  /// Methods of the `ssh.exchange` operations the owner has run, in order.
  private(set) var sshOperationMethods: [String] = []
  private(set) var importCommits: [[String]] = []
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
  private let advertisesLiveLayout: Bool
  private let advertisesSessionStream: Bool
  /// `server.info` change domains; empty leaves the field out.
  private var changeDomains: [String] = []

  func advertiseChangeDomains(_ domains: [String]) { changeDomains = domains }

  func shareLayout(_ snapshot: ServerSessionSnapshot, revision: String) {
    replies.removeAll()
    sharedLayout = .layout(revision, snapshot, resetCounter: 0)
  }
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

  func replaceEpoch() { replacementEpoch = "replacement-epoch" }

  /// What the server writes on an SSH pane row. An app replace keeps it, as the server does.
  private var serverKeys: [String: (resource: ServerSSHConnectionResource, state: SSHConnectionRowState)] = [:]

  func writeServerKeys(
    paneID: String, resource: ServerSSHConnectionResource, state: SSHConnectionRowState
  ) {
    serverKeys[paneID] = (resource, state)
    if case .layout(let revision, let snapshot, let reset, let counter, let metadata, let sequence)? =
      sharedLayout
    {
      sharedLayout = .layout(
        revision, keyed(snapshot), resetTerminals: reset, resetCounter: counter,
        terminalMetadata: metadata, sequence: sequence)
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
  func setPanelInvalidProfile(_ id: UUID) { panelInvalidProfileID = id }

  private func cancelWait(_ requestID: String) {
    guard let waiter = waiters.removeValue(forKey: requestID) else { return }
    didCancelWait = true
    waiter.resume(throwing: CancellationError())
  }

  init(
    replies: [Reply], pauseFirstSubmit: Bool = false,
    identity: ServerIdentity = ServerIdentity(serverID: "owner", epoch: "epoch"),
    snippetTitle: String? = nil, pauseSnippetRead: Bool = false, sharedLayout: Reply? = nil,
    advertisesLiveLayout: Bool = true, advertisesSessionStream: Bool = true
  ) {
    self.identity = identity
    self.replies = replies
    self.sharedLayout = sharedLayout
    self.pauseFirstSubmit = pauseFirstSubmit
    self.pauseSnippetRead = pauseSnippetRead
    self.snippetTitle = snippetTitle
    self.advertisesLiveLayout = advertisesLiveLayout
    self.advertisesSessionStream = advertisesSessionStream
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
      var methods = ServerSessionService.methods.union(ServerActivityWriter.methods)
        .union([ServerStorageStatus.method]).union(ServerSSHCredentialService.methods)
      if advertisesSessionStream { methods.insert(ServerSessionStream.method) }
      if terminalExitPolicy != nil { methods.insert("terminal.policy.set") }
      var info: [String: Any] = [
        "hostname": "mini", "home": "/remote-home", "os": "darwin",
        "methods": methods.sorted(), "hostDefaults": true,
        "directOwnerGUI": true, "serverOwnedStorage": true,
        "sessionLayoutCleanup": advertisesLiveLayout,
      ]
      if !changeDomains.isEmpty { info["changeDomains"] = changeDomains }
      if let terminalExitPolicy {
        info["whenLastPaneExits"] = terminalExitPolicy.rawValue
      }
      return try envelopeReply(requestID, result: info)
    case "changes.wait":
      let domains = payload["domains"] as? [String]
      if snippetListReleased || domains?.contains("snippets") == true {
        snippetObservationStarted = true
        waitingForSnippetObservation?.resume()
        waitingForSnippetObservation = nil
      }
      let after = try XCTUnwrap(payload["after"] as? UInt64)
      waits.append(after)
      waitDomains.append(domains)
      let next = if revision > after { revision } else {
        try await withTaskCancellationHandler {
          try await withCheckedThrowingContinuation { waiters[requestID] = $0 }
        } onCancel: {
          Task { await self.cancelWait(requestID) }
        }
      }
      return try envelopeReply(requestID, result: [:], revision: next)
    case "snippets.list", "snippets.read":
      let isList = operation == "snippets.list"
      if (pauseFirstSubmit && !snippetObservationStarted) || (pauseSnippetRead && !isList) {
        await withCheckedContinuation {
          firstSubmit = $0
          waitingForSubmit?.resume()
          waitingForSubmit = nil
        }
      }
      guard isList else {
        return try envelopeReply(
          requestID, result: ["snippet": try snippetObject(), "deleted": false], revision: revision)
      }
      snippetListReleased = true
      let snippets = try snippetTitle == nil ? [] : [snippetObject()]
      return try envelopeReply(requestID, result: ["snippets": snippets], revision: revision)
    case "ssh.profiles.list":
      let profiles = try panelProfile.map { [try profileObject($0)] } ?? []
      return try envelopeReply(requestID, result: ["profiles": profiles], revision: revision)
    case "ssh.profiles.read":
      var profile: Any = NSNull()
      if let panelInvalidProfileID, panelInvalidProfileID.uuidString == payload["id"] as? String {
        profile = try JSONSerialization.jsonObject(
          with: JSONEncoder().encode(
            SSHProfileReadResult.invalid(
              SSHProfileInvalidResult(profileID: panelInvalidProfileID, reasonCodes: [.emptyAddress]))))
      } else if let panelProfile, panelProfile.id.uuidString == payload["id"] as? String { profile = try profileObject(panelProfile) }
      return try envelopeReply(requestID, result: ["profile": profile], revision: revision)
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
      sshOperationMethods.append(exchange.method)
      switch exchange.method {
      case "ssh.import.preview":
        exchange.output = Data(
          #"{"aliases":[{"alias":"web1","sourceFile":"/owner/.ssh/config","line":3,"alreadyImported":false},{"alias":"old","sourceFile":"/owner/.ssh/config","line":9,"alreadyImported":true}]}"#
            .utf8)
      case "ssh.import.commit":
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: exchange.input) as? [String: Any])
        let aliases = try XCTUnwrap(body["aliases"] as? [String])
        importCommits.append(aliases)
        struct Reply: Encodable { let profiles: [SSHProfile] }
        exchange.output = try JSONEncoder().encode(
          Reply(
            profiles: try aliases.map {
              try SSHProfile(
                id: UUID(), displayName: $0, address: $0, createdAt: .distantPast,
                updatedAt: .distantPast)
            }))
      case "ssh.profiles.recovery":
        exchange.output = Data(#"{"outcome":"unavailable"}"#.utf8)
      case "ssh.profiles.invalidDeletionToken":
        let id = try XCTUnwrap(panelInvalidProfileID)
        exchange.output = Data(
          #"{"outcome":"available","profileID":"\#(id.uuidString)","token":"dG9rZW4="}"#.utf8)
      case "ssh.profiles.deleteInvalid":
        exchange.output = Data(#"{"outcome":"succeeded"}"#.utf8)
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
        let snippet = try snippetObject()
        if exchange.method == "list" {
          exchange.output = try JSONSerialization.data(withJSONObject: snippet) + Data([10])
        } else {
          exchange.output = try JSONSerialization.data(withJSONObject: ["snippet": snippet, "deleted": false])
        }
      }
      if exchange.method == "list" {
        snippetListReleased = true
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
      if exchange.method == "replace" {
        throw ServerServiceError.unsupported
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
      } else if let sharedLayout, exchange.method == "read" {
        reply = sharedLayout
      } else {
        reply = try XCTUnwrap(replies.first)
      }
      exchange.output = try reply.encoded(includeLineage: body["includeLineage"] as? Bool == true)
      exchange.failure = reply.error
      exchange.state = "completed"
      exchange.revision = revision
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
      break
    default: throw ServerServiceError.unsupported
    }
    if !operation.hasSuffix(".exchange.release") { exchanges[id] = exchange }
    var receipt: [String: Any] = [
      "id": id, "state": exchange.state, "received": exchange.input.count,
      "size": exchange.output.count, "revision": exchange.revision, "pageLimit": 262_144,
    ]
    receipt["error"] = exchange.failure
    return try envelopeReply(requestID, result: receipt)
  }

  private func snippetObject() throws -> [String: String] {
    ["id": "same-snippet", "title": try XCTUnwrap(snippetTitle), "body": "body",
     "createdAt": "2026-11-23T00:00:00Z", "updatedAt": "2026-11-23T00:00:00Z"]
  }

  private func profileObject(_ profile: SSHProfile) throws -> Any {
    try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(SSHProfileReadResult.valid(profile)))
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

/// The shared rows a stream batch is compared against are patched, not rebuilt. A random walk of
/// edits, adds and cascading deletes must leave them equal to a rebuild from the mirror.
extension ServerSessionPersistenceTests {
  func testSharedRowsPatchedByBatchesEqualARebuildOfTheMirror() throws {
    let store = try LocalSessionViewStateSaverTests.richWorkspaceStore()
    let rows = try SessionSnapshotProjection().snapshot(
      from: store, selectedWindowID: "main-window", now: Date(timeIntervalSince1970: 7))
    var mirror = SessionRowMirror(snapshot: rows, sequence: 0, sessionRevision: "r0")
    var observed = try SharedSessionRows(rows)
    var state: UInt64 = 2_026
    func next(_ bound: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 33) % UInt64(max(bound, 1)))
    }
    func edit(_ payload: String, _ change: (inout [String: Any]) -> Void) -> String {
      var object =
        (try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any]) ?? [:]
      change(&object)
      let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
      return String(decoding: data, as: UTF8.self)
    }

    var applied = 0
    var emptyPatches = 0
    var rejected = 0
    for step in 1...200 {
      let snapshot = mirror.snapshot
      guard !snapshot.paneTabs.isEmpty, !snapshot.workspaceTabs.isEmpty,
        !snapshot.workspaces.isEmpty, !snapshot.layoutSnapshots.isEmpty
      else {
        mirror = SessionRowMirror(snapshot: rows, sequence: UInt64(step - 1), sessionRevision: "r")
        observed = try SharedSessionRows(rows)
        continue
      }
      let pane = snapshot.paneTabs[next(snapshot.paneTabs.count)]
      let tab = snapshot.workspaceTabs[next(snapshot.workspaceTabs.count)]
      let workspace = snapshot.workspaces[next(snapshot.workspaces.count)]
      let layout = snapshot.layoutSnapshots[next(snapshot.layoutSnapshots.count)]
      let stamp = Date(timeIntervalSince1970: Double(step))
      var batch = SessionRowBatch(sequence: UInt64(step), sessionRevision: "r\(step)")
      var kind = next(12)
      if (6...8).contains(kind), next(4) != 0 { kind = 9 }  // deletes cascade; keep them rarer
      switch kind {
      case 0:  // a title change is device-local noise in the shared rows
        batch.paneTabs = [
          SessionPaneTabRow(
            id: pane.id, workspaceTabID: pane.workspaceTabID, position: pane.position,
            kind: pane.kind, payload: edit(pane.payload) { $0["lastProgramTitle"] = "t\(step)" },
            updatedAt: stamp)
        ]
      case 1:
        batch.paneTabs = [
          SessionPaneTabRow(
            id: pane.id, workspaceTabID: pane.workspaceTabID, position: next(5), kind: pane.kind,
            payload: pane.payload, updatedAt: stamp)
        ]
      case 2:
        batch.workspaceTabs = [
          SessionWorkspaceTabRow(
            id: tab.id, windowID: tab.windowID, workspaceID: tab.workspaceID, position: tab.position,
            payload: edit(tab.payload) { $0["focusHistory"] = ["x\(step)"] }, updatedAt: stamp)
        ]
      case 3:
        batch.workspaceTabs = [
          SessionWorkspaceTabRow(
            id: tab.id, windowID: tab.windowID, workspaceID: tab.workspaceID, position: tab.position,
            payload: edit(tab.payload) { $0["titleOverride"] = "title \(step)" }, updatedAt: stamp)
        ]
      case 4:
        batch.workspaces = [
          SessionWorkspaceRow(
            id: workspace.id, windowID: workspace.windowID, position: workspace.position,
            payload: edit(workspace.payload) { $0["name"] = "renamed \(step)" }, updatedAt: stamp)
        ]
      case 5:
        batch.layoutSnapshots = [
          SessionLayoutSnapshotRow(
            workspaceTabID: layout.workspaceTabID, layoutVersion: layout.layoutVersion,
            payload: edit(layout.payload) {
              var state = $0["layoutState"] as? [String: Any] ?? [:]
              state["selectedSlotID"] = "slot-\(step)"
              $0["layoutState"] = state
            }, updatedAt: stamp)
        ]
      case 6:
        batch.deletes = [SessionRowKey(table: .paneTabs, id: pane.id)]
      case 7:
        batch.deletes = [SessionRowKey(table: .workspaceTabs, id: tab.id)]
      case 8:
        batch.deletes = [SessionRowKey(table: .workspaces, id: workspace.id)]
      case 9:
        batch.paneTabs = [
          SessionPaneTabRow(
            id: "added-\(step)", workspaceTabID: tab.id, position: 9, kind: pane.kind,
            payload: pane.payload, updatedAt: stamp)
        ]
      case 10:
        batch.workspaces = [
          SessionWorkspaceRow(
            id: "w-\(step)", windowID: workspace.windowID, position: 9, payload: workspace.payload,
            updatedAt: stamp)
        ]
        batch.workspaceTabs = [
          SessionWorkspaceTabRow(
            id: "t-\(step)", windowID: tab.windowID, workspaceID: "w-\(step)", position: 0,
            payload: tab.payload, updatedAt: stamp)
        ]
      default:
        let window = try XCTUnwrap(snapshot.windows.first)
        batch.windows = [
          SessionWindowRow(
            id: window.id, selectedWorkspaceID: workspace.id,
            payload: edit(window.payload) { $0["isMiniaturized"] = step % 2 == 0 },
            updatedAt: stamp)
        ]
      }

      let before = mirror
      guard case .applied(let delta) = mirror.apply(batch) else {
        rejected += 1
        mirror = SessionRowMirror(
          snapshot: before.snapshot, sequence: UInt64(step), sessionRevision: "r\(step)")
        continue
      }
      applied += 1
      let rebuilt = try SharedSessionRows(mirror.snapshot)
      let patch = try observed.patch(for: batch, before: delta.before, after: mirror)
      var patched = observed
      patched.apply(patch)
      XCTAssertEqual(patched, rebuilt, "step \(step)")
      XCTAssertEqual(patch.isEmpty, observed == rebuilt, "step \(step)")
      if patch.isEmpty { emptyPatches += 1 }
      observed = patched
    }
    XCTAssertGreaterThan(applied, 40, "rejected \(rejected)")
    XCTAssertGreaterThan(emptyPatches, 3, "device-local edits must not look like changes")
  }
}
