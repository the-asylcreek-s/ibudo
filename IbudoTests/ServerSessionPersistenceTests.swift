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
  func testRestoredWorkspacesUseTheLayoutSourceConnection() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let source = try makeWriter(SessionPersistenceTransport(replies: []), database: database)
    let other = LocalServerService(socketPath: "/nonexistent/other-ibudo-test.sock")
    let plan = try RuntimeLaunchBootstrapSessionRestoreTests.plannedRestore(
      restoreOnStartup: .lastSession)
    let adapter = RecordingSessionRestoreTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: other, filesServices: .localFixture, configuration: nil, database: database,
      restorePlan: plan, serverSessionPersistence: source,
      terminalRuntimeAdapterFactory: { _, _, _ in adapter })

    XCTAssertTrue(runtime.localServer === source.localServer)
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
        from: reopened, restoreOnStartup: .lastSession)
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

    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: database,
      serverSessionPersistence: makeWriter(transport, database: database, viewState: viewState))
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

    let planner = SessionRestorePlanner(defaultTerminalCWD: "/repo")
    let resetPlan = try planner.plan(
      from: SessionViewStateStore(root: root, serverID: serverID).load(legacy),
      restoreOnStartup: .lastSession)
    let otherPlan = try planner.plan(
      from: SessionViewStateStore(root: root, serverID: "other").load(legacy),
      restoreOnStartup: .lastSession)
    XCTAssertNil(resetPlan.window?.frame)
    XCTAssertEqual(
      resetPlan.workspaces.first?.tabs.first?.sidebarState, RightSidebarTabState())
    XCTAssertEqual(otherPlan, try planner.plan(from: legacy, restoreOnStartup: .lastSession))
  }

  func testAppRootsKeepSeparateWorkspaceAndTabSelectionOnTheSameLayout() async throws {
    let root = makeViewStateRoot()
    let firstRoot = root.appendingPathComponent("first")
    let secondRoot = root.appendingPathComponent("second")
    let transport = SessionPersistenceTransport(replies: [.mutation("second")])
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
    let changed = try projection.snapshot(from: store, selectedWindowID: "window", now: Date())
    let writer = try makeWriter(transport, viewState: first)
    XCTAssertTrue(writer.enqueue(changed) { _ in })
    try await writer.finishSaving()
    XCTAssertFalse(writer.failed)

    let planner = SessionRestorePlanner(defaultTerminalCWD: "/repo")
    let reopenedFirst = try planner.plan(
      from: SessionViewStateStore(root: firstRoot, serverID: serverID).load(changed),
      restoreOnStartup: .lastSession)
    let reopenedSecond = try planner.plan(
      from: SessionViewStateStore(root: secondRoot, serverID: serverID).load(changed),
      restoreOnStartup: .lastSession)
    XCTAssertEqual(reopenedFirst.selectedWorkspaceID, feature)
    XCTAssertEqual(reopenedFirst.workspaces.first?.selectedTabID, alternateTab)
    XCTAssertEqual(reopenedSecond.selectedWorkspaceID, .init("base"))
    XCTAssertEqual(reopenedSecond.workspaces.first?.selectedTabID, baseTab)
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
    ServerSessionPersistence(
      localServer: LocalServerService(socketPath: "/nonexistent/session-source-ibudo-test.sock"),
      service: ServerSessionService(
        client: ServerServiceClient(transport: transport), identity: transport.identity),
      revision: "first", database: try database ?? StorageTestFixture.migratedDatabase(),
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
    case mutation(String)
    case read(String, terminal: String)
    case conflict

    var object: [String: Any] {
      switch self {
      case .mutation(let revision):
        ["sessionRevision": revision, "removedTabs": []]
      case .read(let revision, let terminal):
        ["sessionRevision": revision, "resetTerminals": [], "snapshot": [
          "windows": [], "workspaces": [], "workspaceTabs": [], "layoutSnapshots": [],
          "paneTabs": [["id": terminal, "workspaceTabID": "tab", "position": 0,
                        "kind": "terminal", "payload": "{}", "updatedAt": ""]],
        ]]
      case .conflict: [:]
      }
    }

    var error: String? { if case .conflict = self { "session_conflict" } else { nil } }
  }

  struct Submission: Sendable {
    let method: String
    let revision: String?
    let resetTerminals: [String]?
    let windowPayload: String?
  }

  let identity = ServerIdentity(serverID: "owner", epoch: "epoch")
  private let pauseFirstSubmit: Bool
  private var replies: [Reply]
  private(set) var submissions: [Submission] = []
  private var waitingForSubmit: CheckedContinuation<Void, Never>?
  private var firstSubmit: CheckedContinuation<Void, Never>?
  private var id = ""
  private var method = ""
  private var state = "staging"
  private var input = Data()
  private var output = Data()
  private var failure: String?

  init(replies: [Reply], pauseFirstSubmit: Bool = false) {
    self.replies = replies
    self.pauseFirstSubmit = pauseFirstSubmit
  }

  func waitForFirstSubmit() async {
    if firstSubmit != nil { return }
    await withCheckedContinuation { waitingForSubmit = $0 }
  }

  func resumeFirstSubmit() {
    firstSubmit?.resume()
    firstSubmit = nil
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let request = try XCTUnwrap(envelope["service"] as? [String: Any])
    let payload = try XCTUnwrap(request["payload"] as? [String: Any])
    let requestID = try XCTUnwrap(request["id"] as? String)
    let operation = try XCTUnwrap(request["method"] as? String)
    switch operation {
    case "session.exchange.begin":
      id = UUID().uuidString
      method = try XCTUnwrap(payload["method"] as? String)
      state = "staging"
      input = Data()
      output = Data()
      failure = nil
    case "session.exchange.append":
      let data = try XCTUnwrap(payload["data"] as? String)
      input.append(try XCTUnwrap(Data(base64Encoded: data)))
    case "session.exchange.submit":
      let body = try XCTUnwrap(JSONSerialization.jsonObject(with: input) as? [String: Any])
      let layout = body["snapshot"] as? [String: Any]
      let windows = layout?["windows"] as? [[String: Any]]
      submissions.append(Submission(
        method: method, revision: body["expectedSessionRevision"] as? String,
        resetTerminals: body["resetTerminals"] as? [String],
        windowPayload: windows?.first?["payload"] as? String))
      if pauseFirstSubmit && submissions.count == 1 {
        await withCheckedContinuation {
          firstSubmit = $0
          waitingForSubmit?.resume()
          waitingForSubmit = nil
        }
      }
      let reply = try XCTUnwrap(replies.first)
      replies.removeFirst()
      output = try JSONSerialization.data(withJSONObject: reply.object)
      failure = reply.error
      state = "completed"
    case "session.exchange.page":
      return try envelopeReply(
        requestID, result: ["id": id, "offset": 0, "size": output.count,
                            "data": output.base64EncodedString()])
    case "session.exchange.release":
      break
    default: throw ServerServiceError.unsupported
    }
    var receipt: [String: Any] = [
      "id": id, "state": state, "received": input.count, "size": output.count, "revision": 1,
    ]
    receipt["error"] = failure
    return try envelopeReply(requestID, result: receipt)
  }

  private func envelopeReply(_ id: String, result: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": ["id": id, "version": 1, "revision": 1, "result": result,
                  "identity": ["serverID": identity.serverID, "epoch": identity.epoch]],
    ])
  }
}
