import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime
import XCTest

extension RecordingClosePolicyTerminalRuntimeAdapter: ManagedSSHTerminalRuntimeAdapter {
  func prepareManagedSSH(
    _ request: ManagedSSHTerminalPreparationRequest, generation: SSHProcessGeneration
  ) -> TerminalAdapterPrepareResult {
    .running(request.paneContentID)
  }
}

@MainActor
extension TerminalRuntimeClosePolicyTests {
  func testManagedSSHPreparationAttachesToPreviouslyLaunchedConnection() async throws {
    let (runtime, managed, owner, resource) = try await makeManagedSSHObservation()
    defer { managed.cancelPreparations() }
    XCTAssertNotNil(runtime.terminalRuntimeRegistry.managedSSHResource(for: "pane-1"))
    XCTAssertEqual(runtime.terminalRuntimeRegistry.managedSSHResource(for: "pane-1"), resource)
    let methods = await owner.methods
    XCTAssertFalse(methods.contains("ssh.exchange.begin"))
    XCTAssertEqual(methods.filter { $0 == "ssh.connections.list" }.count, 1)
  }

  func testManagedSSHObservationSurvivesUnansweredWaitAndCancelsOnDetach() async throws {
    let (runtime, managed, owner, resource) = try await makeManagedSSHObservation()
    defer { managed.cancelPreparations() }
    await owner.dropNextWait()
    try await observeSSHCondition { await owner.listings == 2 }
    XCTAssertEqual(runtime.terminalRuntimeRegistry.managedSSHResource(for: "pane-1"), resource)
    managed.cancelPreparations()
    runtime.terminalRuntimeRegistry.detachFromLayout("pane-1")
    await owner.publish(state: "failed")
    try await Task.sleep(for: .milliseconds(50))
    let listings = await owner.listings
    XCTAssertEqual(listings, 2)
    XCTAssertNil(runtime.terminalRuntimeRegistry.managedSSHResource(for: "pane-1"))
    let methods = await owner.methods
    XCTAssertFalse(methods.contains("ssh.exchange.begin"))
  }

  func testManagedSSHObservationFollowsEndedAndReplacedResources() async throws {
    let (runtime, managed, owner, initial) = try await makeManagedSSHObservation()
    defer { managed.cancelPreparations() }
    await owner.publish(state: "failed")
    try await observeSSHCondition {
      runtime.workspaceTabStore.selectedTab?.paneContents.first?.sshTerminalContext?.startupProgress?.canReconnect == true
    }
    let replaced = await owner.replaceConnection()
    try Self.seedSSHRow(replaced, state: .connected, paneID: "pane-1", in: runtime)
    managed.rowsChanged()
    let deadline = ContinuousClock.now + .seconds(3)
    while ContinuousClock.now < deadline {
      if let resource = runtime.terminalRuntimeRegistry.managedSSHResource(for: "pane-1"),
        resource != initial
      { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let replacement = runtime.terminalRuntimeRegistry.managedSSHResource(for: "pane-1")
    let methods = await owner.methods
    XCTAssertNotNil(replacement, "\(methods)")
    XCTAssertNotEqual(replacement, initial, "\(methods)")
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.first?.sshTerminalContext?.startupProgress?.canReconnect, false)
  }

  /// Writes the server-owned keys on a pane row, as the server does.
  static func seedSSHRow(
    _ resource: ServerSSHConnectionResource?, state: ServerSSHConnectionSnapshot.State?,
    paneID: PaneContentID, in runtime: IbudoRuntime
  ) throws {
    let store = runtime.workspaceTabStore
    var pane = try XCTUnwrap(store.selectedTab?.paneContents.first { $0.id == paneID })
    pane.sshTerminalContext?.serverResource = resource
    pane.sshTerminalContext?.connection = state.map { SSHConnectionRowState(state: $0) }
    store.replacePaneContent(paneID, with: pane, in: store.selectedTabID)
  }

  func makeManagedSSHObservation(state: String? = "connected") async throws
    -> (IbudoRuntime, ManagedSSHConnectionRuntime, ManagedSSHObservationTransport, ServerSSHConnectionResource)
  {
    let runtime = try Self.runtime(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    runtime.terminalRuntimeRegistry.detachFromLayout("pane-1")
    let unbound = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first)
    guard case .profile(let id, let revision, _) = unbound.sshTerminalContext?.launchIdentity
    else { throw ServerServiceError.invalidResponse }
    let resource = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: UUID().uuidString,
      generation: UUID().uuidString, terminalID: "ssh-terminal", profileID: id.uuidString,
      profileRevision: revision.rawValue)
    try Self.seedSSHRow(
      resource, state: state.flatMap(ServerSSHConnectionSnapshot.State.init(rawValue:)),
      paneID: "pane-1", in: runtime)
    let pane = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first)
    let transport = ManagedSSHObservationTransport(resource: resource, state: state)
    let managed = ManagedSSHConnectionRuntime(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)),
      registry: runtime.terminalRuntimeRegistry, workspaceStore: { runtime.workspaceStore },
      didUpdate: { _, _ in })
    managed.prepare(pane, configuration: nil)
    try await observeSSHCondition {
      runtime.terminalRuntimeRegistry.managedSSHResource(for: "pane-1") == resource
    }
    return (runtime, managed, transport, resource)
  }

  func observeSSHCondition(_ condition: @MainActor () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(4)
    while !(await condition()), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    let reached = await condition()
    XCTAssertTrue(reached)
  }
}

actor ManagedSSHObservationTransport: ServerServiceTransport {
  private var resource: ServerSSHConnectionResource
  private var state: String?
  private var revision: UInt64 = 1
  private var dropWait = false
  private(set) var methods: [String] = []
  private(set) var listings = 0

  init(resource: ServerSSHConnectionResource, state: String?) {
    self.resource = resource
    self.state = state
  }

  func publish(state: String) {
    self.state = state
    revision += 1
  }

  func dropNextWait() { dropWait = true }

  func replaceConnection() -> ServerSSHConnectionResource {
    let connectionID = UUID().uuidString
    resource = ServerSSHConnectionResource(
      owner: resource.owner, connectionID: connectionID, generation: UUID().uuidString,
      terminalID: "ssh-\(connectionID)", profileID: resource.profileID,
      profileRevision: resource.profileRevision)
    publish(state: "connected")
    return resource
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let call = try XCTUnwrap(envelope["service"] as? [String: Any])
    let method = try XCTUnwrap(call["method"] as? String)
    methods.append(method)
    let result: [String: Any]
    switch method {
    case "server.info":
      result = ["hostname": "owner", "home": "/owner", "os": "darwin", "methods": []]
    case "ssh.connections.list":
      listings += 1
      result = ["connections": try state.map { state in
        let value = try JSONSerialization.jsonObject(with: JSONEncoder().encode(resource))
        return [["paneID": "pane-1", "state": state, "closed": false, "resource": value] as [String: Any]]
      } ?? []]
    case "changes.wait":
      let payload = try XCTUnwrap(call["payload"] as? [String: Any])
      let after = try XCTUnwrap(payload["after"] as? UInt64)
      while revision == after {
        if dropWait {
          dropWait = false
          throw ServerServiceError.timeout
        }
        try await Task.sleep(for: .milliseconds(10))
      }
      result = [:]
    default:
      throw ServerServiceError.unsupported
    }
    return try serviceResponse(call, owner: resource.owner, result: result, revision: revision)
  }
}
