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
  func testManagedSSHPreparationRestartsWhileOriginalConnectIsRunning() async throws {
    let runtime = try Self.runtime(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    let store = runtime.workspaceTabStore
    let original = try XCTUnwrap(store.selectedTab?.paneContents.first)
    guard case .profile(let id, let revision, _) = original.sshTerminalContext?.launchIdentity
    else { return XCTFail("Expected profile identity") }
    let operation = ServerSSHPendingConnection(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), operationID: UUID().uuidString)
    let resource = ServerSSHConnectionResource(
      owner: operation.owner, connectionID: "connection", generation: "generation",
      terminalID: "terminal", profileID: id.uuidString, profileRevision: revision.rawValue,
      operationID: operation.operationID)
    let submitted = expectation(description: "Owner accepted connect before recording it")
    let transport = ManagedSSHPreparationTransport(operation: operation, resource: resource, submitted: submitted)
    let service = ServerSSHService(client: ServerServiceClient(transport: transport))
    let initialRegistry = runtime.terminalRuntimeRegistry
    initialRegistry.bindSSHStartupProgressHandler { paneID, progress in
      store.updateSSHStartupProgress(progress, for: paneID)
    }
    let initial = ManagedSSHConnectionRuntime(
      service: service, registry: initialRegistry,
      workspaceStore: { runtime.workspaceStore }, persist: { true }, didUpdate: { _, _ in })
    initial.prepare(original, in: "tab-1", isRestored: false, configuration: nil)
    defer { initial.cancelPreparations() }
    await fulfillment(of: [submitted], timeout: 2)
    XCTAssertEqual(
      store.selectedTab?.paneContents.first?.sshTerminalContext?.startupProgress?.phase,
      .running(.connecting))
    initial.cancelPreparations()

    let saved = try XCTUnwrap(store.selectedTab?.paneContents.first)
    XCTAssertEqual(saved.sshTerminalContext?.pendingServerConnection, operation)
    XCTAssertNil(saved.sshTerminalContext?.serverResource)
    let finished = expectation(description: "Restored preparation finishes")
    let registry = TerminalRuntimeRegistry(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
    let restored = ManagedSSHConnectionRuntime(
      service: service, registry: registry, workspaceStore: { runtime.workspaceStore },
      persist: { true }, didUpdate: { pane, _ in
        if pane.sshTerminalContext?.processState == .launchFailed { finished.fulfill() }
      }, didPrepare: { _ in finished.fulfill() })
    restored.prepare(saved, in: "tab-1", isRestored: true, configuration: nil)
    defer { restored.cancelPreparations() }
    await fulfillment(of: [finished], timeout: 2)

    let context = store.selectedTab?.paneContents.first?.sshTerminalContext
    XCTAssertNotEqual(context?.processState, .launchFailed)
    XCTAssertEqual(context?.serverResource, resource)
    XCTAssertNil(context?.pendingServerConnection)
    XCTAssertEqual(registry.managedSSHResource(for: "pane-1"), resource)
    let submits = await transport.submits
    XCTAssertEqual(submits, 1)
  }

  func testManagedSSHPreparationFailsForUnknownOperation() async throws {
    let runtime = try Self.runtime(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    let operation = ServerSSHPendingConnection(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), operationID: UUID().uuidString)
    let store = runtime.workspaceTabStore
    XCTAssertTrue(store.updateSSHServerConnection(resource: nil, pending: operation, for: "pane-1"))
    let pane = try XCTUnwrap(store.selectedTab?.paneContents.first)
    let transport = ManagedSSHPreparationTransport(operation: operation)
    let failed = expectation(description: "Unknown operation is marked launch failed")
    let managed = ManagedSSHConnectionRuntime(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)),
      registry: runtime.terminalRuntimeRegistry, workspaceStore: { runtime.workspaceStore },
      persist: { true }, didUpdate: { pane, _ in
        if pane.sshTerminalContext?.processState == .launchFailed { failed.fulfill() }
      })
    managed.prepare(pane, in: "tab-1", isRestored: true, configuration: nil)
    defer { managed.cancelPreparations() }
    await fulfillment(of: [failed], timeout: 2)
    let submits = await transport.submits
    XCTAssertEqual(submits, 0)
    XCTAssertNil(runtime.terminalRuntimeRegistry.managedSSHResource(for: "pane-1"))
  }

  func testManagedSSHObservationSurvivesProlongedUnansweredReadsAndCancelsOnClose() async throws {
    let runtime = try Self.runtime(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    let store = runtime.workspaceTabStore
    let original = try XCTUnwrap(store.selectedTab?.paneContents.first)
    guard
      case .profile(let profileID, let revision, _) = original.sshTerminalContext?.launchIdentity
    else { return XCTFail("Expected profile identity") }
    let resource = ServerSSHConnectionResource(
      owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: "connection",
      generation: "generation", terminalID: "terminal", profileID: profileID.uuidString,
      profileRevision: revision.rawValue)
    XCTAssertTrue(store.updateSSHServerConnection(resource: resource, pending: nil, for: "pane-1"))
    let restored = try XCTUnwrap(store.selectedTab?.paneContents.first)
    let recovered = expectation(description: "Read original connection after twelve lost replies")
    let blocked = expectation(description: "Observation read is in flight during close")
    let transport = ManagedSSHObservationTransport(
      resource: resource, recovered: recovered, blocked: blocked)
    let registry = TerminalRuntimeRegistry(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
    let managed = ManagedSSHConnectionRuntime(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)),
      registry: registry, workspaceStore: { runtime.workspaceStore }, persist: { true },
      didUpdate: { _, _ in })
    managed.prepare(restored, in: "tab-1", isRestored: true, configuration: nil)
    await fulfillment(of: [recovered], timeout: 10)
    await Task.yield()
    XCTAssertEqual(registry.managedSSHResource(for: "pane-1"), resource)
    XCTAssertEqual(registry.sshRemoteCapabilitySnapshot(for: "pane-1")?.state, .ready)
    XCTAssertNotEqual(
      store.selectedTab?.paneContents.first?.sshTerminalContext?.processState, .launchFailed)
    let beforeClose = await transport.methods
    XCTAssertFalse(beforeClose.contains(where: { $0.hasPrefix("ssh.exchange.") }))
    await transport.blockNextRead()
    await fulfillment(of: [blocked], timeout: 2)
    // The unavailable close still cancels observation before trying a mutation.
    let closeStarted = ContinuousClock.now
    do { try await managed.close(paneIDs: ["pane-1"]) } catch {}
    XCTAssertLessThan(closeStarted.duration(to: .now), .seconds(2))
    let readsAtClose = await transport.reads
    try await Task.sleep(for: .milliseconds(600))
    let readsAfterClose = await transport.reads
    XCTAssertEqual(readsAfterClose, readsAtClose)
  }

  func testManagedSSHObservationStopsForStaleOrEndedResources() async throws {
    for error in [
      ServerServiceError.staleIdentity,
      .remote(code: "missing_connection", message: "Ended"), .invalidResponse,
    ] {
      let runtime = try Self.runtime(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
      try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
      let store = runtime.workspaceTabStore
      let original = try XCTUnwrap(store.selectedTab?.paneContents.first)
      guard case .profile(let id, let revision, _) = original.sshTerminalContext?.launchIdentity
      else { return XCTFail("Expected profile identity") }
      let resource = ServerSSHConnectionResource(
        owner: ServerIdentity(serverID: "owner", epoch: "epoch"), connectionID: "connection",
        generation: "generation", terminalID: "terminal", profileID: id.uuidString,
        profileRevision: revision.rawValue)
      XCTAssertTrue(
        store.updateSSHServerConnection(resource: resource, pending: nil, for: "pane-1"))
      let pane = try XCTUnwrap(store.selectedTab?.paneContents.first)
      let stopped = expectation(description: "Authoritative rejection stops observation")
      let transport = ManagedSSHObservationTransport(resource: resource, failure: error)
      let registry = TerminalRuntimeRegistry(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
      let managed = ManagedSSHConnectionRuntime(
        service: ServerSSHService(client: ServerServiceClient(transport: transport)),
        registry: registry, workspaceStore: { runtime.workspaceStore }, persist: { true },
        didUpdate: { pane, _ in
          if pane.sshTerminalContext?.processState == .launchFailed { stopped.fulfill() }
        })
      managed.prepare(pane, in: "tab-1", isRestored: true, configuration: nil)
      await fulfillment(of: [stopped], timeout: 2)
      try await Task.sleep(for: .milliseconds(600))
      let reads = await transport.reads
      XCTAssertEqual(reads, 2)
      XCTAssertEqual(registry.sshRemoteCapabilitySnapshot(for: "pane-1")?.state, .notStarted)
      let methods = await transport.methods
      XCTAssertFalse(methods.contains(where: { $0.hasPrefix("ssh.exchange.") }))
    }
  }
}

private actor ManagedSSHPreparationTransport: ServerServiceTransport {
  let operation: ServerSSHPendingConnection
  let resource: ServerSSHConnectionResource?
  let submitted: XCTestExpectation?
  private var received = 0
  private var missedLedger = false
  private var pollsAfterMiss = 0
  private(set) var submits = 0

  init(
    operation: ServerSSHPendingConnection, resource: ServerSSHConnectionResource? = nil,
    submitted: XCTestExpectation? = nil
  ) {
    self.operation = operation
    self.resource = resource
    self.submitted = submitted
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let call = try XCTUnwrap(envelope["service"] as? [String: Any])
    let method = try XCTUnwrap(call["method"] as? String)
    let payload = call["payload"] as? [String: Any]
    var reply: [String: Any] = [
      "version": 1, "id": try XCTUnwrap(call["id"] as? String),
      "identity": ["serverID": "owner", "epoch": "epoch"], "revision": 0,
    ]
    var state = "staging"
    var size = 0
    switch method {
    case "server.info":
      reply["result"] = ["hostname": "owner", "home": "/owner", "os": "darwin", "methods": []]
    case "ssh.connections.operation":
      XCTAssertEqual(payload?["operationID"] as? String, operation.operationID)
      missedLedger = true
      reply["error"] = ["code": "missing_connection", "message": "Missing connection"]
    case "ssh.exchange.begin":
      XCTAssertEqual(payload?["method"] as? String, "ssh.connect")
    case "ssh.exchange.append":
      let chunk = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(payload?["data"] as? String)))
      received += chunk.count
    case "ssh.exchange.submit":
      submits += 1
      state = "running"
      submitted?.fulfill()
    case "ssh.exchange.status":
      if submits == 0 {
        reply["error"] = ["code": "missing_operation", "message": "Missing operation"]
      } else {
        if missedLedger { pollsAfterMiss += 1 }
        state = pollsAfterMiss >= 2 ? "completed" : "running"
        if state == "completed" { size = try snapshotData().count }
      }
    case "ssh.exchange.page":
      XCTAssertGreaterThanOrEqual(pollsAfterMiss, 2)
      let data = try snapshotData()
      reply["result"] = [
        "id": operation.operationID, "offset": 0, "size": data.count,
        "data": data.base64EncodedString(),
      ]
    case "ssh.exchange.release":
      state = "completed"
    default:
      XCTFail("Unexpected method: \(method)")
      throw ServerServiceError.invalidResponse
    }
    if method.hasPrefix("ssh.exchange."), method != "ssh.exchange.begin" {
      XCTAssertEqual(payload?["id"] as? String, operation.operationID)
    }
    if reply["result"] == nil, reply["error"] == nil {
      reply["result"] = [
        "id": operation.operationID, "state": state, "received": received, "size": size, "revision": 0,
      ]
    }
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
  }

  private func snapshotData() throws -> Data {
    let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(try XCTUnwrap(resource)))
    return try JSONSerialization.data(withJSONObject: [
      "resource": encoded, "state": "accepted", "closed": false,
    ], options: [.sortedKeys])
  }
}

