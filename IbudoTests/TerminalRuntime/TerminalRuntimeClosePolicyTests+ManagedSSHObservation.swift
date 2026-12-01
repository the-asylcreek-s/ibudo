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

  func testManagedSSHPreparationWithoutBindingOffersReconnectWithoutStarting() async throws {
    let (runtime, managed, owner, _) = try await makeManagedSSHObservation(state: nil)
    defer { managed.cancelPreparations() }
    XCTAssertNil(runtime.terminalRuntimeRegistry.managedSSHResource(for: "pane-1"))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.first?.sshTerminalContext?.managedBindingState, .missing)
    let methods = await owner.methods
    XCTAssertFalse(methods.contains("ssh.exchange.begin"))
  }

  func testPendingManagedSSHConnectSuppressesMissingBindingFallback() async throws {
    let (runtime, managed, owner, _) = try await makeManagedSSHObservation(
      state: nil, waitForObservation: false)
    defer { managed.cancelPreparations() }
    let connect = Task { await managed.connect("pane-1") }
    defer { connect.cancel() }
    try await observeSSHCondition {
      let pending = await owner.isConnectPending
      let listings = await owner.listings
      return pending && listings == 1
    }
    try await Task.sleep(for: .milliseconds(100))

    let context = { runtime.workspaceTabStore.selectedTab?.paneContents.first?.sshTerminalContext }
    XCTAssertEqual(context()?.managedBindingState, .awaiting)
    XCTAssertEqual(context()?.processState, .launching)
    _ = await managed.reconnect("pane-1")
    let methods = await owner.methods
    XCTAssertFalse(methods.contains("ssh.reconnect"))

    await owner.failConnect()
    await connect.value
    XCTAssertEqual(context()?.managedBindingState, .missing)
  }

  func testManagedSSHObservationSurvivesUnansweredWaitAndCancelsOnDetach() async throws {
    let (runtime, managed, owner, resource) = try await makeManagedSSHObservation()
    defer { managed.cancelPreparations() }
    await owner.dropNextWait()
    try await observeSSHCondition { await owner.listings == 2 }
    XCTAssertEqual(runtime.terminalRuntimeRegistry.managedSSHResource(for: "pane-1"), resource)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.first?.sshTerminalContext?.processState, .running)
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
    await owner.replaceConnection()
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

  func makeManagedSSHObservation(state: String? = "connected", waitForObservation: Bool = true) async throws
    -> (IbudoRuntime, ManagedSSHConnectionRuntime, ManagedSSHObservationTransport, ServerSSHConnectionResource)
  {
    let runtime = try Self.runtime(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    runtime.terminalRuntimeRegistry.detachFromLayout("pane-1")
    let pane = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first)
    guard case .profile(let id, let revision, _) = pane.sshTerminalContext?.launchIdentity
    else { throw ServerServiceError.invalidResponse }
    let resource = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: UUID().uuidString,
      generation: UUID().uuidString, terminalID: "ssh-terminal", profileID: id.uuidString,
      profileRevision: revision.rawValue)
    let transport = ManagedSSHObservationTransport(resource: resource, state: state)
    let managed = ManagedSSHConnectionRuntime(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)),
      registry: runtime.terminalRuntimeRegistry, workspaceStore: { runtime.workspaceStore },
      didUpdate: { _, _ in }, bindingWait: .milliseconds(30))
    managed.prepare(pane, configuration: nil)
    if waitForObservation {
      try await observeSSHCondition {
        let context = runtime.workspaceTabStore.selectedTab?.paneContents.first?.sshTerminalContext
        return state == nil ? context?.managedBindingState == .missing : context?.processState == .running
      }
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
  private var holdsConnect = true
  private(set) var isConnectPending = false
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

  func failConnect() { holdsConnect = false }

  func replaceConnection() {
    resource = ServerSSHConnectionResource(
      owner: resource.owner, connectionID: UUID().uuidString, generation: UUID().uuidString,
      terminalID: "ssh-replacement", profileID: resource.profileID,
      profileRevision: resource.profileRevision)
    publish(state: "connected")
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
    case "ssh.exchange.begin":
      isConnectPending = true
      defer { isConnectPending = false }
      while holdsConnect { try await Task.sleep(for: .milliseconds(10)) }
      throw ServerServiceError.timeout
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
