import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime
import XCTest

@MainActor
extension TerminalRuntimeClosePolicyTests {
  func testManagedSSHRowWithoutResourceOffersReconnectWithoutStarting() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    runtime.terminalRuntimeRegistry.destroy("pane-1")
    // Restore starts with a fresh registry, independent of the fixture's preparation history.
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    XCTAssertNil(registry.sshProcessSnapshot(for: "pane-1"))
    let localLaunches = adapter.prepareRequests.count
    let directSSHLaunches = adapter.sshPrepareRequests.count
    let pane = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first)
    XCTAssertNil(pane.sshTerminalContext?.serverResource)
    let resource = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: UUID().uuidString,
      generation: UUID().uuidString, terminalID: "ssh-terminal", profileID: UUID().uuidString,
      profileRevision: 1)
    let transport = ManagedSSHObservationTransport(resource: resource, state: nil)
    let managed = ManagedSSHConnectionRuntime(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)),
      registry: registry, workspaceStore: { runtime.workspaceStore },
      didUpdate: { _, _ in XCTFail("A row with no resource has nothing to publish") })
    defer { managed.cancelPreparations() }
    managed.prepare(pane, configuration: nil)
    try await observeSSHCondition { await transport.listings == 1 }
    let methods = await transport.methods
    XCTAssertEqual(methods.filter { $0 != "changes.wait" }, ["server.info", "ssh.connections.list"])
    XCTAssertNil(registry.managedSSHResource(for: "pane-1"))
    XCTAssertTrue(managed.canReconnect("pane-1"))

    XCTAssertEqual(adapter.prepareRequests.count, localLaunches)
    XCTAssertEqual(adapter.sshPrepareRequests.count, directSSHLaunches)
  }

  func testManagedSSHCloseDoesNotCallOwnerBeforeLayoutCommit() async throws {
    for hasResource in [false, true] {
      let runtime = try Self.runtime(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
      try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
      let resource = ServerSSHConnectionResource(
        owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: UUID().uuidString, generation: UUID().uuidString,
        terminalID: "terminal", profileID: UUID().uuidString, profileRevision: 1)
      let store = runtime.workspaceTabStore
      try Self.seedSSHRow(hasResource ? resource : nil, state: nil, paneID: "pane-1", in: runtime)
      let before = store.tabs
      let transport = ManagedSSHCloseUnavailableTransport()
      let managed = ManagedSSHConnectionRuntime(
        service: ServerSSHService(client: ServerServiceClient(transport: transport)),
        registry: runtime.terminalRuntimeRegistry, workspaceStore: { runtime.workspaceStore },
        didUpdate: { _, _ in XCTFail("Server state must not change before commit") })
      try await managed.close(paneIDs: ["pane-1"])
      let calls = await transport.calls
      XCTAssertEqual(calls, 0)
      XCTAssertEqual(store.tabs, before)
    }
  }

  func testRejectedManagedSSHRemovalLeavesOwnerUntouched() async throws {
    let transport = SessionPersistenceTransport(replies: [.conflict], pauseFirstSubmit: true)
    let database = try StorageTestFixture.migratedDatabase()
    let writer = ServerSessionPersistence(
      service: ServerSessionService(
        client: ServerServiceClient(transport: transport), identity: transport.identity),
      revision: "first", owner: .local(clientDatabase: database))
    let ssh = ManagedSSHCloseUnavailableTransport()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/nonexistent/close-policy-ibudo-test.sock"),
      configuration: nil, database: database, sshService: ServerSSHService(client: .init(transport: ssh)),
      serverSessionPersistence: writer,
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    let coordinator = try XCTUnwrap(runtime.sessionPersistenceCoordinator)
    let save = Task { await coordinator.writeNowAndWait(reason: "pane.close") }
    await transport.waitForFirstSubmit()
    let before = await ssh.calls
    await transport.resumeFirstSubmit()
    let saved = await save.value
    let after = await ssh.calls
    XCTAssertFalse(saved)
    XCTAssertEqual(after, before)
    XCTAssertTrue(writer.failed)
  }
}

private actor ManagedSSHCloseUnavailableTransport: ServerServiceTransport {
  var calls = 0

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    calls += 1
    throw URLError(.networkConnectionLost)
  }
}
