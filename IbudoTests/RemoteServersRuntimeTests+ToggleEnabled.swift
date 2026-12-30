import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import XCTest

@testable import IbudoAppShell

extension RemoteServersRuntimeTests {
  func testTurningActiveServerOffMovesSelectionToLocalRetiresGraphAndReconnectsWhenTurnedOn()
    async throws
  {
    let owner = ServerIdentity(serverID: "book-installation", epoch: "book-1")
    let viewer = ServerIdentity(serverID: "local", epoch: "local-1")
    let rows = ServerSessionSnapshot(rows: try twoWorkspaceRows())
    let remote = SessionPersistenceTransport(
      replies: [.layout("first", rows), .layout("second", rows)], identity: owner)
    let toggleTransport = ToggleStubTransport()
    let runtime = RemoteServersRuntime(client: .init(transport: toggleTransport)) { _, epoch in
      try await Self.load(remote, epoch: epoch)
    }
    var adapters: [RecordingClosePolicyTerminalRuntimeAdapter] = []
    var terminations: [PaneContentID] = []
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    runtime.configureWorkspaceLoading(
      viewStateRoot: root, configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: { _ in
        let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
        adapter.onTerminate = { terminations.append($0) }
        adapters.append(adapter)
        return adapter
      })

    let savedID = UUID()
    runtime.apply(try listing(savedID, owner: owner), identity: viewer)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    let project = ServerResourceReference(serverID: owner.serverID, resourceID: "project")
    guard case .succeeded = runtime.dispatchSwitcherAction(.select(project), confirmation: .none)
    else { return XCTFail("Expected remote workspace selection to succeed") }
    XCTAssertEqual(runtime.activeServerID, owner.serverID)
    XCTAssertNotNil(runtime.activeGraph)

    try await runtime.setEnabled(false, id: savedID)
    let callsAfterOff = await toggleTransport.calls
    XCTAssertEqual(callsAfterOff, [.init(id: savedID, enabled: false)])

    runtime.apply(try offListing(savedID, owner: owner), identity: viewer)
    XCTAssertNil(runtime.activeServerID)
    XCTAssertNil(runtime.activeGraph)
    XCTAssertNil(runtime.graph(for: owner.serverID))
    XCTAssertTrue(terminations.isEmpty)
    XCTAssertEqual(
      Set(adapters[0].destroyedPaneContentIDs), ["base-pane", "project-pane", "detached-pane"])
    XCTAssertEqual(runtime.workspaceSections.first?.status, .off)
    XCTAssertTrue(runtime.workspaceSections.first?.workspaces.isEmpty == true)
    let offRow = try XCTUnwrap(runtime.snapshot?.servers.first)
    XCTAssertFalse(offRow.isEnabled)
    XCTAssertNil(runtime.explanation(for: offRow))
    if case .unavailable(let unavailable) = runtime.workspaceMachine(named: "Mini") {
      XCTAssertEqual(unavailable.reason, "Mini is turned off.")
    } else {
      XCTFail("Expected off server to report unavailable")
    }

    try await runtime.setEnabled(true, id: savedID)
    let callsAfterOn = await toggleTransport.calls
    XCTAssertEqual(
      callsAfterOn, [.init(id: savedID, enabled: false), .init(id: savedID, enabled: true)])

    runtime.apply(
      try listing(savedID, owner: owner, socket: "/fixture/second.sock"),
      identity: viewer)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    XCTAssertEqual(runtime.workspaceSections.first?.workspaces.map(\.name), ["base", "Project"])
    await runtime.finishWorkspaceSaving()
  }

