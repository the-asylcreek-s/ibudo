import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@MainActor
final class LiveSessionLayoutTests: XCTestCase {
  override func setUp() {
    super.setUp()
    RemoteServersRuntime.retryDelayForTesting = .milliseconds(10)
  }

  override func tearDown() {
    RemoteServersRuntime.retryDelayForTesting = nil
    super.tearDown()
  }

  func testConcurrentHostWaitsCancelIndependentlyAndWakeTogether() async throws {
    let transport = SessionPersistenceTransport(replies: [])
    let client = ServerServiceClient(transport: transport)
    let cursor = ServerChangeCursor(identity: transport.identity, revision: 1)
    let cancelled = expectation(description: "Cancelled wait ended")
    let woke = expectation(description: "Both remaining waits saw the commit")
    woke.expectedFulfillmentCount = 2
    let cancelledWait = Task {
      do {
        _ = try await client.waitForChanges(after: cursor)
        XCTFail("Cancelled wait returned a cursor")
      } catch is CancellationError {
      } catch {
        XCTFail("Unexpected cancellation error: \(error)")
      }
      cancelled.fulfill()
    }
    for _ in 0..<2 {
      Task {
        do {
          let next = try await client.waitForChanges(after: cursor)
          XCTAssertEqual(next.revision, 2)
        } catch {
          XCTFail("A separate wait failed: \(error)")
        }
        woke.fulfill()
      }
    }
    try await eventually { await transport.waits.count == 3 }
    cancelledWait.cancel()
    await fulfillment(of: [cancelled], timeout: 5)
    await transport.publishLayout(.mutation("commit"))
    await fulfillment(of: [woke], timeout: 5)
  }

  func testResetClosesThenAcknowledgesThenBootstraps() async throws {
    let empty = ServerSessionSnapshot(
      windows: [], workspaces: [], workspaceTabs: [], paneTabs: [], layoutSnapshots: [])
    let fresh = try SessionRestoreFixture.bootstrappedRows()
    for bootstrapFails in [false, true] {
      let fixture = try await Fixture(forwarded: false)
      try await eventually { fixture.sources.count == 1 }
      let keys = try SessionResetTerminalIntent.keys(for: fixture.rows.paneTabs)
      for reply in [
        .layout("initial", .init(rows: fixture.rows), resetCounter: 0), .mutation("reset"),
        .layout("reset", empty, resetTerminals: keys, resetCounter: 1), .mutation("acknowledged"),
        .layout("reset", empty, resetCounter: 1),
        bootstrapFails ? .unavailable("cwd_unavailable") : .bootstrap,
      ] as [SessionPersistenceTransport.Reply] {
        await fixture.transport.enqueueReply(reply)
      }
      if !bootstrapFails {
        await fixture.transport.enqueueReply(.layout("bootstrapped", .init(rows: fresh), resetCounter: 1))
      }
      var failureReported = false
      fixture.writer.onLocalFailure = { failureReported = true }
      try await fixture.coordinator.resetServerSessionRestore()
      XCTAssertEqual(fixture.writer.failed, bootstrapFails)
      XCTAssertEqual(failureReported, bootstrapFails)
      let submissions = await fixture.transport.submissions
      let methods = ["read", "read", "reset", "read", "close", "acknowledgeReset", "read", "bootstrap"]
      XCTAssertEqual(submissions.map(\.method), bootstrapFails ? methods : methods + ["read"])
      XCTAssertEqual(submissions.compactMap(\.resetTerminals), Array(repeating: keys, count: 3))
      if !bootstrapFails {
        XCTAssertEqual(fixture.writer.revision, "bootstrapped")
        XCTAssertEqual(fixture.store.selectedTabStore.selectedTabID.rawValue, "server-tab")
        XCTAssertEqual(
          fixture.store.selectedTabStore.selectedTab?.focusState.selectedPaneContentID?.rawValue,
          "server-pane")
        try await eventually { fixture.sources.count == 2 }
      }
      try await fixture.stop()
    }
  }

