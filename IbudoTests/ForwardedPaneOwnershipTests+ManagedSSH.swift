import AppKit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@MainActor
extension ForwardedPaneOwnershipTests {
  func testManagedSSHPaneReportsOwnerProgressCountsAndReconnects() async throws {
    let owner = OwnerPaneService(
      rows: try SessionRestoreFixture.validTwoTabRows(), listsProfiles: true, reportsCWD: true)
    let socket = try TerminalAttachFixture(owner: owner.identity)
    let adapter = GhosttyTerminalRuntimeAdapter(
      serverConnection: .forwarded(
        .init(
          socketPath: socket.path, pinnedServerID: owner.identity.serverID,
          expectedEpoch: owner.identity.epoch)),
      makeServerStatusView: { _, _, _ in NSView() })
    let graph = try makeGraph(try await load(owner), adapter: adapter)
    defer { graph.retire() }
    graph.isDisplayed = true
    _ = graph.selectedSurface()
    let server = graph.standInSSHServer(owner)
    XCTAssertSuccess(
      try await graph.dispatchAsync(
        ActionRequest(
          id: "ssh.connect_profile",
          payload: ["profile_id": .string(OwnerPaneService.profileID.uuidString)])))
    let sshPanes = {
      graph.workspaceStore.selectedTabStore.tabs.flatMap(\.paneContents)
        .filter { $0.kind == .sshTerminal }
    }
    let pane = try XCTUnwrap(sshPanes().first)
    try await attach(pane.id, adapter: adapter, socket: socket, count: 1)

    try await wait("owner directory makes the pane ready") {
      sshPanes().first?.sshTerminalContext?.startupProgress?.phase == .ready
    }
    let counts = SSHProfilePaneAggregation.countsByProfile(graph.panels.profiles.paneProjection)
    XCTAssertEqual(counts[OwnerPaneService.profileID]?.running, 1)
    try await wait("the owner's launch time reaches the viewer's profile list") {
      guard case .loaded(let profiles) = graph.panels.profiles.snapshot else { return false }
      return profiles.validProfiles.contains { $0.lastLaunchAttemptAt != nil }
    }

    let reconnect = ActionRequest(id: "ssh.reconnect_pane")
    let refused = try await graph.dispatchAsync(reconnect)
    guard case .unavailable(let refusal) = refused else { return XCTFail("\(refused)") }
    XCTAssertEqual(refusal.diagnosticCode, "ssh_reconnect_unavailable")
    await owner.simulateClosedConnection()
    try await wait("owner says the pane is down") {
      sshPanes().first?.sshTerminalContext?.startupProgress?.canReconnect == true
    }
    let startReconnect = server.onSSHReconnect
    server.onSSHReconnect = { pane, generation in
      server.onSSHReconnect = startReconnect
      // The first press still waits for this reply, so a second one joins it.
      self.XCTAssertSuccess(try await graph.dispatchAsync(reconnect))
      return try await startReconnect?(pane, generation)
    }
    XCTAssertSuccess(try await graph.dispatchAsync(reconnect))
    XCTAssertEqual(server.sshReconnects.count, 1)
    try await wait("replacement pane ready on the owner") {
      let panes = sshPanes()
      return panes.count == 1 && panes[0].id == pane.id
        && panes[0].sshTerminalContext?.startupProgress?.phase == .ready
    }
    let connects = await owner.connected
    let closedIDs = await owner.closedConnectionIDs
    XCTAssertEqual(connects, 2)
    XCTAssertEqual(closedIDs, [OwnerPaneService.connectionID])
  }

  func testForwardedViewerConnectsAndOwnerAttaches() async throws {
    try await verifySyncedManagedSSH(ownerActs: false)
  }

  func testReconnectMirrorsProgressAndFailureAcrossBothApps() async throws {
    try await verifySyncedManagedSSH(ownerActs: true, checkReconnect: true)
  }

  func testManagedSSHExitFrameBeforeFailureKeepsBothPanes() async throws {
    try await verifySyncedManagedSSH(ownerActs: true, earlyExit: 255)
  }

  func testCoalescedSSHProgressKeepsFullOwnerHistory() async throws {
    try await verifySyncedManagedSSH(ownerActs: true, checkReconnect: true, coalesced: true)
  }