  func testOffServerCancelsDisplayRestoreAndDiscardsInFlightLoad() async throws {
    let owner = ServerIdentity(serverID: "book-installation", epoch: "book-1")
    let viewer = ServerIdentity(serverID: "local", epoch: "local-1")
    let rows = try SessionRestoreFixture.bootstrappedRows()
    let remote = SessionPersistenceTransport(
      replies: [.layout("remote", .init(rows: rows))], pauseFirstSubmit: true, identity: owner)
    let readFinished = expectation(description: "In-flight read finished")
    let runtime = RemoteServersRuntime(client: .init(transport: ToggleStubTransport())) {
      _, epoch in
      defer { readFinished.fulfill() }
      return try await Self.load(remote, epoch: epoch)
    }
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    try JSONEncoder().encode(owner.serverID)
      .write(to: root.appendingPathComponent("displayed-server.json"))
    runtime.configureWorkspaceLoading(
      viewStateRoot: root, configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: { _ in
        XCTFail("Turned-off server load must not construct a graph")
        return RecordingClosePolicyTerminalRuntimeAdapter()
      })

    let savedID = UUID()
    runtime.apply(try listing(savedID, owner: owner), identity: viewer)
    await remote.waitForFirstSubmit()

    runtime.apply(try offListing(savedID, owner: owner), identity: viewer)
    XCTAssertEqual(runtime.workspaceSections.first?.status, .off)
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: root.appendingPathComponent("displayed-server.json").path))
    await remote.resumeFirstSubmit()
    await fulfillment(of: [readFinished], timeout: 5)
    XCTAssertNil(runtime.graph(for: owner.serverID))
    XCTAssertNil(runtime.activeServerID)
  }

  func testLateTurnOffReplyDoesNotRetireReconnectedGraph() async throws {
    let owner = ServerIdentity(serverID: "book-installation", epoch: "book-1")
    let viewer = ServerIdentity(serverID: "local", epoch: "local-1")
    let rows = ServerSessionSnapshot(rows: try twoWorkspaceRows())
    let remote = SessionPersistenceTransport(
      replies: [.layout("first", rows), .layout("second", rows)], identity: owner)
    let toggleTransport = ToggleStubTransport(pauseFirstDisable: true)
    let runtime = RemoteServersRuntime(client: .init(transport: toggleTransport)) { _, epoch in
      try await Self.load(remote, epoch: epoch)
    }
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    runtime.configureWorkspaceLoading(
      viewStateRoot: root, configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: { _ in RecordingClosePolicyTerminalRuntimeAdapter() })

    let savedID = UUID()
    runtime.apply(try listing(savedID, owner: owner), identity: viewer)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }

    let staleDisable = Task { try await runtime.setEnabled(false, id: savedID) }
    await toggleTransport.waitForPausedDisable()

    // Observer delivers Off, user turns back On, and observer delivers the new connected endpoint
    // before the original disable RPC returns.
    runtime.apply(try offListing(savedID, owner: owner), identity: viewer)
    XCTAssertEqual(runtime.workspaceSections.first?.status, .off)
    try await runtime.setEnabled(true, id: savedID)
    runtime.apply(
      try listing(savedID, owner: owner, socket: "/fixture/second.sock"), identity: viewer)
    try await waitUntil { runtime.workspaceSections.first?.status == .connected }
    let reconnected = try XCTUnwrap(runtime.graph(for: owner.serverID))
    let project = ServerResourceReference(serverID: owner.serverID, resourceID: "project")
    guard case .succeeded = runtime.dispatchSwitcherAction(.select(project), confirmation: .none)
    else { return XCTFail("Expected selection on reconnected graph") }

    await toggleTransport.resumePausedDisable()
    try await staleDisable.value

    XCTAssertEqual(runtime.workspaceSections.first?.status, .connected)
    XCTAssertTrue(runtime.activeGraph === reconnected)
    XCTAssertEqual(runtime.activeServerID, owner.serverID)
    await runtime.finishWorkspaceSaving()
  }

  func testTurningOnSaysConnectedOrNotOnlyOnceTheListingDoes() async throws {
    let owner = ServerIdentity(serverID: "book-installation", epoch: "book-1")
    let viewer = ServerIdentity(serverID: "local", epoch: "local-1")
    let rows = ServerSessionSnapshot(rows: try twoWorkspaceRows())
    let remote = SessionPersistenceTransport(replies: [.layout("remote", rows)], identity: owner)
    let savedID = UUID()
    let transport = ToggleStubTransport(connectingID: savedID, installationID: owner.serverID)
    let runtime = RemoteServersRuntime(client: .init(transport: transport)) { _, epoch in
      try await Self.load(remote, epoch: epoch)
    }
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    runtime.configureWorkspaceLoading(
      viewStateRoot: root, configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: { _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    let bell = BellStore()
    let notices = ImagePasteNotificationService(
      client: .init(
        authorization: { .denied }, requestAuthorization: { false }, add: { _ in }),
      bell: bell)
    notices.isInFront = { true }
    runtime.notices = notices
    runtime.apply(try offListing(savedID, owner: owner), identity: viewer)

    try await runtime.setEnabled(true, id: savedID)
    XCTAssertEqual(bell.items.map(\.app), ["Connecting to Mini…"])

    runtime.apply(
      try listing(savedID, owner: owner, connected: false, reason: "ssh_failed"), identity: viewer)
    try await waitUntil { bell.items.first?.app == "Could not connect to Mini" }
    XCTAssertEqual(bell.items.count, 1)
    XCTAssertEqual(bell.items.first?.place, "Mini")
    XCTAssertEqual(
      bell.items.first?.message,
      "The connection could not be made. "
        + "Check the SSH profile and make sure the other Mac is reachable. Then retry.")

    try await runtime.setEnabled(true, id: savedID)
    XCTAssertEqual(bell.items.map(\.app), ["Connecting to Mini…"])
    runtime.apply(
      try listing(savedID, owner: owner, connected: false, reason: "ssh_failed"), identity: viewer)
    try await waitUntil { bell.items.first?.app == "Could not connect to Mini" }

    // The server keeps trying and gets through without another click.
    runtime.apply(try listing(savedID, owner: owner), identity: viewer)
    try await waitUntil { bell.words?.text == "Connected to Mini" }
    XCTAssertTrue(bell.items.isEmpty)
    await runtime.finishWorkspaceSaving()
  }

  func testTurningOffDoesNotWaitForTheNotificationPrompt() async throws {
    let savedID = UUID()
    let runtime = RemoteServersRuntime(client: .init(transport: ToggleStubTransport())) { _, _ in
      throw ServerServiceError.unsupported
    }
    let (answers, answer) = AsyncStream.makeStream(of: Bool.self)
    let bell = BellStore()
    runtime.notices = ImagePasteNotificationService(
      client: .init(
        authorization: { .notDetermined },
        requestAuthorization: {
          for await answer in answers { return answer }
          return false
        }, add: { _ in }),
      bell: bell)
    runtime.apply(
      try offListing(savedID, owner: ServerIdentity(serverID: "book-installation", epoch: "book-1")),
      identity: ServerIdentity(serverID: "local", epoch: "local-1"))

    var hasReturned = false
    let turnOff = Task {
      try await runtime.setEnabled(false, id: savedID)
      hasReturned = true
    }
    try await waitUntil { hasReturned && bell.words?.text == "Turned off Mini" }
    answer.yield(false)
    try await turnOff.value
  }

  func testPaletteListsAndRunsTurnOffAndTurnOnActions() async throws {
    let toggleTransport = ToggleStubTransport()
    let rows = try twoWorkspaceRows()
    let remoteTransport = SessionPersistenceTransport(replies: [
      .layout("remote", ServerSessionSnapshot(rows: rows))
    ])
    let local = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture, configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      sshService: ServerSSHService(client: .init(transport: toggleTransport)),
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: "/local-home")
        .plan(from: rows),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    let servers = RemoteServersRuntime(client: .init(transport: toggleTransport)) { _, epoch in
      try await Self.load(remoteTransport, epoch: epoch)
    }
    local.remoteServers = servers
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    servers.configureWorkspaceLoading(
      viewStateRoot: root, configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: { _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    let savedID = UUID()
    let viewer = ServerIdentity(serverID: "local", epoch: "local-1")
    var liveGraphCounts: [Int] = []
    servers.onGraphsChanged = { [unowned servers] in
      liveGraphCounts.append(servers.liveGraphs.count)
    }
    servers.apply(try listing(savedID, owner: remoteTransport.identity), identity: viewer)
    try await waitUntil { servers.workspaceSections.first?.status == .connected }
    let project = ServerResourceReference(
      serverID: remoteTransport.identity.serverID, resourceID: "project")
    guard case .succeeded = servers.dispatchSwitcherAction(.select(project), confirmation: .none)
    else { return XCTFail("Expected remote workspace selection to succeed") }

    let palette = local.commandPaletteController

    // While viewing connected Mini (.forwarded), confirm Turn Off Mini is listed.
    palette.open(context: local.currentActionContext())
    palette.updateQuery("Mini")
    XCTAssertTrue(
      palette.flatRows.contains {
        $0.title == "Turn Off Mini" && $0.primaryAction.actionID == "servers.turn_off"
      })
    palette.close()

    // While viewing Mini, lose its connection (.unavailable) and confirm Turn Off stays available
    // in the Command Palette and executes cleanly.
    servers.apply(try reconnectingListing(savedID, owner: remoteTransport.identity), identity: viewer)
    if case .unavailable = local.workspaceServices {} else {
      XCTFail("Expected disconnected active server to make workspaceServices unavailable")
    }
    palette.open(context: local.currentActionContext())
    palette.updateQuery("Mini")
    let offIndex = try XCTUnwrap(
      palette.flatRows.firstIndex {
        $0.title == "Turn Off Mini" && $0.primaryAction.actionID == "servers.turn_off"
      })
    palette.moveSelection(offIndex)
    palette.runSelected()
    for _ in 0..<100 {
      if await toggleTransport.calls.count == 1 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let afterOff = await toggleTransport.calls
    XCTAssertEqual(afterOff, [.init(id: savedID, enabled: false)])

    servers.apply(try offListing(savedID, owner: remoteTransport.identity), identity: viewer)
    XCTAssertNil(servers.activeServerID)
    XCTAssertEqual(liveGraphCounts, [1, 0], "A lost connection keeps the workspaces")

    // While on This Mac with the palette already open, server on/off transitions refresh live
    // without reopening.
    palette.open(context: local.currentActionContext())
    palette.updateQuery("Mini")
    XCTAssertTrue(
      palette.flatRows.contains {
        $0.title == "Turn On Mini" && $0.primaryAction.actionID == "servers.turn_on"
      })
    await Task.yield()
    servers.apply(try reconnectingListing(savedID, owner: remoteTransport.identity), identity: viewer)
    try await waitUntil {
      palette.flatRows.contains {
        $0.title == "Turn Off Mini" && $0.primaryAction.actionID == "servers.turn_off"
      }
    }
    servers.apply(try offListing(savedID, owner: remoteTransport.identity), identity: viewer)
    try await waitUntil {
      palette.flatRows.contains {
        $0.title == "Turn On Mini" && $0.primaryAction.actionID == "servers.turn_on"
      }
    }
    let onIndex = try XCTUnwrap(
      palette.flatRows.firstIndex {
        $0.title == "Turn On Mini" && $0.primaryAction.actionID == "servers.turn_on"
      })
    palette.moveSelection(onIndex)
    palette.runSelected()
    for _ in 0..<100 {
      if await toggleTransport.calls.count == 2 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let afterOn = await toggleTransport.calls
    XCTAssertEqual(
      afterOn, [.init(id: savedID, enabled: false), .init(id: savedID, enabled: true)])

    // When two servers share a display name, the palette disambiguates them by target/profile.
    let secondID = UUID()
    let duplicateListing = try JSONDecoder().decode(
      RemoteServersSnapshot.self,
      from: JSONSerialization.data(
        withJSONObject: [
          "local": ["hostname": "viewer", "protocolVersion": 3],
          "servers": [
            [
              "id": savedID.uuidString,
              "profileID": UUID().uuidString,
              "displayName": "Mini",
              "installationID": "mini-a",
              "target": "mini-a.local",
              "status": "offline",
            ],
            [
              "id": secondID.uuidString,
              "profileID": UUID().uuidString,
              "displayName": "Mini",
              "installationID": "mini-b",
              "target": "mini-b.local",
              "status": "offline",
            ],
          ],
        ]))
    servers.apply(duplicateListing, identity: viewer)
    palette.open(context: local.currentActionContext())
    palette.updateQuery("Turn Off Mini")
    let duplicateSubtitles = palette.flatRows
      .filter { $0.title == "Turn Off Mini" }
      .compactMap(\.subtitle)
    XCTAssertEqual(
      Set(duplicateSubtitles),
      ["Linked server · mini-a.local · Offline", "Linked server · mini-b.local · Offline"])
    palette.close()
    await servers.finishWorkspaceSaving()
  }

  func testLocalControlRunsTurnOffAndTurnOnByNameAndIDAndRejectsInvalidTargets() async throws {
    let toggleTransport = ToggleStubTransport()
    let rows = try twoWorkspaceRows()
    let remoteTransport = SessionPersistenceTransport(replies: [
      .layout("remote", ServerSessionSnapshot(rows: rows))
    ])
    let local = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture, configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      sshService: ServerSSHService(client: .init(transport: toggleTransport)),
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: "/local-home")
        .plan(from: rows),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    let servers = RemoteServersRuntime(client: .init(transport: toggleTransport)) { _, epoch in
      try await Self.load(remoteTransport, epoch: epoch)
    }
    local.remoteServers = servers
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    servers.configureWorkspaceLoading(
      viewStateRoot: root, configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: { _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    let savedID = UUID()
    let viewer = ServerIdentity(serverID: "local", epoch: "local-1")
    servers.apply(try listing(savedID, owner: remoteTransport.identity), identity: viewer)
    try await waitUntil { servers.workspaceSections.first?.status == .connected }

    let identity = local.localControlRuntimeIdentity
    let endpoint = LocalControlEndpoint(
      identity: identity, workspaceStore: local.workspaceStore, bundleID: "com.ibudo.tests",
      pid: getpid(),
      bridge: LocalControlDispatchBridge(
        resolver: LocalControlTargetResolver(
          workspaceStore: local.workspaceStore, identity: identity),
        dispatcher: local.actionDispatcher),
      traceRecorder: LocalControlTraceRecorder(
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }), identity: identity),
      remoteServers: { servers })

    func send(
      kind: String, _ actionID: String, server: String,
      workspace: String = "workspace:base", tab: String = "tab:tab-a"
    ) async throws -> LocalControlResponse {
      let request = LocalControlEndpointTests.request(
        address: [
          "origin_workspace": workspace,
          "origin_workspace_tab": tab,
          "app_boot_id": identity.appBootID,
          "context_generation": identity.contextGeneration,
        ],
        intent: [
          "kind": kind,
          "action_id": actionID,
          "payload": ["server": server],
        ])
      let data = try JSONSerialization.data(withJSONObject: request)
      return try await JSONDecoder.localControl.decode(
        LocalControlResponse.self, from: endpoint.handleAsync(data))
    }

    let localAvail = try await send(kind: "action.availability", "servers.turn_off", server: "Mini")
    XCTAssertTrue(localAvail.ok, String(describing: localAvail.error))
    XCTAssertEqual(localAvail.body?["available"], .bool(true))

    let offByName = try await send(kind: "action.run", "servers.turn_off", server: "mInI")
    XCTAssertTrue(offByName.ok, String(describing: offByName.error))

    let onByInstallID = try await send(
      kind: "action.run", "servers.turn_on", server: remoteTransport.identity.serverID)
    XCTAssertTrue(onByInstallID.ok, String(describing: onByInstallID.error))

    // Also verify forwarded scope (active remote graph) for both availability and run.
    let project = ServerResourceReference(
      serverID: remoteTransport.identity.serverID, resourceID: "project")
    guard case .succeeded = servers.dispatchSwitcherAction(.select(project), confirmation: .none)
    else { return XCTFail("Expected remote workspace selection to succeed") }
    let forwardedAvail = try await send(
      kind: "action.availability", "servers.turn_off", server: savedID.uuidString.lowercased(),
      workspace: "workspace:project", tab: "tab:tab-b")
    XCTAssertTrue(forwardedAvail.ok, String(describing: forwardedAvail.error))
    XCTAssertEqual(forwardedAvail.body?["available"], .bool(true))

    let offByRowID = try await send(
      kind: "action.run", "servers.turn_off", server: savedID.uuidString.lowercased(),
      workspace: "workspace:project", tab: "tab:tab-b")
    XCTAssertTrue(offByRowID.ok, String(describing: offByRowID.error))

    let calls = await toggleTransport.calls
    XCTAssertEqual(
      calls,
      [
        .init(id: savedID, enabled: false),
        .init(id: savedID, enabled: true),
        .init(id: savedID, enabled: false),
      ])

    for (target, diagnostic) in [
      ("local", "local_server_not_toggleable"),
      ("missing", "unknown_server"),
    ] {
      let availRefused = try await send(
        kind: "action.availability", "servers.turn_off", server: target)
      XCTAssertFalse(availRefused.ok)
      XCTAssertEqual(availRefused.error?.code, .actionUnavailable)
      XCTAssertEqual(availRefused.error?.diagnosticCode, diagnostic)

      let refused = try await send(kind: "action.run", "servers.turn_off", server: target)
      XCTAssertFalse(refused.ok)
      XCTAssertEqual(refused.error?.code, .actionUnavailable)
      XCTAssertEqual(refused.error?.diagnosticCode, diagnostic)
    }
    await servers.finishWorkspaceSaving()
  }

  private func reconnectingListing(_ id: UUID, owner: ServerIdentity) throws
    -> RemoteServersSnapshot
  {
    let row: [String: Any] = [
      "id": id.uuidString,
      "profileID": UUID().uuidString,
      "displayName": "Mini",
      "installationID": owner.serverID,
      "status": "offline",
    ]
    return try JSONDecoder().decode(
      RemoteServersSnapshot.self,
      from: JSONSerialization.data(
        withJSONObject: [
          "local": ["hostname": "viewer", "protocolVersion": 3],
          "servers": [row],
        ]))
  }

  private func offListing(_ id: UUID, owner: ServerIdentity) throws -> RemoteServersSnapshot {
    let row: [String: Any] = [
      "id": id.uuidString,
      "profileID": UUID().uuidString,
      "displayName": "Mini",
      "installationID": owner.serverID,
      "disabled": true,
      "status": "off",
    ]
    return try JSONDecoder().decode(
      RemoteServersSnapshot.self,
      from: JSONSerialization.data(
        withJSONObject: [
          "local": ["hostname": "viewer", "protocolVersion": 3],
          "servers": [row],
        ]))
  }

  private actor ToggleStubTransport: ServerServiceTransport {
    struct Call: Equatable {
      let id: UUID
      let enabled: Bool
    }

    private(set) var calls: [Call] = []
    private let errorCode: String?
    /// The one server `servers.list` answers with, still connecting.
    private let connectingID: UUID?
    private let installationID: String
    private var pauseFirstDisable: Bool
    private var disableReached = false
    private var disableWaiter: CheckedContinuation<Void, Never>?
    private var disableResume: CheckedContinuation<Void, Never>?

    init(
      pauseFirstDisable: Bool = false, errorCode: String? = nil, connectingID: UUID? = nil,
      installationID: String = ""
    ) {
      self.connectingID = connectingID
      self.installationID = installationID
      self.pauseFirstDisable = pauseFirstDisable
      self.errorCode = errorCode
    }

    func waitForPausedDisable() async {
      if disableReached { return }
      await withCheckedContinuation { disableWaiter = $0 }
    }

    func resumePausedDisable() {
      disableResume?.resume()
      disableResume = nil
    }

    func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
      let outer = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
      let service = try XCTUnwrap(outer["service"] as? [String: Any])
      let payload = try XCTUnwrap(service["payload"] as? [String: Any])
      let listReply: [String: Any]? =
        switch service["method"] as? String {
        case "server.info":
          ["hostname": "viewer", "home": "/home", "os": "darwin", "methods": ["servers.list"]]
        case "servers.list":
          [
            "local": ["hostname": "viewer", "protocolVersion": 3],
            "servers": [
              [
                "id": try XCTUnwrap(connectingID).uuidString, "profileID": UUID().uuidString,
                "displayName": "Mini", "installationID": installationID, "status": "connecting",
              ]
            ],
          ]
        default: nil
        }
      if let listReply {
        let reply: [String: Any] = [
          "version": 1, "id": try XCTUnwrap(service["id"]),
          "identity": ["serverID": "local", "epoch": "local-1"], "revision": 1, "result": listReply,
        ]
        return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
      }
      guard service["method"] as? String == "servers.setEnabled",
        let rawID = payload["id"] as? String,
        let id = UUID(uuidString: rawID),
        let enabled = payload["enabled"] as? Bool
      else {
        XCTFail("Unexpected request: \(service)")
        throw ServerServiceError.unsupported
      }
      calls.append(Call(id: id, enabled: enabled))
      if !enabled && pauseFirstDisable {
        pauseFirstDisable = false
        disableReached = true
        disableWaiter?.resume()
        disableWaiter = nil
        await withCheckedContinuation { disableResume = $0 }
      }
      var reply: [String: Any] = [
        "version": 1,
        "id": try XCTUnwrap(service["id"]),
        "identity": ["serverID": "local", "epoch": "local-1"],
        "revision": calls.count,
      ]
      if let errorCode {
        reply["error"] = ["code": errorCode, "message": "Linked servers: \(errorCode)"]
      } else {
        reply["result"] = [String: String]()
      }
      return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
    }
  }
}