private actor ManagedSSHObservationTransport: ServerServiceTransport {
  let resource: ServerSSHConnectionResource
  let recovered: XCTestExpectation?
  let failure: ServerServiceError?
  let blocked: XCTestExpectation?
  var shouldBlock = false
  var reads = 0
  var methods: [String] = []

  init(
    resource: ServerSSHConnectionResource, recovered: XCTestExpectation? = nil,
    failure: ServerServiceError? = nil, blocked: XCTestExpectation? = nil
  ) {
    self.resource = resource
    self.recovered = recovered
    self.failure = failure
    self.blocked = blocked
  }

  func blockNextRead() { shouldBlock = true }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let call = try XCTUnwrap(envelope["service"] as? [String: Any])
    let method = try XCTUnwrap(call["method"] as? String)
    methods.append(method)
    var reply: [String: Any] = [
      "version": 1, "id": try XCTUnwrap(call["id"] as? String),
      "identity": ["serverID": "owner", "epoch": "epoch"], "revision": 0,
    ]
    if method == "server.info" {
      reply["result"] = ["hostname": "owner", "home": "/owner", "os": "darwin", "methods": []]
    } else if method == "ssh.connections.read" {
      reads += 1
      if shouldBlock {
        blocked?.fulfill()
        try await Task.sleep(for: .seconds(60))
        throw ServerServiceError.timeout
      }
      if reads > 1, let failure { throw failure }
      if (2...13).contains(reads) { throw ServerServiceError.timeout }
      let payload = try XCTUnwrap(call["payload"] as? [String: Any])
      XCTAssertEqual(payload["connectionID"] as? String, resource.connectionID)
      XCTAssertEqual(payload["generation"] as? String, resource.generation)
      reply["result"] = [
        "resource": try JSONSerialization.jsonObject(with: JSONEncoder().encode(resource)),
        "state": "connected", "closed": false,
        "helper": [
          "generation": "helper", "sessionID": "session", "state": "ready",
          "capabilities": ["control", "remote_tool.ingress", "filesystem.transport"],
        ],
      ]
      if reads == 14 { recovered?.fulfill() }
    } else {
      XCTAssertEqual(method, "ssh.exchange.begin")
      throw ServerServiceError.disconnected
    }
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
  }
}
