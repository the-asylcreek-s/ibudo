import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@MainActor
final class ForwardedSessionPersistenceTests: XCTestCase {
  func testIdenticalIDsUseIndependentRevisionsAndLeaveViewerRowsAlone() async throws {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let snapshot = ServerSessionSnapshot(rows: rows)
    let first = SessionPersistenceTransport(
      replies: [.layout("first", snapshot), .mutation("first-next"), .mutation("first-last")],
      identity: ServerIdentity(serverID: "first-host", epoch: "first-epoch"))
    let second = SessionPersistenceTransport(
      replies: [.layout("second", snapshot), .mutation("second-next"), .mutation("second-last")],
      identity: ServerIdentity(serverID: "second-host", epoch: "second-epoch"))

    let root = URL.temporaryDirectory.appendingPathComponent("b5-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let socketPath = root.appendingPathComponent("viewer.sock").path
    let listener = try listenOnViewerSocket(socketPath)
    defer { Darwin.close(listener) }

    let viewerDB = try StorageTestFixture.migratedDatabase()
    let viewerIdentity = ServerIdentity(serverID: "viewer", epoch: "viewer-epoch")
    let localServer = LocalServerService(socketPath: socketPath)
    let viewerWriter = ServerSessionPersistence(
      service: ServerSessionService(client: localServer.client, identity: viewerIdentity),
      revision: "viewer",
      owner: .local(removedTabCleanup: viewerDB.requestFileSearchCleanup))
    let viewer = try RuntimeLaunchBootstrap.runtime(
      localServer: localServer, filesServices: .localFixture, configuration: nil,
      database: viewerDB, sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      serverSessionPersistence: viewerWriter,
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingSessionRestoreTerminalAdapter() },
      localSnippetStore: SnippetStore(database: viewerDB))
    // Use the viewer's actual local connection as in app composition, with scripted remote peers.
    viewer.remoteServers = RemoteServersRuntime(client: viewer.localServer.client) { _, epoch in
      try await self.loadLayout(
        epoch == first.identity.epoch ? first : second, expectedEpoch: epoch)
    }
    let runtime = viewer.remoteServers
    runtime.configureWorkspaceLoading(
      viewStateRoot: root, configuration: viewer.configuration, trace: viewer.runtimeTraceRecorder,
      adapter: { _ in RecordingSessionRestoreTerminalAdapter() })
    runtime.apply(try listing([first.identity, second.identity]), identity: viewerIdentity)

    for _ in 0..<200 {
      if runtime.workspaceSections.filter({ $0.status == .connected }).count == 2 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let firstGraph = try XCTUnwrap(runtime.graph(for: first.identity.serverID))
    let secondGraph = try XCTUnwrap(runtime.graph(for: second.identity.serverID))
    for round in 1...2 {
      var payload: [String: ActionPayload] = ["workspace_tab_id": .string("tab-a")]
      if round == 2 { payload["before_workspace_tab_id"] = .string("tab-b") }
      for graph in [firstGraph, secondGraph] {
        guard case .succeeded = graph.dispatch(
          ActionRequest(id: "workspace_tab.reorder", payload: payload)
        ) else { return XCTFail("Could not reorder tab-a in \(graph.serverID)") }
      }
      for _ in 0..<200 {
        let counts = (await first.submissions.count, await second.submissions.count)
        if counts == (round + 1, round + 1) { break }
        try await Task.sleep(for: .milliseconds(10))
      }
    }
    await runtime.finishWorkspaceSaving()

    for (transport, expected) in [
      (first, ["first", "first-next"]), (second, ["second", "second-next"]),
    ] {
      let submissions = await transport.submissions
      XCTAssertEqual(submissions.map(\.method), ["read", "replace", "replace"])
      XCTAssertEqual(submissions.compactMap(\.revision), expected)
      XCTAssertEqual(
        submissions.dropFirst().compactMap { $0.snapshot?.workspaceTabs.map(\.id) },
        [["tab-b", "tab-a"], ["tab-a", "tab-b"]])
    }
    let viewerMethods = try queuedViewerMethods(listener)
    XCTAssertFalse(
      viewerMethods.contains { $0.hasPrefix("session.") },
      "The local service received requests: \(viewerMethods)")
    let viewerRows = try SessionStore(database: viewerDB).currentSessionRows()
    XCTAssertTrue(viewerRows.windows.isEmpty)
    XCTAssertTrue(viewerRows.workspaces.isEmpty)
    XCTAssertTrue(viewerRows.workspaceTabs.isEmpty)
    XCTAssertTrue(viewerRows.paneTabs.isEmpty)
    XCTAssertTrue(viewerRows.layoutSnapshots.isEmpty)
  }

  private func listenOnViewerSocket(_ path: String) throws -> Int32 {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let pathBytes = Array(path.utf8) + [0]
    guard pathBytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
      throw POSIXError(.ENAMETOOLONG)
    }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: pathBytes) }
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    let length = socklen_t(address.sun_len)
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, length)
      }
    }
    guard bound == 0, Darwin.listen(fd, 16) == 0 else {
      Darwin.close(fd)
      throw POSIXError(.EIO)
    }
    return fd
  }

  private func queuedViewerMethods(_ listener: Int32) throws -> [String] {
    struct Request: Decodable {
      struct Service: Decodable { let method: String }
      let service: Service?
    }

    var methods: [String] = []
    var pending = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
    while Darwin.poll(&pending, 1, 0) == 1 {
      let fd = Darwin.accept(listener, nil, nil)
      guard fd >= 0 else { throw POSIXError(.EIO) }
      defer { Darwin.close(fd) }
      var timeout = timeval(tv_sec: 1, tv_usec: 0)
      setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
      var frame = Data()
      var buffer = [UInt8](repeating: 0, count: 4096)
      while !frame.contains(10) {
        let count = buffer.withUnsafeMutableBytes {
          Darwin.read(fd, $0.baseAddress, $0.count)
        }
        if count < 0 && errno == EINTR { continue }
        if count == 0 || (count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) { break }
        guard count > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        frame.append(contentsOf: buffer.prefix(count))
      }
      guard !frame.isEmpty else { continue }
      let newline = try XCTUnwrap(frame.firstIndex(of: 10))
      if let method = try JSONDecoder().decode(Request.self, from: frame[..<newline]).service?.method {
        methods.append(method)
      }
    }
    return methods
  }

  private func listing(_ servers: [ServerIdentity]) throws -> RemoteServersSnapshot {
    let rows = servers.map { server in
      [
        "id": UUID().uuidString, "profileID": UUID().uuidString,
        "installationID": server.serverID, "displayName": server.serverID, "status": "connected",
        "endpoint": ["socketPath": "/fixture/\(server.serverID).sock", "epoch": server.epoch],
      ] as [String: Any]
    }
    let data = try JSONSerialization.data(withJSONObject: [
      "local": ["hostname": "viewer", "protocolVersion": 3], "servers": rows,
    ])
    return try JSONDecoder().decode(RemoteServersSnapshot.self, from: data)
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
        XCTAssertEqual(reason(error), "Update Ibudo on mini.")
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
    let result = try await loadLayout(
      transport, hostDefaults: hostDefaults, methods: methods, expectedEpoch: expectedEpoch)
    return (result.service, result.layout.sessionRevision)
  }

  private func loadLayout(
    _ transport: SessionPersistenceTransport, hostDefaults: Bool = true,
    methods: [String] = Array(ServerSessionService.methods), expectedEpoch: String? = nil
  ) async throws -> RemoteServersRuntime.LayoutLoad {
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
    return (ServerHandshake(info: info, cursor: cursor), loaded.service, loaded.layout)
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
