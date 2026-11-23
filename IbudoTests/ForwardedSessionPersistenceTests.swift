import Foundation
import IbudoCore
import IbudoServices
import IbudoStorage
import XCTest

@MainActor
final class ForwardedSessionPersistenceTests: XCTestCase {
  func testIdenticalIDsUseIndependentRevisionsAndLeaveViewerRowsAlone() async throws {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let viewer = try StorageTestFixture.migratedDatabase()
    let viewerStore = SessionStore(database: viewer)
    try viewerStore.replaceCurrentSession(rows, updatedAt: rows.updatedAt)
    let viewerBefore = try viewerStore.currentSessionRows()
    let snapshot = ServerSessionSnapshot(rows: rows)
    let first = SessionPersistenceTransport(
      replies: [.layout("first", snapshot), .mutation("first-next", removedTabs: ["tab-a"])],
      identity: ServerIdentity(serverID: "first-host", epoch: "first-epoch"))
    let second = SessionPersistenceTransport(
      replies: [.layout("second", snapshot), .mutation("second-next", removedTabs: ["tab-a"])],
      identity: ServerIdentity(serverID: "second-host", epoch: "second-epoch"))
    let viewerTransport = SessionPersistenceTransport(replies: [])
    let local = ServerSessionPersistence(
      service: ServerSessionService(
        client: ServerServiceClient(transport: viewerTransport),
        identity: viewerTransport.identity),
      revision: "local",
      owner: .local(removedTabCleanup: { _, _ in XCTFail("Unexpected viewer cleanup") }))

    for (transport, expectedRevision) in [(first, "first"), (second, "second")] {
      let loaded = try await load(transport)
      let writer = forwardedWriter(loaded)
      XCTAssertTrue(writer.enqueue(rows) { result in
        if case .failure(let error) = result { XCTFail("Unexpected write failure: \(error)") }
      })
      try await writer.finishSaving()

      let submissions = await transport.submissions
      XCTAssertEqual(submissions.map(\.method), ["read", "replace"])
      XCTAssertEqual(submissions.last?.revision, expectedRevision)
      XCTAssertEqual(
        submissions.last?.snapshot?.workspaceTabs.map(\.id), rows.workspaceTabs.map(\.id))
    }

    try await local.finishSaving()
    let localSubmissions = await viewerTransport.submissions
    XCTAssertTrue(localSubmissions.isEmpty)
    XCTAssertEqual(try viewerStore.currentSessionRows(), viewerBefore)
  }

