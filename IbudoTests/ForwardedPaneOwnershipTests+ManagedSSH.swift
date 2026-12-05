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
  func testManagedSSHCreationReplaysAcrossConcurrentLayoutWrite() async throws {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let owner = OwnerPaneService(rows: rows, liveLayout: true, listsProfiles: true)
    let loaded = try await load(owner)
    let graph = try makeGraph(loaded)
    graph.observeLayout(loaded: loaded.layout, isCurrent: { true }, reload: { XCTFail("\($0)") })
    graph.sessionPersistenceCoordinator.onLayoutRetryRefused = { XCTFail($0) }
    defer { graph.retire() }
    graph.isDisplayed = true
    _ = graph.selectedSurface()

    let peer = try makeLocal(rows)
    guard case .created(let peerTab) = peer.workspaceTabStore.createTab(paneID: "peer-terminal") else {
      return XCTFail("Peer could not create a tab")
    }
    let peerRows = try SessionSnapshotProjection().snapshot(
      from: peer.workspaceStore, selectedWindowID: "main-window", now: rows.updatedAt)
    await owner.layout.shareLayout(loaded.layout.value.snapshot, revision: loaded.layout.value.sessionRevision)
    await owner.layout.pauseNextSubmit(for: "replace")
    XCTAssertSuccess(try await graph.dispatchAsync(ActionRequest(
      id: "ssh.connect_profile", payload: ["profile_id": .string(OwnerPaneService.profileID.uuidString)])))
    await owner.layout.waitForFirstSubmit()
    let peerService = ServerSessionService(
      client: ServerServiceClient(transport: owner), identity: owner.identity, supportsLiveLayout: true)
    do {
      _ = try await peerService.replace(
        .init(rows: peerRows), expectedRevision: loaded.layout.value.sessionRevision)
    } catch {
      await owner.layout.resumeFirstSubmit()
      throw error
    }
    await owner.layout.resumeFirstSubmit()
    try await wait("replayed SSH pane connects") { await owner.connected == 1 }
    let submissions = await owner.layout.submissions
    let proposed = try XCTUnwrap(submissions.compactMap(\.snapshot).lazy.compactMap { $0.paneTabs.first { $0.kind == "sshTerminal" } }.first)
    let committed = try XCTUnwrap(submissions.last(where: { $0.snapshot != nil })?.snapshot)
    XCTAssertTrue(committed.paneTabs.contains { $0.id == proposed.id && $0.kind == "sshTerminal" })
    XCTAssertTrue(committed.workspaceTabs.contains { $0.id == peerTab.rawValue })
    let count = await owner.connected
    XCTAssertEqual(count, 1)
  }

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

    let refused = await graph.terminalBootstrap.reconnectSSHPane(pane.id)
    XCTAssertFalse(refused)
    await owner.simulateClosedConnection()
    try await wait("owner says the pane is down") {
      sshPanes().first?.sshTerminalContext?.startupProgress?.canReconnect == true
    }
    let reconnected = await graph.terminalBootstrap.reconnectSSHPane(pane.id)
    XCTAssertTrue(reconnected)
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

  func testOwnerConnectsAndForwardedViewerAttaches() async throws {
    try await verifySyncedManagedSSH(ownerActs: true)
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

  func testManagedSSHCleanExitCommitsOneRemoval() async throws {
    try await verifySyncedManagedSSH(ownerActs: true, earlyExit: 0)
  }

  func testManagedSSHCleanExitReplaysOverConcurrentRename() async throws {
    try await verifySyncedManagedSSH(ownerActs: true, earlyExit: 0, conflictOnExit: true)
  }

  func testManagedSSHCleanExitRecordsOnlyTheCommittedActivity() async throws {
    for forwardedWins in [true, false] {
      try await verifySyncedManagedSSH(ownerActs: true, earlyExit: 0, forwardedWinsExit: forwardedWins)
    }
  }

  func testSyncedSSHRowAwaitsBindingWithoutReconnectFlash() async throws {
    try await verifySyncedManagedSSH(ownerActs: true, waitForBinding: true)
  }

  func testCoalescedSSHProgressKeepsFullOwnerHistory() async throws {
    try await verifySyncedManagedSSH(ownerActs: true, checkReconnect: true, coalesced: true)
  }

  private func verifySyncedManagedSSH(
    ownerActs: Bool, checkReconnect: Bool = false, earlyExit: Int32? = nil,
    waitForBinding: Bool = false, coalesced: Bool = false,
    conflictOnExit: Bool = false, forwardedWinsExit: Bool? = nil
  ) async throws {
    let rows = try SessionRestoreFixture.validTwoTabRows()
    let owner = OwnerPaneService(rows: rows, liveLayout: true, listsProfiles: true, reportsCWD: true)
    let loaded = try await load(owner)
    let forwardedAdapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let localAdapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let database = try StorageTestFixture.migratedDatabase()
    let exitActivity = ActivityEventStore(database: database)
    let forwardedApp: LiveSessionLayoutTests.Fixture?
    let graph: ForwardedWorkspaceGraph
    if forwardedWinsExit != nil {
      let fixture = try await LiveSessionLayoutTests.Fixture(
        forwarded: true, adapter: forwardedAdapter, initialRows: rows, sharedTransport: owner.layout,
        loadLayout: { _, _ in loaded })
      forwardedApp = fixture
      graph = try XCTUnwrap(fixture.remote?.graph(for: owner.identity.serverID))
    } else {
      forwardedApp = nil
      graph = try makeGraph(loaded, adapter: forwardedAdapter)
    }
    defer { graph.retire() }
    graph.isDisplayed = true
    _ = graph.selectedSurface()
    graph.observeLayout(loaded: loaded.layout, isCurrent: { true }, reload: { XCTFail("\($0)") })

    let client = ServerServiceClient(transport: owner)
    let session = ServerSessionService(client: client, identity: owner.identity, supportsLiveLayout: true)
    let writer = ServerSessionPersistence(service: session, revision: loaded.layout.value.sessionRevision,
                                          owner: .local(clientDatabase: nil))
    let local = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/fixture/managed-ssh.sock", client: client),
      filesServices: .localFixture, configuration: nil, database: database, activityEventStore: exitActivity,
      sshProfileSearchRuntime: SSHProfileRuntimeStore(loadProfiles: { [] }),
      sshService: ServerSSHService(client: client),
      sshCurrentProfileRead: { try await ServerSSHService(client: client).profile(id: $0) },
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: "/owner").plan(
        from: rows, restoreOnStartup: .lastSession),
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
    if waitForBinding { await owner.holdConnect() }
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
    if waitForBinding {
      try await wait("peer reads empty binding list for the committed pane") {
        let reads = await owner.connectionReads
        return reads >= 2 && contexts().count == 2
      }
      let observed = contexts()
      await owner.resumeConnect()
      XCTAssertTrue(observed.allSatisfy {
        $0.managedBindingState == .awaiting && $0.startupProgress?.canReconnect != true
      })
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
      if earlyExit == 0 {
        if let forwardedWinsExit, let forwardedApp {
          try await verifyManagedSSHExitActivity(
            pane: pane, owner: owner, local: local, writer: writer, viewer: forwardedApp,
            forwardedWins: forwardedWinsExit)
        } else {
          try await verifyCleanManagedSSHExit(
            pane: pane.id, owner: owner, session: session, local: local, writer: writer, graph: graph,
            conflict: conflictOnExit)
        }
        forwardedAdapter.emitProcessExit(pane.id, status: .exited(code: 0))
        localAdapter.emitProcessExit(pane.id, status: .exited(code: 0))
        let saved = await owner.layout.sharedCommitCount
        XCTAssertEqual(saved, 2, "One creation and one clean exit")
      } else {
        await owner.publishSSH(state: "failed", milestones: [], exitCode: Int(earlyExit))
        try await expect(.stopped(.connectionFailed), true)
      }
      return
    }
    await owner.driveReconnectProgress()
    await owner.publishSSH(state: "failed", milestones: [])
    try await expect(.stopped(.connectionFailed), true)
    let before = await owner.methods.filter { $0.hasPrefix("ssh.reconnect") || $0 == "ssh.profiles.read" }
    let reconnected = await graph.terminalBootstrap.reconnectSSHPane(pane.id)
    XCTAssertTrue(reconnected)
    let after = await owner.methods.filter { $0.hasPrefix("ssh.reconnect") || $0 == "ssh.profiles.read" }
    XCTAssertEqual(after, before + ["ssh.reconnect"])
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
      let accepted = await local.terminalRuntimeBootstrap.reconnectSSHPane(pane.id)
      XCTAssertFalse(accepted)
      XCTAssertEqual(contexts().map { $0.serverResource }, before)
      XCTAssertTrue(contexts().allSatisfy { $0.startupProgress?.canReconnect == true })
    }
    let attempts = await owner.connected
    XCTAssertEqual(attempts, 2)
  }

  private func verifyCleanManagedSSHExit(
    pane: PaneContentID, owner: OwnerPaneService, session: ServerSessionService, local: IbudoRuntime,
    writer: ServerSessionPersistence, graph: ForwardedWorkspaceGraph, conflict: Bool
  ) async throws {
    if conflict {
      await owner.layout.holdSharedReplaces()
    }
    await owner.publishSSH(state: "disconnected", milestones: [], exitCode: 0)
    if conflict {
      do {
        try await wait("both apps submit their exit drafts") {
          await owner.layout.submissions.filter { $0.method == "replace" }.count == 3
        }
        let shared = try await session.read().value.snapshot.storageRows
        let peer = try makeLocal(shared)
        XCTAssertEqual(peer.workspaceTabStore.renameTab("tab-b", title: "Concurrent rename"), .renamed("tab-b"))
        let windowID = try XCTUnwrap(shared.windows.first?.id)
        let rows = try SessionSnapshotProjection().snapshot(
          from: peer.workspaceStore, selectedWindowID: windowID, now: shared.updatedAt)
        await owner.layout.publishLayout(.layout("peer-rename", .init(rows: rows), resetCounter: 0))
      } catch {
        await owner.layout.releaseSharedReplaces()
        throw error
      }
      await owner.layout.releaseSharedReplaces()
    }
    let stores = [local.workspaceTabStore, graph.workspaceStore.selectedTabStore]
    try await wait("one clean exit commits and both apps converge") {
      let commits = await owner.layout.sharedCommitCount
      return commits == 2 && writer.revision == graph.sessionWriter.revision
        && stores.allSatisfy { !$0.tabs.flatMap(\.paneContents).contains { $0.id == pane } }
    }
    let final = try await session.read()
    XCTAssertFalse(final.value.snapshot.paneTabs.contains { $0.id == pane.rawValue })
    if conflict {
      XCTAssertTrue(stores.allSatisfy { $0.tabs.first { $0.id == "tab-b" }?.effectiveTitle == "Concurrent rename" })
      let revisions = await owner.layout.submissions.filter { $0.method == "replace" }.compactMap(\.revision)
      XCTAssertTrue(revisions.contains("peer-rename"), "The exit must replay on the winning revision")
    }
  }

  private func verifyManagedSSHExitActivity(
    pane: PaneContentRecord, owner: OwnerPaneService, local: IbudoRuntime, writer: ServerSessionPersistence,
    viewer: LiveSessionLayoutTests.Fixture, forwardedWins: Bool
  ) async throws {
    let graph = try XCTUnwrap(viewer.remote?.graph(for: owner.identity.serverID))
    let winner = forwardedWins ? graph.terminalBootstrap : local.terminalRuntimeBootstrap
    let tabs = forwardedWins ? viewer.store.selectedTabStore : local.workspaceTabStore
    let tabID = try XCTUnwrap(tabs.tabs.first { $0.paneContents.contains { $0.id == pane.id } }?.id)
    winner.managedSSHRuntime?.cancelPreparations()
    await owner.layout.pauseNextSubmit(for: "replace")
    await owner.publishSSH(state: "disconnected", milestones: [], exitCode: 0)
    await owner.layout.waitForFirstSubmit()
    winner.prepareSyncedPane(pane, in: tabID)
    do {
      try await wait("the second exit draft wins") { await owner.layout.sharedCommitCount == 2 }
    } catch {
      await owner.layout.resumeFirstSubmit()
      throw error
    }
    await owner.layout.resumeFirstSubmit()
    func outcomes(_ runtime: IbudoRuntime) throws -> [String] {
      try runtime.activityEventStore.recent(limit: 30).filter { $0.draft.context.paneID == pane.id }
        .map(\.draft.eventType).filter { $0.hasPrefix("terminal.process_exit.") }
    }
    try await wait("both apps observe the committed exit") { writer.revision == viewer.writer.revision }
    // finishSaving stops layout recovery, so the loser's exit must settle before it.
    try await wait("the exit activity is recorded") {
      (try? outcomes(local)) == ["terminal.process_exit.closed_pane"]
    }
    try await writer.finishSaving()
    try await viewer.stop()
    XCTAssertEqual(try outcomes(local), ["terminal.process_exit.closed_pane"], "Forwarded wins: \(forwardedWins)")
    XCTAssertTrue(try outcomes(viewer.viewer).isEmpty)
  }
}