  @MainActor
  struct Fixture {
    let rows: SessionRowSnapshot
    let transport: SessionPersistenceTransport
    let sources: StreamSources
    let viewer: IbudoRuntime
    let remote: RemoteServersRuntime?
    let store: WorkspaceStore
    let writer: ServerSessionPersistence
    let coordinator: SessionPersistenceCoordinator
    let projection: WorkspaceTabActionContextProjection?
    let root: URL
    let viewerIdentity = ServerIdentity(serverID: "viewer", epoch: "viewer-epoch")
    let savedServerID = UUID()

    init(
      forwarded: Bool, adapter: RecordingClosePolicyTerminalRuntimeAdapter? = nil,
      initialRows: SessionRowSnapshot? = nil,
      serverExitPolicy: TerminalLastPaneExitPolicy? = nil,
      localConfiguration: ConfigurationBootstrapResult? = nil,
      localScheduler: SessionPersistenceScheduling = SessionPersistenceDispatchScheduler(),
      forwardedAdapter: (@MainActor (ServerConnection) -> TerminalRuntimeAdapter)? = nil,
      sharedTransport: SessionPersistenceTransport? = nil,
      loadLayout: RemoteServersRuntime.LayoutLoader? = nil
    ) async throws {
      let rows = try initialRows ?? liveLayoutRows()
      self.rows = rows
      let transport = sharedTransport ?? SessionPersistenceTransport(
        replies: [.layout("initial", ServerSessionSnapshot(rows: rows), resetCounter: 0)])
      self.transport = transport
      let sources = StreamSources()
      self.sources = sources
      if let serverExitPolicy { await transport.setTerminalExitPolicy(serverExitPolicy) }
      root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      let client = ServerServiceClient(transport: transport)
      let service = ServerSessionService(client: client, identity: transport.identity)
      let localServer = LocalServerService(socketPath: "/nonexistent/ibudo-live-local.sock")
      let database = try StorageTestFixture.migratedDatabase()
      let viewState = SessionViewStateStore(root: root, serverID: transport.identity.serverID)
      let loaded = forwarded ? nil : try await service.read()
      let plan = try loaded.map {
        try SessionRestorePlanner(defaultTerminalCWD: "/repo").plan(
          from: viewState.load($0.value.snapshot.storageRows))
      }
      let localWriter = loaded.map {
        ServerSessionPersistence(
          service: service, revision: $0.value.sessionRevision,
          owner: .local(clientDatabase: nil), viewState: viewState,
          readAfterReset: {
            try await LocalTerminalServer.readSession(
              afterCleaningUp: service, on: localServer,
              close: { await transport.closeResetTerminals($0) }).layout
          })
      }
      let viewer = try RuntimeLaunchBootstrap.runtime(
        localServer: localServer, filesServices: .localFixture, configuration: localConfiguration, database: database,
        restorePlan: plan, serverSessionPersistence: localWriter,
        windowMetadataProvider: {
          SessionPersistenceWindowSnapshotContext(windowID: SessionRestoreFixture.windowID)
        },
        sessionPersistenceScheduler: localScheduler,
        terminalRuntimeAdapterFactory: { _, _, _ in
          if let adapter { return adapter }
          return RecordingSessionRestoreTerminalAdapter()
        })
      self.viewer = viewer
      if let loaded, let localWriter {
        let projection = WorkspaceTabActionContextProjection(
          workspaceTabStore: viewer.workspaceStore.selectedTabStore,
          bonsplitSurfaceRegistry: viewer.bonsplitWorkspaceTabSurfaceRegistry,
          onSessionLayoutChanged: {
            viewer.recordObservedSessionLayoutMutation()
          })
        self.projection = projection
        remote = nil
        store = viewer.workspaceStore
        writer = localWriter
        coordinator = try XCTUnwrap(viewer.sessionPersistenceCoordinator)
        viewer.observeLocalSessionLayout(
          loaded, projection: projection, defaultTerminalCWD: "/repo",
          streamSource: { sources.make() })
      } else {
        let runtime = RemoteServersRuntime(
          client: localServer.client,
          loadLayout: loadLayout ?? { _, epoch in
            let info = try JSONDecoder().decode(ServerInfo.self, from: Data("""
              {"hostname":"host","home":"/repo","os":"darwin","hostDefaults":true,
               "sessionLayoutCleanup":true,
               "methods":\(Self.encodedMethods(hasTerminalPolicy: serverExitPolicy != nil)),
               "whenLastPaneExits":"\((serverExitPolicy ?? .default).rawValue)"}
              """.utf8))
            let handshake = ServerHandshake(
              info: info, cursor: ServerChangeCursor(identity: transport.identity, revision: 99))
            let loaded = try await ServerSessionService.loadForwarded(
              client: client, handshake: handshake, expectedEpoch: epoch)
            return (handshake, loaded.service, loaded.layout)
        })
        viewer.remoteServers = runtime
        remote = runtime
        projection = nil
        runtime.configureWorkspaceLoading(
          viewStateRoot: root, configuration: nil, trace: viewer.runtimeTraceRecorder,
          adapter: forwardedAdapter ?? { _ in
            if let adapter { return adapter }
            return RecordingSessionRestoreTerminalAdapter()
          },
          streamSource: { sources.make() })
        runtime.apply(
          try Self.listing(owner: transport.identity, id: savedServerID), identity: viewerIdentity)
        try await eventually { runtime.graph(for: transport.identity.serverID) != nil }
        let graph = try XCTUnwrap(runtime.graph(for: transport.identity.serverID))
        graph.isDisplayed = true
        store = graph.workspaceStore
        writer = graph.sessionWriter
        coordinator = graph.sessionPersistenceCoordinator
      }
    }