  func testOfflineDropsPendingWriteAndConflictReloadsWithoutLosingViewCapture() async throws {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let snapshot = ServerSessionSnapshot(rows: rows)
    let previous = SessionPersistenceTransport(
      replies: [.mutation("lost-reply")], pauseFirstSubmit: true,
      identity: ServerIdentity(serverID: "host", epoch: "old-epoch"))
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let viewState = SessionViewStateStore(root: root, serverID: "host")
    _ = viewState.load(rows)
    let oldWriter = forwardedWriter((
      service: ServerSessionService(
        client: ServerServiceClient(transport: previous), identity: previous.identity),
      revision: "before-drop"
    ), viewState: viewState)
    XCTAssertTrue(oldWriter.enqueue(rows) { result in
      if case .success = result { XCTFail("Accepted a reply after disconnect") }
    })
    await previous.waitForFirstSubmit()

    var dropped = false
    XCTAssertTrue(oldWriter.enqueue(rows) { result in
      if case .failure = result { dropped = true }
    })
    oldWriter.suspendForwardedWrites()
    XCTAssertTrue(dropped)
    XCTAssertFalse(oldWriter.acceptsStructuralActions)
    XCTAssertFalse(oldWriter.enqueue(rows) { _ in })
    await previous.resumeFirstSubmit()
    try await oldWriter.finishSaving()
    let previousSubmissions = await previous.submissions
    XCTAssertEqual(previousSubmissions.map(\.method), ["replace"])

    let replacement = SessionPersistenceTransport(
      replies: [
        .layout("after-reconnect", snapshot), .conflict, .layout("after-conflict", snapshot),
      ],
      identity: ServerIdentity(serverID: "host", epoch: "new-epoch"))
    let reconnected = try await load(replacement)
    var reload: Task<Load, Error>?
    let conflict = forwardedWriter(
      reconnected, viewState: viewState,
      onWriteFailure: { error in
        XCTAssertEqual(
          error as? ServerServiceError,
          .remote(code: "session_conflict", message: "Session operation: session_conflict"))
        reload = Task { try await self.load(replacement) }
      })
    let rejected = expectation(description: "Conflict completes the write")
    XCTAssertTrue(conflict.enqueue(rows) { _ in rejected.fulfill() })
    await fulfillment(of: [rejected], timeout: 5)
    XCTAssertFalse(conflict.acceptsStructuralActions)
    XCTAssertFalse(conflict.failed)

    var selection = rows
    let window = try XCTUnwrap(rows.windows.first)
    var payload = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(window.payload.utf8)) as? [String: Any])
    payload["isFullscreen"] = false
    selection.windows[0] = SessionWindowRow(
      id: window.id, selectedWorkspaceID: window.selectedWorkspaceID,
      payload: String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self),
      updatedAt: window.updatedAt)
    XCTAssertFalse(conflict.enqueue(selection) { _ in })
    let reloaded = try await XCTUnwrap(reload).value
    XCTAssertEqual(reloaded.revision, "after-conflict")
    let reopened = SessionViewStateStore(root: root, serverID: "host").load(rows)
    XCTAssertFalse(try XCTUnwrap(SessionRestorePlanner(defaultTerminalCWD: "/remote").plan(
      from: reopened, restoreOnStartup: .lastSession).window).isFullscreen)
    let submissions = await replacement.submissions
    XCTAssertEqual(submissions.map(\.method), ["read", "replace", "read"])
    XCTAssertEqual(submissions[1].revision, "after-reconnect")
  }

  func testUnavailableLayoutCanBeRetriedAndOnlyOwnerMayReset() async throws {
    let snapshot = ServerSessionSnapshot(rows: try SessionRestoreFixture.validTwoTabRows())
    let transport = SessionPersistenceTransport(replies: [
      .unavailable("storage_bootstrap_required"),
      .layout("reset-pending", snapshot, resetTerminals: ["pane-a"]),
      .layout("ready", snapshot),
    ])
    for (hostDefaults, methods) in [(false, Array(ServerSessionService.methods)), (true, [])] {
      do {
        _ = try await load(transport, hostDefaults: hostDefaults, methods: methods)
        XCTFail("Expected missing capability to block loading")
      } catch {
        XCTAssertEqual(reason(error), "Update Ibudo on mini")
      }
    }
    do {
      _ = try await load(transport, expectedEpoch: "stale")
      XCTFail("Expected stale endpoint to block loading")
    } catch {
      XCTAssertEqual(reason(error), "The connection to mini changed.")
    }
    for expected in [
      "Open Ibudo on mini to prepare its workspace storage.",
      "Open Ibudo on mini to finish resetting its workspace layout.",
    ] {
      do {
        _ = try await load(transport)
        XCTFail("Expected unavailable layout")
      } catch {
        XCTAssertEqual(reason(error), expected)
      }
    }
    let ready = try await load(transport)
    XCTAssertEqual(ready.revision, "ready")
    do {
      try await forwardedWriter(ready).reset()
      XCTFail("Expected forwarded queue to refuse reset")
    } catch ServerServiceError.unsupported {}
    do {
      try await ready.service.acknowledgeReset(["pane-a"])
      XCTFail("Expected forwarded service to refuse reset acknowledgement")
    } catch ServerServiceError.unsupported {}
    let methods = await transport.submissions.map(\.method)
    XCTAssertEqual(methods, ["read", "read", "read"])
  }

  private typealias Load = (service: ServerSessionService, revision: String)

  private func reason(_ error: Error) -> String {
    ServerSessionService.forwardedUnavailableReason(for: error, serverName: "mini")
  }

  private func load(
    _ transport: SessionPersistenceTransport, hostDefaults: Bool = true,
    methods: [String] = Array(ServerSessionService.methods), expectedEpoch: String? = nil
  ) async throws -> Load {
    let metadata: [String: Any] = [
      "hostname": "mini", "home": "/remote", "os": "darwin",
      "methods": methods, "hostDefaults": hostDefaults,
    ]
    let info = try JSONDecoder().decode(
      ServerInfo.self, from: JSONSerialization.data(withJSONObject: metadata))
    let cursor = ServerChangeCursor(identity: transport.identity, revision: 1)
    let loaded = try await ServerSessionService.loadForwarded(
      client: ServerServiceClient(transport: transport),
      handshake: ServerHandshake(info: info, cursor: cursor),
      expectedEpoch: expectedEpoch ?? transport.identity.epoch)
    return (loaded.service, loaded.layout.sessionRevision)
  }

  private func forwardedWriter(
    _ loaded: Load, viewState: SessionViewStateStore? = nil,
    onWriteFailure: @escaping (Error) -> Void = { XCTFail("Unexpected write failure: \($0)") }
  ) -> ServerSessionPersistence {
    ServerSessionPersistence(
      service: loaded.service, revision: loaded.revision,
      owner: .forwarded(onWriteFailure: onWriteFailure), viewState: viewState)
  }
}
