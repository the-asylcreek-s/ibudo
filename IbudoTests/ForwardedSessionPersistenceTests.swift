import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@MainActor
final class ForwardedSessionPersistenceTests: XCTestCase {
  func testInactiveGraphInstallsHostLayoutWithoutSavingOrMovingSelection() async throws {
    let rows = try liveLayoutRows()
    let transport = SessionPersistenceTransport(
      replies: [.layout("initial", ServerSessionSnapshot(rows: rows), resetCounter: 0)])
    let local = SessionPersistenceTransport(
      replies: [], identity: ServerIdentity(serverID: "viewer", epoch: "viewer-epoch"))
    let clientDatabase = try StorageTestFixture.migratedDatabase()
    let viewer = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/nonexistent/ibudo-live-viewer.sock"),
      filesServices: .localFixture, configuration: nil, database: clientDatabase,
      serverSessionPersistence: ServerSessionPersistence(
        service: .init(client: .init(transport: local), identity: local.identity),
        revision: "viewer", owner: .local(clientDatabase: nil)),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingSessionRestoreTerminalAdapter() })
    let runtime = RemoteServersRuntime(client: .init(transport: local)) { _, epoch in
      try await self.loadLayout(transport, expectedEpoch: epoch, liveLayout: true)
    }
    viewer.remoteServers = runtime
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    runtime.configureWorkspaceLoading(
      viewStateRoot: root, configuration: nil, trace: viewer.runtimeTraceRecorder,
      adapter: { _ in RecordingSessionRestoreTerminalAdapter() })
    runtime.apply(try listing([transport.identity]), identity: local.identity)
    for _ in 0..<200 {
      if runtime.graph(for: transport.identity.serverID) != nil { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let graph = try XCTUnwrap(runtime.graph(for: transport.identity.serverID))
    let workspaceID = graph.workspaceStore.selectedWorkspaceID
    let tabs = graph.workspaceStore.selectedTabStore
    let tabID = tabs.selectedTabID
    let paneID = tabs.selectedTab?.focusState.selectedPaneContentID
    XCTAssertFalse(graph.isDisplayed)
    let edit = try renamedLayout(rows, "Changed on host")
    await transport.publishLayout(.layout("foreign", edit, resetCounter: 0))
    for _ in 0..<200 {
      if graph.workspaceStore.workspaces.last?.name == "Changed on host" { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(graph.workspaceStore.workspaces.last?.name, "Changed on host")
    XCTAssertTrue(runtime.graph(for: transport.identity.serverID) === graph)
    XCTAssertEqual(graph.workspaceStore.selectedWorkspaceID, workspaceID)
    XCTAssertTrue(graph.workspaceStore.selectedTabStore === tabs)
    XCTAssertEqual(tabs.selectedTabID, tabID)
    XCTAssertEqual(tabs.selectedTab?.focusState.selectedPaneContentID, paneID)
    await runtime.finishWorkspaceSaving()
    await transport.finishWait()
    let localSubmissions = await local.submissions
    let remoteSubmissions = await transport.submissions
    XCTAssertEqual(remoteSubmissions.map(\.method), ["read", "read"])
    XCTAssertTrue(localSubmissions.isEmpty)
    XCTAssertTrue(try SessionStore(database: clientDatabase).currentSessionRows().windows.isEmpty)
  }

  func testIdenticalIDsSendIndependentTitleCommandsAndLeaveViewerRowsAlone() async throws {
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

    let clientDatabase = try StorageTestFixture.migratedDatabase()
    let viewerIdentity = ServerIdentity(serverID: "viewer", epoch: "viewer-epoch")
    let localServer = LocalServerService(socketPath: socketPath)
    let viewerWriter = ServerSessionPersistence(
      service: ServerSessionService(client: localServer.client, identity: viewerIdentity),
      revision: "viewer",
      owner: .local(clientDatabase: clientDatabase))
    let viewer = try RuntimeLaunchBootstrap.runtime(
      localServer: localServer, filesServices: .localFixture, configuration: nil,
      database: clientDatabase, sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      serverSessionPersistence: viewerWriter,
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingSessionRestoreTerminalAdapter() },
      localSnippetStore: SnippetStore(database: clientDatabase))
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
    let request = ActionRequest(id: "pane.rename", payload: [
      "workspace_tab_id": .string("tab-a"), "pane_id": .string("pane-a"), "title": .string("Owner"),
    ])
    for (graph, transport) in [(firstGraph, first), (secondGraph, second)] {
      let channel = RecordingCommandChannel.install(on: graph.sessionWriter)
      let result = try await graph.dispatchAsync(request)
      XCTAssertEqual(result, .succeeded(.init(actionID: request.id)))
      XCTAssertEqual(channel.sent, [
        .init(operation: "pane.rename", arguments: ["paneID": "pane-a", "title": "Owner"]),
      ])
      let submissions = await transport.submissions
      XCTAssertEqual(submissions.map(\.method), ["read"])
    }
    await runtime.finishWorkspaceSaving()
    let viewerMethods = try queuedViewerMethods(listener)
    XCTAssertFalse(
      viewerMethods.contains { $0.hasPrefix("session.") },
      "The local service received requests: \(viewerMethods)")
    let viewerRows = try SessionStore(database: clientDatabase).currentSessionRows()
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

  func testOfflineDropsPendingWriteAndConflictReloadsWithoutLosingViewState() async throws {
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
    let scheduler = TestSessionPersistenceScheduler()
    viewState.bind(scheduler: scheduler) { SessionViewStateRows.extract(selection) }
    viewState.markDirty()
    scheduler.runScheduled()
    let reloaded = try await XCTUnwrap(reload).value
    XCTAssertEqual(reloaded.revision, "after-conflict")
    let reopened = SessionViewStateStore(root: root, serverID: "host").load(rows)
    XCTAssertFalse(try XCTUnwrap(SessionRestorePlanner(defaultTerminalCWD: "/remote").plan(
      from: reopened).window).isFullscreen)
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

  func testEmptyOwnerAndViewerRestoreServerIDs() async throws {
    let empty = ServerSessionSnapshot(
      windows: [], workspaces: [], workspaceTabs: [], paneTabs: [], layoutSnapshots: [])
    let rows = try SessionRestoreFixture.bootstrappedRows()
    let owner = SessionPersistenceTransport(replies: [
      .layout("empty", empty), .bootstrap, .layout("ready", .init(rows: rows)),
    ])
    let viewer = SessionPersistenceTransport(replies: [
      .layout("empty", empty), .bootstrapTimeout, .layout("ready", .init(rows: rows)),
    ])
    let service = ServerSessionService(client: .init(transport: owner), identity: owner.identity)
    let localServer = LocalServerService(socketPath: "/nonexistent/ibudo-session-bootstrap.sock")
    let ownerLayout = try await LocalTerminalServer.readSession(afterCleaningUp: service, on: localServer)
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
      from: ownerLayout.layout.value.snapshot.storageRows)
    XCTAssertFalse(ownerLayout.didReset)
    XCTAssertEqual(plan.selectedTabID?.rawValue, "server-tab")
    XCTAssertEqual(plan.restoredTerminalPaneIDs.map(\.rawValue), ["server-pane"])

    let loaded = try await loadLayout(viewer)
    let graph = try makeGraph(loaded)
    XCTAssertEqual(graph.workspaceStore.selectedTabStore.selectedTabID.rawValue, "server-tab")
    XCTAssertEqual(
      graph.workspaceStore.selectedTabStore.selectedTab?.focusState.selectedPaneContentID?.rawValue,
      "server-pane")
    for transport in [owner, viewer] {
      let methods = await transport.submissions.map(\.method)
      XCTAssertEqual(methods, ["read", "bootstrap", "read"])
    }
  }

  func testNonemptyViewerWithEmptyConfigurationOnlyReads() async throws {
    let rows = try SessionRestoreFixture.bootstrappedRows()
    let transport = SessionPersistenceTransport(replies: [.layout("ready", .init(rows: rows))])
    let graph = try makeGraph(try await loadLayout(transport))
    XCTAssertEqual(graph.workspaceStore.selectedTabStore.selectedTabID.rawValue, "server-tab")
    let methods = await transport.submissions.map(\.method)
    XCTAssertEqual(methods, ["read"])
  }

  private func makeGraph(_ loaded: RemoteServersRuntime.LayoutLoad) throws -> ForwardedWorkspaceGraph {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    return try ForwardedWorkspaceGraph(
      handshake: loaded.handshake, service: loaded.service, layout: loaded.layout.value,
      viewStateRoot: root,
      configuration: RuntimeLaunchBootstrapSessionRestoreTests.configuration(restoreOnStartup: .empty),
      trace: RuntimeTraceRecorder(lineSink: { _ in }), adapter: RecordingSessionRestoreTerminalAdapter(),
      onWriteFailure: { _ in XCTFail("Unexpected write failure") }, onReconnect: {})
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
    return (result.service, result.layout.value.sessionRevision)
  }

  private func loadLayout(
    _ transport: SessionPersistenceTransport, hostDefaults: Bool = true,
    methods: [String] = Array(ServerSessionService.methods), expectedEpoch: String? = nil,
    liveLayout: Bool = false
  ) async throws -> RemoteServersRuntime.LayoutLoad {
    let metadata: [String: Any] = [
      "hostname": "mini", "home": "/remote", "os": "darwin",
      "methods": methods, "hostDefaults": hostDefaults, "sessionLayoutCleanup": liveLayout,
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

@MainActor
func renamedLayout(_ rows: SessionRowSnapshot, _ name: String) throws -> ServerSessionSnapshot {
  var edited = rows
  let index = try XCTUnwrap(edited.workspaces.indices.last)
  let row = edited.workspaces[index]
  var payload = try XCTUnwrap(
    JSONSerialization.jsonObject(with: Data(row.payload.utf8)) as? [String: Any])
  payload["name"] = name
  edited.workspaces[index] = SessionWorkspaceRow(
    id: row.id, windowID: row.windowID, position: row.position,
    payload: String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self),
    updatedAt: row.updatedAt)
  return ServerSessionSnapshot(rows: edited)
}

func liveLayoutRows() throws -> SessionRowSnapshot {
  var rows = try SessionRestoreFixture.validTwoTabRows()
  let feature = try SessionRestoreFixture.rows(
    workspaceRows: [SessionRestoreFixture.workspaceRow(
      id: "feature", position: 2, name: "Feature", selectedTabID: "tab-feature")],
    tabs: [SessionRestoreFixture.tabPayload(id: "tab-feature")],
    tabWorkspaceIDs: ["feature"],
    panes: [SessionRestoreFixture.panePayload(id: "pane-feature", tabID: "tab-feature")],
    layouts: [SessionRestoreFixture.layoutPayload(
      tabID: "tab-feature", paneIDs: ["pane-feature"], slotIDs: ["slot-feature"])])
  rows.workspaces += feature.workspaces
  rows.workspaceTabs += feature.workspaceTabs
  rows.paneTabs += feature.paneTabs
  rows.layoutSnapshots += feature.layoutSnapshots
  return rows
}