    func sendSnapshot(_ rows: SessionRowSnapshot, sequence: UInt64, revision: String) {
      sources.continuations[sources.count - 1].yield(
        StreamFixtures.snapshot(
          identity: transport.identity, rows: rows, sequence: sequence, revision: revision))
    }

    func stop() async throws {
      try await writer.finishSaving()
      try retireRemoteGraph()
      try? FileManager.default.removeItem(at: root)
    }

    func retireRemoteGraph() throws {
      if let remote {
        remote.apply(try Self.listing(owner: nil, id: savedServerID), identity: viewerIdentity)
      }
    }

    private static func encodedMethods(hasTerminalPolicy: Bool) throws -> String {
      var methods = ServerSessionService.methods.union([ServerSessionStream.method]).sorted()
      if hasTerminalPolicy { methods.append("terminal.policy.set") }
      return String(decoding: try JSONEncoder().encode(methods), as: UTF8.self)
    }

    private static func listing(
      owner: ServerIdentity?, id: UUID, socket: String = "/fixture/live.sock"
    ) throws -> RemoteServersSnapshot {
      let servers: [[String: Any]] = owner.map { owner in
        [[
          "id": id.uuidString, "profileID": UUID().uuidString,
          "installationID": owner.serverID, "displayName": "Host", "status": "connected",
          "endpoint": ["socketPath": socket, "epoch": owner.epoch],
        ]]
      } ?? []
      return try JSONDecoder().decode(
        RemoteServersSnapshot.self, from: JSONSerialization.data(withJSONObject: [
          "local": ["hostname": "viewer", "protocolVersion": 3], "servers": servers,
        ]))
    }
  }
}

@MainActor
func eventually(
  _ file: StaticString = #filePath, _ line: UInt = #line, _ condition: () async -> Bool
) async throws {
  for _ in 0..<200 {
    if await condition() { return }
    try await Task.sleep(for: .milliseconds(10))
  }
  _ = try XCTUnwrap(nil as Bool?, "Timed out waiting for fixture", file: file, line: line)
}