  private func fixtureSSHIdentity() throws -> SSHPaneLaunchIdentity {
    try SSHPaneLaunchIdentity(profile: SSHProfile(
      id: OwnerPaneService.profileID, profileRevision: 1, displayName: "Fixture owner",
      address: "fixture.invalid", createdAt: Date(), updatedAt: Date()))
  }

  /// A row names a new attempt after the owner's listing already shows it: only the row change
  /// can reattach the viewer.
  func testForwardedViewerReattachesWhenTheRowNamesANewAttempt() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    guard case .created = stream.peer.selectedTabStore.createSSHTerminalPane(
      launchIdentity: try fixtureSSHIdentity(), in: "tab-a", paneID: "ssh-1")
    else { return XCTFail("Could not add the peer's SSH pane") }
    let registry = stream.graph.terminalRuntimeRegistry
    let first = try await stream.owner.connectFromServer(paneID: "ssh-1")
    try await stream.sendPeerChange { rows in
      try SessionRestoreFixture.settingConnection(
        rows, paneID: "ssh-1", resource: first, state: .init(state: .connected))
    }
    try await eventually { registry.managedSSHResource(for: "ssh-1") == first }

    await stream.owner.publishSSH(state: "failed", milestones: [])
    let reconnected = try await stream.owner.reconnectFromServer(
      paneID: "ssh-1", expectedGeneration: first.generation)
    let second = try XCTUnwrap(reconnected)
    try await Task.sleep(for: .milliseconds(300))
    try await stream.sendPeerChange { rows in
      try SessionRestoreFixture.settingConnection(
        rows, paneID: "ssh-1", resource: second, state: .init(state: .connected))
    }
    try await eventually { registry.managedSSHResource(for: "ssh-1") == second }
  }

  /// The same on the owner Mac, whose rows arrive through the local stream.
  func testOwnerReattachesWhenTheRowNamesANewAttempt() async throws {
    let identity = ServerIdentity(serverID: "owner", epoch: "epoch")
    let connectionID = UUID().uuidString
    let first = ServerSSHConnectionResource(
      owner: identity, connectionID: connectionID, generation: UUID().uuidString,
      terminalID: "ssh-\(connectionID)", profileID: OwnerPaneService.profileID.uuidString,
      profileRevision: 1)
    let transport = ManagedSSHObservationTransport(resource: first, state: "connected")
    let harness = try await StreamHarness(
      sshService: ServerSSHService(client: ServerServiceClient(transport: transport)))
    defer { harness.viewer.terminalRuntimeBootstrap.managedSSHRuntime?.cancelPreparations() }
    try await harness.start()
    let peer = try StreamFixtures.peerStore(from: harness.rows)
    guard case .created = peer.selectedTabStore.createSSHTerminalPane(
      launchIdentity: try fixtureSSHIdentity(), in: "tab-a", paneID: "ssh-1")
    else { return XCTFail("Could not add the peer's SSH pane") }
    let registry = harness.viewer.terminalRuntimeRegistry
    var sent = harness.rows
    var sequence: UInt64 = 1
    func send(_ resource: ServerSSHConnectionResource) async throws {
      sequence += 1
      let next = try SessionRestoreFixture.settingConnection(
        StreamFixtures.rows(of: peer, now: harness.rows.updatedAt), paneID: "ssh-1",
        resource: resource, state: .init(state: .connected))
      harness.send(.batch(StreamFixtures.batch(sequence, "ssh\(sequence)", from: sent, to: next)))
      sent = next
      try await harness.waitForSequence(sequence)
    }

    try await send(first)
    try await eventually { registry.managedSSHResource(for: "ssh-1") == first }
    let second = await transport.replaceConnection()
    try await Task.sleep(for: .milliseconds(300))
    try await send(second)
    try await eventually { registry.managedSSHResource(for: "ssh-1") == second }
  }

  private func verifySyncedManagedSSH(
    ownerActs: Bool, checkReconnect: Bool = false, earlyExit: Int32? = nil,
    coalesced: Bool = false
  ) async throws {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let owner = OwnerPaneService(rows: rows, liveLayout: true, listsProfiles: true, reportsCWD: true)
    let loaded = try await load(owner)
    let forwardedAdapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let localAdapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let database = try StorageTestFixture.migratedDatabase()
    let graph = try makeGraph(loaded, adapter: forwardedAdapter)
    defer { graph.retire() }
    graph.isDisplayed = true
    _ = graph.selectedSurface()
    graph.observeLayout(loaded: loaded.layout, isCurrent: { true }, reload: { XCTFail("\($0)") })

    let client = ServerServiceClient(transport: owner)
    let session = ServerSessionService(client: client, identity: owner.identity)
    let writer = ServerSessionPersistence(service: session, revision: loaded.layout.value.sessionRevision,
                                          owner: .local)
    let local = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/fixture/managed-ssh.sock", client: client),
      filesServices: .localFixture, configuration: nil, database: database,
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      sshService: ServerSSHService(client: client),
      sshCurrentProfileRead: { try await ServerSSHService(client: client).profile(id: $0) },
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: "/owner").plan(
        from: rows),
      serverSessionPersistence: writer,
      terminalRuntimeAdapterFactory: { _, _, _ in localAdapter })
    defer { local.terminalRuntimeBootstrap.managedSSHRuntime?.cancelPreparations() }
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: local.workspaceTabStore,
      bonsplitSurfaceRegistry: local.bonsplitWorkspaceTabSurfaceRegistry)
    local.observeLocalSessionLayout(loaded.layout, projection: projection, defaultTerminalCWD: "/owner")

    await owner.layout.shareLayout(loaded.layout.value.snapshot, revision: loaded.layout.value.sessionRevision)
    let action = ActionRequest(id: "ssh.connect_profile", payload: [
      "profile_id": .string(OwnerPaneService.profileID.uuidString),
    ])
    // The owner's layout reaches the other Mac as a pane in its own store.
    let server = ownerActs ? local.standInSSHServer(owner) : graph.standInSSHServer(owner)
    if ownerActs {
      graph.mirrorSSHRows(from: owner)
      graph.sessionWriter.sessionCommands = server.commands
    } else {
      local.mirrorSSHRows(from: owner)
      local.sessionCommandsForTesting = server.commands
    }
    let mirror = ownerActs ? graph.workspaceStore.selectedTabStore : local.workspaceTabStore
    let connect = server.onSSHConnect
    server.onSSHConnect = { pane in
      let identity = try? SSHPaneLaunchIdentity(profile: XCTUnwrap(server.sshProfile))
      if let identity, case .created = mirror.createSSHTerminalPane(
        launchIdentity: identity, in: mirror.selectedTabID, paneID: pane),
        let record = mirror.selectedTab?.paneContents.first(where: { $0.id == pane })
      {
        if ownerActs {
          graph.terminalBootstrap.prepare(record, in: mirror.selectedTabID)
        } else {
          local.terminalRuntimeBootstrap.prepare(record, in: mirror.selectedTabID)
        }
      }
      return await connect?(pane)
    }
    if ownerActs {
      XCTAssertSuccess(try await local.actionDispatcher.dispatchAsync(action, context: local.currentActionContext()))
    } else {
      XCTAssertSuccess(try await graph.dispatchAsync(action))
    }

    let contexts = {
      [local.workspaceTabStore, graph.workspaceStore.selectedTabStore].compactMap {
        $0.tabs.flatMap(\.paneContents).first { $0.kind == .sshTerminal }?.sshTerminalContext
      }
    }
    try await wait("both views attach to one generation") {
      let contexts = contexts()
      return contexts.count == 2 && contexts.allSatisfy {
        $0.serverResource?.connectionID == OwnerPaneService.connectionID && $0.startupProgress?.phase == .ready
      }
    }
    let launched = await owner.connected
    XCTAssertEqual(launched, 1)
    guard checkReconnect || earlyExit != nil else { return }

    let pane = try XCTUnwrap(local.workspaceTabStore.tabs.flatMap(\.paneContents)
      .first { $0.kind == .sshTerminal })
    let expect = { (phase: SSHStartupPhase, reconnect: Bool) async throws in
      try await self.wait("both panes report \(phase)") {
        let values = contexts()
        return values.count == 2 && values.allSatisfy {
          $0.startupProgress?.phase == phase && $0.startupProgress?.canReconnect == reconnect
        }
      }
    }
    if let earlyExit {
      forwardedAdapter.emitProcessExit(pane.id, status: .exited(code: earlyExit))
      localAdapter.emitProcessExit(pane.id, status: .exited(code: earlyExit))
      XCTAssertEqual(contexts().count, 2)
      await owner.publishSSH(state: "failed", milestones: [], exitCode: Int(earlyExit))
      try await expect(.stopped(.connectionFailed), true)
      return
    }
    await owner.driveReconnectProgress()
    await owner.publishSSH(state: "failed", milestones: [])
    try await expect(.stopped(.connectionFailed), true)
    let before = server.sshReconnects.count
    let reconnected = await graph.terminalBootstrap.reconnectSSHPane(pane.id)
    XCTAssertTrue(reconnected)
    XCTAssertEqual(server.sshReconnects.count, before + 1)
    try await expect(.running(.connecting), false)
    var localUpdates: [SSHStartupProgress] = []
    var forwardedUpdates: [SSHStartupProgress] = []
    if coalesced {
      await owner.holdSSHWaits()
      try await wait("both SSH observers are waiting at the accepted revision") {
        await owner.pendingSSHWaits == 2
      }
      let localTabs = local.workspaceTabStore
      let forwardedTabs = graph.workspaceStore.selectedTabStore
      local.terminalRuntimeRegistry.bindSSHStartupProgressHandler { paneID, progress in
        localUpdates.append(progress)
        localTabs.updateSSHStartupProgress(progress, for: paneID)
      }
      graph.terminalRuntimeRegistry.bindSSHStartupProgressHandler { paneID, progress in
        forwardedUpdates.append(progress)
        forwardedTabs.updateSSHStartupProgress(progress, for: paneID)
      }
    }
    let waitsBeforeProgress = await owner.completedSSHWaits
    await owner.publishSSH(state: "authenticating", milestones: ["connecting", "authenticating"])
    if !coalesced { try await expect(.running(.authenticating), false) }
    await owner.publishSSH(state: "connected", helper: "bootstrapping",
                           milestones: ["connecting", "authenticating", "helperStarting"])
    if !coalesced { try await expect(.running(.startingServices), false) }
    await owner.publishSSH(state: "connected",
                           milestones: ["connecting", "authenticating", "helperStarting", "helperReady", "connected"])
    if coalesced {
      let waitsWhileHeld = await owner.completedSSHWaits
      XCTAssertEqual(waitsWhileHeld, waitsBeforeProgress)
      XCTAssertEqual(contexts().map { $0.startupProgress?.phase }, [.running(.connecting), .running(.connecting)])
      XCTAssertFalse((localUpdates + forwardedUpdates).contains { $0.canReconnect })
      await owner.releaseSSHWaits()
    }
    try await expect(.ready, false)
    XCTAssertTrue(contexts().allSatisfy {
      $0.startupProgress?.managedMilestones == [.connecting, .authenticating, .helperStarting, .helperReady, .connected]
        && $0.startupProgress?.completedStages.contains(.helperReady) == true
    })
    if coalesced {
      let waitsAfterWake = await owner.completedSSHWaits
      XCTAssertEqual(waitsAfterWake, waitsBeforeProgress + 2)
      XCTAssertEqual(localUpdates.map(\.phase), [.ready])
      XCTAssertEqual(forwardedUpdates.map(\.phase), [.ready])
      XCTAssertFalse((localUpdates + forwardedUpdates).contains { $0.canReconnect })
    }
    XCTAssertEqual(contexts().compactMap { $0.startupProgress?.paneContentID }, [pane.id, pane.id])
    await owner.publishSSH(state: "failed", milestones: ["connecting", "authenticating"])
    try await expect(.stopped(.connectionFailed), true)
    XCTAssertTrue(contexts().allSatisfy { $0.startupProgress?.serverError == "process_exited" })
    if !coalesced {
      let before = contexts().map { $0.serverResource }
      await owner.setMissingReconnectProfile(true)
      let result = try await local.actionDispatcher.dispatchAsync(
        ActionRequest(id: "ssh.reconnect_pane"), context: local.currentActionContext())
      guard case .failed(let failure) = result else { return XCTFail("\(result)") }
      XCTAssertEqual(failure.diagnostic.diagnosticCode, "ssh_reconnect_failed")
      XCTAssertEqual(contexts().map { $0.serverResource }, before)
      XCTAssertTrue(contexts().allSatisfy { $0.startupProgress?.canReconnect == true })
    }
    let attempts = await owner.connected
    XCTAssertEqual(attempts, 2)
  }
}
