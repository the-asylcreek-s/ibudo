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

  func testManagedSSHRowsChangedRefreshesToolsOnlyWhenAttemptChanges() async throws {
    let toolReads = ToolReadCounter()
    let (runtime, managed, owner, _) = try await makeManagedSSHObservation(
      helperReady: true, toolReads: toolReads)
    defer { managed.cancelPreparations() }
    try await observeSSHCondition { await toolReads.count == 1 }

    // Unrelated batch updates must not trigger ssh.tools.read.
    for _ in 0..<5 {
      managed.rowsChanged()
    }
    try await Task.sleep(for: .milliseconds(50))
    let countAfterUnrelated = await toolReads.count
    XCTAssertEqual(countAfterUnrelated, 1)

    // A new listing does not read a pane whose tools are watched.
    let next = await owner.addConnection()
    try await observeSSHCondition { await owner.listings == 2 }
    try await Task.sleep(for: .milliseconds(50))
    let countAfterListing = await toolReads.count
    XCTAssertEqual(countAfterListing, 1)

    try Self.seedSSHRow(next, state: .connected, paneID: "pane-1", in: runtime)
    managed.rowsChanged()
    try await observeSSHCondition { await toolReads.count == 2 }
    let lastConnectionID = await toolReads.lastConnectionID
    XCTAssertEqual(lastConnectionID, next.connectionID)
  }

  func testManagedSSHToolsStampReadsOnlyThatTerminalWithoutAListing() async throws {
    let toolReads = ToolReadCounter()
    let (_, managed, owner, resource) = try await makeManagedSSHObservation(
      helperReady: true, toolReads: toolReads)
    defer { managed.cancelPreparations() }
    try await observeSSHCondition { await toolReads.count == 1 }
    try await observeSSHCondition { await owner.toolsWaits.count == 1 }

    await owner.publishTools(terminalID: resource.terminalID)
    try await observeSSHCondition { await toolReads.count == 2 }
    try await Task.sleep(for: .milliseconds(50))
    let reads = await toolReads.count
    let listings = await owner.listings
    XCTAssertEqual(reads, 2)
    XCTAssertEqual(listings, 1)
  }

  func testManagedSSHListingBumpAndUnrelatedStampReadNothing() async throws {
    let toolReads = ToolReadCounter()
    let (_, managed, owner, _) = try await makeManagedSSHObservation(
      helperReady: true, toolReads: toolReads)
    defer { managed.cancelPreparations() }
    try await observeSSHCondition { await toolReads.count == 1 }
    try await observeSSHCondition { await owner.toolsWaits.count == 1 }

    await owner.publish(state: "connected")
    try await observeSSHCondition { await owner.listings == 2 }
    await owner.publishTools(terminalID: "ssh-unrelated")
    try await Task.sleep(for: .milliseconds(50))
    let reads = await toolReads.count
    let waits = await owner.toolsWaits.count
    XCTAssertEqual(reads, 1)
    XCTAssertEqual(waits, 1, "Neither a listing nor a stamp for another terminal restarts the wait")
  }

  func testManagedSSHToolsReadFailureBacksOffAndRetries() async throws {
    let toolReads = ToolReadCounter()
    let (_, managed, owner, resource) = try await makeManagedSSHObservation(
      helperReady: true, toolReads: toolReads)
    defer { managed.cancelPreparations() }
    try await observeSSHCondition { await toolReads.count == 1 }
    try await observeSSHCondition { await owner.toolsWaits.count == 1 }

    await toolReads.failNext(3)
    let start = ContinuousClock.now
    await owner.publishTools(terminalID: resource.terminalID)
    try await observeSSHCondition { await toolReads.count == 5 }
    XCTAssertGreaterThanOrEqual(ContinuousClock.now - start, .milliseconds(30))
    try await Task.sleep(for: .milliseconds(50))
    let reads = await toolReads.count
    XCTAssertEqual(reads, 5, "A successful read stops the retries")
  }

  func testManagedSSHToolsWaitFollowsAReplacedAttempt() async throws {
    let toolReads = ToolReadCounter()
    let (runtime, managed, owner, initial) = try await makeManagedSSHObservation(
      helperReady: true, toolReads: toolReads)
    defer { managed.cancelPreparations() }
    try await observeSSHCondition {
      await owner.toolsWaits.last?.keys.contains(initial.terminalID) == true
    }

    let next = await owner.addConnection()
    try await observeSSHCondition { await owner.listings == 2 }
    try Self.seedSSHRow(next, state: .connected, paneID: "pane-1", in: runtime)
    managed.rowsChanged()
    try await observeSSHCondition {
      await owner.toolsWaits.last.map { Set($0.keys) == [next.terminalID] } == true
    }
  }

  func testManagedSSHToolsWaitCoversEveryPaneAndReadsOnlyTheStampedOne() async throws {
    let toolReads = ToolReadCounter()
    let (runtime, managed, owner, first) = try await makeManagedSSHObservation(
      helperReady: true, toolReads: toolReads)
    defer { managed.cancelPreparations() }
    try await observeSSHCondition { await toolReads.count == 1 }

    let second = await owner.addConnection()
    try await observeSSHCondition { await owner.listings == 2 }
    guard case .created = runtime.workspaceTabStore.createSSHTerminalPane(
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"), paneID: "pane-2")
    else { return XCTFail("Could not add the second SSH pane") }
    try Self.seedSSHRow(second, state: .connected, paneID: "pane-2", in: runtime)
    let pane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id == "pane-2" })
    managed.prepare(pane)
    try await observeSSHCondition {
      await owner.toolsWaits.last.map { Set($0.keys) == [first.terminalID, second.terminalID] }
        == true
    }

    await owner.publishTools(terminalID: second.terminalID)
    try await observeSSHCondition { await toolReads.counts[second.connectionID] == 2 }
    try await Task.sleep(for: .milliseconds(50))
    let firstReads = await toolReads.counts[first.connectionID]
    XCTAssertEqual(firstReads, 1)
  }

  func testManagedSSHNewAttemptPreparesWithTheConfigurationResolvedAtThatTime() async throws {
    let adapter = RecordingReloadingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    var contents = "font-size = 11"
    let (runtime, managed, owner, _) = try await makeManagedSSHObservation(
      registry: registry,
      configuration: { _ in
        EffectiveTerminalConfiguration(contents: contents, fingerprint: contents, layerNames: [])
      })
    defer { managed.cancelPreparations() }
    XCTAssertEqual(
      adapter.managedSSHRequests.last?.effectiveConfiguration?.contents, "font-size = 11")

    contents = "font-size = 22"
    let next = await owner.addConnection()
    try await observeSSHCondition { await owner.listings == 2 }
    try Self.seedSSHRow(next, state: .connected, paneID: "pane-1", in: runtime)
    managed.rowsChanged()
    try await observeSSHCondition { registry.managedSSHResource(for: "pane-1") == next }

    XCTAssertEqual(
      adapter.managedSSHRequests.last?.effectiveConfiguration?.contents, "font-size = 22")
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

  func makeManagedSSHObservation(
    state: String? = "connected",
    helperReady: Bool = false,
    toolReads: ToolReadCounter? = nil,
    registry: TerminalRuntimeRegistry? = nil,
    configuration: @escaping (PaneContentRecord) -> EffectiveTerminalConfiguration? = { _ in nil }
  ) async throws
    -> (IbudoRuntime, ManagedSSHConnectionRuntime, ManagedSSHObservationTransport, ServerSSHConnectionResource)
  {
    let runtime = try Self.runtime(adapter: RecordingClosePolicyTerminalRuntimeAdapter())
    let registry = registry ?? runtime.terminalRuntimeRegistry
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
    let transport = ManagedSSHObservationTransport(
      resource: resource, state: state, helperReady: helperReady)
    if let toolReads {
      runtime.terminalRuntimeRegistry.bindManagedSSHTools(ManagedSSHRemoteToolOperations(
        read: { resource, _ in
          try await toolReads.record(resource.connectionID)
          return ServerSSHToolRead(snapshot: nil, toolsRevision: await transport.toolsRevision)
        },
        action: { _, _, _ in throw ServerServiceError.unsupported }))
    }
    let managed = ManagedSSHConnectionRuntime(
      service: ServerSSHService(client: ServerServiceClient(transport: transport)),
      registry: registry, workspaceStore: { runtime.workspaceStore },
      didUpdate: { _, _ in }, configuration: configuration)
    managed.prepare(pane)
    try await observeSSHCondition {
      registry.managedSSHResource(for: "pane-1") == resource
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

actor ToolReadCounter {
  private(set) var count = 0
  private(set) var counts: [String: Int] = [:]
  private(set) var lastConnectionID: String?
  private var failures = 0

  func failNext(_ reads: Int) { failures = reads }

  func record(_ connectionID: String) throws {
    count += 1
    counts[connectionID, default: 0] += 1
    lastConnectionID = connectionID
    if failures > 0 {
      failures -= 1
      throw ServerServiceError.unsupported
    }
  }
}

actor ManagedSSHObservationTransport: ServerServiceTransport {
  private var resource: ServerSSHConnectionResource
  private var extraResources: [ServerSSHConnectionResource] = []
  private var state: String?
  private let helperReady: Bool
  private var revision: UInt64 = 1
  private var dropWait = false
  private var toolsStamps: [String: UInt64] = [:]
  private(set) var toolsRevision: UInt64 = 0
  /// The `terminalID: after` map of every tools wait, in order.
  private(set) var toolsWaits: [[String: UInt64]] = []
  private(set) var methods: [String] = []
  private(set) var listings = 0

  init(resource: ServerSSHConnectionResource, state: String?, helperReady: Bool = false) {
    self.resource = resource
    self.state = state
    self.helperReady = helperReady
  }

  func publish(state: String) {
    self.state = state
    revision += 1
  }

  func dropNextWait() { dropWait = true }

  func publishTools(terminalID: String) {
    toolsRevision += 1
    toolsStamps[terminalID] = toolsRevision
  }

  func replaceConnection() -> ServerSSHConnectionResource {
    let connectionID = UUID().uuidString
    resource = ServerSSHConnectionResource(
      owner: resource.owner, connectionID: connectionID, generation: UUID().uuidString,
      terminalID: "ssh-\(connectionID)", profileID: resource.profileID,
      profileRevision: resource.profileRevision)
    publish(state: "connected")
    return resource
  }

  func addConnection() -> ServerSSHConnectionResource {
    let connectionID = UUID().uuidString
    let added = ServerSSHConnectionResource(
      owner: resource.owner, connectionID: connectionID, generation: UUID().uuidString,
      terminalID: "ssh-\(connectionID)", profileID: resource.profileID,
      profileRevision: resource.profileRevision)
    extraResources.append(added)
    revision += 1
    return added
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
      let includeHelper = self.helperReady
      let encodeEntry: (ServerSSHConnectionResource, String) throws -> [String: Any] = { res, st in
        let value = try JSONSerialization.jsonObject(with: JSONEncoder().encode(res))
        var entry: [String: Any] = ["paneID": "pane-1", "state": st, "closed": false, "resource": value]
        if includeHelper {
          entry["helper"] = [
            "state": "ready",
            "sessionID": res.generation,
            "generation": res.generation,
            "capabilities": ["control", "filesystem.transport", "remote_tool.ingress"],
          ]
        }
        return entry
      }
      var connections: [[String: Any]] = []
      if let state {
        connections.append(try encodeEntry(resource, state))
      }
      for extra in extraResources {
        connections.append(try encodeEntry(extra, "connected"))
      }
      result = ["connections": connections]
    case "changes.wait":
      let payload = try XCTUnwrap(call["payload"] as? [String: Any])
      if let targets = payload["toolsTerminals"] as? [[String: Any]] {
        var wanted: [String: UInt64] = [:]
        for target in targets {
          wanted[try XCTUnwrap(target["terminalID"] as? String)] = try XCTUnwrap(
            target["after"] as? UInt64)
        }
        toolsWaits.append(wanted)
        var changed: [String] = []
        while changed.isEmpty {
          changed = wanted.filter { toolsStamps[$0.key, default: 0] > $0.value }.map(\.key)
          if changed.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        }
        return try serviceResponse(
          call, owner: resource.owner, result: ["toolsTerminalIDs": changed], revision: revision)
      }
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
